import Foundation

/// A block of activity: contiguous focus events without a long gap, on a coherent set of apps/URLs.
public struct Episode: Codable, Sendable, Equatable {
    public var id: Int64?
    public var start: Date
    public var end: Date
    public var title: String          // derived: dominant window title / entity
    public var apps: [String]         // bundle ids seen, by time share
    public var urls: [String]         // distinct URLs
    public var summary: String?       // LLM, optional
    public var focusCount: Int
    public init(start: Date, end: Date, title: String, apps: [String], urls: [String], summary: String? = nil, focusCount: Int) {
        self.start = start; self.end = end; self.title = title; self.apps = apps; self.urls = urls; self.summary = summary; self.focusCount = focusCount
    }
    public var duration: TimeInterval { end.timeIntervalSince(start) }
}

public enum EntityKind: String, Codable, Sendable, CaseIterable { case person, repo, pr, issue, ticket, channel, thread, email, url, project, doc }

/// Something worth remembering across captures: a person, repo, PR, ticket, URL, project.
public struct Entity: Codable, Sendable, Equatable {
    public var id: Int64?
    public var kind: EntityKind
    public var key: String            // stable identity, e.g. "github:acme/widget-service#385", "slack:C0001", "person:alex kim"
    public var name: String           // display name
    public var url: String?
    public var firstSeen: Date
    public var lastSeen: Date
    public var mentionCount: Int
    public init(kind: EntityKind, key: String, name: String, url: String? = nil, firstSeen: Date = Date(), lastSeen: Date = Date(), mentionCount: Int = 0) {
        self.kind = kind; self.key = key; self.name = name; self.url = url; self.firstSeen = firstSeen; self.lastSeen = lastSeen; self.mentionCount = mentionCount
    }
}

/// Where an entity was seen: links a page claim back to raw truth.
public struct Mention: Codable, Sendable {
    public var entityID: Int64
    public var kind: Kind             // focus | snapshot | session
    public var refID: Int64
    public var ts: Date
    public var context: String?       // short snippet around the mention
    public init(entityID: Int64, kind: Kind, refID: Int64, ts: Date, context: String? = nil) {
        self.entityID = entityID; self.kind = kind; self.refID = refID; self.ts = ts; self.context = context
    }
}
