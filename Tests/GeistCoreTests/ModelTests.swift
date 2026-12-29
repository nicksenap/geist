import CoreGraphics
import Foundation
import Testing

@testable import GeistCore

// MARK: hands

private enum HandFrame: CaseIterable {
    case none, openLeft, pinchLeft, pinchRight, pinchNearLeft, both, bothSwapped, bothClose, leftOpenRightPinched, three

    var hands: [HandSample] {
        func hand(_ x: CGFloat, _ pinch: CGFloat) -> HandSample { HandSample(grip: CGPoint(x: x, y: 0.5), pinch: pinch) }
        switch self {
        case .none: return []
        case .openLeft: return [hand(0.5, 0.9)]
        case .pinchLeft: return [hand(0.5, 0.1)]
        case .pinchRight: return [hand(1.3, 0.1)]
        case .pinchNearLeft: return [hand(0.62, 0.1)]
        case .both: return [hand(0.5, 0.1), hand(1.3, 0.1)]
        case .bothSwapped: return [hand(1.3, 0.1), hand(0.5, 0.1)]
        case .bothClose: return [hand(0.9, 0.1), hand(0.9, 0.1)]
        case .leftOpenRightPinched: return [hand(0.5, 0.9), hand(1.3, 0.1)]
        case .three: return [hand(0.5, 0.1), hand(0.9, 0.1), hand(1.3, 0.1)]
        }
    }
}

private func gestureProblem(_ frames: [HandFrame]) -> String? {
    var gesture = HandGesture()
    var mostHeldBefore = 0
    for frame in frames {
        let motion = gesture.update(frame.hands)
        let pinched = frame.hands.filter { $0.pinch < HandGesture.releaseAbove }.count
        defer { mostHeldBefore = max(mostHeldBefore, pinched) }
        if gesture.cursors.count > 2 { return "more than two hands" }
        guard let motion else { continue }
        if min(pinched, mostHeldBefore) == 0 { return "moved without a held pinch" }
        if !motion.zoom.isFinite || motion.zoom <= 0 { return "zoom \(motion.zoom)" }
        if motion.zoom != 1, min(pinched, mostHeldBefore) < 2 { return "zoomed without two pinches" }
        if hypot(motion.pan.dx, motion.pan.dy) > HandGesture.maxJump { return "panned too far" }
    }
    return frames.count > 3 ? nil : restProblem(gesture, holding: frames.last?.hands ?? [])
}

private func restProblem(_ moving: HandGesture, holding hands: [HandSample]) -> String? {
    var gesture = moving
    for _ in 0..<40 { _ = gesture.update(hands) }
    guard let motion = gesture.update(hands) else { return nil }
    let isStill = abs(motion.zoom - 1) < 0.001 && hypot(motion.pan.dx, motion.pan.dy) < 0.001
    return isStill ? nil : "kept moving while the hands were still"
}

@Test func noSequenceOfHandsBreaksTheGesture() {
    let failure = Explorer.shortestFailure(HandFrame.allCases, depth: 5, replay: gestureProblem)
    #expect(failure == nil, "\(failure.map(String.init(describing:)) ?? "")")
}

// MARK: snapshots

private enum StoreStep: CaseIterable {
    case page, pageEdited, pageWindows, otherWindow, longAgo, prune, reopen
}

private func storeProblem(_ steps: [StoreStep]) throws -> String? {
    let store = try memoryStore()
    let body = (0..<12).map { "line number \($0) of the page" }
    var expected: [Int64: (text: String, ts: Date)] = [:]
    var config = Config()
    config.retainSnapshotDays = 30
    var clock = Date().addingTimeInterval(-3600)
    for (i, step) in steps.enumerated() {
        clock += 1
        var ts = clock
        var lines = body
        switch step {
        case .page: break
        case .pageEdited, .otherWindow: lines[3] = "edited \(i)"
        case .pageWindows: lines[5] = "windows line \(i)\r"
        case .longAgo:
            lines[7] = "old \(i)"
            ts = clock.addingTimeInterval(-40 * 86400)
        case .prune:
            try store.prune(config)
            expected = expected.filter { $0.value.ts > Date().addingTimeInterval(-30 * 86400) }
        case .reopen: store.snapCache.removeAll()
        }
        if step != .prune, step != .reopen {
            let text = lines.joined(separator: "\n")
            let title = step == .otherWindow ? "other" : "page"
            let snapshot = Snapshot(ts: ts, app: "A", bundleID: "a", windowTitle: title, url: nil, text: text, hash: Capture.sha(text))
            if let id = try store.insertIfChanged(snapshot) { expected[id] = (text, ts) }
        }
        let stored = try store.snapshots(since: .distantPast)
        if stored.count != expected.count { return "\(stored.count) snapshots stored, expected \(expected.count)" }
        for snapshot in stored where Array(snapshot.text.utf8) != Array((expected[snapshot.id ?? 0]?.text ?? "").utf8) {
            return "snapshot text changed"
        }
    }
    return nil
}

@Test func snapshotsAlwaysReadBackAsWritten() throws {
    let failure = try Explorer.shortestFailure(StoreStep.allCases, depth: 4, replay: storeProblem)
    #expect(failure == nil, "\(failure.map(String.init(describing:)) ?? "")")
}

// MARK: episodes

private enum HistoryStep: CaseIterable {
    case look, lookElsewhere, breakThenLook, nextDay, refine, prune
}

private func historyProblem(_ steps: [HistoryStep]) throws -> String? {
    let store = try memoryStore()
    var clock = Date().addingTimeInterval(-2.5 * 86400)
    var config = Config()
    config.retainFocusDays = 1
    var remembered: [Date] = []
    var recorded: [Date] = []
    for step in steps {
        switch step {
        case .look, .lookElsewhere: clock += 90
        case .breakThenLook: clock += 45 * 60
        case .nextDay: clock += 86400
        case .prune:
            try store.prune(config)
            let cut = Date().addingTimeInterval(-86400)
            recorded.removeAll { $0 < cut && !remembered.contains($0) }
        case .refine:
            try Refiner.refreshEpisodes(store: store, now: clock)
            let first = try store.episodes(since: .distantPast, until: .distantFuture)
            if let problem = episodeProblem(first, covering: recorded) { return problem }
            remembered = recorded
            try Refiner.refreshEpisodes(store: store, now: clock)
            let second = try store.episodes(since: .distantPast, until: .distantFuture)
            if second.map(\.start) != first.map(\.start) || second.map(\.end) != first.map(\.end) {
                return "refining again changed history"
            }
        }
        if [.look, .lookElsewhere, .breakThenLook].contains(step) {
            let topic = step == .lookElsewhere ? "Other" : "Main"
            try store.insert(FocusEvent(ts: clock, app: topic, bundleID: topic, windowTitle: topic))
            recorded.append(clock)
        }
    }
    return nil
}

private func episodeProblem(_ episodes: [Episode], covering events: [Date]) -> String? {
    let ordered = episodes.sorted { $0.start < $1.start }
    if zip(ordered, ordered.dropFirst()).contains(where: { $0.end > $1.start }) { return "episodes overlap" }
    let tolerance = 0.001
    let lost = events.first { ts in
        !ordered.contains { $0.start.timeIntervalSince(ts) < tolerance && ts.timeIntervalSince($0.end) < tolerance }
    }
    return lost == nil ? nil : "activity vanished from history"
}

@Test func refiningNeverLosesOrDuplicatesHistory() throws {
    let failure = try Explorer.shortestFailure(HistoryStep.allCases, depth: 4, replay: historyProblem)
    #expect(failure == nil, "\(failure.map(String.init(describing:)) ?? "")")
}

// MARK: camera

private enum CameraStep: CaseIterable {
    case click, allow, refuse, front, back, show, cover, graph, timeline, cameraFails, staleFailure
}

private struct CameraWorld {
    var control = CameraControl()
    var permission = CameraControl.Permission.unasked
    var isPrompting = false
    var isFront = false
    var isVisible = false
    var isGraph = true
    var runningCamera: Int?
    var lastRun = 0

    mutating func take(_ step: CameraStep) -> String? {
        let wasOn = control.isOn
        switch step {
        case .click:
            send(.clicked(permission))
            if wasOn, control.isOn || runningCamera != nil { return "still on after switching off" }
        case .allow, .refuse: answer(step == .allow)
        case .front, .back:
            isFront = step == .front
            send(.front(isFront))
        case .show, .cover:
            isVisible = step == .show
            send(.visible(isVisible))
        case .graph, .timeline:
            isGraph = step == .graph
            send(.graphShown(isGraph))
        case .cameraFails:
            guard let run = runningCamera else { return nil }
            send(.failed(run: run))
            if control.isOn { return "button still on after the camera failed" }
        case .staleFailure:
            send(.failed(run: lastRun - 1))
            if control.isOn != wasOn { return "an old failure changed the current state" }
        }
        return problem
    }

    private mutating func answer(_ isGranted: Bool) {
        guard isPrompting else { return }
        isPrompting = false
        permission = isGranted ? .granted : .refused
        send(.answered(isGranted))
    }

    private mutating func send(_ event: CameraControl.Event) {
        for effect in control.handle(event) {
            switch effect {
            case .start(let run):
                runningCamera = run
                lastRun = run
            case .stop: runningCamera = nil
            case .askPermission: isPrompting = true
            case .openSettings: break
            }
        }
    }

    private var problem: String? {
        let isAllowed = control.isOn && permission == .granted && isFront && isVisible && isGraph
        if (runningCamera != nil) != isAllowed { return isAllowed ? "camera did not start" : "camera runs when it must not" }
        if control.isRunning != (runningCamera != nil) { return "app and camera disagree" }
        if lastRun > 0, control.accepts(run: lastRun - 1) { return "accepts frames from an earlier run" }
        if lastRun > 0, control.accepts(run: lastRun) != (runningCamera != nil) { return "accepts frames after a stop" }
        return nil
    }
}

@Test func cameraRunsExactlyWhenItIsAllowedTo() {
    let failure = Explorer.shortestFailure(CameraStep.allCases, depth: 5, replay: cameraProblem)
    #expect(failure == nil, "\(failure.map(String.init(describing:)) ?? "")")
}

private func cameraProblem(_ steps: [CameraStep]) -> String? {
    var world = CameraWorld()
    return steps.lazy.compactMap { world.take($0) }.first
}

// MARK: long random runs

@Test func longRandomRunsBreakNothing() throws {
    let length = 10...60
    let failures: [String?] = [
        Explorer.randomFailure(HandFrame.allCases, runs: 300, length: length, replay: gestureProblem)?.description,
        Explorer.randomFailure(CameraStep.allCases, runs: 300, length: length, replay: cameraProblem)?.description,
        try Explorer.randomFailure(StoreStep.allCases, runs: 15, length: length, replay: storeProblem)?.description,
        try Explorer.randomFailure(HistoryStep.allCases, runs: 15, length: length, replay: historyProblem)?.description,
    ]
    #expect(failures.compactMap { $0 } == [])
}
