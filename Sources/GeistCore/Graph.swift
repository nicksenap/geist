import Foundation
import SQLite3

/// A node of the work graph: an entity (PR, issue, thread, doc, person…) or an agent session.
public struct GraphNode: Codable, Sendable, Equatable {
    public var id: String             // entity key, or "pi:<sid>" for a session
    public var kind: String           // EntityKind raw value, or "session"
    public var name: String
    public var url: String?
    public var first: Double          // epoch seconds
    public var last: Double
    public var weight: Int            // distinct places it was seen in the window
    public var state: String? = nil   // GitHub PRs and issues, once looked up: open | closed | merged
    public var mark: String? = nil    // "later" | nil ("hidden" nodes are not in the graph)
    public var note: String? = nil
}

public struct GraphEdge: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case mention    // an agent session wrote about the entity
        case seen       // both were on screen in the same snapshot or the same episode
        case part       // containment known from the key: PR → repo, thread → channel
    }
    public var source: String
    public var target: String
    public var kind: Kind
    public var weight: Int
}

public struct Graph: Codable, Sendable {
    public var nodes: [GraphNode]
    public var edges: [GraphEdge]
    public var hidden: [GraphNode]    // nodes the user hid, so the UI can offer to bring them back
    public var since: Double

    public init(nodes: [GraphNode] = [], edges: [GraphEdge] = [], hidden: [GraphNode] = [], since: Double = 0) {
        self.nodes = nodes; self.edges = edges; self.hidden = hidden; self.since = since
    }

    /// What the user chose to look at.
    public struct Filter: Equatable, Sendable {
        public var kinds: Set<String>? = nil      // nil = every kind
        public var hideFinished = false           // merged and closed PRs and issues
        public var onlyLater = false              // nodes marked "later" and their direct neighbours
        public var hideIsolated = false           // nodes with no edge left after the other filters
        public init() {}
    }

    /// The part of the graph a filter leaves. Nodes marked "later" survive `kinds` and `hideFinished`.
    public func filtered(_ f: Filter) -> Graph {
        var keep = Set(nodes.filter { n in
            if n.mark == Mark.later.rawValue { return true }
            if let k = f.kinds, !k.contains(n.kind) { return false }
            if f.hideFinished, n.state == "merged" || n.state == "closed" { return false }
            return true
        }.map(\.id))
        var e = edges.filter { keep.contains($0.source) && keep.contains($0.target) }
        if f.onlyLater {
            let later = Set(nodes.filter { $0.mark == Mark.later.rawValue }.map(\.id))
            e = e.filter { later.contains($0.source) || later.contains($0.target) }
            keep = later.union(e.flatMap { [$0.source, $0.target] })
        }
        if f.hideIsolated {
            let linked = Set(e.flatMap { [$0.source, $0.target] })
            let later = Set(nodes.filter { $0.mark == Mark.later.rawValue }.map(\.id))
            keep = keep.filter { linked.contains($0) || later.contains($0) }
        }
        return Graph(nodes: nodes.filter { keep.contains($0.id) }, edges: e, hidden: hidden, since: since)
    }
}

/// What the side panel shows for one node.
public struct NodeDetail: Codable, Sendable {
    public struct Sighting: Codable, Sendable {
        public var ts: Double
        public var kind: String       // focus | snapshot | session
        public var title: String      // window title, or the session's title
        public var url: String?
        public var context: String?
        public var node: String?      // the other node to jump to: the session, or the entity a session mentioned
    }
    public var node: GraphNode
    public var cwd: String?           // sessions only
    public var path: String?
    public var sightings: [Sighting]
}

public enum Mark: String, Codable, Sendable { case later, hidden }

extension Store {
    func migrateMarks() throws {
        try exec("CREATE TABLE IF NOT EXISTS marks(key TEXT PRIMARY KEY, state TEXT NOT NULL, note TEXT, ts REAL NOT NULL);")
    }

    /// Set or clear (`nil`) the mark on a node. A note without a mark is not kept.
    public func setMark(key: String, _ mark: Mark?, note: String? = nil) throws {
        try q.sync {
            guard let mark else { try run("DELETE FROM marks WHERE key=?", [key]); return }
            try run("INSERT INTO marks(key,state,note,ts) VALUES(?,?,?,?) ON CONFLICT(key) DO UPDATE SET state=excluded.state, note=excluded.note, ts=excluded.ts",
                    [key, mark.rawValue, note, Date().timeIntervalSince1970])
        }
    }

    func marksLocked() throws -> [String: (state: String, note: String?)] {
        var out: [String: (state: String, note: String?)] = [:]
        for r in try rows("SELECT key,state,note FROM marks", [], map: { (text($0, 0), text($0, 1), optText($0, 2)) }) { out[r.0] = (r.1, r.2) }
        return out
    }

    /// The container a key belongs to, when the key says so: `github:o/r#12` → repo `github:o/r`, `slack:C1/170…` → channel `slack:C1`.
    static func parent(ofKey key: String) -> GraphNode? {
        if key.hasPrefix("github:"), let hash = key.lastIndex(of: "#") {
            let repo = String(key[key.index(key.startIndex, offsetBy: 7)..<hash])
            return GraphNode(id: "github:" + repo, kind: "repo", name: repo, url: "https://github.com/" + repo, first: 0, last: 0, weight: 0)
        }
        if key.hasPrefix("slack:"), let slash = key.firstIndex(of: "/") {
            let cid = String(key[key.index(key.startIndex, offsetBy: 6)..<slash])
            return GraphNode(id: "slack:" + cid, kind: "channel", name: "#" + cid, url: nil, first: 0, last: 0, weight: 0)
        }
        return nil
    }

    /// Everything seen since `since` as nodes and weighted edges. Nodes marked "later" are kept whatever their age;
    /// hidden ones are left out, as are references GitHub does not know. An entity known only from text (no URL) must
    /// have been seen in two places.
    public func graph(since: Date, maxGroup: Int = 8) throws -> Graph {
        try q.sync {
            let t0 = since.timeIntervalSince1970
            let marks = try marksLocked(), states = try statesLocked()
            var nodes: [String: GraphNode] = [:]
            var refs: [String: Set<String>] = [:]                 // node id → places seen
            var pair: [String: (a: String, b: String, kind: GraphEdge.Kind, w: Int)] = [:]
            func link(_ a: String, _ b: String, _ kind: GraphEdge.Kind) {
                guard a != b else { return }
                let (x, y) = a < b ? (a, b) : (b, a)
                let k = x + "\u{1}" + y + "\u{1}" + kind.rawValue
                pair[k, default: (x, y, kind, 0)].w += 1
            }

            let entities = try rows("SELECT id,kind,key,name,url,first_seen,last_seen,mention_count FROM entities", [], map: entityRow)
            var byKey: [String: Entity] = [:]; for e in entities { byKey[e.key] = e }
            func node(_ e: Entity) -> GraphNode {
                GraphNode(id: e.key, kind: e.kind.rawValue, name: e.name, url: e.url, first: e.firstSeen.timeIntervalSince1970, last: e.lastSeen.timeIntervalSince1970, weight: 0, state: states[e.key])
            }

            // agent sessions and what they wrote about
            let sessions = try rows("SELECT \(Store.sessionCols) FROM sessions WHERE sid IS NOT NULL AND end>=?", [t0], map: sessionRow)
            var sessionKey: [Int64: String] = [:]
            for s in sessions {
                sessionKey[s.id ?? 0] = s.key
                nodes[s.key] = GraphNode(id: s.key, kind: "session", name: s.label, url: nil, first: s.start.timeIntervalSince1970, last: s.end.timeIntervalSince1970, weight: 0)
            }
            let mentions = try rows("SELECT e.key, m.kind, m.ref_id, m.ts FROM mentions m JOIN entities e ON e.id=m.entity_id", []) {
                (key: text($0, 0), kind: text($0, 1), ref: sqlite3_column_int64($0, 2), ts: sqlite3_column_double($0, 3))
            }
            // screen co-occurrence groups: one per snapshot row and one per episode
            let episodes = try rows("SELECT id,start,end FROM episodes WHERE end>=? ORDER BY start", [t0]) { (sqlite3_column_int64($0, 0), sqlite3_column_double($0, 1), sqlite3_column_double($0, 2)) }
            func episode(at ts: Double) -> Int64? {
                var lo = 0, hi = episodes.count - 1
                while lo <= hi {
                    let mid = (lo + hi) / 2
                    if ts < episodes[mid].1 { hi = mid - 1 } else if ts > episodes[mid].2 { lo = mid + 1 } else { return episodes[mid].0 }
                }
                return nil
            }
            var groups: [String: [String: Int]] = [:]              // group → entity key → sightings
            for m in mentions {
                if m.kind == Kind.session.rawValue {
                    guard let sk = sessionKey[m.ref] else { continue }
                    refs[m.key, default: []].insert(sk); refs[sk, default: []].insert(m.key)
                } else {
                    guard m.ts >= t0 else { continue }
                    let place = m.kind + ":\(m.ref)"
                    refs[m.key, default: []].insert(place)
                    if m.kind == Kind.snapshot.rawValue { groups[place, default: [:]][m.key, default: 0] += 1 }
                    // browser-history visits add nodes and weight but no "seen" edge: pages opened near each other in
                    // time are too loosely related to draw as connected
                    if m.kind != Kind.visit.rawValue, let ep = episode(at: m.ts) { groups["episode:\(ep)", default: [:]][m.key, default: 0] += 1 }
                }
            }
            // an entity is real when it has a URL or was seen in two places
            func real(_ key: String) -> Bool {
                guard let e = byKey[key], states[key] != "missing" else { return false }
                return e.url != nil || (refs[key]?.count ?? 0) >= 2
            }
            for (key, r) in refs where byKey[key] != nil && real(key) { var n = node(byKey[key]!); n.weight = r.count; nodes[key] = n }
            for s in sessions { nodes[s.key]?.weight = refs[s.key]?.filter(real).count ?? 0 }
            for m in mentions where m.kind == Kind.session.rawValue {
                if let sk = sessionKey[m.ref], nodes[m.key] != nil { link(sk, m.key, .mention) }
            }
            for (_, members) in groups {
                let top = members.filter { nodes[$0.key] != nil }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(maxGroup).map(\.key)
                for (i, a) in top.enumerated() { for b in top[(i + 1)...] { link(a, b, .seen) } }
            }
            // marked "later": always present
            for (key, m) in marks where m.state == Mark.later.rawValue && nodes[key] == nil {
                if let e = byKey[key] { nodes[key] = node(e) }
                else if key.hasPrefix("pi:"), let s = try rows("SELECT \(Store.sessionCols) FROM sessions WHERE sid=? LIMIT 1", [String(key.dropFirst(3))], map: sessionRow).first {
                    nodes[key] = GraphNode(id: key, kind: "session", name: s.label, url: nil, first: s.start.timeIntervalSince1970, last: s.end.timeIntervalSince1970, weight: 0)
                }
            }
            // containment from keys
            for key in Array(nodes.keys) {
                guard let p = Store.parent(ofKey: key) else { continue }
                if nodes[p.id] == nil {
                    var n = byKey[p.id].map(node) ?? p
                    if n.first == 0 { n.first = nodes[key]!.first; n.last = nodes[key]!.last }
                    nodes[p.id] = n
                }
                link(key, p.id, .part)
            }
            var hidden: [GraphNode] = []
            for (key, m) in marks {
                if m.state == Mark.hidden.rawValue { if let n = nodes.removeValue(forKey: key) { hidden.append(n) } }
                else { nodes[key]?.mark = m.state; nodes[key]?.note = m.note }
            }
            let edges = pair.values.filter { nodes[$0.a] != nil && nodes[$0.b] != nil }
                .map { GraphEdge(source: $0.a, target: $0.b, kind: $0.kind, weight: $0.w) }
                .sorted { ($0.source, $0.target, $0.kind.rawValue) < ($1.source, $1.target, $1.kind.rawValue) }
            return Graph(nodes: nodes.values.sorted { $0.id < $1.id }, edges: edges, hidden: hidden.sorted { $0.id < $1.id }, since: t0)
        }
    }

    /// One node with the places it was seen, newest first.
    public func nodeDetail(key: String, limit: Int = 60) throws -> NodeDetail? {
        try q.sync {
            let mark = try marksLocked()[key]
            if key.hasPrefix("pi:") {
                guard let s = try rows("SELECT \(Store.sessionCols) FROM sessions WHERE sid=? ORDER BY end DESC LIMIT 1", [String(key.dropFirst(3))], map: sessionRow).first else { return nil }
                let seen = try rows("""
                SELECT m.ts, e.name, e.url, m.context, e.key FROM mentions m JOIN entities e ON e.id=m.entity_id
                WHERE m.kind='session' AND m.ref_id=? ORDER BY m.ts LIMIT ?
                """, [s.id ?? 0, limit]) { NodeDetail.Sighting(ts: sqlite3_column_double($0, 0), kind: "session", title: text($0, 1), url: optText($0, 2), context: optText($0, 3), node: text($0, 4)) }
                let n = GraphNode(id: key, kind: "session", name: s.label, url: nil, first: s.start.timeIntervalSince1970, last: s.end.timeIntervalSince1970,
                                  weight: seen.count, mark: mark?.state, note: mark?.note)
                return NodeDetail(node: n, cwd: s.cwd, path: s.path, sightings: seen)
            }
            guard let e = try rows("SELECT id,kind,key,name,url,first_seen,last_seen,mention_count FROM entities WHERE key=?", [key], map: entityRow).first, let id = e.id else {
                guard let p = Store.parent(ofKey: key + "#0") ?? Store.parent(ofKey: key + "/0"), p.id == key else { return nil }
                return NodeDetail(node: p, sightings: [])
            }
            let seen = try rows("""
            SELECT m.ts, m.kind, m.context,
                   COALESCE(s.title, f.title, p.title, v.title, ''), COALESCE(s.url, f.url, v.url), p.sid
            FROM mentions m
            LEFT JOIN snapshots s ON m.kind='snapshot' AND s.id=m.ref_id
            LEFT JOIN focus f ON m.kind='focus' AND f.id=m.ref_id
            LEFT JOIN sessions p ON m.kind='session' AND p.id=m.ref_id
            LEFT JOIN visits v ON m.kind='visit' AND v.id=m.ref_id
            WHERE m.entity_id=? ORDER BY m.ts DESC LIMIT ?
            """, [id, limit]) {
                NodeDetail.Sighting(ts: sqlite3_column_double($0, 0), kind: text($0, 1), title: text($0, 3), url: optText($0, 4), context: optText($0, 2),
                                    node: optText($0, 5).map { "pi:" + $0 })
            }
            let n = GraphNode(id: e.key, kind: e.kind.rawValue, name: e.name, url: e.url, first: e.firstSeen.timeIntervalSince1970, last: e.lastSeen.timeIntervalSince1970,
                              weight: e.mentionCount, state: try statesLocked()[e.key], mark: mark?.state, note: mark?.note)
            return NodeDetail(node: n, sightings: seen)
        }
    }
}

/// Activity over time: agent sessions and screen episodes as bars, and one row of sightings per entity.
public struct Timeline: Sendable {
    public struct Bar: Sendable, Equatable {
        public var node: String?          // the node to select: a session's id; nil for a screen episode
        public var title: String
        public var start: Double
        public var end: Double
    }
    public struct Row: Sendable, Equatable {
        public var node: GraphNode
        public var times: [Double]        // sightings in the range, oldest first, at most one per minute
    }
    public var sessions: [Bar] = []
    public var episodes: [Bar] = []
    public var rows: [Row] = []           // most recently seen first
    public var since: Double = 0
    public var until: Double = 0
    public init() {}
}

extension Store {
    /// What happened between `since` and `until`. Entity rows follow the graph's rules: hidden and unknown-to-GitHub
    /// ones are left out, and an entity known only from text must have been seen in two places.
    public func timeline(since: Date, until: Date = Date(), maxRows: Int = 400) throws -> Timeline {
        try q.sync {
            let t0 = since.timeIntervalSince1970, t1 = until.timeIntervalSince1970
            let marks = try marksLocked(), states = try statesLocked()
            var out = Timeline(); out.since = t0; out.until = t1
            out.sessions = try rows("SELECT \(Store.sessionCols) FROM sessions WHERE sid IS NOT NULL AND end>=? AND start<=? ORDER BY start", [t0, t1], map: sessionRow)
                .filter { marks[$0.key]?.state != Mark.hidden.rawValue }
                .map { Timeline.Bar(node: $0.key, title: $0.label, start: $0.start.timeIntervalSince1970, end: $0.end.timeIntervalSince1970) }
            out.episodes = try rows("SELECT title,start,end FROM episodes WHERE end>=? AND start<=? ORDER BY start", [t0, t1]) {
                Timeline.Bar(node: nil, title: text($0, 0), start: sqlite3_column_double($0, 1), end: sqlite3_column_double($0, 2))
            }
            var times: [String: [Double]] = [:], places: [String: Set<String>] = [:]
            for m in try rows("SELECT e.key, m.kind, m.ref_id, m.ts FROM mentions m JOIN entities e ON e.id=m.entity_id WHERE m.ts>=? AND m.ts<=? ORDER BY m.ts", [t0, t1], map: {
                (text($0, 0), text($0, 1), sqlite3_column_int64($0, 2), sqlite3_column_double($0, 3))
            }) {
                places[m.0, default: []].insert(m.1 + ":\(m.2)")
                if let last = times[m.0]?.last, m.3 - last < 60 { continue }
                times[m.0, default: []].append(m.3)
            }
            let entities = try rows("SELECT id,kind,key,name,url,first_seen,last_seen,mention_count FROM entities", [], map: entityRow)
            out.rows = entities.compactMap { e -> Timeline.Row? in
                guard let ts = times[e.key], states[e.key] != "missing", marks[e.key]?.state != Mark.hidden.rawValue,
                      e.url != nil || (places[e.key]?.count ?? 0) >= 2 else { return nil }
                let n = GraphNode(id: e.key, kind: e.kind.rawValue, name: e.name, url: e.url, first: ts.first!, last: ts.last!, weight: places[e.key]?.count ?? 0,
                                  state: states[e.key], mark: marks[e.key]?.state, note: marks[e.key]?.note)
                return Timeline.Row(node: n, times: ts)
            }.sorted { ($0.node.last, $0.node.id) > ($1.node.last, $1.node.id) }
            if out.rows.count > maxRows { out.rows = Array(out.rows.prefix(maxRows)) }
            return out
        }
    }
}
