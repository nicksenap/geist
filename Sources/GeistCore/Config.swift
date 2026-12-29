import Foundation

public struct Config: Codable, Sendable {
    /// Snapshot the text of windows of these bundle ids only. Empty = every app that is not denied.
    public var snapshotAllowlist: [String] = []
    /// Never capture anything (not even focus events' titles) from these apps.
    public var denylist: [String] = [
        "com.1password.1password", "com.agilebits.onepassword7",
        "com.apple.keychainaccess", "com.apple.Passwords", "io.nicksenap.geist",
    ]
    /// Window-title substrings that suppress capture (case-insensitive).
    public var denyTitlePatterns: [String] = ["password", "bank", "1password", "incognito", "private browsing"]
    /// URL hosts (suffix match) never captured.
    public var denyHosts: [String] = ["accounts.google.com", "login.microsoftonline.com", "1password.com", "bitwarden.com", "paypal.com", "stripe.com/dashboard"]
    /// Mask secrets (API keys, tokens, card numbers…) before storing.
    public var maskSecrets: Bool = true
    /// Recording paused until this time (nil = not paused; .distantFuture = indefinitely).
    public var pausedUntil: Date? = nil
    public var snapshotIntervalSeconds: Double = 5
    public var snapshotEnabled: Bool = true
    public var focusLogEnabled: Bool = true
    public var maxVisibleTextBytes: Int = 40_000
    public var maxNodes: Int = 3000
    /// Retention in days per table (0 = forever).
    public var retainFocusDays: Int = 0
    public var retainSnapshotDays: Int = 0
    /// Directory of pi agent sessions to ingest; "" = off.
    public var piSessionsDir: String = "~/.pi/agent/sessions"
    /// Read the history of Chromium browsers (every page opened, not only what was in front).
    public var browserHistory: Bool = true
    /// Look up PR and issue titles and states with the `gh` CLI.
    public var githubLookup: Bool = true

    public init() {}

    /// Tolerant decoding: missing keys keep their defaults, so new fields don't reset an existing config.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        snapshotAllowlist = try c.decodeIfPresent([String].self, forKey: .snapshotAllowlist) ?? d.snapshotAllowlist
        denylist = try c.decodeIfPresent([String].self, forKey: .denylist) ?? d.denylist
        denyTitlePatterns = try c.decodeIfPresent([String].self, forKey: .denyTitlePatterns) ?? d.denyTitlePatterns
        denyHosts = try c.decodeIfPresent([String].self, forKey: .denyHosts) ?? d.denyHosts
        maskSecrets = try c.decodeIfPresent(Bool.self, forKey: .maskSecrets) ?? d.maskSecrets
        pausedUntil = try c.decodeIfPresent(Date.self, forKey: .pausedUntil)
        snapshotIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .snapshotIntervalSeconds) ?? d.snapshotIntervalSeconds
        snapshotEnabled = try c.decodeIfPresent(Bool.self, forKey: .snapshotEnabled) ?? d.snapshotEnabled
        focusLogEnabled = try c.decodeIfPresent(Bool.self, forKey: .focusLogEnabled) ?? d.focusLogEnabled
        maxVisibleTextBytes = try c.decodeIfPresent(Int.self, forKey: .maxVisibleTextBytes) ?? d.maxVisibleTextBytes
        maxNodes = try c.decodeIfPresent(Int.self, forKey: .maxNodes) ?? d.maxNodes
        retainFocusDays = try c.decodeIfPresent(Int.self, forKey: .retainFocusDays) ?? d.retainFocusDays
        retainSnapshotDays = try c.decodeIfPresent(Int.self, forKey: .retainSnapshotDays) ?? d.retainSnapshotDays
        piSessionsDir = try c.decodeIfPresent(String.self, forKey: .piSessionsDir) ?? d.piSessionsDir
        browserHistory = try c.decodeIfPresent(Bool.self, forKey: .browserHistory) ?? d.browserHistory
        githubLookup = try c.decodeIfPresent(Bool.self, forKey: .githubLookup) ?? d.githubLookup
    }

    /// `GEIST_HOME` overrides the data directory (tests, a second profile).
    public static var dir: URL {
        let d: URL
        if let home = ProcessInfo.processInfo.environment["GEIST_HOME"], !home.isEmpty {
            d = URL(fileURLWithPath: (home as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Geist", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    public static var dbPath: URL { dir.appendingPathComponent("geist.db") }
    public static var configPath: URL { dir.appendingPathComponent("config.json") }

    public static func load() -> Config {
        guard let data = try? Data(contentsOf: configPath) else { let c = Config(); try? c.save(); return c }
        do { return try JSONDecoder().decode(Config.self, from: data) }
        catch { Log.error("config.json unreadable (\(error)); using defaults without overwriting", "config"); return Config() }
    }

    public func save() throws {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: Config.configPath)
    }

    public func isDenied(bundleID: String, title: String, url: String? = nil) -> Bool {
        if denylist.contains(bundleID) { return true }
        let t = title.lowercased()
        if denyTitlePatterns.contains(where: { t.contains($0.lowercased()) }) { return true }
        if let url, let u = URL(string: url), let host = u.host?.lowercased() {
            let hostPath = host + u.path.lowercased()
            if denyHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) || hostPath.hasPrefix($0) }) { return true }
        }
        return false
    }

    public var isPaused: Bool { if let p = pausedUntil { return p > Date() }; return false }
}
