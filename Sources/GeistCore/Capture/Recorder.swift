import AppKit
import Foundation

/// Runs capture on the main run loop: a 1s tick records focus changes,
/// and every `snapshotIntervalSeconds` the frontmost allowlisted window is snapshotted.
public final class Recorder {
    public let store: Store
    public let bus: EventBus
    public var config: Config
    /// Idle after this many seconds without input.
    public var idleAfter: TimeInterval = 300
    private var idleSince: Date?
    public private(set) var isRunning = false
    public var onEvent: ((String) -> Void)?
    /// Called (off the main thread) after each refine pass that changed something.
    public var onRefine: (() -> Void)?

    private var tick: Timer?
    private var lastFocus: (String, String)?  // (bundle, title)
    private var lastSnapshotAt: Date = .distantPast
    private var lastPruneAt: Date = .distantPast
    private var lastRefineAt: Date = .distantPast
    private var refining = false
    private let work = DispatchQueue(label: "geist.recorder", qos: .utility)
    private var busy = false

    public init(store: Store, config: Config, bus: EventBus? = nil) { self.store = store; self.config = config; self.bus = bus ?? EventBus(store: store) }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        Log.info("recorder start focus=\(config.focusLogEnabled) snapshots=\(config.snapshotEnabled) every \(config.snapshotIntervalSeconds)s allow=\(config.snapshotAllowlist)", "recorder")
        tick = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.step() }
        tick?.tolerance = 0.3
    }

    public func stop() { tick?.invalidate(); tick = nil; isRunning = false; Log.info("recorder stop", "recorder") }

    /// Refine (episodes, entities, agent sessions) every 2 min, off the capture queue.
    private func maybeRefine(_ cfg: Config) {
        guard !refining, Date().timeIntervalSince(lastRefineAt) > 120 else { return }
        refining = true; lastRefineAt = Date()
        DispatchQueue.global(qos: .utility).async { [store, bus] in
            defer { self.refining = false }
            do {
                let r = try Refiner.run(store: store, config: cfg, bus: bus)
                if r.episodes + r.mentions + r.sessions + r.enriched > 0 { self.onRefine?(); Log.info("refine episodes=\(r.episodes) mentions=\(r.mentions) sessions=\(r.sessions) github=\(r.enriched)", "recorder") }
            } catch { Log.error("refine failed: \(error)", "recorder") }
        }
    }

    private func checkIdle() {
        let idle = Idle.seconds
        if idle >= idleAfter, idleSince == nil {
            idleSince = Date().addingTimeInterval(-idle)
            bus.emit(Event(.idle, ["seconds": "\(Int(idle))"])); Log.info("idle", "recorder")
        } else if idle < 2, let since = idleSince {
            let total = Int(Date().timeIntervalSince(since)); idleSince = nil
            bus.emit(Event(.active, ["idleSeconds": "\(total)"])); Log.info("active after \(total)s idle", "recorder")
        }
    }

    private func step() {
        guard !busy else { return }
        let cfg = config
        if cfg.isPaused { return }
        busy = true
        let wantSnapshot = cfg.snapshotEnabled && Date().timeIntervalSince(lastSnapshotAt) >= cfg.snapshotIntervalSeconds
        let prevFocus = lastFocus
        work.async { [weak self] in
            guard let self else { return }
            var newFocus = prevFocus
            if cfg.focusLogEnabled, let f = Capture.focusEvent(config: cfg) {
                let key = (f.bundleID, f.windowTitle)
                if prevFocus == nil || prevFocus! != key {
                    newFocus = key
                    do {
                        let id = try self.store.insert(f)
                        Log.info("focus #\(id) \(f.bundleID) '\(f.windowTitle.prefix(80))' \(f.url ?? "")", "recorder")
                        self.bus.emit(Event(.focus, ["ref": "\(id)", "app": f.app, "bundle": f.bundleID, "title": f.windowTitle, "url": f.url ?? ""]))
                        self.onEvent?("focus #\(id) \(f.app): \(f.windowTitle)")
                    } catch { Log.error("focus insert failed: \(error)", "recorder") }
                }
            }
            var snapped = false
            if wantSnapshot {
                snapped = true
                if let s = Capture.snapshot(config: cfg) {
                    do {
                        if let id = try self.store.insertIfChanged(s) {
                            Log.info("snapshot #\(id) \(s.bundleID) '\(s.windowTitle.prefix(60))' \(s.text.count)ch", "recorder")
                            self.bus.emit(Event(.snapshot, ["ref": "\(id)", "app": s.app, "bundle": s.bundleID, "title": s.windowTitle, "url": s.url ?? "", "chars": "\(s.text.count)"]))
                            self.onEvent?("snapshot #\(id) \(s.app) \(s.text.count)ch")
                        } else { Log.debug("snapshot unchanged \(s.bundleID)", "recorder") }
                    } catch { Log.error("snapshot insert failed: \(error)", "recorder") }
                }
            }
            self.checkIdle()
            self.maybeRefine(cfg)
            if Date().timeIntervalSince(self.lastPruneAt) > 3600 {
                do { try self.store.prune(cfg); Log.info("prune ok", "recorder") } catch { Log.error("prune failed: \(error)", "recorder") }
                self.lastPruneAt = Date()
            }
            DispatchQueue.main.async {
                self.lastFocus = newFocus
                if snapped { self.lastSnapshotAt = Date() }
                self.busy = false
            }
        }
    }
}
