import Foundation

public struct PRActivity: Codable, Equatable, Sendable {
    public var id: String
    public var kind: String         // review / review_comment / comment
    public var author: String
    public var body: String
    public var url: String?
    public var path: String?
    public var state: String?       // for reviews: APPROVED / CHANGES_REQUESTED / COMMENTED
    public var createdAt: String?
}

public struct PRSnapshot: Codable, Equatable, Sendable {
    public var repo: String
    public var number: Int
    public var title: String
    public var url: String
    public var branch: String
    public var mergeable: String    // MERGEABLE / CONFLICTING / UNKNOWN
    public var activity: [PRActivity]

    public var key: String { "\(repo)#\(number)" }
}

public struct GitHubWatchState: Codable, Equatable, Sendable {
    public var baselineDone = false
    public var seen: [String] = []
    public var mergeable: [String: String] = [:]

    public init() {}
}

public struct SourceEvent: Equatable, Sendable {
    public var source: String
    public var type: String
    public var summary: String
    public var payload: JSONValue
}

public enum GitHubDiff {
    public static let maxSeen = 5000

    public static func diff(viewer: String, prs: [PRSnapshot], state: GitHubWatchState, repos: [String] = []) -> ([SourceEvent], GitHubWatchState) {
        var next = state
        var seen = Set(state.seen)
        var events: [SourceEvent] = []
        let allow = Set(repos.map { $0.lowercased() })
        let baseline = !state.baselineDone

        for pr in prs {
            if !allow.isEmpty && !allow.contains(pr.repo.lowercased()) { continue }
            let prJSON: JSONValue = [
                "repo": .string(pr.repo), "number": .number(Double(pr.number)), "title": .string(pr.title),
                "url": .string(pr.url), "branch": .string(pr.branch),
            ]
            for item in pr.activity where !seen.contains(item.id) {
                seen.insert(item.id)
                next.seen.append(item.id)
                if baseline { continue }
                if item.author.lowercased() == viewer.lowercased() { continue }
                if item.kind == "review" && item.state == "COMMENTED" && item.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                if item.kind == "review" && item.state == "PENDING" { continue }
                let what: String
                switch item.kind {
                case "review":
                    switch item.state {
                    case "APPROVED": what = "approved"
                    case "CHANGES_REQUESTED": what = "requested changes on"
                    default: what = "reviewed"
                    }
                case "review_comment": what = "commented on \(item.path ?? "the diff") in"
                default: what = "commented on"
                }
                var payload: [String: JSONValue] = [
                    "pr": prJSON, "author": .string(item.author), "body": .string(item.body),
                ]
                if let u = item.url { payload["url"] = .string(u) }
                if let p = item.path { payload["path"] = .string(p) }
                if let s = item.state { payload["state"] = .string(s) }
                if let c = item.createdAt { payload["created_at"] = .string(c) }
                events.append(SourceEvent(source: "github", type: item.kind,
                                          summary: "\(item.author) \(what) \(pr.repo)#\(pr.number)",
                                          payload: .object(payload)))
            }
            let previous = state.mergeable[pr.key]
            if pr.mergeable != "UNKNOWN" {
                if !baseline && pr.mergeable == "CONFLICTING" && previous != "CONFLICTING" {
                    events.append(SourceEvent(source: "github", type: "conflict",
                                              summary: "\(pr.repo)#\(pr.number) has merge conflicts",
                                              payload: ["pr": prJSON]))
                }
                next.mergeable[pr.key] = pr.mergeable
            }
        }
        // Forget PRs that are no longer open.
        let open = Set(prs.map(\.key))
        next.mergeable = next.mergeable.filter { open.contains($0.key) }
        if next.seen.count > maxSeen { next.seen = Array(next.seen.suffix(maxSeen)) }
        next.baselineDone = true
        return (events, next)
    }
}

/// Fetches the viewer's open PRs with recent activity via `gh api graphql`.
public enum GitHubFetcher {
    static let query = """
    query {
      viewer {
        login
        pullRequests(first: 40, states: OPEN, orderBy: {field: UPDATED_AT, direction: DESC}) {
          nodes {
            number title url headRefName mergeable
            repository { nameWithOwner }
            reviews(last: 30) { nodes { id author { login } state body submittedAt url } }
            reviewThreads(last: 60) { nodes { comments(last: 20) { nodes { id author { login } body createdAt url path } } } }
            comments(last: 30) { nodes { id author { login } body createdAt url } }
          }
        }
      }
    }
    """

    public static func fetch(gh: String, environment: [String: String]) async throws -> (viewer: String, prs: [PRSnapshot]) {
        let r = try await Shell.run(gh, ["api", "graphql", "-f", "query=\(query)"], environment: environment, timeout: 60)
        guard r.ok else { throw ShellError.failed("gh api graphql", r) }
        guard let v = JSONValue.parse(r.out) else { throw ShellError.failed("gh api graphql (bad JSON)", r) }
        return parse(v)
    }

    public static func parse(_ v: JSONValue) -> (viewer: String, prs: [PRSnapshot]) {
        let viewer = v["data"]?["viewer"]?["login"]?.string ?? ""
        let nodes = v["data"]?["viewer"]?["pullRequests"]?["nodes"]?.array ?? []
        let prs: [PRSnapshot] = nodes.map { n in
            var activity: [PRActivity] = []
            for r in n["reviews"]?["nodes"]?.array ?? [] {
                activity.append(PRActivity(id: r["id"]?.string ?? UUID().uuidString, kind: "review",
                                           author: r["author"]?["login"]?.string ?? "ghost", body: r["body"]?.string ?? "",
                                           url: r["url"]?.string, path: nil, state: r["state"]?.string, createdAt: r["submittedAt"]?.string))
            }
            for t in n["reviewThreads"]?["nodes"]?.array ?? [] {
                for c in t["comments"]?["nodes"]?.array ?? [] {
                    activity.append(PRActivity(id: c["id"]?.string ?? UUID().uuidString, kind: "review_comment",
                                               author: c["author"]?["login"]?.string ?? "ghost", body: c["body"]?.string ?? "",
                                               url: c["url"]?.string, path: c["path"]?.string, state: nil, createdAt: c["createdAt"]?.string))
                }
            }
            for c in n["comments"]?["nodes"]?.array ?? [] {
                activity.append(PRActivity(id: c["id"]?.string ?? UUID().uuidString, kind: "comment",
                                           author: c["author"]?["login"]?.string ?? "ghost", body: c["body"]?.string ?? "",
                                           url: c["url"]?.string, path: nil, state: nil, createdAt: c["createdAt"]?.string))
            }
            return PRSnapshot(repo: n["repository"]?["nameWithOwner"]?.string ?? "", number: n["number"]?.int ?? 0,
                              title: n["title"]?.string ?? "", url: n["url"]?.string ?? "", branch: n["headRefName"]?.string ?? "",
                              mergeable: n["mergeable"]?.string ?? "UNKNOWN", activity: activity)
        }
        return (viewer, prs)
    }
}
