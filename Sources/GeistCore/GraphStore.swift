import Foundation
import SQLite3

extension Store {
    static let entityCols = "id,kind,key,name,url,first_seen,last_seen,mention_count"

    func migrateMarks() throws {
        try exec("CREATE TABLE IF NOT EXISTS marks(key TEXT PRIMARY KEY, state TEXT NOT NULL, note TEXT, ts REAL NOT NULL);")
    }

    public func setMark(key: String, _ mark: Mark?, note: String? = nil) throws {
        try q.sync {
            guard let mark else {
                try run("DELETE FROM marks WHERE key=?", [key])
                return
            }
            try run(
                """
                INSERT INTO marks(key,state,note,ts) VALUES(?,?,?,?)
                ON CONFLICT(key) DO UPDATE SET state=excluded.state, note=excluded.note, ts=excluded.ts
                """,
                [key, mark.rawValue, note, Date().timeIntervalSince1970])
        }
    }

    func marksLocked() throws -> [String: MarkRow] {
        let all = try rows("SELECT key,state,note FROM marks", []) { (text($0, 0), MarkRow(state: text($0, 1), note: optText($0, 2))) }
        return Dictionary(all, uniquingKeysWith: { first, _ in first })
    }

    private func sessionLocked(sid: String) throws -> AgentSession? {
        try rows("SELECT \(Store.sessionCols) FROM sessions WHERE sid=? ORDER BY end DESC LIMIT 1", [sid], map: sessionRow).first
    }

    private func graphInputsLocked(since: Double) throws -> GraphInputs {
        var input = GraphInputs(since: since)
        input.marks = try marksLocked()
        input.states = try statesLocked()
        let entities = try rows("SELECT \(Store.entityCols) FROM entities", [], map: entityRow)
        input.entities = Dictionary(entities.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        input.sessions = try rows("SELECT \(Store.sessionCols) FROM sessions WHERE sid IS NOT NULL AND end>=?", [since], map: sessionRow)
        input.sessionsMarkedLater = try input.marks
            .filter { $0.value.state == Mark.later.rawValue && $0.key.hasPrefix("pi:") }
            .compactMap { try sessionLocked(sid: String($0.key.dropFirst(3))) }
        input.mentions = try rows("SELECT e.key, m.kind, m.ref_id, m.ts FROM mentions m JOIN entities e ON e.id=m.entity_id", []) {
            MentionRow(key: text($0, 0), kind: text($0, 1), ref: sqlite3_column_int64($0, 2), ts: sqlite3_column_double($0, 3))
        }
        input.episodes = try rows("SELECT id,start,end FROM episodes WHERE end>=? ORDER BY start", [since]) {
            EpisodeSpan(id: sqlite3_column_int64($0, 0), start: sqlite3_column_double($0, 1), end: sqlite3_column_double($0, 2))
        }
        return input
    }

    public func graph(since: Date, maxGroup: Int = 8) throws -> Graph {
        try q.sync {
            var builder = GraphBuilder(try graphInputsLocked(since: since.timeIntervalSince1970), maxGroup: maxGroup)
            return builder.build()
        }
    }

    public func nodeDetail(key: String, limit: Int = 60) throws -> NodeDetail? {
        try q.sync {
            let mark = try marksLocked()[key]
            let isSession = key.hasPrefix("pi:")
            var detail = try isSession ? sessionDetailLocked(key: key, limit: limit) : entityDetailLocked(key: key, limit: limit)
            detail?.node.mark = mark?.state
            detail?.node.note = mark?.note
            return detail
        }
    }

    private func sessionDetailLocked(key: String, limit: Int) throws -> NodeDetail? {
        guard let session = try sessionLocked(sid: String(key.dropFirst(3))) else { return nil }
        let seen = try rows(
            """
            SELECT m.ts, e.name, e.url, m.context, e.key FROM mentions m JOIN entities e ON e.id=m.entity_id
            WHERE m.kind='session' AND m.ref_id=? ORDER BY m.ts LIMIT ?
            """, [session.id ?? 0, limit]
        ) {
            NodeDetail.Sighting(
                ts: sqlite3_column_double($0, 0), kind: "session", title: text($0, 1), url: optText($0, 2),
                context: optText($0, 3), node: text($0, 4))
        }
        var node = GraphNode(session)
        node.weight = seen.count
        return NodeDetail(node: node, cwd: session.cwd, path: session.path, sightings: seen)
    }

    private func entityDetailLocked(key: String, limit: Int) throws -> NodeDetail? {
        guard let entity = try rows("SELECT \(Store.entityCols) FROM entities WHERE key=?", [key], map: entityRow).first,
            let id = entity.id
        else {
            let container = GraphNode.parent(ofKey: key + "#0") ?? GraphNode.parent(ofKey: key + "/0")
            return container.flatMap { $0.id == key ? NodeDetail(node: $0, sightings: []) : nil }
        }
        let seen = try rows(
            """
            SELECT m.ts, m.kind, m.context,
                   COALESCE(s.title, f.title, p.title, v.title, ''), COALESCE(s.url, f.url, v.url), p.sid
            FROM mentions m
            LEFT JOIN snapshots s ON m.kind='snapshot' AND s.id=m.ref_id
            LEFT JOIN focus f ON m.kind='focus' AND f.id=m.ref_id
            LEFT JOIN sessions p ON m.kind='session' AND p.id=m.ref_id
            LEFT JOIN visits v ON m.kind='visit' AND v.id=m.ref_id
            WHERE m.entity_id=? ORDER BY m.ts DESC LIMIT ?
            """, [id, limit]
        ) {
            NodeDetail.Sighting(
                ts: sqlite3_column_double($0, 0), kind: text($0, 1), title: text($0, 3), url: optText($0, 4),
                context: optText($0, 2), node: optText($0, 5).map { "pi:" + $0 })
        }
        var node = GraphNode(entity, state: try statesLocked()[key])
        node.weight = entity.mentionCount
        return NodeDetail(node: node, sightings: seen)
    }
}
