import Foundation
import SQLite3
import Testing
import os

@testable import GeistCore

private let start = Date().addingTimeInterval(-6 * 3600)

private func look(_ minute: Double, _ topic: String) -> FocusEvent {
    FocusEvent(
        ts: start.addingTimeInterval(minute * 60), app: topic, bundleID: topic, windowTitle: topic, url: "https://github.com/acme/\(topic)")
}

private func sessionsFolder() throws -> String {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("geist-race-\(UUID().uuidString)")
    let folder = root.appendingPathComponent("--w--")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let lines = [
        #"{"type":"session","id":"s1","cwd":"/nowhere","timestamp":"2026-01-01T10:00:00.000Z"}"#,
        #"{"type":"message","timestamp":"2026-01-01T10:01:00.000Z","message":{"role":"user","content":"see https://github.com/acme/only-here/pull/4"}}"#,
    ]
    try lines.joined(separator: "\n").write(to: folder.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
    return root.path
}

private func quietConfig(sessions: String = "") -> Config {
    var config = Config()
    config.browserHistory = false
    config.githubLookup = false
    config.piSessionsDir = sessions
    return config
}

private func integrityProblem(_ store: Store, events: [FocusEvent]) throws -> String? {
    let episodes = try store.episodes(since: .distantPast, until: .distantFuture).sorted { $0.start < $1.start }
    if zip(episodes, episodes.dropFirst()).contains(where: { $0.end > $1.start }) { return "episodes overlap or are duplicated" }
    let isLost = events.contains { event in
        !episodes.contains { $0.start.timeIntervalSince(event.ts) < 0.001 && event.ts.timeIntervalSince($0.end) < 0.001 }
    }
    if isLost { return "activity vanished from history" }
    let counts = try store.sync {
        try store.rows(
            """
            SELECT (SELECT count(*) FROM mentions WHERE entity_id NOT IN (SELECT id FROM entities)),
                   (SELECT count(*) FROM entities e WHERE mention_count<>(SELECT count(*) FROM mentions m WHERE m.entity_id=e.id)),
                   (SELECT count(*) FROM fts WHERE kind='episode' AND ref_id NOT IN (SELECT id FROM episodes))
            """, []
        ) { row in (0..<3).map { Int(sqlite3_column_int64(row, Int32($0))) } }.first ?? []
    }
    return counts == [0, 0, 0] ? nil : "orphan mentions, wrong counts, stale search rows: \(counts)"
}

private func sessionProblem(_ store: Store) throws -> String? {
    guard try store.sessions().count == 1, let entity = try store.entity(key: "github:acme/only-here#4") else { return "session link lost" }
    return entity.mentionCount == 1 ? nil : "session link counted \(entity.mentionCount) times"
}

// MARK: two processes

@Test func appAndCommandLineCanRefineAtTheSameTime() throws {
    let sessions = try sessionsFolder()
    let config = quietConfig(sessions: sessions)
    let events = [look(0, "one"), look(2, "one"), look(50, "two"), look(53, "two")]
    let failure = try Interleaver.firstFailure {
        let path = tempDatabase()
        let store = try Store(path: path)
        for event in events.prefix(3) { try store.insert(event) }
        try Refiner.pass(store: store, config: quietConfig())
        try store.insert(events[3])
        let refine: Interleaver.Work = { side in try Refiner.pass(store: side.open(path), config: config) }
        return ([refine, refine], { try integrityProblem(store, events: events) ?? sessionProblem(store) })
    }
    #expect(failure == nil, "\(failure ?? "")")
}

@Test func recordingWhileAnotherProcessRefinesLosesNothing() throws {
    let events = [look(0, "one"), look(2, "one"), look(50, "two"), look(53, "two")]
    let failure = try Interleaver.firstFailure {
        let path = tempDatabase()
        let store = try Store(path: path)
        for event in events.prefix(2) { try store.insert(event) }
        let refine: Interleaver.Work = { side in try Refiner.pass(store: side.open(path), config: quietConfig()) }
        let record: Interleaver.Work = { side in
            let store = try side.open(path)
            for event in events.suffix(2) { try store.insert(event) }
        }
        return (
            [refine, record],
            {
                try Refiner.pass(store: store, config: quietConfig())
                return try integrityProblem(store, events: events)
            }
        )
    }
    #expect(failure == nil, "\(failure ?? "")")
}

@Test func twoProcessesCanCreateTheDatabaseAtTheSameTime() throws {
    let failure = try Interleaver.firstFailure {
        let path = tempDatabase()
        let open: Interleaver.Work = { side in _ = try side.open(path).stats() }
        return ([open, open], { try Store(path: path).memoryStats().episodes == 0 ? nil : "not empty" })
    }
    #expect(failure == nil, "\(failure ?? "")")
}

@Test func onlyOneRefineRunsPerDatabase() throws {
    let path = tempDatabase()
    let store = try Store(path: path)
    try store.insert(look(0, "one"))
    let held = try #require(FileLock(path: path.path + ".refine", waiting: false))
    #expect(try !Refiner.run(store: store, config: quietConfig()).changed)
    held.unlock()
    #expect(try Refiner.run(store: store, config: quietConfig()).changed)
}

// MARK: crashes

private struct Crash: Error {}

@Test func aCrashAtAnyMomentIsRepairedByTheNextRun() throws {
    let config = quietConfig(sessions: try sessionsFolder())
    let events = [look(0, "one"), look(2, "one"), look(50, "two"), look(53, "two")]
    var crashAt = 1
    var crashed = true
    while crashed {
        let path = tempDatabase()
        let store = try Store(path: path)
        for event in events.prefix(3) { try store.insert(event) }
        try Refiner.pass(store: store, config: quietConfig())
        try store.insert(events[3])
        do {
            let dying = try Store(path: path)
            var statements = 0
            dying.beforeStatement = {
                statements += 1
                if statements >= crashAt { throw Crash() }
            }
            try Refiner.pass(store: dying, config: config)
            crashed = false
        } catch is Crash {}
        try Refiner.pass(store: store, config: config)
        let problem = try integrityProblem(store, events: events) ?? sessionProblem(store)
        #expect(problem == nil, "\(problem ?? "") after a crash at statement \(crashAt)")
        if problem != nil { return }
        crashAt += 1
    }
    #expect(crashAt > 10)
}

// MARK: threads

@Test func sharedObjectsSurviveManyThreads() throws {
    let store = try tempStore()
    let bus = EventBus(store: store)
    let worker = RecorderWorker(store: store, bus: bus) {}
    let config = quietConfig()
    let received = OSAllocatedUnfairLock(initialState: 0)
    bus.subscribe(.idle) { _ in received.withLock { $0 += 1 } }
    DispatchQueue.concurrentPerform(iterations: 240) { i in
        do {
            switch i % 6 {
            case 0: try store.insert(look(Double(i), "topic\(i % 5)"))
            case 1:
                try store.insertIfChanged(Snapshot(app: "A", bundleID: "a", windowTitle: "w", url: nil, text: "text \(i)", hash: "\(i)"))
            case 2: _ = try store.graph(since: .distantPast)
            case 3: bus.emit(Event(.idle))
            case 4: worker.maybeRefine(config)
            default: try Refiner.run(store: store, config: config)
            }
        } catch { Issue.record(error) }
        Log.debug("thread \(i)", "test")
    }
    #expect(received.withLock { $0 } == 40)
    #expect(try store.stats().focus == 40)
    #expect(try store.stats().snapshots == 40)
}

@Test func oneRefineStartsHoweverManyThreadsAsk() throws {
    let store = try tempStore()
    try store.insert(look(0, "one"))
    let refined = DispatchSemaphore(value: 0)
    let worker = RecorderWorker(store: store, bus: EventBus(store: store)) { refined.signal() }
    let config = quietConfig()
    DispatchQueue.concurrentPerform(iterations: 2000) { _ in worker.maybeRefine(config) }
    #expect(refined.wait(timeout: .now() + 20) == .success)
    #expect(refined.wait(timeout: .now() + 0.3) == .timedOut)
}

@Test func subscribingWhileEventsArriveIsSafe() throws {
    let bus = EventBus(store: try tempStore())
    let received = OSAllocatedUnfairLock(initialState: 0)
    DispatchQueue.concurrentPerform(iterations: 200) { i in
        if i.isMultiple(of: 2) { bus.subscribe { _ in received.withLock { $0 += 1 } } } else { bus.emit(Event(.idle)) }
    }
    let before = received.withLock { $0 }
    bus.emit(Event(.idle))
    #expect(received.withLock { $0 } == before + 100)
}
