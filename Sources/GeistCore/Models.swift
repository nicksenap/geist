import Foundation

/// Focus timeline entry: you switched to this window at `ts`.
public struct FocusEvent: Codable, Sendable {
    public var id: Int64?
    public var ts: Date
    public var app: String
    public var bundleID: String
    public var windowTitle: String
    public var url: String?

    public init(ts: Date = Date(), app: String, bundleID: String, windowTitle: String, url: String? = nil) {
        self.ts = ts; self.app = app; self.bundleID = bundleID; self.windowTitle = windowTitle; self.url = url
    }
}

/// Passive content snapshot: the visible text of a window when it changed.
public struct Snapshot: Codable, Sendable {
    public var id: Int64?
    public var ts: Date
    public var app: String
    public var bundleID: String
    public var windowTitle: String
    public var url: String?
    public var text: String
    public var hash: String

    public init(ts: Date = Date(), app: String, bundleID: String, windowTitle: String, url: String?, text: String, hash: String) {
        self.ts = ts; self.app = app; self.bundleID = bundleID; self.windowTitle = windowTitle
        self.url = url; self.text = text; self.hash = hash
    }
}

/// The kind of raw row a mention or a search hit points at.
public enum Kind: String, Codable, Sendable { case focus, snapshot, episode, session, visit }

/// A search hit across any table.
public struct Hit: Codable, Sendable {
    public var kind: Kind
    public var id: Int64
    public var ts: Date
    public var app: String
    public var windowTitle: String
    public var url: String?
    public var snippet: String
    public var score: Double
}
