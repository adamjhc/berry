import Foundation

/// berry's own tables: runs, events, findings, alerts, approvals, role proposals, chat,
/// boards and opaque per-source state.
public final class Store: @unchecked Sendable {
    public let db: Database

    public init(path: String) throws {
        db = try Database(path: path)
        try migrate()
    }

    private func migrate() throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS runs (
          id TEXT PRIMARY KEY, bot_id TEXT NOT NULL, trigger TEXT NOT NULL, status TEXT NOT NULL,
          started_at REAL NOT NULL, ended_at REAL, summary TEXT, error TEXT, cost_usd REAL,
          event_count INTEGER NOT NULL DEFAULT 0);
        CREATE INDEX IF NOT EXISTS runs_bot ON runs(bot_id, started_at);
        CREATE TABLE IF NOT EXISTS events (
          id INTEGER PRIMARY KEY AUTOINCREMENT, bot_id TEXT NOT NULL, source TEXT NOT NULL, type TEXT NOT NULL,
          summary TEXT NOT NULL, payload TEXT NOT NULL, created_at REAL NOT NULL, run_id TEXT);
        CREATE INDEX IF NOT EXISTS events_pending ON events(bot_id, run_id);
        CREATE TABLE IF NOT EXISTS findings (
          id INTEGER PRIMARY KEY AUTOINCREMENT, bot_id TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL,
          url TEXT, importance TEXT NOT NULL, tags TEXT NOT NULL, created_at REAL NOT NULL, expires_at REAL);
        CREATE TABLE IF NOT EXISTS alerts (
          id INTEGER PRIMARY KEY AUTOINCREMENT, bot_id TEXT NOT NULL, level INTEGER NOT NULL, kind TEXT NOT NULL,
          title TEXT NOT NULL, body TEXT NOT NULL, url TEXT, ref_id INTEGER, state TEXT NOT NULL,
          resolution TEXT, created_at REAL NOT NULL, snoozed_until REAL, resolved_at REAL);
        CREATE INDEX IF NOT EXISTS alerts_state ON alerts(state);
        CREATE TABLE IF NOT EXISTS approvals (
          id INTEGER PRIMARY KEY AUTOINCREMENT, bot_id TEXT NOT NULL, kind TEXT NOT NULL, summary TEXT NOT NULL,
          details TEXT NOT NULL, payload TEXT NOT NULL, status TEXT NOT NULL, result TEXT, created_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS role_proposals (
          id INTEGER PRIMARY KEY AUTOINCREMENT, bot_id TEXT NOT NULL, new_role TEXT NOT NULL, reason TEXT NOT NULL,
          status TEXT NOT NULL, created_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS chat (
          id INTEGER PRIMARY KEY AUTOINCREMENT, bot_id TEXT NOT NULL, role TEXT NOT NULL, text TEXT NOT NULL,
          created_at REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS chat_bot ON chat(bot_id, id);
        CREATE TABLE IF NOT EXISTS kv (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        """)
    }

    // MARK: kv

    public func get(_ key: String) -> String? {
        (try? db.query("SELECT value FROM kv WHERE key = ?", [key]))?.first?["value"]?.text
    }

    public func set(_ key: String, _ value: String?) {
        if let value {
            _ = try? db.execute("INSERT INTO kv(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])
        } else {
            _ = try? db.execute("DELETE FROM kv WHERE key = ?", [key])
        }
    }

    public func getJSON<T: Decodable>(_ key: String, as type: T.Type) -> T? {
        guard let s = get(key), let data = s.data(using: .utf8) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(type, from: data)
    }

    public func setJSON<T: Encodable>(_ key: String, _ value: T?) {
        guard let value else { set(key, nil); return }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        guard let data = try? enc.encode(value) else { return }
        set(key, String(decoding: data, as: UTF8.self))
    }

    public func deleteKeys(prefix: String) {
        _ = try? db.execute("DELETE FROM kv WHERE key LIKE ?", [prefix + "%"])
    }

    // MARK: runs

    public func insertRun(_ r: RunRecord) {
        _ = try? db.execute("INSERT INTO runs(id, bot_id, trigger, status, started_at, event_count) VALUES(?,?,?,?,?,?)",
                            [r.id, r.botId, r.trigger.rawValue, r.status.rawValue, r.startedAt, r.eventCount])
    }

    public func finishRun(id: String, status: RunStatus, summary: String?, error: String?, cost: Double?) {
        _ = try? db.execute("UPDATE runs SET status = ?, ended_at = ?, summary = ?, error = ?, cost_usd = ? WHERE id = ?",
                            [status.rawValue, Date(), summary, error, cost, id])
    }

    public func runs(bot: String? = nil, limit: Int = 50) -> [RunRecord] {
        let rows: [Row]
        if let bot {
            rows = (try? db.query("SELECT * FROM runs WHERE bot_id = ? ORDER BY started_at DESC LIMIT ?", [bot, limit])) ?? []
        } else {
            rows = (try? db.query("SELECT * FROM runs ORDER BY started_at DESC LIMIT ?", [limit])) ?? []
        }
        return rows.map(Self.run)
    }

    public func run(id: String) -> RunRecord? {
        (try? db.query("SELECT * FROM runs WHERE id = ?", [id]))?.first.map(Self.run)
    }

    public func markInterruptedRuns() {
        _ = try? db.execute("UPDATE runs SET status = 'cancelled', ended_at = ?, error = 'berry quit during the run' WHERE status = 'running'", [Date()])
    }

    public func runCounts(since: Date) -> [String: Int] {
        let rows = (try? db.query("SELECT bot_id, COUNT(*) AS n FROM runs WHERE started_at >= ? AND trigger != 'chat' GROUP BY bot_id", [since])) ?? []
        var out: [String: Int] = [:]
        for r in rows { if let b = r["bot_id"]?.text { out[b] = Int(r["n"]?.int ?? 0) } }
        return out
    }

    static func run(_ r: Row) -> RunRecord {
        RunRecord(id: r["id"]?.text ?? "", botId: r["bot_id"]?.text ?? "",
                  trigger: RunTrigger(rawValue: r["trigger"]?.text ?? "") ?? .manual,
                  status: RunStatus(rawValue: r["status"]?.text ?? "") ?? .failed,
                  startedAt: r["started_at"]?.date ?? Date(), endedAt: r["ended_at"]?.date,
                  summary: r["summary"]?.text, error: r["error"]?.text, costUSD: r["cost_usd"]?.double,
                  eventCount: Int(r["event_count"]?.int ?? 0))
    }

    // MARK: events

    @discardableResult
    public func addEvent(bot: String, source: String, type: String, summary: String, payload: JSONValue) -> Int64 {
        (try? db.execute("INSERT INTO events(bot_id, source, type, summary, payload, created_at) VALUES(?,?,?,?,?,?)",
                         [bot, source, type, summary, payload.jsonString(), Date()])) ?? 0
    }

    public func pendingEvents(bot: String) -> [BotEvent] {
        ((try? db.query("SELECT * FROM events WHERE bot_id = ? AND run_id IS NULL ORDER BY id", [bot])) ?? []).map(Self.event)
    }

    public func claimEvents(ids: [Int64], run: String) {
        guard !ids.isEmpty else { return }
        let marks = ids.map { _ in "?" }.joined(separator: ",")
        _ = try? db.execute("UPDATE events SET run_id = ? WHERE id IN (\(marks))", [run] + ids.map { $0 as SQLBindable })
    }

    public func releaseEvents(run: String) {
        _ = try? db.execute("UPDATE events SET run_id = NULL WHERE run_id = ?", [run])
    }

    public func events(bot: String, limit: Int = 50) -> [BotEvent] {
        ((try? db.query("SELECT * FROM events WHERE bot_id = ? ORDER BY id DESC LIMIT ?", [bot, limit])) ?? []).map(Self.event)
    }

    static func event(_ r: Row) -> BotEvent {
        BotEvent(id: r["id"]?.int ?? 0, botId: r["bot_id"]?.text ?? "", source: r["source"]?.text ?? "",
                 type: r["type"]?.text ?? "", summary: r["summary"]?.text ?? "",
                 payload: JSONValue.parse(r["payload"]?.text ?? "null") ?? .null,
                 createdAt: r["created_at"]?.date ?? Date(), runId: r["run_id"]?.text)
    }

    // MARK: findings

    @discardableResult
    public func addFinding(bot: String, title: String, body: String, url: String?, importance: String, tags: [String], ttlHours: Double?) -> Int64 {
        let expires = ttlHours.map { Date().addingTimeInterval($0 * 3600) }
        return (try? db.execute("INSERT INTO findings(bot_id, title, body, url, importance, tags, created_at, expires_at) VALUES(?,?,?,?,?,?,?,?)",
                                [bot, title, body, url, importance, JSONValue.array(tags.map { .string($0) }).jsonString(), Date(), expires])) ?? 0
    }

    public func findings(bot: String? = nil, sinceHours: Double? = nil, tag: String? = nil, limit: Int = 100) -> [Finding] {
        var sql = "SELECT * FROM findings WHERE (expires_at IS NULL OR expires_at > ?)"
        var params: [SQLBindable] = [Date()]
        if let bot { sql += " AND bot_id = ?"; params.append(bot) }
        if let sinceHours { sql += " AND created_at >= ?"; params.append(Date().addingTimeInterval(-sinceHours * 3600)) }
        if let tag { sql += " AND tags LIKE ?"; params.append("%\"\(tag)\"%") }
        sql += " ORDER BY id DESC LIMIT ?"
        params.append(limit)
        return ((try? db.query(sql, params)) ?? []).map { r in
            Finding(id: r["id"]?.int ?? 0, botId: r["bot_id"]?.text ?? "", title: r["title"]?.text ?? "",
                    body: r["body"]?.text ?? "", url: r["url"]?.text, importance: r["importance"]?.text ?? "normal",
                    tags: JSONValue.parse(r["tags"]?.text ?? "[]")?.array?.compactMap(\.string) ?? [],
                    createdAt: r["created_at"]?.date ?? Date(), expiresAt: r["expires_at"]?.date)
        }
    }

    public func deleteFinding(id: Int64, bot: String) -> Bool {
        let before = findings(bot: bot).count
        _ = try? db.execute("DELETE FROM findings WHERE id = ? AND bot_id = ?", [id, bot])
        return findings(bot: bot).count < before
    }

    // MARK: alerts

    @discardableResult
    public func addAlert(bot: String, level: AlertLevel, kind: AlertKind, title: String, body: String, url: String?, refId: Int64? = nil) -> Int64 {
        let state: AlertState = level == .log ? .resolved : .active
        return (try? db.execute("INSERT INTO alerts(bot_id, level, kind, title, body, url, ref_id, state, created_at, resolved_at, resolution) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                                [bot, level.rawValue, kind.rawValue, title, body, url, refId, state.rawValue, Date(),
                                 level == .log ? Date() : nil, level == .log ? "logged" : nil])) ?? 0
    }

    public func alert(id: Int64) -> Alert? {
        (try? db.query("SELECT * FROM alerts WHERE id = ?", [id]))?.first.map(Self.alert)
    }

    public func activeAlerts() -> [Alert] {
        ((try? db.query("SELECT * FROM alerts WHERE state = 'active' ORDER BY level DESC, id DESC")) ?? []).map(Self.alert)
    }

    public func alerts(bot: String, limit: Int = 50) -> [Alert] {
        ((try? db.query("SELECT * FROM alerts WHERE bot_id = ? ORDER BY id DESC LIMIT ?", [bot, limit])) ?? []).map(Self.alert)
    }

    public func resolveAlert(id: Int64, resolution: String) {
        _ = try? db.execute("UPDATE alerts SET state = 'resolved', resolution = ?, resolved_at = ? WHERE id = ?", [resolution, Date(), id])
    }

    public func resolveAlerts(kind: AlertKind, refId: Int64, resolution: String) {
        _ = try? db.execute("UPDATE alerts SET state = 'resolved', resolution = ?, resolved_at = ? WHERE kind = ? AND ref_id = ? AND state != 'resolved'",
                            [resolution, Date(), kind.rawValue, refId])
    }

    public func snoozeAlert(id: Int64, until: Date) {
        _ = try? db.execute("UPDATE alerts SET state = 'snoozed', snoozed_until = ? WHERE id = ?", [until, id])
    }

    /// Wakes snoozed alerts whose time has come; returns them.
    public func unsnoozeDue() -> [Alert] {
        let due = ((try? db.query("SELECT * FROM alerts WHERE state = 'snoozed' AND snoozed_until <= ?", [Date()])) ?? []).map(Self.alert)
        for a in due { _ = try? db.execute("UPDATE alerts SET state = 'active', snoozed_until = NULL WHERE id = ?", [a.id]) }
        return due
    }

    static func alert(_ r: Row) -> Alert {
        Alert(id: r["id"]?.int ?? 0, botId: r["bot_id"]?.text ?? "",
              level: AlertLevel(rawValue: Int(r["level"]?.int ?? 1)) ?? .log,
              kind: AlertKind(rawValue: r["kind"]?.text ?? "") ?? .notice,
              title: r["title"]?.text ?? "", body: r["body"]?.text ?? "", url: r["url"]?.text, refId: r["ref_id"]?.int,
              state: AlertState(rawValue: r["state"]?.text ?? "") ?? .active, resolution: r["resolution"]?.text,
              createdAt: r["created_at"]?.date ?? Date(), snoozedUntil: r["snoozed_until"]?.date, resolvedAt: r["resolved_at"]?.date)
    }

    // MARK: approvals

    public func addApproval(bot: String, kind: String, summary: String, details: String, payload: JSONValue) -> Int64 {
        (try? db.execute("INSERT INTO approvals(bot_id, kind, summary, details, payload, status, created_at) VALUES(?,?,?,?,?,?,?)",
                         [bot, kind, summary, details, payload.jsonString(), ApprovalStatus.pending.rawValue, Date()])) ?? 0
    }

    public func approval(id: Int64) -> Approval? {
        guard let r = (try? db.query("SELECT * FROM approvals WHERE id = ?", [id]))?.first else { return nil }
        return Approval(id: r["id"]?.int ?? 0, botId: r["bot_id"]?.text ?? "", kind: r["kind"]?.text ?? "",
                        summary: r["summary"]?.text ?? "", details: r["details"]?.text ?? "",
                        payload: JSONValue.parse(r["payload"]?.text ?? "null") ?? .null,
                        status: ApprovalStatus(rawValue: r["status"]?.text ?? "") ?? .pending, result: r["result"]?.text,
                        createdAt: r["created_at"]?.date ?? Date())
    }

    public func setApproval(id: Int64, status: ApprovalStatus, result: String?) {
        _ = try? db.execute("UPDATE approvals SET status = ?, result = ? WHERE id = ?", [status.rawValue, result, id])
    }

    // MARK: role proposals

    public func addRoleProposal(bot: String, newRole: String, reason: String) -> Int64 {
        // A newer proposal supersedes older pending ones.
        _ = try? db.execute("UPDATE role_proposals SET status = 'denied' WHERE bot_id = ? AND status = 'pending'", [bot])
        return (try? db.execute("INSERT INTO role_proposals(bot_id, new_role, reason, status, created_at) VALUES(?,?,?,?,?)",
                                [bot, newRole, reason, ApprovalStatus.pending.rawValue, Date()])) ?? 0
    }

    public func roleProposal(id: Int64) -> RoleProposal? {
        (try? db.query("SELECT * FROM role_proposals WHERE id = ?", [id]))?.first.map(Self.proposal)
    }

    public func pendingRoleProposal(bot: String) -> RoleProposal? {
        (try? db.query("SELECT * FROM role_proposals WHERE bot_id = ? AND status = 'pending' ORDER BY id DESC LIMIT 1", [bot]))?.first.map(Self.proposal)
    }

    public func setRoleProposal(id: Int64, status: ApprovalStatus) {
        _ = try? db.execute("UPDATE role_proposals SET status = ? WHERE id = ?", [status.rawValue, id])
    }

    static func proposal(_ r: Row) -> RoleProposal {
        RoleProposal(id: r["id"]?.int ?? 0, botId: r["bot_id"]?.text ?? "", newRole: r["new_role"]?.text ?? "",
                     reason: r["reason"]?.text ?? "", status: ApprovalStatus(rawValue: r["status"]?.text ?? "") ?? .pending,
                     createdAt: r["created_at"]?.date ?? Date())
    }

    // MARK: chat

    @discardableResult
    public func addChat(bot: String, role: ChatMessage.Role, text: String) -> Int64 {
        (try? db.execute("INSERT INTO chat(bot_id, role, text, created_at) VALUES(?,?,?,?)", [bot, role.rawValue, text, Date()])) ?? 0
    }

    public func chat(bot: String, limit: Int = 300) -> [ChatMessage] {
        let rows = (try? db.query("SELECT * FROM (SELECT * FROM chat WHERE bot_id = ? ORDER BY id DESC LIMIT ?) ORDER BY id", [bot, limit])) ?? []
        return rows.map { r in
            ChatMessage(id: r["id"]?.int ?? 0, botId: r["bot_id"]?.text ?? "",
                        role: ChatMessage.Role(rawValue: r["role"]?.text ?? "") ?? .bot,
                        text: r["text"]?.text ?? "", createdAt: r["created_at"]?.date ?? Date())
        }
    }

    public func clearChat(bot: String) {
        _ = try? db.execute("DELETE FROM chat WHERE bot_id = ?", [bot])
    }

    // MARK: cleanup

    public func deleteBotData(bot: String) {
        for table in ["runs", "events", "findings", "alerts", "approvals", "role_proposals", "chat"] {
            _ = try? db.execute("DELETE FROM \(table) WHERE bot_id = ?", [bot])
        }
        deleteKeys(prefix: "bot:\(bot):")
        deleteKeys(prefix: "github:\(bot)")
    }
}
