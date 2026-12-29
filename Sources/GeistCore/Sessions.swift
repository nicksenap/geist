import Foundation
import SQLite3

public struct AgentSession: Codable, Sendable, Equatable {
    public var id: Int64?
    public var sid: String
    public var path: String
    public var cwd: String
    public var start: Date
    public var end: Date
    public var title: String
    public var turns: Int
    public var key: String { "pi:" + sid }
    public var label: String {
        let folder = (cwd as NSString).lastPathComponent
        return folder.isEmpty || folder == "/" ? title : folder + " · " + title
    }
}

public enum PiSessions {
    public struct Parsed {
        public var session: AgentSession
        public var found: [(entity: Entity, context: String?, ts: Date)]
    }

    static let fileWritingTools: Set<String> = ["write", "edit"]
    static let parserVersion = "2"

    static let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    public static func parse(path: String, using classifier: Classifier = .builtIn) -> Parsed? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        var parser = SessionParser(classifier: classifier)
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            parser.read(object)
        }
        return parser.result(path: path)
    }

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

    static func repos(at cwd: String) -> [Entity] {
        let fm = FileManager.default
        var dirs = [cwd]
        if !fm.fileExists(atPath: cwd + "/.git") {
            dirs = ((try? fm.contentsOfDirectory(atPath: cwd)) ?? []).map { cwd + "/" + $0 }.filter { fm.fileExists(atPath: $0 + "/.git") }
            if dirs.count > 6 { return [] }
        }
        var out: [Entity] = []
        for d in dirs {
            let p = Process()
            let pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", d, "remote", "get-url", "origin"]
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { continue }
            let remote = String(utf8: pipe.fileHandleForReading.readDataToEndOfFile()).trimmingCharacters(
                in: .whitespacesAndNewlines)
            p.waitUntilExit()
            if let e = repo(fromRemote: remote) { out.append(e) }
        }
        return out
    }

    static func repo(fromRemote remote: String) -> Entity? {
        guard let r = remote.range(of: "github.com") else { return nil }
        var path = String(remote[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: ":/"))
        if path.hasSuffix(".git") { path.removeLast(4) }
        let parts = path.split(separator: "/")
        guard parts.count == 2 else { return nil }
        return Entity(kind: .repo, key: "github:\(path)", name: path, url: "https://github.com/\(path)")
    }

    @discardableResult
    public static func ingest(store: Store, config: Config) throws -> (sessions: Int, mentions: Int) {
        guard !config.piSessionsDir.isEmpty else { return (0, 0) }
        if try store.state("sessions.parser") != parserVersion {
            try store.transaction {
                try store.forgetSessionMentions()
                try store.setState("sessions.parser", parserVersion)
            }
        }
        let classifier = config.classifier
        let known = try store.sessionStamps()
        var sessions = 0
        var mentions = 0
        var repos: [String: [Entity]] = [:]
        for path in files(in: config.piSessionsDir) {
            guard let stamp = FileStamp(path: path), known[path].map({ !stamp.matches($0) }) ?? true else { continue }
            guard let parsed = parse(path: path, using: classifier) else {
                try store.stampSession(path: path, mtime: stamp.mtime, size: stamp.size)
                continue
            }
            let cwd = parsed.session.cwd
            let checkedOut = repos[cwd] ?? PiSessions.repos(at: cwd).filter { !classifier.isIgnored($0.key) }
            repos[cwd] = checkedOut
            mentions += try store.transaction { try record(parsed, repos: checkedOut, stamp: stamp, in: store) }
            sessions += 1
        }
        try store.recountMentions()
        if sessions > 0 {
            Log.info("pi sessions: \(sessions) read, +\(mentions) mentions", "sessions")
        }
        return (sessions, mentions)
    }

    private static func record(_ parsed: Parsed, repos: [Entity], stamp: FileStamp, in store: Store) throws -> Int {
        let session = parsed.session
        let ref = try store.upsert(session, mtime: stamp.mtime, size: stamp.size)
        try store.forgetMentions(ofSession: ref)
        let found = parsed.found + repos.map { ($0, "working directory " + session.cwd, session.start) }
        var mentions = 0
        for item in found {
            var entity = item.entity
            entity.firstSeen = item.ts
            entity.lastSeen = item.ts
            let id = try store.upsert(entity)
            let mention = Mention(entityID: id, kind: .session, refID: ref, ts: item.ts, context: item.context)
            if try store.mention(mention) { mentions += 1 }
        }
        return mentions
    }
}

struct FileStamp {
    let mtime: Double
    let size: Int64

    init?(path: String) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
            let modified = attributes[.modificationDate] as? Date, let size = attributes[.size] as? Int64
        else { return nil }
        mtime = modified.timeIntervalSince1970
        self.size = size
    }

    func matches(_ known: (mtime: Double, size: Int64)) -> Bool {
        known.size == size && abs(known.mtime - mtime) < 0.001
    }
}

struct SessionParser {
    private let classifier: Classifier
    private var sid = ""
    private var cwd = ""
    private var title = ""
    private var turns = 0
    private var start: Date?
    private var end: Date?
    private var found: [(entity: Entity, context: String?, ts: Date)] = []
    private var seen = Set<String>()

    init(classifier: Classifier) { self.classifier = classifier }

    mutating func read(_ object: [String: Any]) {
        let ts = (object["timestamp"] as? String).flatMap { try? PiSessions.iso.parse($0) }
        switch object["type"] as? String {
        case "session":
            sid = object["id"] as? String ?? ""
            cwd = object["cwd"] as? String ?? ""
            start = ts
        case "message":
            guard let message = object["message"] as? [String: Any], let role = message["role"] as? String,
                role == "user" || role == "assistant"
            else { return }
            readMessage(message, isUser: role == "user", at: ts)
        default: break
        }
    }

    private mutating func readMessage(_ message: [String: Any], isUser: Bool, at ts: Date?) {
        let text = Self.written(in: message)
        if let ts { end = ts }
        if isUser {
            turns += 1
            if title.isEmpty { title = Self.firstLine(of: text) }
        }
        let items = Extractor.entities(inText: text, bundleID: "", using: classifier)
        for item in items where item.isFromRule || item.entity.url != nil {
            guard seen.insert(item.entity.key).inserted else { continue }
            found.append((item.entity, item.context, ts ?? start ?? Date()))
        }
    }

    static func firstLine(of text: String) -> String {
        text.split(separator: "\n").first.map { String($0.trimmingCharacters(in: .whitespaces).prefix(120)) } ?? ""
    }

    static func written(in message: [String: Any]) -> String {
        if let text = message["content"] as? String { return text }
        let blocks = message["content"] as? [[String: Any]] ?? []
        return blocks.compactMap(written(inBlock:)).joined(separator: "\n")
    }

    private static func written(inBlock block: [String: Any]) -> String? {
        switch block["type"] as? String {
        case "text": return block["text"] as? String
        case "toolCall":
            guard !PiSessions.fileWritingTools.contains(block["name"] as? String ?? ""), let arguments = block["arguments"],
                let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.withoutEscapingSlashes])
            else { return nil }
            return String(utf8: data)
        default: return nil
        }
    }

    func result(path: String) -> PiSessions.Parsed? {
        guard !sid.isEmpty, turns > 0, let start else { return nil }
        let session = AgentSession(
            sid: sid, path: path, cwd: cwd, start: start, end: end ?? start,
            title: title.isEmpty ? "(untitled session)" : title, turns: turns)
        return PiSessions.Parsed(session: session, found: found)
    }
}

extension Store {
    func migrateSessions() throws {
        try exec(
            """
            CREATE TABLE IF NOT EXISTS sessions(
              id INTEGER PRIMARY KEY, sid TEXT, path TEXT NOT NULL UNIQUE, cwd TEXT, start REAL, end REAL, title TEXT, turns INTEGER,
              mtime REAL, size INTEGER);
            CREATE INDEX IF NOT EXISTS sessions_end ON sessions(end);
            """)
    }

    func sessionStamps() throws -> [String: (mtime: Double, size: Int64)] {
        try sync {
            var out: [String: (mtime: Double, size: Int64)] = [:]
            for r in try rows(
                "SELECT path, mtime, size FROM sessions", [],
                map: { (text($0, 0), sqlite3_column_double($0, 1), sqlite3_column_int64($0, 2)) })
            { out[r.0] = (r.1, r.2) }
            return out
        }
    }

    func stampSession(path: String, mtime: Double, size: Int64) throws {
        try sync {
            try run(
                """
                INSERT INTO sessions(path,mtime,size) VALUES(?,?,?)
                ON CONFLICT(path) DO UPDATE SET mtime=excluded.mtime, size=excluded.size
                """,
                [path, mtime, size])
        }
    }

    @discardableResult
    func upsert(_ s: AgentSession, mtime: Double, size: Int64) throws -> Int64 {
        try transaction {
            try run(
                """
                INSERT INTO sessions(sid,path,cwd,start,end,title,turns,mtime,size) VALUES(?,?,?,?,?,?,?,?,?)
                ON CONFLICT(path) DO UPDATE SET sid=excluded.sid, cwd=excluded.cwd, start=excluded.start, end=excluded.end,
                  title=excluded.title, turns=excluded.turns, mtime=excluded.mtime, size=excluded.size
                """, [s.sid, s.path, s.cwd, s.start.timeIntervalSince1970, s.end.timeIntervalSince1970, s.title, s.turns, mtime, size])
            return try rows("SELECT id FROM sessions WHERE path=?", [s.path]) { sqlite3_column_int64($0, 0) }.first ?? 0
        }
    }

    func forgetSessionMentions() throws {
        try transaction {
            try run("DELETE FROM mentions WHERE kind='session'", [])
            try run("UPDATE sessions SET mtime=0", [])
        }
    }

    func forgetMentions(ofSession ref: Int64) throws {
        try sync { try run("DELETE FROM mentions WHERE kind='session' AND ref_id=?", [ref]) }
    }

    func recountMentions() throws {
        try transaction {
            try run("UPDATE entities SET mention_count=(SELECT count(*) FROM mentions m WHERE m.entity_id=entities.id)", [])
            try run("DELETE FROM entities WHERE mention_count=0 AND key NOT IN (SELECT key FROM marks)", [])
        }
    }

    static let sessionCols = "id,sid,path,cwd,start,end,title,turns"
    func sessionRow(_ st: OpaquePointer) -> AgentSession {
        var s = AgentSession(
            sid: text(st, 1), path: text(st, 2), cwd: text(st, 3), start: Date(timeIntervalSince1970: sqlite3_column_double(st, 4)),
            end: Date(timeIntervalSince1970: sqlite3_column_double(st, 5)), title: text(st, 6), turns: Int(sqlite3_column_int64(st, 7)))
        s.id = sqlite3_column_int64(st, 0)
        return s
    }

    public func sessions(since: Date = .distantPast, limit: Int = 5000) throws -> [AgentSession] {
        try sync {
            try rows(
                "SELECT \(Store.sessionCols) FROM sessions WHERE sid IS NOT NULL AND end>=? ORDER BY end DESC LIMIT ?",
                [since.timeIntervalSince1970, limit], map: sessionRow)
        }
    }

    public func session(sid: String) throws -> AgentSession? {
        try sync {
            try rows("SELECT \(Store.sessionCols) FROM sessions WHERE sid=? ORDER BY end DESC LIMIT 1", [sid], map: sessionRow).first
        }
    }
}
