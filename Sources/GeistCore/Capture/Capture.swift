import AppKit
import ApplicationServices
import CryptoKit

/// Describes the frontmost window right now (shared by all three modes).
public struct Frontmost {
    public var app: NSRunningApplication
    public var appElement: AXElement
    public var window: AXElement?
    public var focused: AXElement?
    public var title: String
    public var bundleID: String
    public var name: String

    public static func current() -> Frontmost? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let appEl = AXElement.app(pid: app.processIdentifier)
        if Frontmost.needsChromiumKick(app.bundleIdentifier ?? "") { appEl.enableChromiumAccessibility() }
        let focused = appEl.focusedElement
        let window = appEl.focusedWindow ?? focused?.window()
        return Frontmost(app: app, appElement: appEl, window: window, focused: focused,
                         title: window?.title ?? "", bundleID: app.bundleIdentifier ?? "",
                         name: app.localizedName ?? app.bundleIdentifier ?? "?")
    }

    /// Chromium-based apps (browsers + Electron) that need AXManualAccessibility to expose content.
    static let chromiumHints = ["chrome", "chromium", "brave", "edgemac", "vivaldi", "thebrowser", "slack", "linear", "discord", "notion", "figma", "spotify", "vscode", "code", "cursor", "electron"]
    static func needsChromiumKick(_ bundle: String) -> Bool {
        let b = bundle.lowercased(); return chromiumHints.contains { b.contains($0) }
    }

    public var isBrowser: Bool {
        ["com.google.Chrome", "com.apple.Safari", "org.mozilla.firefox", "company.thebrowser.Browser",
         "com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi"].contains(bundleID)
    }

    /// Root for text extraction: the web area in browsers (skips toolbar/tab strip), else the window.
    public func contentRoot(maxNodes: Int) -> AXElement? {
        guard let w = window else { return nil }
        if isBrowser {
            if let web = focused?.ancestor(role: "AXWebArea") { return web }
            // Chromium builds the content tree lazily after AXManualAccessibility is set; retry briefly.
            for attempt in 0..<4 {
                if let web = w.findBFS(maxNodes: max(maxNodes, 4000), { $0.role == "AXWebArea" }) {
                    if attempt > 0 { Log.debug("AXWebArea appeared after \(attempt) retries", "capture") }
                    return web
                }
                appElement.enableChromiumAccessibility()
                Thread.sleep(forTimeInterval: 0.15)
            }
            Log.debug("no AXWebArea found in \(bundleID); falling back to window", "capture")
        }
        return w
    }

    public func url(maxNodes: Int) -> String? {
        if let f = focused, let u = f.urlString { return u }
        guard let w = window else { return nil }
        if let u = w.urlString { return u }
        if isBrowser { return w.webURL(maxNodes: maxNodes) }
        return nil
    }
}

public enum Capture {
    /// Mode 2/3 share this: a cheap description of the frontmost window.
    public static func focusEvent(config: Config) -> FocusEvent? {
        guard let fm = Frontmost.current() else { return nil }
        if config.isDenied(bundleID: fm.bundleID, title: fm.title) {
            return FocusEvent(app: fm.name, bundleID: fm.bundleID, windowTitle: "[redacted]")
        }
        let url = fm.isBrowser ? fm.url(maxNodes: 400) : nil
        if config.isDenied(bundleID: fm.bundleID, title: fm.title, url: url) {
            return FocusEvent(app: fm.name, bundleID: fm.bundleID, windowTitle: "[redacted]")
        }
        return FocusEvent(app: fm.name, bundleID: fm.bundleID, windowTitle: fm.title, url: url)
    }

    /// Mode 3: visible text of the frontmost window, if its app is allowlisted.
    public static func snapshot(config: Config) -> Snapshot? {
        guard let fm = Frontmost.current() else { return nil }
        guard config.snapshotAllowlist.isEmpty || config.snapshotAllowlist.contains(fm.bundleID) else { Log.debug("skip \(fm.bundleID) not allowlisted", "snapshot"); return nil }
        if config.isDenied(bundleID: fm.bundleID, title: fm.title) { Log.debug("skip denied '\(fm.title)'", "snapshot"); return nil }
        let url = fm.isBrowser ? fm.url(maxNodes: 400) : nil
        if config.isDenied(bundleID: fm.bundleID, title: fm.title, url: url) { Log.debug("skip denied host \(url ?? "")", "snapshot"); return nil }
        guard let w = fm.contentRoot(maxNodes: config.maxNodes) else { Log.debug("no window/content root for \(fm.bundleID)", "snapshot"); return nil }
        let t0 = Date()
        var text = w.visibleText(maxNodes: config.maxNodes, maxBytes: config.maxVisibleTextBytes)
        if config.maskSecrets { let (o, n) = Mask.apply(text); text = o; if n > 0 { Log.info("masked \(n) secrets", "snapshot") } }
        Log.debug("walk \(fm.bundleID) \(text.count)ch in \(Int(Date().timeIntervalSince(t0)*1000))ms", "snapshot")
        guard text.count > 20 else { return nil }
        return Snapshot(app: fm.name, bundleID: fm.bundleID, windowTitle: fm.title, url: url, text: text, hash: sha(text))
    }

    static func sha(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
