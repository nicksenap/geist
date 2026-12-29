import Foundation
import Testing

@testable import GeistCore

private func scratchFolder() throws -> URL {
    let folder = tempDatabase().deletingPathExtension()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

// MARK: config.toml

@Test func missingSettingsKeepTheirDefaults() throws {
    let config = try Config.parse("snapshotIntervalSeconds = 9\npiSessionsDir = ''")
    #expect(config.snapshotIntervalSeconds == 9)
    #expect(config.piSessionsDir.isEmpty)
    #expect(config.denylist == Config().denylist)
    #expect(config.githubLookup)
    #expect(try Config.parse("snapshotIntervalSeconds = 2.5").snapshotIntervalSeconds == 2.5)
}

@Test func rulesAreReadWithoutDoublingBackslashes() throws {
    let config = try Config.parse(
        #"""
        ignore = ['^linear:']
        # tickets
        [[rules]]
        kind = "ticket"
        pattern = '\b(ENG-\d+)\b'
        url = "https://linear.app/acme/issue/$1"
        """#)
    #expect(config.rules == [Rule(kind: "ticket", pattern: #"\b(ENG-\d+)\b"#, url: "https://linear.app/acme/issue/$1")])
    #expect(config.ignore == ["^linear:"])
}

@Test func misspelledAndMisplacedSettingsAreErrors() {
    #expect(throws: (any Error).self) { try Config.parse("denylst = []") }
    #expect(throws: (any Error).self) { try Config.parse("[[rules]]\nkind = 'doc'\npattern = 'x'\nignore = ['y']") }
}

@Test func theFirstFileShowsEveryDefaultAsAComment() throws {
    let toml = Config().toml
    #expect(try Config.parse(toml) == Config())
    #expect(toml.split(separator: "\n").allSatisfy { $0.hasPrefix("#") })
    for key in Config.CodingKeys.allCases { #expect(toml.contains(key.rawValue)) }
    let uncommented = toml.replacingOccurrences(of: #"(?m)^# (?=\w+ = |\[\[)"#, with: "", options: .regularExpression)
    var expected = Config()
    expected.rules = [Rule(kind: "ticket", pattern: #"\b(ENG-\d+)\b"#, url: "https://linear.app/acme/issue/$1")]
    #expect(try Config.parse(uncommented) == expected)
}

@Test func everyChangedSettingSurvivesTheFile() throws {
    var config = Config()
    config.denylist = []
    config.denyTitlePatterns = ["it's", #"a "b" \d"#, "tab\there", "both ' and \" \\", "é 👍"]
    config.maskSecrets = false
    config.snapshotIntervalSeconds = 30
    config.maxNodes = 5
    config.ignore = [#"^a\.b"#]
    config.rules = [Rule(kind: "doc", pattern: #"'\w+'"#), Rule(kind: "ticket", pattern: "x", url: "https://x/$1")]
    #expect(try Config.parse(config.toml) == config)
}

@Test func configLivesInTheXDGFolder() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    #expect(Config.configHome(xdg: nil).path == home + "/.config")
    #expect(Config.configHome(xdg: URL(fileURLWithPath: "/tmp/xdg")).path == "/tmp/xdg")
}

@Test func theOldJSONFileIsConvertedAndSetAside() throws {
    let root = try scratchFolder()
    let old = root.appendingPathComponent("config.json")
    let new = root.appendingPathComponent("xdg/geist/config.toml")
    let state = root.appendingPathComponent("state.json")
    try #"{"denylist":["x"],"appearance":"dark","pausedUntil":63113904000}"#.write(to: old, atomically: true, encoding: .utf8)
    try Config.convert(old, to: new, state: state)
    #expect(try Config.read(from: new).denylist == ["x"])
    let kept = try JSONDecoder().decode(AppState.self, from: Data(contentsOf: state))
    #expect(kept.appearance == .dark)
    #expect(kept.isPaused)
    #expect(!FileManager.default.fileExists(atPath: old.path))
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("config.old.json").path))
}

// MARK: state.json

@Test func pauseStates() {
    var state = AppState()
    #expect(!state.isPaused)
    state.pausedUntil = .distantFuture
    #expect(state.isPaused)
    state.pausedUntil = Date().addingTimeInterval(-1)
    #expect(!state.isPaused)
}

@Test func anUnknownAppearanceDoesNotLoseThePause() throws {
    let state = try JSONDecoder().decode(AppState.self, from: Data(#"{"appearance":"sepia","pausedUntil":63113904000}"#.utf8))
    #expect(state.appearance == .system)
    #expect(state.isPaused)
}
