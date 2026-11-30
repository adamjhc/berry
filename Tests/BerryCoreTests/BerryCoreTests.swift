import Foundation
import Testing
@testable import BerryCore

struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

@Suite struct RosterTests {
    @Test func assignsUniqueBerriesUntilExhausted() {
        var rng = SeededRNG(state: 42)
        var existing: [(berry: String, ordinal: Int)] = []
        for _ in 0..<Roster.all.count {
            let pick = Roster.assign(existing: existing, using: &rng)
            #expect(pick.ordinal == 1)
            #expect(!existing.contains { $0.berry == pick.berry })
            existing.append(pick)
        }
        let overflow = Roster.assign(existing: existing, using: &rng)
        #expect(overflow.ordinal == 2)
        #expect(Roster.displayName(berry: overflow.berry, ordinal: 2).hasSuffix(" II"))
        #expect(Roster.botId(berry: "raspberry", ordinal: 3) == "raspberry-3")
        #expect(Roster.displayName(berry: "raspberry", ordinal: 4) == "Raspberry IV")
    }

    @Test func rosterKeysAreUnique() {
        #expect(Set(Roster.all.map(\.key)).count == Roster.all.count)
        #expect(Roster.all.count >= 25)
    }
}

@Suite struct SchedulingTests {
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/London")!
        return c
    }

    func date(_ s: String) -> Date {
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    @Test func neverRanIsDueNow() {
        let now = Date()
        #expect(Scheduling.nextHeartbeat(schedule: Schedule(everyMinutes: 30), last: nil, now: now) == now)
        #expect(Scheduling.nextHeartbeat(schedule: Schedule(everyMinutes: nil, dailyAt: []), last: nil) == nil)
    }

    @Test func intervalAndDailyPickEarliest() {
        let last = date("2026-11-30 08:00")
        let s = Schedule(everyMinutes: 120, dailyAt: ["09:00"])
        #expect(Scheduling.nextHeartbeat(schedule: s, last: last, calendar: cal) == date("2026-11-30 09:00"))
        let s2 = Schedule(everyMinutes: 30, dailyAt: ["09:00"])
        #expect(Scheduling.nextHeartbeat(schedule: s2, last: last, calendar: cal) == date("2026-11-30 08:30"))
    }

    @Test func dailyRollsToTomorrow() {
        let last = date("2026-11-30 09:00")
        #expect(Scheduling.nextDaily(times: ["09:00"], after: last, calendar: cal) == date("2026-12-01 09:00"))
        #expect(Scheduling.nextDaily(times: ["17:30", "09:00"], after: last, calendar: cal) == date("2026-11-30 17:30"))
    }

    @Test func missedHeartbeatsCollapse() {
        // Last ran 5 hours ago on an hourly schedule: due once, now.
        let last = Date().addingTimeInterval(-5 * 3600)
        let next = Scheduling.nextHeartbeat(schedule: Schedule(everyMinutes: 60), last: last)!
        #expect(next < Date())
    }

    @Test func parseAndClamp() {
        #expect(Scheduling.parseTime("09:05")! == (9, 5))
        #expect(Scheduling.parseTime("24:00") == nil)
        #expect(Scheduling.clampWakeMinutes(0) == 1)
        #expect(Scheduling.clampWakeMinutes(99999) == 10080)
    }
}

@Suite struct GitHubDiffTests {
    func pr(_ activity: [PRActivity], mergeable: String = "MERGEABLE") -> PRSnapshot {
        PRSnapshot(repo: "me/app", number: 7, title: "Add thing", url: "https://github.com/me/app/pull/7", branch: "feat",
                   mergeable: mergeable, activity: activity)
    }

    func comment(_ id: String, by author: String, kind: String = "review_comment", state: String? = nil, body: String = "please fix") -> PRActivity {
        PRActivity(id: id, kind: kind, author: author, body: body, url: "https://x/\(id)", path: kind == "review_comment" ? "a.swift" : nil,
                   state: state, createdAt: nil)
    }

    @Test func firstPollIsSilentBaseline() {
        let (events, state) = GitHubDiff.diff(viewer: "me", prs: [pr([comment("c1", by: "alice")], mergeable: "CONFLICTING")], state: GitHubWatchState())
        #expect(events.isEmpty)
        #expect(state.baselineDone)
        #expect(state.seen == ["c1"])
    }

    @Test func newCommentsFromOthersBecomeEvents() {
        let (_, s1) = GitHubDiff.diff(viewer: "me", prs: [pr([comment("c1", by: "alice")])], state: GitHubWatchState())
        let prs = [pr([comment("c1", by: "alice"), comment("c2", by: "bob"), comment("c3", by: "me"),
                       comment("r1", by: "carol", kind: "review", state: "COMMENTED", body: ""),
                       comment("r2", by: "carol", kind: "review", state: "CHANGES_REQUESTED", body: "")])]
        let (events, s2) = GitHubDiff.diff(viewer: "me", prs: prs, state: s1)
        #expect(events.map(\.type) == ["review_comment", "review"])
        #expect(events[0].summary.contains("bob"))
        #expect(events[1].summary.contains("requested changes"))
        #expect(events[0].payload["pr"]?["url"]?.string == "https://github.com/me/app/pull/7")
        // Nothing new on the next poll.
        let (again, _) = GitHubDiff.diff(viewer: "me", prs: prs, state: s2)
        #expect(again.isEmpty)
    }

    @Test func conflictOnlyOnTransition() {
        let (_, s1) = GitHubDiff.diff(viewer: "me", prs: [pr([])], state: GitHubWatchState())
        let (e1, s2) = GitHubDiff.diff(viewer: "me", prs: [pr([], mergeable: "CONFLICTING")], state: s1)
        #expect(e1.map(\.type) == ["conflict"])
        let (e2, s3) = GitHubDiff.diff(viewer: "me", prs: [pr([], mergeable: "CONFLICTING")], state: s2)
        #expect(e2.isEmpty)
        let (e3, _) = GitHubDiff.diff(viewer: "me", prs: [pr([], mergeable: "UNKNOWN")], state: s3)
        #expect(e3.isEmpty)
    }

    @Test func repoAllowList() {
        let (_, s1) = GitHubDiff.diff(viewer: "me", prs: [], state: GitHubWatchState())
        let (events, _) = GitHubDiff.diff(viewer: "me", prs: [pr([comment("c9", by: "x")])], state: s1, repos: ["other/repo"])
        #expect(events.isEmpty)
    }

    @Test func parsesGraphQL() {
        let json = JSONValue.parse("""
        {"data":{"viewer":{"login":"me","pullRequests":{"nodes":[{"number":3,"title":"T","url":"https://github.com/a/b/pull/3",
        "headRefName":"x","mergeable":"CONFLICTING","repository":{"nameWithOwner":"a/b"},
        "reviews":{"nodes":[{"id":"R1","author":{"login":"z"},"state":"APPROVED","body":"","submittedAt":"2026-01-01T00:00:00Z","url":"u"}]},
        "reviewThreads":{"nodes":[{"comments":{"nodes":[{"id":"C1","author":{"login":"y"},"body":"nit","createdAt":"t","url":"u2","path":"f.swift"}]}}]},
        "comments":{"nodes":[]}}]}}}}
        """)!
        let (viewer, prs) = GitHubFetcher.parse(json)
        #expect(viewer == "me")
        #expect(prs.count == 1)
        #expect(prs[0].mergeable == "CONFLICTING")
        #expect(prs[0].activity.map(\.id) == ["R1", "C1"])
        #expect(prs[0].activity[1].path == "f.swift")
    }
}

@Suite struct SlackFilterTests {
    let ctx = SlackContext(selfId: "UME", groupIds: ["SGROUP"], myThreads: ["C1:100.0"])
    let all = SlackSourceConfig(enabled: true)

    @Test func dmsAndMentions() {
        #expect(SlackFilter.reasons(SlackMessage(channel: "D1", channelType: "im", user: "U2", text: "hi", ts: "1"), context: ctx, config: all, channelIds: []) == ["dm"])
        #expect(SlackFilter.reasons(SlackMessage(channel: "C9", channelType: "channel", user: "U2", text: "hey <@UME>", ts: "1"), context: ctx, config: all, channelIds: []) == ["mention"])
        #expect(SlackFilter.reasons(SlackMessage(channel: "C9", channelType: "channel", user: "U2", text: "<!subteam^SGROUP|@team> look", ts: "1"), context: ctx, config: all, channelIds: []) == ["mention"])
        #expect(SlackFilter.reasons(SlackMessage(channel: "C9", channelType: "channel", user: "U2", text: "random", ts: "1"), context: ctx, config: all, channelIds: []).isEmpty)
    }

    @Test func threadsAndChannels() {
        let reply = SlackMessage(channel: "C1", channelType: "channel", user: "U2", text: "ok", ts: "101.0", threadTs: "100.0")
        #expect(SlackFilter.reasons(reply, context: ctx, config: all, channelIds: []) == ["thread"])
        let inWatched = SlackMessage(channel: "C5", channelType: "channel", user: "U2", text: "deploy failed", ts: "1")
        #expect(SlackFilter.reasons(inWatched, context: ctx, config: all, channelIds: ["C5"]) == ["channel"])
    }

    @Test func ownMessagesOnlyWhereListening() {
        let mineInThread = SlackMessage(channel: "C1", channelType: "channel", user: "UME", text: "done", ts: "102.0", threadTs: "100.0")
        #expect(SlackFilter.reasons(mineInThread, context: ctx, config: all, channelIds: []) == ["own_message", "thread"])
        let mineElsewhere = SlackMessage(channel: "C7", channelType: "channel", user: "UME", text: "lunch?", ts: "1")
        #expect(SlackFilter.reasons(mineElsewhere, context: ctx, config: all, channelIds: []).isEmpty)
        var noOwn = all
        noOwn.ownMessages = false
        #expect(SlackFilter.reasons(mineInThread, context: ctx, config: noOwn, channelIds: []).isEmpty)
    }

    @Test func ignoresEditsAndDisabled() {
        let edit = SlackMessage(channel: "D1", channelType: "im", user: "U2", text: "x", ts: "1", subtype: "message_changed")
        #expect(SlackFilter.reasons(edit, context: ctx, config: all, channelIds: []).isEmpty)
        let dm = SlackMessage(channel: "D1", channelType: "im", user: "U2", text: "x", ts: "1")
        #expect(SlackFilter.reasons(dm, context: ctx, config: SlackSourceConfig(enabled: false), channelIds: []).isEmpty)
    }

    @Test func parsesEvent() {
        let e = JSONValue.parse(#"{"type":"message","channel":"C1","channel_type":"channel","user":"U2","text":"hi","ts":"5.0","thread_ts":"4.0"}"#)!
        let m = SlackMessage(event: e)!
        #expect(m.threadKey == "C1:4.0")
    }
}

@Suite struct ClaudeTests {
    @Test func invocationArguments() {
        let inv = ClaudeInvocation(model: "sonnet", systemAppend: "SYS", prompt: "hi", session: .fresh(id: "abc"),
                                   mcpConfig: ["mcpServers": ["berry": ["command": "/x"]]], strictMCP: true,
                                   builtinTools: ["Read", "Bash"], allowedTools: ["mcp__berry", "Bash(gh pr view:*)"],
                                   disallowedTools: ["mcp__claude_ai_Komoot"])
        let a = inv.arguments
        #expect(a.starts(with: ["-p", "--output-format", "stream-json", "--verbose"]))
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).map { a[$0 + 1] } }
        #expect(value("--setting-sources") == "")
        #expect(value("--tools") == "Read,Bash")
        #expect(value("--allowedTools") == "mcp__berry,Bash(gh pr view:*)")
        #expect(value("--disallowedTools") == "mcp__claude_ai_Komoot")
        #expect(value("--session-id") == "abc")
        #expect(a.contains("--strict-mcp-config"))
        #expect(!a.contains("--bare"))
        #expect(!a.contains("hi"))  // prompt goes via stdin
        let resumed = ClaudeInvocation(model: "haiku", prompt: "x", session: .resume(id: "s1"), strictMCP: false)
        #expect(!resumed.arguments.contains("--strict-mcp-config"))
        #expect(resumed.arguments.contains("--resume"))
    }

    @Test func parsesStream() {
        #expect(StreamParser.parse(#"{"type":"system","subtype":"init","session_id":"s","mcp_servers":[{"name":"berry","status":"connected"},{"name":"claude.ai Atlassian","status":"connected"}]}"#)
                == [.initInfo(sessionId: "s", mcpServers: ["berry", "claude.ai Atlassian"])])
        #expect(StreamParser.parse(#"{"type":"assistant","message":{"content":[{"type":"text","text":"Hello"},{"type":"tool_use","name":"Bash","input":{"command":"gh pr view 1"}}]}}"#)
                == [.text("Hello"), .toolUse(name: "Bash", input: "gh pr view 1")])
        #expect(StreamParser.parse(#"{"type":"result","subtype":"success","is_error":false,"result":"Done","total_cost_usd":0.01,"session_id":"s"}"#)
                == [.result(isError: false, text: "Done", cost: 0.01, sessionId: "s", subtype: "success")])
        #expect(StreamParser.parse(#"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected"}}"#).first == .rateLimit(#"{"rate_limit_info":{"status":"rejected"},"type":"rate_limit_event"}"#))
        #expect(StreamParser.parse(#"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}"#) == [.other])
        #expect(StreamParser.parse("not json").isEmpty)
    }

    @Test func rateLimitHeuristics() {
        #expect(StreamParser.looksRateLimited("Claude AI usage limit reached|1764000000"))
        #expect(StreamParser.looksRateLimited("API Error: 429 Too Many Requests"))
        #expect(!StreamParser.looksRateLimited("Tool permission denied"))
    }

    @Test func connectorNames() {
        #expect(Connectors.displayName(serverName: "claude.ai Atlassian") == "Atlassian")
        #expect(Connectors.displayName(serverName: "berry") == nil)
        #expect(Connectors.toolPrefix(connector: "Claude Docs") == "mcp__claude_ai_Claude_Docs")
        #expect(Connectors.toolPrefix(connector: "komoot") == "mcp__claude_ai_komoot")
    }
}

@Suite struct T3Tests {
    @Test func parsesPRURLs() {
        #expect(GitHubRef.parsePR("https://github.com/me/app/pull/12") == GitHubRef.PR(repo: "me/app", number: 12))
        #expect(GitHubRef.parsePR("https://github.com/me/app/pull/12/files") == GitHubRef.PR(repo: "me/app", number: 12))
        #expect(GitHubRef.parsePR("https://example.com/me/app/pull/12") == nil)
        #expect(GitHubRef.repo(fromRemote: "git@github.com:me/app.git") == "me/app")
        #expect(GitHubRef.repo(fromRemote: "https://github.com/me/app") == "me/app")
        #expect(GitHubRef.repo(fromRemote: "git@gitlab.com:me/app.git") == nil)
    }

    @Test func matchesThreadPRs() {
        let pr = GitHubRef.PR(repo: "me/app", number: 12)
        let byURL = JSONValue.parse(#"{"pullRequests":[{"url":"https://github.com/me/app/pull/12","state":"open"}]}"#)!
        let byNumber = JSONValue.parse(#"{"pullRequests":[{"number":12,"repository":{"nameWithOwner":"me/app"}}]}"#)!
        let linked = JSONValue.parse(#"{"pullRequests":[],"linkedPullRequest":"https://github.com/me/app/pull/12"}"#)!
        let other = JSONValue.parse(#"{"pullRequests":[{"url":"https://github.com/me/app/pull/13"}],"linkedPullRequest":null}"#)!
        let wrongRepo = JSONValue.parse(#"{"pullRequests":[{"number":12,"repo":"you/other"}]}"#)!
        #expect(T3Client.thread(byURL, linksPR: pr))
        #expect(T3Client.thread(byNumber, linksPR: pr))
        #expect(T3Client.thread(linked, linksPR: pr))
        #expect(!T3Client.thread(other, linksPR: pr))
        #expect(!T3Client.thread(wrongRepo, linksPR: pr))
    }
}

@Suite struct DraftTests {
    @Test func parsesDraft() {
        let v = JSONValue.parse("""
        {"title":"PR Shepherd","summary":"Keeps PRs moving","model":"sonnet","schedule":{"everyMinutes":2,"dailyAt":["09:00","bad"]},
         "github":{"enabled":true,"pollSeconds":10,"repos":[]},"slack":{"enabled":false},"capabilities":["t3","nope"],
         "connectors":[],"builtinTools":["Read","Telepathy"],"allowRules":["Bash(gh pr view:*)"],"role":"# Role"}
        """)!
        let d = BotDraft.parse(v, responsibility: "watch PRs")!
        #expect(d.title == "PR Shepherd")
        #expect(d.schedule.everyMinutes == 5)            // clamped
        #expect(d.schedule.dailyAt == ["09:00"])         // invalid dropped
        #expect(d.sources.github.enabled && d.sources.github.pollSeconds == 60)
        #expect(d.capabilities == [.t3])
        #expect(d.builtinTools == ["Read", "Bash"])      // unknown dropped, Bash added for Bash rules
        let c = d.config(id: "blueberry", berry: "blueberry", ordinal: 1)
        #expect(c.displayName == "Blueberry")
        #expect(BotDraft.parse(["title": ""], responsibility: "") == nil)
    }

    @Test func configDecodesWithDefaults() throws {
        let json = #"{"id":"fig","berry":"cranberry","title":"T","createdAt":"2026-11-30T10:00:00Z"}"#
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let c = try dec.decode(BotConfig.self, from: Data(json.utf8))
        #expect(c.model == "sonnet")
        #expect(c.enabled)
        #expect(c.sources.slack.directMessages)
        #expect(c.builtinTools == BotConfig.defaultBuiltinTools)
    }
}

final class FakeHost: ToolHost, @unchecked Sendable {
    func tools(bot: String) async -> [ToolDef] { BerryTools.core }
    func call(bot: String, run: String, tool: String, arguments: JSONValue) async -> ToolResult {
        tool == "notify" ? ToolResult("ok \(bot) \(arguments["title"]?.string ?? "")") : .error("nope")
    }
}

@Suite struct MCPTests {
    @Test func handshakeListAndCall() async {
        let host = FakeHost()
        let initReply = await MCPHandler.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]],
                                                bot: "b", run: "r", host: host)
        #expect(initReply?["result"]?["protocolVersion"]?.string == "2025-06-18")
        #expect(initReply?["result"]?["serverInfo"]?["name"]?.string == "berry")
        let note = await MCPHandler.handle(["jsonrpc": "2.0", "method": "notifications/initialized"], bot: "b", run: "r", host: host)
        #expect(note == nil)
        let list = await MCPHandler.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"], bot: "b", run: "r", host: host)
        let names = list?["result"]?["tools"]?.array?.compactMap { $0["name"]?.string } ?? []
        #expect(names.contains("notify") && names.contains("update_memory") && names.contains("request_approval"))
        let call = await MCPHandler.handle(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "notify", "arguments": ["title": "Hi"]]],
                                           bot: "b", run: "r", host: host)
        #expect(call?["result"]?["content"]?[0]?["text"]?.string == "ok b Hi")
        #expect(call?["result"]?["isError"]?.bool == false)
        let unknown = await MCPHandler.handle(["jsonrpc": "2.0", "id": 4, "method": "bogus"], bot: "b", run: "r", host: host)
        #expect(unknown?["error"]?["code"]?.int == -32601)
    }

    @Test func toolSetsDependOnCapabilities() {
        #expect(!BerryTools.tools(for: []).contains { $0.name.hasPrefix("t3_") })
        #expect(BerryTools.tools(for: [.t3]).contains { $0.name == "t3_find_threads_for_pr" })
        #expect(BerryTools.tools(for: [.slack]).contains { $0.name == "slack_get_thread" })
    }
}

@Suite struct StoreTests {
    func tempPaths() -> BerryPaths {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("berry-test-\(UUID().uuidString)")
        let p = BerryPaths(root: dir)
        try? p.ensure()
        return p
    }

    @Test func eventsClaimAndRelease() throws {
        let store = try Store(path: tempPaths().database.path)
        let e1 = store.addEvent(bot: "b", source: "github", type: "comment", summary: "s", payload: ["a": 1])
        store.addEvent(bot: "b", source: "github", type: "comment", summary: "s2", payload: .null)
        store.addEvent(bot: "other", source: "slack", type: "message", summary: "s3", payload: .null)
        #expect(store.pendingEvents(bot: "b").count == 2)
        store.claimEvents(ids: [e1], run: "r1")
        #expect(store.pendingEvents(bot: "b").count == 1)
        store.releaseEvents(run: "r1")
        #expect(store.pendingEvents(bot: "b").count == 2)
        #expect(store.pendingEvents(bot: "b")[0].payload["a"]?.int == 1)
    }

    @Test func alertsLifecycle() throws {
        let store = try Store(path: tempPaths().database.path)
        let logged = store.addAlert(bot: "b", level: .log, kind: .notice, title: "log", body: "", url: nil)
        let sticky = store.addAlert(bot: "b", level: .sticky, kind: .notice, title: "sticky", body: "", url: nil)
        #expect(store.alert(id: logged)?.state == .resolved)
        #expect(store.activeAlerts().map(\.id) == [sticky])
        store.snoozeAlert(id: sticky, until: Date().addingTimeInterval(-1))
        #expect(store.activeAlerts().isEmpty)
        #expect(store.unsnoozeDue().map(\.id) == [sticky])
        #expect(store.activeAlerts().map(\.id) == [sticky])
        store.resolveAlert(id: sticky, resolution: "done")
        #expect(store.activeAlerts().isEmpty)
    }

    @Test func findingsFilterAndExpire() throws {
        let store = try Store(path: tempPaths().database.path)
        store.addFinding(bot: "slack", title: "Boss asked", body: "b", url: nil, importance: "high", tags: ["slack"], ttlHours: 24)
        store.addFinding(bot: "slack", title: "Old", body: "b", url: nil, importance: "low", tags: ["slack"], ttlHours: -1)
        store.addFinding(bot: "pr", title: "PR", body: "b", url: nil, importance: "normal", tags: ["pr"], ttlHours: nil)
        #expect(store.findings().map(\.title).sorted() == ["Boss asked", "PR"])
        #expect(store.findings(tag: "slack").map(\.title) == ["Boss asked"])
        #expect(store.findings(bot: "pr").count == 1)
    }

    @Test func kvJSON() throws {
        let store = try Store(path: tempPaths().database.path)
        var s = GitHubWatchState()
        s.seen = ["a"]
        store.setJSON("github:b", s)
        #expect(store.getJSON("github:b", as: GitHubWatchState.self)?.seen == ["a"])
        store.deleteBotData(bot: "b")
        #expect(store.getJSON("github:b", as: GitHubWatchState.self) == nil)
    }

    @Test func playbookTeachingIsVersioned() throws {
        let paths = tempPaths()
        let pb = Playbooks(paths: paths)
        pb.ensureRepo()
        let c = BotConfig(id: "fig", berry: "mulberry", ordinal: 1, title: "Test", summary: "s")
        try pb.create(c, role: "# Role v1\n")
        pb.appendLesson("fig", "Skip dependabot comments", message: "Mulberry learned: skip dependabot")
        #expect(pb.memory("fig").contains("Skip dependabot comments"))
        let history = pb.history("fig")
        #expect(history.count == 2)
        #expect(history[0].message == "Mulberry learned: skip dependabot")
        #expect(pb.diff(sha: history[0].sha, id: "fig").contains("+- ("))
        // Undo the lesson by restoring the creation commit.
        #expect(pb.revert("fig", to: history[1].sha, name: "Mulberry"))
        #expect(!pb.memory("fig").contains("dependabot"))
        #expect(pb.loadAll().map(\.id) == ["fig"])
        // Edits made in another editor are committed too.
        try "# Role v2\n".write(to: paths.botDir("fig").appendingPathComponent("role.md"), atomically: true, encoding: .utf8)
        #expect(pb.commitExternalEdits())
        #expect(pb.history("fig").first?.message == "Edited outside berry")
    }

    @Test func promptsIncludePlaybookAndEvents() {
        let c = BotConfig(id: "fig", berry: "mulberry", ordinal: 1, title: "PR Shepherd", summary: "Keeps PRs moving",
                          capabilities: [.t3], allowRules: ["Bash(gh pr view:*)"])
        let sys = Prompts.autonomous(bot: c, role: "ROLE TEXT", memory: "MEMORY TEXT", others: [c])
        #expect(sys.contains("ROLE TEXT") && sys.contains("MEMORY TEXT") && sys.contains("Mulberry"))
        #expect(sys.contains("Bash(gh pr view:*)"))
        let e = BotEvent(id: 1, botId: "fig", source: "github", type: "conflict", summary: "me/app#1 has merge conflicts",
                         payload: ["pr": ["url": "u"]], createdAt: Date(), runId: nil)
        let p = Prompts.trigger(.events, events: [e])
        #expect(p.contains("me/app#1 has merge conflicts") && p.contains("\"conflict\""))
    }
}
