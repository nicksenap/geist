import Foundation
import SQLite3

public struct Visit: Codable, Sendable, Equatable {
    public var id: Int64?
    public var ts: Date
    public var url: String
    public var title: String
    public var profile: String
}

public enum BrowserHistory {
    static let browsers = [
        "Chrome": "Google/Chrome", "Brave": "BraveSoftware/Brave-Browser", "Edge": "Microsoft Edge", "Arc": "Arc/User Data",
    ]

    public static func profiles(root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) -> [(
        name: String, path: String
    )] {
        var out: [(String, String)] = []
        for (name, dir) in browsers.sorted(by: { $0.key < $1.key }) {
            let base = root.appendingPathComponent(dir).path
            for p in ((try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []).sorted()
            where p == "Default" || p.hasPrefix("Profile ") {
                let h = base + "/" + p + "/History"
                if FileManager.default.fileExists(atPath: h) { out.append((name + "/" + p, h)) }
            }
        }
        return out
    }

    static func date(chromium t: Int64) -> Date { Date(timeIntervalSince1970: Double(t) / 1_000_000 - 11_644_473_600) }

    public static func read(path: String, profile: String, after cursor: Int64, limit: Int = 100_000) -> (visits: [Visit], cursor: Int64) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("geist-history-\(UUID().uuidString)")
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: tmp.path + s) } }
        guard (try? FileManager.default.copyItem(atPath: path, toPath: tmp.path)) != nil else { return ([], cursor) }
        try? FileManager.default.copyItem(atPath: path + "-wal", toPath: tmp.path + "-wal")
        var db: OpaquePointer?
        guard sqlite3_open_v2(tmp.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return ([], cursor)
        }
        defer { sqlite3_close(db) }
        var st: OpaquePointer?
        let sql = """
            SELECT v.visit_time, u.url, COALESCE(u.title,'') FROM visits v JOIN urls u ON u.id=v.url
            WHERE v.visit_time>? ORDER BY v.visit_time LIMIT ?
            """
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return ([], cursor) }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_int64(st, 1, cursor)
        sqlite3_bind_int64(st, 2, Int64(limit))
        var out: [Visit] = []
        var last = cursor
        while sqlite3_step(st) == SQLITE_ROW {
            let t = sqlite3_column_int64(st, 0)
            guard let u = sqlite3_column_text(st, 1), let title = sqlite3_column_text(st, 2) else { continue }
            out.append(Visit(ts: date(chromium: t), url: String(cString: u), title: String(cString: title), profile: profile))
            last = t
        }
        return (out, last)
    }

    @discardableResult
    public static func ingest(store: Store, config: Config, profiles: [(name: String, path: String)]? = nil) throws -> (
        visits: Int, mentions: Int
    ) {
        guard config.browserHistory else { return (0, 0) }
        let classifier = config.classifier
        var visits = 0
        var mentions = 0
        for p in profiles ?? BrowserHistory.profiles() {
            let key = "history.cursor." + p.name
            let r = read(path: p.path, profile: p.name, after: Int64(try store.state(key) ?? "0") ?? 0)
            let kept = r.visits.filter { v in
                guard v.url.hasPrefix("http"), let host = URL(string: v.url)?.host else { return false }
                return !config.isDenied(bundleID: "", title: v.title, url: v.url) && !host.isEmpty
            }
            mentions += try store.transaction {
                let added = try record(kept, in: store, using: classifier)
                if r.cursor != 0 { try store.setState(key, String(r.cursor)) }
                return added
            }
            visits += kept.count
        }
        if visits > 0 { Log.info("browser history: +\(visits) visits, +\(mentions) mentions", "history") }
        return (visits, mentions)
    }

    private static func record(_ visits: [Visit], in store: Store, using classifier: Classifier) throws -> Int {
        var mentions = 0
        for (visit, id) in zip(visits, try store.insert(visits)) {
            var stored = visit
            stored.id = id
            for sighting in Sighting.all(in: stored, using: classifier) where try store.record(sighting) { mentions += 1 }
        }
        return mentions
    }
}

extension Store {
    func migrateVisits() throws {
        try exec(
            """
            CREATE TABLE IF NOT EXISTS visits(id INTEGER PRIMARY KEY, ts REAL NOT NULL, url TEXT NOT NULL, title TEXT, profile TEXT);
            CREATE INDEX IF NOT EXISTS visits_ts ON visits(ts);
            """)
    }

    func insert(_ visits: [Visit]) throws -> [Int64] {
        guard !visits.isEmpty else { return [] }
        return try transaction {
            try visits.map { v in
                try run(
                    "INSERT INTO visits(ts,url,title,profile) VALUES(?,?,?,?)", [v.ts.timeIntervalSince1970, v.url, v.title, v.profile])
                let id = sqlite3_last_insert_rowid(db)
                try index(kind: .visit, id: id, ts: v.ts, app: v.profile, title: v.title, url: v.url)
                return id
            }
        }
    }

    public func visits(since: Date, until: Date = Date(), limit: Int = 20_000) throws -> [Visit] {
        try sync {
            try rows(
                "SELECT id,ts,url,title,profile FROM visits WHERE ts>=? AND ts<=? ORDER BY ts LIMIT ?",
                [since.timeIntervalSince1970, until.timeIntervalSince1970, limit], map: visitRow)
        }
    }

    func visits(after id: Int64, limit: Int) throws -> [Visit] {
        try sync { try rows("SELECT id,ts,url,title,profile FROM visits WHERE id>? ORDER BY id LIMIT ?", [id, limit], map: visitRow) }
    }

    private func visitRow(_ st: OpaquePointer) -> Visit {
        var visit = Visit(
            ts: Date(timeIntervalSince1970: sqlite3_column_double(st, 1)), url: text(st, 2), title: text(st, 3), profile: text(st, 4))
        visit.id = sqlite3_column_int64(st, 0)
        return visit
    }
}
