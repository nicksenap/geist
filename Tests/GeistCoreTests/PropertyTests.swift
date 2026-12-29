import CoreGraphics
import Foundation
import PropertyBased
import Testing

@testable import GeistCore

private func pick<T: Sendable>(_ values: [T]) -> Generator<T, Shrink.Integer<Int>> {
    Gen.int(in: 0...(values.count - 1)).map { values[$0] }
}

private let awkwardLines = [
    "a", "b", "", "same", "a\r", "\r", "\t", "1\tx", "-1", "+0\ty", "caf\u{E9}", "cafe\u{301}", "\u{301}", "👩‍👩‍👧", "\u{2028}", " a",
]

// MARK: snapshots

@Test func anyLineDeltaRestoresTheExactBytes() async {
    let text = pick(awkwardLines).array(of: 0...8)
    await propertyCheck(count: Fuzz.runs(2000), input: text, text) { old, new in
        let restored = LineDelta.apply(LineDelta.encode(from: old, to: new), to: old)
        #expect(restored?.map { Array($0.utf8) } == new.map { Array($0.utf8) })
    }
}

// MARK: masking

private let secrets = [
    "AKIAIOSFODNN7EXAMPLE", "ghp_" + String(repeating: "a1B2", count: 9), "xoxb-1234567890-abcdefghij",
    "sk-ant-" + String(repeating: "x9", count: 14), "4111 1111 1111 1111", "123-45-6789", "GB82 WEST 1234 5698 7654 32",
]

@Test func aSecretNeverSurvivesMaskingWhateverSurroundsIt() async {
    let around = pick(["", " ", "\n", "key: ", "\"", "(", ")", ",", "日本 ", "é ", "👍 ", "12 ", "password=", "Bearer ", "a b\t"]).array(
        of: 0...4)
    await propertyCheck(count: Fuzz.runs(1500), input: around, pick(secrets), around) { before, secret, after in
        let masked = Mask.apply(before.joined() + " " + secret + " " + after.joined()).0
        #expect(!masked.contains(secret))
    }
}

@Test func noMixOfSecretsLetsOneThrough() async {
    let words = pick(secrets + ["password = hunter2hunter2", "token: abcdefgh", "hello", "\n", "pwd=", "secret:", "42"]).array(of: 0...6)
    await propertyCheck(count: Fuzz.runs(1500), input: words) { words in
        let masked = Mask.apply(words.joined(separator: " ")).0
        #expect((secrets + ["hunter2hunter2", "abcdefgh"]).allSatisfy { !masked.contains($0) })
    }
}

// MARK: episodes

@Test func episodesCoverEveryEventOnceAndNeverOverlap() async {
    let gaps = pick([0, 1, 20, 59, 61, 130, 400, 1500, 1799, 1800, 1801, 5000])
    await propertyCheck(count: Fuzz.runs(2000), input: zip(gaps, Gen.int(in: 0...3)).array(of: 1...25)) { steps in
        var clock = 1_700_000_000.0
        let events = steps.map { gap, topic in
            clock += Double(gap)
            return FocusEvent(
                ts: Date(timeIntervalSince1970: clock), app: "App\(topic)", bundleID: "app.\(topic)", windowTitle: "Topic \(topic)")
        }
        let episodes = Segmenter.segment(events, now: Date(timeIntervalSince1970: clock + 5))
        #expect(episodes.allSatisfy { $0.start <= $0.end })
        #expect(zip(episodes, episodes.dropFirst()).allSatisfy { $0.end <= $1.start })
        #expect(events.allSatisfy { event in episodes.contains { $0.start <= event.ts && event.ts <= $0.end } })
        #expect(episodes.reduce(0) { $0 + $1.focusCount } == events.count)
    }
}

// MARK: links

@Test func aLinkFoundInTextLeadsBackToTheSameEntity() async {
    let links = [
        "https://github.com/acme/widget/pull/12", "https://github.com/acme/widget/issues/7", "https://github.com/acme/widget",
        "https://acme.slack.com/archives/C123/p1700000000123456", "https://acme.slack.com/archives/C123",
        "https://acme.slack.com/archives/C123/p1700000000123456?thread_ts=1699999999.000100&cid=C123",
        "https://linear.app/acme/issue/ENG-12/slow-sync", "https://docs.google.com/document/d/abcdefgh12345/edit",
        "https://www.notion.so/acme/Plan-0123456789abcdef0123456789abcdef",
    ]
    let suffix = pick(["", "?x=1", "#comment-3", "?a=b#c"])
    let title = pick(["", "PR 12", "a - b", "[ENG-9] x"])
    await propertyCheck(count: Fuzz.runs(500), input: pick(links), suffix, title) { link, suffix, title in
        let url = link.contains("?") ? link : link + suffix
        let entity = try #require(Extractor.primaryEntity(url: url, title: title))
        let canonical = try #require(entity.url)
        #expect(Extractor.primaryEntity(url: canonical, title: "")?.key == entity.key)
    }
}

@Test func extractionSurvivesArbitraryText() async {
    let pieces = pick([
        "https://", "github.com/", "acme/widget", "#12", "/pull/", "9999999999999999999999", "https://acme.slack.com/archives/", "C1/p",
        "?thread_ts=",
        "%", "[", " ", "\n", "👍", "ENG-1", "(Channel)", "Alex Kim\n10:02\n", "\u{0}", "https://docs.google.com/document/d/",
    ])
    await propertyCheck(count: Fuzz.runs(1500), input: pieces.array(of: 0...10)) { parts in
        let found = Extractor.entities(inText: parts.joined(), bundleID: "slack")
        #expect(Set(found.map(\.entity.key)).count == found.count)
        #expect(found.allSatisfy { !$0.entity.key.isEmpty && !$0.entity.name.isEmpty })
    }
}

// MARK: layout

@Test func layoutStaysFiniteForAnyGraph() async {
    let node = Gen.int(in: -1...12)
    let points = pick([0.0, 1e-9, 5, -300, 1e6])
    let pairs = zip(node, node).array(of: 0...30)
    let start = zip(points, points).array(of: 0...12)
    await propertyCheck(count: Fuzz.runs(300), input: pairs, start) { pairs, start in
        let known = Dictionary(uniqueKeysWithValues: start.enumerated().map { ($0, ForceLayout.Point($1.0, $1.1)) })
        var layout = ForceLayout(count: 12, links: pairs.map { .init(a: $0.0, b: $0.1, length: 40) }, start: known)
        layout.pin(3, at: .init(7, 7))
        layout.run(limit: 60)
        #expect(layout.position.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        #expect(layout.position[3] == .init(7, 7))
    }
}

// MARK: graph

private let keys = [
    "github:acme/widget", "github:acme/widget#1", "github:acme/widget#2", "slack:C1", "slack:C1/170", "slack:C1/171", "jira:ENG-1", "pi:s0",
    "pi:s1",
]

private struct MentionSeed: Hashable, Sendable {
    let key: Int
    let kind: Int
    let ref: Int
}

private func inputs(_ seeds: [MentionSeed], marks: [Int], known: Int) -> GraphInputs {
    let kinds: [Kind] = [.session, .snapshot, .focus, .visit]
    var input = GraphInputs(since: 100)
    for (i, key) in keys.prefix(7).enumerated() where known & (1 << i) != 0 {
        let seen = Date(timeIntervalSince1970: 100 + Double(i))
        input.entities[key] = Entity(kind: .pr, key: key, name: key, url: i == 6 ? nil : "https://x/\(i)", firstSeen: seen, lastSeen: seen)
    }
    input.sessions = (0..<2).map {
        var session = AgentSession(
            sid: "s\($0)", path: "/\($0)", cwd: "/w", start: Date(timeIntervalSince1970: 100), end: Date(timeIntervalSince1970: 200),
            title: "t",
            turns: 1)
        session.id = Int64($0)
        return session
    }
    input.episodes = [EpisodeSpan(id: 1, start: 100, end: 101), EpisodeSpan(id: 2, start: 102, end: 103)]
    input.mentions = seeds.map { MentionRow(key: keys[$0.key], kind: kinds[$0.kind].rawValue, ref: Int64($0.ref), ts: 99 + Double($0.ref)) }
    for (i, mark) in marks.enumerated() where mark > 0 {
        input.marks[keys[i]] = MarkRow(state: (mark == 1 ? Mark.later : .hidden).rawValue, note: nil)
    }
    return input
}

private let seeds = zip(Gen.int(in: 0...6), Gen.int(in: 0...3), Gen.int(in: 0...4)).map { MentionSeed(key: $0.0, kind: $0.1, ref: $0.2) }
    .array(of: 0...14).map { Array(Set($0)) }
private let marks = Gen.int(in: 0...2).array(of: 9)

@Test func graphIsWellFormed() async {
    await propertyCheck(count: Fuzz.runs(1500), input: seeds, marks, Gen.int(in: 0...127)) { seeds, marks, known in
        var builder = GraphBuilder(inputs(seeds, marks: marks, known: known))
        let graph = builder.build()
        let ids = Set(graph.nodes.map(\.id))
        #expect(ids.count == graph.nodes.count)
        #expect(ids.isDisjoint(with: graph.hidden.map(\.id)))
        #expect(graph.edges.allSatisfy { ids.contains($0.source) && ids.contains($0.target) && $0.source < $0.target && $0.weight > 0 })
        let hidden = Set(graph.hidden.map(\.id))
        for id in ids {
            guard let parent = GraphNode.parent(ofKey: id)?.id, !hidden.contains(parent) else { continue }
            #expect(graph.edges.contains { $0.kind == .part && Set([$0.source, $0.target]) == Set([id, parent]) })
        }
    }
}

@Test func graphDoesNotDependOnTheOrderOfMentions() async {
    await propertyCheck(count: Fuzz.runs(1500), input: seeds, marks, Gen.int(in: 0...127)) { seeds, marks, known in
        var forward = GraphBuilder(inputs(seeds, marks: marks, known: known))
        var backward = GraphBuilder(inputs(seeds.reversed(), marks: marks, known: known))
        let a = forward.build()
        let b = backward.build()
        #expect(a.nodes == b.nodes)
        #expect(a.edges == b.edges)
        #expect(a.hidden == b.hidden)
    }
}

@Test func filteringKeepsRevisitLaterAndIsStable() async {
    await propertyCheck(count: Fuzz.runs(1500), input: seeds, marks, Gen.int(in: 0...15)) { seeds, marks, flags in
        var builder = GraphBuilder(inputs(seeds, marks: marks, known: 127))
        let graph = builder.build()
        var filter = Graph.Filter()
        filter.hideFinished = flags & 1 != 0
        filter.onlyLater = flags & 2 != 0
        filter.hideIsolated = flags & 4 != 0
        if flags & 8 != 0 { filter.kinds = ["session"] }
        let once = graph.filtered(filter)
        let ids = Set(once.nodes.map(\.id))
        #expect(once.edges.allSatisfy { ids.contains($0.source) && ids.contains($0.target) })
        #expect(graph.nodes.filter { $0.mark == Mark.later.rawValue }.allSatisfy { ids.contains($0.id) })
        let twice = once.filtered(filter)
        #expect(twice.nodes == once.nodes)
        #expect(twice.edges == once.edges)
    }
}

// MARK: damaged input

@Test func damagedDeltasAreRejectedNotFatal() async {
    let pieces = pick(["+", "-", "0", "1", "7", "99999999999999999999", "\t", "\n", "a", "\r", "\u{301}", " "])
    let lines = pick(awkwardLines).array(of: 0...4)
    await propertyCheck(count: Fuzz.runs(2000), input: pieces.array(of: 0...12), lines) { delta, old in
        _ = LineDelta.apply(delta.joined(), to: old)
    }
}

@Test func damagedSessionFilesAreReadAsFarAsPossible() async throws {
    let good = [
        #"{"type":"session","id":"s1","cwd":"/w","timestamp":"2026-01-01T10:00:00.000Z"}"#,
        #"{"type":"message","timestamp":"2026-01-01T10:01:00.000Z","message":{"role":"user","content":"see https://github.com/acme/widget/pull/4"}}"#,
        #"{"type":"message","message":{"role":"assistant","content":[{"type":"toolCall","name":"bash","arguments":{"a":[1,null]}}]}}"#,
    ].joined(separator: "\n")
    let bytes = Array(good.utf8)
    let edit = zip(Gen.int(in: 0...(bytes.count - 1)), Gen.int(in: 0...255), Gen.int(in: 0...2))
    let path = tempDatabase().path + ".jsonl"
    await propertyCheck(count: Fuzz.runs(500), input: edit.array(of: 0...8)) { edits in
        var damaged = bytes
        for (position, byte, action) in edits where position < damaged.count {
            switch action {
            case 0: damaged[position] = UInt8(byte)
            case 1: damaged.remove(at: position)
            default: damaged.removeLast(min(byte, damaged.count))
            }
        }
        try Data(damaged).write(to: URL(fileURLWithPath: path))
        let parsed = PiSessions.parse(path: path)
        #expect(parsed.map { !$0.session.sid.isEmpty && $0.session.turns > 0 } ?? true)
        if edits.isEmpty { #expect(parsed?.found.count == 1) }
    }
}
