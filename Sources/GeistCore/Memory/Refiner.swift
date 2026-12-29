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
    public static func refreshEntities(store: Store, now: Date = Date(), using classifier: Classifier = .builtIn) throws -> Int {
        let since = Date(timeIntervalSince1970: Double(try store.state("entities.since") ?? "0") ?? 0)
        var new = 0
        for event in try store.timeline(since: since, until: now, limit: 20_000, ascending: true) {
            for sighting in Sighting.all(in: event, using: classifier) where try store.record(sighting) { new += 1 }
        }
        for snapshot in try store.snapshots(since: since, limit: 5000) {
            for sighting in Sighting.all(in: snapshot, using: classifier) where try store.record(sighting) { new += 1 }
        }
        try store.setState("entities.since", String(now.timeIntervalSince1970 - 1))
        if new > 0 { Log.info("entities: +\(new) mentions", "refine") }
        return new
    }

    // MARK: rules changed

    private static let pageSize = 500

    @discardableResult
    static func reclassify(store: Store, using classifier: Classifier) throws -> Bool {
        guard try store.state("classifier") != classifier.fingerprint else { return false }
        for problem in classifier.problems { Log.error("config.toml \(problem)", "config") }
        try redo(.focus, store, read: store.focusEvents, id: \.id) { Sighting.all(in: $0, using: classifier) }
        try redo(.snapshot, store, read: store.snapshots, id: \.id) { Sighting.all(in: $0, using: classifier) }
        try redo(.visit, store, read: store.visits, id: \.id) { Sighting.all(in: $0, using: classifier) }
        try store.transaction {
            try store.forgetEntities(where: classifier.isIgnored)
            try store.rereadSessions()
            try store.recountMentions()
            try store.setState("classifier", classifier.fingerprint)
        }
        Log.info("classified everything again with \(classifier.rules.count) rules", "refine")
        return true
    }

    private static func redo<Row>(
        _ kind: Kind, _ store: Store, read: (Int64, Int) throws -> [Row], id: (Row) -> Int64?, sightings: (Row) -> [Sighting]
    ) throws {
        var cursor: Int64 = 0
        while true {
            let page = try read(cursor, pageSize)
            guard let first = page.first.flatMap(id), let last = page.last.flatMap(id) else { return }
            try store.replaceMentions(kind, from: first, through: last, with: page.flatMap(sightings))
            cursor = last
        }
    }

    public struct Result: Sendable {
        public var episodes = 0
        public var mentions = 0
        public var sessions = 0
        public var enriched = 0
        public var isReclassified = false
        public var changed: Bool { isReclassified || episodes + mentions + sessions + enriched > 0 }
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
        let classifier = config.classifier
        result.isReclassified = try reclassify(store: store, using: classifier)
        result.mentions = try refreshEntities(store: store, using: classifier)
        let sessions = try PiSessions.ingest(store: store, config: config)
        let history = try BrowserHistory.ingest(store: store, config: config)
        result.sessions = sessions.sessions
        result.mentions += sessions.mentions + history.mentions
        if config.githubLookup { result.enriched = try Enricher.github(store: store, limit: enrichLimit) }
        return result
    }
}
