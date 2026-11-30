import AppKit
import BerryCore
import ServiceManagement
import SwiftUI

enum DetailTab: String, CaseIterable, Identifiable {
    case chat = "Chat", playbook = "Playbook", activity = "Activity", settings = "Settings"
    var id: String { rawValue }
}

enum SidebarSelection: Hashable {
    case bot(String)
    case appSettings
}

/// UI state shared between the menu bar, popouts and the main window.
@MainActor
@Observable
final class AppModel {
    let engine: Engine
    var selection: SidebarSelection?
    var tab: DetailTab = .chat
    var showingNewBot = false
    var chatPrefill: [String: String] = [:]

    @ObservationIgnored var openMainWindow: (() -> Void)?

    init(engine: Engine) { self.engine = engine }

    func open(bot: String?, tab: DetailTab? = nil, prefill: String? = nil) {
        if let bot {
            selection = .bot(bot)
            if let prefill { chatPrefill[bot] = prefill; self.tab = .chat }
        }
        if let tab { self.tab = tab }
        openMainWindow?()
    }

    func openSettings() {
        selection = .appSettings
        openMainWindow?()
    }

    func newBot() {
        showingNewBot = true
        openMainWindow?()
    }
}

@main
struct BerryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var engine: Engine!
    var model: AppModel!
    var statusItem: StatusItemController!
    var presenter: AlertPresenter!
    var hotKey: HotKey?
    var mainWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Build helper: render the app icon and exit (used by scripts/bundle.sh).
        if let i = CommandLine.arguments.firstIndex(of: "--render-icon"), i + 1 < CommandLine.arguments.count {
            let renderer = ImageRenderer(content: AppIconView())
            renderer.scale = 1
            if let cg = renderer.cgImage {
                let rep = NSBitmapImageRep(cgImage: cg)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            }
            exit(0)
        }
        // One berry at a time.
        if let bundleId = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).contains(where: { $0 != .current }) {
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)
        do {
            engine = try Engine()
        } catch {
            let alert = NSAlert()
            alert.messageText = "berry couldn't start"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        model = AppModel(engine: engine)
        model.openMainWindow = { [weak self] in self?.showMainWindow() }
        presenter = AlertPresenter(engine: engine, model: model)
        statusItem = StatusItemController(engine: engine, model: model, presenter: presenter)
        presenter.anchor = { [weak self] in self?.statusItem.buttonFrame }
        engine.onNewAlert = { [weak self] alert in self?.presenter.present(alert) }
        engine.onOpenBot = { [weak self] bot, prefill in self?.model.open(bot: bot, prefill: prefill) }
        hotKey = HotKey(keyCode: 11 /* B */, modifiers: [.command, .option, .control]) { [weak self] in
            self?.presenter.dismissGlow()
        }
        Task {
            await engine.start()
            applyLaunchAtLogin()
            presenter.presentExisting()
            if engine.bots.isEmpty { showMainWindow() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine?.shutdown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applyLaunchAtLogin() {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return }
        let service = SMAppService.mainApp
        if engine.settings.launchAtLogin {
            if service.status != .enabled { try? service.register() }
        } else if service.status == .enabled {
            try? service.unregister()
        }
    }

    func showMainWindow() {
        if mainWindow == nil {
            let root = MainView(model: model, onLaunchAtLoginChange: { [weak self] in self?.applyLaunchAtLogin() })
            let controller = NSHostingController(rootView: root)
            let window = NSWindow(contentViewController: controller)
            window.title = "berry"
            window.setContentSize(NSSize(width: 1040, height: 700))
            window.minSize = NSSize(width: 820, height: 520)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.toolbarStyle = .unified
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            window.setFrameAutosaveName("berry.main")
            mainWindow = window
        }
        NSApp.setActivationPolicy(.regular)
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === mainWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
