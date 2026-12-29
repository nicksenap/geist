import AppKit
import Foundation

public final class Recorder {
    public let store: Store
    public let bus: EventBus
    public var config: Config
    public var idleAfter: TimeInterval = 300
    private var idleSince: Date?
    public private(set) var isRunning = false
    public var onEvent: ((String) -> Void)?
    public var onRefine: (() -> Void)?

    private var tick: Timer?
    private var lastFocus: FocusKey?
    private var lastSnapshotAt: Date = .distantPast
    private var lastPruneAt: Date = .distantPast
    private var lastRefineAt: Date = .distantPast
    private var refining = false
    private let work = DispatchQueue(label: "geist.recorder", qos: .utility)
    private var busy = false

    public init(store: Store, config: Config, bus: EventBus? = nil) {
        self.store = store
        self.config = config
        self.bus = bus ?? EventBus(store: store)
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        let scope = config.snapshotAllowlist.isEmpty ? "all apps" : "\(config.snapshotAllowlist)"
        Log.info("recorder start focus=\(config.focusLogEnabled) snapshots=\(config.snapshotEnabled) of \(scope)", "recorder")
        tick = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.step() }
        tick?.tolerance = 0.3
    }

    public func stop() {
        tick?.invalidate()
        tick = nil
        isRunning = false
        Log.info("recorder stop", "recorder")
    }

    private func maybeRefine(_ cfg: Config) {
        guard !refining, Date().timeIntervalSince(lastRefineAt) > 120 else { return }
        refining = true
        lastRefineAt = Date()
        DispatchQueue.global(qos: .utility).async { [store, bus] in
            defer { self.refining = false }
            do {
                let r = try Refiner.run(store: store, config: cfg, bus: bus)
                if r.changed {
                    self.onRefine?()
                    Log.info("refine episodes=\(r.episodes) mentions=\(r.mentions) sessions=\(r.sessions) github=\(r.enriched)", "recorder")
                }
            } catch { Log.error("refine failed: \(error)", "recorder") }
        }
    }

    private func checkIdle() {
        let idle = Idle.seconds
        if idle >= idleAfter, idleSince == nil {
            idleSince = Date().addingTimeInterval(-idle)
            bus.emit(Event(.idle, ["seconds": "\(Int(idle))"]))
            Log.info("idle", "recorder")
        } else if idle < 2, let since = idleSince {
            let total = Int(Date().timeIntervalSince(since))
            idleSince = nil
            bus.emit(Event(.active, ["idleSeconds": "\(total)"]))
            Log.info("active after \(total)s idle", "recorder")
        }
    }

    private func step() {
        guard !busy else { return }
        let cfg = config
        if cfg.isPaused { return }
        busy = true
        let wantSnapshot = cfg.snapshotEnabled && Date().timeIntervalSince(lastSnapshotAt) >= cfg.snapshotIntervalSeconds
        let previous = lastFocus
        work.async { [weak self] in
            guard let self else { return }
            let focus = self.recordFocus(cfg, previous: previous)
            if wantSnapshot { self.recordSnapshot(cfg) }
            self.checkIdle()
            self.maybeRefine(cfg)
            self.maybePrune(cfg)
            DispatchQueue.main.async {
                self.lastFocus = focus
                if wantSnapshot { self.lastSnapshotAt = Date() }
                self.busy = false
            }
        }
    }

    private func recordFocus(_ cfg: Config, previous: FocusKey?) -> FocusKey? {
        guard cfg.focusLogEnabled, let event = Capture.focusEvent(config: cfg) else { return previous }
        let key = FocusKey(bundle: event.bundleID, title: event.windowTitle)
        guard key != previous else { return previous }
        do {
            let id = try store.insert(event)
            Log.info("focus #\(id) \(event.bundleID) '\(event.windowTitle.prefix(80))' \(event.url ?? "")", "recorder")
            bus.emit(
                Event(
                    .focus,
                    ["ref": "\(id)", "app": event.app, "bundle": event.bundleID, "title": event.windowTitle, "url": event.url ?? ""]))
            onEvent?("focus #\(id) \(event.app): \(event.windowTitle)")
        } catch {
            Log.error("focus insert failed: \(error)", "recorder")
        }
        return key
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
            onEvent?("snapshot #\(id) \(snapshot.app) \(chars)ch")
        } catch {
            Log.error("snapshot insert failed: \(error)", "recorder")
        }
    }

    private func maybePrune(_ cfg: Config) {
        guard Date().timeIntervalSince(lastPruneAt) > 3600 else { return }
        do {
            try store.prune(cfg)
            Log.info("prune ok", "recorder")
        } catch {
            Log.error("prune failed: \(error)", "recorder")
        }
        lastPruneAt = Date()
    }
}

struct FocusKey: Equatable {
    let bundle: String
    let title: String
}
