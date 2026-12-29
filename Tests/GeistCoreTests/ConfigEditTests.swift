import Foundation
import Testing

@testable import GeistCore

private func edited(_ text: String, _ change: (inout Config) -> Void) throws -> String {
    let old = try Config.parse(text)
    var new = old
    change(&new)
    let result = Config.edit(text, from: old, to: new)
    #expect(try Config.parse(result) == new)
    return result
}

@Test func changingASettingLeavesTheRestOfTheFileAlone() throws {
    let text = #"""
        # mine
        denyHosts = [
          "a.com", # not ] this
          'b.com',
        ]  # keep
        "snapshotIntervalSeconds"  =  9 # slow
        ignore = ["""x = "1" ]""", 'y#']

        # tickets
        [[rules]]
        kind = "ticket"
        pattern = '\b(ENG-\d+)\b'
        """#
    let result = try edited(text) {
        $0.denyHosts = ["c.com"]
        $0.snapshotIntervalSeconds = 30
        $0.ignore = []
        $0.maskSecrets = false
    }
    #expect(
        result == #"""
            # mine
            denyHosts = ["c.com"]  # keep
            "snapshotIntervalSeconds"  =  30.0 # slow
            ignore = []
            maskSecrets = false

            # tickets
            [[rules]]
            kind = "ticket"
            pattern = '\b(ENG-\d+)\b'
            """#)
}

@Test func aCommentedDefaultBecomesTheSetting() throws {
    let result = try edited(Config().toml) { $0.browserHistory = false }
    #expect(result == Config().toml.replacingOccurrences(of: "# browserHistory = true", with: "browserHistory = false"))
}

@Test func everySettingCanBeChangedInAnyFile() throws {
    let change = { (config: inout Config) in
        config.snapshotAllowlist = ["a"]
        config.denylist = []
        config.denyTitlePatterns = ["it's \"x\" \\"]
        config.denyHosts = ["h"]
        config.maskSecrets = false
        config.snapshotIntervalSeconds = 7
        config.snapshotEnabled = false
        config.focusLogEnabled = false
        config.maxVisibleTextBytes = 1
        config.maxNodes = 2
        config.retainFocusDays = 3
        config.retainSnapshotDays = 4
        config.piSessionsDir = ""
        config.browserHistory = false
        config.githubLookup = false
        config.ignore = ["^x"]
    }
    for text in ["", "maxNodes = 9", "maxNodes = 9\r\n# note\r\n", "[[rules]]\nkind = 'doc'\npattern = 'x'", Config().toml] {
        let result = try edited(text, change)
        _ = try edited(result) { config in
            let rules = config.rules
            config = Config()
            config.rules = rules
        }
    }
}

@Test func updatingFollowsASymlinkAndRefusesABrokenFile() throws {
    let folder = tempDatabase().deletingPathExtension()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("dotfile.toml")
    let link = folder.appendingPathComponent("config.toml")
    try "maxNodes = 9\n".write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    #expect(try Config.update(at: link) { $0.maxNodes = 10 }.maxNodes == 10)
    #expect(try String(contentsOf: file, encoding: .utf8) == "maxNodes = 10\n")
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == file.path)

    #expect(throws: (any Error).self) { try Config.update(at: link) { $0.rules = [Rule(kind: "doc", pattern: "x")] } }
    try "maxNodes = oops".write(to: file, atomically: true, encoding: .utf8)
    #expect(throws: (any Error).self) { try Config.update(at: link) { $0.maxNodes = 11 } }
    #expect(try String(contentsOf: file, encoding: .utf8) == "maxNodes = oops")
}

@Test func typedSitesAreReducedToWhatIsMatched() {
    #expect(Config.site(" https://Mail.Example.com/ ") == "mail.example.com")
    #expect(Config.site("stripe.com/dashboard") == "stripe.com/dashboard")
    #expect(Config.site("https://").isEmpty)
}
