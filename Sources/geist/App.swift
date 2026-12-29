import AppKit
import GeistCore
import SwiftUI

@MainActor
final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    let store: Store
    var config: Config
    var state = AppState.load()
    let recorder: Recorder
    let model: GraphModel
    let settings: SettingsModel
    var window: NSWindow?
    private var settingsWindow: NSWindow?
    var statusItem: NSStatusItem?
    var timer: Timer?
    private var beats = 0
    private var configProblem: String?
    var initialSelection: String?

    init(store: Store, config: Config) {
        self.store = store
        self.config = config
        settings = SettingsModel(config: config)
        let model = GraphModel(store: store)
        self.model = model
        recorder = Recorder(store: store, config: config) { [weak model] in
            DispatchQueue.main.async { MainActor.assumeIsolated { model?.reload() } }
        }
        recorder.isPaused = state.isPaused
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = Self.mainMenu()
        applyAppearance()
        settings.onChange = { [weak self] in self?.use($0) }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "point.3.connected.trianglepath.dotted", accessibilityDescription: "Geist")
        item.menu = NSMenu()
        item.menu?.delegate = self
        statusItem = item
        if !AXElement.trusted { _ = AXElement.requestTrust() }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.beat() }
        }
        refine()
        showWindow()
        if let id = initialSelection { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.model.select(id) } }
    }

    private func beat() {
        beats += 1
        reloadConfig()
        tick(refine: beats % 24 == 0)
    }

    private func reloadConfig() {
        do {
            let fresh = try Config.read()
            configProblem = nil
            if settings.fileProblem != nil { settings.fileProblem = nil }
            guard fresh != config else { return }
            settings.config = fresh
            use(fresh)
            Log.info("config.toml reloaded", "app")
        } catch {
            let problem = "\(error)"
            if problem != configProblem { Log.error("config.toml unreadable, keeping the previous settings: \(problem)", "app") }
            configProblem = problem
            if settings.fileProblem != problem { settings.fileProblem = problem }
        }
    }

    private func use(_ fresh: Config) {
        let isReclassified = fresh.rules != config.rules || fresh.ignore != config.ignore
        config = fresh
        recorder.config = fresh
        if isReclassified { refine() }
    }

    private func tick(refine wantRefine: Bool = false) {
        let trusted = AXElement.trusted
        if trusted, !recorder.isRunning { recorder.start() }
        model.accessibility = trusted
        model.capturing = trusted && recorder.isRunning && !recorder.isPaused
        if wantRefine, !model.capturing { refine() }
    }

    private func refine() {
        let store = store
        let config = config
        DispatchQueue.global(qos: .utility).async { [weak self] in
            do { _ = try Refiner.run(store: store, config: config) } catch { Log.error("refine failed: \(error)", "app") }
            DispatchQueue.main.async { self?.model.reload() }
        }
    }

    private var actions: AppActions {
        AppActions(
            refresh: { [weak self] in self?.refine() }, togglePause: { [weak self] in self?.togglePause() },
            grantAccessibility: { [weak self] in self?.grantAccessibility() }, setAppearance: { [weak self] in self?.setAppearance($0) },
            openSettings: { [weak self] in self?.showSettings() })
    }

    @objc func showWindow() {
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Geist"
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.backgroundColor = Theme.canvasNS
            w.contentView = NSHostingView(rootView: RootView(model: model, actions: actions))
            w.setFrameAutosaveName("GeistGraph")
            if w.frame.origin == .zero { w.center() }
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func showSettings() {
        reloadConfig()
        if settingsWindow == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Geist Settings"
            w.isReleasedWhenClosed = false
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.backgroundColor = Theme.canvasNS
            w.contentView = NSHostingView(rootView: SettingsView(settings: settings, model: model, actions: actions))
            w.center()
            w.setFrameAutosaveName("GeistSettings")
            settingsWindow = w
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    // MARK: appearance

    private func applyAppearance() {
        NSApp.appearance = state.appearance.native
        model.appearance = state.appearance
    }

    private func setAppearance(_ appearance: Appearance) {
        state.appearance = appearance
        do { try state.save() } catch { Log.error("saving the appearance failed: \(error)", "app") }
        applyAppearance()
    }

    @objc func chooseAppearance(_ item: NSMenuItem) {
        guard let appearance = (item.representedObject as? String).flatMap(Appearance.init(rawValue:)) else { return }
        setAppearance(appearance)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(chooseAppearance) {
            item.state = item.representedObject as? String == state.appearance.rawValue ? .on : .off
        }
        return true
    }

    // MARK: menus

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?) {
            let i = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            i.target = self
        }
        add("Open Geist", #selector(showWindow))
        add("Settings…", #selector(showSettings))
        menu.addItem(.separator())
        if !AXElement.trusted {
            add("Grant Accessibility to capture the screen…", #selector(grantAccessibility))
        } else if recorder.isPaused {
            add("Resume capture", #selector(togglePause))
        } else {
            add("Pause capture", #selector(togglePause))
        }
        add("Refresh now", #selector(refreshNow))
        menu.addItem(.separator())
        add("Quit Geist", #selector(quit))
    }

    @objc func grantAccessibility() {
        _ = AXElement.requestTrust()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc func togglePause() {
        state.pausedUntil = state.isPaused ? nil : .distantFuture
        do { try state.save() } catch { Log.error("saving the pause failed: \(error)", "app") }
        recorder.isPaused = state.isPaused
        tick()
    }
    @objc func refreshNow() { refine() }
    @objc func quit() { NSApp.terminate(nil) }

    static func mainMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: "About Geist", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Geist", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Geist", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let view = NSMenu(title: "View")
        for appearance in Appearance.allCases {
            let title = appearance == .system ? "Use System Appearance" : "\(appearance.title) Appearance"
            view.addItem(withTitle: title, action: #selector(chooseAppearance), keyEquivalent: "").representedObject = appearance.rawValue
        }
        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        for m in [app, edit, view, win] {
            let i = NSMenuItem()
            i.submenu = m
            main.addItem(i)
        }
        return main
    }
}

@MainActor
func runApp(store: Store, config: Config, select: String? = nil, timeline: Bool = false) {
    let app = NSApplication.shared
    let delegate = App(store: store, config: config)
    delegate.initialSelection = select
    if timeline { delegate.model.mode = .timeline }
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
