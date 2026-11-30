# berry — v1 spec

berry is a macOS menu bar app that runs autonomous AI bots ("berries"). You give a bot a
responsibility; it works on it by itself, tells you when something matters, and gets better
as you teach it. Every bot is personified by a unique berry.

## Principles

- **Personal first, open source.** berry never handles Anthropic credentials. It drives the
  `claude` CLI already installed and logged in on the machine, so each user brings their own
  subscription.
- **Bots coordinate and alert; they don't do the work behind your back.** Code changes happen
  in T3 Code threads you can watch. Anything visible to other people needs your approval.
- **Teaching is explicit and reversible.** Every lesson is a git commit you can read and revert.

## Platform

- Native Swift / SwiftUI, single process, **macOS 27+**.
- Runs as a menu bar app (no Dock icon), launches at login (`SMAppService`), on by default.
- Bots only run while the app runs.

## Bots

| Field | Notes |
| --- | --- |
| Berry | Unique real berry from a roster (~27). Suffix `II`, `III`… when the roster is exhausted. |
| Title | Short responsibility name, e.g. "PR Shepherd". |
| Model | Picker per bot. Default `sonnet`. |
| Schedule | Heartbeat: every N minutes and/or daily at fixed times. The bot can move its next wake with `schedule_next_wake`. |
| Sources | Native event triggers: GitHub, Slack. |
| Capabilities | Extra berry tools: `t3`, `slack` (read-only). |
| Connectors | claude.ai connectors (e.g. Atlassian) the bot may use. Others are blocked. |
| Tools | Built-in Claude tools + Bash allow-patterns (e.g. `Bash(gh pr view:*)`). Never bypass mode. |
| Enabled | Per-bot toggle. There is also a global pause-all toggle. |

### Creating a bot

You type a responsibility. Claude drafts the whole config (title, model, schedule, sources,
capabilities, connectors, tools, starting `role.md`) using only berry's known building blocks.
You review and edit the draft as a card, then confirm. berry assigns the berry.

### Files

```
~/Library/Application Support/berry/
  berry.sqlite          runs, events, findings, alerts, approvals, chat, source state
  berry.sock            unix socket: berry MCP relay + berryctl
  bots/                 git repo — every playbook change is a commit
    <berry-id>/
      config.json
      role.md           responsibility + rules. Changes need your approval.
      memory.md         lessons learned. The bot edits it freely.
      work/             scratch cwd for runs (git-ignored)
  runs/<berry-id>/<run-id>.jsonl   raw stream-json transcripts
```

## Running Claude

- Every autonomous run is a **fresh** `claude -p --output-format stream-json` session; context
  comes only from `role.md`, `memory.md`, other bots' summaries and the trigger payload.
- Chat is a separate, **resumed** session per bot (`--session-id` then `--resume`).
- Isolation: `--setting-sources ""` (no user CLAUDE.md, hooks, plugins, local MCP servers),
  berry's own `--mcp-config`. If the bot has no connectors, `--strict-mcp-config`; otherwise
  connectors not picked are blocked with `--disallowedTools`.
- Not `--bare`: it skips keychain reads, which breaks subscription auth.
- **Rate limits** are caught: the run is marked rate-limited, the menu icon shows a warning,
  and pending events wait for the next heartbeat. No other throttling.

### Triggers and run rules

- Heartbeat per schedule; one run per bot at a time.
- A heartbeat that comes due during a run is skipped.
- Missed heartbeats (sleep, app closed) collapse into one catch-up run.
- Every event that passes a source's native filter wakes the bot. Events that arrive during a
  run are delivered together in the next run.

## berry MCP (the bot's voice)

`berryctl mcp` is a stdio MCP server that relays to the app over the unix socket, with the
bot and run baked into its arguments.

| Tool | Purpose |
| --- | --- |
| `notify` | Alert the user at a level (see below), with optional link. |
| `publish_finding` / `read_findings` | Shared blackboard. Every bot can read every bot's findings; nobody can instruct another bot. |
| `update_board` | The bot's pinned status list (e.g. the prioritiser's ranked list). |
| `update_memory` | Append/replace lessons in `memory.md` (committed). |
| `propose_role_edit` | Propose a new `role.md`; needs your approval. |
| `schedule_next_wake` | Move the next heartbeat (1 min – 7 days). |
| `request_approval` | Ask before anything visible to others. Approved T3 actions are executed by berry; the bot is woken with the outcome. |
| `t3_*` (capability `t3`) | List projects/threads, find the thread that owns a PR, send to a thread, start a thread. |
| `slack_get_thread` (capability `slack`) | Read a Slack thread for context. Read-only. |

## Alerts

Bots choose any level:

1. **log** — activity feed only
2. **badge** — dot on the menu icon
3. **peek** — popout, auto-hides after ~6 s
4. **sticky** — popout, stays until you act
5. **urgent** — sticky + pulsing glow around every screen edge in the berry's colour. No sound.
   Clicks pass through the glow. It stops when you act on the popout or press ⌃⌥⌘B.

Popouts are berry's own floating panel under the menu icon — always on top, **never take
keyboard focus**, stack. Inline actions: open link, reply (opens chat), snooze 1h,
**not important** (writes a lesson to the bot's memory), done. Approvals add Approve / Deny.

## UI

- **Menu bar icon**: monochrome berry. Dot for badges, warning mark when rate-limited, hollow
  when paused, and full colour of the most urgent bot when something needs you.
- **Menu panel**: pause-all, berries with status and per-bot toggles, what needs you, boards.
- **Main window**: sidebar of berries + New bot; per bot tabs **Chat**, **Playbook**
  (role/memory editor, history with revert, pending role proposals), **Activity** (runs,
  alerts, findings, events), **Settings** (model, schedule, sources, capabilities, connectors,
  tools). App settings: claude/gh/t3 paths, Slack tokens, launch at login.

## Integrations

- **GitHub**: native poller via `gh api graphql` (your auth). Emits `review`, `review_comment`,
  `comment`, `conflict` for PRs you authored. Ignores your own comments. First poll is a
  silent baseline.
- **T3 Code**: the `t3` CLI (`thread list/send/start`). Projects are read from T3's state DB
  (read-only). A PR's thread is the one whose `pullRequests` include it.
- **Slack**: your own Slack app (manifest in `slack-app-manifest.yaml`) with a user token
  (`xoxp-`) and an app token (`xapp-`) for Socket Mode, kept in the Keychain. Native filter per
  bot: DMs, mentions (incl. your user groups), replies in threads you're in, chosen channels,
  and your own messages (so bots know you've already replied).
- **Jira**: through the claude.ai Atlassian connector on the account `claude` is logged in to.

## v1 bots

1. **PR bot** — on new review comments or conflicts on your PRs, find the T3 thread that owns
   the PR and send it the fix request. Policy (auto-send vs ask, new threads) lives in `role.md`.
2. **Slack bot** — flags important messages; publishes them as findings.
3. **Prioritiser** — ranks T3 threads, PRs/reviews, Slack findings and assigned Jira issues into
   a board with a one-line reason each. Morning + on demand. Read-only.

## Milestones

1. Shell: menu bar, panel, main window, bot creation, heartbeat, chat, berry MCP, alerts, pause.
2. PR bot: GitHub source + T3 integration.
3. Slack bot: manifest + Socket Mode source.
4. Prioritiser: findings blackboard + Jira via connector.

## Later

Pickable berry personalities. More sources (calendar, files). Signed + notarised releases.
