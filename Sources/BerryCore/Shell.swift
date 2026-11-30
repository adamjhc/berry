import Foundation

public struct ShellResult: Sendable {
    public var status: Int32
    public var stdout: Data
    public var stderr: Data
    public var timedOut: Bool

    public var ok: Bool { status == 0 && !timedOut }
    public var out: String { String(decoding: stdout, as: UTF8.self) }
    public var err: String { String(decoding: stderr, as: UTF8.self) }
}

public enum ShellError: Error, LocalizedError {
    case notFound(String)
    case failed(String, ShellResult)

    public var errorDescription: String? {
        switch self {
        case .notFound(let name): return "\(name) was not found on PATH"
        case .failed(let what, let r):
            let detail = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(what) failed (exit \(r.status))\(detail.isEmpty ? "" : ": \(detail.prefix(400))")"
        }
    }
}

public enum Shell {
    /// Runs a process to completion and captures its output.
    public static func run(
        _ executable: String,
        _ arguments: [String],
        stdin: Data? = nil,
        environment: [String: String]? = nil,
        cwd: URL? = nil,
        timeout: TimeInterval = 120
    ) async throws -> ShellResult {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: executable)
                p.arguments = arguments
                if let environment { p.environment = environment }
                if let cwd { p.currentDirectoryURL = cwd }
                let out = Pipe(), err = Pipe(), input = Pipe()
                p.standardOutput = out
                p.standardError = err
                p.standardInput = stdin == nil ? FileHandle.nullDevice : input
                do { try p.run() } catch { cont.resume(throwing: error); return }

                if let stdin {
                    DispatchQueue.global(qos: .utility).async {
                        input.fileHandleForWriting.write(stdin)
                        try? input.fileHandleForWriting.close()
                    }
                }
                let lock = NSLock()
                var outData = Data(), errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    let d = out.fileHandleForReading.readDataToEndOfFile()
                    lock.lock(); outData = d; lock.unlock(); group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    let d = err.fileHandleForReading.readDataToEndOfFile()
                    lock.lock(); errData = d; lock.unlock(); group.leave()
                }
                var timedOut = false
                let killer = DispatchWorkItem {
                    if p.isRunning { timedOut = true; p.terminate() }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                p.waitUntilExit()
                group.wait()
                killer.cancel()
                cont.resume(returning: ShellResult(status: p.terminationStatus, stdout: outData, stderr: errData, timedOut: timedOut))
            }
        }
    }
}

/// Where the external tools berry drives live, and the PATH to give child processes.
/// GUI apps launch with a minimal PATH, so we ask the user's login shell once.
public struct ToolEnvironment: Sendable, Codable, Equatable {
    public var path: String
    public var claude: String?
    public var gh: String?
    public var t3: String?
    public var git: String

    public var processEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path
        // Never let a child think it's nested inside another Claude Code session.
        env.removeValue(forKey: "CLAUDECODE")
        env.removeValue(forKey: "CLAUDE_CODE_ENTRYPOINT")
        return env
    }

    public static func resolve(overrides: AppSettings? = nil) async -> ToolEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var dirs: [String] = []
        if let login = await loginShellPath() {
            dirs.append(contentsOf: login.split(separator: ":").map(String.init))
        }
        dirs.append(contentsOf: ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? [])
        dirs.append(contentsOf: [
            "\(home)/.local/bin", "\(home)/.t3/bin", "\(home)/.claude/local",
            "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ])
        var seen = Set<String>()
        let unique = dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
        let path = unique.joined(separator: ":")

        func find(_ name: String, _ override: String?) -> String? {
            if let override, !override.isEmpty, FileManager.default.isExecutableFile(atPath: override) { return override }
            for dir in unique {
                let candidate = (dir as NSString).appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
            }
            return nil
        }
        return ToolEnvironment(
            path: path,
            claude: find("claude", overrides?.claudePath),
            gh: find("gh", overrides?.ghPath),
            t3: find("t3", overrides?.t3Path),
            git: find("git", nil) ?? "/usr/bin/git"
        )
    }

    private static func loginShellPath() async -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        guard let r = try? await Shell.run(shell, ["-l", "-c", "printf %s \"$PATH\""], timeout: 8), r.ok else { return nil }
        let p = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return p.isEmpty ? nil : p
    }
}
