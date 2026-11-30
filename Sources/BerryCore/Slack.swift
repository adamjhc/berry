import Foundation

public struct SlackMessage: Equatable, Sendable {
    public var channel: String
    public var channelType: String     // im, mpim, channel, group
    public var user: String?
    public var text: String
    public var ts: String
    public var threadTs: String?
    public var subtype: String?

    public init(channel: String, channelType: String, user: String?, text: String, ts: String, threadTs: String? = nil, subtype: String? = nil) {
        self.channel = channel
        self.channelType = channelType
        self.user = user
        self.text = text
        self.ts = ts
        self.threadTs = threadTs
        self.subtype = subtype
    }

    public init?(event e: JSONValue) {
        guard e["type"]?.string == "message", let channel = e["channel"]?.string, let ts = e["ts"]?.string else { return nil }
        self.channel = channel
        self.channelType = e["channel_type"]?.string ?? "channel"
        self.user = e["user"]?.string
        self.text = e["text"]?.string ?? ""
        self.ts = ts
        self.threadTs = e["thread_ts"]?.string
        self.subtype = e["subtype"]?.string
    }

    public var threadKey: String { "\(channel):\(threadTs ?? ts)" }
}

public struct SlackContext: Sendable {
    public var selfId: String
    public var groupIds: Set<String>
    public var myThreads: Set<String>

    public init(selfId: String, groupIds: Set<String> = [], myThreads: Set<String> = []) {
        self.selfId = selfId
        self.groupIds = groupIds
        self.myThreads = myThreads
    }
}

public enum SlackFilter {
    static let allowedSubtypes: Set<String?> = [nil, "thread_broadcast", "file_share", "me_message"]

    /// Why this message should reach a bot (empty = it shouldn't).
    public static func reasons(_ m: SlackMessage, context: SlackContext, config: SlackSourceConfig, channelIds: Set<String>) -> [String] {
        guard config.enabled, allowedSubtypes.contains(m.subtype) else { return [] }
        var reasons: [String] = []
        if config.directMessages && (m.channelType == "im" || m.channelType == "mpim") { reasons.append("dm") }
        if config.mentions {
            if m.text.contains("<@\(context.selfId)>") || context.groupIds.contains(where: { m.text.contains("<!subteam^\($0)") }) {
                reasons.append("mention")
            }
        }
        if config.myThreads, m.threadTs != nil, context.myThreads.contains(m.threadKey) { reasons.append("thread") }
        if channelIds.contains(m.channel) { reasons.append("channel") }

        if m.user == context.selfId {
            // Your own messages only matter where the bot is already listening, so it can tell
            // you've handled something. A mention of yourself doesn't count.
            guard config.ownMessages else { return [] }
            let scoped = reasons.filter { $0 != "mention" }
            return scoped.isEmpty ? [] : ["own_message"] + scoped
        }
        return reasons
    }
}

public enum SlackError: Error, LocalizedError {
    case api(String)
    case notConfigured

    public var errorDescription: String? {
        switch self {
        case .api(let e): return "Slack: \(e)"
        case .notConfigured: return "Slack isn't connected. Add your tokens in berry → Settings → Slack."
        }
    }
}

/// Slack Web API with the user token.
public final class SlackAPI: @unchecked Sendable {
    let token: String
    private let session = URLSession(configuration: .ephemeral)
    private let lock = NSLock()
    private var userNames: [String: String] = [:]
    private var channelNames: [String: String] = [:]

    public init(token: String) { self.token = token }

    public func call(_ method: String, _ params: [String: String] = [:], token override: String? = nil, post: Bool = false) async throws -> JSONValue {
        var comps = URLComponents(string: "https://slack.com/api/\(method)")!
        var req: URLRequest
        if post {
            req = URLRequest(url: comps.url!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var body = URLComponents()
            body.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
            req.httpBody = Data((body.percentEncodedQuery ?? "").utf8)
        } else {
            comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
            req = URLRequest(url: comps.url!)
        }
        req.setValue("Bearer \(override ?? token)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await session.data(for: req)
        guard let v = JSONValue.parse(data) else { throw SlackError.api("bad response from \(method)") }
        guard v["ok"]?.bool == true else { throw SlackError.api("\(method): \(v["error"]?.string ?? "unknown error")") }
        return v
    }

    public func authTest() async throws -> (userId: String, team: String) {
        let v = try await call("auth.test")
        return (v["user_id"]?.string ?? "", v["team"]?.string ?? "")
    }

    public func myGroupIds(selfId: String) async -> Set<String> {
        guard let v = try? await call("usergroups.list", ["include_users": "true"]) else { return [] }
        let groups = v["usergroups"]?.array ?? []
        return Set(groups.compactMap { g -> String? in
            let users = g["users"]?.array?.compactMap(\.string) ?? []
            return users.contains(selfId) ? g["id"]?.string : nil
        })
    }

    public func userName(_ id: String?) async -> String {
        guard let id else { return "someone" }
        if let n = lock.withLock({ userNames[id] }) { return n }
        let v = try? await call("users.info", ["user": id])
        let profile = v?["user"]?["profile"]
        let name = profile?["display_name"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            ?? profile?["real_name"]?.string ?? v?["user"]?["name"]?.string ?? id
        lock.withLock { userNames[id] = name }
        return name
    }

    public func channelName(_ id: String) async -> String {
        if let n = lock.withLock({ channelNames[id] }) { return n }
        let v = try? await call("conversations.info", ["channel": id])
        var name = v?["channel"]?["name"]?.string ?? id
        if v?["channel"]?["is_im"]?.bool == true { name = "DM" }
        if v?["channel"]?["is_mpim"]?.bool == true { name = "group DM" }
        lock.withLock { channelNames[id] = name }
        return name
    }

    /// Resolves channel names (with or without #) to ids. Ids pass through.
    public func resolveChannels(_ names: [String]) async -> Set<String> {
        var ids = Set<String>()
        var wanted = Set<String>()
        for n in names {
            let s = n.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            if s.isEmpty { continue }
            if s.range(of: "^[CGD][A-Z0-9]{6,}$", options: .regularExpression) != nil { ids.insert(s) } else { wanted.insert(s.lowercased()) }
        }
        guard !wanted.isEmpty else { return ids }
        var cursor = ""
        for _ in 0..<20 {
            var params = ["types": "public_channel,private_channel", "limit": "1000", "exclude_archived": "true"]
            if !cursor.isEmpty { params["cursor"] = cursor }
            guard let v = try? await call("users.conversations", params) else { break }
            for c in v["channels"]?.array ?? [] {
                if let name = c["name"]?.string?.lowercased(), wanted.contains(name), let id = c["id"]?.string {
                    ids.insert(id)
                    lock.withLock { channelNames[id] = name }
                }
            }
            cursor = v["response_metadata"]?["next_cursor"]?.string ?? ""
            if cursor.isEmpty { break }
        }
        return ids
    }

    public func permalink(channel: String, ts: String) async -> String? {
        try? await call("chat.getPermalink", ["channel": channel, "message_ts": ts])["permalink"]?.string
    }

    public func thread(channel: String, ts: String) async throws -> [JSONValue] {
        let v = try await call("conversations.replies", ["channel": channel, "ts": ts, "limit": "100"])
        return v["messages"]?.array ?? []
    }

    public func history(channel: String, limit: Int) async throws -> [JSONValue] {
        let v = try await call("conversations.history", ["channel": channel, "limit": "\(min(max(limit, 1), 100))"])
        return v["messages"]?.array ?? []
    }

    /// Turns raw messages into readable lines with names.
    public func render(_ messages: [JSONValue]) async -> String {
        var lines: [String] = []
        for m in messages {
            let who = await userName(m["user"]?.string)
            let ts = Double(m["ts"]?.string ?? "") ?? 0
            let when = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: ts))
            lines.append("[\(when)] \(who): \(m["text"]?.string ?? "")")
        }
        return lines.joined(separator: "\n")
    }
}

/// Socket Mode connection (app-level token) delivering user events.
public final class SlackSocket: NSObject, @unchecked Sendable {
    public enum Status: Equatable, Sendable { case disconnected, connecting, connected, failed(String) }

    private let appToken: String
    private let api: SlackAPI
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var stopped = false
    private var attempt = 0
    public var onStatus: (@Sendable (Status) -> Void)?
    public var onEvent: (@Sendable (JSONValue) -> Void)?

    public init(appToken: String, api: SlackAPI) {
        self.appToken = appToken
        self.api = api
    }

    public func start() {
        stopped = false
        Task { await connect() }
    }

    public func stop() {
        stopped = true
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        onStatus?(.disconnected)
    }

    private func connect() async {
        guard !stopped else { return }
        onStatus?(.connecting)
        do {
            let v = try await api.call("apps.connections.open", token: appToken, post: true)
            guard let s = v["url"]?.string, let url = URL(string: s) else { throw SlackError.api("no socket url") }
            let session = URLSession(configuration: .default)
            self.session = session
            let t = session.webSocketTask(with: url)
            task = t
            t.resume()
            attempt = 0
            receive(t)
        } catch {
            onStatus?(.failed(error.localizedDescription))
            scheduleReconnect()
        }
    }

    private func scheduleReconnect() {
        guard !stopped else { return }
        attempt += 1
        let delay = min(300, pow(2, Double(min(attempt, 8))))
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            Task { await self?.connect() }
        }
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            guard let self, t === self.task else { return }
            switch result {
            case .failure(let error):
                if !self.stopped {
                    self.onStatus?(.failed(error.localizedDescription))
                    self.scheduleReconnect()
                }
            case .success(let msg):
                var text = ""
                switch msg {
                case .string(let s): text = s
                case .data(let d): text = String(decoding: d, as: UTF8.self)
                @unknown default: break
                }
                self.handle(text, t)
                self.receive(t)
            }
        }
    }

    private func handle(_ text: String, _ t: URLSessionWebSocketTask) {
        guard let v = JSONValue.parse(text) else { return }
        if let envelope = v["envelope_id"]?.string {
            let ack: JSONValue = ["envelope_id": .string(envelope)]
            t.send(.string(ack.jsonString())) { _ in }
        }
        switch v["type"]?.string {
        case "hello":
            onStatus?(.connected)
        case "disconnect":
            t.cancel(with: .goingAway, reason: nil)
            task = nil
            Task { await connect() }
        case "events_api":
            if let event = v["payload"]?["event"] { onEvent?(event) }
        default:
            break
        }
    }
}

public enum SlackManifest {
    public static let yaml = """
    display_information:
      name: berry
      description: Personal berry bots that watch Slack for you (read-only).
      background_color: "#7a1f5c"
    oauth_config:
      scopes:
        user:
          - channels:history
          - channels:read
          - groups:history
          - groups:read
          - im:history
          - im:read
          - mpim:history
          - mpim:read
          - users:read
          - usergroups:read
    settings:
      event_subscriptions:
        user_events:
          - message.channels
          - message.groups
          - message.im
          - message.mpim
      interactivity:
        is_enabled: false
      org_deploy_enabled: false
      socket_mode_enabled: true
      token_rotation_enabled: false
    """
}
