import Foundation

public struct ToolDef: Sendable {
    public var name: String
    public var description: String
    public var inputSchema: JSONValue

    public init(_ name: String, _ description: String, properties: [String: JSONValue], required: [String] = []) {
        self.name = name
        self.description = description
        self.inputSchema = [
            "type": "object",
            "properties": .object(properties),
            "required": .array(required.map { .string($0) }),
            "additionalProperties": false,
        ]
    }

    var json: JSONValue {
        ["name": .string(name), "description": .string(description), "inputSchema": inputSchema]
    }
}

public struct ToolResult: Sendable {
    public var text: String
    public var isError: Bool

    public init(_ text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }

    public static func error(_ text: String) -> ToolResult { ToolResult(text, isError: true) }

    public static func json(_ value: JSONValue) -> ToolResult { ToolResult(value.jsonString(pretty: true)) }
}

public protocol ToolHost: AnyObject, Sendable {
    func tools(bot: String) async -> [ToolDef]
    func call(bot: String, run: String, tool: String, arguments: JSONValue) async -> ToolResult
}

/// Minimal MCP (JSON-RPC 2.0) server logic for the tools transport.
public enum MCPHandler {
    public static let serverName = "berry"

    public static func handle(_ message: JSONValue, bot: String, run: String, host: ToolHost) async -> JSONValue? {
        let method = message["method"]?.string ?? ""
        let id = message["id"]
        // Notifications get no reply.
        guard let id, !id.isNull else { return nil }

        func ok(_ result: JSONValue) -> JSONValue { ["jsonrpc": "2.0", "id": id, "result": result] }
        func fail(_ code: Int, _ msg: String) -> JSONValue {
            ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(msg)]]
        }

        switch method {
        case "initialize":
            let requested = message["params"]?["protocolVersion"]?.string ?? "2025-06-18"
            return ok([
                "protocolVersion": .string(requested),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": .string(serverName), "version": "1.0.0"],
                "instructions": "berry's tools: how you talk to the user and to other berry bots.",
            ])
        case "ping":
            return ok(.object([:]))
        case "tools/list":
            let tools = await host.tools(bot: bot)
            return ok(["tools": .array(tools.map(\.json))])
        case "tools/call":
            let name = message["params"]?["name"]?.string ?? ""
            let args = message["params"]?["arguments"] ?? .object([:])
            let result = await host.call(bot: bot, run: run, tool: name, arguments: args)
            return ok([
                "content": [["type": "text", "text": .string(result.text)]],
                "isError": .bool(result.isError),
            ])
        case "resources/list":
            return ok(["resources": []])
        case "prompts/list":
            return ok(["prompts": []])
        default:
            return fail(-32601, "Method not found: \(method)")
        }
    }
}
