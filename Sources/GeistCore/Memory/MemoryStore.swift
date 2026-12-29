import Foundation
import SQLite3

// Store extension: derived memory tables (episodes, entities, mentions, pages).
extension Store {
    func migrateMemory() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS episodes(
          id INTEGER PRIMARY KEY, start REAL NOT NULL, end REAL NOT NULL, title TEXT, apps TEXT, urls TEXT, summary TEXT, focus_count INTEGER);
        CREATE INDEX IF NOT EXISTS episodes_start ON episodes(start);
        CREATE TABLE IF NOT EXISTS entities(
          id INTEGER PRIMARY KEY, kind TEXT NOT NULL, key TEXT NOT NULL UNIQUE, name TEXT, url TEXT,
          first_seen REAL, last_seen REAL, mention_count INTEGER DEFAULT 0);
        CREATE INDEX IF NOT EXISTS entities_last ON entities(last_seen);
        CREATE TABLE IF NOT EXISTS mentions(
          entity_id INTEGER NOT NULL, kind TEXT NOT NULL, ref_id INTEGER NOT NULL, ts REAL NOT NULL, context TEXT,
          PRIMARY KEY(entity_id, kind, ref_id));
        CREATE INDEX IF NOT EXISTS mentions_entity_ts ON mentions(entity_id, ts);
        CREATE TABLE IF NOT EXISTS refine_state(k TEXT PRIMARY KEY, v TEXT);
        """)
    }

    // MARK: episodes

    @discardableResult
    public func insert(_ e: Episode) throws -> Int64 {
        try q.sync {
            try run("INSERT INTO episodes(start,end,title,apps,urls,summary,focus_count) VALUES(?,?,?,?,?,?,?)",
                    [e.start.timeIntervalSince1970, e.end.timeIntervalSince1970, e.title, e.apps.joined(separator: "\n"), e.urls.joined(separator: "\n"), e.summary, e.focusCount])
            let id = sqlite3_last_insert_rowid(db)
            try index(kind: .episode, id: id, ts: e.start, app: e.apps.first ?? "", title: e.title, url: e.urls.first, body: (e.summary ?? "") + "\n" + e.urls.joined(separator: "\n"))
            return id
        }
    }

    public func episodes(since: Date, until: Date = Date(), limit: Int = 200) throws -> [Episode] {
        try q.sync {
            try rows("SELECT id,start,end,title,apps,urls,summary,focus_count FROM episodes WHERE start>=? AND start<=? ORDER BY start DESC LIMIT ?",
                     [since.timeIntervalSince1970, until.timeIntervalSince1970, limit], map: episodeRow)
        }
    }

    public func episode(id: Int64) throws -> Episode? {
        try q.sync { try rows("SELECT id,start,end,title,apps,urls,summary,focus_count FROM episodes WHERE id=?", [id], map: episodeRow).first }
    }

    /// Entities mentioned inside a time window (for episode summaries / people linking).
    public func entities(between start: Date, and end: Date, limit: Int = 20) throws -> [Entity] {
        try q.sync {
            try rows("""
            SELECT e.id,e.kind,e.key,e.name,e.url,e.first_seen,e.last_seen,e.mention_count FROM entities e
            JOIN mentions m ON m.entity_id=e.id WHERE m.ts>=? AND m.ts<=? GROUP BY e.id ORDER BY count(*) DESC LIMIT ?
            """, [start.timeIntervalSince1970, end.timeIntervalSince1970, limit], map: entityRow)
        }
    }

    /// Latest episode end; segmentation resumes from here.
    public func lastEpisodeEnd() throws -> Date? {
        try q.sync { try rows("SELECT max(end) FROM episodes", []) { st in sqlite3_column_type(st, 0) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(st, 0)) }.first ?? nil }
    }

    /// Remove the most recent episode (it may still be growing) and return it so segmentation can extend it.
    public func popLastEpisode() throws -> Episode? {
        try q.sync {
            guard let e = try rows("SELECT id,start,end,title,apps,urls,summary,focus_count FROM episodes ORDER BY end DESC LIMIT 1", [], map: episodeRow).first, let id = e.id else { return nil }
            try run("DELETE FROM episodes WHERE id=?", [id]); try run("DELETE FROM fts WHERE kind='episode' AND ref_id=?", [id])
            return e
        }
    }

    private func episodeRow(_ st: OpaquePointer) -> Episode {
        var e = Episode(start: Date(timeIntervalSince1970: sqlite3_column_double(st, 1)), end: Date(timeIntervalSince1970: sqlite3_column_double(st, 2)),
                        title: text(st, 3), apps: text(st, 4).split(separator: "\n").map(String.init), urls: text(st, 5).split(separator: "\n").map(String.init),
                        summary: optText(st, 6), focusCount: Int(sqlite3_column_int64(st, 7)))
        e.id = sqlite3_column_int64(st, 0); return e
    }

    // MARK: entities

    /// Insert or touch an entity; returns its id.
    @discardableResult
    public func upsert(_ e: Entity) throws -> Int64 {
        try q.sync {
            try run("""
            INSERT INTO entities(kind,key,name,url,first_seen,last_seen,mention_count) VALUES(?,?,?,?,?,?,0)
            ON CONFLICT(key) DO UPDATE SET name=CASE WHEN enriched_at IS NOT NULL AND state IS NOT NULL THEN name
                                                     WHEN excluded.name LIKE '%/%#%' THEN name
                                                     WHEN name LIKE '%/%#%' OR length(excluded.name)>length(name) THEN excluded.name
                                                     ELSE name END,
                                           url=CASE WHEN state IS NOT NULL THEN url ELSE COALESCE(excluded.url,url) END, last_seen=max(last_seen, excluded.last_seen)
            """, [e.kind.rawValue, e.key, e.name, e.url, e.firstSeen.timeIntervalSince1970, e.lastSeen.timeIntervalSince1970])
            return try rows("SELECT id FROM entities WHERE key=?", [e.key]) { sqlite3_column_int64($0, 0) }.first ?? 0
        }
    }

    /// Record a mention; idempotent per (entity, kind, ref). Returns true if new.
    @discardableResult
    public func mention(_ m: Mention) throws -> Bool {
        try q.sync {
            let before = sqlite3_total_changes(db)
            try run("INSERT OR IGNORE INTO mentions(entity_id,kind,ref_id,ts,context) VALUES(?,?,?,?,?)",
                    [m.entityID, m.kind.rawValue, m.refID, m.ts.timeIntervalSince1970, m.context])
            let new = sqlite3_total_changes(db) > before
            if new { try run("UPDATE entities SET mention_count=mention_count+1, last_seen=max(last_seen,?) WHERE id=?", [m.ts.timeIntervalSince1970, m.entityID]) }
            return new
        }
    }

    public func entity(id: Int64) throws -> Entity? {
        try q.sync { try rows("SELECT id,kind,key,name,url,first_seen,last_seen,mention_count FROM entities WHERE id=?", [id], map: entityRow).first }
    }
    public func entity(key: String) throws -> Entity? {
        try q.sync { try rows("SELECT id,kind,key,name,url,first_seen,last_seen,mention_count FROM entities WHERE key=?", [key], map: entityRow).first }
    }

    public func entities(kind: EntityKind? = nil, since: Date? = nil, limit: Int = 100) throws -> [Entity] {
        try q.sync {
            var sql = "SELECT id,kind,key,name,url,first_seen,last_seen,mention_count FROM entities WHERE 1=1"; var args: [Any?] = []
            if let kind { sql += " AND kind=?"; args.append(kind.rawValue) }
            if let since { sql += " AND last_seen>=?"; args.append(since.timeIntervalSince1970) }
            sql += " ORDER BY last_seen DESC LIMIT ?"; args.append(limit)
            return try rows(sql, args, map: entityRow)
        }
    }

    public func mentions(entityID: Int64, since: Date? = nil, limit: Int = 50) throws -> [Mention] {
        try q.sync {
            try rows("SELECT entity_id,kind,ref_id,ts,context FROM mentions WHERE entity_id=? AND ts>=? ORDER BY ts DESC LIMIT ?",
                     [entityID, (since ?? .distantPast).timeIntervalSince1970, limit]) { st in
                Mention(entityID: sqlite3_column_int64(st, 0), kind: Kind(rawValue: text(st, 1)) ?? .snapshot, refID: sqlite3_column_int64(st, 2),
                        ts: Date(timeIntervalSince1970: sqlite3_column_double(st, 3)), context: optText(st, 4))
            }
        }
    }

    func entityRow(_ st: OpaquePointer) -> Entity {
        var e = Entity(kind: EntityKind(rawValue: text(st, 1)) ?? .url, key: text(st, 2), name: text(st, 3), url: optText(st, 4),
                       firstSeen: Date(timeIntervalSince1970: sqlite3_column_double(st, 5)), lastSeen: Date(timeIntervalSince1970: sqlite3_column_double(st, 6)),
                       mentionCount: Int(sqlite3_column_int64(st, 7)))
        e.id = sqlite3_column_int64(st, 0); return e
    }

    /// Forget an entity and its mentions. Raw snapshots stay.
    public func deleteEntity(id: Int64) throws {
        try q.sync {
            try run("DELETE FROM mentions WHERE entity_id=?", [id])
            try run("DELETE FROM entities WHERE id=?", [id])
        }
    }

    /// How many distinct screens an entity was seen on. Snapshot mentions of the same page (URL without query/fragment,
    /// else the cleaned window title — browser titles carry badge counts) within an hour of each other are one screen:
    /// a LinkedIn post re-snapshotted every 5 s while you read it. A different page, or the same page an hour later,
    /// is another; focus events and sessions count one each.
    /// An entity found only in text (no URL) needs ≥ 2 before it is treated as real (`confirmed`).
    public func distinctScreens(entityID: Int64) throws -> Int {
        let rows: [(String, Double)] = try q.sync {
            try self.rows("""
            SELECT m.kind, m.ref_id, COALESCE(s.url,''), COALESCE(s.title,''), m.ts
            FROM mentions m LEFT JOIN snapshots s ON m.kind='snapshot' AND s.id=m.ref_id WHERE m.entity_id=?
            """, [entityID]) { st -> (String, Double) in
                let kind = String(cString: sqlite3_column_text(st, 0)), ref = sqlite3_column_int64(st, 1)
                let url = String(cString: sqlite3_column_text(st, 2)), title = String(cString: sqlite3_column_text(st, 3))
                let page = url.isEmpty ? Segmenter.cleanTitle(title).replacingOccurrences(of: #"^\(\d+\) "#, with: "", options: .regularExpression)
                                       : (url.components(separatedBy: CharacterSet(charactersIn: "?#")).first ?? url)
                return (kind == "snapshot" ? "snap|" + page : kind + "|\(ref)", sqlite3_column_double(st, 4))
            }
        }
        var n = 0, lastKey = "", lastTs = -Double.infinity
        for (k, ts) in rows.sorted(by: { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }) {
            if k != lastKey || ts - lastTs > 3600 { n += 1 }
            lastKey = k; lastTs = ts
        }
        return n
    }
    public func confirmed(_ e: Entity) throws -> Bool {
        guard let id = e.id else { return false }
        if e.url != nil { return true }
        return try distinctScreens(entityID: id) >= 2
    }

    // MARK: refine state

    public func state(_ k: String) throws -> String? { try q.sync { try scalarText("SELECT v FROM refine_state WHERE k=?", [k]) } }
    public func setState(_ k: String, _ v: String) throws { try q.sync { try run("INSERT INTO refine_state(k,v) VALUES(?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v", [k, v]) } }

    public struct MemoryStats: Codable { public var episodes: Int, entities: Int, mentions: Int }
    public func memoryStats() throws -> MemoryStats {
        try q.sync { MemoryStats(episodes: try scalarInt("SELECT count(*) FROM episodes"), entities: try scalarInt("SELECT count(*) FROM entities"),
                                 mentions: try scalarInt("SELECT count(*) FROM mentions")) }
    }
}
