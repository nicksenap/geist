import Foundation

public struct Config: Decodable, Sendable, Equatable {
    public var snapshotAllowlist: [String] = []
    public var denylist: [String] = [
        "com.1password.1password", "com.agilebits.onepassword7",
        "com.apple.keychainaccess", "com.apple.Passwords", "io.nicksenap.geist",
    ]
    public var denyTitlePatterns: [String] = ["password", "bank", "1password", "incognito", "private browsing"]
    public var denyHosts: [String] = [
        "accounts.google.com", "login.microsoftonline.com", "1password.com", "bitwarden.com", "paypal.com", "stripe.com/dashboard",
    ]
    public var maskSecrets: Bool = true
    public var snapshotIntervalSeconds: Double = 5
    public var snapshotEnabled: Bool = true
    public var focusLogEnabled: Bool = true
    public var maxVisibleTextBytes: Int = 40_000
    public var maxNodes: Int = 3000
    public var retainFocusDays: Int = 0
    public var retainSnapshotDays: Int = 0
    public var piSessionsDir: String = "~/.pi/agent/sessions"
    public var browserHistory: Bool = true
    public var githubLookup: Bool = true
    public var rules: [Rule] = []
    public var ignore: [String] = []

    public var classifier: Classifier { Classifier(rules: rules, ignore: ignore) }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case snapshotAllowlist, denylist, denyTitlePatterns, denyHosts, maskSecrets, snapshotIntervalSeconds, snapshotEnabled
        case focusLogEnabled, maxVisibleTextBytes, maxNodes, retainFocusDays, retainSnapshotDays, piSessionsDir, browserHistory
        case githubLookup, rules, ignore
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        snapshotAllowlist = try c.decodeIfPresent([String].self, forKey: .snapshotAllowlist) ?? d.snapshotAllowlist
        denylist = try c.decodeIfPresent([String].self, forKey: .denylist) ?? d.denylist
        denyTitlePatterns = try c.decodeIfPresent([String].self, forKey: .denyTitlePatterns) ?? d.denyTitlePatterns
        denyHosts = try c.decodeIfPresent([String].self, forKey: .denyHosts) ?? d.denyHosts
        maskSecrets = try c.decodeIfPresent(Bool.self, forKey: .maskSecrets) ?? d.maskSecrets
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
        rules = try c.decodeIfPresent([Rule].self, forKey: .rules) ?? d.rules
        ignore = try c.decodeIfPresent([String].self, forKey: .ignore) ?? d.ignore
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
}
