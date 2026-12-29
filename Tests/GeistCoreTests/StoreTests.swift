import Testing
import Foundation
@testable import GeistCore

private func tempStore() throws -> Store {
    try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("geist-test-\(UUID().uuidString).db"))
}

@Test func snapshotIsSearchableByPrefixWords() throws {
    let store = try tempStore()
    try store.insertIfChanged(Snapshot(app: "Slack", bundleID: "com.slack", windowTitle: "general", url: "https://slack.com/x",
                                       text: "p99 latency is 12s since 10:00\nSearch is slow on staging", hash: "h"))
    let hits = try store.search("laten stage")
    #expect(hits.count == 1)
    #expect(hits[0].kind == .snapshot)
    #expect(hits[0].url == "https://slack.com/x")
    #expect(hits[0].snippet.contains("«"))
}

@Test func snapshotDedupsOnHash() throws {
    let store = try tempStore()
    let s = Snapshot(app: "A", bundleID: "b", windowTitle: "w", url: nil, text: "hello world text", hash: "h1")
    #expect(try store.insertIfChanged(s) != nil)
    #expect(try store.insertIfChanged(s) == nil)
    var s2 = s; s2.hash = "h2"; s2.text = "changed text"
    #expect(try store.insertIfChanged(s2) != nil)
    #expect(try store.stats().snapshots == 2)
}

@Test func matchAllAndKindFilter() throws {
    let store = try tempStore()
    try store.insert(FocusEvent(app: "A", bundleID: "b", windowTitle: "one"))
    try store.insertIfChanged(Snapshot(app: "A", bundleID: "b", windowTitle: "two", url: nil, text: "some text on screen", hash: "h"))
    #expect(try store.search("*").count == 2)
    #expect(try store.search("", kinds: [.focus]).count == 1)
}

@Test func pruneRespectsRetention() throws {
    let store = try tempStore()
    try store.insert(FocusEvent(ts: Date().addingTimeInterval(-100 * 86400), app: "A", bundleID: "b", windowTitle: "old"))
    try store.insert(FocusEvent(app: "A", bundleID: "b", windowTitle: "new"))
    var c = Config(); c.retainFocusDays = 90
    try store.prune(c)
    #expect(try store.stats().focus == 1)
    #expect(try store.search("old").isEmpty)
}

@Test func maskingCatchesCommonSecrets() {
    let (o, n) = Mask.apply("""
    export AWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE
    token: ghp_abcdefghijklmnopqrstuvwxyz0123456789
    Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U
    card 4111 1111 1111 1111 but not 1234 5678 9012 3456
    password = hunter2hunter2
    plain text stays
    """)
    #expect(n >= 5)
    #expect(!o.contains("AKIAIOSFODNN7EXAMPLE"))
    #expect(!o.contains("ghp_"))
    #expect(!o.contains("4111 1111 1111 1111"))
    #expect(o.contains("1234 5678 9012 3456"))  // fails Luhn → left alone
    #expect(o.contains("password=[masked]") || o.contains("password =[masked]"))
    #expect(o.contains("plain text stays"))
}

@Test func denyHostMatchesSuffixAndPathPrefix() {
    let c = Config()
    #expect(c.isDenied(bundleID: "x", title: "t", url: "https://accounts.google.com/signin"))
    #expect(c.isDenied(bundleID: "x", title: "t", url: "https://my.1password.com/vaults"))
    #expect(c.isDenied(bundleID: "x", title: "t", url: "https://stripe.com/dashboard/payments"))
    #expect(!c.isDenied(bundleID: "x", title: "t", url: "https://stripe.com/docs"))
    #expect(!c.isDenied(bundleID: "x", title: "t", url: "https://github.com/x"))
}
