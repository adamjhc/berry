import Foundation
import Observation

public struct BotRuntime: Equatable, Sendable {
    public var runningRunId: String?
    public var runningSince: Date?
    public var runningTrigger: RunTrigger?
    public var lastStatus: RunStatus?
    public var lastRunAt: Date?
    public var lastSummary: String?
    public var lastError: String?
    public var nextWake: Date?
    public var pendingEvents: Int = 0
    public var sourceError: String?
    public var runsToday: Int = 0

    public var isRunning: Bool { runningRunId != nil }

    public init() {}
}

public enum SlackStatus: Equatable, Sendable {
    case off, notConfigured, connecting, connected(team: String), failed(String)

    public var label: String {
        switch self {
        case .off: return "Not in use (no bot listens to Slack)"
        case .notConfigured: return "Not connected"
        case .connecting: return "Connecting…"
        case .connected(let team): return "Connected to \(team)"
        case .failed(let e): return "Error: \(e)"
        }
    }
}

public enum EngineError: Error, LocalizedError {
    case claudeMissing, draftFailed(String), unknownBot(String)

    public var errorDescription: String? {
        switch self {
        case .claudeMissing: return "Couldn't find the `claude` CLI. Install Claude Code and log in, or set its path in berry's settings."
        case .draftFailed(let m): return "Couldn't draft the bot: \(m)"
        case .unknownBot(let id): return "No bot called \(id)"
        }
    }
}

/// The orchestrator: owns bots, schedules runs, serves the berry MCP tools and the control socket.
@MainActor
@Observable
public final class Engine: ToolHost {
    public let paths: BerryPaths
    @ObservationIgnored public let store: Store
    @ObservationIgnored public let playbooks: Playbooks

    public private(set) var settings: AppSettings
    public private(set) var tools: ToolEnvironment?
    public private(set) var bots: [BotConfig] = []
    public private(set) var runtime: [String: BotRuntime] = [:]
    public private(set) var activeAlerts: [Alert] = []
    public private(set) var boards: [String: Board] = [:]
    public private(set) var rateLimitWarning: String?
    public private(set) var slackStatus: SlackStatus = .notConfigured
    public private(set) var liveItems: [String: [StreamItem]] = [:]
    public private(set) var chatLive: [String: [StreamItem]] = [:]
    public private(set) var chatBusy: Set<String> = []
    public private(set) var pendingRoleProposals: [String: RoleProposal] = [:]
    /// Bumped whenever store-backed lists (runs, chat, findings, history) change.
    public private(set) var revision = 0
    public private(set) var started = false

    /// Called for every new or re-surfaced alert at badge level or above.
    @ObservationIgnored public var onNewAlert: ((Alert) -> Void)?
    /// Called when the user asks to open the chat for a bot (e.g. "Reply" on an alert).
    @ObservationIgnored public var onOpenBot: ((String, String?) -> Void)?

    @ObservationIgnored private var processes: [String: ClaudeProcess] = [:]
    @ObservationIgnored private var chatProcesses: [String: ClaudeProcess] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var server: SocketServer?
    @ObservationIgnored private var githubLastPoll: [String: Date] = [:]
    @ObservationIgnored private var githubFetchInFlight = false
    @ObservationIgnored private var slackAPI: SlackAPI?
    @ObservationIgnored private var slackSocket: SlackSocket?
    @ObservationIgnored private var slackContext: SlackContext?
    @ObservationIgnored private var slackTeam = ""
    @ObservationIgnored private var slackChannelIds: [String: Set<String>] = [:]
    @ObservationIgnored private var t3Client: T3Client?
    @ObservationIgnored private var tickCount = 0
    @ObservationIgnored private var missingClaudeWarned = false

    public init(paths: BerryPaths = BerryPaths()) throws {
        self.paths = paths
        try paths.ensure()
        store = try Store(path: paths.database.path)
        playbooks = Playbooks(paths: paths)
        if let data = try? Data(contentsOf: paths.settings), let s = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = s
        } else {
            settings = AppSettings()
        }
    }

    // MARK: - Lifecycle

    public func start() async {
        guard !started else { return }
        started = true
        playbooks.ensureRepo()
        store.markInterruptedRuns()
        tools = await ToolEnvironment.resolve(overrides: settings)
        if let tools { t3Client = T3Client(t3: tools.t3, environment: tools.processEnvironment) }
        reloadBots()
        refreshAlerts()
        startServer()
        configureSlack()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    public func shutdown() {
        timer?.invalidate()
        for p in processes.values { p.cancel() }
        for p in chatProcesses.values { p.cancel() }
        slackSocket?.stop()
        server?.stop()
    }

    public func refreshToolPaths() async {
        tools = await ToolEnvironment.resolve(overrides: settings)
        if let tools { t3Client = T3Client(t3: tools.t3, environment: tools.processEnvironment) }
        missingClaudeWarned = false
    }

    public var berryctlPath: String {
        if let env = ProcessInfo.processInfo.environment["BERRYCTL_PATH"], !env.isEmpty { return env }
        let dir = Bundle.main.executableURL?.deletingLastPathComponent() ?? URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        return dir.appendingPathComponent("berryctl").path
    }

    // MARK: - Settings

    public func updateSettings(_ change: (inout AppSettings) -> Void) {
        var s = settings
        change(&s)
        guard s != settings else { return }
        let pathsChanged = s.claudePath != settings.claudePath || s.ghPath != settings.ghPath || s.t3Path != settings.t3Path
        settings = s
        if let data = try? JSONEncoder().encode(s) { try? data.write(to: paths.settings) }
        if pathsChanged { Task { await refreshToolPaths() } }
        updateRuntimeInfo()
    }

    public func setPausedAll(_ paused: Bool) {
        updateSettings { $0.pausedAll = paused }
        if !paused { tick() }
    }

    // MARK: - Bots

    public func reloadBots() {
        bots = playbooks.loadAll()
        boards = [:]
        pendingRoleProposals = [:]
        for b in bots {
            if let board = store.getJSON("bot:\(b.id):board", as: Board.self) { boards[b.id] = board }
            if let p = store.pendingRoleProposal(bot: b.id) { pendingRoleProposals[b.id] = p }
        }
        updateRuntimeInfo()
        revision += 1
    }

    public func bot(_ id: String) -> BotConfig? { bots.first { $0.id == id } }

    public func createBot(from draft: BotDraft) throws -> BotConfig {
        let pick = Roster.assign(existing: bots.map { ($0.berry, $0.ordinal) })
        var id = Roster.botId(berry: pick.berry, ordinal: pick.ordinal)
        var ordinal = pick.ordinal
        while FileManager.default.fileExists(atPath: paths.botDir(id).path) {
            ordinal += 1
            id = Roster.botId(berry: pick.berry, ordinal: ordinal)
        }
        let config = draft.config(id: id, berry: pick.berry, ordinal: ordinal)
        let role = draft.role.isEmpty ? "# \(draft.title)\n\n\(draft.summary)\n" : draft.role
        try playbooks.create(config, role: role)
        reloadBots()
        if config.sources.slack.enabled || config.capabilities.contains(.slack) { configureSlack() }
        tick()
        return config
    }

    public func updateBot(_ config: BotConfig) {
        guard let old = bot(config.id), old != config else { return }
        playbooks.saveConfig(config)
        reloadBots()
        if old.sources.slack != config.sources.slack || old.capabilities != config.capabilities || old.enabled != config.enabled {
            configureSlack()
        }
        if old.schedule != config.schedule { store.set("bot:\(config.id):wakeOverride", nil) }
        tick()
    }

    public func setEnabled(_ id: String, _ enabled: Bool) {
        guard var b = bot(id) else { return }
        b.enabled = enabled
        updateBot(b)
    }

    public func deleteBot(_ id: String) {
        guard let b = bot(id) else { return }
        processes[id]?.cancel()
        chatProcesses[id]?.cancel()
        playbooks.delete(id, name: b.displayName)
        store.deleteBotData(bot: id)
        githubLastPoll[id] = nil
        reloadBots()
        refreshAlerts()
        configureSlack()
    }

    public func runNow(_ id: String) {
        guard let b = bot(id), processes[id] == nil else { return }
        startRun(b, trigger: .manual, events: store.pendingEvents(bot: id))
    }

    public func cancelRun(_ id: String) {
        processes[id]?.cancel()
    }

    public func role(_ id: String) -> String { playbooks.role(id) }
    public func memory(_ id: String) -> String { playbooks.memory(id) }

    public func saveRole(_ id: String, _ text: String) {
        guard let b = bot(id), text != playbooks.role(id) else { return }
        playbooks.writeRole(id, text, message: "\(b.displayName): role edited by you")
        revision += 1
    }

    public func saveMemory(_ id: String, _ text: String) {
        guard let b = bot(id), text != playbooks.memory(id) else { return }
        playbooks.writeMemory(id, text, message: "\(b.displayName): memory edited by you")
        revision += 1
    }

    public func revertPlaybook(_ id: String, to sha: String) -> Bool {
        guard let b = bot(id) else { return false }
        let ok = playbooks.revert(id, to: sha, name: b.displayName)
        revision += 1
        return ok
    }

    // MARK: - Drafting

    public func draftBot(_ responsibility: String) async throws -> BotDraft {
        guard let claude = tools?.claude, let env = tools?.processEnvironment else { throw EngineError.claudeMissing }
        let inv = ClaudeInvocation(model: "sonnet", prompt: Prompts.draft(responsibility: responsibility, connectors: settings.knownConnectors, existing: bots),
                                   strictMCP: true, builtinTools: [], jsonSchema: Prompts.draftSchema, outputFormat: "json")
        let outcome = await ClaudeProcess().run(claude: claude, invocation: inv, cwd: paths.root, environment: env, transcript: nil) { _ in }
        guard outcome.status == .succeeded else {
            if outcome.status == .rateLimited { noteRateLimit(outcome.error) }
            throw EngineError.draftFailed(outcome.error ?? "claude failed")
        }
        guard let v = JSONValue.parse(outcome.resultText) ?? Self.extractJSON(outcome.resultText),
              let draft = BotDraft.parse(v, responsibility: responsibility) else {
            throw EngineError.draftFailed("unexpected output: \(outcome.resultText.prefix(300))")
        }
        return draft
    }

    static func extractJSON(_ text: String) -> JSONValue? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return JSONValue.parse(String(text[start...end]))
    }

    /// Asks `claude` which claude.ai connectors the logged-in account has. The process is stopped
    /// as soon as it reports its MCP servers, before any model call.
    @discardableResult
    public func probeConnectors() async -> [String] {
        guard let claude = tools?.claude, let env = tools?.processEnvironment else { return settings.knownConnectors }
        let proc = ClaudeProcess()
        let inv = ClaudeInvocation(model: "haiku", prompt: "Reply with OK.", strictMCP: false, builtinTools: [])
        let outcome = await proc.run(claude: claude, invocation: inv, cwd: paths.root, environment: env, transcript: nil) { item in
            if case .initInfo = item { proc.cancel() }
        }
        let found = outcome.mcpServers.compactMap(Connectors.displayName).sorted()
        if !outcome.mcpServers.isEmpty { updateSettings { $0.knownConnectors = found } }
        return found
    }

    // MARK: - Scheduling

    func lastHeartbeat(_ id: String) -> Date? { store.get("bot:\(id):lastHeartbeat").flatMap(Double.init).map { Date(timeIntervalSince1970: $0) } }
    func setLastHeartbeat(_ id: String, _ d: Date) { store.set("bot:\(id):lastHeartbeat", String(d.timeIntervalSince1970)) }
    func wakeOverride(_ id: String) -> Date? { store.get("bot:\(id):wakeOverride").flatMap(Double.init).map { Date(timeIntervalSince1970: $0) } }
    func lastStatus(_ id: String) -> RunStatus? { store.get("bot:\(id):lastStatus").flatMap(RunStatus.init(rawValue:)) }

    func nextWake(_ b: BotConfig, now: Date = Date()) -> Date? {
        if let o = wakeOverride(b.id) { return o }
        return Scheduling.nextHeartbeat(schedule: b.schedule, last: lastHeartbeat(b.id), now: now)
    }

    public func tick() {
        tickCount += 1
        for a in store.unsnoozeDue() { onNewAlert?(a) }
        if tickCount % 6 == 0, playbooks.commitExternalEdits() { revision += 1 }
        refreshAlerts()
        guard !settings.pausedAll else { updateRuntimeInfo(); return }
        pollGitHubIfDue()
        let now = Date()
        for b in bots where b.enabled {
            let due = nextWake(b, now: now).map { now >= $0 } ?? false
            if processes[b.id] != nil {
                if due { setLastHeartbeat(b.id, now); store.set("bot:\(b.id):wakeOverride", nil) }  // skipped
                continue
            }
            let pending = store.pendingEvents(bot: b.id)
            if due {
                let first = lastHeartbeat(b.id) == nil
                setLastHeartbeat(b.id, now)
                store.set("bot:\(b.id):wakeOverride", nil)
                startRun(b, trigger: first ? .first : .heartbeat, events: pending)
            } else if !pending.isEmpty && lastStatus(b.id) != .rateLimited {
                let trigger: RunTrigger = pending.allSatisfy { $0.source == "approval" } ? .approval : .events
                startRun(b, trigger: trigger, events: pending)
            }
        }
        updateRuntimeInfo()
    }

    func updateRuntimeInfo() {
        let todayStart = Calendar.current.startOfDay(for: Date())
        let counts = store.runCounts(since: todayStart)
        var next: [String: BotRuntime] = [:]
        for b in bots {
            var rt = runtime[b.id] ?? BotRuntime()
            rt.nextWake = b.enabled && !settings.pausedAll ? nextWake(b) : nil
            rt.pendingEvents = store.pendingEvents(bot: b.id).count
            rt.lastStatus = lastStatus(b.id)
            rt.runsToday = counts[b.id] ?? 0
            if rt.lastRunAt == nil, let last = store.runs(bot: b.id, limit: 5).first(where: { $0.trigger != .chat && $0.status != .running }) {
                rt.lastRunAt = last.endedAt ?? last.startedAt
                rt.lastSummary = last.summary
                rt.lastError = last.error
            }
            next[b.id] = rt
        }
        if next != runtime { runtime = next }
    }

    // MARK: - Runs

    func baseInvocation(for b: BotConfig, runId: String, system: String, prompt: String, session: ClaudeInvocation.Session) -> ClaudeInvocation {
        let mcp: JSONValue = ["mcpServers": ["berry": [
            "type": "stdio",
            "command": .string(berryctlPath),
            "args": ["mcp", "--socket", .string(paths.socket.path), "--bot", .string(b.id), "--run", .string(runId)],
        ]]]
        var allowed = ["mcp__berry"]
        allowed += b.connectors.map { Connectors.toolPrefix(connector: $0) }
        allowed += b.allowRules
        for t in ["WebFetch", "WebSearch"] where b.builtinTools.contains(t) { allowed.append(t) }
        let disallowed = b.connectors.isEmpty ? [] : settings.knownConnectors.filter { !b.connectors.contains($0) }.map { Connectors.toolPrefix(connector: $0) }
        return ClaudeInvocation(model: b.model, systemAppend: system, prompt: prompt, session: session, mcpConfig: mcp,
                                strictMCP: b.connectors.isEmpty, builtinTools: b.builtinTools, allowedTools: allowed,
                                disallowedTools: disallowed)
    }

    func startRun(_ b: BotConfig, trigger: RunTrigger, events: [BotEvent]) {
        guard let claude = tools?.claude, let env = tools?.processEnvironment else {
            if !missingClaudeWarned {
                missingClaudeWarned = true
                addAlert(bot: b.id, level: .sticky, kind: .system, title: "berry can't find the claude CLI",
                         body: EngineError.claudeMissing.localizedDescription, url: nil)
            }
            return
        }
        let runId = Self.shortId()
        store.insertRun(RunRecord(id: runId, botId: b.id, trigger: trigger, status: .running, startedAt: Date(), eventCount: events.count))
        store.claimEvents(ids: events.map(\.id), run: runId)
        let proc = ClaudeProcess()
        processes[b.id] = proc
        var rt = runtime[b.id] ?? BotRuntime()
        rt.runningRunId = runId
        rt.runningSince = Date()
        rt.runningTrigger = trigger
        runtime[b.id] = rt
        liveItems[b.id] = []
        revision += 1

        let others = bots
        let inv = baseInvocation(for: b, runId: runId,
                                 system: Prompts.autonomous(bot: b, role: playbooks.role(b.id), memory: playbooks.memory(b.id), others: others),
                                 prompt: Prompts.trigger(trigger, events: events), session: .fresh(id: UUID().uuidString))
        let cwd = paths.botWorkDir(b.id)
        try? FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let transcript = paths.runTranscript(bot: b.id, run: runId)
        let botId = b.id
        Task {
            let outcome = await proc.run(claude: claude, invocation: inv, cwd: cwd, environment: env, transcript: transcript) { item in
                Task { @MainActor [weak self] in self?.appendLive(botId, item) }
            }
            self.finishRun(botId: botId, runId: runId, outcome: outcome)
        }
    }

    func appendLive(_ botId: String, _ item: StreamItem) {
        switch item {
        case .text, .toolUse, .toolResult: liveItems[botId, default: []].append(item)
        default: break
        }
    }

    func finishRun(botId: String, runId: String, outcome: ClaudeOutcome) {
        processes[botId] = nil
        store.finishRun(id: runId, status: outcome.status, summary: outcome.resultText.isEmpty ? nil : String(outcome.resultText.prefix(4000)),
                        error: outcome.error, cost: outcome.cost)
        store.set("bot:\(botId):lastStatus", outcome.status.rawValue)
        learnConnectors(outcome.mcpServers)
        var rt = runtime[botId] ?? BotRuntime()
        rt.runningRunId = nil
        rt.runningSince = nil
        rt.runningTrigger = nil
        rt.lastRunAt = Date()
        rt.lastSummary = outcome.resultText
        rt.lastError = outcome.error
        runtime[botId] = rt
        let name = bot(botId)?.displayName ?? botId
        switch outcome.status {
        case .rateLimited:
            store.releaseEvents(run: runId)   // retried on the next heartbeat
            noteRateLimit(outcome.error)
            addAlert(bot: botId, level: .log, kind: .system, title: "\(name) hit the Claude usage limit",
                     body: outcome.error ?? "", url: nil)
        case .failed:
            addAlert(bot: botId, level: .badge, kind: .system, title: "\(name)'s run failed",
                     body: outcome.error ?? "Unknown error", url: nil)
        case .succeeded:
            rateLimitWarning = nil
        default:
            break
        }
        revision += 1
        tick()
    }

    func noteRateLimit(_ message: String?) {
        rateLimitWarning = message?.isEmpty == false ? message : "Claude usage limit reached"
    }

    func learnConnectors(_ servers: [String]) {
        let found = servers.compactMap(Connectors.displayName)
        guard !found.isEmpty else { return }
        let merged = Array(Set(settings.knownConnectors).union(found)).sorted()
        if merged != settings.knownConnectors { updateSettings { $0.knownConnectors = merged } }
    }

    static func stableHash(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    static func shortId() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date()) + "-" + String(UUID().uuidString.prefix(6)).lowercased()
    }

    // MARK: - Chat

    public func chatMessages(_ id: String) -> [ChatMessage] { store.chat(bot: id) }

    public func resetChat(_ id: String) {
        chatProcesses[id]?.cancel()
        store.clearChat(bot: id)
        store.set("bot:\(id):chatSession", nil)
        store.set("bot:\(id):chatHash", nil)
        chatLive[id] = nil
        revision += 1
    }

    public func sendChat(_ id: String, _ text: String) {
        Task { _ = await chat(id, text) }
    }

    /// Sends a chat message and waits for the reply.
    @discardableResult
    public func chat(_ id: String, _ text: String) async -> String {
        guard let b = bot(id) else { return "No such bot" }
        guard let claude = tools?.claude, let env = tools?.processEnvironment else {
            store.addChat(bot: id, role: .error, text: EngineError.claudeMissing.localizedDescription)
            revision += 1
            return EngineError.claudeMissing.localizedDescription
        }
        guard !chatBusy.contains(id) else { return "Still replying to your last message." }
        store.addChat(bot: id, role: .user, text: text)
        chatBusy.insert(id)
        chatLive[id] = []
        revision += 1

        let role = playbooks.role(id), memory = playbooks.memory(id)
        let hash = Self.stableHash(role + "\u{0}" + memory)
        var attempt = 0
        var outcome: ClaudeOutcome
        let runId = "chat-" + Self.shortId()
        store.insertRun(RunRecord(id: runId, botId: id, trigger: .chat, status: .running, startedAt: Date(), eventCount: 0))
        repeat {
            attempt += 1
            let sessionKey = "bot:\(id):chatSession"
            var prompt = text
            let session: ClaudeInvocation.Session
            if let existing = store.get(sessionKey) {
                session = .resume(id: existing)
                if store.get("bot:\(id):chatHash") != hash {
                    prompt = """
                    [berry: your playbook changed since this conversation started. Current version follows.]
                    <role.md>
                    \(role)
                    </role.md>
                    <memory.md>
                    \(memory)
                    </memory.md>

                    \(text)
                    """
                }
            } else {
                let s = UUID().uuidString
                store.set(sessionKey, s)
                session = .fresh(id: s)
            }
            store.set("bot:\(id):chatHash", hash)
            let inv = baseInvocation(for: b, runId: runId, system: Prompts.chat(bot: b, role: role, memory: memory, others: bots),
                                     prompt: prompt, session: session)
            let proc = ClaudeProcess()
            chatProcesses[id] = proc
            let cwd = paths.botWorkDir(id)
            try? FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
            outcome = await proc.run(claude: claude, invocation: inv, cwd: cwd, environment: env,
                                     transcript: paths.runTranscript(bot: id, run: "\(runId)-\(attempt)")) { item in
                Task { @MainActor [weak self] in
                    switch item {
                    case .text, .toolUse, .toolResult: self?.chatLive[id, default: []].append(item)
                    default: break
                    }
                }
            }
            chatProcesses[id] = nil
            // A resumed session that no longer exists: start a fresh one once.
            if outcome.status == .failed, case .resume = session, attempt == 1,
               (outcome.error ?? "").lowercased().contains("conversation") || (outcome.error ?? "").lowercased().contains("session") {
                store.set(sessionKey, nil)
                continue
            }
            break
        } while attempt < 2

        // Keep a compact trace of what the bot did with its berry tools.
        for item in chatLive[id] ?? [] {
            if case .toolUse(let name, let input) = item, name.hasPrefix("mcp__berry__") {
                let tool = String(name.dropFirst("mcp__berry__".count))
                store.addChat(bot: id, role: .tool, text: "\(tool): \(input.prefix(200))")
            }
        }
        let reply: String
        switch outcome.status {
        case .succeeded:
            reply = outcome.resultText
            store.addChat(bot: id, role: .bot, text: reply)
            rateLimitWarning = nil
        case .rateLimited:
            noteRateLimit(outcome.error)
            reply = "I've hit your Claude usage limit. \(outcome.error ?? "")"
            store.addChat(bot: id, role: .error, text: reply)
        case .cancelled:
            reply = "Stopped."
            store.addChat(bot: id, role: .error, text: reply)
        default:
            reply = outcome.error ?? "Something went wrong."
            store.addChat(bot: id, role: .error, text: reply)
        }
        store.finishRun(id: runId, status: outcome.status, summary: String(outcome.resultText.prefix(2000)), error: outcome.error, cost: outcome.cost)
        learnConnectors(outcome.mcpServers)
        chatBusy.remove(id)
        chatLive[id] = nil
        revision += 1
        return reply
    }

    public func stopChat(_ id: String) { chatProcesses[id]?.cancel() }

    // MARK: - Alerts

    func refreshAlerts() {
        let a = store.activeAlerts()
        if a != activeAlerts { activeAlerts = a }
    }

    @discardableResult
    public func addAlert(bot: String, level: AlertLevel, kind: AlertKind, title: String, body: String, url: String?, refId: Int64? = nil) -> Alert? {
        let id = store.addAlert(bot: bot, level: level, kind: kind, title: title, body: body, url: url, refId: refId)
        refreshAlerts()
        revision += 1
        guard let alert = store.alert(id: id) else { return nil }
        if level >= .badge { onNewAlert?(alert) }
        return alert
    }

    public func resolveAlert(_ id: Int64, _ resolution: String = "done") {
        store.resolveAlert(id: id, resolution: resolution)
        refreshAlerts()
        revision += 1
    }

    public func clearBadges() {
        for a in activeAlerts where a.level == .badge { store.resolveAlert(id: a.id, resolution: "seen") }
        refreshAlerts()
    }

    public func snoozeAlert(_ id: Int64, hours: Double = 1) {
        store.snoozeAlert(id: id, until: Date().addingTimeInterval(hours * 3600))
        refreshAlerts()
    }

    /// "Not important": resolves the alert and teaches the bot.
    public func markNotImportant(_ id: Int64) {
        guard let a = store.alert(id: id), let b = bot(a.botId) else { resolveAlert(id, "not important"); return }
        resolveAlert(id, "not important")
        let excerpt = a.body.isEmpty ? "" : " (\(a.body.prefix(160)))"
        playbooks.appendLesson(b.id, "The user marked a \(a.level.name) alert as not important: “\(a.title)”\(excerpt). Notify less, or not at all, for things like this.",
                               message: "\(b.displayName) learned: “\(a.title.prefix(60))” wasn't important")
        revision += 1
    }

    public func replyToAlert(_ id: Int64) {
        guard let a = store.alert(id: id) else { return }
        onOpenBot?(a.botId, "About your alert “\(a.title)”: ")
    }

    // MARK: - Approvals and role proposals

    public func approval(_ id: Int64) -> Approval? { store.approval(id: id) }
    public func roleProposal(_ id: Int64) -> RoleProposal? { store.roleProposal(id: id) }

    public func decideApproval(_ approvalId: Int64, approve: Bool) {
        guard let ap = store.approval(id: approvalId), ap.status == .pending else { return }
        Task {
            var result: String? = nil
            var status: ApprovalStatus = approve ? .approved : .denied
            if approve {
                do {
                    switch ap.kind {
                    case "t3_start_thread":
                        guard let t3 = t3Client else { throw ShellError.notFound("t3") }
                        result = try await t3.start(project: ap.payload["project"]?.string ?? "", message: ap.payload["message"]?.string ?? ap.summary,
                                                    title: ap.payload["title"]?.string)
                    case "t3_send_message":
                        guard let t3 = t3Client else { throw ShellError.notFound("t3") }
                        result = try await t3.send(thread: ap.payload["thread_id"]?.string ?? "", message: ap.payload["message"]?.string ?? ap.summary)
                    default:
                        result = "Approved. Go ahead."
                    }
                } catch {
                    result = "Approved, but berry couldn't do it: \(error.localizedDescription)"
                    status = .approved
                }
            } else {
                result = "Denied by the user."
            }
            store.setApproval(id: approvalId, status: status, result: result)
            store.resolveAlerts(kind: .approval, refId: approvalId, resolution: approve ? "approved" : "denied")
            store.addEvent(bot: ap.botId, source: "approval", type: approve ? "approved" : "denied",
                           summary: "\(approve ? "Approved" : "Denied"): \(ap.summary)",
                           payload: ["approval_id": .number(Double(approvalId)), "kind": .string(ap.kind), "summary": .string(ap.summary),
                                     "approved": .bool(approve), "result": .string(result ?? ""), "request": ap.payload])
            refreshAlerts()
            revision += 1
            tick()
        }
    }

    public func decideRoleProposal(_ proposalId: Int64, approve: Bool, editedRole: String? = nil) {
        guard let p = store.roleProposal(id: proposalId), p.status == .pending, let b = bot(p.botId) else { return }
        if approve {
            playbooks.writeRole(b.id, editedRole ?? p.newRole, message: "\(b.displayName): role updated — \(p.reason.prefix(120))")
        }
        store.setRoleProposal(id: proposalId, status: approve ? .approved : .denied)
        store.resolveAlerts(kind: .roleProposal, refId: proposalId, resolution: approve ? "approved" : "denied")
        // No wake-up: the bot reads its (possibly new) role on its next run anyway.
        if !approve {
            playbooks.appendLesson(b.id, "The user declined a proposed role change (\(p.reason.prefix(160))). Don't re-propose it unless they ask.",
                                   message: "\(b.displayName) learned: role change declined")
        }
        pendingRoleProposals[b.id] = nil
        refreshAlerts()
        revision += 1
    }

    // MARK: - GitHub source

    func pollGitHubIfDue() {
        let ghBots = bots.filter { $0.enabled && $0.sources.github.enabled }
        guard !ghBots.isEmpty, !githubFetchInFlight, let gh = tools?.gh, let env = tools?.processEnvironment else {
            if !bots.filter({ $0.enabled && $0.sources.github.enabled }).isEmpty, tools?.gh == nil {
                for b in ghBots { setSourceError(b.id, "GitHub CLI (gh) not found") }
            }
            return
        }
        let now = Date()
        let due = ghBots.filter { now.timeIntervalSince(githubLastPoll[$0.id] ?? .distantPast) >= Double($0.sources.github.pollSeconds) }
        guard !due.isEmpty else { return }
        githubFetchInFlight = true
        Task {
            do {
                let (viewer, prs) = try await GitHubFetcher.fetch(gh: gh, environment: env)
                var any = false
                for b in due {
                    githubLastPoll[b.id] = Date()
                    let key = "github:\(b.id)"
                    let state = store.getJSON(key, as: GitHubWatchState.self) ?? GitHubWatchState()
                    let (events, next) = GitHubDiff.diff(viewer: viewer, prs: prs, state: state, repos: b.sources.github.repos)
                    store.setJSON(key, next)
                    for e in events {
                        store.addEvent(bot: b.id, source: e.source, type: e.type, summary: e.summary, payload: e.payload)
                        any = true
                    }
                    setSourceError(b.id, nil)
                }
                githubFetchInFlight = false
                if any { revision += 1; tick() }
            } catch {
                for b in due {
                    githubLastPoll[b.id] = Date()
                    setSourceError(b.id, "GitHub: \(error.localizedDescription)")
                }
                githubFetchInFlight = false
            }
        }
    }

    func setSourceError(_ id: String, _ error: String?) {
        var rt = runtime[id] ?? BotRuntime()
        guard rt.sourceError != error else { return }
        rt.sourceError = error
        runtime[id] = rt
    }

    /// Adds a synthetic event (used by berryctl for testing and by integrations).
    public func injectEvent(bot: String, source: String, type: String, summary: String, payload: JSONValue) {
        store.addEvent(bot: bot, source: source, type: type, summary: summary, payload: payload)
        revision += 1
        tick()
    }

    // MARK: - Slack source

    public var slackConfigured: Bool { Keychain.get("slack.userToken") != nil && Keychain.get("slack.appToken") != nil }

    public func saveSlackTokens(user: String?, app: String?) {
        if let user { Keychain.set("slack.userToken", user.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if let app { Keychain.set("slack.appToken", app.trimmingCharacters(in: .whitespacesAndNewlines)) }
        configureSlack()
    }

    public func disconnectSlack() {
        Keychain.set("slack.userToken", nil)
        Keychain.set("slack.appToken", nil)
        configureSlack()
    }

    public func configureSlack() {
        slackSocket?.stop()
        slackSocket = nil
        guard let user = Keychain.get("slack.userToken"), let app = Keychain.get("slack.appToken") else {
            slackAPI = nil
            slackStatus = .notConfigured
            return
        }
        let api = SlackAPI(token: user)
        slackAPI = api
        let listening = bots.contains { $0.enabled && $0.sources.slack.enabled }
        guard listening else { slackStatus = .off; return }
        slackStatus = .connecting
        Task {
            do {
                let me = try await api.authTest()
                slackTeam = me.team
                let groups = await api.myGroupIds(selfId: me.userId)
                let threads = Set(store.getJSON("slack:myThreads", as: [String].self) ?? [])
                slackContext = SlackContext(selfId: me.userId, groupIds: groups, myThreads: threads)
                await refreshSlackChannels()
                let socket = SlackSocket(appToken: app, api: api)
                let team = me.team
                socket.onStatus = { s in
                    Task { @MainActor [weak self] in
                        switch s {
                        case .connected: self?.slackStatus = .connected(team: team)
                        case .connecting: self?.slackStatus = .connecting
                        case .disconnected: self?.slackStatus = .notConfigured
                        case .failed(let e): self?.slackStatus = .failed(e)
                        }
                    }
                }
                socket.onEvent = { e in Task { @MainActor [weak self] in await self?.handleSlackEvent(e) } }
                slackSocket = socket
                socket.start()
            } catch {
                slackStatus = .failed(error.localizedDescription)
            }
        }
    }

    func refreshSlackChannels() async {
        guard let api = slackAPI else { return }
        var map: [String: Set<String>] = [:]
        for b in bots where b.sources.slack.enabled && !b.sources.slack.channels.isEmpty {
            map[b.id] = await api.resolveChannels(b.sources.slack.channels)
        }
        slackChannelIds = map
    }

    func handleSlackEvent(_ e: JSONValue) async {
        guard let m = SlackMessage(event: e), var ctx = slackContext, let api = slackAPI else { return }
        if m.user == ctx.selfId || m.text.contains("<@\(ctx.selfId)>") {
            if ctx.myThreads.insert(m.threadKey).inserted {
                slackContext = ctx
                store.setJSON("slack:myThreads", Array(ctx.myThreads.suffix(3000)))
            }
        }
        guard !settings.pausedAll else { return }
        var matched: [(BotConfig, [String])] = []
        for b in bots where b.enabled && b.sources.slack.enabled {
            let r = SlackFilter.reasons(m, context: ctx, config: b.sources.slack, channelIds: slackChannelIds[b.id] ?? [])
            if !r.isEmpty { matched.append((b, r)) }
        }
        guard !matched.isEmpty else { return }
        let who = await api.userName(m.user)
        let channel = await api.channelName(m.channel)
        let link = await api.permalink(channel: m.channel, ts: m.ts)
        let place = channel == "DM" ? "a DM" : channel == "group DM" ? "a group DM" : "#\(channel)"
        for (b, reasons) in matched {
            var payload: [String: JSONValue] = [
                "channel_id": .string(m.channel), "channel": .string(channel), "from": .string(who),
                "from_me": .bool(m.user == ctx.selfId), "text": .string(m.text), "ts": .string(m.ts),
                "reasons": .array(reasons.map { .string($0) }),
            ]
            if let t = m.threadTs { payload["thread_ts"] = .string(t) }
            if let link { payload["permalink"] = .string(link) }
            let clean = m.text.replacingOccurrences(of: "\n", with: " ")
            store.addEvent(bot: b.id, source: "slack", type: m.user == ctx.selfId ? "own_message" : "message",
                           summary: "\(m.user == ctx.selfId ? "You" : who) in \(place): \(clean.prefix(100))", payload: .object(payload))
        }
        revision += 1
        tick()
    }

    // MARK: - Socket server (MCP relay + berryctl)

    func startServer() {
        let server = SocketServer(path: paths.socket.path) { [weak self] hello, message, reply in
            guard let self else { return }
            Task {
                if hello["mode"]?.string == "mcp" {
                    let bot = hello["bot"]?.string ?? ""
                    let run = hello["run"]?.string ?? ""
                    if let r = await MCPHandler.handle(message, bot: bot, run: run, host: self) { reply(r) }
                } else {
                    reply(await self.control(message))
                }
            }
        }
        do {
            try server.start()
            self.server = server
        } catch {
            addAlert(bot: "berry", level: .sticky, kind: .system, title: "berry couldn't open its socket",
                     body: "Bots won't be able to talk to berry: \(error.localizedDescription). Is another copy of berry running?", url: nil)
        }
    }

    // MARK: - ToolHost

    public nonisolated func tools(bot: String) async -> [ToolDef] {
        let caps = await MainActor.run { self.bot(bot)?.capabilities ?? [] }
        return BerryTools.tools(for: caps)
    }

    public nonisolated func call(bot: String, run: String, tool: String, arguments: JSONValue) async -> ToolResult {
        await handleTool(botId: bot, run: run, tool: tool, args: arguments)
    }

    func handleTool(botId: String, run: String, tool: String, args: JSONValue) async -> ToolResult {
        guard let b = bot(botId) else { return .error("Unknown bot \(botId)") }
        revision += 1
        switch tool {
        case "notify":
            let level = AlertLevel(name: args["level"]?.string ?? "peek") ?? .peek
            let title = args["title"]?.string ?? "(no title)"
            addAlert(bot: b.id, level: level, kind: .notice, title: title, body: args["body"]?.string ?? "", url: args["url"]?.string)
            return ToolResult("Notified the user (\(level.name)).")

        case "publish_finding":
            let id = store.addFinding(bot: b.id, title: args["title"]?.string ?? "", body: args["body"]?.string ?? "", url: args["url"]?.string,
                                      importance: args["importance"]?.string ?? "normal",
                                      tags: args["tags"]?.array?.compactMap(\.string) ?? [], ttlHours: args["ttl_hours"]?.double ?? 72)
            return ToolResult("Published finding #\(id).")

        case "read_findings":
            let items = store.findings(bot: args["bot"]?.string, sinceHours: args["since_hours"]?.double ?? 72, tag: args["tag"]?.string,
                                       limit: args["limit"]?.int ?? 50)
            let iso = ISO8601DateFormatter()
            let json: [JSONValue] = items.map { f in
                ["id": .number(Double(f.id)), "bot": .string(f.botId), "bot_name": .string(bot(f.botId)?.displayName ?? f.botId),
                 "title": .string(f.title), "body": .string(f.body), "url": f.url.map { .string($0) } ?? .null,
                 "importance": .string(f.importance), "tags": .array(f.tags.map { .string($0) }), "at": .string(iso.string(from: f.createdAt))]
            }
            return items.isEmpty ? ToolResult("No findings.") : .json(.array(json))

        case "remove_finding":
            guard let id = args["id"]?.int else { return .error("id required") }
            return store.deleteFinding(id: Int64(id), bot: b.id) ? ToolResult("Removed.") : .error("No finding #\(id) of yours.")

        case "update_board":
            let items = (args["items"]?.array ?? []).enumerated().map { i, v in
                BoardItem(rank: i + 1, title: v["title"]?.string ?? "", reason: v["reason"]?.string, url: v["url"]?.string)
            }
            let board = Board(title: args["title"]?.string ?? "Board", items: items, note: args["note"]?.string)
            store.setJSON("bot:\(b.id):board", board)
            boards[b.id] = board
            return ToolResult("Board updated (\(items.count) items).")

        case "update_memory":
            let text = args["text"]?.string ?? ""
            guard !text.isEmpty else { return .error("text required") }
            let summary = args["summary"]?.string ?? String(text.prefix(60))
            if args["mode"]?.string == "replace" {
                playbooks.writeMemory(b.id, text, message: "\(b.displayName) reorganised memory: \(summary)")
            } else {
                playbooks.appendLesson(b.id, text, message: "\(b.displayName) learned: \(summary)")
            }
            return ToolResult("Saved to memory.")

        case "propose_role_edit":
            let newRole = args["new_role"]?.string ?? ""
            guard !newRole.isEmpty else { return .error("new_role required") }
            let reason = args["reason"]?.string ?? ""
            let id = store.addRoleProposal(bot: b.id, newRole: newRole, reason: reason)
            pendingRoleProposals[b.id] = store.roleProposal(id: id)
            addAlert(bot: b.id, level: .sticky, kind: .roleProposal, title: "\(b.displayName) wants to change its role",
                     body: reason, url: nil, refId: id)
            return ToolResult("Proposed. The user will review it; you'll get an event with the decision.")

        case "schedule_next_wake":
            let minutes = Scheduling.clampWakeMinutes(args["minutes"]?.double ?? 60)
            let at = Date().addingTimeInterval(minutes * 60)
            store.set("bot:\(b.id):wakeOverride", String(at.timeIntervalSince1970))
            updateRuntimeInfo()
            let f = DateFormatter()
            f.dateStyle = .short
            f.timeStyle = .short
            return ToolResult("Next heartbeat at \(f.string(from: at)).")

        case "request_approval":
            let kind = args["kind"]?.string ?? "other"
            let summary = args["summary"]?.string ?? "(no summary)"
            var payload: [String: JSONValue] = [:]
            for k in ["project", "thread_id", "message", "title"] { if let v = args[k] { payload[k] = v } }
            if kind == "t3_start_thread", payload["project"] == nil || payload["message"] == nil {
                return .error("t3_start_thread needs project and message")
            }
            if kind == "t3_send_message", payload["thread_id"] == nil || payload["message"] == nil {
                return .error("t3_send_message needs thread_id and message")
            }
            let details = args["details"]?.string ?? ""
            let id = store.addApproval(bot: b.id, kind: kind, summary: summary, details: details, payload: .object(payload))
            var body = details
            if let msg = payload["message"]?.string { body += (body.isEmpty ? "" : "\n\n") + "Message: \(msg.prefix(400))" }
            addAlert(bot: b.id, level: .sticky, kind: .approval, title: summary, body: body, url: nil, refId: id)
            return ToolResult("Approval #\(id) requested. You'll be woken with the decision.")

        case "list_bots":
            let json: [JSONValue] = bots.map { o in
                let rt = runtime[o.id]
                return ["id": .string(o.id), "name": .string(o.displayName), "title": .string(o.title), "summary": .string(o.summary),
                        "enabled": .bool(o.enabled), "running": .bool(rt?.isRunning ?? false), "schedule": .string(o.schedule.summary)]
            }
            return .json(.array(json))

        case _ where tool.hasPrefix("t3_"):
            guard b.capabilities.contains(.t3) else { return .error("This bot doesn't have the t3 capability.") }
            return await handleT3(tool, args)

        case _ where tool.hasPrefix("slack_"):
            guard b.capabilities.contains(.slack) else { return .error("This bot doesn't have the slack capability.") }
            return await handleSlackTool(tool, args)

        default:
            return .error("Unknown tool \(tool)")
        }
    }

    static func compactThread(_ t: JSONValue, project: T3Project?) -> JSONValue {
        var o: [String: JSONValue] = [:]
        for k in ["threadId", "title", "status", "link", "settled", "snoozed", "pinned", "pullRequests", "linkedPullRequest",
                  "openPullRequestCount", "updatedAt", "createdAt", "model"] {
            if let v = t[k], !v.isNull { o[k] = v }
        }
        if let project { o["project"] = ["id": .string(project.id), "title": .string(project.title), "folder": .string(project.root)] }
        return .object(o)
    }

    func handleT3(_ tool: String, _ args: JSONValue) async -> ToolResult {
        guard let t3 = t3Client, t3.available else { return .error("T3 Code's `t3` CLI wasn't found. Is T3 Code installed?") }
        do {
            switch tool {
            case "t3_list_projects":
                let ps = await t3.projects()
                return .json(.array(ps.map { ["id": .string($0.id), "title": .string($0.title), "folder": .string($0.root),
                                              "github": $0.remote.map { .string($0) } ?? .null] }))
            case "t3_list_threads":
                let settled = args["include_settled"]?.bool ?? false
                if let project = args["project"]?.string, !project.isEmpty {
                    let threads = try await t3.threads(project: project).filter { settled || !($0["settled"]?.bool ?? false) }
                    return .json(.array(threads.map { Self.compactThread($0, project: nil) }))
                }
                let all = await t3.allThreads(includeSettled: settled)
                return .json(.array(all.flatMap { p, ts in ts.map { Self.compactThread($0, project: p) } }))
            case "t3_find_threads_for_pr":
                let url = args["pr_url"]?.string ?? ""
                guard GitHubRef.parsePR(url) != nil else { return .error("Not a GitHub PR URL: \(url)") }
                let found = await t3.findThreads(prURL: url)
                if found.isEmpty { return ToolResult("No T3 thread links \(url).") }
                return .json(.array(found.map { Self.compactThread($0.1, project: $0.0) }))
            case "t3_show_thread":
                return ToolResult(try await t3.show(thread: args["thread_id"]?.string ?? "", messages: args["messages"]?.int ?? 6))
            case "t3_send_message":
                let out = try await t3.send(thread: args["thread_id"]?.string ?? "", message: args["message"]?.string ?? "")
                return ToolResult(out.isEmpty ? "Sent." : out)
            case "t3_start_thread":
                let out = try await t3.start(project: args["project"]?.string ?? "", message: args["message"]?.string ?? "",
                                             title: args["title"]?.string)
                return ToolResult(out.isEmpty ? "Started." : "Started thread: \(out)")
            default:
                return .error("Unknown tool \(tool)")
            }
        } catch {
            return .error(error.localizedDescription)
        }
    }

    func handleSlackTool(_ tool: String, _ args: JSONValue) async -> ToolResult {
        guard let api = slackAPI else { return .error(SlackError.notConfigured.localizedDescription) }
        do {
            switch tool {
            case "slack_get_thread":
                let msgs = try await api.thread(channel: args["channel"]?.string ?? "", ts: args["ts"]?.string ?? "")
                return ToolResult(await api.render(msgs))
            case "slack_recent_messages":
                let msgs = try await api.history(channel: args["channel"]?.string ?? "", limit: args["limit"]?.int ?? 20)
                return ToolResult(await api.render(msgs.reversed()))
            default:
                return .error("Unknown tool \(tool)")
            }
        } catch {
            return .error(error.localizedDescription)
        }
    }

    // MARK: - Control (berryctl)

    func control(_ m: JSONValue) async -> JSONValue {
        let cmd = m["cmd"]?.string ?? ""
        let botId = m["bot"]?.string ?? ""
        func ok(_ v: JSONValue = .null) -> JSONValue { ["ok": true, "result": v] }
        func fail(_ s: String) -> JSONValue { ["ok": false, "error": .string(s)] }
        switch cmd {
        case "status":
            let iso = ISO8601DateFormatter()
            let list: [JSONValue] = bots.map { b in
                let rt = runtime[b.id] ?? BotRuntime()
                return ["id": .string(b.id), "name": .string(b.displayName), "title": .string(b.title), "enabled": .bool(b.enabled),
                        "running": .bool(rt.isRunning), "last_status": rt.lastStatus.map { .string($0.rawValue) } ?? .null,
                        "next_wake": rt.nextWake.map { .string(iso.string(from: $0)) } ?? .null,
                        "pending_events": .number(Double(rt.pendingEvents)), "source_error": rt.sourceError.map { .string($0) } ?? .null]
            }
            return ok(["paused": .bool(settings.pausedAll), "bots": .array(list), "active_alerts": .number(Double(activeAlerts.count)),
                       "rate_limit": rateLimitWarning.map { .string($0) } ?? .null, "slack": .string(slackStatus.label),
                       "claude": tools?.claude.map { .string($0) } ?? .null, "gh": tools?.gh.map { .string($0) } ?? .null,
                       "t3": tools?.t3.map { .string($0) } ?? .null])
        case "pause": setPausedAll(true); return ok()
        case "resume": setPausedAll(false); return ok()
        case "run":
            guard bot(botId) != nil else { return fail("unknown bot") }
            runNow(botId)
            return ok()
        case "alert":
            guard bot(botId) != nil || botId == "berry" else { return fail("unknown bot") }
            let level = AlertLevel(name: m["level"]?.string ?? "peek") ?? .peek
            let a = addAlert(bot: botId, level: level, kind: .notice, title: m["title"]?.string ?? "Test alert",
                             body: m["body"]?.string ?? "", url: m["url"]?.string)
            return ok(.number(Double(a?.id ?? 0)))
        case "inject":
            guard bot(botId) != nil else { return fail("unknown bot") }
            injectEvent(bot: botId, source: m["source"]?.string ?? "test", type: m["type"]?.string ?? "test",
                        summary: m["summary"]?.string ?? "Test event", payload: m["payload"] ?? .null)
            return ok()
        case "draft":
            do {
                let d = try await draftBot(m["text"]?.string ?? "")
                return ok(Self.draftJSON(d))
            } catch { return fail(error.localizedDescription) }
        case "create":
            guard let spec = m["draft"], let d = BotDraft.parse(spec, responsibility: spec["responsibility"]?.string ?? "") else {
                return fail("draft must include title, role, …")
            }
            do {
                let c = try createBot(from: d)
                return ok(.string(c.id))
            } catch { return fail(error.localizedDescription) }
        case "delete":
            guard bot(botId) != nil else { return fail("unknown bot") }
            deleteBot(botId)
            return ok()
        case "chat":
            guard bot(botId) != nil else { return fail("unknown bot") }
            return ok(.string(await chat(botId, m["text"]?.string ?? "")))
        case "alerts":
            return ok(.array(activeAlerts.map { ["id": .number(Double($0.id)), "bot": .string($0.botId), "level": .string($0.level.name),
                                                 "kind": .string($0.kind.rawValue), "title": .string($0.title), "body": .string($0.body)] }))
        case "resolve":
            guard let id = m["id"]?.int else { return fail("id required") }
            switch m["action"]?.string ?? "done" {
            case "not_important": markNotImportant(Int64(id))
            case "approve", "deny":
                guard let a = store.alert(id: Int64(id)), let ref = a.refId else { return fail("not an approval") }
                let approve = m["action"]?.string == "approve"
                if a.kind == .approval { decideApproval(ref, approve: approve) } else if a.kind == .roleProposal { decideRoleProposal(ref, approve: approve) }
            default: resolveAlert(Int64(id))
            }
            return ok()
        case "runs":
            let iso = ISO8601DateFormatter()
            return ok(.array(store.runs(bot: botId.isEmpty ? nil : botId, limit: m["limit"]?.int ?? 10).map { r in
                ["id": .string(r.id), "bot": .string(r.botId), "trigger": .string(r.trigger.rawValue), "status": .string(r.status.rawValue),
                 "started": .string(iso.string(from: r.startedAt)), "summary": .string(r.summary ?? ""), "error": .string(r.error ?? ""),
                 "events": .number(Double(r.eventCount))]
            }))
        case "events":
            return ok(.array(store.events(bot: botId, limit: m["limit"]?.int ?? 20).map {
                ["id": .number(Double($0.id)), "source": .string($0.source), "type": .string($0.type), "summary": .string($0.summary),
                 "run": $0.runId.map { .string($0) } ?? .null]
            }))
        case "findings":
            return ok(.array(store.findings(limit: m["limit"]?.int ?? 20).map {
                ["id": .number(Double($0.id)), "bot": .string($0.botId), "title": .string($0.title), "importance": .string($0.importance)]
            }))
        case "board":
            return ok(boards[botId].map { JSONValue.from($0) } ?? .null)
        case "memory":
            return ok(.string(playbooks.memory(botId)))
        case "role":
            return ok(.string(playbooks.role(botId)))
        case "connectors":
            return ok(.array(await probeConnectors().map { .string($0) }))
        case "tool":
            // Call a berry tool as a bot (testing).
            guard bot(botId) != nil else { return fail("unknown bot") }
            let r = await handleTool(botId: botId, run: "ctl", tool: m["tool"]?.string ?? "", args: m["args"] ?? .object([:]))
            return ["ok": .bool(!r.isError), "result": .string(r.text)]
        default:
            return fail("unknown command \(cmd)")
        }
    }

    public static func draftJSON(_ d: BotDraft) -> JSONValue {
        [
            "responsibility": .string(d.responsibility), "title": .string(d.title), "summary": .string(d.summary), "model": .string(d.model),
            "schedule": ["everyMinutes": d.schedule.everyMinutes.map { .number(Double($0)) } ?? .null,
                         "dailyAt": .array(d.schedule.dailyAt.map { .string($0) })],
            "github": JSONValue.from(d.sources.github), "slack": JSONValue.from(d.sources.slack),
            "capabilities": .array(d.capabilities.map { .string($0.rawValue) }), "connectors": .array(d.connectors.map { .string($0) }),
            "builtinTools": .array(d.builtinTools.map { .string($0) }), "allowRules": .array(d.allowRules.map { .string($0) }),
            "role": .string(d.role),
        ]
    }
}
