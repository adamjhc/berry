import BerryCore
import SwiftUI

/// The editable parts of a bot's configuration, shared by the new-bot card and bot settings.
struct ConfigFields: Equatable {
    var title: String
    var summary: String
    var model: String
    var schedule: Schedule
    var sources: SourcesConfig
    var capabilities: [Capability]
    var connectors: [String]
    var builtinTools: [String]
    var allowRules: [String]

    init(_ c: BotConfig) {
        title = c.title; summary = c.summary; model = c.model; schedule = c.schedule; sources = c.sources
        capabilities = c.capabilities; connectors = c.connectors; builtinTools = c.builtinTools; allowRules = c.allowRules
    }

    init(_ d: BotDraft) {
        title = d.title; summary = d.summary; model = d.model; schedule = d.schedule; sources = d.sources
        capabilities = d.capabilities; connectors = d.connectors; builtinTools = d.builtinTools; allowRules = d.allowRules
    }

    func apply(to c: inout BotConfig) {
        c.title = title; c.summary = summary; c.model = model; c.schedule = schedule; c.sources = sources
        c.capabilities = capabilities; c.connectors = connectors; c.builtinTools = builtinTools; c.allowRules = allowRules
    }

    func apply(to d: inout BotDraft) {
        d.title = title; d.summary = summary; d.model = model; d.schedule = schedule; d.sources = sources
        d.capabilities = capabilities; d.connectors = connectors; d.builtinTools = builtinTools; d.allowRules = allowRules
    }
}

struct ConfigEditor: View {
    @Binding var fields: ConfigFields
    let engine: Engine
    @State private var detecting = false
    @State private var newTime = "09:00"

    static let models = ["sonnet", "opus", "haiku"]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionBox(title: "Job") {
                LabeledContent("Title") { TextField("PR Shepherd", text: $fields.title).textFieldStyle(.roundedBorder) }
                LabeledContent("Responsibility") { TextField("One sentence", text: $fields.summary, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...3) }
                LabeledContent("Model") {
                    HStack {
                        Picker("", selection: modelChoice) {
                            ForEach(Self.models, id: \.self) { Text($0.capitalized).tag($0) }
                            Text("Custom…").tag("custom")
                        }
                        .labelsHidden().frame(width: 140)
                        if !Self.models.contains(fields.model) {
                            TextField("model id", text: $fields.model).textFieldStyle(.roundedBorder).frame(width: 220)
                        }
                    }
                }
            }

            SectionBox(title: "Schedule", subtitle: "Heartbeats. The bot can also move its next wake-up itself.") {
                Toggle(isOn: Binding(get: { fields.schedule.everyMinutes != nil }, set: { fields.schedule.everyMinutes = $0 ? (fields.schedule.everyMinutes ?? 60) : nil })) {
                    HStack {
                        Text("Every")
                        TextField("", value: Binding(get: { fields.schedule.everyMinutes ?? 60 }, set: { fields.schedule.everyMinutes = max(5, $0) }), format: .number)
                            .textFieldStyle(.roundedBorder).frame(width: 64)
                            .disabled(fields.schedule.everyMinutes == nil)
                        Text("minutes")
                    }
                }
                HStack(alignment: .firstTextBaseline) {
                    Text("Daily at")
                    ForEach(fields.schedule.dailyAt, id: \.self) { t in
                        HStack(spacing: 2) {
                            Text(t).monospacedDigit()
                            Button { fields.schedule.dailyAt.removeAll { $0 == t } } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                    TextField("HH:mm", text: $newTime).textFieldStyle(.roundedBorder).frame(width: 64)
                    Button("Add") {
                        if Scheduling.parseTime(newTime) != nil, !fields.schedule.dailyAt.contains(newTime) {
                            fields.schedule.dailyAt.append(newTime)
                            fields.schedule.dailyAt.sort()
                        }
                    }
                }
            }

            SectionBox(title: "Wake on events", subtitle: "Native sources — no Claude usage until something arrives.") {
                Toggle("GitHub: activity on my open PRs (reviews, comments, conflicts)", isOn: $fields.sources.github.enabled)
                if fields.sources.github.enabled {
                    HStack {
                        Text("Check every")
                        TextField("", value: $fields.sources.github.pollSeconds, format: .number).textFieldStyle(.roundedBorder).frame(width: 64)
                        Text("seconds")
                        Spacer()
                    }
                    .padding(.leading, 20)
                    LineListField(label: "Only these repos (owner/repo, optional)", items: $fields.sources.github.repos).padding(.leading, 20)
                }
                Toggle("Slack: messages that reach me", isOn: $fields.sources.slack.enabled)
                if fields.sources.slack.enabled {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Direct messages", isOn: $fields.sources.slack.directMessages)
                        Toggle("Mentions of me or my groups", isOn: $fields.sources.slack.mentions)
                        Toggle("Replies in threads I'm in", isOn: $fields.sources.slack.myThreads)
                        Toggle("My own messages there (so it knows I've replied)", isOn: $fields.sources.slack.ownMessages)
                        LineListField(label: "Every message in these channels", items: $fields.sources.slack.channels)
                        if !engine.slackConfigured {
                            Label("Connect Slack in berry's Settings first.", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                        }
                    }
                    .padding(.leading, 20)
                }
            }

            SectionBox(title: "Tools") {
                ForEach(Capability.allCases, id: \.self) { cap in
                    Toggle(cap.label, isOn: Binding(get: { fields.capabilities.contains(cap) }, set: { on in
                        if on { if !fields.capabilities.contains(cap) { fields.capabilities.append(cap) } } else { fields.capabilities.removeAll { $0 == cap } }
                    }))
                }
                Divider()
                Text("Built-in Claude tools").font(.callout.weight(.medium))
                HStack {
                    ForEach(BotConfig.defaultBuiltinTools, id: \.self) { t in
                        Toggle(t, isOn: Binding(get: { fields.builtinTools.contains(t) }, set: { on in
                            if on { if !fields.builtinTools.contains(t) { fields.builtinTools.append(t) } } else { fields.builtinTools.removeAll { $0 == t } }
                        }))
                        .toggleStyle(.checkbox)
                    }
                }
                LineListField(label: "Allowed commands (permission rules, one per line, e.g. Bash(gh pr view:*))", items: $fields.allowRules)
                Divider()
                HStack {
                    Text("claude.ai connectors").font(.callout.weight(.medium))
                    Spacer()
                    Button(detecting ? "Detecting…" : "Detect") {
                        detecting = true
                        Task { await engine.probeConnectors(); detecting = false }
                    }
                    .disabled(detecting).buttonStyle(.link)
                }
                let known = Array(Set(engine.settings.knownConnectors + fields.connectors)).sorted()
                if known.isEmpty {
                    Text("None detected. Connectors come from the claude.ai account `claude` is logged in to.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(known, id: \.self) { c in
                    Toggle(c, isOn: Binding(get: { fields.connectors.contains(c) }, set: { on in
                        if on { if !fields.connectors.contains(c) { fields.connectors.append(c) } } else { fields.connectors.removeAll { $0 == c } }
                    }))
                }
            }
        }
    }

    var modelChoice: Binding<String> {
        Binding(get: { Self.models.contains(fields.model) ? fields.model : "custom" },
                set: { fields.model = $0 == "custom" ? "claude-sonnet-5-5" : $0 })
    }
}

/// Edits a list of strings as newline-separated text.
struct LineListField: View {
    let label: String
    @Binding var items: [String]
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.system(.callout, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(height: max(44, CGFloat(min(items.count + 1, 6)) * 18 + 10))
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1)))
                .onChange(of: text) { _, new in
                    let parsed = new.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    if parsed != items { items = parsed }
                }
        }
        .onAppear { text = items.joined(separator: "\n") }
    }
}

struct BotSettingsView: View {
    @Bindable var model: AppModel
    let bot: BotConfig
    @State private var fields: ConfigFields?
    @State private var confirmDelete = false

    var engine: Engine { model.engine }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if fields != nil {
                    ConfigEditor(fields: Binding(get: { fields! }, set: { fields = $0 }), engine: engine)
                }
                HStack {
                    Button("Delete \(bot.displayName)…", role: .destructive) { confirmDelete = true }
                    Spacer()
                    Button("Discard changes") { fields = ConfigFields(bot) }.disabled(fields == ConfigFields(bot))
                    Button("Save") {
                        guard let f = fields else { return }
                        var c = bot
                        f.apply(to: &c)
                        engine.updateBot(c)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(fields == ConfigFields(bot))
                    .keyboardShortcut("s", modifiers: .command)
                }
            }
            .padding(20)
        }
        .onAppear { fields = ConfigFields(bot) }
        .confirmationDialog("Delete \(bot.displayName)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                engine.deleteBot(bot.id)
                model.selection = engine.bots.first.map { .bot($0.id) }
            }
        } message: {
            Text("Its playbook history stays in the bots git repo, but its runs, alerts and chat are removed.")
        }
    }
}
