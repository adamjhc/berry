import BerryCore
import Foundation

// berryctl — the berry MCP relay (spawned by claude for each bot run) and a small control CLI.

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
let paths = BerryPaths()

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: "--\(name)"), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func die(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

let usage = """
berryctl — control berry from the terminal

  berryctl status                         bots, schedule, alerts
  berryctl run <bot>                      run a bot now
  berryctl chat <bot> <message>           chat with a bot and print its reply
  berryctl alert <bot|berry> <level> <title> [body]   raise a test alert (log|badge|peek|sticky|urgent)
  berryctl alerts                         list active alerts
  berryctl resolve <alert-id> [done|not_important|approve|deny]
  berryctl inject <bot> <source> <type> <summary> [payload-json]   add a test event
  berryctl runs [bot]                     recent runs
  berryctl events <bot>                   recent events
  berryctl findings                       shared findings
  berryctl board <bot> | memory <bot> | role <bot>
  berryctl draft <responsibility>         draft a bot config (prints JSON)
  berryctl create <draft.json>            create a bot from a draft JSON file
  berryctl delete <bot>
  berryctl tool <bot> <tool> [args-json]  call a berry tool as a bot
  berryctl connectors                     detect claude.ai connectors
  berryctl pause | resume

  berryctl mcp --bot <id> --run <id> [--socket <path>]   (internal) MCP stdio relay
"""

// MARK: - MCP relay

func relay() -> Never {
    let socketPath = option("socket") ?? paths.socket.path
    let bot = option("bot") ?? ""
    let run = option("run") ?? ""
    let client: SocketClient
    do {
        client = try SocketClient(path: socketPath, hello: ["mode": "mcp", "bot": .string(bot), "run": .string(run)])
    } catch {
        die("berryctl: berry isn't running (couldn't connect to \(socketPath)): \(error)")
    }
    // socket → stdout
    Thread.detachNewThread {
        while let line = client.readLine() {
            FileHandle.standardOutput.write(Data((line + "\n").utf8))
        }
        exit(0)
    }
    // stdin → socket
    while let line = readLine(strippingNewline: true) {
        if line.isEmpty { continue }
        do { try client.sendLine(line) } catch { exit(0) }
    }
    exit(0)
}

// MARK: - Control

func control(_ message: JSONValue) -> JSONValue {
    do {
        let client = try SocketClient(path: paths.socket.path, hello: ["mode": "ctl"])
        guard let reply = try client.request(message) else { die("berryctl: no reply from berry") }
        return reply
    } catch {
        die("berryctl: berry isn't running (\(error))")
    }
}

func printResult(_ reply: JSONValue) -> Never {
    if reply["ok"]?.bool == true {
        let r = reply["result"] ?? .null
        if let s = r.string { print(s) } else if !r.isNull { print(r.jsonString(pretty: true)) }
        exit(0)
    }
    die("error: \(reply["error"]?.string ?? reply["result"]?.string ?? reply.jsonString())")
}

guard let command = args.first else { print(usage); exit(0) }
let rest = Array(args.dropFirst())

switch command {
case "mcp":
    relay()
case "status", "pause", "resume", "alerts", "findings", "connectors":
    printResult(control(["cmd": .string(command)]))
case "run", "events", "board", "memory", "role", "delete":
    guard let bot = rest.first else { die("usage: berryctl \(command) <bot>") }
    printResult(control(["cmd": .string(command), "bot": .string(bot)]))
case "runs":
    printResult(control(["cmd": "runs", "bot": .string(rest.first ?? "")]))
case "chat":
    guard rest.count >= 2 else { die("usage: berryctl chat <bot> <message>") }
    printResult(control(["cmd": "chat", "bot": .string(rest[0]), "text": .string(rest.dropFirst().joined(separator: " "))]))
case "alert":
    guard rest.count >= 3 else { die("usage: berryctl alert <bot> <level> <title> [body]") }
    printResult(control(["cmd": "alert", "bot": .string(rest[0]), "level": .string(rest[1]), "title": .string(rest[2]),
                         "body": .string(rest.count > 3 ? rest[3] : "")]))
case "resolve":
    guard let id = rest.first.flatMap(Int.init) else { die("usage: berryctl resolve <alert-id> [action]") }
    printResult(control(["cmd": "resolve", "id": .number(Double(id)), "action": .string(rest.count > 1 ? rest[1] : "done")]))
case "inject":
    guard rest.count >= 4 else { die("usage: berryctl inject <bot> <source> <type> <summary> [payload-json]") }
    let payload = rest.count > 4 ? (JSONValue.parse(rest[4]) ?? .string(rest[4])) : .null
    printResult(control(["cmd": "inject", "bot": .string(rest[0]), "source": .string(rest[1]), "type": .string(rest[2]),
                         "summary": .string(rest[3]), "payload": payload]))
case "draft":
    guard !rest.isEmpty else { die("usage: berryctl draft <responsibility>") }
    printResult(control(["cmd": "draft", "text": .string(rest.joined(separator: " "))]))
case "create":
    guard let file = rest.first, let data = FileManager.default.contents(atPath: file), let draft = JSONValue.parse(data) else {
        die("usage: berryctl create <draft.json>")
    }
    printResult(control(["cmd": "create", "draft": draft]))
case "tool":
    guard rest.count >= 2 else { die("usage: berryctl tool <bot> <tool> [args-json]") }
    let a = rest.count > 2 ? (JSONValue.parse(rest[2]) ?? .object([:])) : .object([:])
    printResult(control(["cmd": "tool", "bot": .string(rest[0]), "tool": .string(rest[1]), "args": a]))
case "help", "-h", "--help":
    print(usage)
default:
    die("unknown command \(command)\n\n\(usage)")
}
