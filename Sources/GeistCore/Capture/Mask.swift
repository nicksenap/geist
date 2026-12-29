import Foundation

/// Capture-time masking of secrets. Pattern-based; cannot catch everything.
public enum Mask {
    struct Rule { let name: String; let re: NSRegularExpression }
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
        ("kv-secret", #"(?i)\b(password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|client[_-]?secret)\b\s*[:=]\s*["']?[^\s"',;]{6,}"#),
        ("card", #"\b(?:\d[ -]?){13,19}\b"#),
        ("iban", #"\b[A-Z]{2}\d{2}(?:\s?[A-Z0-9]{4}){3,7}\b"#),
        ("ssn", #"\b\d{3}-\d{2}-\d{4}\b"#),
    ].map { Rule(name: $0.0, re: try! NSRegularExpression(pattern: $0.1)) }

    /// Returns masked text and the number of replacements.
    public static func apply(_ s: String) -> (String, Int) {
        var out = s; var n = 0
        for r in rules {
            let ns = out as NSString
            let matches = r.re.matches(in: out, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            var buf = ns.mutableCopy() as! NSMutableString
            for m in matches.reversed() {
                if r.name == "card", !luhn(ns.substring(with: m.range)) { continue }
                if r.name == "kv-secret" {
                    // keep the key, mask the value
                    let full = ns.substring(with: m.range)
                    if let sep = full.firstIndex(where: { $0 == ":" || $0 == "=" }) {
                        let key = String(full[..<sep]); buf.replaceCharacters(in: m.range, with: key + "=[masked]"); n += 1
                    }
                    continue
                }
                buf.replaceCharacters(in: m.range, with: "[masked:\(r.name)]"); n += 1
            }
            out = buf as String; _ = buf; buf = NSMutableString()
        }
        return (out, n)
    }

    static func luhn(_ s: String) -> Bool {
        let digits = s.compactMap { $0.wholeNumberValue }
        guard digits.count >= 13 else { return false }
        var sum = 0
        for (i, d) in digits.reversed().enumerated() {
            if i % 2 == 1 { let x = d * 2; sum += x > 9 ? x - 9 : x } else { sum += d }
        }
        return sum % 10 == 0
    }
}
