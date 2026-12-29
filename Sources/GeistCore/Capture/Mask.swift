import Foundation

public enum Mask {
    struct Rule {
        let name: String
        let re: NSRegularExpression
    }
    private static let secretNames = "password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|client[_-]?secret"
    static let rules: [Rule] = [
        ("aws-key", #"\bAKIA[0-9A-Z]{16}\b"#),
        ("gh-token", #"\bgh[pousr]_[A-Za-z0-9]{30,}\b"#),
        ("github-pat", #"\bgithub_pat_[A-Za-z0-9_]{40,}\b"#),
        ("slack-token", #"\bxox[abprs]-[A-Za-z0-9-]{10,}\b"#),
        ("openai-key", #"\bsk-[A-Za-z0-9_-]{20,}\b"#),
        ("anthropic-key", #"\bsk-ant-[A-Za-z0-9_-]{20,}\b"#),
        ("google-key", #"\bAIza[0-9A-Za-z_-]{35}\b"#),
        ("jwt", #"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#),
        ("bearer", #"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]{16,}"#),
        ("private-key", #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#),
        (
            "kv-secret",
            #"(?i)\b(?:\#(secretNames))\b\s*[:=]\s*["']?(?!(?:\#(secretNames))\b\s*[:=])[^\s"',;]{6,}"#
        ),
        ("card", #"\b\d+(?:[ -]\d+)*\b"#),
        ("iban", #"\b[A-Z]{2}\d{2}(?:\s?[A-Z0-9]{4}){3,7}\b"#),
        ("ssn", #"\b\d{3}-\d{2}-\d{4}\b"#),
    ].map { Rule(name: $0.0, re: NSRegularExpression.compiled($0.1)) }

    public static func apply(_ s: String) -> (String, Int) {
        var out = s
        var n = 0
        for r in rules {
            let ns = out as NSString
            let matches = r.re.matches(in: out, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let buf = NSMutableString(string: out)
            for m in matches.reversed() {
                guard let masked = replacement(for: ns.substring(with: m.range), rule: r.name) else { continue }
                buf.replaceCharacters(in: m.range, with: masked)
                n += 1
            }
            out = buf as String
        }
        return (out, n)
    }

    private static func replacement(for found: String, rule: String) -> String? {
        switch rule {
        case "card": return maskCards(in: found)
        case "kv-secret": return found.firstIndex { $0 == ":" || $0 == "=" }.map { found[..<$0] + "=[masked]" }
        default: return "[masked:\(rule)]"
        }
    }

    private static func maskCards(in run: String) -> String? {
        var rest = run[...]
        var out = ""
        var found = false
        while !rest.isEmpty {
            if let end = cardEnd(in: rest) {
                out += "[masked:card]"
                rest = rest[end...]
                found = true
            } else {
                let digits = rest.prefix(while: \.isNumber)
                out += digits
                rest = rest[digits.endIndex...]
            }
            let separator = rest.prefix { !$0.isNumber }
            out += separator
            rest = rest[separator.endIndex...]
        }
        return found ? out : nil
    }

    private static func cardEnd(in text: Substring) -> Substring.Index? {
        var end = text.startIndex
        var count = 0
        var longest: Substring.Index?
        while end < text.endIndex {
            let digits = text[end...].prefix(while: \.isNumber)
            count += digits.count
            end = digits.endIndex
            guard count <= 19 else { break }
            if count >= 13, luhn(String(text[..<end])) { longest = end }
            if end < text.endIndex { end = text.index(after: end) }
        }
        return longest
    }

    static func luhn(_ s: String) -> Bool {
        let digits = s.compactMap { $0.wholeNumberValue }
        guard digits.count >= 13 else { return false }
        var sum = 0
        for (i, d) in digits.reversed().enumerated() {
            if i % 2 == 1 {
                let x = d * 2
                sum += x > 9 ? x - 9 : x
            } else {
                sum += d
            }
        }
        return sum % 10 == 0
    }
}
