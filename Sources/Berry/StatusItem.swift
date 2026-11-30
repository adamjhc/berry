import AppKit
import BerryCore
import Observation
import SwiftUI

@MainActor
final class StatusItemController: NSObject {
    let engine: Engine
    let model: AppModel
    let presenter: AlertPresenter
    let item: NSStatusItem
    let popover = NSPopover()
    private var lastState: MenuIconState?

    init(engine: Engine, model: AppModel, presenter: AlertPresenter) {
        self.engine = engine
        self.model = model
        self.presenter = presenter
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        item.button?.image = MenuIcon.image(.idle(running: false))
        item.button?.target = self
        item.button?.action = #selector(toggle(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.setAccessibilityLabel("berry")

        let controller = NSHostingController(rootView: MenuPanelView(model: model, close: { [weak self] in self?.popover.performClose(nil) }))
        controller.sizingOptions = .preferredContentSize
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.animates = true
        observe()
    }

    var buttonFrame: NSRect? {
        guard let button = item.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    @objc func toggle(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
        } else if let button = item.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            NSApp.activate()
        }
    }

    private func observe() {
        let state = withObservationTracking {
            computeState()
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.observe() }
        }
        if state != lastState {
            lastState = state
            item.button?.image = MenuIcon.image(state)
            item.button?.toolTip = tooltip(state)
        }
    }

    private func computeState() -> MenuIconState {
        let alerts = engine.activeAlerts
        // Something waiting on you beats every other state, even pause.
        if let top = alerts.filter({ $0.level.needsYou }).max(by: { $0.level < $1.level }) {
            let berry = engine.bot(top.botId)?.berry ?? "raspberry"
            return .needsYou(hex: Roster.species(berry).hex)
        }
        if engine.settings.pausedAll { return .paused }
        if engine.rateLimitWarning != nil { return .rateLimited }
        if alerts.contains(where: { $0.level == .badge || $0.level == .peek }) { return .badge }
        return .idle(running: engine.runtime.values.contains { $0.isRunning })
    }

    private func tooltip(_ s: MenuIconState) -> String {
        switch s {
        case .paused: return "berry — all bots paused"
        case .needsYou: return "berry — something needs you"
        case .rateLimited: return "berry — Claude usage limit reached"
        case .badge: return "berry — updates"
        case .idle(let running): return running ? "berry — working" : "berry"
        }
    }
}

// MARK: - Menu panel

struct MenuPanelView: View {
    @Bindable var model: AppModel
    var close: () -> Void
    var engine: Engine { model.engine }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let warning = engine.rateLimitWarning {
                        Label {
                            Text("Claude usage limit reached. Bots will retry on their next heartbeat.")
                                .font(.callout)
                            Text(warning).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }
                    let needs = engine.activeAlerts.filter { $0.level.needsYou }
                    if !needs.isEmpty {
                        section("Needs you") {
                            ForEach(needs) { a in AlertCard(alert: a, model: model, compact: true, onAction: {}) }
                        }
                    }
                    let updates = engine.activeAlerts.filter { !$0.level.needsYou }
                    if !updates.isEmpty {
                        section("Updates", trailing: AnyView(Button("Clear") { engine.clearBadges(); for a in updates { engine.resolveAlert(a.id, "seen") } }
                            .buttonStyle(.link).font(.caption))) {
                            ForEach(updates.prefix(6)) { a in UpdateRow(alert: a, model: model, close: close) }
                        }
                    }
                    section("Berries") {
                        if engine.bots.isEmpty {
                            Text("No bots yet. Create one to get started.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(engine.bots) { b in
                            BotRow(bot: b, model: model, close: close)
                        }
                    }
                    ForEach(engine.bots.filter { engine.boards[$0.id] != nil && !(engine.boards[$0.id]!.items.isEmpty) }) { b in
                        BoardSummary(bot: b, board: engine.boards[b.id]!, limit: 5)
                    }
                }
                .padding(14)
            }
            .frame(maxHeight: 560)
            Divider()
            footer
        }
        .frame(width: 360)
    }

    var header: some View {
        HStack(spacing: 10) {
            BerryAvatar(berry: "raspberry", size: 22)
            Text("berry").font(.headline)
            Spacer()
            Toggle(isOn: Binding(get: { !engine.settings.pausedAll }, set: { engine.setPausedAll(!$0) })) {
                Text(engine.settings.pausedAll ? "Paused" : "Running").font(.caption).foregroundStyle(.secondary)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .help("Pause or resume all bots")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    var footer: some View {
        HStack {
            Button { close(); model.newBot() } label: { Label("New bot", systemImage: "plus") }
            Spacer()
            Button { close(); model.open(bot: nil) } label: { Image(systemName: "macwindow") }.help("Open berry")
            Button { close(); model.openSettings() } label: { Image(systemName: "gearshape") }.help("Settings")
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.help("Quit berry")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    func section<Content: View>(_ title: String, trailing: AnyView? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if let trailing { trailing }
            }
            content()
        }
    }
}

struct BotRow: View {
    let bot: BotConfig
    let model: AppModel
    var close: () -> Void
    @State private var hovering = false

    var body: some View {
        let engine = model.engine
        let rt = engine.runtime[bot.id] ?? BotRuntime()
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                BerryAvatar(berry: bot.berry, size: 30, dimmed: !bot.enabled || engine.settings.pausedAll)
                StatusDot(bot: bot, runtime: rt, paused: engine.settings.pausedAll).offset(x: 2, y: 2)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(bot.displayName).font(.callout.weight(.medium))
                Text(statusLine(bot, rt, paused: engine.settings.pausedAll))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Toggle("", isOn: Binding(get: { bot.enabled }, set: { engine.setEnabled(bot.id, $0) }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        .padding(6)
        .background(hovering ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { close(); model.open(bot: bot.id) }
    }
}

func statusLine(_ bot: BotConfig, _ rt: BotRuntime, paused: Bool, includeTitle: Bool = true) -> String {
    let state: String
    if rt.isRunning { state = "working…" }
    else if !bot.enabled { state = "off" }
    else if paused { state = "paused" }
    else if let e = rt.sourceError { state = e }
    else if rt.lastStatus == .rateLimited { state = "usage limit, retrying" }
    else if let next = rt.nextWake { state = "next \(relative(next))" }
    else { state = "waiting for events" }
    return includeTitle ? "\(bot.title) · \(state)" : state.prefix(1).capitalized + state.dropFirst()
}

func relative(_ date: Date) -> String {
    let s = date.timeIntervalSinceNow
    if abs(s) < 60 { return s >= 0 ? "now" : "just now" }
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .short
    return f.localizedString(for: date, relativeTo: Date())
}

struct StatusDot: View {
    let bot: BotConfig
    let runtime: BotRuntime
    let paused: Bool

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
    }

    var color: Color {
        if runtime.isRunning { return .blue }
        if !bot.enabled || paused { return .gray }
        if runtime.sourceError != nil || runtime.lastStatus == .failed { return .red }
        if runtime.lastStatus == .rateLimited { return .orange }
        return .green
    }
}

struct UpdateRow: View {
    let alert: Alert
    let model: AppModel
    var close: () -> Void

    var body: some View {
        let engine = model.engine
        let bot = engine.bot(alert.botId)
        HStack(alignment: .top, spacing: 8) {
            BerryAvatar(berry: bot?.berry ?? "raspberry", size: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.title).font(.callout).lineLimit(2)
                if !alert.body.isEmpty { Text(alert.body).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 4)
            if let url = alert.url.flatMap(URL.init(string:)) {
                Button { NSWorkspace.shared.open(url); engine.resolveAlert(alert.id, "opened") } label: { Image(systemName: "arrow.up.right.square") }
                    .buttonStyle(.borderless)
            }
            Button { engine.resolveAlert(alert.id, "seen") } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
        }
    }
}

struct BoardSummary: View {
    let bot: BotConfig
    let board: Board
    var limit: Int = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                BerryAvatar(berry: bot.berry, size: 14)
                Text("\(board.title.uppercased()) · \(bot.displayName.uppercased())").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            ForEach(board.items.prefix(limit)) { item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(item.rank).").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        if let url = item.url.flatMap(URL.init(string:)) {
                            Link(item.title, destination: url).font(.callout).lineLimit(1).multilineTextAlignment(.leading)
                        } else {
                            Text(item.title).font(.callout).lineLimit(1)
                        }
                        if let r = item.reason { Text(r).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }
            }
        }
    }
}
