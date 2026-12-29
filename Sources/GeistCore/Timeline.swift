import Foundation
import SQLite3

public struct Timeline: Sendable {
    public struct Bar: Sendable, Equatable {
        public var node: String?
        public var title: String
        public var start: Double
        public var end: Double
    }
    public struct Row: Sendable, Equatable {
        public var node: GraphNode
        public var times: [Double]
    }
    public var sessions: [Bar] = []
    public var episodes: [Bar] = []
    public var rows: [Row] = []
    public var since: Double = 0
    public var until: Double = 0
    public init() {}
}

extension Store {
    public func timeline(since: Date, until: Date = Date(), maxRows: Int = 400) throws -> Timeline {
        try q.sync {
            let from = since.timeIntervalSince1970
            let to = until.timeIntervalSince1970
            let marks = try marksLocked()
            var out = Timeline()
            out.since = from
            out.until = to
            out.sessions = try rows(
                "SELECT \(Store.sessionCols) FROM sessions WHERE sid IS NOT NULL AND end>=? AND start<=? ORDER BY start", [from, to],
                map: sessionRow
            )
            .filter { marks[$0.key]?.state != Mark.hidden.rawValue }
            .map { Timeline.Bar(node: $0.key, title: $0.label, start: $0.start.timeIntervalSince1970, end: $0.end.timeIntervalSince1970) }
            out.episodes = try rows("SELECT title,start,end FROM episodes WHERE end>=? AND start<=? ORDER BY start", [from, to]) {
                Timeline.Bar(node: nil, title: text($0, 0), start: sqlite3_column_double($0, 1), end: sqlite3_column_double($0, 2))
            }
            out.rows = Array(try timelineRowsLocked(from: from, to: to, marks: marks).prefix(maxRows))
            return out
        }
    }

    private func timelineRowsLocked(from: Double, to: Double, marks: [String: MarkRow]) throws -> [Timeline.Row] {
        let states = try statesLocked()
        var times: [String: [Double]] = [:]
        var places: [String: Set<String>] = [:]
        let mentions = try rows(
            """
            SELECT e.key, m.kind, m.ref_id, m.ts FROM mentions m JOIN entities e ON e.id=m.entity_id
            WHERE m.ts>=? AND m.ts<=? ORDER BY m.ts
            """, [from, to]
        ) { MentionRow(key: text($0, 0), kind: text($0, 1), ref: sqlite3_column_int64($0, 2), ts: sqlite3_column_double($0, 3)) }
        for mention in mentions {
            places[mention.key, default: []].insert(mention.kind + ":\(mention.ref)")
            if let last = times[mention.key]?.last, mention.ts - last < 60 { continue }
            times[mention.key, default: []].append(mention.ts)
        }
        let entities = try rows("SELECT \(Store.entityCols) FROM entities", [], map: entityRow)
        return entities.compactMap { entity -> Timeline.Row? in
            let seenIn = places[entity.key]?.count ?? 0
            guard let seenAt = times[entity.key], let first = seenAt.first, let last = seenAt.last,
                states[entity.key] != "missing", marks[entity.key]?.state != Mark.hidden.rawValue,
                entity.url != nil || seenIn >= 2
            else { return nil }
            var node = GraphNode(entity, state: states[entity.key])
            node.first = first
            node.last = last
            node.weight = seenIn
            node.mark = marks[entity.key]?.state
            node.note = marks[entity.key]?.note
            return Timeline.Row(node: node, times: seenAt)
        }
        .sorted { ($0.node.last, $0.node.id) > ($1.node.last, $1.node.id) }
    }
}
