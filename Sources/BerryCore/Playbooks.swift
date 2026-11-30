import Foundation

public struct PlaybookCommit: Identifiable, Equatable, Sendable {
    public var id: String { sha }
    public var sha: String
    public var date: Date
    public var message: String
}

/// Bot folders on disk. `bots/` is a git repository; every playbook change is a commit so
/// teaching can be inspected and reverted.
public final class Playbooks: @unchecked Sendable {
    public let paths: BerryPaths
    private let git: String
    private let lock = NSLock()

    public init(paths: BerryPaths, git: String = "/usr/bin/git") {
        self.paths = paths
        self.git = git
    }

    // MARK: setup

    public func ensureRepo() {
        let fm = FileManager.default
        try? fm.createDirectory(at: paths.bots, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: paths.bots.appendingPathComponent(".git").path) {
            _ = gitSync(["init", "-q", "-b", "main"])
            try? "*/work/\n.DS_Store\n".write(to: paths.bots.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
            commit(paths: [".gitignore"], message: "berry: start playbook history")
        }
    }

    // MARK: bots

    public func loadAll() -> [BotConfig] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: paths.bots, includingPropertiesForKeys: nil) else { return [] }
        return dirs.compactMap { dir -> BotConfig? in
            let url = dir.appendingPathComponent("config.json")
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? Self.decoder.decode(BotConfig.self, from: data)
        }.sorted { $0.createdAt < $1.createdAt }
    }

    public func create(_ config: BotConfig, role: String, memory: String = Playbooks.emptyMemory) throws {
        let dir = paths.botDir(config.id)
        try FileManager.default.createDirectory(at: paths.botWorkDir(config.id), withIntermediateDirectories: true)
        try Self.encoder.encode(config).write(to: dir.appendingPathComponent("config.json"))
        try role.write(to: dir.appendingPathComponent("role.md"), atomically: true, encoding: .utf8)
        try memory.write(to: dir.appendingPathComponent("memory.md"), atomically: true, encoding: .utf8)
        commit(paths: ["\(config.id)"], message: "\(config.displayName): created as \(config.title)")
    }

    public func saveConfig(_ config: BotConfig, message: String? = nil) {
        let url = paths.botDir(config.id).appendingPathComponent("config.json")
        try? Self.encoder.encode(config).write(to: url)
        commit(paths: ["\(config.id)/config.json"], message: message ?? "\(config.displayName): settings changed")
    }

    public func delete(_ id: String, name: String) {
        try? FileManager.default.removeItem(at: paths.botDir(id))
        _ = gitSync(["add", "-A", "--", id])
        _ = gitSync(["commit", "-q", "-m", "\(name): deleted", "--", id])
    }

    public func role(_ id: String) -> String { read(id, "role.md") }
    public func memory(_ id: String) -> String { read(id, "memory.md") }

    public func writeRole(_ id: String, _ text: String, message: String) {
        write(id, "role.md", text)
        commit(paths: ["\(id)/role.md"], message: message)
    }

    public func writeMemory(_ id: String, _ text: String, message: String) {
        write(id, "memory.md", text)
        commit(paths: ["\(id)/memory.md"], message: message)
    }

    /// Appends a dated lesson under "## Lessons".
    public func appendLesson(_ id: String, _ lesson: String, message: String) {
        var mem = memory(id)
        if mem.isEmpty { mem = Self.emptyMemory }
        let date = Self.dayFormatter.string(from: Date())
        let line = "- (\(date)) \(lesson.trimmingCharacters(in: .whitespacesAndNewlines))"
        if !mem.hasSuffix("\n") { mem += "\n" }
        mem += line + "\n"
        writeMemory(id, mem, message: message)
    }

    /// Commits edits made outside berry (e.g. in a text editor). Returns true if anything changed.
    @discardableResult
    public func commitExternalEdits() -> Bool {
        let status = gitSync(["status", "--porcelain"])
        guard status.ok, !status.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        _ = gitSync(["add", "-A"])
        let r = gitSync(["commit", "-q", "-m", "Edited outside berry"])
        return r.ok
    }

    public func history(_ id: String, limit: Int = 100) -> [PlaybookCommit] {
        let r = gitSync(["log", "-n", "\(limit)", "--format=%H%x1f%ct%x1f%s", "--", id])
        guard r.ok else { return [] }
        return r.out.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { return nil }
            return PlaybookCommit(sha: parts[0], date: Date(timeIntervalSince1970: Double(parts[1]) ?? 0), message: parts[2])
        }
    }

    public func diff(sha: String, id: String) -> String {
        gitSync(["show", "--format=", "--no-color", sha, "--", id]).out
    }

    /// Restores role.md and memory.md to how they were at `sha` (config is left alone).
    public func revert(_ id: String, to sha: String, name: String) -> Bool {
        let short = String(sha.prefix(7))
        let r = gitSync(["checkout", sha, "--", "\(id)/role.md", "\(id)/memory.md"])
        guard r.ok else { return false }
        commit(paths: ["\(id)/role.md", "\(id)/memory.md"], message: "\(name): playbook restored to \(short)")
        return true
    }

    // MARK: helpers

    public static let emptyMemory = """
    # Memory

    Lessons learned while doing the job. Newest at the bottom.

    ## Lessons

    """

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private func read(_ id: String, _ file: String) -> String {
        (try? String(contentsOf: paths.botDir(id).appendingPathComponent(file), encoding: .utf8)) ?? ""
    }

    private func write(_ id: String, _ file: String, _ text: String) {
        try? text.write(to: paths.botDir(id).appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    private func commit(paths files: [String], message: String) {
        lock.lock(); defer { lock.unlock() }
        _ = gitSync(["add", "-A", "--"] + files)
        _ = gitSync(["-c", "user.name=berry", "-c", "user.email=berry@localhost", "commit", "-q", "-m", message, "--"] + files)
    }

    private func gitSync(_ args: [String]) -> ShellResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: git)
        p.arguments = ["-C", paths.bots.path, "-c", "user.name=berry", "-c", "user.email=berry@localhost", "-c", "commit.gpgsign=false"] + args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch {
            return ShellResult(status: -1, stdout: Data(), stderr: Data("\(error)".utf8), timedOut: false)
        }
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return ShellResult(status: p.terminationStatus, stdout: o, stderr: e, timedOut: false)
    }
}
