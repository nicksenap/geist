import Foundation

/// Builds derived memory from raw captures: episodes from the focus timeline, entities and mentions from everything.
/// Deterministic; no model.
public enum Refiner {
    /// Re-segment from the last episode boundary (the last episode is reopened since it may still be growing).
    @discardableResult
    public static func refreshEpisodes(store: Store, now: Date = Date(), bus: EventBus? = nil) throws -> Int {
        var from = Date().addingTimeInterval(-14 * 86400)
        var reopened: Episode?
        if let last = try store.popLastEpisode() { from = last.start; reopened = last }
        let evs = try store.timeline(since: from, until: now, limit: 20_000, ascending: true).filter { $0.windowTitle != "[redacted]" }
        let eps = Segmenter.segment(evs, now: now)
        for (i, e) in eps.enumerated() {
            let id = try store.insert(e)
            // every episode except the last (still open) is closed; announce the ones that are new or were the reopened one
            if i < eps.count - 1, reopened == nil || e.start >= reopened!.start, e.duration >= 120 {
                bus?.emit(Event(.episode, ["ref": "\(id)", "title": e.title, "minutes": "\(Int(e.duration / 60))", "app": e.apps.first ?? ""]))
            }
        }
        if !eps.isEmpty { Log.info("episodes +\(eps.count) from \(from)", "refine") }
        return eps.count
    }

    /// Extract entities from screen rows newer than the last run. Returns new mention count.
    @discardableResult
    public static func refreshEntities(store: Store, now: Date = Date()) throws -> Int {
        let sinceTs = Double(try store.state("entities.since") ?? "0") ?? 0
        let since = Date(timeIntervalSince1970: sinceTs)
        var new = 0
        func record(_ e: Entity, kind: Kind, ref: Int64, ts: Date, ctx: String?) throws {
            var ent = e; ent.firstSeen = ts; ent.lastSeen = ts
            let id = try store.upsert(ent)
            if try store.mention(Mention(entityID: id, kind: kind, refID: ref, ts: ts, context: ctx)) { new += 1 }
        }
        for f in try store.timeline(since: since, until: now, limit: 20_000, ascending: true) where f.windowTitle != "[redacted]" {
            guard let id = f.id, let u = f.url, let e = Extractor.primaryEntity(url: u, title: f.windowTitle) else { continue }
            try record(e, kind: .focus, ref: id, ts: f.ts, ctx: Segmenter.cleanTitle(f.windowTitle))
        }
        for s in try store.snapshots(since: since, limit: 5000) where s.windowTitle != "[redacted]" {
            guard let id = s.id else { continue }
            if let u = s.url, let e = Extractor.primaryEntity(url: u, title: s.windowTitle) { try record(e, kind: .snapshot, ref: id, ts: s.ts, ctx: Segmenter.cleanTitle(s.windowTitle)) }
            for f in Extractor.entities(inText: s.text, bundleID: s.bundleID) { try record(f.entity, kind: .snapshot, ref: id, ts: s.ts, ctx: f.context) }
        }
        try store.setState("entities.since", String(now.timeIntervalSince1970 - 1))
        if new > 0 { Log.info("entities: +\(new) mentions", "refine") }
        return new
    }

    /// One pass over everything: screen episodes and entities, agent sessions, browser history, then titles and states
    /// from GitHub.
    @discardableResult
    public static func run(store: Store, config: Config, bus: EventBus? = nil, enrichLimit: Int = 40) throws -> (episodes: Int, mentions: Int, sessions: Int, enriched: Int) {
        let e = try refreshEpisodes(store: store, bus: bus)
        let m = try refreshEntities(store: store)
        let s = try PiSessions.ingest(store: store, config: config)
        let h = try BrowserHistory.ingest(store: store, config: config)
        let g = config.githubLookup ? try Enricher.github(store: store, limit: enrichLimit) : 0
        return (e, m + s.mentions + h.mentions, s.sessions, g)
    }
}
