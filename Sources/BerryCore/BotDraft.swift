import Foundation

/// A proposed bot configuration, drafted by Claude from the user's description and edited by
/// the user before creation.
public struct BotDraft: Equatable, Sendable {
    public var responsibility: String
    public var title: String
    public var summary: String
    public var model: String
    public var schedule: Schedule
    public var sources: SourcesConfig
    public var capabilities: [Capability]
    public var connectors: [String]
    public var builtinTools: [String]
    public var allowRules: [String]
    public var role: String

    public init(responsibility: String, title: String = "", summary: String = "", model: String = "sonnet",
                schedule: Schedule = .init(), sources: SourcesConfig = .init(), capabilities: [Capability] = [],
                connectors: [String] = [], builtinTools: [String] = BotConfig.defaultBuiltinTools,
                allowRules: [String] = [], role: String = "") {
        self.responsibility = responsibility
        self.title = title
        self.summary = summary
        self.model = model
        self.schedule = schedule
        self.sources = sources
        self.capabilities = capabilities
        self.connectors = connectors
        self.builtinTools = builtinTools
        self.allowRules = allowRules
        self.role = role
    }

    /// Parses Claude's structured output; tolerant of missing/odd fields.
    public static func parse(_ v: JSONValue, responsibility: String) -> BotDraft? {
        guard let title = v["title"]?.string, !title.isEmpty else { return nil }
        var d = BotDraft(responsibility: responsibility)
        d.title = title
        d.summary = v["summary"]?.string ?? responsibility
        d.model = v["model"]?.string ?? "sonnet"
        let every = v["schedule"]?["everyMinutes"]?.int
        d.schedule = Schedule(everyMinutes: every.map { min(max($0, 5), 10080) },
                              dailyAt: (v["schedule"]?["dailyAt"]?.array?.compactMap(\.string) ?? []).filter { Scheduling.parseTime($0) != nil })
        if let g = v["github"] {
            d.sources.github = GitHubSourceConfig(enabled: g["enabled"]?.bool ?? false,
                                                  pollSeconds: max(60, g["pollSeconds"]?.int ?? 120),
                                                  repos: g["repos"]?.array?.compactMap(\.string) ?? [])
        }
        if let s = v["slack"] {
            d.sources.slack = SlackSourceConfig(enabled: s["enabled"]?.bool ?? false,
                                                directMessages: s["directMessages"]?.bool ?? true,
                                                mentions: s["mentions"]?.bool ?? true,
                                                myThreads: s["myThreads"]?.bool ?? true,
                                                ownMessages: s["ownMessages"]?.bool ?? true,
                                                channels: s["channels"]?.array?.compactMap(\.string) ?? [])
        }
        d.capabilities = (v["capabilities"]?.array?.compactMap(\.string) ?? []).compactMap(Capability.init(rawValue:))
        d.connectors = v["connectors"]?.array?.compactMap(\.string) ?? []
        let allowedBuiltins = Set(BotConfig.defaultBuiltinTools)
        d.builtinTools = (v["builtinTools"]?.array?.compactMap(\.string) ?? BotConfig.defaultBuiltinTools).filter { allowedBuiltins.contains($0) }
        d.allowRules = v["allowRules"]?.array?.compactMap(\.string) ?? []
        if d.allowRules.contains(where: { $0.hasPrefix("Bash(") }) && !d.builtinTools.contains("Bash") { d.builtinTools.append("Bash") }
        d.role = v["role"]?.string ?? ""
        return d
    }

    public func config(id: String, berry: String, ordinal: Int) -> BotConfig {
        BotConfig(id: id, berry: berry, ordinal: ordinal, title: title, summary: summary, model: model, enabled: true,
                  schedule: schedule, sources: sources, capabilities: capabilities, connectors: connectors,
                  builtinTools: builtinTools, allowRules: allowRules)
    }
}
