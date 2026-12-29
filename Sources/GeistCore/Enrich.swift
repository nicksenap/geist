import Foundation
import SQLite3
import os

public enum Enricher {
    public struct GitHubItem: Equatable, Sendable {
        public var title: String
        public var isPR: Bool
        public var state: String
    }

    static let ghPath: String? = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].first {
        FileManager.default.isExecutableFile(atPath: $0)
    }

    static func reference(_ key: String) -> (repo: String, number: Int)? {
        guard key.hasPrefix("github:"), let hash = key.lastIndex(of: "#"), let n = Int(key[key.index(after: hash)...]) else { return nil }
        return (String(key[key.index(key.startIndex, offsetBy: 7)..<hash]), n)
    }

    static func item(fromIssueJSON data: Data) -> GitHubItem? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let title = o["title"] as? String,
            let state = o["state"] as? String
        else { return nil }
        let pr = o["pull_request"] as? [String: Any]
        let merged = pr?["merged_at"] is String
        return GitHubItem(title: title, isPR: pr != nil, state: merged ? "merged" : state)
    }

    public enum Lookup: Equatable, Sendable {
        case found(GitHubItem)
        case missing
        case failed
    }

    static func gh(_ args: [String], token: String? = nil) -> (out: Data, err: String, status: Int32)? {
        guard let gh = ghPath else { return nil }
        let p = Process()
        let out = Pipe()
        let err = Pipe()
        p.executableURL = URL(fileURLWithPath: gh)
        p.arguments = args
        p.standardOutput = out
        p.standardError = err
        if let token { p.environment = ProcessInfo.processInfo.environment.merging(["GH_TOKEN": token]) { _, new in new } }
        guard (try? p.run()) != nil else { return nil }
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (o, String(utf8: e), p.terminationStatus)
    }

    static func tokens() -> [String] {
        guard let r = gh(["auth", "status", "--json", "hosts"]),
            let o = try? JSONSerialization.jsonObject(with: r.out) as? [String: Any], let hosts = o["hosts"] as? [String: [[String: Any]]]
        else { return [] }
        let accounts = (hosts["github.com"] ?? []).sorted { ($0["active"] as? Bool ?? false) && !($1["active"] as? Bool ?? false) }
        return accounts.compactMap { $0["login"] as? String }.compactMap { login in
            gh(["auth", "token", "--user", login]).flatMap {
                $0.status == 0 ? String(utf8: $0.out).trimmingCharacters(in: .whitespacesAndNewlines) : nil
            }
        }.filter { !$0.isEmpty }
    }

    static func fetch(repo: String, number: Int, tokens: [String]) -> Lookup {
        var notFound = 0
        for token in tokens {
            guard let r = gh(["api", "repos/\(repo)/issues/\(number)"], token: token) else { return .failed }
            if r.status == 0, let item = item(fromIssueJSON: r.out) { return .found(item) }
            if r.err.contains("HTTP 404") || r.err.contains("HTTP 410") { notFound += 1 }
        }
        return !tokens.isEmpty && notFound == tokens.count ? .missing : .failed
    }

    @discardableResult
    public static func github(
        store: Store, limit: Int = 40, staleAfter: TimeInterval = 6 * 3600,
        fetch: (@Sendable (String, Int) -> Lookup)? = nil
    ) throws -> Int {
        let todo = try store.entitiesToEnrich(limit: limit, before: Date().addingTimeInterval(-staleAfter))
        guard !todo.isEmpty else { return 0 }
        let tokens = fetch == nil ? tokens() : []
        if fetch == nil, tokens.isEmpty { return 0 }
        let results = OSAllocatedUnfairLock(initialState: [Lookup](repeating: .failed, count: todo.count))
        DispatchQueue.concurrentPerform(iterations: todo.count) { i in
            guard let r = reference(todo[i].key) else { return }
            let found = fetch?(r.repo, r.number) ?? Enricher.fetch(repo: r.repo, number: r.number, tokens: tokens)
            results.withLock { $0[i] = found }
        }
        var n = 0
        for (e, r) in zip(todo, results.withLock { $0 }) {
            try store.setEnrichment(key: e.key, r)
            if case .found = r { n += 1 }
        }
        Log.info("github: \(n)/\(todo.count) found", "enrich")
        return n
    }
}

extension Store {
    func migrateEnrichment() throws {
        let cols = try rows("PRAGMA table_info(entities)", []) { text($0, 1) }
        if !cols.contains("state") { try exec("ALTER TABLE entities ADD COLUMN state TEXT") }
        if !cols.contains("enriched_at") { try exec("ALTER TABLE entities ADD COLUMN enriched_at REAL") }
    }

    func entitiesToEnrich(limit: Int, before: Date) throws -> [Entity] {
        try sync {
            try rows(
                """
                SELECT id,kind,key,name,url,first_seen,last_seen,mention_count FROM entities
                WHERE kind IN ('pr','issue') AND key LIKE 'github:%#%'
                  AND (enriched_at IS NULL OR (enriched_at<? AND COALESCE(state,'') NOT IN ('merged','closed')))
                ORDER BY enriched_at IS NOT NULL, last_seen DESC LIMIT ?
                """, [before.timeIntervalSince1970, limit], map: entityRow)
        }
    }

    func setEnrichment(key: String, _ result: Enricher.Lookup) throws {
        try sync {
            let now = Date().timeIntervalSince1970
            switch result {
            case .failed: try run("UPDATE entities SET enriched_at=? WHERE key=?", [now, key])
            case .missing: try run("UPDATE entities SET state='missing', enriched_at=? WHERE key=?", [now, key])
            case .found(let item):
                guard let r = Enricher.reference(key) else { return }
                try run(
                    "UPDATE entities SET name=?, kind=?, state=?, url=?, enriched_at=? WHERE key=?",
                    [
                        item.title, (item.isPR ? EntityKind.pr : .issue).rawValue, item.state,
                        "https://github.com/\(r.repo)/\(item.isPR ? "pull" : "issues")/\(r.number)", now, key,
                    ])
            }
        }
    }

    public func pendingLookups() throws -> Int {
        try sync {
            try scalarInt("SELECT count(*) FROM entities WHERE kind IN ('pr','issue') AND key LIKE 'github:%#%' AND enriched_at IS NULL")
        }
    }

    func statesLocked() throws -> [String: String] {
        var out: [String: String] = [:]
        for r in try rows("SELECT key,state FROM entities WHERE state IS NOT NULL", [], map: { (text($0, 0), text($0, 1)) }) {
            out[r.0] = r.1
        }
        return out
    }
}
