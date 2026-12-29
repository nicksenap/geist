import Testing
import Foundation
@testable import GeistCore

private func tempStore() throws -> Store {
    try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("geist-test-\(UUID().uuidString).db"))
}

/// A sessions directory with one session file; returns the directory.
private func sessionsDir(_ lines: [String], name: String = "2026-01-01T00-00-00-000Z_s1.jsonl") throws -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("geist-sessions-\(UUID().uuidString)/--tmp-work--")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try lines.joined(separator: "\n").write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    return dir.deletingLastPathComponent().path
}

private let session = [
    #"{"type":"session","version":3,"id":"s1","timestamp":"2026-01-01T10:00:00.000Z","cwd":"/tmp/does-not-exist/login-fix"}"#,
    #"{"type":"message","timestamp":"2026-01-01T10:00:01.000Z","message":{"role":"system","content":"see https://github.com/acme/hidden/pull/1"}}"#,
    #"{"type":"message","timestamp":"2026-01-01T10:00:02.000Z","message":{"role":"user","content":[{"type":"text","text":"fix the login timeout\nfrom https://acme.slack.com/archives/C123/p1700000000123456?thread_ts=1699999999.000100&cid=C123"}]}}"#,
    #"{"type":"message","timestamp":"2026-01-01T10:05:00.000Z","message":{"role":"assistant","content":[{"type":"thinking","thinking":"acme/secret#9"},{"type":"text","text":"Opened acme/widget-service#385 for ENG-12."},{"type":"toolCall","name":"bash","arguments":{"command":"gh pr view https://github.com/acme/widget-service/pull/385"}}]}}"#,
    #"{"type":"message","timestamp":"2026-01-01T10:06:00.000Z","message":{"role":"toolResult","content":[{"type":"text","text":"also open: https://github.com/acme/widget-service/pull/390"}]}}"#,
]

// MARK: links

@Test func extractsSlackPermalinksGmailAndNotion() {
    let reply = Extractor.primaryEntity(url: "https://acme.slack.com/archives/C123/p1700000000123456?thread_ts=1699999999.000100&cid=C123", title: "")
    #expect(reply?.kind == .thread); #expect(reply?.key == "slack:C123/1699999999000100")   // a reply is keyed by its thread's root
    #expect(Extractor.primaryEntity(url: "https://acme.slack.com/archives/C123/p1699999999000100", title: "")?.key == "slack:C123/1699999999000100")
    #expect(Extractor.primaryEntity(url: "https://acme.slack.com/archives/C123", title: "")?.kind == .channel)
    let mail = Extractor.primaryEntity(url: "https://mail.google.com/mail/u/0/#inbox/FMfcgzQXKWdkJbVzTqLrNwGhPcDs", title: "Quarterly plan - me@acme.com - Gmail")
    #expect(mail?.kind == .email); #expect(mail?.name == "Quarterly plan")
    #expect(Extractor.primaryEntity(url: "https://mail.google.com/mail/u/0/#inbox", title: "Inbox (3) - me@acme.com - Gmail") == nil)
    let found = Extractor.entities(inText: "spec: https://www.notion.so/acme/Login-timeouts-0123456789abcdef0123456789abcdef.", bundleID: "")
    #expect(found.first?.entity.key == "notion:0123456789abcdef0123456789abcdef"); #expect(found.first?.entity.name == "Login timeouts")
}

// MARK: sessions

@Test func sessionLinksWhatWasWrittenNotWhatToolsPrinted() throws {
    let dir = try sessionsDir(session)
    let p = try #require(PiSessions.parse(path: PiSessions.files(in: dir)[0]))
    #expect(p.session.sid == "s1"); #expect(p.session.title == "fix the login timeout"); #expect(p.session.turns == 1)
    #expect(p.session.label == "login-fix · fix the login timeout")
    #expect(p.session.end.timeIntervalSince(p.session.start) == 300)
    // user text, assistant text and tool arguments count; system prompt, thinking, tool output and bare ticket keys do not
    #expect(Set(p.found.map(\.entity.key)) == ["slack:C123/1699999999000100", "github:acme/widget-service#385"])
}

@Test func ingestIsIncrementalAndSkipsSubagentTranscripts() throws {
    let dir = try sessionsDir(session)
    let nested = dir + "/--tmp-work--/subagent-artifacts"
    try FileManager.default.createDirectory(atPath: nested, withIntermediateDirectories: true)
    try session.joined(separator: "\n").replacingOccurrences(of: #""id":"s1""#, with: #""id":"sub""#).write(toFile: nested + "/x.jsonl", atomically: true, encoding: .utf8)
    try "not a session\n".write(toFile: dir + "/--tmp-work--/junk.jsonl", atomically: true, encoding: .utf8)
    let s = try tempStore(); var c = Config(); c.piSessionsDir = dir
    let first = try PiSessions.ingest(store: s, config: c)
    #expect(first.sessions == 1); #expect(first.mentions == 2)
    #expect(try s.sessions().map(\.sid) == ["s1"])
    #expect(try PiSessions.ingest(store: s, config: c) == (0, 0))   // unchanged files are not read again
    c.piSessionsDir = ""
    #expect(try PiSessions.ingest(store: s, config: c) == (0, 0))
}

@Test func repoFromGitRemote() {
    #expect(PiSessions.repo(fromRemote: "git@github.com:acme/widget.git")?.key == "github:acme/widget")
    #expect(PiSessions.repo(fromRemote: "https://github.com/acme/widget")?.url == "https://github.com/acme/widget")
    #expect(PiSessions.repo(fromRemote: "git@gitlab.com:acme/widget.git") == nil)
}

// MARK: graph

/// One session that wrote about a PR and a Slack thread, plus the same PR seen on screen next to an issue.
private func seeded() throws -> (Store, Date) {
    let s = try tempStore(); var c = Config(); c.piSessionsDir = try sessionsDir(session)
    let now = ISO8601DateFormatter().date(from: "2026-01-01T12:00:00Z")!
    try PiSessions.ingest(store: s, config: c)
    try s.insertIfChanged(Snapshot(ts: now.addingTimeInterval(-600), app: "Chrome", bundleID: "com.google.Chrome", windowTitle: "Fix login · Pull Request #385 · acme/widget-service",
                                   url: "https://github.com/acme/widget-service/pull/385", text: "closes https://github.com/acme/widget-service/issues/380 — tracked as DATA-412", hash: "h"))
    try Refiner.refreshEntities(store: s, now: now)
    return (s, now)
}

@Test func graphConnectsSessionsScreenAndContainers() throws {
    let (s, now) = try seeded()
    let g = try s.graph(since: now.addingTimeInterval(-86400))
    let ids = Set(g.nodes.map(\.id))
    #expect(ids == ["pi:s1", "github:acme/widget-service#385", "github:acme/widget-service#380", "github:acme/widget-service", "slack:C123/1699999999000100", "slack:C123"])
    #expect(!ids.contains("jira:DATA-412"))   // text-only, seen once
    func has(_ a: String, _ b: String, _ k: GraphEdge.Kind) -> Bool { g.edges.contains { $0.kind == k && Set([$0.source, $0.target]) == [a, b] } }
    #expect(has("pi:s1", "github:acme/widget-service#385", .mention))
    #expect(has("pi:s1", "slack:C123/1699999999000100", .mention))
    #expect(has("github:acme/widget-service#385", "github:acme/widget-service#380", .seen))
    #expect(has("github:acme/widget-service#385", "github:acme/widget-service", .part))
    #expect(has("slack:C123/1699999999000100", "slack:C123", .part))
    #expect(g.nodes.first { $0.id == "pi:s1" }?.name == "login-fix · fix the login timeout")
    #expect(g.nodes.first { $0.id == "github:acme/widget-service#385" }?.weight == 2)   // the session and the snapshot
}

@Test func graphLeavesOutWhatIsOlderThanTheRange() throws {
    let (s, now) = try seeded()
    let g = try s.graph(since: now.addingTimeInterval(-300))   // after the session ended and after the snapshot
    #expect(g.nodes.isEmpty); #expect(g.edges.isEmpty)
}

@Test func marksKeepLaterNodesAndRemoveHiddenOnes() throws {
    let (s, now) = try seeded()
    try s.setMark(key: "github:acme/widget-service#385", .later, note: "review after standup")
    try s.setMark(key: "slack:C123", .hidden)
    var g = try s.graph(since: now.addingTimeInterval(-86400))
    #expect(g.nodes.first { $0.id == "github:acme/widget-service#385" }?.note == "review after standup")
    #expect(!g.nodes.contains { $0.id == "slack:C123" }); #expect(g.hidden.map(\.id) == ["slack:C123"])
    #expect(!g.edges.contains { $0.source == "slack:C123" || $0.target == "slack:C123" })
    // "later" outlives the time range; the rest does not
    g = try s.graph(since: now.addingTimeInterval(-60))
    #expect(Set(g.nodes.map(\.id)) == ["github:acme/widget-service#385", "github:acme/widget-service"])
    try s.setMark(key: "github:acme/widget-service#385", nil)
    #expect(try s.graph(since: now.addingTimeInterval(-60)).nodes.isEmpty)
}

@Test func nodeDetailListsSightingsBothWays() throws {
    let (s, _) = try seeded()
    let pr = try #require(try s.nodeDetail(key: "github:acme/widget-service#385"))
    #expect(pr.sightings.map(\.kind) == ["snapshot", "session"])   // newest first
    #expect(pr.sightings.last?.node == "pi:s1"); #expect(pr.sightings.last?.title == "fix the login timeout")
    let session = try #require(try s.nodeDetail(key: "pi:s1"))
    #expect(session.cwd == "/tmp/does-not-exist/login-fix")
    #expect(Set(session.sightings.compactMap(\.node)) == ["github:acme/widget-service#385", "slack:C123/1699999999000100"])
    #expect(try s.nodeDetail(key: "github:acme/widget-service")?.node.kind == "repo")   // a container known only from keys
    #expect(try s.nodeDetail(key: "nope") == nil)
}

@Test func filterByKindStateAndLinks() {
    func n(_ id: String, _ kind: String, state: String? = nil, mark: String? = nil) -> GraphNode { GraphNode(id: id, kind: kind, name: id, first: 0, last: 0, weight: 1, state: state, mark: mark) }
    let g = Graph(nodes: [n("s", "session"), n("open", "pr", state: "open"), n("done", "pr", state: "merged"), n("kept", "issue", state: "closed", mark: "later"), n("alone", "doc")],
                  edges: [GraphEdge(source: "s", target: "open", kind: .mention, weight: 1), GraphEdge(source: "s", target: "done", kind: .mention, weight: 1),
                          GraphEdge(source: "done", target: "kept", kind: .seen, weight: 1)])
    var f = Graph.Filter()
    #expect(g.filtered(f).nodes.count == 5)
    f.hideFinished = true
    #expect(Set(g.filtered(f).nodes.map(\.id)) == ["s", "open", "kept", "alone"])   // marked "later" survives
    #expect(g.filtered(f).edges.count == 1)
    f.hideIsolated = true
    #expect(Set(g.filtered(f).nodes.map(\.id)) == ["s", "open", "kept"])
    f = Graph.Filter(); f.kinds = ["pr"]
    #expect(Set(g.filtered(f).nodes.map(\.id)) == ["open", "done", "kept"])
    f = Graph.Filter(); f.onlyLater = true
    #expect(Set(g.filtered(f).nodes.map(\.id)) == ["kept", "done"])
}

// MARK: GitHub lookups

@Test func lookupSetsTitleKindAndStateAndDropsPlaceholders() throws {
    let (s, now) = try seeded()
    let n = try Enricher.github(store: s) { repo, number in
        number == 385 ? .found(.init(title: "Fix login timeout", isPR: true, state: "merged")) : (number == 380 ? .missing : .failed)
    }
    #expect(n == 1)
    let g = try s.graph(since: now.addingTimeInterval(-86400))
    let pr = g.nodes.first { $0.id == "github:acme/widget-service#385" }
    #expect(pr?.name == "Fix login timeout"); #expect(pr?.state == "merged")
    #expect(!g.nodes.contains { $0.id == "github:acme/widget-service#380" })   // GitHub has no such issue
    // a later sighting with a window title does not overwrite the looked-up title
    try s.upsert(Entity(kind: .pr, key: "github:acme/widget-service#385", name: "A much longer browser window title for the same PR", url: "https://github.com/acme/widget-service/pull/385"))
    #expect(try s.entity(key: "github:acme/widget-service#385")?.name == "Fix login timeout")
    // merged is final; missing is retried once stale
    #expect(try s.entitiesToEnrich(limit: 10, before: Date().addingTimeInterval(60)).map(\.key) == ["github:acme/widget-service#380"])
    #expect(try s.entitiesToEnrich(limit: 10, before: Date().addingTimeInterval(-60)).isEmpty)
}

@Test func decodesIssueJSON() {
    #expect(Enricher.item(fromIssueJSON: Data(#"{"title":"T","state":"closed","pull_request":{"merged_at":"2026-01-01T00:00:00Z"}}"#.utf8)) == .init(title: "T", isPR: true, state: "merged"))
    #expect(Enricher.item(fromIssueJSON: Data(#"{"title":"T","state":"closed","pull_request":{"merged_at":null}}"#.utf8)) == .init(title: "T", isPR: true, state: "closed"))
    #expect(Enricher.item(fromIssueJSON: Data(#"{"title":"T","state":"open"}"#.utf8)) == .init(title: "T", isPR: false, state: "open"))
    #expect(Enricher.item(fromIssueJSON: Data(#"{"message":"Not Found"}"#.utf8)) == nil)
    #expect(Enricher.reference("github:acme/widget#12")! == ("acme/widget", 12)); #expect(Enricher.reference("slack:C1") == nil)
}

// MARK: layout

@Test func layoutSettlesWithLinkedNodesCloserThanStrangers() {
    // two triangles, not connected to each other
    var l = ForceLayout(count: 6, links: [(0, 1), (1, 2), (0, 2), (3, 4), (4, 5), (3, 5)].map { .init(a: $0.0, b: $0.1, length: 48) })
    l.run(limit: 1000)
    #expect(l.settled)
    func d(_ a: Int, _ b: Int) -> Double { let v = l.position[a] - l.position[b]; return (v * v).sum().squareRoot() }
    #expect(l.position.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    for (a, b) in [(0, 1), (1, 2), (3, 4)] { #expect(d(a, b) > 15); #expect(d(a, b) < 120) }
    #expect(d(0, 3) > d(0, 1)); #expect(d(0, 3) < 600)   // apart, but gravity keeps both groups on the page
}

@Test func layoutKeepsKnownPositionsAndPins() {
    let start: [Int: ForceLayout.Point] = [0: .init(100, 100), 1: .init(140, 100)]
    var l = ForceLayout(count: 2, links: [.init(a: 0, b: 1, length: 40)], start: start)
    #expect(l.position[0] == .init(100, 100))
    l.pin(0, at: .init(300, -50))
    for _ in 0..<50 { l.tick() }
    #expect(l.position[0] == .init(300, -50))   // held where it was dragged
    let empty = ForceLayout(count: 0, links: [])
    #expect(empty.position.isEmpty)
}
