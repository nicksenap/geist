import Foundation

extension Config {
    @discardableResult
    public static func update(_ change: (inout Config) -> Void) throws -> Config {
        _ = try read()
        return try update(at: configPath, change)
    }

    static func update(at path: URL, _ change: (inout Config) -> Void) throws -> Config {
        let file = path.resolvingSymlinksInPath()
        let text = try String(contentsOf: file, encoding: .utf8)
        let old = try parse(text)
        var new = old
        change(&new)
        guard new != old else { return old }
        let edited = edit(text, from: old, to: new)
        guard (try? parse(edited)) == new else {
            throw ConfigError(description: "this change cannot be made without rewriting config.toml; edit the file instead")
        }
        try Data(edited.utf8).write(to: file, options: .atomic)
        return new
    }

    static func edit(_ text: String, from old: Config, to new: Config) -> String {
        let (before, after, standard) = (old.literals, new.literals, Config().literals)
        var text = text
        for key in CodingKeys.allCases.map(\.rawValue) {
            guard let value = after[key], value != before[key] else { continue }
            let outline = TOMLOutline(text)
            let line = "\(key) = \(value)"
            if let range = outline.values[key] {
                text.replaceSubrange(range, with: value)
            } else if let range = outline.comments["# \(key) = \(standard[key] ?? "")"] {
                text.replaceSubrange(range, with: line)
            } else {
                let isMidLine =
                    outline.end > text.startIndex && !text[..<outline.end].hasSuffix("\n") && !text[..<outline.end].hasSuffix("\r\n")
                text.insert(contentsOf: (isMidLine ? "\n" : "") + line + "\n", at: outline.end)
            }
        }
        return text
    }

    private var literals: [String: String] {
        let settings = Mirror(reflecting: self).children.compactMap { child in child.label.map { ($0, child.value) } }
        return Dictionary(uniqueKeysWithValues: settings.filter { $0.0 != CodingKeys.rules.rawValue }.map { ($0.0, Self.literal($0.1)) })
    }

    public static func site(_ typed: String) -> String {
        var site = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let scheme = site.range(of: "://") { site.removeSubrange(..<scheme.upperBound) }
        while site.hasSuffix("/") { site.removeLast() }
        return site
    }
}

// MARK: where the top-level settings are in a TOML file

struct TOMLOutline {
    private(set) var values: [String: Range<String.Index>] = [:]
    private(set) var comments: [String: Range<String.Index>] = [:]
    private(set) var end: String.Index

    init(_ text: String) {
        end = text.startIndex
        var start = text.startIndex
        while start < text.endIndex {
            let line = start..<Self.lineEnd(text, start)
            let content = text[line].trimmingCharacters(in: .whitespaces)
            if content.hasPrefix("[") { break }
            guard !content.isEmpty, !content.hasPrefix("#"), let equals = text[line].firstIndex(of: "=") else {
                if comments[content] == nil { comments[content] = line }
                start = Self.nextLine(text, line.upperBound)
                continue
            }
            let value = Self.value(text, from: text.index(after: equals))
            values[text[start..<equals].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))] = value
            start = Self.nextLine(text, value.upperBound)
            end = start
        }
    }

    private static func isNewline(_ character: Character) -> Bool { character == "\n" || character == "\r\n" }

    private static func lineEnd(_ text: String, _ start: String.Index) -> String.Index {
        text[start...].firstIndex(where: isNewline) ?? text.endIndex
    }

    private static func nextLine(_ text: String, _ start: String.Index) -> String.Index {
        let end = lineEnd(text, start)
        return end < text.endIndex ? text.index(after: end) : end
    }

    private static func value(_ text: String, from start: String.Index) -> Range<String.Index> {
        let first = text[start...].firstIndex { $0 != " " && $0 != "\t" } ?? text.endIndex
        var (at, end, depth) = (first, first, 0)
        while at < text.endIndex, depth > 0 || !isNewline(text[at]) {
            let character = text[at]
            if character == "#" {
                at = lineEnd(text, at)
                continue
            }
            at = character == "\"" || character == "'" ? stringEnd(text, at) : text.index(after: at)
            if character == "[" || character == "{" { depth += 1 }
            if character == "]" || character == "}" { depth -= 1 }
            if !character.isWhitespace { end = at }
        }
        return first..<end
    }

    private static func stringEnd(_ text: String, _ start: String.Index) -> String.Index {
        let quote = text[start]
        let triple = String(repeating: quote, count: 3)
        let mark = text[start...].hasPrefix(triple) ? triple : String(quote)
        var at = text.index(start, offsetBy: mark.count)
        while at < text.endIndex {
            if text[at...].hasPrefix(mark) { return text.index(at, offsetBy: mark.count) }
            let isEscape = quote == "\"" && text[at] == "\\"
            at = text.index(at, offsetBy: isEscape ? 2 : 1, limitedBy: text.endIndex) ?? text.endIndex
        }
        return at
    }
}
