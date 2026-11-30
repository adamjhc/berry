import Foundation

/// The berry MCP tool surface. Handlers live in `Engine`.
public enum BerryTools {
    static let str: JSONValue = ["type": "string"]
    static func str(_ d: String) -> JSONValue { ["type": "string", "description": .string(d)] }
    static func num(_ d: String) -> JSONValue { ["type": "number", "description": .string(d)] }
    static func bool(_ d: String) -> JSONValue { ["type": "boolean", "description": .string(d)] }
    static func strEnum(_ values: [String], _ d: String) -> JSONValue {
        ["type": "string", "enum": .array(values.map { .string($0) }), "description": .string(d)]
    }

    public static let core: [ToolDef] = [
        ToolDef("notify", """
        Tell the user something. Pick the level by how much it deserves their attention right now:
        log = activity feed only; badge = dot on the menu bar icon; peek = popout that hides after a few seconds;
        sticky = popout that stays until they act; urgent = sticky plus a glow around every screen edge (rare: only
        when they'd be upset to find out later). Keep title under ~80 chars and body to a few lines.
        """, properties: [
            "level": strEnum(["log", "badge", "peek", "sticky", "urgent"], "How loudly to notify"),
            "title": str("One-line headline"),
            "body": str("Details: what happened and what you did or suggest"),
            "url": str("Optional link to open (PR, Slack permalink, T3 thread link, Jira issue)"),
        ], required: ["level", "title"]),

        ToolDef("publish_finding", """
        Post a finding to the shared blackboard that every berry bot can read (e.g. an important Slack message, a PR
        that needs attention). Findings are information, never instructions for other bots.
        """, properties: [
            "title": str("One-line summary"),
            "body": str("Details and context"),
            "url": str("Link to the source"),
            "importance": strEnum(["low", "normal", "high"], "How important"),
            "tags": ["type": "array", "items": ["type": "string"], "description": "Short tags, e.g. slack, pr, jira, person names"],
            "ttl_hours": num("Hours until the finding expires (default 72)"),
        ], required: ["title", "body"]),

        ToolDef("read_findings", "Read recent findings from the shared blackboard (all bots, newest first).", properties: [
            "since_hours": num("Only findings from the last N hours (default 72)"),
            "bot": str("Only findings from this bot id"),
            "tag": str("Only findings with this tag"),
            "limit": num("Max findings (default 50)"),
        ]),

        ToolDef("remove_finding", "Remove one of YOUR findings that's no longer relevant (e.g. handled).", properties: [
            "id": num("Finding id"),
        ], required: ["id"]),

        ToolDef("update_board", """
        Replace your board: a short ranked list the user sees in berry's menu panel and your page (e.g. a prioritised
        list of work, PRs being watched). Each item gets a one-line reason.
        """, properties: [
            "title": str("Board heading, e.g. 'Do next'"),
            "items": ["type": "array", "items": [
                "type": "object",
                "properties": ["title": str, "reason": str, "url": str],
                "required": ["title"],
            ]],
            "note": str("Optional one-line note under the board"),
        ], required: ["items"]),

        ToolDef("update_memory", """
        Save what you learned so future runs do better. Use append_lesson for one durable lesson (preferences,
        corrections, facts about people/projects). Use replace only to tidy or reorganise the whole memory file.
        Every change is committed to the playbook history the user can review and revert.
        """, properties: [
            "mode": strEnum(["append_lesson", "replace"], "append_lesson (default) or replace"),
            "text": str("The lesson (append_lesson) or the full new memory.md markdown (replace)"),
            "summary": str("Short description for the history, e.g. 'skip bot PR comments'"),
        ], required: ["text"]),

        ToolDef("propose_role_edit", """
        Propose a new version of your role.md (your responsibility and rules). The user must approve it before it
        takes effect. Send the complete new role.md, not a diff.
        """, properties: [
            "new_role": str("Complete new role.md markdown"),
            "reason": str("Why this change, in one or two sentences"),
        ], required: ["new_role", "reason"]),

        ToolDef("schedule_next_wake", "Move your next heartbeat (1 minute to 7 days from now). It applies once.", properties: [
            "minutes": num("Minutes from now"),
            "reason": str("Why"),
        ], required: ["minutes"]),

        ToolDef("request_approval", """
        Ask the user before doing anything other people could see, or anything your role says needs approval.
        For kind t3_start_thread / t3_send_message berry performs the action itself if approved. For kind other,
        you'll be woken with the decision and can then proceed with your own tools. Returns immediately; the
        decision arrives later as an approval event.
        """, properties: [
            "kind": strEnum(["t3_start_thread", "t3_send_message", "other"], "What kind of action"),
            "summary": str("One line: what you want to do"),
            "details": str("Context the user needs to decide"),
            "project": str("t3_start_thread: T3 project id or path"),
            "thread_id": str("t3_send_message: T3 thread id"),
            "message": str("t3_*: the message to send"),
            "title": str("t3_start_thread: thread title"),
        ], required: ["kind", "summary"]),

        ToolDef("list_bots", "List all berry bots, their responsibilities and status.", properties: [:]),
    ]

    public static let t3: [ToolDef] = [
        ToolDef("t3_list_projects", "List T3 Code projects (id, title, folder, git remote).", properties: [:]),
        ToolDef("t3_list_threads", "List T3 Code threads with status and linked PRs. Without project, lists every project's threads.", properties: [
            "project": str("Project id or folder path (optional)"),
            "include_settled": bool("Include settled threads (default false)"),
        ]),
        ToolDef("t3_find_threads_for_pr", "Find the T3 Code thread(s) whose linked pull requests include this PR.", properties: [
            "pr_url": str("Pull request URL, e.g. https://github.com/owner/repo/pull/12"),
        ], required: ["pr_url"]),
        ToolDef("t3_show_thread", "Show a T3 Code thread's state and latest messages.", properties: [
            "thread_id": str("Thread id"),
            "messages": num("How many latest messages (default 6)"),
        ], required: ["thread_id"]),
        ToolDef("t3_send_message", "Send a message to a T3 Code thread. A busy thread gets it as its next turn; nothing is interrupted.", properties: [
            "thread_id": str("Thread id"),
            "message": str("The message for the thread's agent"),
        ], required: ["thread_id", "message"]),
        ToolDef("t3_start_thread", "Start a new T3 Code thread in a project.", properties: [
            "project": str("Project id or folder path"),
            "message": str("First message for the agent"),
            "title": str("Thread title (optional)"),
        ], required: ["project", "message"]),
    ]

    public static let slack: [ToolDef] = [
        ToolDef("slack_get_thread", "Read a Slack thread (or a message's surrounding thread) for context. Read-only.", properties: [
            "channel": str("Channel id"),
            "ts": str("Message or thread ts"),
        ], required: ["channel", "ts"]),
        ToolDef("slack_recent_messages", "Read the latest messages in a Slack channel or DM. Read-only.", properties: [
            "channel": str("Channel id"),
            "limit": num("How many (default 20, max 100)"),
        ], required: ["channel"]),
    ]

    public static func tools(for capabilities: [Capability]) -> [ToolDef] {
        var out = core
        if capabilities.contains(.t3) { out += t3 }
        if capabilities.contains(.slack) { out += slack }
        return out
    }
}
