import Foundation
import Testing

@testable import GeistCore

@Test func configDecodesWithMissingKeysKeepingDefaults() throws {
    let json = #"{"snapshotIntervalSeconds": 9, "piSessionsDir": ""}"#
    let c = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
    #expect(c.snapshotIntervalSeconds == 9)
    #expect(c.piSessionsDir.isEmpty)
    #expect(c.snapshotAllowlist == Config().snapshotAllowlist)
    #expect(c.githubLookup)
}

@Test func configRoundTrips() throws {
    var c = Config()
    c.pausedUntil = Date().addingTimeInterval(60)
    c.githubLookup = false
    let back = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(c))
    #expect(back.isPaused)
    #expect(!back.githubLookup)
}

@Test func pauseStates() {
    var c = Config()
    #expect(!c.isPaused)
    c.pausedUntil = .distantFuture
    #expect(c.isPaused)
    c.pausedUntil = Date().addingTimeInterval(-1)
    #expect(!c.isPaused)
}

@Test func appearanceFallsBackToSystemWithoutLosingTheRest() throws {
    func decode(_ json: String) throws -> Config { try JSONDecoder().decode(Config.self, from: Data(json.utf8)) }
    #expect(try decode("{}").appearance == .system)
    #expect(try decode(#"{"appearance":"dark"}"#).appearance == .dark)
    let unknown = try decode(#"{"appearance":"sepia","denylist":["x"]}"#)
    #expect(unknown.appearance == .system)
    #expect(unknown.denylist == ["x"])
}
