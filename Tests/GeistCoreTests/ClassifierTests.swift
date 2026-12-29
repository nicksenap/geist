import Foundation
import Testing

@testable import GeistCore

private let linear = Rule(kind: "ticket", pattern: #"\b(ENG-\d+)\b"#, url: "https://linear.app/acme/issue/$1")

private func classifier(_ rules: [Rule] = [], ignore: [String] = []) -> Classifier { Classifier(rules: rules, ignore: ignore) }

private func keys(_ text: String, _ classifier: Classifier) -> [String] {
    Extractor.entities(inText: text, bundleID: "", using: classifier).map(\.entity.key)
}

// MARK: matching

@Test func aRuleNamesTheEntityAfterItsFirstGroupAndFillsInTheLink() throws {
    let found = Extractor.entities(inText: "fixes ENG-12, ENG-12 and ENG-13", bundleID: "", using: classifier([linear]))
    #expect(found.map(\.entity.key) == ["ticket:ENG-12", "ticket:ENG-13"])
    #expect(found.first?.entity.url == "https://linear.app/acme/issue/ENG-12")
    #expect(found.allSatisfy { $0.isFromRule })
    let whole = classifier([Rule(kind: "doc", pattern: #"RFC \d+"#)])
    #expect(keys("see RFC 9110", whole) == ["doc:RFC 9110"])
    let outOfRange = classifier([Rule(kind: "doc", pattern: #"RFC \d+"#, url: "https://x/$3")])
    #expect(keys("see RFC 9110", outOfRange) == ["doc:RFC 9110"])
}

@Test func theFirstMatchingRuleWinsAndRulesBeatTheBuiltInSites() {
    let rules = classifier([linear, Rule(kind: "issue", pattern: #"[A-Z]+-\d+"#)])
    let page = Extractor.primaryEntity(url: "https://linear.app/acme/issue/ENG-12/slow", title: "ENG-12 Slow sync", using: rules)
    #expect(page?.key == "ticket:ENG-12")
    #expect(page?.name == "ENG-12 Slow sync")
    #expect(keys("https://linear.app/acme/issue/ENG-12/slow", rules).first == "ticket:ENG-12")
}

@Test func aTitleOnlyCountsWhenNothingElseKnowsThePage() {
    let rules = classifier([linear])
    #expect(
        Extractor.primaryEntity(url: "https://github.com/acme/widget/pull/3", title: "ENG-12 fix", using: rules)?.key
            == "github:acme/widget#3")
    let other = Extractor.primaryEntity(url: "https://search.example/?q=1", title: "about ENG-12", using: rules)
    #expect(other?.key == "ticket:ENG-12")
    #expect(other?.url == "https://linear.app/acme/issue/ENG-12")
}

@Test func ignoredKeysNeverAppear() {
    let rules = classifier([linear], ignore: ["^github:acme/", "^ticket:ENG-12$"])
    #expect(
        keys("ENG-12 ENG-123 https://github.com/acme/widget/pull/3 https://github.com/other/widget/pull/3", rules) == [
            "ticket:ENG-123", "github:other/widget#3",
        ])
    #expect(Extractor.primaryEntity(url: "https://github.com/acme/widget", title: "", using: rules) == nil)
}

@Test func brokenRulesAreReportedAndTheRestStillWork() {
    let rules = classifier([Rule(kind: "ticket", pattern: "("), Rule(kind: "banana", pattern: "x"), linear], ignore: ["["])
    #expect(rules.problems.count == 3)
    #expect(keys("ENG-12 x", rules) == ["ticket:ENG-12"])
}

// MARK: changing the rules

private func quiet(_ rules: [Rule] = [], ignore: [String] = [], sessions: String = "") -> Config {
    var config = Config()
    config.browserHistory = false
    config.githubLookup = false
    config.piSessionsDir = sessions
    config.rules = rules
    config.ignore = ignore
    return config
}

private func sessionMentioning(_ text: String) throws -> String {
    let root = tempDatabase().deletingPathExtension()
    let folder = root.appendingPathComponent("--w--")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let lines = [
        #"{"type":"session","id":"s1","cwd":"/nowhere","timestamp":"2026-01-01T10:00:00.000Z"}"#,
        #"{"type":"message","timestamp":"2026-01-01T10:01:00.000Z","message":{"role":"user","content":"\#(text)"}}"#,
    ]
    try lines.joined(separator: "\n").write(to: folder.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
    return root.path
}

private func entityKeys(_ store: Store) throws -> Set<String> { Set(try store.entities().map(\.key)) }

@Test func changingTheRulesReclassifiesWhatWasAlreadyCollected() throws {
    let store = try tempStore()
    let sessions = try sessionMentioning("do ENG-3")
    let old = Date().addingTimeInterval(-3600)
    try store.insert(
        FocusEvent(ts: old, app: "C", bundleID: "c", windowTitle: "One", url: "https://linear.app/acme/issue/ENG-1/one"))
    try store.insertIfChanged(
        Snapshot(ts: old, app: "C", bundleID: "c", windowTitle: "w", url: nil, text: "ENG-2 https://github.com/a/b/pull/1", hash: "h"))
    _ = try store.insert([Visit(ts: old, url: "https://linear.app/acme/issue/ENG-4/four", title: "Four", profile: "p")])

    try Refiner.pass(store: store, config: quiet(sessions: sessions))
    #expect(try entityKeys(store) == ["linear:ENG-1", "linear:ENG-4", "github:a/b#1"])
    try store.setEnrichment(key: "github:a/b#1", .found(.init(title: "Looked up", isPR: true, state: "merged")))

    let ruled = quiet([linear], sessions: sessions)
    #expect(try Refiner.pass(store: store, config: ruled).isReclassified)
    #expect(try entityKeys(store) == ["ticket:ENG-1", "ticket:ENG-2", "ticket:ENG-3", "ticket:ENG-4", "github:a/b#1"])
    #expect(try store.entity(key: "github:a/b#1")?.name == "Looked up")
    #expect(try store.entities().allSatisfy { $0.mentionCount == 1 })
    #expect(try !Refiner.pass(store: store, config: ruled).isReclassified)

    try Refiner.pass(store: store, config: quiet(ignore: ["^github:", "^linear:"], sessions: sessions))
    #expect(try entityKeys(store).isEmpty)
}

@Test func reclassifyingKeepsWhatPrunedScreensLeftBehind() throws {
    let store = try tempStore()
    let long = Date().addingTimeInterval(-90 * 86400)
    try store.insertIfChanged(
        Snapshot(ts: long, app: "C", bundleID: "c", windowTitle: "w", url: nil, text: "https://github.com/a/b/pull/1", hash: "h"))
    try Refiner.pass(store: store, config: quiet())
    var keepMonth = quiet([linear])
    keepMonth.retainSnapshotDays = 30
    try store.prune(keepMonth)
    #expect(try store.stats().snapshots == 0)
    try Refiner.pass(store: store, config: keepMonth)
    #expect(try entityKeys(store) == ["github:a/b#1"])
}
