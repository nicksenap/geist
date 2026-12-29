import Foundation
import SQLite3

public enum LineDelta {
    public static func encode(from old: [String], to new: [String]) -> String {
        let diff = new.difference(from: old) { $0.utf8.elementsEqual($1.utf8) }
        var ops: [String] = []
        for c in diff {
            switch c {
            case .remove(let o, _, _): ops.append("-\(o)")
            case .insert(let o, let e, _): ops.append("+\(o)\t\(e)")
            }
        }
        return ops.joined(separator: "\n")
    }

    public static func apply(_ delta: String, to old: [String]) -> [String]? {
        var removes: [Int] = []
        var inserts: [(Int, String)] = []
        for op in lines(delta) where !op.isEmpty {
            if op.first == "-", let o = Int(op.dropFirst()) {
                removes.append(o)
            } else if op.first == "+", let tab = op.firstIndex(of: "\t"), let o = Int(op[op.index(after: op.startIndex)..<tab]) {
                inserts.append((o, String(op[op.index(after: tab)...])))
            } else {
                return nil
            }
        }
        var out = old
        for o in removes.sorted(by: >) {
            guard out.indices.contains(o) else { return nil }
            out.remove(at: o)
        }
        for (o, e) in inserts.sorted(by: { $0.0 < $1.0 }) {
            guard (0...out.count).contains(o) else { return nil }
            out.insert(e, at: o)
        }
        return out
    }

    public static func lines(_ s: String) -> [String] {
        s.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { String(Substring($0)) }
    }
}

extension Store {
    static let keyframeEvery = 30

    func migrateSnapshotDeltas() throws {
        let cols = try rows("PRAGMA table_info(snapshots)", []) { text($0, 1) }
        if !cols.contains("base_id") { try exec("ALTER TABLE snapshots ADD COLUMN base_id INTEGER") }
        if !cols.contains("delta") { try exec("ALTER TABLE snapshots ADD COLUMN delta TEXT") }
        if !cols.contains("depth") { try exec("ALTER TABLE snapshots ADD COLUMN depth INTEGER DEFAULT 0") }
    }

    func fullTextLocked(_ id: Int64, memo: inout [Int64: String]) throws -> String? {
        if let t = memo[id] { return t }
        var chain: [(Int64, String)] = []
        var cur: Int64? = id
        var base: String?
        while let c = cur, chain.count < 200 {
            if let t = memo[c] {
                base = t
                break
            }
            guard
                let row = try rows(
                    "SELECT text, base_id, delta FROM snapshots WHERE id=?", [c],
                    map: { st in
                        (text(st, 0), sqlite3_column_type(st, 1) == SQLITE_NULL ? nil : sqlite3_column_int64(st, 1), optText(st, 2))
                    }
                ).first
            else { return nil }
            if let d = row.2, let b = row.1 {
                chain.append((c, d))
                cur = b
            } else {
                base = row.0
                memo[c] = row.0
                break
            }
        }
        guard var lines = base.map(LineDelta.lines) else { return nil }
        for (cid, d) in chain.reversed() {
            guard let next = LineDelta.apply(d, to: lines) else {
                Log.error("snapshot #\(cid): bad delta", "store")
                return nil
            }
            lines = next
            memo[cid] = lines.joined(separator: "\n")
        }
        return memo[id]
    }

    static func deltaKey(bundle: String, title: String, url: String?) -> String {
        if let u = url, !u.isEmpty { return bundle + "|" + String(u.prefix { $0 != "?" && $0 != "#" }) }
        return bundle + "|" + title
    }

    func insertSnapshotLocked(_ s: Snapshot) throws -> Int64 {
        let window = Store.deltaKey(bundle: s.bundleID, title: s.windowTitle, url: s.url)
        var prev: (id: Int64, text: String, depth: Int)?
        if let c = snapCache[window] {
            prev = c
        } else if let r = try rows(
            s.url.map { _ in "SELECT id, depth, url FROM snapshots WHERE bundle=? AND url LIKE ? ORDER BY ts DESC LIMIT 20" }
                ?? "SELECT id, depth, url FROM snapshots WHERE bundle=? AND title=? ORDER BY ts DESC LIMIT 1",
            [
                s.bundleID,
                s.url.map { (($0.components(separatedBy: "?").first ?? $0).components(separatedBy: "#").first ?? $0) + "%" }
                    ?? s.windowTitle,
            ],
            map: { st in
                (sqlite3_column_int64(st, 0), Int(sqlite3_column_int64(st, 1)), optText(st, 2))
            }
        ).first(where: { Store.deltaKey(bundle: s.bundleID, title: s.windowTitle, url: $0.2) == window }) {
            var memo: [Int64: String] = [:]
            if let t = try fullTextLocked(r.0, memo: &memo) { prev = (r.0, t, r.1) }
        }
        var delta: String?
        var body = s.text
        if let p = prev, p.depth + 1 < Store.keyframeEvery {
            let old = LineDelta.lines(p.text)
            let new = LineDelta.lines(s.text)
            let d = LineDelta.encode(from: old, to: new)
            if d.utf8.count < s.text.utf8.count * 6 / 10 {
                delta = d
                body = LineDelta.lines(d).compactMap { op in
                    op.first == "+" ? op.split(separator: "\t", maxSplits: 1).last.map(String.init) : nil
                }.joined(separator: "\n")
            }
        }
        let depth = delta == nil ? 0 : (prev?.depth ?? 0) + 1
        try run(
            "INSERT INTO snapshots(ts,app,bundle,title,url,text,hash,base_id,delta,depth) VALUES(?,?,?,?,?,?,?,?,?,?)",
            [
                s.ts.timeIntervalSince1970, s.app, s.bundleID, s.windowTitle, s.url, delta == nil ? s.text : "", s.hash,
                delta == nil ? nil : prev?.id, delta, depth,
            ])
        let id = sqlite3_last_insert_rowid(db)
        snapCache[window] = (id, s.text, depth)
        if snapCache.count > 200 { snapCache.removeAll() }
        try index(kind: .snapshot, id: id, ts: s.ts, app: s.app, title: s.windowTitle, url: s.url, body: body)
        return id
    }

    func rebaseSnapshotsLocked(olderThan t: Double) throws {
        let ids = try rows("SELECT id FROM snapshots WHERE ts>=? AND base_id IN (SELECT id FROM snapshots WHERE ts<?)", [t, t]) {
            sqlite3_column_int64($0, 0)
        }
        var memo: [Int64: String] = [:]
        for id in ids {
            guard let full = try fullTextLocked(id, memo: &memo) else { continue }
            try run("UPDATE snapshots SET text=?, delta=NULL, base_id=NULL, depth=0 WHERE id=?", [full, id])
            try run("UPDATE fts SET body=? WHERE kind='snapshot' AND ref_id=?", [full, id])
        }
        snapCache.removeAll()
    }
}
