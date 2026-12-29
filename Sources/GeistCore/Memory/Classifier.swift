import Foundation

public struct Rule: Decodable, Sendable, Equatable {
    public var kind: String
    public var pattern: String
    public var url: String?

    public init(kind: String, pattern: String, url: String? = nil) {
        self.kind = kind
        self.pattern = pattern
        self.url = url
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case kind, pattern, url }

    public init(from decoder: Decoder) throws {
        try AnyKey.rejectUnknown(in: decoder, known: CodingKeys.allCases.map(\.rawValue))
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(String.self, forKey: .kind)
        pattern = try values.decode(String.self, forKey: .pattern)
        url = try values.decodeIfPresent(String.self, forKey: .url)
    }
}

public struct Classifier: Sendable {
    public static let builtIn = Classifier(rules: [], ignore: [])
    public static let kinds: [EntityKind] = [.pr, .issue, .repo, .ticket, .doc, .email, .thread, .channel, .person]
    private static let version = 1

    struct Compiled: Sendable {
        let kind: EntityKind
        let pattern: NSRegularExpression
        let url: String?

        func entity(_ match: NSTextCheckingResult, in text: String) -> Entity? {
            let source = text as NSString
            let group = match.numberOfRanges > 1 ? match.range(at: 1) : match.range
            let id = source.substring(with: group.location == NSNotFound ? match.range : group)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { return nil }
            let link = url.map { pattern.replacementString(for: match, in: text, offset: 0, template: $0) }
            return Entity(kind: kind, key: "\(kind.rawValue):\(kind == .person ? id.lowercased() : id)", name: id, url: link)
        }
    }

    public let problems: [String]
    let rules: [Compiled]
    let fingerprint: String
    private let ignore: [NSRegularExpression]

    public init(rules: [Rule], ignore: [String]) {
        var problems: [String] = []
        func compile(_ pattern: String, _ place: String) -> NSRegularExpression? {
            if let compiled = try? NSRegularExpression(pattern: pattern) { return compiled }
            problems.append("\(place): invalid regular expression \(pattern)")
            return nil
        }
        self.rules = rules.enumerated().compactMap { index, rule in
            let place = "rules[\(index)]"
            guard let kind = Self.kinds.first(where: { $0.rawValue == rule.kind }) else {
                let known = Self.kinds.map(\.rawValue).joined(separator: ", ")
                problems.append("\(place): unknown kind \(rule.kind), use one of \(known)")
                return nil
            }
            return compile(rule.pattern, place).map { Compiled(kind: kind, pattern: $0, url: rule.url) }
        }
        self.ignore = ignore.enumerated().compactMap { compile($0.element, "ignore[\($0.offset)]") }
        self.problems = problems
        let parts = rules.map { [$0.kind, $0.pattern, $0.url ?? ""] } + [ignore]
        fingerprint = "\(Self.version) \(parts)"
    }

    func isIgnored(_ key: String) -> Bool {
        ignore.contains { $0.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)) != nil }
    }

    func firstEntity(in text: String) -> Entity? {
        for rule in rules {
            if let match = rule.pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                let entity = rule.entity(match, in: text)
            {
                return entity
            }
        }
        return nil
    }
}
