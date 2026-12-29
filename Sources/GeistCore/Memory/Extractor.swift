import Foundation

/// Deterministic entity extraction from URLs, window titles and (lightly) text.
public enum Extractor {
    public struct Found { public var entity: Entity; public var context: String? }

    // MARK: URL → entity

    /// The one entity a URL most directly denotes (PR, issue, repo, channel, doc…), if any.
    public static func primaryEntity(url: String, title: String) -> Entity? {
        guard let u = URL(string: url), let host = u.host?.lowercased() else { return nil }
        let parts = u.path.split(separator: "/").map(String.init)
        let now = Date()
        switch host {
        case "github.com":
            guard parts.count >= 2, !githubPages.contains(parts[0]) else { return nil }
            let repo = "\(parts[0])/\(parts[1])"
            if parts.count >= 4, parts[2] == "pull", let n = Int(parts[3]) {
                return Entity(kind: .pr, key: "github:\(repo)#\(n)", name: prTitle(title) ?? "\(repo)#\(n)", url: "https://github.com/\(repo)/pull/\(n)", firstSeen: now, lastSeen: now)
            }
            if parts.count >= 4, parts[2] == "issues", let n = Int(parts[3]) {
                return Entity(kind: .issue, key: "github:\(repo)#\(n)", name: prTitle(title) ?? "\(repo)#\(n)", url: "https://github.com/\(repo)/issues/\(n)", firstSeen: now, lastSeen: now)
            }
            return Entity(kind: .repo, key: "github:\(repo)", name: repo, url: "https://github.com/\(repo)", firstSeen: now, lastSeen: now)
        case "app.slack.com":
            // https://app.slack.com/client/T.../C...  → channel; name from title "general (Channel) - Acme - Slack"
            if parts.count >= 3, parts[0] == "client" {
                let cid = parts[2]
                guard cid.hasPrefix("C") || cid.hasPrefix("D") || cid.hasPrefix("G") else { return nil }   // skip activity-inbox, search, etc.
                let name = title.components(separatedBy: " - ").first.map { $0.replacingOccurrences(of: " (Channel)", with: "").replacingOccurrences(of: " (DM)", with: "") } ?? cid
                guard !["Untitled", "Slack", "", "New Tab"].contains(name), !name.hasPrefix("(") else { return nil }
                let isDM = title.contains("(DM)") || cid.hasPrefix("D")
                let groupDM = isDM && name.contains(",")
                // A 1:1 DM *is* the person: key by name so Slack sender lines and the DM window merge into one entity.
                if isDM && !groupDM { return Entity(kind: .person, key: "person:\(name.lowercased())", name: name, url: url, firstSeen: now, lastSeen: now) }
                return Entity(kind: .channel, key: "slack:\(cid)", name: groupDM ? name : "#" + name.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), url: url, firstSeen: now, lastSeen: now)
            }
        case "mail.google.com":
            // https://mail.google.com/mail/u/0/#inbox/FMfcgz…  → one conversation; name from title "Subject - me@x.com - Gmail"
            if let id = u.fragment?.split(separator: "/").last.map(String.init), id.count >= 16, id.allSatisfy({ $0.isLetter || $0.isNumber }) {
                let subject = title.components(separatedBy: " - ").first?.trimmingCharacters(in: .whitespaces) ?? ""
                guard !subject.isEmpty, !subject.hasPrefix("Inbox") else { return nil }
                return Entity(kind: .email, key: "gmail:\(id)", name: subject, url: url, firstSeen: now, lastSeen: now)
            }
            return nil
        case "linear.app":
            if parts.count >= 3, parts[1] == "issue" { return Entity(kind: .ticket, key: "linear:\(parts[2])", name: prTitle(title) ?? parts[2], url: url, firstSeen: now, lastSeen: now) }
        case "docs.google.com":
            if parts.count >= 3, ["document", "spreadsheets", "presentation"].contains(parts[0]) {
                return Entity(kind: .doc, key: "gdoc:\(parts[2])", name: title.components(separatedBy: " - ").first ?? parts[2], url: url, firstSeen: now, lastSeen: now)
            }
        case "www.notion.so", "notion.so":
            if let last = parts.last, let id = last.split(separator: "-").last, id.count == 32 {
                return Entity(kind: .doc, key: "notion:\(id)", name: title.components(separatedBy: " | ").first ?? String(last), url: url, firstSeen: now, lastSeen: now)
            }
        default:
            // https://acme.slack.com/archives/C123/p1700000000123456?thread_ts=1699999999.000100 → thread (keyed by its root message)
            if host.hasSuffix(".slack.com"), parts.count >= 2, parts[0] == "archives" {
                let cid = parts[1]
                guard parts.count >= 3, parts[2].hasPrefix("p"), parts[2].dropFirst().allSatisfy(\.isNumber) else {
                    return Entity(kind: .channel, key: "slack:\(cid)", name: "#" + cid, url: url, firstSeen: now, lastSeen: now)
                }
                let root = URLComponents(string: url)?.queryItems?.first(where: { $0.name == "thread_ts" })?.value?.replacingOccurrences(of: ".", with: "")
                let ts = root ?? String(parts[2].dropFirst())
                return Entity(kind: .thread, key: "slack:\(cid)/\(ts)", name: "Slack thread " + ts, url: "https://\(host)/archives/\(cid)/p\(ts)", firstSeen: now, lastSeen: now)
            }
        }
        if let jira = jiraKey(in: url) ?? jiraKey(in: title) { return Entity(kind: .ticket, key: "jira:\(jira)", name: prTitle(title) ?? jira, url: url, firstSeen: now, lastSeen: now) }
        return nil
    }

    /// First path components of github.com that are site pages, not owners.
    static let githubPages: Set<String> = ["orgs", "settings", "notifications", "pulls", "issues", "search", "marketplace", "explore", "login", "logout", "sessions",
                                           "new", "organizations", "account", "apps", "features", "sponsors", "topics", "collections", "trending", "codespaces",
                                           "copilot", "enterprises", "users", "about", "pricing", "dashboard", "stars", "watching", "discussions", "security"]

    /// "Fix login timeout by octocat · Pull Request #385 · acme/widget-service" → "Fix login timeout"
    static func prTitle(_ t: String) -> String? {
        var s = Segmenter.cleanTitle(t)
        if let r = s.range(of: " by ") { s = String(s[..<r.lowerBound]) }
        if let r = s.range(of: " · ") { s = String(s[..<r.lowerBound]) }
        if let r = s.range(of: " - ") { s = String(s[..<r.lowerBound]) }
        s = s.trimmingCharacters(in: .whitespaces)
        return s.isEmpty || s.count < 4 ? nil : s
    }

    /// `PROJ-1234`, but not a version (`GLM-5.3`, `Llama-3.1`: a dot-digit follows) and not a bare dash-number inside a word.
    static let jiraRe = try! NSRegularExpression(pattern: #"\b([A-Z][A-Z0-9]{1,9}-\d{1,6})\b(?!\.\d)"#)
    /// Prefixes that look like ticket keys but are standards, hashes or model names. Compared case-insensitively.
    static let notTickets: Set<String> = ["UTF", "SHA", "ISO", "AES", "GPT", "RFC", "MD", "CVE", "COVID", "HTTP", "TLS", "SSL", "RSA", "X", "B", "A", "E", "C", "S", "T", "M",
                                          "GPL", "LGPL", "AGPL", "GLM", "LLAMA", "QWEN", "CLAUDE", "GEMINI", "MISTRAL", "DEEPSEEK", "PHI", "GEMMA", "YI", "GROK", "O", "SD", "DALL", "OPUS", "SONNET", "HAIKU",
                                          "MACOS", "IOS", "WWDC", "ARM", "X86", "USB", "PCIE", "DDR", "WIFI", "IPV", "VPN", "CPU", "GPU", "ECMA", "IEEE", "ANSI", "ISO", "EN", "DIN",
                                          "ERR", "EXIT", "STEP", "PART", "PAGE", "ROUND", "DAY", "WEEK", "Q", "H", "FY", "V"]
    static func jiraKey(in s: String) -> String? {
        guard let m = jiraRe.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else { return nil }
        let k = String(s[r]); let prefix = String(k.split(separator: "-")[0])
        return notTickets.contains(prefix) || prefix.count < 2 ? nil : k
    }

    // MARK: text → entities (conservative)

    static let ghRefRe = try! NSRegularExpression(pattern: #"\b([a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+)#(\d+)\b"#)
    static let prUrlRe = try! NSRegularExpression(pattern: #"https://github\.com/[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+/(?:pull|issues)/\d+"#)
    /// Links that `primaryEntity` can resolve: Slack permalinks, Notion pages, Linear issues, Google Docs, Gmail conversations.
    static let linkRe = try! NSRegularExpression(pattern: #"https://(?:[a-z0-9-]+\.slack\.com/archives/|(?:www\.)?notion\.so/|linear\.app/[^/\s]+/issue/|docs\.google\.com/(?:document|spreadsheets|presentation)/d/|mail\.google\.com/mail/)[^\s<>"'`)\]\\]+"#)
    static let slackMentionRe = try! NSRegularExpression(pattern: #"(?m)^([A-Z][a-z]+(?: [A-Z][a-z]+)?)\n\d{1,2}:\d{2}(?: [AP]M)?$"#)

    /// Entities found in free text: explicit `owner/repo#123`, GitHub PR/issue URLs, other resolvable links, Jira keys, Slack sender lines ("Alex Kim\n10:42 AM").
    public static func entities(inText text: String, bundleID: String) -> [Found] {
        var out: [Found] = []; var seen = Set<String>()
        let ns = text as NSString; let range = NSRange(location: 0, length: min(ns.length, 20_000))
        func add(_ e: Entity, _ ctx: String?) { if !seen.contains(e.key) { seen.insert(e.key); out.append(Found(entity: e, context: ctx)) } }
        for m in prUrlRe.matches(in: text, range: range) {
            let u = ns.substring(with: m.range); if let e = primaryEntity(url: u, title: "") { add(e, snippet(ns, m.range)) }
        }
        for m in linkRe.matches(in: text, range: range) {
            let u = ns.substring(with: m.range).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:"))
            if var e = primaryEntity(url: u, title: "") {
                if e.name.isEmpty { e.name = linkName(u, kind: e.kind) }
                add(e, snippet(ns, m.range))
            }
        }
        for m in ghRefRe.matches(in: text, range: range) {
            let repo = ns.substring(with: m.range(at: 1)), n = ns.substring(with: m.range(at: 2))
            guard repo.contains("-") || repo.contains("_") || repo.split(separator: "/")[1].count > 3 else { continue }   // avoid "a/b#1" noise
            add(Entity(kind: .pr, key: "github:\(repo)#\(n)", name: "\(repo)#\(n)", url: "https://github.com/\(repo)/pull/\(n)"), snippet(ns, m.range))
        }
        for m in jiraRe.matches(in: text, range: range) {
            let k = ns.substring(with: m.range(at: 1)); if jiraKey(in: k) != nil { add(Entity(kind: .ticket, key: "jira:\(k)", name: k), snippet(ns, m.range)) }
        }
        if bundleID.contains("slack") || text.contains("(Channel)") {
            for m in slackMentionRe.matches(in: text, range: range) {
                let name = ns.substring(with: m.range(at: 1))
                guard name.split(separator: " ").count == 2 else { continue }   // first + last only; skips "Today", "Yesterday"
                add(Entity(kind: .person, key: "person:\(name.lowercased())", name: name), snippet(ns, m.range, after: 160))
            }
        }
        return out
    }

    /// A display name for a link seen without a window title: the readable part of its last path component.
    static func linkName(_ url: String, kind: EntityKind) -> String {
        if kind == .doc, URL(string: url)?.host == "docs.google.com" { return "Google " + (URL(string: url)?.pathComponents.dropFirst().first ?? "doc") }
        let last = URL(string: url)?.pathComponents.last ?? ""
        let parts: [String] = last.components(separatedBy: "-").filter { p in !(p.count == 32 && p.allSatisfy { $0.isHexDigit }) }
        let words = parts.joined(separator: " ")
        if words.count >= 3, words.contains(where: { $0.isLowercase }), words.contains(" ") || words.count < 20 { return words }
        return (URL(string: url)?.host ?? kind.rawValue) + " " + kind.rawValue
    }

    static func snippet(_ ns: NSString, _ r: NSRange, after: Int = 80) -> String {
        let s = max(0, r.location - 60), e = min(ns.length, r.location + r.length + after)
        return ns.substring(with: NSRange(location: s, length: e - s)).replacingOccurrences(of: "\n", with: " ")
    }
}
