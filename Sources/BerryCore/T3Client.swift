import Foundation

public struct T3Project: Sendable, Equatable {
    public var id: String
    public var title: String
    public var root: String
    public var remote: String?   // "owner/repo" if the folder's origin is on GitHub
}

/// Talks to T3 Code through its `t3` CLI. The CLI has no "list projects" command, so projects are
/// read (read-only) from T3's state database.
public final class T3Client: @unchecked Sendable {
    private let t3: String?
    private let env: [String: String]
    private let t3Home: URL

    public init(t3: String?, environment: [String: String]) {
        self.t3 = t3
        self.env = environment
        let home = environment["T3CODE_HOME"] ?? (FileManager.default.homeDirectoryForCurrentUser.path + "/.t3")
        self.t3Home = URL(fileURLWithPath: home)
    }

    public var available: Bool { t3 != nil }

    public func projects() async -> [T3Project] {
        let dataDir = t3Home.appendingPathComponent("userdata")
        var rows: [Row] = []
        for name in ["statev2.sqlite", "state.sqlite"] {
            let path = dataDir.appendingPathComponent(name).path
            guard FileManager.default.fileExists(atPath: path), let db = try? Database(readOnlyPath: path) else { continue }
            let sqlWithArchive = "SELECT project_id, title, workspace_root FROM projection_projects WHERE deleted_at IS NULL AND archived_at IS NULL ORDER BY updated_at DESC"
            let sqlPlain = "SELECT project_id, title, workspace_root FROM projection_projects WHERE deleted_at IS NULL ORDER BY updated_at DESC"
            if let r = try? db.query(sqlWithArchive) { rows = r } else if let r = try? db.query(sqlPlain) { rows = r }
            if !rows.isEmpty { break }
        }
        var out: [T3Project] = []
        for r in rows {
            guard let id = r["project_id"]?.text, let root = r["workspace_root"]?.text else { continue }
            out.append(T3Project(id: id, title: r["title"]?.text ?? id, root: root, remote: await githubRemote(root)))
        }
        return out
    }

    private func githubRemote(_ root: String) async -> String? {
        guard FileManager.default.fileExists(atPath: root) else { return nil }
        guard let r = try? await Shell.run("/usr/bin/git", ["-C", root, "remote", "get-url", "origin"], environment: env, timeout: 5), r.ok else { return nil }
        return GitHubRef.repo(fromRemote: r.out.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func threads(project: String) async throws -> [JSONValue] {
        let r = try await cli(["thread", "list", "--project", project, "--json"])
        return JSONValue.parse(r.out)?.array ?? []
    }

    public func allThreads(includeSettled: Bool) async -> [(T3Project, [JSONValue])] {
        let projects = await projects()
        return await withTaskGroup(of: (T3Project, [JSONValue]).self) { group in
            for p in projects {
                group.addTask { [self] in
                    let threads = (try? await self.threads(project: p.id)) ?? []
                    return (p, threads.filter { includeSettled || !($0["settled"]?.bool ?? false) })
                }
            }
            var out: [(T3Project, [JSONValue])] = []
            for await item in group where !item.1.isEmpty { out.append(item) }
            return out.sorted { $0.0.title < $1.0.title }
        }
    }

    public func findThreads(prURL: String) async -> [(T3Project, JSONValue)] {
        guard let pr = GitHubRef.parsePR(prURL) else { return [] }
        let projects = await projects()
        // Look in projects whose origin matches the PR's repo first; fall back to everything.
        let matching = projects.filter { $0.remote?.lowercased() == pr.repo.lowercased() }
        for candidates in [matching, projects.filter { p in !matching.contains(p) }] where !candidates.isEmpty {
            var found: [(T3Project, JSONValue)] = []
            await withTaskGroup(of: [(T3Project, JSONValue)].self) { group in
                for p in candidates {
                    group.addTask { [self] in
                        let threads = (try? await self.threads(project: p.id)) ?? []
                        return threads.filter { T3Client.thread($0, linksPR: pr) }.map { (p, $0) }
                    }
                }
                for await batch in group { found += batch }
            }
            if !found.isEmpty { return found }
        }
        return []
    }

    /// Whether a `t3 thread list --json` entry links the PR. The PR entry shape isn't documented,
    /// so we match on the URL, or on repo + number, anywhere inside the PR fields.
    public static func thread(_ thread: JSONValue, linksPR pr: GitHubRef.PR) -> Bool {
        var entries: [JSONValue] = thread["pullRequests"]?.array ?? []
        if let linked = thread["linkedPullRequest"], !linked.isNull { entries.append(linked) }
        for e in entries {
            if let s = e.string, GitHubRef.parsePR(s) == pr { return true }
            let text = e.jsonString().lowercased()
            if text.contains(pr.url.lowercased()) { return true }
            if text.contains("/\(pr.repo.lowercased())/pull/\(pr.number)") { return true }
            let number = e["number"]?.int ?? e["prNumber"]?.int ?? e["pullRequestNumber"]?.int
            if number == pr.number {
                let repoFields = [e["repo"], e["repository"], e["nameWithOwner"], e["repoFullName"], e["repository"]?["nameWithOwner"]]
                    .compactMap { $0?.string?.lowercased() }
                if repoFields.isEmpty || repoFields.contains(pr.repo.lowercased()) { return true }
            }
        }
        return false
    }

    public func show(thread: String, messages: Int) async throws -> String {
        try await cli(["thread", "show", thread, "--messages", "\(messages)"]).out
    }

    public func send(thread: String, message: String) async throws -> String {
        let r = try await cli(["thread", "send", thread, "-"], stdin: message)
        return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func start(project: String, message: String, title: String?) async throws -> String {
        var args = ["thread", "start"]
        if let title, !title.isEmpty { args += ["--title", title] }
        args += [project, "-"]
        let r = try await cli(args, stdin: message)
        return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    private func cli(_ args: [String], stdin: String? = nil) async throws -> ShellResult {
        guard let t3 else { throw ShellError.notFound("t3 (T3 Code CLI)") }
        let r = try await Shell.run(t3, args, stdin: stdin.map { Data($0.utf8) }, environment: env, timeout: 60)
        guard r.ok else { throw ShellError.failed("t3 \(args.prefix(2).joined(separator: " "))", r) }
        return r
    }
}

public enum GitHubRef {
    public struct PR: Equatable, Sendable, Hashable {
        public var repo: String     // owner/repo
        public var number: Int
        public var url: String { "https://github.com/\(repo)/pull/\(number)" }
    }

    public static func parsePR(_ url: String) -> PR? {
        guard let comps = URLComponents(string: url.trimmingCharacters(in: .whitespaces)), comps.host?.hasSuffix("github.com") == true else { return nil }
        let parts = comps.path.split(separator: "/").map(String.init)
        guard parts.count >= 4, parts[2] == "pull" || parts[2] == "pulls", let n = Int(parts[3]) else { return nil }
        return PR(repo: "\(parts[0])/\(parts[1])", number: n)
    }

    /// git@github.com:owner/repo.git or https://github.com/owner/repo(.git) → owner/repo
    public static func repo(fromRemote remote: String) -> String? {
        var s = remote
        if s.hasPrefix("git@github.com:") { s = String(s.dropFirst("git@github.com:".count)) }
        else if let r = s.range(of: "github.com/") { s = String(s[r.upperBound...]) }
        else if s.hasPrefix("ssh://git@github.com/") { s = String(s.dropFirst("ssh://git@github.com/".count)) }
        else { return nil }
        if s.hasSuffix(".git") { s = String(s.dropLast(4)) }
        let parts = s.split(separator: "/")
        guard parts.count >= 2 else { return nil }
        return "\(parts[0])/\(parts[1])"
    }
}
