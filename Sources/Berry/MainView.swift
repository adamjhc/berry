import AppKit
import BerryCore
import SwiftUI

struct MainView: View {
    @Bindable var model: AppModel
    var onLaunchAtLoginChange: () -> Void
    var engine: Engine { model.engine }

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                Section("Berries") {
                    ForEach(engine.bots) { b in
                        SidebarBotRow(bot: b, engine: engine).tag(SidebarSelection.bot(b.id))
                    }
                }
                Section {
                    Label("Settings", systemImage: "gearshape").tag(SidebarSelection.appSettings)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 210, ideal: 240)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Toggle(isOn: Binding(get: { !engine.settings.pausedAll }, set: { engine.setPausedAll(!$0) })) {
                        Text(engine.settings.pausedAll ? "All bots paused" : "Bots running").font(.callout)
                    }
                    .toggleStyle(.switch).controlSize(.small)
                    Button { model.showingNewBot = true } label: {
                        Label("New bot", systemImage: "plus").frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                }
                .padding(12)
            }
        } detail: {
            switch model.selection {
            case .bot(let id):
                if let bot = engine.bot(id) {
                    BotDetailView(model: model, bot: bot).id(id)
                } else {
                    EmptyState(model: model)
                }
            case .appSettings:
                AppSettingsView(model: model, onLaunchAtLoginChange: onLaunchAtLoginChange)
            case nil:
                EmptyState(model: model)
            }
        }
        .sheet(isPresented: $model.showingNewBot) {
            NewBotView(model: model)
        }
        .onAppear {
            if model.selection == nil, let first = engine.bots.first { model.selection = .bot(first.id) }
        }
    }
}

struct SidebarBotRow: View {
    let bot: BotConfig
    let engine: Engine

    var body: some View {
        let rt = engine.runtime[bot.id] ?? BotRuntime()
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                BerryAvatar(berry: bot.berry, size: 28, dimmed: !bot.enabled)
                StatusDot(bot: bot, runtime: rt, paused: engine.settings.pausedAll).offset(x: 2, y: 2)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(bot.displayName).font(.body.weight(.medium))
                Text(bot.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            let count = engine.activeAlerts.filter { $0.botId == bot.id && $0.level.needsYou }.count
            if count > 0 {
                Text("\(count)").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Palette.berry(bot.berry), in: Capsule()).foregroundStyle(.white)
            }
        }
        .padding(.vertical, 3)
    }
}

struct EmptyState: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: -10) {
                ForEach(["strawberry", "blueberry", "raspberry", "gooseberry", "blackcurrant"], id: \.self) { BerryAvatar(berry: $0, size: 54) }
            }
            Text("Bots that work while you do").font(.title2.weight(.semibold))
            Text("Give a berry a responsibility. It works on it by itself, taps you on the shoulder when something matters, and gets better as you teach it.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
            Button { model.showingNewBot = true } label: { Label("Create your first bot", systemImage: "plus") }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Bot detail

struct BotDetailView: View {
    @Bindable var model: AppModel
    let bot: BotConfig
    var engine: Engine { model.engine }

    var body: some View {
        VStack(spacing: 0) {
            header
            Picker("", selection: $model.tab) {
                ForEach(DetailTab.allCases) { t in
                    if t == .playbook, engine.pendingRoleProposals[bot.id] != nil {
                        Text("Playbook •").tag(t)
                    } else {
                        Text(t.rawValue).tag(t)
                    }
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 420)
            .padding(.bottom, 10)
            Divider()
            switch model.tab {
            case .chat: ChatView(model: model, bot: bot)
            case .playbook: PlaybookView(model: model, bot: bot)
            case .activity: ActivityView(model: model, bot: bot)
            case .settings: BotSettingsView(model: model, bot: bot)
            }
        }
    }

    var header: some View {
        let rt = engine.runtime[bot.id] ?? BotRuntime()
        return HStack(alignment: .center, spacing: 14) {
            BerryAvatar(berry: bot.berry, size: 52, dimmed: !bot.enabled)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(bot.displayName).font(.title2.weight(.semibold))
                    Text(bot.title).font(.title3).foregroundStyle(.secondary)
                }
                Text(bot.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: 6) {
                    StatusDot(bot: bot, runtime: rt, paused: engine.settings.pausedAll)
                    Text(statusLine(bot, rt, paused: engine.settings.pausedAll, includeTitle: false)).font(.caption).foregroundStyle(.secondary)
                    Text("· \(bot.model) · \(rt.runsToday) run\(rt.runsToday == 1 ? "" : "s") today").font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            if rt.isRunning {
                Button { engine.cancelRun(bot.id) } label: { Label("Stop", systemImage: "stop.fill") }
            } else {
                Button { engine.runNow(bot.id) } label: { Label("Run now", systemImage: "play.fill") }
                    .disabled(!bot.enabled)
            }
            Toggle("", isOn: Binding(get: { bot.enabled }, set: { engine.setEnabled(bot.id, $0) }))
                .toggleStyle(.switch).labelsHidden().help(bot.enabled ? "Turn this bot off" : "Turn this bot on")
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }
}

// MARK: - Shared bits

struct SectionBox<Content: View>: View {
    var title: String
    var subtitle: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct MarkdownText: View {
    let text: String

    var body: some View {
        if let attr = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            Text(attr).textSelection(.enabled)
        } else {
            Text(text).textSelection(.enabled)
        }
    }
}
