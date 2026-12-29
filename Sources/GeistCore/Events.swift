import CoreGraphics
import Foundation
import SQLite3

/// Something that happened. Persisted so other processes can follow; delivered in-process to subscribers.
public struct Event: Codable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case focus       // switched window: app, bundle, title, url
        case snapshot    // new content snapshot: app, bundle, title, url, ref, chars
        case idle        // no input for idleAfter seconds
        case active      // input resumed after idle: idleSeconds
        case episode     // episode closed: ref, title, minutes
    }
    public var id: Int64?
    public var ts: Date
    public var kind: Kind
    public var data: [String: String]
    public init(_ kind: Kind, _ data: [String: String] = [:], ts: Date = Date()) { self.kind = kind; self.data = data; self.ts = ts }

    public var jsonLine: String {
        var o: [String: Any] = ["ts": ISO8601DateFormatter().string(from: ts), "kind": kind.rawValue]
        if let id { o["id"] = id }
        for (k, v) in data { o[k] = v }
        return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// In-process pub/sub + persistence.
public final class EventBus: @unchecked Sendable {
    public let store: Store
    private var subs: [(Event.Kind?, (Event) -> Void)] = []
    private let lock = NSLock()
    public init(store: Store) { self.store = store }

    public func subscribe(_ kind: Event.Kind? = nil, _ f: @escaping (Event) -> Void) { lock.lock(); subs.append((kind, f)); lock.unlock() }

    @discardableResult
    public func emit(_ e: Event) -> Event {
        var ev = e
        ev.id = try? store.insert(e)
        lock.lock(); let s = subs; lock.unlock()
        for (k, f) in s where k == nil || k == e.kind { f(ev) }
        return ev
    }
}

extension Store {
    func migrateEvents() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS events(id INTEGER PRIMARY KEY, ts REAL NOT NULL, kind TEXT NOT NULL, data TEXT);
        CREATE INDEX IF NOT EXISTS events_ts ON events(ts);
        """)
    }

    @discardableResult
    public func insert(_ e: Event) throws -> Int64 {
        try q.sync {
            let data = (try? JSONSerialization.data(withJSONObject: e.data)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            try run("INSERT INTO events(ts,kind,data) VALUES(?,?,?)", [e.ts.timeIntervalSince1970, e.kind.rawValue, data])
            return sqlite3_last_insert_rowid(db)
        }
    }

    /// Events after `afterID` (for followers) and/or since a time.
    public func events(afterID: Int64 = 0, since: Date? = nil, kinds: [Event.Kind]? = nil, limit: Int = 500) throws -> [Event] {
        try q.sync {
            var sql = "SELECT id,ts,kind,data FROM events WHERE id>?"; var args: [Any?] = [afterID]
            if let since { sql += " AND ts>=?"; args.append(since.timeIntervalSince1970) }
            if let kinds, !kinds.isEmpty { sql += " AND kind IN (" + kinds.map { _ in "?" }.joined(separator: ",") + ")"; args += kinds.map { $0.rawValue } }
            sql += " ORDER BY id ASC LIMIT ?"; args.append(limit)
            return try rows(sql, args) { st in
                var e = Event(Event.Kind(rawValue: text(st, 2)) ?? .focus,
                              (try? JSONSerialization.jsonObject(with: Data(text(st, 3).utf8)) as? [String: String]) ?? [:],
                              ts: Date(timeIntervalSince1970: sqlite3_column_double(st, 1)))
                e.id = sqlite3_column_int64(st, 0); return e
            }
        }
    }

    public func lastEventID() throws -> Int64 { try q.sync { try rows("SELECT COALESCE(max(id),0) FROM events", []) { sqlite3_column_int64($0, 0) }.first ?? 0 } }

    /// Called from inside `prune` (already on the store queue).
    func pruneEvents(days: Int = 7) throws { try run("DELETE FROM events WHERE ts<?", [Date().addingTimeInterval(-Double(days) * 86400).timeIntervalSince1970]) }
}

/// System idle detection via the HID event timestamp.
public enum Idle {
    public static var seconds: TimeInterval {
        // kCGAnyInputEventType is ~0; not exposed as a Swift constant.
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max) ?? .null)
    }
}
