import Foundation

/// Everything needed to start one `claude -p` process.
public struct ClaudeInvocation: Sendable {
    public enum Session: Sendable, Equatable {
        case fresh(id: String)
        case resume(id: String)
        case none
    }

    public var model: String
    public var systemAppend: String
    public var prompt: String
    public var session: Session
    public var mcpConfig: JSONValue?
    public var strictMCP: Bool
    public var builtinTools: [String]
    public var allowedTools: [String]
    public var disallowedTools: [String]
    public var jsonSchema: JSONValue?
    public var outputFormat: String

    public init(model: String, systemAppend: String = "", prompt: String, session: Session = .none,
                mcpConfig: JSONValue? = nil, strictMCP: Bool = true, builtinTools: [String] = [],
                allowedTools: [String] = [], disallowedTools: [String] = [], jsonSchema: JSONValue? = nil,
                outputFormat: String = "stream-json") {
        self.model = model
        self.systemAppend = systemAppend
        self.prompt = prompt
        self.session = session
        self.mcpConfig = mcpConfig
        self.strictMCP = strictMCP
        self.builtinTools = builtinTools
        self.allowedTools = allowedTools
        self.disallowedTools = disallowedTools
        self.jsonSchema = jsonSchema
        self.outputFormat = outputFormat
    }

    /// CLI arguments. The prompt is written to stdin, so no positional arguments are used and
    /// variadic flags can't swallow anything.
    public var arguments: [String] {
        var a = ["-p", "--output-format", outputFormat]
        if outputFormat == "stream-json" { a.append("--verbose") }
        a += ["--model", model]
        // Isolation: no user/project/local settings, CLAUDE.md, hooks or plugins.
        a += ["--setting-sources", ""]
        a += ["--permission-mode", "default"]
        a += ["--mcp-config", (mcpConfig ?? ["mcpServers": .object([:])]).jsonString()]
        if strictMCP { a.append("--strict-mcp-config") }
        a += ["--tools", builtinTools.joined(separator: ",")]
        if !allowedTools.isEmpty { a += ["--allowedTools", allowedTools.joined(separator: ",")] }
        if !disallowedTools.isEmpty { a += ["--disallowedTools", disallowedTools.joined(separator: ",")] }
        if !systemAppend.isEmpty { a += ["--append-system-prompt", systemAppend] }
        if let jsonSchema { a += ["--json-schema", jsonSchema.jsonString()] }
        switch session {
        case .fresh(let id): a += ["--session-id", id]
        case .resume(let id): a += ["--resume", id]
        case .none: break
        }
        return a
    }
}

/// A parsed line of `--output-format stream-json`.
public enum StreamItem: Sendable, Equatable {
    case initInfo(sessionId: String?, mcpServers: [String])
    case text(String)
    case toolUse(name: String, input: String)
    case toolResult(isError: Bool, text: String)
    case result(isError: Bool, text: String, cost: Double?, sessionId: String?, subtype: String)
    case rateLimit(String)
    case other
}

public enum StreamParser {
    public static func parse(_ line: String) -> [StreamItem] {
        guard let v = JSONValue.parse(line) else { return [] }
        let type = v["type"]?.string ?? ""
        switch type {
        case "system":
            if v["subtype"]?.string == "init" {
                let servers = v["mcp_servers"]?.array?.compactMap { $0["name"]?.string } ?? []
                return [.initInfo(sessionId: v["session_id"]?.string, mcpServers: servers)]
            }
            if let sub = v["subtype"]?.string, sub.contains("rate_limit") {
                return [.rateLimit(v.jsonString())]
            }
            return [.other]
        case "assistant":
            let content = v["message"]?["content"]?.array ?? []
            return content.compactMap { block in
                switch block["type"]?.string {
                case "text":
                    let t = block["text"]?.string ?? ""
                    return t.isEmpty ? nil : .text(t)
                case "tool_use":
                    return .toolUse(name: block["name"]?.string ?? "?", input: summarize(block["input"] ?? .null))
                default: return nil
                }
            }
        case "user":
            let content = v["message"]?["content"]?.array ?? []
            return content.compactMap { block in
                guard block["type"]?.string == "tool_result" else { return nil }
                let text: String
                if let s = block["content"]?.string { text = s }
                else { text = block["content"]?.array?.compactMap { $0["text"]?.string }.joined(separator: "\n") ?? "" }
                return .toolResult(isError: block["is_error"]?.bool ?? false, text: String(text.prefix(2000)))
            }
        case "result":
            let isError = v["is_error"]?.bool ?? false
            let text = v["result"]?.string ?? (v["errors"]?.array?.compactMap(\.string).joined(separator: "; ") ?? "")
            return [.result(isError: isError, text: text, cost: v["total_cost_usd"]?.double,
                            sessionId: v["session_id"]?.string, subtype: v["subtype"]?.string ?? "")]
        case "rate_limit_event":
            let status = v["rate_limit_info"]?["status"]?.string ?? v["status"]?.string ?? ""
            return status == "rejected" ? [.rateLimit(v.jsonString())] : [.other]
        default:
            return [.other]
        }
    }

    static func summarize(_ input: JSONValue) -> String {
        if let cmd = input["command"]?.string { return cmd }
        if let o = input.object, o.count == 1, let only = o.values.first?.string { return only }
        let s = input.jsonString()
        return s.count > 300 ? String(s.prefix(300)) + "…" : s
    }

    /// Whether the run's failure was the subscription's usage/rate limit.
    public static func looksRateLimited(_ text: String) -> Bool {
        let t = text.lowercased()
        let needles = ["usage limit", "rate limit", "rate_limit", "limit reached", "too many requests", "429", "overloaded_error", "5-hour limit", "weekly limit"]
        return needles.contains { t.contains($0) }
    }
}

public struct ClaudeOutcome: Sendable {
    public var status: RunStatus
    public var resultText: String
    public var sessionId: String?
    public var cost: Double?
    public var error: String?
    public var mcpServers: [String]
}

/// Runs `claude` and streams its output.
public final class ClaudeProcess: @unchecked Sendable {
    private var process: Process?
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.withLock {
            cancelled = true
            process?.terminate()
        }
    }

    public func run(
        claude: String,
        invocation: ClaudeInvocation,
        cwd: URL,
        environment: [String: String],
        transcript: URL?,
        onItem: @escaping @Sendable (StreamItem) -> Void
    ) async -> ClaudeOutcome {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = invocation.arguments
        p.currentDirectoryURL = cwd
        p.environment = environment
        let out = Pipe(), err = Pipe(), input = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = input

        var transcriptHandle: FileHandle?
        if let transcript {
            try? FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: transcript.path, contents: nil)
            transcriptHandle = try? FileHandle(forWritingTo: transcript)
        }
        defer { try? transcriptHandle?.close() }

        let alreadyCancelled = lock.withLock { () -> Bool in
            if cancelled { return true }
            process = p
            return false
        }
        if alreadyCancelled { return ClaudeOutcome(status: .cancelled, resultText: "", sessionId: nil, cost: nil, error: "cancelled", mcpServers: []) }

        do { try p.run() } catch {
            return ClaudeOutcome(status: .failed, resultText: "", sessionId: nil, cost: nil,
                                 error: "Couldn't start claude: \(error.localizedDescription)", mcpServers: [])
        }
        input.fileHandleForWriting.write(Data(invocation.prompt.utf8))
        try? input.fileHandleForWriting.close()

        let errTask = Task.detached { () -> String in
            String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }

        var resultText = ""
        var resultIsError = false
        var resultSeen = false
        var sessionId: String?
        var cost: Double?
        var rateLimited = false
        var servers: [String] = []
        var lastText = ""
        var rawJSON = ""

        do {
            for try await line in out.fileHandleForReading.bytes.lines {
                if let h = transcriptHandle { h.write(Data((line + "\n").utf8)) }
                if invocation.outputFormat != "stream-json" { rawJSON += line + "\n"; continue }
                for item in StreamParser.parse(line) {
                    switch item {
                    case .initInfo(let sid, let s):
                        sessionId = sid ?? sessionId
                        servers = s
                    case .text(let t):
                        lastText = t
                    case .result(let isErr, let text, let c, let sid, _):
                        resultSeen = true
                        resultIsError = isErr
                        resultText = text
                        cost = c
                        sessionId = sid ?? sessionId
                    case .rateLimit:
                        rateLimited = true
                    default: break
                    }
                    onItem(item)
                }
            }
        } catch {
            // Pipe closed early; fall through to status handling.
        }
        p.waitUntilExit()
        let stderr = await errTask.value

        if invocation.outputFormat != "stream-json", let v = JSONValue.parse(rawJSON) {
            resultSeen = true
            resultIsError = v["is_error"]?.bool ?? false
            if let structured = v["structured_output"], !structured.isNull {
                resultText = structured.jsonString()
            } else {
                resultText = v["result"]?.string ?? ""
            }
            cost = v["total_cost_usd"]?.double
            sessionId = v["session_id"]?.string
        }

        let wasCancelled = lock.withLock { () -> Bool in
            process = nil
            return cancelled
        }

        if wasCancelled {
            return ClaudeOutcome(status: .cancelled, resultText: resultText, sessionId: sessionId, cost: cost, error: "cancelled", mcpServers: servers)
        }
        let failed = resultIsError || !resultSeen || p.terminationStatus != 0
        if failed {
            let message = [resultText, stderr.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }.joined(separator: "\n")
            if rateLimited || StreamParser.looksRateLimited(message) {
                return ClaudeOutcome(status: .rateLimited, resultText: resultText, sessionId: sessionId, cost: cost,
                                     error: message.isEmpty ? "Claude usage limit reached" : String(message.prefix(600)), mcpServers: servers)
            }
            return ClaudeOutcome(status: .failed, resultText: resultText.isEmpty ? lastText : resultText, sessionId: sessionId, cost: cost,
                                 error: message.isEmpty ? "claude exited with status \(p.terminationStatus)" : String(message.prefix(1200)),
                                 mcpServers: servers)
        }
        return ClaudeOutcome(status: .succeeded, resultText: resultText.isEmpty ? lastText : resultText, sessionId: sessionId,
                             cost: cost, error: nil, mcpServers: servers)
    }
}

public enum Connectors {
    /// "claude.ai Atlassian" → "Atlassian"
    public static func displayName(serverName: String) -> String? {
        let prefix = "claude.ai "
        guard serverName.hasPrefix(prefix) else { return nil }
        return String(serverName.dropFirst(prefix.count))
    }

    /// The MCP tool-name prefix Claude Code uses for a claude.ai connector:
    /// "Atlassian" → "mcp__claude_ai_Atlassian", "Claude Docs" → "mcp__claude_ai_Claude_Docs".
    public static func toolPrefix(connector: String) -> String {
        let normalized = "claude.ai \(connector)".map { ch -> Character in
            ch.isLetter || ch.isNumber || ch == "_" || ch == "-" ? ch : "_"
        }
        return "mcp__" + String(normalized)
    }
}
