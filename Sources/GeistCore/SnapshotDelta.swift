import Foundation
import SQLite3

/// #2 R7: snapshots of the same window are stored as line deltas against the previous one (keyframe every
/// `keyframeEvery`, or when the delta isn't smaller). The FTS index gets only the added lines, since unchanged lines are
/// already indexed under an earlier row. Readers always see full text: `snapshot(id:)` / `snapshots(since:)` rebuild it.
public enum LineDelta {
    /// Ops, one per line: `-<offset>` (removal, offset in the old text) and `+<offset>\t<line>` (insertion, offset in the new text).
    public static func encode(from old: [String], to new: [String]) -> String {
        let diff = new.difference(from: old)
        var ops: [String] = []
        for c in diff {
            switch c {
            case .remove(let o, _, _): ops.append("-\(o)")
            case .insert(let o, let e, _): ops.append("+\(o)\t\(e)")
            }
        }
        return ops.joined(separator: "\n")
    }

    /// Removals (descending, old offsets) then insertions (ascending, new offsets) — CollectionDifference semantics.
    public static func apply(_ delta: String, to old: [String]) -> [String]? {
        var removes: [Int] = [], inserts: [(Int, String)] = []
        for op in delta.split(separator: "\n", omittingEmptySubsequences: false) where !op.isEmpty {
            if op.first == "-", let o = Int(op.dropFirst()) { removes.append(o) }
            else if op.first == "+", let tab = op.firstIndex(of: "\t"), let o = Int(op[op.index(after: op.startIndex)..<tab]) { inserts.append((o, String(op[op.index(after: tab)...]))) }
            else { return nil }
        }
        var out = old
        for o in removes.sorted(by: >) { guard o < out.count else { return nil }; out.remove(at: o) }
        for (o, e) in inserts.sorted(by: { $0.0 < $1.0 }) { guard o <= out.count else { return nil }; out.insert(e, at: o) }
        return out
    }

    public static func lines(_ s: String) -> [String] { s.components(separatedBy: "\n") }
}

extension Store {
    static let keyframeEvery = 30

    func migrateSnapshotDeltas() throws {
        let cols = try rows("PRAGMA table_info(snapshots)", []) { text($0, 1) }
        if !cols.contains("base_id") { try exec("ALTER TABLE snapshots ADD COLUMN base_id INTEGER") }
        if !cols.contains("delta") { try exec("ALTER TABLE snapshots ADD COLUMN delta TEXT") }
        if !cols.contains("depth") { try exec("ALTER TABLE snapshots ADD COLUMN depth INTEGER DEFAULT 0") }
    }

    /// Full text of a snapshot (on the store queue). Walks back to the keyframe, then applies deltas forward.
    func fullTextLocked(_ id: Int64, memo: inout [Int64: String]) throws -> String? {
        if let t = memo[id] { return t }
        var chain: [(Int64, String)] = []   // (id, delta) newest first
        var cur: Int64? = id; var base: String?
        while let c = cur, chain.count < 200 {
            if let t = memo[c] { base = t; break }
            guard let row = try rows("SELECT text, base_id, delta FROM snapshots WHERE id=?", [c], map: { st in
                (text(st, 0), sqlite3_column_type(st, 1) == SQLITE_NULL ? nil : sqlite3_column_int64(st, 1), optText(st, 2))
            }).first else { return nil }
            if let d = row.2, let b = row.1 { chain.append((c, d)); cur = b } else { base = row.0; memo[c] = row.0; break }
        }
        guard var lines = base.map(LineDelta.lines) else { return nil }
        for (cid, d) in chain.reversed() {
            guard let next = LineDelta.apply(d, to: lines) else { Log.error("snapshot #\(cid): bad delta", "store"); return nil }
            lines = next; memo[cid] = lines.joined(separator: "\n")
        }
        return memo[id]
    }

    /// Delta base key: same app + same page (URL without query/fragment) when there is a URL — browser titles change with
    /// unread counts and audio badges — else same app + title. Any base is correct; a close one keeps deltas small.
    static func deltaKey(bundle: String, title: String, url: String?) -> String {
        if let u = url, !u.isEmpty { return bundle + "|" + (u.components(separatedBy: "?").first ?? u).components(separatedBy: "#").first! }
        return bundle + "|" + title
    }

    /// Insert as keyframe or delta (on the store queue).
    func insertSnapshotLocked(_ s: Snapshot) throws -> Int64 {
        let window = Store.deltaKey(bundle: s.bundleID, title: s.windowTitle, url: s.url)
        var prev: (id: Int64, text: String, depth: Int)?
        if let c = snapCache[window] { prev = c }
        else if let r = try rows(s.url.map { _ in "SELECT id, depth, url FROM snapshots WHERE bundle=? AND url LIKE ? ORDER BY ts DESC LIMIT 20" }
                                 ?? "SELECT id, depth, url FROM snapshots WHERE bundle=? AND title=? ORDER BY ts DESC LIMIT 1",
                                 [s.bundleID, s.url.map { (($0.components(separatedBy: "?").first ?? $0).components(separatedBy: "#").first ?? $0) + "%" } ?? s.windowTitle], map: { st in
            (sqlite3_column_int64(st, 0), Int(sqlite3_column_int64(st, 1)), optText(st, 2))
        }).first(where: { Store.deltaKey(bundle: s.bundleID, title: s.windowTitle, url: $0.2) == window }) {
            var memo: [Int64: String] = [:]
            if let t = try fullTextLocked(r.0, memo: &memo) { prev = (r.0, t, r.1) }
        }
        var delta: String?, body = s.text
        if let p = prev, p.depth + 1 < Store.keyframeEvery {
            let old = LineDelta.lines(p.text), new = LineDelta.lines(s.text)
            let d = LineDelta.encode(from: old, to: new)
            if d.utf8.count < s.text.utf8.count * 6 / 10 {
                delta = d
                body = d.split(separator: "\n").compactMap { op in op.first == "+" ? op.split(separator: "\t", maxSplits: 1).last.map(String.init) : nil }.joined(separator: "\n")
            }
        }
        let depth = delta == nil ? 0 : (prev?.depth ?? 0) + 1
        try run("INSERT INTO snapshots(ts,app,bundle,title,url,text,hash,base_id,delta,depth) VALUES(?,?,?,?,?,?,?,?,?,?)",
                [s.ts.timeIntervalSince1970, s.app, s.bundleID, s.windowTitle, s.url, delta == nil ? s.text : "", s.hash,
                 delta == nil ? nil : prev?.id, delta, depth])
        let id = sqlite3_last_insert_rowid(db)
        snapCache[window] = (id, s.text, depth)
        if snapCache.count > 200 { snapCache.removeAll() }
        try index(kind: .snapshot, id: id, ts: s.ts, app: s.app, title: s.windowTitle, url: s.url, body: body)
        return id
    }

    /// Before deleting snapshots older than `t`: turn kept rows whose base is going away into keyframes (full text + FTS).
    func rebaseSnapshotsLocked(olderThan t: Double) throws {
        let ids = try rows("SELECT id FROM snapshots WHERE ts>=? AND base_id IN (SELECT id FROM snapshots WHERE ts<?)", [t, t]) { sqlite3_column_int64($0, 0) }
        var memo: [Int64: String] = [:]
        for id in ids {
            guard let full = try fullTextLocked(id, memo: &memo) else { continue }
            try run("UPDATE snapshots SET text=?, delta=NULL, base_id=NULL, depth=0 WHERE id=?", [full, id])
            try run("UPDATE fts SET body=? WHERE kind='snapshot' AND ref_id=?", [full, id])
        }
        // Rows deeper in those chains now sit on a keyframe at depth 0; depths only bound chain length, so leave them.
        snapCache.removeAll()
    }

    public struct CompactReport: Sendable { public var rows: Int; public var deltas: Int; public var bytesBefore: Int; public var bytesAfter: Int }

    /// Re-encode existing full-text snapshots as deltas (one-off, for data written before R7), then VACUUM.
    public func compactSnapshots(vacuum: Bool = true) throws -> CompactReport {
        try q.sync {
            let before = try rows("SELECT COALESCE(sum(length(text)) + sum(length(COALESCE(delta,''))),0) FROM snapshots", []) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
            let all = try rows("SELECT id, bundle, title, url, delta IS NULL FROM snapshots ORDER BY ts", []) { st in
                (sqlite3_column_int64(st, 0), Store.deltaKey(bundle: text(st, 1), title: text(st, 2), url: optText(st, 3)), sqlite3_column_int(st, 4) != 0)
            }
            var lastBy: [String: (id: Int64, text: String, depth: Int)] = [:]
            var deltas = 0, rowsSeen = 0; var memo: [Int64: String] = [:]
            try exec("BEGIN")
            do {
            for (id, window, isKey) in all {
                guard let full = try fullTextLocked(id, memo: &memo) else { continue }
                if !isKey { lastBy[window] = (id, full, Store.keyframeEvery); continue }   // existing delta: usable base only via its own chain
                rowsSeen += 1
                if let p = lastBy[window], p.depth + 1 < Store.keyframeEvery {
                    let d = LineDelta.encode(from: LineDelta.lines(p.text), to: LineDelta.lines(full))
                    if d.utf8.count < full.utf8.count * 6 / 10 {
                        let added = d.split(separator: "\n").compactMap { op in op.first == "+" ? op.split(separator: "\t", maxSplits: 1).last.map(String.init) : nil }.joined(separator: "\n")
                        try run("UPDATE snapshots SET text='', delta=?, base_id=?, depth=? WHERE id=?", [d, p.id, p.depth + 1, id])
                        try run("UPDATE fts SET body=? WHERE kind='snapshot' AND ref_id=?", [added, id])
                        lastBy[window] = (id, full, p.depth + 1); deltas += 1; continue
                    }
                }
                lastBy[window] = (id, full, 0)
                if memo.count > 400 { memo.removeAll() }
            }
            try exec("COMMIT")
            } catch { try? exec("ROLLBACK"); snapCache.removeAll(); throw error }
            snapCache.removeAll()
            if vacuum { try exec("VACUUM") }
            let after = try rows("SELECT COALESCE(sum(length(text)) + sum(length(COALESCE(delta,''))),0) FROM snapshots", []) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
            return CompactReport(rows: rowsSeen, deltas: deltas, bytesBefore: before, bytesAfter: after)
        }
    }
}
