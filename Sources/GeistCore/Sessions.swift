import Foundation
import SQLite3

/// One pi agent session file, as geist remembers it.
public struct AgentSession: Codable, Sendable, Equatable {
    public var id: Int64?
    public var sid: String            // pi's session id; the graph key is "pi:<sid>"
    public var path: String
    public var cwd: String
    public var start: Date
    public var end: Date
    public var title: String          // first line of the first user message
    public var turns: Int             // user messages
    public var key: String { "pi:" + sid }
    /// "<folder> · <first line>": the first line alone is often "read this handoff file".
    public var label: String {
        let folder = (cwd as NSString).lastPathComponent
        return folder.isEmpty || folder == "/" ? title : folder + " · " + title
    }
}

/// Reads pi session files (`<sessionsDir>/<cwd>/<timestamp>_<id>.jsonl`) and records which entities each one touched.
/// Only what the user and the agent wrote counts (user text, assistant text, tool-call arguments): tool output is
/// skipped, so a session that listed forty PRs is not linked to all forty.
public enum PiSessions {
    public struct Parsed {
        public var session: AgentSession
        public var found: [(entity: Entity, context: String?, ts: Date)]
    }

    static let fileWritingTools: Set<String> = ["write", "edit"]
    static let parserVersion = "2"

    static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()

    /// Parse one session file. Nil when it has no header or no user message.
    public static func parse(path: String) -> Parsed? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        var sid = "", cwd = "", title = "", turns = 0
        var start: Date?, end: Date?
        var found: [(Entity, String?, Date)] = []; var seen = Set<String>()
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let type = o["type"] as? String else { continue }
            let ts = (o["timestamp"] as? String).flatMap(iso.date(from:))
            if type == "session" {
                sid = o["id"] as? String ?? ""; cwd = o["cwd"] as? String ?? ""; start = ts
                continue
            }
            guard type == "message", let m = o["message"] as? [String: Any], let role = m["role"] as? String, role == "user" || role == "assistant" else { continue }
            var text = ""
            if let s = m["content"] as? String { text = s }
            for b in m["content"] as? [[String: Any]] ?? [] {
                switch b["type"] as? String {
                case "text": text += (b["text"] as? String ?? "") + "\n"
                case "toolCall" where !fileWritingTools.contains(b["name"] as? String ?? ""):
                    if let a = b["arguments"], let d = try? JSONSerialization.data(withJSONObject: a, options: [.withoutEscapingSlashes]) { text += String(decoding: d, as: UTF8.self) + "\n" }
                default: break
                }
            }
            if let ts { end = ts }
            if role == "user" {
                turns += 1
                if title.isEmpty { title = text.split(separator: "\n").first.map { String($0.trimmingCharacters(in: .whitespaces).prefix(120)) } ?? "" }
            }
            // links and explicit references only: a bare `ABC-123` in code-heavy text is rarely a ticket
            for f in Extractor.entities(inText: text, bundleID: "") where f.entity.url != nil && !seen.contains(f.entity.key) {
                seen.insert(f.entity.key); found.append((f.entity, f.context, ts ?? start ?? Date()))
            }
        }
        guard !sid.isEmpty, turns > 0, let start else { return nil }
        let s = AgentSession(sid: sid, path: path, cwd: cwd, start: start, end: end ?? start, title: title.isEmpty ? "(untitled session)" : title, turns: turns)
        return Parsed(session: s, found: found)
    }

    /// Session files directly under each per-directory folder (subagent transcripts live deeper and are skipped).
    public static func files(in dir: String) -> [String] {
        let root = (dir as NSString).expandingTildeInPath
        let fm = FileManager.default
        var out: [String] = []
        for sub in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            let d = root + "/" + sub
            for f in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where f.hasSuffix(".jsonl") { out.append(d + "/" + f) }
        }
        return out.sorted()
    }

    /// The GitHub repos checked out at `cwd` or one level below it (a Grove workspace holds one worktree per repo).
    static func repos(at cwd: String) -> [Entity] {
        let fm = FileManager.default
        var dirs = [cwd]
        if !fm.fileExists(atPath: cwd + "/.git") {
            dirs = ((try? fm.contentsOfDirectory(atPath: cwd)) ?? []).map { cwd + "/" + $0 }.filter { fm.fileExists(atPath: $0 + "/.git") }
            if dirs.count > 6 { return [] }
        }
        var out: [Entity] = []
        for d in dirs {
            let p = Process(); let pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["-C", d, "remote", "get-url", "origin"]
            p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { continue }
            let remote = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            p.waitUntilExit()
            if let e = repo(fromRemote: remote) { out.append(e) }
        }
        return out
    }

    /// `git@github.com:acme/widget.git` or `https://github.com/acme/widget(.git)` → the repo entity.
    static func repo(fromRemote remote: String) -> Entity? {
        guard let r = remote.range(of: "github.com") else { return nil }
        var path = String(remote[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: ":/"))
        if path.hasSuffix(".git") { path.removeLast(4) }
        let parts = path.split(separator: "/")
        guard parts.count == 2 else { return nil }
        return Entity(kind: .repo, key: "github:\(path)", name: path, url: "https://github.com/\(path)")
    }

    /// Ingest every session file that is new or has changed since the last pass.
    @discardableResult
    public static func ingest(store: Store, config: Config) throws -> (sessions: Int, mentions: Int) {
        guard !config.piSessionsDir.isEmpty else { return (0, 0) }
        if try store.state("sessions.parser") != parserVersion {
            try store.forgetSessionMentions()
            try store.setState("sessions.parser", parserVersion)
        }
        let known = try store.sessionStamps()
        var sessions = 0, mentions = 0
        var repoCache: [String: [Entity]] = [:]
        for path in files(in: config.piSessionsDir) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970, let size = attrs[.size] as? Int64 else { continue }
            if let k = known[path], k.size == size, abs(k.mtime - mtime) < 0.001 { continue }
            guard let p = parse(path: path) else { try store.stampSession(path: path, mtime: mtime, size: size); continue }
            let ref = try store.upsert(p.session, mtime: mtime, size: size)
            try store.forgetMentions(ofSession: ref)
            sessions += 1
            var found = p.found
            if repoCache[p.session.cwd] == nil { repoCache[p.session.cwd] = repos(at: p.session.cwd) }
            found += repoCache[p.session.cwd]!.map { ($0, "working directory " + p.session.cwd, p.session.start) }
            for f in found {
                var e = f.entity; e.firstSeen = f.ts; e.lastSeen = f.ts
                let id = try store.upsert(e)
                if try store.mention(Mention(entityID: id, kind: .session, refID: ref, ts: f.ts, context: f.context)) { mentions += 1 }
            }
        }
        if sessions > 0 { try store.recountMentions() }
        if sessions > 0 { Log.info("pi sessions: \(sessions) read, +\(mentions) mentions", "sessions") }
        return (sessions, mentions)
    }
}

extension Store {
    func migrateSessions() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS sessions(
          id INTEGER PRIMARY KEY, sid TEXT, path TEXT NOT NULL UNIQUE, cwd TEXT, start REAL, end REAL, title TEXT, turns INTEGER,
          mtime REAL, size INTEGER);
        CREATE INDEX IF NOT EXISTS sessions_end ON sessions(end);
        """)
    }

    /// File stamps of everything already read, by path.
    func sessionStamps() throws -> [String: (mtime: Double, size: Int64)] {
        try q.sync {
            var out: [String: (mtime: Double, size: Int64)] = [:]
            for r in try rows("SELECT path, mtime, size FROM sessions", [], map: { (text($0, 0), sqlite3_column_double($0, 1), sqlite3_column_int64($0, 2)) }) { out[r.0] = (r.1, r.2) }
            return out
        }
    }

    /// Remember a file that holds no session (no header or no user turn) so it is not re-read until it changes.
    func stampSession(path: String, mtime: Double, size: Int64) throws {
        try q.sync {
            try run("INSERT INTO sessions(path,mtime,size) VALUES(?,?,?) ON CONFLICT(path) DO UPDATE SET mtime=excluded.mtime, size=excluded.size", [path, mtime, size])
        }
    }

    @discardableResult
    func upsert(_ s: AgentSession, mtime: Double, size: Int64) throws -> Int64 {
        try q.sync {
            try run("""
            INSERT INTO sessions(sid,path,cwd,start,end,title,turns,mtime,size) VALUES(?,?,?,?,?,?,?,?,?)
            ON CONFLICT(path) DO UPDATE SET sid=excluded.sid, cwd=excluded.cwd, start=excluded.start, end=excluded.end,
              title=excluded.title, turns=excluded.turns, mtime=excluded.mtime, size=excluded.size
            """, [s.sid, s.path, s.cwd, s.start.timeIntervalSince1970, s.end.timeIntervalSince1970, s.title, s.turns, mtime, size])
            return try rows("SELECT id FROM sessions WHERE path=?", [s.path]) { sqlite3_column_int64($0, 0) }.first ?? 0
        }
    }

    func forgetSessionMentions() throws {
        try q.sync {
            try run("DELETE FROM mentions WHERE kind='session'", [])
            try run("UPDATE sessions SET mtime=0", [])
        }
    }

    func forgetMentions(ofSession ref: Int64) throws {
        try q.sync { try run("DELETE FROM mentions WHERE kind='session' AND ref_id=?", [ref]) }
    }

    func recountMentions() throws {
        try q.sync {
            try run("UPDATE entities SET mention_count=(SELECT count(*) FROM mentions m WHERE m.entity_id=entities.id)", [])
            try run("DELETE FROM entities WHERE mention_count=0 AND key NOT IN (SELECT key FROM marks)", [])
        }
    }

    static let sessionCols = "id,sid,path,cwd,start,end,title,turns"
    func sessionRow(_ st: OpaquePointer) -> AgentSession {
        var s = AgentSession(sid: text(st, 1), path: text(st, 2), cwd: text(st, 3), start: Date(timeIntervalSince1970: sqlite3_column_double(st, 4)),
                             end: Date(timeIntervalSince1970: sqlite3_column_double(st, 5)), title: text(st, 6), turns: Int(sqlite3_column_int64(st, 7)))
        s.id = sqlite3_column_int64(st, 0); return s
    }

    /// Sessions active at or after `since`, newest first.
    public func sessions(since: Date = .distantPast, limit: Int = 5000) throws -> [AgentSession] {
        try q.sync {
            try rows("SELECT \(Store.sessionCols) FROM sessions WHERE sid IS NOT NULL AND end>=? ORDER BY end DESC LIMIT ?", [since.timeIntervalSince1970, limit], map: sessionRow)
        }
    }

    public func session(sid: String) throws -> AgentSession? {
        try q.sync { try rows("SELECT \(Store.sessionCols) FROM sessions WHERE sid=? ORDER BY end DESC LIMIT 1", [sid], map: sessionRow).first }
    }
}
