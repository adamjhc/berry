import Foundation

// MARK: - Bot configuration (config.json)

public struct Schedule: Codable, Equatable, Sendable {
    /// Heartbeat every N minutes. nil = no interval heartbeat.
    public var everyMinutes: Int?
    /// Local times "HH:mm" to run every day.
    public var dailyAt: [String]

    public init(everyMinutes: Int? = 60, dailyAt: [String] = []) {
        self.everyMinutes = everyMinutes
        self.dailyAt = dailyAt
    }

    public var summary: String {
        var parts: [String] = []
        if let m = everyMinutes {
            if m % 1440 == 0 { parts.append("every \(m / 1440)d") }
            else if m % 60 == 0 { parts.append("every \(m / 60)h") }
            else { parts.append("every \(m)m") }
        }
        if !dailyAt.isEmpty { parts.append("daily at \(dailyAt.joined(separator: ", "))") }
        return parts.isEmpty ? "events only" : parts.joined(separator: " + ")
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        everyMinutes = try c.decodeIfPresent(Int.self, forKey: .everyMinutes)
        dailyAt = try c.decodeIfPresent([String].self, forKey: .dailyAt) ?? []
    }
}

public struct GitHubSourceConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var pollSeconds: Int
    /// Optional "owner/repo" allow-list. Empty = all repos.
    public var repos: [String]

    public init(enabled: Bool = false, pollSeconds: Int = 120, repos: [String] = []) {
        self.enabled = enabled
        self.pollSeconds = pollSeconds
        self.repos = repos
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        pollSeconds = max(30, try c.decodeIfPresent(Int.self, forKey: .pollSeconds) ?? 120)
        repos = try c.decodeIfPresent([String].self, forKey: .repos) ?? []
    }
}

public struct SlackSourceConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var directMessages: Bool
    public var mentions: Bool
    public var myThreads: Bool
    public var ownMessages: Bool
    /// Channel names (without #) or IDs whose every message reaches the bot.
    public var channels: [String]

    public init(enabled: Bool = false, directMessages: Bool = true, mentions: Bool = true,
                myThreads: Bool = true, ownMessages: Bool = true, channels: [String] = []) {
        self.enabled = enabled
        self.directMessages = directMessages
        self.mentions = mentions
        self.myThreads = myThreads
        self.ownMessages = ownMessages
        self.channels = channels
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        directMessages = try c.decodeIfPresent(Bool.self, forKey: .directMessages) ?? true
        mentions = try c.decodeIfPresent(Bool.self, forKey: .mentions) ?? true
        myThreads = try c.decodeIfPresent(Bool.self, forKey: .myThreads) ?? true
        ownMessages = try c.decodeIfPresent(Bool.self, forKey: .ownMessages) ?? true
        channels = try c.decodeIfPresent([String].self, forKey: .channels) ?? []
    }
}

public struct SourcesConfig: Codable, Equatable, Sendable {
    public var github: GitHubSourceConfig
    public var slack: SlackSourceConfig

    public init(github: GitHubSourceConfig = .init(), slack: SlackSourceConfig = .init()) {
        self.github = github
        self.slack = slack
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        github = try c.decodeIfPresent(GitHubSourceConfig.self, forKey: .github) ?? .init()
        slack = try c.decodeIfPresent(SlackSourceConfig.self, forKey: .slack) ?? .init()
    }
}

public enum Capability: String, Codable, CaseIterable, Sendable {
    case t3
    case slack

    public var label: String {
        switch self {
        case .t3: return "T3 Code threads"
        case .slack: return "Read Slack threads"
        }
    }
}

public struct BotConfig: Codable, Equatable, Sendable, Identifiable {
    public var id: String              // e.g. "blueberry", "blueberry-2"
    public var berry: String           // roster key, e.g. "blueberry"
    public var ordinal: Int            // 1 for the first Blueberry, 2 for "Blueberry II"
    public var title: String           // e.g. "PR Shepherd"
    public var summary: String         // one line responsibility
    public var model: String
    public var enabled: Bool
    public var schedule: Schedule
    public var sources: SourcesConfig
    public var capabilities: [Capability]
    /// claude.ai connector display names, e.g. "Atlassian" (from "claude.ai Atlassian").
    public var connectors: [String]
    /// Built-in Claude Code tools made available (passed to --tools).
    public var builtinTools: [String]
    /// Extra permission rules passed to --allowedTools, e.g. "Bash(gh pr view:*)".
    public var allowRules: [String]
    public var createdAt: Date

    public init(id: String, berry: String, ordinal: Int, title: String, summary: String,
                model: String = "sonnet", enabled: Bool = true, schedule: Schedule = .init(),
                sources: SourcesConfig = .init(), capabilities: [Capability] = [], connectors: [String] = [],
                builtinTools: [String] = BotConfig.defaultBuiltinTools, allowRules: [String] = [],
                createdAt: Date = Date()) {
        self.id = id
        self.berry = berry
        self.ordinal = ordinal
        self.title = title
        self.summary = summary
        self.model = model
        self.enabled = enabled
        self.schedule = schedule
        self.sources = sources
        self.capabilities = capabilities
        self.connectors = connectors
        self.builtinTools = builtinTools
        self.allowRules = allowRules
        self.createdAt = createdAt
    }

    public static let defaultBuiltinTools = ["Read", "Grep", "Glob", "WebFetch", "WebSearch", "Bash"]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        berry = try c.decode(String.self, forKey: .berry)
        ordinal = try c.decodeIfPresent(Int.self, forKey: .ordinal) ?? 1
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Berry bot"
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? "sonnet"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        schedule = try c.decodeIfPresent(Schedule.self, forKey: .schedule) ?? .init()
        sources = try c.decodeIfPresent(SourcesConfig.self, forKey: .sources) ?? .init()
        capabilities = (try? c.decodeIfPresent([Capability].self, forKey: .capabilities)) ?? []
        connectors = try c.decodeIfPresent([String].self, forKey: .connectors) ?? []
        builtinTools = try c.decodeIfPresent([String].self, forKey: .builtinTools) ?? BotConfig.defaultBuiltinTools
        allowRules = try c.decodeIfPresent([String].self, forKey: .allowRules) ?? []
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    public var displayName: String { Roster.displayName(berry: berry, ordinal: ordinal) }
}

// MARK: - App settings (settings.json)

public struct AppSettings: Codable, Equatable, Sendable {
    public var pausedAll: Bool
    public var launchAtLogin: Bool
    public var claudePath: String?
    public var ghPath: String?
    public var t3Path: String?
    public var knownConnectors: [String]

    public init(pausedAll: Bool = false, launchAtLogin: Bool = true, claudePath: String? = nil,
                ghPath: String? = nil, t3Path: String? = nil, knownConnectors: [String] = []) {
        self.pausedAll = pausedAll
        self.launchAtLogin = launchAtLogin
        self.claudePath = claudePath
        self.ghPath = ghPath
        self.t3Path = t3Path
        self.knownConnectors = knownConnectors
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pausedAll = try c.decodeIfPresent(Bool.self, forKey: .pausedAll) ?? false
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? true
        claudePath = try c.decodeIfPresent(String.self, forKey: .claudePath)
        ghPath = try c.decodeIfPresent(String.self, forKey: .ghPath)
        t3Path = try c.decodeIfPresent(String.self, forKey: .t3Path)
        knownConnectors = try c.decodeIfPresent([String].self, forKey: .knownConnectors) ?? []
    }
}

// MARK: - Alerts

public enum AlertLevel: Int, Codable, CaseIterable, Comparable, Sendable {
    case log = 1, badge = 2, peek = 3, sticky = 4, urgent = 5

    public static func < (a: AlertLevel, b: AlertLevel) -> Bool { a.rawValue < b.rawValue }

    public var name: String {
        switch self {
        case .log: return "log"
        case .badge: return "badge"
        case .peek: return "peek"
        case .sticky: return "sticky"
        case .urgent: return "urgent"
        }
    }

    public init?(name: String) {
        guard let l = AlertLevel.allCases.first(where: { $0.name == name.lowercased() }) else { return nil }
        self = l
    }

    public var popsOut: Bool { self >= .peek }
    public var needsYou: Bool { self >= .sticky }
}

public enum AlertKind: String, Codable, Sendable {
    case notice        // from notify()
    case approval      // request_approval()
    case roleProposal  // propose_role_edit()
    case system        // berry itself (errors, rate limits)
}

public enum AlertState: String, Codable, Sendable {
    case active, snoozed, resolved
}

public struct Alert: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var botId: String
    public var level: AlertLevel
    public var kind: AlertKind
    public var title: String
    public var body: String
    public var url: String?
    public var refId: Int64?        // approval id / proposal id
    public var state: AlertState
    public var resolution: String?
    public var createdAt: Date
    public var snoozedUntil: Date?
    public var resolvedAt: Date?
}

// MARK: - Runs, events, findings

public enum RunTrigger: String, Codable, Sendable {
    case heartbeat, events, manual, chat, approval, first
}

public enum RunStatus: String, Codable, Sendable {
    case running, succeeded, failed, rateLimited, cancelled
}

public struct RunRecord: Identifiable, Equatable, Sendable {
    public var id: String
    public var botId: String
    public var trigger: RunTrigger
    public var status: RunStatus
    public var startedAt: Date
    public var endedAt: Date?
    public var summary: String?
    public var error: String?
    public var costUSD: Double?
    public var eventCount: Int
}

public struct BotEvent: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var botId: String
    public var source: String       // "github", "slack", "approval"
    public var type: String         // "review_comment", "message", ...
    public var summary: String
    public var payload: JSONValue
    public var createdAt: Date
    public var runId: String?
}

public struct Finding: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var botId: String
    public var title: String
    public var body: String
    public var url: String?
    public var importance: String   // low / normal / high
    public var tags: [String]
    public var createdAt: Date
    public var expiresAt: Date?
}

public enum ApprovalStatus: String, Codable, Sendable {
    case pending, approved, denied
}

public struct Approval: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var botId: String
    public var kind: String          // t3_start_thread / t3_send_message / other
    public var summary: String
    public var details: String
    public var payload: JSONValue
    public var status: ApprovalStatus
    public var result: String?
    public var createdAt: Date
}

public struct RoleProposal: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var botId: String
    public var newRole: String
    public var reason: String
    public var status: ApprovalStatus
    public var createdAt: Date
}

public struct ChatMessage: Identifiable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case user, bot, tool, error }
    public var id: Int64
    public var botId: String
    public var role: Role
    public var text: String
    public var createdAt: Date
}

public struct BoardItem: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(rank)-\(title)" }
    public var rank: Int
    public var title: String
    public var reason: String?
    public var url: String?

    public init(rank: Int, title: String, reason: String? = nil, url: String? = nil) {
        self.rank = rank
        self.title = title
        self.reason = reason
        self.url = url
    }
}

public struct Board: Codable, Equatable, Sendable {
    public var title: String
    public var items: [BoardItem]
    public var note: String?
    public var updatedAt: Date

    public init(title: String, items: [BoardItem], note: String? = nil, updatedAt: Date = Date()) {
        self.title = title
        self.items = items
        self.note = note
        self.updatedAt = updatedAt
    }
}
