import AppKit
import Foundation
import os

@MainActor
public final class Recorder {
    public var config: Config
    public var isPaused = false
    public private(set) var isRunning = false
    private let worker: RecorderWorker
    private var tick: Timer?

    public init(store: Store, config: Config, onRefine: @escaping @Sendable () -> Void) {
        self.config = config
        worker = RecorderWorker(store: store, bus: EventBus(store: store), onRefine: onRefine)
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        let scope = config.snapshotAllowlist.isEmpty ? "all apps" : "\(config.snapshotAllowlist)"
        Log.info("recorder start focus=\(config.focusLogEnabled) snapshots=\(config.snapshotEnabled) of \(scope)", "recorder")
        tick = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        tick?.tolerance = 0.3
    }

    public func stop() {
        tick?.invalidate()
        tick = nil
        isRunning = false
        Log.info("recorder stop", "recorder")
    }

    private func step() {
        if !isPaused { worker.step(config) }
    }
}

final class RecorderWorker: Sendable {
    private struct State {
        var isBusy = false
        var isRefining = false
        var idleSince: Date?
        var lastFocus: FocusKey?
        var lastSnapshotAt = Date.distantPast
        var lastPruneAt = Date.distantPast
        var lastRefineAt = Date.distantPast
    }

    private static let idleAfter: TimeInterval = 300
    private let store: Store
    private let bus: EventBus
    private let onRefine: @Sendable () -> Void
    private let work = DispatchQueue(label: "geist.recorder", qos: .utility)
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(store: Store, bus: EventBus, onRefine: @escaping @Sendable () -> Void) {
        self.store = store
        self.bus = bus
        self.onRefine = onRefine
    }

    func step(_ config: Config) {
        let isFree = state.withLock { state in
            defer { state.isBusy = true }
            return !state.isBusy
        }
        guard isFree else { return }
        work.async { [self] in
            recordFocus(config)
            if isSnapshotDue(config) { recordSnapshot(config) }
            checkIdle(Idle.seconds)
            maybeRefine(config)
            maybePrune(config)
            state.withLock { $0.isBusy = false }
        }
    }

    private func isSnapshotDue(_ config: Config) -> Bool {
        guard config.snapshotEnabled else { return false }
        return state.withLock { state in
            guard Date().timeIntervalSince(state.lastSnapshotAt) >= config.snapshotIntervalSeconds else { return false }
            state.lastSnapshotAt = Date()
            return true
        }
    }

    func maybeRefine(_ config: Config) {
        let isDue = state.withLock { state in
            guard !state.isRefining, Date().timeIntervalSince(state.lastRefineAt) > 120 else { return false }
            state.isRefining = true
            state.lastRefineAt = Date()
            return true
        }
        guard isDue else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { state.withLock { $0.isRefining = false } }
            do {
                let r = try Refiner.run(store: store, config: config, bus: bus)
                if r.changed {
                    onRefine()
                    Log.info("refine episodes=\(r.episodes) mentions=\(r.mentions) sessions=\(r.sessions) github=\(r.enriched)", "recorder")
                }
            } catch { Log.error("refine failed: \(error)", "recorder") }
        }
    }

    private func checkIdle(_ idle: TimeInterval) {
        let event = state.withLock { state -> Event? in
            if idle >= Self.idleAfter, state.idleSince == nil {
                state.idleSince = Date().addingTimeInterval(-idle)
                return Event(.idle, ["seconds": "\(Int(idle))"])
            }
            guard idle < 2, let since = state.idleSince else { return nil }
            state.idleSince = nil
            return Event(.active, ["idleSeconds": "\(Int(Date().timeIntervalSince(since)))"])
        }
        guard let event else { return }
        bus.emit(event)
        Log.info("\(event.kind.rawValue) \(event.data)", "recorder")
    }

    private func recordFocus(_ cfg: Config) {
        guard cfg.focusLogEnabled, let event = Capture.focusEvent(config: cfg) else { return }
        let key = FocusKey(bundle: event.bundleID, title: event.windowTitle)
        let isNew = state.withLock { state in
            defer { state.lastFocus = key }
            return state.lastFocus != key
        }
        guard isNew else { return }
        do {
            let id = try store.insert(event)
            Log.info("focus #\(id) \(event.bundleID) '\(event.windowTitle.prefix(80))' \(event.url ?? "")", "recorder")
            bus.emit(
                Event(
                    .focus,
                    ["ref": "\(id)", "app": event.app, "bundle": event.bundleID, "title": event.windowTitle, "url": event.url ?? ""]))
        } catch {
            Log.error("focus insert failed: \(error)", "recorder")
        }
    }

    private func recordSnapshot(_ cfg: Config) {
        guard let snapshot = Capture.snapshot(config: cfg) else { return }
        do {
            guard let id = try store.insertIfChanged(snapshot) else {
                Log.debug("snapshot unchanged \(snapshot.bundleID)", "recorder")
                return
            }
            let chars = "\(snapshot.text.count)"
            Log.info("snapshot #\(id) \(snapshot.bundleID) '\(snapshot.windowTitle.prefix(60))' \(chars)ch", "recorder")
            bus.emit(
                Event(
                    .snapshot,
                    [
                        "ref": "\(id)", "app": snapshot.app, "bundle": snapshot.bundleID, "title": snapshot.windowTitle,
                        "url": snapshot.url ?? "", "chars": chars,
                    ]))
        } catch {
            Log.error("snapshot insert failed: \(error)", "recorder")
        }
    }

    private func maybePrune(_ cfg: Config) {
        let isDue = state.withLock { state in
            guard Date().timeIntervalSince(state.lastPruneAt) > 3600 else { return false }
            state.lastPruneAt = Date()
            return true
        }
        guard isDue else { return }
        do {
            try store.prune(cfg)
            Log.info("prune ok", "recorder")
        } catch {
            Log.error("prune failed: \(error)", "recorder")
        }
    }
}

struct FocusKey: Equatable {
    let bundle: String
    let title: String
}
