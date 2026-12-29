import Foundation
import SQLite3
import Testing

@testable import GeistCore

private func chat(_ n: Int) -> String {
    (0..<n).map { "Alex Kim\n10:\(String(format: "%02d", $0 % 60))\nmessage number \($0) about the retry fix" }.joined(separator: "\n")
        + "\nSend message"
}

@Test func lineDeltaRoundTrips() {
    let a = ["a", "b", "c", "d"]
    let b = ["a", "x", "c", "d", "e", "\tweird"]
    #expect(LineDelta.apply(LineDelta.encode(from: a, to: b), to: a) == b)
    #expect(LineDelta.apply(LineDelta.encode(from: b, to: []), to: b) == [])
    #expect(LineDelta.apply("bogus", to: a) == nil)
}

@Test func snapshotsStoreDeltasButReadFullText() throws {
    let s = try tempStore()
    var ids: [Int64] = []
    for i in 0..<5 {
        let snap = Snapshot(
            ts: Date().addingTimeInterval(Double(i)), app: "Chrome", bundleID: "c", windowTitle: "dm", url: nil,
            text: chat(40 + i) + (i == 4 ? "\nzebra-unique" : ""), hash: "h\(i)")
        ids.append(try s.insertIfChanged(snap)!)
    }
    for (i, id) in ids.enumerated() { #expect(try s.snapshot(id: id)?.text == chat(40 + i) + (i == 4 ? "\nzebra-unique" : "")) }
    #expect(
        try s.snapshots(since: .distantPast).map(\.text) == (0..<5).reversed().map { chat(40 + $0) + ($0 == 4 ? "\nzebra-unique" : "") })
    let deltas = try s.q.sync {
        try s.rows("SELECT count(*) FROM snapshots WHERE delta IS NOT NULL", []) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
    }
    #expect(deltas == 4)
    #expect(try s.search("zebra").first?.id == ids[4])
    let s2 = try Store(path: URL(fileURLWithPath: try s.q.sync { String(cString: sqlite3_db_filename(s.db, "main")) }))
    let id6 = try s2.insertIfChanged(Snapshot(app: "Chrome", bundleID: "c", windowTitle: "dm", url: nil, text: chat(46), hash: "h6"))!
    #expect(try s2.snapshot(id: id6)?.text == chat(46))
}

@Test func pruneRebasesSurvivingDeltaChains() throws {
    let s = try tempStore()
    let old = Date().addingTimeInterval(-40 * 86400)
    _ = try s.insertIfChanged(Snapshot(ts: old, app: "C", bundleID: "c", windowTitle: "w", url: nil, text: chat(30), hash: "a"))
    let keep = try s.insertIfChanged(Snapshot(app: "C", bundleID: "c", windowTitle: "w", url: nil, text: chat(31), hash: "b"))!
    let keep2 = try s.insertIfChanged(Snapshot(app: "C", bundleID: "c", windowTitle: "w", url: nil, text: chat(32), hash: "c"))!
    var c = Config()
    c.retainSnapshotDays = 30
    try s.prune(c)
    #expect(try s.stats().snapshots == 2)
    #expect(try s.snapshot(id: keep)?.text == chat(31))
    #expect(try s.snapshot(id: keep2)?.text == chat(32))
    #expect(try s.search("message number 3").contains { $0.id == keep })
}

@Test func searchSkipsRedactedAndEmptyFocus() throws {
    let s = try tempStore()
    try s.insert(FocusEvent(app: "A", bundleID: "a", windowTitle: "[redacted]"))
    try s.insert(FocusEvent(app: "A", bundleID: "a", windowTitle: ""))
    try s.insert(FocusEvent(app: "A", bundleID: "a", windowTitle: "real window"))
    #expect(try s.search("", kinds: [.focus]).map(\.windowTitle) == ["real window"])
    #expect(try s.search("redacted").isEmpty)
}
