import Foundation

public enum Extractor {
    public struct Found {
        public var entity: Entity
        public var context: String?
    }

    struct Page {
        let url: String
        let title: String
        let host: String
        let parts: [String]
        let fragment: String?

        init?(url: String, title: String) {
            guard let parsed = URL(string: url), let host = parsed.host?.lowercased() else { return nil }
            self.url = url
            self.title = title
            self.host = host
            parts = parsed.path.split(separator: "/").map(String.init)
            fragment = parsed.fragment
        }

        func entity(_ kind: EntityKind, _ key: String, _ name: String, url canonical: String? = nil) -> Entity {
            Entity(kind: kind, key: key, name: name, url: canonical ?? url)
        }

        func titlePart(before separator: String) -> String? {
            title.components(separatedBy: separator).first
        }
    }

    // MARK: URL → entity

    public static func primaryEntity(url: String, title: String) -> Entity? {
        guard let page = Page(url: url, title: title) else { return nil }
        if let known = siteEntity(page) { return known.entity }
        guard let jira = jiraKey(in: url) ?? jiraKey(in: title) else { return nil }
        return page.entity(.ticket, "jira:\(jira)", prTitle(title) ?? jira)
    }

    private struct Match {
        let entity: Entity?
    }

    private static func siteEntity(_ page: Page) -> Match? {
        switch page.host {
        case "github.com": return Match(entity: github(page))
        case "mail.google.com": return Match(entity: gmail(page))
        case "app.slack.com": return slackClient(page)
        case "linear.app": return linear(page).map { Match(entity: $0) }
        case "docs.google.com": return googleDoc(page).map { Match(entity: $0) }
        case "www.notion.so", "notion.so": return notion(page).map { Match(entity: $0) }
        default: return slackArchive(page).map { Match(entity: $0) }
        }
    }

    static let githubPages: Set<String> = [
        "orgs", "settings", "notifications", "pulls", "issues", "search", "marketplace", "explore", "login", "logout", "sessions",
        "new", "organizations", "account", "apps", "features", "sponsors", "topics", "collections", "trending", "codespaces",
        "copilot", "enterprises", "users", "about", "pricing", "dashboard", "stars", "watching", "discussions", "security",
    ]

    private static func github(_ page: Page) -> Entity? {
        let parts = page.parts
        guard parts.count >= 2, !githubPages.contains(parts[0]) else { return nil }
        let repo = "\(parts[0])/\(parts[1])"
        let base = "https://github.com/\(repo)"
        guard parts.count >= 4, let number = Int(parts[3]), ["pull", "issues"].contains(parts[2]) else {
            return page.entity(.repo, "github:\(repo)", repo, url: base)
        }
        let kind: EntityKind = parts[2] == "pull" ? .pr : .issue
        let reference = "\(repo)#\(number)"
        return page.entity(kind, "github:" + reference, prTitle(page.title) ?? reference, url: "\(base)/\(parts[2])/\(number)")
    }

    private static func gmail(_ page: Page) -> Entity? {
        guard let id = page.fragment?.split(separator: "/").last.map(String.init), id.count >= 16,
            id.allSatisfy({ $0.isLetter || $0.isNumber })
        else { return nil }
        let subject = page.titlePart(before: " - ")?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !subject.isEmpty, !subject.hasPrefix("Inbox") else { return nil }
        return page.entity(.email, "gmail:\(id)", subject)
    }

    private static func slackClient(_ page: Page) -> Match? {
        guard page.parts.count >= 3, page.parts[0] == "client" else { return nil }
        let channel = page.parts[2]
        guard channel.hasPrefix("C") || channel.hasPrefix("D") || channel.hasPrefix("G") else { return Match(entity: nil) }
        let name =
            page.titlePart(before: " - ")?
            .replacingOccurrences(of: " (Channel)", with: "").replacingOccurrences(of: " (DM)", with: "") ?? channel
        guard !["Untitled", "Slack", "", "New Tab"].contains(name), !name.hasPrefix("(") else { return Match(entity: nil) }
        let isDM = page.title.contains("(DM)") || channel.hasPrefix("D")
        let isGroup = isDM && name.contains(",")
        if isDM && !isGroup { return Match(entity: page.entity(.person, "person:\(name.lowercased())", name)) }
        let display = isGroup ? name : "#" + name.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        return Match(entity: page.entity(.channel, "slack:\(channel)", display))
    }

    private static func slackArchive(_ page: Page) -> Entity? {
        let parts = page.parts
        guard page.host.hasSuffix(".slack.com"), parts.count >= 2, parts[0] == "archives" else { return nil }
        let channel = parts[1]
        guard parts.count >= 3, parts[2].hasPrefix("p"), parts[2].dropFirst().allSatisfy(\.isNumber) else {
            return page.entity(.channel, "slack:\(channel)", "#" + channel)
        }
        let root = URLComponents(string: page.url)?.queryItems?.first { $0.name == "thread_ts" }?.value?
            .replacingOccurrences(of: ".", with: "")
        let ts = root ?? String(parts[2].dropFirst())
        let permalink = "https://\(page.host)/archives/\(channel)/p\(ts)"
        return page.entity(.thread, "slack:\(channel)/\(ts)", "Slack thread " + ts, url: permalink)
    }

    private static func linear(_ page: Page) -> Entity? {
        guard page.parts.count >= 3, page.parts[1] == "issue" else { return nil }
        return page.entity(.ticket, "linear:\(page.parts[2])", prTitle(page.title) ?? page.parts[2])
    }

    private static func googleDoc(_ page: Page) -> Entity? {
        guard page.parts.count >= 3, ["document", "spreadsheets", "presentation"].contains(page.parts[0]) else { return nil }
        return page.entity(.doc, "gdoc:\(page.parts[2])", page.titlePart(before: " - ") ?? page.parts[2])
    }

    private static func notion(_ page: Page) -> Entity? {
        guard let last = page.parts.last, let id = last.split(separator: "-").last, id.count == 32 else { return nil }
        return page.entity(.doc, "notion:\(id)", page.titlePart(before: " | ") ?? last)
    }

    static func prTitle(_ title: String) -> String? {
        var short = Segmenter.cleanTitle(title)
        for separator in [" by ", " · ", " - "] {
            if let range = short.range(of: separator) { short = String(short[..<range.lowerBound]) }
        }
        short = short.trimmingCharacters(in: .whitespaces)
        return short.count < 4 ? nil : short
    }

    static let jiraRe = NSRegularExpression.compiled(#"\b([A-Z][A-Z0-9]{1,9}-\d{1,6})\b(?!\.\d)"#)
    static let notTickets: Set<String> = [
        "UTF", "SHA", "ISO", "AES", "GPT", "RFC", "MD", "CVE", "COVID", "HTTP", "TLS", "SSL", "RSA", "X", "B", "A", "E", "C", "S", "T", "M",
        "GPL", "LGPL", "AGPL", "GLM", "LLAMA", "QWEN", "CLAUDE", "GEMINI", "MISTRAL", "DEEPSEEK", "PHI", "GEMMA", "YI", "GROK", "O", "SD",
        "DALL", "OPUS", "SONNET", "HAIKU", "MACOS", "IOS", "WWDC", "ARM", "X86", "USB", "PCIE", "DDR", "WIFI", "IPV", "VPN", "CPU", "GPU",
        "ECMA", "IEEE", "ANSI", "EN", "DIN", "ERR", "EXIT", "STEP", "PART", "PAGE", "ROUND", "DAY", "WEEK", "Q", "H", "FY", "V",
    ]

    static func jiraKey(in text: String) -> String? {
        guard let match = jiraRe.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let range = Range(match.range(at: 1), in: text)
        else { return nil }
        let key = String(text[range])
        let prefix = String(key.prefix { $0 != "-" })
        return notTickets.contains(prefix) || prefix.count < 2 ? nil : key
    }

    // MARK: text → entities (conservative)

    static let ghRefRe = NSRegularExpression.compiled(#"\b([a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+)#(\d+)\b"#)
    static let prUrlRe = NSRegularExpression.compiled(#"https://github\.com/[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+/(?:pull|issues)/\d+"#)
    static let linkHosts = [
        #"[a-z0-9-]+\.slack\.com/archives/"#, #"(?:www\.)?notion\.so/"#, #"linear\.app/[^/\s]+/issue/"#,
        #"docs\.google\.com/(?:document|spreadsheets|presentation)/d/"#, #"mail\.google\.com/mail/"#,
    ]
    static let linkRe = NSRegularExpression.compiled("https://(?:" + linkHosts.joined(separator: "|") + #")[^\s<>"'`)\]\\]+"#)
    static let slackMentionRe = NSRegularExpression.compiled(#"(?m)^([A-Z][a-z]+(?: [A-Z][a-z]+)?)\n\d{1,2}:\d{2}(?: [AP]M)?$"#)

    private struct Scan {
        let text: NSString
        let range: NSRange
        var found: [Found] = []
        var seen = Set<String>()

        init(_ text: String) {
            self.text = text as NSString
            range = NSRange(location: 0, length: min(self.text.length, 20_000))
        }

        func matches(_ pattern: NSRegularExpression) -> [NSTextCheckingResult] {
            pattern.matches(in: text as String, range: range)
        }

        mutating func add(_ entity: Entity, at match: NSRange, after: Int = 80) {
            guard seen.insert(entity.key).inserted else { return }
            found.append(Found(entity: entity, context: snippet(text, match, after: after)))
        }
    }

    public static func entities(inText text: String, bundleID: String) -> [Found] {
        var scan = Scan(text)
        addLinks(&scan)
        addReferences(&scan)
        addTickets(&scan)
        if bundleID.contains("slack") || text.contains("(Channel)") { addSlackSenders(&scan) }
        return scan.found
    }

    private static func addLinks(_ scan: inout Scan) {
        for match in scan.matches(prUrlRe) {
            if let entity = primaryEntity(url: scan.text.substring(with: match.range), title: "") { scan.add(entity, at: match.range) }
        }
        for match in scan.matches(linkRe) {
            let url = scan.text.substring(with: match.range).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:"))
            guard var entity = primaryEntity(url: url, title: "") else { continue }
            if entity.name.isEmpty { entity.name = linkName(url, kind: entity.kind) }
            scan.add(entity, at: match.range)
        }
    }

    private static func addReferences(_ scan: inout Scan) {
        for match in scan.matches(ghRefRe) {
            let repo = scan.text.substring(with: match.range(at: 1))
            let number = scan.text.substring(with: match.range(at: 2))
            guard repo.contains("-") || repo.contains("_") || (repo.split(separator: "/").last?.count ?? 0) > 3 else { continue }
            let entity = Entity(
                kind: .pr, key: "github:\(repo)#\(number)", name: "\(repo)#\(number)", url: "https://github.com/\(repo)/pull/\(number)")
            scan.add(entity, at: match.range)
        }
    }

    private static func addTickets(_ scan: inout Scan) {
        for match in scan.matches(jiraRe) {
            let key = scan.text.substring(with: match.range(at: 1))
            if jiraKey(in: key) != nil { scan.add(Entity(kind: .ticket, key: "jira:\(key)", name: key), at: match.range) }
        }
    }

    private static func addSlackSenders(_ scan: inout Scan) {
        for match in scan.matches(slackMentionRe) {
            let name = scan.text.substring(with: match.range(at: 1))
            guard name.split(separator: " ").count == 2 else { continue }
            scan.add(Entity(kind: .person, key: "person:\(name.lowercased())", name: name), at: match.range, after: 160)
        }
    }

    static func linkName(_ url: String, kind: EntityKind) -> String {
        let parsed = URL(string: url)
        if kind == .doc, parsed?.host == "docs.google.com" { return "Google " + (parsed?.pathComponents.dropFirst().first ?? "doc") }
        let last = parsed?.pathComponents.last ?? ""
        let words = last.components(separatedBy: "-")
            .filter { part in !(part.count == 32 && part.allSatisfy { $0.isHexDigit }) }
            .joined(separator: " ")
        if words.count >= 3, words.contains(where: { $0.isLowercase }), words.contains(" ") || words.count < 20 { return words }
        return (parsed?.host ?? kind.rawValue) + " " + kind.rawValue
    }

    static func snippet(_ text: NSString, _ match: NSRange, after: Int = 80) -> String {
        let start = max(0, match.location - 60)
        let end = min(text.length, match.location + match.length + after)
        return text.substring(with: NSRange(location: start, length: end - start)).replacingOccurrences(of: "\n", with: " ")
    }
}
