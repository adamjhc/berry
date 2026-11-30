import AppKit
import BerryCore
import Observation
import SwiftUI

/// A floating panel that never becomes key, so popouts never steal keyboard focus.
final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Shows popouts under the menu bar icon and the urgent screen-edge glow.
@MainActor
@Observable
final class AlertPresenter {
    let engine: Engine
    let model: AppModel
    private(set) var shown: [Alert] = []
    var hovering = false { didSet { if !hovering { schedulePeekExpiry() } } }
    private(set) var glowAlertIds: Set<Int64> = []

    @ObservationIgnored var anchor: (() -> NSRect?)?
    @ObservationIgnored private var panel: NonActivatingPanel?
    @ObservationIgnored private var hosting: FirstMouseHostingView<AlertStackView>?
    @ObservationIgnored private var peekDeadlines: [Int64: Date] = [:]
    @ObservationIgnored private var glow: EdgeGlowController?

    static let peekSeconds: TimeInterval = 6
    static let width: CGFloat = 380

    init(engine: Engine, model: AppModel) {
        self.engine = engine
        self.model = model
        observeEngine()
    }

    /// Shows alerts that were already active when berry launched.
    func presentExisting() {
        for a in engine.activeAlerts where a.level.needsYou { present(a) }
    }

    func present(_ alert: Alert) {
        guard alert.level.popsOut else { return }   // badges only show on the icon
        if !shown.contains(where: { $0.id == alert.id }) {
            shown.insert(alert, at: 0)
        }
        if alert.level == .peek {
            peekDeadlines[alert.id] = Date().addingTimeInterval(Self.peekSeconds)
            schedulePeekExpiry()
        }
        if alert.level == .urgent { glowAlertIds.insert(alert.id) }
        update()
    }

    func dismiss(_ id: Int64) {
        shown.removeAll { $0.id == id }
        peekDeadlines[id] = nil
        glowAlertIds.remove(id)
        update()
    }

    func dismissGlow() {
        glowAlertIds.removeAll()
        update()
    }

    private func observeEngine() {
        let active = withObservationTracking { engine.activeAlerts } onChange: { [weak self] in
            DispatchQueue.main.async { self?.observeEngine() }
        }
        // Drop popouts whose alerts were resolved elsewhere (menu, chat, berryctl).
        let activeIds = Set(active.map(\.id))
        let before = shown.count
        shown.removeAll { !activeIds.contains($0.id) }
        glowAlertIds = glowAlertIds.filter { activeIds.contains($0) }
        if shown.count != before { update() }
    }

    private func schedulePeekExpiry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.expirePeeks() }
    }

    private func expirePeeks() {
        guard !hovering else { return }
        let now = Date()
        var changed = false
        for (id, deadline) in peekDeadlines where deadline <= now {
            peekDeadlines[id] = nil
            shown.removeAll { $0.id == id }
            engine.resolveAlert(id, "peeked")
            changed = true
        }
        if changed { update() }
        if !peekDeadlines.isEmpty { schedulePeekExpiry() }
    }

    private func update() {
        if shown.isEmpty {
            panel?.orderOut(nil)
            if hovering { hovering = false }
        } else {
            ensurePanel()
            panel?.orderFrontRegardless()
            DispatchQueue.main.async { [weak self] in self?.layout() }
        }
        updateGlow()
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let p = NonActivatingPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 100),
                                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isMovable = false
        let h = FirstMouseHostingView(rootView: AlertStackView(presenter: self))
        h.sizingOptions = []
        p.contentView = h
        hosting = h
        panel = p
    }

    private func layout() {
        guard let panel, let hosting else { return }
        let size = hosting.fittingSize
        let screen = NSScreen.screens.first { s in anchor?().map { s.frame.intersects($0) } ?? false } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let anchorRect = anchor?() ?? NSRect(x: visible.maxX - 40, y: visible.maxY, width: 20, height: 20)
        var x = anchorRect.midX - size.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        let top = min(anchorRect.minY, visible.maxY) - 4
        let height = min(size.height, visible.height - 20)
        panel.setFrame(NSRect(x: x, y: top - height, width: size.width, height: height), display: true)
    }

    private func updateGlow() {
        let urgent = shown.first { glowAlertIds.contains($0.id) }
        if let urgent {
            let hex = Roster.species(engine.bot(urgent.botId)?.berry ?? "raspberry").hex
            if glow == nil { glow = EdgeGlowController() }
            glow?.show(color: Color(hex: hex))
        } else {
            glow?.hide()
        }
    }
}

struct AlertStackView: View {
    @Bindable var presenter: AlertPresenter

    var body: some View {
        VStack(spacing: 8) {
            ForEach(presenter.shown.prefix(4)) { a in
                AlertCard(alert: a, model: presenter.model, compact: false, onAction: { presenter.dismiss(a.id) })
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if presenter.shown.count > 4 {
                Text("+\(presenter.shown.count - 4) more in the menu")
                    .font(.caption).padding(6)
                    .background(.regularMaterial, in: Capsule())
            }
        }
        .padding(10)
        .frame(width: AlertPresenter.width)
        .fixedSize(horizontal: false, vertical: true)
        .onHover { presenter.hovering = $0 }
        .animation(.spring(duration: 0.3), value: presenter.shown.map(\.id))
    }
}

/// One alert, with inline actions.
struct AlertCard: View {
    let alert: Alert
    let model: AppModel
    var compact: Bool
    var onAction: () -> Void
    @State private var expanded = false

    var engine: Engine { model.engine }

    var body: some View {
        let bot = engine.bot(alert.botId)
        let berry = bot?.berry ?? "raspberry"
        let tint = Palette.berry(berry)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                BerryAvatar(berry: berry, size: compact ? 18 : 24)
                Text(bot?.displayName ?? "berry").font(.caption.weight(.semibold))
                LevelTag(level: alert.level, kind: alert.kind)
                Spacer()
                Text(alert.createdAt, style: .relative).font(.caption2).foregroundStyle(.secondary)
                if !compact {
                    Button { onAction() } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).help("Hide (stays in the menu)")
                }
            }
            Text(alert.title).font(compact ? .callout.weight(.semibold) : .headline).fixedSize(horizontal: false, vertical: true)
            if !alert.body.isEmpty {
                Text(alert.body)
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(expanded ? nil : (compact ? 2 : 4))
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture { expanded.toggle() }
            }
            actions
        }
        .padding(compact ? 10 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if compact {
                RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05))
            } else {
                RoundedRectangle(cornerRadius: 14).fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: compact ? 10 : 14)
                .strokeBorder(alert.level == .urgent ? tint : Color.primary.opacity(0.08), lineWidth: alert.level == .urgent ? 2 : 1)
        }
    }

    @ViewBuilder var actions: some View {
        HStack(spacing: 6) {
            switch alert.kind {
            case .approval:
                Button("Approve") { if let r = alert.refId { engine.decideApproval(r, approve: true) }; onAction() }
                    .buttonStyle(.borderedProminent)
                Button("Deny") { if let r = alert.refId { engine.decideApproval(r, approve: false) }; onAction() }
                Spacer()
                Button("Ask \(engine.bot(alert.botId)?.displayName ?? "bot")") { engine.replyToAlert(alert.id) }.buttonStyle(.link)
            case .roleProposal:
                Button("Review") { model.open(bot: alert.botId, tab: .playbook); onAction() }
                    .buttonStyle(.borderedProminent)
                Button("Decline") { if let r = alert.refId { engine.decideRoleProposal(r, approve: false) }; onAction() }
                Spacer()
            case .notice, .system:
                if let url = alert.url.flatMap(URL.init(string:)) {
                    Button("Open") { NSWorkspace.shared.open(url); engine.resolveAlert(alert.id, "opened"); onAction() }
                        .buttonStyle(.borderedProminent)
                }
                Button("Reply") { engine.replyToAlert(alert.id); onAction() }
                Menu("Snooze") {
                    Button("1 hour") { engine.snoozeAlert(alert.id, hours: 1); onAction() }
                    Button("3 hours") { engine.snoozeAlert(alert.id, hours: 3); onAction() }
                    Button("Tomorrow") { engine.snoozeAlert(alert.id, hours: 16); onAction() }
                }
                .menuStyle(.borderlessButton).fixedSize()
                Spacer()
                if alert.kind == .notice {
                    Button("Not important") { engine.markNotImportant(alert.id); onAction() }
                        .help("Dismiss and teach this bot to notify less for things like this")
                }
                Button("Done") { engine.resolveAlert(alert.id, "done"); onAction() }
            }
        }
        .controlSize(.small)
    }
}

struct LevelTag: View {
    let level: AlertLevel
    let kind: AlertKind

    var body: some View {
        let (text, color): (String, Color) = {
            switch kind {
            case .approval: return ("approval", .purple)
            case .roleProposal: return ("role change", .purple)
            case .system: return ("berry", .gray)
            case .notice:
                switch level {
                case .urgent: return ("urgent", .red)
                case .sticky: return ("needs you", .orange)
                case .peek: return ("fyi", .blue)
                case .badge: return ("update", .gray)
                case .log: return ("log", .gray)
                }
            }
        }()
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

// MARK: - Edge glow

@MainActor
final class EdgeGlowController {
    private var windows: [NSWindow] = []
    private var color: Color = .red

    func show(color: Color) {
        self.color = color
        hide()
        for screen in NSScreen.screens {
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
            w.setFrame(screen.frame, display: false)
            w.level = .screenSaver
            w.backgroundColor = .clear
            w.isOpaque = false
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.contentView = NSHostingView(rootView: EdgeGlowView(color: color))
            w.orderFrontRegardless()
            windows.append(w)
        }
    }

    func hide() {
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
    }
}

struct EdgeGlowView: View {
    let color: Color
    @State private var pulse = false

    var body: some View {
        // Brighten dark berries so the glow reads on dark and light desktops alike.
        let glow = color.mix(with: .white, by: 0.25)
        ZStack {
            Rectangle().strokeBorder(glow, lineWidth: 90).blur(radius: 50).opacity(0.85)
            Rectangle().strokeBorder(glow, lineWidth: 28).blur(radius: 14)
            Rectangle().strokeBorder(glow.mix(with: .white, by: 0.3), lineWidth: 6).blur(radius: 2)
        }
        .opacity(pulse ? 1 : 0.35)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}
