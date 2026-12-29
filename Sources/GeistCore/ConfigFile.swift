import Foundation
import TOMLDecoder

struct AnyKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }

    static func rejectUnknown(in decoder: Decoder, known: [String]) throws {
        let unknown = try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue).filter { !known.contains($0) }.sorted()
        guard unknown.isEmpty else {
            throw ConfigError(description: "unknown setting \(unknown.joined(separator: ", ")); top-level settings go above [[rules]]")
        }
    }
}

struct ConfigError: Error, CustomStringConvertible {
    let description: String
}

private struct StrictConfig: Decodable {
    let config: Config

    init(from decoder: Decoder) throws {
        try AnyKey.rejectUnknown(in: decoder, known: Config.CodingKeys.allCases.map(\.rawValue))
        config = try Config(from: decoder)
    }
}

// MARK: places

extension Config {
    private static func folder(_ variable: String) -> URL? {
        guard let path = ProcessInfo.processInfo.environment[variable], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    private static var home: URL? { folder("GEIST_HOME") }
    public static var dir: URL {
        created(home ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Geist"))
    }
    public static var configDir: URL { home ?? configHome(xdg: folder("XDG_CONFIG_HOME")).appendingPathComponent("geist") }
    public static var dbPath: URL { dir.appendingPathComponent("geist.db") }
    public static var configPath: URL { configDir.appendingPathComponent("config.toml") }

    static func configHome(xdg: URL?) -> URL {
        xdg ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true)
    }

    @discardableResult
    private static func created(_ folder: URL) -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

// MARK: reading and creating

extension Config {
    public static func read() throws -> Config {
        if !FileManager.default.fileExists(atPath: configPath.path) {
            let old = dir.appendingPathComponent("config.json")
            if FileManager.default.fileExists(atPath: old.path) {
                try convert(old, to: configPath, state: AppState.path)
            } else {
                try Config().create(at: configPath)
            }
        }
        return try read(from: configPath)
    }

    static func read(from path: URL) throws -> Config { try parse(String(contentsOf: path, encoding: .utf8)) }

    static func parse(_ toml: String) throws -> Config { try TOMLDecoder().decode(StrictConfig.self, from: toml).config }

    public static func load() -> Config {
        do { return try read() } catch {
            Log.error("config.toml unreadable, using defaults: \(error)", "config")
            return Config()
        }
    }

    static func convert(_ old: URL, to new: URL, state: URL) throws {
        let data = try Data(contentsOf: old)
        let config = try JSONDecoder().decode(Config.self, from: data)
        try JSONDecoder().decode(AppState.self, from: data).save(to: state)
        try config.create(at: new)
        try FileManager.default.moveItem(at: old, to: old.deletingPathExtension().appendingPathExtension("old.json"))
        Log.info("converted \(old.path) to \(new.path)", "config")
    }

    private func create(at path: URL) throws {
        Config.created(path.deletingLastPathComponent())
        try Data(toml.utf8).write(to: path, options: .atomic)
    }
}

// MARK: the file written on first start

extension Config {
    var toml: String {
        let standard = Config()
        func setting<Value: Equatable>(_ key: CodingKeys, _ value: KeyPath<Config, Value>, _ about: String) -> String {
            let line = "\(key.rawValue) = \(Self.literal(self[keyPath: value]))"
            return "# \(about)\n" + (self[keyPath: value] == standard[keyPath: value] ? "# " : "") + line + "\n"
        }
        let settings = [
            setting(.denylist, \.denylist, "Apps never captured, by bundle id"),
            setting(.denyTitlePatterns, \.denyTitlePatterns, "Windows never captured, by words in the title"),
            setting(.denyHosts, \.denyHosts, "Sites never captured"),
            setting(.snapshotAllowlist, \.snapshotAllowlist, "Only take screen text from these apps (empty: every app)"),
            setting(.maskSecrets, \.maskSecrets, "Mask passwords, keys and card numbers in screen text"),
            setting(.focusLogEnabled, \.focusLogEnabled, "Record which window is in front"),
            setting(.snapshotEnabled, \.snapshotEnabled, "Record screen text"),
            setting(.snapshotIntervalSeconds, \.snapshotIntervalSeconds, "Seconds between looks at the screen"),
            setting(.maxVisibleTextBytes, \.maxVisibleTextBytes, "Longest screen text kept"),
            setting(.maxNodes, \.maxNodes, "Most interface elements read per window"),
            setting(.retainFocusDays, \.retainFocusDays, "Days to keep window history (0: forever)"),
            setting(.retainSnapshotDays, \.retainSnapshotDays, "Days to keep screen text (0: forever)"),
            setting(.piSessionsDir, \.piSessionsDir, "Where pi keeps its sessions (empty: do not read them)"),
            setting(.browserHistory, \.browserHistory, "Read browser history"),
            setting(.githubLookup, \.githubLookup, "Look up titles and states with gh"),
            setting(.ignore, \.ignore, "Regular expressions for node ids to leave out, such as '^github:acme/sandbox'"),
        ]
        return "# Geist settings. Lines starting with # show the defaults.\n\n" + settings.joined(separator: "\n") + "\n" + Self.rulesHelp
            + rules.map(Self.table).joined()
    }

    private static let rulesHelp = #"""
        # What counts as a ticket, doc and so on. Keep these at the end of the file.
        # [[rules]]
        # kind = "ticket"
        # pattern = '\b(ENG-\d+)\b'
        # url = "https://linear.app/acme/issue/$1"

        """#

    private static func table(_ rule: Rule) -> String {
        let url = rule.url.map { "url = \(literal($0))\n" } ?? ""
        return "\n[[rules]]\nkind = \(literal(rule.kind))\npattern = \(literal(rule.pattern))\n" + url
    }

    private static func literal(_ value: Any) -> String {
        switch value {
        case let list as [String]: return "[" + list.map { literal($0) }.joined(separator: ", ") + "]"
        case let text as String: return quoted(text)
        default: return "\(value)"
        }
    }

    private static func quoted(_ text: String) -> String {
        let isControl = { (scalar: Unicode.Scalar) in scalar.value < 0x20 || scalar.value == 0x7F }
        guard text.contains("'") || text.unicodeScalars.contains(where: isControl) else {
            return text.contains("\\") || text.contains("\"") ? "'\(text)'" : "\"\(text)\""
        }
        let escaped = text.unicodeScalars.map { scalar -> String in
            if isControl(scalar) { return String(format: "\\u%04X", scalar.value) }
            return scalar == "\\" || scalar == "\"" ? "\\\(scalar)" : String(scalar)
        }
        return "\"" + escaped.joined() + "\""
    }
}
