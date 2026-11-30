<img src="assets/icon.png" width="96" height="96" alt="">

# berry

Autonomous AI bots in your macOS menu bar. Each bot is a berry.

Give a bot a responsibility — *"watch my PRs and get the right T3 Code thread to fix review comments"*,
*"tell me when something important happens on Slack"*, *"rank my work every morning"* — and it gets on with it:
waking on a schedule or when something happens, telling you only when it matters, and getting better as you
teach it. Every bot is personified by a unique berry: Boysenberry, Blackcurrant, Bilberry…

berry runs on **your own Claude Code**. It drives the `claude` CLI that's already installed and logged in on your
Mac, so bots use your existing Claude subscription. berry never sees or stores your Claude credentials.

## What a bot can do

- **Wake up** on a heartbeat (every N minutes, daily at fixed times, or when it reschedules itself) and on
  **events**: GitHub activity on your PRs, and Slack messages that reach you. Events are filtered natively, so
  nothing costs Claude usage until something relevant arrives.
- **Tell you** at five levels: *log* (activity only), *badge* (dot on the menu icon), *peek* (a popout that hides
  itself), *sticky* (stays until you act), *urgent* (sticky + a pulsing glow around every screen edge). Popouts
  float under the menu icon and **never take keyboard focus**.
- **Share findings** on a blackboard every bot can read — the Slack bot flags an urgent DM, the prioritiser
  ranks it first.
- **Ask first** before anything other people would see. Approve or deny right from the popout.
- **Work with T3 Code**: find the thread that owns a PR, send it a message, or start a new one.
- **Use your claude.ai connectors** (e.g. Atlassian for Jira) — only the ones you pick for that bot.

## Teaching

Each bot has a playbook:

- `role.md` — its responsibility and rules. The bot can only *propose* changes; you approve them.
- `memory.md` — lessons it has learned. It writes these itself when you correct it in chat, and when you hit
  **Not important** on an alert.

The playbooks live in a git repository, so every lesson is a commit you can read, diff and restore.

## Install

1. Download `berry-<version>-macos.zip` from [Releases](https://github.com/adamjhc/berry/releases), unzip, and
   move **berry.app** to Applications.
2. The release isn't notarised yet, so macOS will refuse to open it the first time. Either open
   **System Settings → Privacy & Security** and click **Open Anyway**, or run:
   ```sh
   xattr -dr com.apple.quarantine /Applications/berry.app
   ```
3. Open berry. It lives in the menu bar and opens its window the first time.

### Requirements

- macOS 27 or later
- [Claude Code](https://claude.com/claude-code) installed and logged in (`claude` on your PATH; berry also looks in
  `~/.local/bin`)
- Optional: [GitHub CLI](https://cli.github.com) logged in (`gh auth login`) for PR bots
- Optional: [T3 Code](https://t3.codes) for the `t3` integration
- Optional: a Slack app of your own for Slack bots (below)

### Connect Slack

berry reads Slack through a small Slack app you create in your own workspace. It's read-only and uses Socket
Mode, so no public URL is needed.

1. berry → Settings → Slack → **Copy manifest** (or use [`slack-app-manifest.yaml`](slack-app-manifest.yaml)).
2. [Create an app](https://api.slack.com/apps?new_app=1) → *From an app manifest* → paste it.
3. *Basic Information → App-Level Tokens*: generate a token with `connections:write` (the `xapp-` token).
4. *Install App*: install to your workspace and copy the *User OAuth Token* (`xoxp-`).
5. Paste both into berry. They're stored in your Keychain.

## How it works

```
 menu bar app (SwiftUI)                      your machine
 ┌──────────────────────────┐   spawns    ┌────────────────────────────────────┐
 │ Engine                   │ ──────────▶ │ claude -p --output-format stream-json
 │  scheduler, sources      │             │   --setting-sources "" (isolated)   │
 │  (gh poller, Slack       │             │   --mcp-config → berryctl mcp ──┐   │
 │   Socket Mode)           │             │   --allowedTools <per bot>      │   │
 │  alerts, approvals       │ ◀───────────┼─────── unix socket ─────────────┘   │
 │  SQLite + playbook git   │  berry MCP  └────────────────────────────────────┘
 └──────────────────────────┘  tools: notify, publish_finding, update_memory, …
```

- Every autonomous run is a fresh `claude -p` session. Context comes only from the bot's playbook, the other bots'
  summaries and the events that woke it. Chat is a separate, resumed session.
- Runs are isolated from your personal Claude setup: no user CLAUDE.md, hooks, plugins or local MCP servers.
  Bots only get the tools and connectors you allow.
- When a run hits your Claude usage limit, berry marks it, shows a warning on the menu icon, and retries on the
  bot's next heartbeat.
- Data lives in `~/Library/Application Support/berry` (`berry.sqlite`, `bots/` playbook repo, run transcripts).

See [`docs/SPEC.md`](docs/SPEC.md) for the full design.

## berryctl

The app bundle includes `berryctl` (`berry.app/Contents/MacOS/berryctl`), which talks to the running app:

```sh
berryctl status                 # bots, next wake-ups, alerts
berryctl run boysenberry        # run a bot now
berryctl chat bilberry "what did you flag today?"
berryctl alert berry urgent "Test" "Does the glow work?"
berryctl runs | events <bot> | findings | board <bot> | memory <bot>
berryctl pause | resume
```

Global shortcut: **⌃⌥⌘B** dismisses the urgent screen glow.

## Build from source

Requires Xcode 27 (Swift 6.4).

```sh
swift test                      # unit tests
scripts/bundle.sh               # universal, ad-hoc signed build/berry.app + zip
ARCHS=arm64 scripts/bundle.sh   # faster, Apple silicon only
SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=<profile> scripts/bundle.sh   # signed + notarised
```

`BERRY_HOME=/some/dir` runs a separate copy with its own data.

## License

MIT
