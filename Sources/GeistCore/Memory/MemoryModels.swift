import Foundation

public struct Episode: Codable, Sendable, Equatable {
    public var id: Int64?
    public var start: Date
    public var end: Date
    public var title: String
    public var apps: [String]
    public var urls: [String]
    public var summary: String?
    public var focusCount: Int
    public init(start: Date, end: Date, title: String, apps: [String], urls: [String], summary: String? = nil, focusCount: Int) {
        self.start = start
        self.end = end
        self.title = title
        self.apps = apps
        self.urls = urls
        self.summary = summary
        self.focusCount = focusCount
    }
    public var duration: TimeInterval { end.timeIntervalSince(start) }
}

public enum EntityKind: String, Codable, Sendable, CaseIterable {
    case person, repo, pr, issue, ticket, channel, thread, email, url, project, doc
}

public struct Entity: Codable, Sendable, Equatable {
    public var id: Int64?
    public var kind: EntityKind
    public var key: String
    public var name: String
    public var url: String?
    public var firstSeen: Date
    public var lastSeen: Date
    public var mentionCount: Int
    public init(
        kind: EntityKind, key: String, name: String, url: String? = nil, firstSeen: Date = Date(), lastSeen: Date = Date(),
        mentionCount: Int = 0
    ) {
        self.kind = kind
        self.key = key
        self.name = name
        self.url = url
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.mentionCount = mentionCount
    }
}

public struct Mention: Codable, Sendable {
    public var entityID: Int64
    public var kind: Kind
    public var refID: Int64
    public var ts: Date
    public var context: String?
    public init(entityID: Int64, kind: Kind, refID: Int64, ts: Date, context: String? = nil) {
        self.entityID = entityID
        self.kind = kind
        self.refID = refID
        self.ts = ts
        self.context = context
    }
}
