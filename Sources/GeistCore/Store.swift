import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum StoreError: Error, CustomStringConvertible {
    case sqlite(String)
    public var description: String {
        if case .sqlite(let m) = self { return "sqlite: \(m)" }
        return "store error"
    }
}

public final class Store: @unchecked Sendable {
    var db: OpaquePointer?
    let q = DispatchQueue(label: "geist.store")
    let path: URL
    private static let queueKey = DispatchSpecificKey<ObjectIdentifier>()
    private var isInTransaction = false
    var beforeStatement: (() throws -> Void)?
    var snapCache: [String: (id: Int64, text: String, depth: Int)] = [:]

    public convenience init(path: URL = Config.dbPath) throws {
        try self.init(path: path, beforeStatement: nil, prepare: { _ in })
    }

    init(path: URL, beforeStatement: (() throws -> Void)?, prepare: (OpaquePointer) -> Void) throws {
        self.path = path
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path.path, &handle, flags, nil) == SQLITE_OK, let h = handle else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(handle)))
        }
        db = h
        self.beforeStatement = beforeStatement
        q.setSpecific(key: Self.queueKey, value: ObjectIdentifier(self))
        sqlite3_busy_timeout(h, 5000)
        prepare(h)
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
        try transaction {
            try migrate()
            try migrateMemory()
            try migrateEvents()
            try migrateSessions()
            try migrateVisits()
            try migrateEnrichment()
            try migrateMarks()
            try migrateSnapshotDeltas()
        }
        Log.debug("store open \(path.path)", "store")
    }

    deinit { sqlite3_close(db) }

    // MARK: access

    func sync<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(self) { return try body() }
        return try q.sync(execute: body)
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try sync {
            if isInTransaction { return try body() }
            try exec("BEGIN IMMEDIATE")
            isInTransaction = true
            defer { isInTransaction = false }
            do {
                let result = try body()
                try exec("COMMIT")
                return result
            } catch {
                try? exec("ROLLBACK")
                snapCache.removeAll()
                throw error
            }
        }
    }

    // MARK: schema

    private func migrate() throws {
        try exec(
            """
            CREATE TABLE IF NOT EXISTS focus(
              id INTEGER PRIMARY KEY, ts REAL NOT NULL, app TEXT, bundle TEXT, title TEXT, url TEXT);
            CREATE INDEX IF NOT EXISTS focus_ts ON focus(ts);
            CREATE TABLE IF NOT EXISTS snapshots(
              id INTEGER PRIMARY KEY, ts REAL NOT NULL, app TEXT, bundle TEXT, title TEXT, url TEXT,
              text TEXT, hash TEXT);
            CREATE INDEX IF NOT EXISTS snapshots_ts ON snapshots(ts);
            CREATE INDEX IF NOT EXISTS snapshots_hash ON snapshots(bundle, title, hash);
            CREATE VIRTUAL TABLE IF NOT EXISTS fts USING fts5(
              kind UNINDEXED, ref_id UNINDEXED, ts UNINDEXED, app, title, url, body,
              tokenize='porter unicode61');
            """)
    }

    // MARK: inserts

    @discardableResult
    public func insert(_ f: FocusEvent) throws -> Int64 {
        try transaction {
            try run(
                "INSERT INTO focus(ts,app,bundle,title,url) VALUES(?,?,?,?,?)",
                [f.ts.timeIntervalSince1970, f.app, f.bundleID, f.windowTitle, f.url])
            let id = sqlite3_last_insert_rowid(db)
            try index(kind: .focus, id: id, ts: f.ts, app: f.app, title: f.windowTitle, url: f.url)
            return id
        }
    }

    @discardableResult
    public func insertIfChanged(_ s: Snapshot) throws -> Int64? {
        try transaction {
            let last = try scalarText(
                "SELECT hash FROM snapshots WHERE bundle=? AND title=? ORDER BY ts DESC LIMIT 1",
                [s.bundleID, s.windowTitle])
            if last == s.hash { return nil }
            return try insertSnapshotLocked(s)
        }
    }

    func index(kind: Kind, id: Int64, ts: Date, app: String, title: String, url: String?, body: String = "") throws {
        try run(
            "INSERT INTO fts(kind,ref_id,ts,app,title,url,body) VALUES(?,?,?,?,?,?,?)",
            [kind.rawValue, id, ts.timeIntervalSince1970, app, title, url ?? "", body])
    }

    // MARK: queries

    public func search(_ query: String, limit: Int = 20, since: Date? = nil, kinds: [Kind]? = nil) throws -> [Hit] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed == "*" { return try recent(limit: limit, since: since, kinds: kinds) }
        return try sync {
            var sql = """
                SELECT kind, ref_id, ts, app, title, url,
                       snippet(fts, 6, '«', '»', '…', 24) AS snip, bm25(fts, 0,0,0, 2.0, 4.0, 1.0, 1.0) AS score
                FROM fts WHERE fts MATCH ? AND NOT (kind='focus' AND (title='' OR title LIKE '%[redacted]%'))
                """
            var args: [Any?] = [ftsQuery(query)]
            if let since {
                sql += " AND ts >= ?"
                args.append(since.timeIntervalSince1970)
            }
            if let kinds, !kinds.isEmpty {
                sql += " AND kind IN (" + kinds.map { _ in "?" }.joined(separator: ",") + ")"
                args += kinds.map { $0.rawValue }
            }
            sql += " ORDER BY score LIMIT ?"
            args.append(limit)
            return try rows(sql, args) { st in
                Hit(
                    kind: Kind(rawValue: text(st, 0)) ?? .focus, id: sqlite3_column_int64(st, 1),
                    ts: Date(timeIntervalSince1970: sqlite3_column_double(st, 2)),
                    app: text(st, 3), windowTitle: text(st, 4), url: optText(st, 5).flatMap { $0.isEmpty ? nil : $0 },
                    snippet: text(st, 6), score: sqlite3_column_double(st, 7))
            }
        }
    }

    private func recent(limit: Int, since: Date?, kinds: [Kind]?) throws -> [Hit] {
        try sync {
            var sql = """
                SELECT kind, ref_id, ts, app, title, url, substr(body,1,160) FROM fts
                WHERE NOT (kind='focus' AND (title='' OR title LIKE '%[redacted]%'))
                """
            var args: [Any?] = []
            if let since {
                sql += " AND ts >= ?"
                args.append(since.timeIntervalSince1970)
            }
            if let kinds, !kinds.isEmpty {
                sql += " AND kind IN (" + kinds.map { _ in "?" }.joined(separator: ",") + ")"
                args += kinds.map { $0.rawValue }
            }
            sql += " ORDER BY ts DESC LIMIT ?"
            args.append(limit)
            return try rows(sql, args) { st in
                Hit(
                    kind: Kind(rawValue: text(st, 0)) ?? .focus, id: sqlite3_column_int64(st, 1),
                    ts: Date(timeIntervalSince1970: sqlite3_column_double(st, 2)),
                    app: text(st, 3), windowTitle: text(st, 4), url: optText(st, 5).flatMap { $0.isEmpty ? nil : $0 },
                    snippet: text(st, 6), score: 0)
            }
        }
    }

    public func timeline(since: Date, until: Date = Date(), limit: Int = 500, ascending: Bool = false) throws -> [FocusEvent] {
        try sync {
            try rows(
                "SELECT id,ts,app,bundle,title,url FROM focus WHERE ts>=? AND ts<=? ORDER BY ts \(ascending ? "ASC" : "DESC") LIMIT ?",
                [since.timeIntervalSince1970, until.timeIntervalSince1970, limit], map: focusRow)
        }
    }

    func focusEvents(after id: Int64, limit: Int) throws -> [FocusEvent] {
        try sync { try rows("SELECT id,ts,app,bundle,title,url FROM focus WHERE id>? ORDER BY id LIMIT ?", [id, limit], map: focusRow) }
    }

    private func focusRow(_ st: OpaquePointer) -> FocusEvent {
        var event = FocusEvent(
            ts: Date(timeIntervalSince1970: sqlite3_column_double(st, 1)),
            app: text(st, 2), bundleID: text(st, 3), windowTitle: text(st, 4), url: optText(st, 5))
        event.id = sqlite3_column_int64(st, 0)
        return event
    }

    public func snapshot(id: Int64) throws -> Snapshot? {
        try sync { try snapshotsLocked("SELECT id,ts,app,bundle,title,url,text,hash,delta FROM snapshots WHERE id=?", [id]).first }
    }

    public func snapshots(since: Date, limit: Int = 200) throws -> [Snapshot] {
        try sync {
            try snapshotsLocked(
                "SELECT id,ts,app,bundle,title,url,text,hash,delta FROM snapshots WHERE ts>=? ORDER BY ts DESC LIMIT ?",
                [since.timeIntervalSince1970, limit])
        }
    }

    func snapshots(after id: Int64, limit: Int) throws -> [Snapshot] {
        try sync {
            try snapshotsLocked(
                "SELECT id,ts,app,bundle,title,url,text,hash,delta FROM snapshots WHERE id>? ORDER BY id LIMIT ?", [id, limit])
        }
    }

    private func snapshotsLocked(_ sql: String, _ args: [Any?]) throws -> [Snapshot] {
        let raw = try rows(sql, args) { st -> (Snapshot, Bool) in
            var s = Snapshot(
                ts: Date(timeIntervalSince1970: sqlite3_column_double(st, 1)), app: text(st, 2),
                bundleID: text(st, 3), windowTitle: text(st, 4), url: optText(st, 5),
                text: text(st, 6), hash: text(st, 7))
            s.id = sqlite3_column_int64(st, 0)
            return (s, optText(st, 8) != nil)
        }
        var memo: [Int64: String] = [:]
        return try raw.map { s, isDelta in
            guard isDelta, let id = s.id else { return s }
            var full = s
            full.text = try fullTextLocked(id, memo: &memo) ?? ""
            return full
        }
    }

    public struct Stats: Codable { public var focus: Int, snapshots: Int, dbBytes: Int64 }
    public func stats() throws -> Stats {
        try sync {
            let f = try scalarInt("SELECT count(*) FROM focus")
            let s = try scalarInt("SELECT count(*) FROM snapshots")
            let size = (try? FileManager.default.attributesOfItem(atPath: Config.dbPath.path)[.size] as? Int64) ?? 0
            return Stats(focus: f, snapshots: s, dbBytes: size)
        }
    }

    public func prune(_ c: Config) throws {
        try transaction {
            func cut(_ days: Int) -> Double? { days > 0 ? Date().addingTimeInterval(-Double(days) * 86400).timeIntervalSince1970 : nil }
            if let t = cut(c.retainFocusDays) {
                try run("DELETE FROM fts WHERE kind='focus' AND ts<?", [t])
                try run("DELETE FROM focus WHERE ts<?", [t])
            }
            if let t = cut(c.retainSnapshotDays) {
                try rebaseSnapshotsLocked(olderThan: t)
                try run("DELETE FROM fts WHERE kind='snapshot' AND ts<?", [t])
                try run("DELETE FROM snapshots WHERE ts<?", [t])
            }
            try pruneEvents()
        }
    }

    // MARK: helpers

    private func ftsQuery(_ q: String) -> String {
        let trimmed = q.trimmingCharacters(in: .whitespaces)
        if trimmed.contains("\"") || trimmed.contains(" AND ") || trimmed.contains(" OR ") || trimmed.contains("*") { return trimmed }
        let words = trimmed.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { "\"\($0)\"*" }
        return words.isEmpty ? "\"\"" : words.joined(separator: " OR ")
    }

    func exec(_ sql: String) throws {
        try beforeStatement?()
        var err: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK else {
            let m = err.map { String(cString: $0) } ?? "?"
            sqlite3_free(err)
            Log.error("exec: \(m)", "store")
            throw StoreError.sqlite(m)
        }
    }

    private func prepare(_ sql: String, _ args: [Any?]) throws -> OpaquePointer {
        try beforeStatement?()
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let s = st else {
            let m = String(cString: sqlite3_errmsg(db))
            Log.error("prepare: \(m) — \(sql.prefix(120))", "store")
            throw StoreError.sqlite(m)
        }
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a {
            case nil: sqlite3_bind_null(s, idx)
            case let v as String: sqlite3_bind_text(s, idx, v, -1, sqliteTransient)
            case let v as Double: sqlite3_bind_double(s, idx, v)
            case let v as Int64: sqlite3_bind_int64(s, idx, v)
            case let v as Int: sqlite3_bind_int64(s, idx, Int64(v))
            case let v as Bool: sqlite3_bind_int(s, idx, v ? 1 : 0)
            default: sqlite3_bind_text(s, idx, a.map { String(describing: $0) } ?? "", -1, sqliteTransient)
            }
        }
        return s
    }

    func run(_ sql: String, _ args: [Any?]) throws {
        let s = try prepare(sql, args)
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
    }

    func rows<T>(_ sql: String, _ args: [Any?], map: (OpaquePointer) -> T) throws -> [T] {
        let s = try prepare(sql, args)
        defer { sqlite3_finalize(s) }
        var out: [T] = []
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_ROW {
                out.append(map(s))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
        }
        return out
    }

    func scalarText(_ sql: String, _ args: [Any?]) throws -> String? {
        try rows(sql, args) { optText($0, 0) }.first.flatMap { $0 }
    }
    func scalarInt(_ sql: String) throws -> Int {
        try rows(sql, []) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
    }
    func text(_ st: OpaquePointer, _ i: Int32) -> String { optText(st, i) ?? "" }
    func optText(_ st: OpaquePointer, _ i: Int32) -> String? {
        guard let p = sqlite3_column_text(st, i) else { return nil }
        return String(cString: p)
    }
}
