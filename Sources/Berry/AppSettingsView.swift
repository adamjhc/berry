import AppKit
import BerryCore
import SwiftUI

struct AppSettingsView: View {
    @Bindable var model: AppModel
    var onLaunchAtLoginChange: () -> Void
    @State private var userToken = ""
    @State private var appToken = ""
    @State private var detecting = false
    @State private var claudePath = ""
    @State private var ghPath = ""
    @State private var t3Path = ""

    var engine: Engine { model.engine }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Settings").font(.title2.weight(.semibold))

                SectionBox(title: "General") {
                    Toggle("Bots running", isOn: Binding(get: { !engine.settings.pausedAll }, set: { engine.setPausedAll(!$0) }))
                    Toggle("Open berry at login", isOn: Binding(get: { engine.settings.launchAtLogin }, set: { v in
                        engine.updateSettings { $0.launchAtLogin = v }
                        onLaunchAtLoginChange()
                    }))
                    LabeledContent("Dismiss urgent glow") { Text("⌃⌥⌘B").monospaced() }
                    HStack {
                        Button("Open data folder") { NSWorkspace.shared.open(engine.paths.root) }
                        Button("Copy berryctl path") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(engine.berryctlPath, forType: .string)
                        }
                    }
                }

                SectionBox(title: "Claude", subtitle: "berry drives your own `claude` CLI, using whatever subscription it's logged in to.") {
                    toolRow("claude", detected: engine.tools?.claude, override: $claudePath, help: "Install Claude Code and run `claude` once to log in.")
                    HStack {
                        Text("claude.ai connectors").font(.callout.weight(.medium))
                        Spacer()
                        Button(detecting ? "Detecting…" : "Detect connectors") {
                            detecting = true
                            Task { await engine.probeConnectors(); detecting = false }
                        }
                        .disabled(detecting)
                    }
                    Text(engine.settings.knownConnectors.isEmpty ? "None detected yet." : engine.settings.knownConnectors.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary)
                    if let w = engine.rateLimitWarning {
                        Label(w, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                    }
                }

                SectionBox(title: "GitHub & T3 Code") {
                    toolRow("gh", detected: engine.tools?.gh, override: $ghPath, help: "Install the GitHub CLI and run `gh auth login`.")
                    toolRow("t3", detected: engine.tools?.t3, override: $t3Path, help: "T3 Code installs `t3` at ~/.t3/bin/t3.")
                    HStack {
                        Spacer()
                        Button("Save paths") {
                            engine.updateSettings {
                                $0.claudePath = claudePath.isEmpty ? nil : claudePath
                                $0.ghPath = ghPath.isEmpty ? nil : ghPath
                                $0.t3Path = t3Path.isEmpty ? nil : t3Path
                            }
                        }
                        Button("Re-detect") { Task { await engine.refreshToolPaths() } }
                    }
                }

                slack
            }
            .padding(20)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .onAppear {
            claudePath = engine.settings.claudePath ?? ""
            ghPath = engine.settings.ghPath ?? ""
            t3Path = engine.settings.t3Path ?? ""
        }
    }

    var slack: some View {
        SectionBox(title: "Slack", subtitle: "Your own Slack app, read-only, connected with Socket Mode — no public webhook needed.") {
            HStack {
                Circle().fill(slackColor).frame(width: 8, height: 8)
                Text(engine.slackStatus.label).font(.callout)
                Spacer()
                if engine.slackConfigured {
                    Button("Reconnect") { engine.configureSlack() }
                    Button("Disconnect", role: .destructive) { engine.disconnectSlack() }
                }
            }
            DisclosureGroup("Set up the Slack app (5 minutes)") {
                VStack(alignment: .leading, spacing: 8) {
                    step(1, "Copy berry's app manifest.") {
                        Button("Copy manifest") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(SlackManifest.yaml, forType: .string)
                        }
                    }
                    step(2, "Create a new app “From an app manifest”, pick your workspace, paste it (YAML).") {
                        Link("Open api.slack.com/apps", destination: URL(string: "https://api.slack.com/apps?new_app=1")!)
                    }
                    step(3, "Basic Information → App-Level Tokens → Generate a token with the connections:write scope. That's the xapp- token.") { EmptyView() }
                    step(4, "Install App → Install to Workspace. Copy the User OAuth Token (xoxp-).") { EmptyView() }
                    step(5, "Paste both below.") { EmptyView() }
                }
                .padding(.top, 6)
            }
            SecureField(engine.slackConfigured ? "User OAuth token (saved — paste to replace)" : "User OAuth token (xoxp-…)", text: $userToken)
                .textFieldStyle(.roundedBorder)
            SecureField(engine.slackConfigured ? "App-level token (saved — paste to replace)" : "App-level token (xapp-…)", text: $appToken)
                .textFieldStyle(.roundedBorder)
            HStack {
                Text("Tokens are stored in your macOS Keychain.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Save & connect") {
                    engine.saveSlackTokens(user: userToken.isEmpty ? nil : userToken, app: appToken.isEmpty ? nil : appToken)
                    userToken = ""
                    appToken = ""
                }
                .buttonStyle(.borderedProminent)
                .disabled(userToken.isEmpty && appToken.isEmpty)
            }
        }
    }

    var slackColor: Color {
        switch engine.slackStatus {
        case .connected: return .green
        case .connecting: return .yellow
        case .failed: return .red
        default: return .gray
        }
    }

    func step<V: View>(_ n: Int, _ text: String, @ViewBuilder trailing: () -> V) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("\(n).").monospacedDigit().foregroundStyle(.secondary)
            Text(text).font(.callout)
            Spacer()
            trailing()
        }
    }

    func toolRow(_ name: String, detected: String?, override: Binding<String>, help: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: detected == nil ? "xmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(detected == nil ? .red : .green)
                Text(name).font(.callout.monospaced().weight(.medium))
                Text(detected ?? "not found").font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if detected == nil { Text(help).font(.caption).foregroundStyle(.orange) }
            TextField("Custom path (optional)", text: override).textFieldStyle(.roundedBorder).font(.caption.monospaced())
        }
    }
}
