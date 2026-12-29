import Foundation

public enum Refiner {
    private static let clockRounding: TimeInterval = 0.001

    @discardableResult
    public static func refreshEpisodes(store: Store, now: Date = Date(), bus: EventBus? = nil) throws -> Int {
        try store.transaction { try rewriteLastEpisode(store: store, now: now, bus: bus) }
    }

    private static func rewriteLastEpisode(store: Store, now: Date, bus: EventBus?) throws -> Int {
        var from = Date().addingTimeInterval(-14 * 86400)
        var reopened: Episode?
        if let last = try store.lastEpisode() {
            let start = last.start.addingTimeInterval(-clockRounding)
            let opening = try store.timeline(since: start, until: last.start.addingTimeInterval(clockRounding), limit: 1)
            if opening.isEmpty {
                from = last.end.addingTimeInterval(clockRounding)
            } else {
                from = start
                reopened = try store.popLastEpisode()
            }
        }
        let evs = try store.timeline(since: from, until: now, limit: 20_000, ascending: true).filter { $0.windowTitle != "[redacted]" }
        let eps = Segmenter.segment(evs, now: now)
        for (i, e) in eps.enumerated() {
            let id = try store.insert(e)
            if i < eps.count - 1, reopened.map({ e.start >= $0.start }) ?? true, e.duration >= 120 {
                bus?.emit(
                    Event(.episode, ["ref": "\(id)", "title": e.title, "minutes": "\(Int(e.duration / 60))", "app": e.apps.first ?? ""]))
            }
        }
        if !eps.isEmpty { Log.info("episodes +\(eps.count) from \(from)", "refine") }
        return eps.count
    }

    @discardableResult
    public static func refreshEntities(store: Store, now: Date = Date()) throws -> Int {
        let sinceTs = Double(try store.state("entities.since") ?? "0") ?? 0
        let since = Date(timeIntervalSince1970: sinceTs)
        var new = 0
        func record(_ e: Entity, kind: Kind, ref: Int64, ts: Date, ctx: String?) throws {
            var ent = e
            ent.firstSeen = ts
            ent.lastSeen = ts
            let isNew = try store.transaction {
                let id = try store.upsert(ent)
                return try store.mention(Mention(entityID: id, kind: kind, refID: ref, ts: ts, context: ctx))
            }
            if isNew { new += 1 }
        }
        for f in try store.timeline(since: since, until: now, limit: 20_000, ascending: true) where f.windowTitle != "[redacted]" {
            guard let id = f.id, let u = f.url, let e = Extractor.primaryEntity(url: u, title: f.windowTitle) else { continue }
            try record(e, kind: .focus, ref: id, ts: f.ts, ctx: Segmenter.cleanTitle(f.windowTitle))
        }
        for s in try store.snapshots(since: since, limit: 5000) where s.windowTitle != "[redacted]" {
            guard let id = s.id else { continue }
            if let u = s.url, let e = Extractor.primaryEntity(url: u, title: s.windowTitle) {
                try record(e, kind: .snapshot, ref: id, ts: s.ts, ctx: Segmenter.cleanTitle(s.windowTitle))
            }
            for f in Extractor.entities(inText: s.text, bundleID: s.bundleID) {
                try record(f.entity, kind: .snapshot, ref: id, ts: s.ts, ctx: f.context)
            }
        }
        try store.setState("entities.since", String(now.timeIntervalSince1970 - 1))
        if new > 0 { Log.info("entities: +\(new) mentions", "refine") }
        return new
    }

    public struct Result: Sendable {
        public var episodes = 0
        public var mentions = 0
        public var sessions = 0
        public var enriched = 0
        public var changed: Bool { episodes + mentions + sessions + enriched > 0 }
    }

    @discardableResult
    public static func run(
        store: Store, config: Config, bus: EventBus? = nil, enrichLimit: Int = 40, waiting: Bool = false
    ) throws -> Result {
        guard let lock = FileLock(path: store.path.path + ".refine", waiting: waiting) else { return Result() }
        defer { lock.unlock() }
        return try pass(store: store, config: config, bus: bus, enrichLimit: enrichLimit)
    }

    @discardableResult
    static func pass(store: Store, config: Config, bus: EventBus? = nil, enrichLimit: Int = 40) throws -> Result {
        var result = Result()
        result.episodes = try refreshEpisodes(store: store, bus: bus)
        result.mentions = try refreshEntities(store: store)
        let sessions = try PiSessions.ingest(store: store, config: config)
        let history = try BrowserHistory.ingest(store: store, config: config)
        result.sessions = sessions.sessions
        result.mentions += sessions.mentions + history.mentions
        if config.githubLookup { result.enriched = try Enricher.github(store: store, limit: enrichLimit) }
        return result
    }
}
