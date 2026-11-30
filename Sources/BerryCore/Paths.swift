import Foundation

/// File locations. Everything lives under ~/Library/Application Support/berry unless
/// BERRY_HOME is set (used by tests and for running a second, isolated copy).
public struct BerryPaths: Sendable {
    public let root: URL

    public init(root: URL? = nil) {
        if let root {
            self.root = root
        } else if let env = ProcessInfo.processInfo.environment["BERRY_HOME"], !env.isEmpty {
            self.root = URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.root = support.appendingPathComponent("berry", isDirectory: true)
        }
    }

    public var database: URL { root.appendingPathComponent("berry.sqlite") }
    /// Unix socket paths are limited to 104 bytes; fall back to a short per-root path in the
    /// temporary directory when the data folder's path is too long.
    public var socket: URL {
        let preferred = root.appendingPathComponent("berry.sock")
        if preferred.path.utf8.count < 100 { return preferred }
        var h: UInt64 = 0xcbf29ce484222325
        for b in root.path.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("berry-\(String(h, radix: 16).prefix(10)).sock")
        if tmp.path.utf8.count < 100 { return tmp }
        return URL(fileURLWithPath: "/tmp/berry-\(getuid())-\(String(h, radix: 16).prefix(10)).sock")
    }
    public var bots: URL { root.appendingPathComponent("bots", isDirectory: true) }
    public var runs: URL { root.appendingPathComponent("runs", isDirectory: true) }
    public var settings: URL { root.appendingPathComponent("settings.json") }

    public func botDir(_ id: String) -> URL { bots.appendingPathComponent(id, isDirectory: true) }
    public func botWorkDir(_ id: String) -> URL { botDir(id).appendingPathComponent("work", isDirectory: true) }
    public func runTranscript(bot: String, run: String) -> URL {
        runs.appendingPathComponent(bot, isDirectory: true).appendingPathComponent("\(run).jsonl")
    }

    public func ensure() throws {
        let fm = FileManager.default
        for dir in [root, bots, runs] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
