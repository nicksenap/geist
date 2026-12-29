import Foundation
import SQLite3

/// One page visit read from a browser's history.
public struct Visit: Codable, Sendable, Equatable {
    public var id: Int64?
    public var ts: Date
    public var url: String
    public var title: String
    public var profile: String        // e.g. "Chrome/Default"
}

/// Reads the history of Chromium browsers (Chrome, Brave, Edge, Arc). The screen recorder only knows what was in
/// front while it ran; history fills in every page opened, including the weeks before geist was installed.
public enum BrowserHistory {
    /// Application Support folders that hold Chromium profiles, by display name.
    static let browsers = ["Chrome": "Google/Chrome", "Brave": "BraveSoftware/Brave-Browser", "Edge": "Microsoft Edge", "Arc": "Arc/User Data"]

    /// (profile name, History file) for every profile found.
    public static func profiles(root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) -> [(name: String, path: String)] {
        var out: [(String, String)] = []
        for (name, dir) in browsers.sorted(by: { $0.key < $1.key }) {
            let base = root.appendingPathComponent(dir).path
            for p in ((try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []).sorted() where p == "Default" || p.hasPrefix("Profile ") {
                let h = base + "/" + p + "/History"
                if FileManager.default.fileExists(atPath: h) { out.append((name + "/" + p, h)) }
            }
        }
        return out
    }

    /// Chromium stores microseconds since 1601-01-01.
    static func date(chromium t: Int64) -> Date { Date(timeIntervalSince1970: Double(t) / 1_000_000 - 11_644_473_600) }

    /// Visits after `cursor` (a Chromium timestamp), oldest first. The browser keeps its file locked, so a copy is read.
    public static func read(path: String, profile: String, after cursor: Int64, limit: Int = 100_000) -> (visits: [Visit], cursor: Int64) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("geist-history-\(UUID().uuidString)")
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: tmp.path + s) } }
        guard (try? FileManager.default.copyItem(atPath: path, toPath: tmp.path)) != nil else { return ([], cursor) }
        try? FileManager.default.copyItem(atPath: path + "-wal", toPath: tmp.path + "-wal")
        var db: OpaquePointer?
        guard sqlite3_open_v2(tmp.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(db); return ([], cursor) }
        defer { sqlite3_close(db) }
        var st: OpaquePointer?
        let sql = "SELECT v.visit_time, u.url, COALESCE(u.title,'') FROM visits v JOIN urls u ON u.id=v.url WHERE v.visit_time>? ORDER BY v.visit_time LIMIT ?"
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return ([], cursor) }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_int64(st, 1, cursor); sqlite3_bind_int64(st, 2, Int64(limit))
        var out: [Visit] = []; var last = cursor
        while sqlite3_step(st) == SQLITE_ROW {
            let t = sqlite3_column_int64(st, 0)
            guard let u = sqlite3_column_text(st, 1), let title = sqlite3_column_text(st, 2) else { continue }
            out.append(Visit(ts: date(chromium: t), url: String(cString: u), title: String(cString: title), profile: profile)); last = t
        }
        return (out, last)
    }

    /// Store new visits of every profile and record the entities their URLs denote.
    @discardableResult
    public static func ingest(store: Store, config: Config, profiles: [(name: String, path: String)]? = nil) throws -> (visits: Int, mentions: Int) {
        guard config.browserHistory else { return (0, 0) }
        var visits = 0, mentions = 0
        for p in profiles ?? BrowserHistory.profiles() {
            let key = "history.cursor." + p.name
            let r = read(path: p.path, profile: p.name, after: Int64(try store.state(key) ?? "0") ?? 0)
            let kept = r.visits.filter { v in
                guard v.url.hasPrefix("http"), let host = URL(string: v.url)?.host else { return false }
                return !config.isDenied(bundleID: "", title: v.title, url: v.url) && !host.isEmpty
            }
            let ids = try store.insert(kept)
            for (v, id) in zip(kept, ids) {
                guard var e = Extractor.primaryEntity(url: v.url, title: v.title) else { continue }
                e.firstSeen = v.ts; e.lastSeen = v.ts
                let eid = try store.upsert(e)
                if try store.mention(Mention(entityID: eid, kind: .visit, refID: id, ts: v.ts, context: Segmenter.cleanTitle(v.title))) { mentions += 1 }
            }
            visits += kept.count
            if r.cursor != 0 { try store.setState(key, String(r.cursor)) }
        }
        if visits > 0 { Log.info("browser history: +\(visits) visits, +\(mentions) mentions", "history") }
        return (visits, mentions)
    }
}

extension Store {
    func migrateVisits() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS visits(id INTEGER PRIMARY KEY, ts REAL NOT NULL, url TEXT NOT NULL, title TEXT, profile TEXT);
        CREATE INDEX IF NOT EXISTS visits_ts ON visits(ts);
        """)
    }

    /// Insert visits in one transaction (history arrives tens of thousands of rows at a time); returns their ids.
    func insert(_ visits: [Visit]) throws -> [Int64] {
        guard !visits.isEmpty else { return [] }
        return try q.sync {
            try exec("BEGIN")
            do {
                var ids: [Int64] = []; ids.reserveCapacity(visits.count)
                for v in visits {
                    try run("INSERT INTO visits(ts,url,title,profile) VALUES(?,?,?,?)", [v.ts.timeIntervalSince1970, v.url, v.title, v.profile])
                    let id = sqlite3_last_insert_rowid(db); ids.append(id)
                    try index(kind: .visit, id: id, ts: v.ts, app: v.profile, title: v.title, url: v.url, body: "")
                }
                try exec("COMMIT"); return ids
            } catch { try? exec("ROLLBACK"); throw error }
        }
    }

    public func visits(since: Date, until: Date = Date(), limit: Int = 20_000) throws -> [Visit] {
        try q.sync {
            try rows("SELECT id,ts,url,title,profile FROM visits WHERE ts>=? AND ts<=? ORDER BY ts LIMIT ?", [since.timeIntervalSince1970, until.timeIntervalSince1970, limit]) { st in
                var v = Visit(ts: Date(timeIntervalSince1970: sqlite3_column_double(st, 1)), url: text(st, 2), title: text(st, 3), profile: text(st, 4))
                v.id = sqlite3_column_int64(st, 0); return v
            }
        }
    }
}
