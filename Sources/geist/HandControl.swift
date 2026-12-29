import AVFoundation
import AppKit
import GeistCore
import SwiftUI

@MainActor
final class HandControl: ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var visibleHands = 0
    var isGraphShown = true { didSet { send(.graphShown(isGraphShown)) } }
    weak var view: GraphView?
    private var gesture = HandGesture()
    private var control = CameraControl()
    private lazy var tracker = HandTracker { [weak self] report in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(report) } }
    }

    init() {
        let changes = [
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            NSWindow.didChangeOcclusionStateNotification,
        ]
        for name in changes {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkWindow() }
            }
        }
    }

    func toggle() {
        checkWindow()
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: send(.clicked(.granted))
        case .notDetermined: send(.clicked(.unasked))
        default: send(.clicked(.refused))
        }
    }

    private func checkWindow() {
        send(.front(NSApp.isActive))
        send(.visible(view?.window?.occlusionState.contains(.visible) ?? false))
    }

    private func send(_ event: CameraControl.Event) {
        let effects = control.handle(event)
        if isOn != control.isOn { isOn = control.isOn }
        effects.forEach(perform)
    }

    private func perform(_ effect: CameraControl.Effect) {
        switch effect {
        case .start(let run):
            reset()
            Log.info("camera on", "hands")
            tracker.start(run: run)
        case .stop:
            reset()
            Log.info("camera off", "hands")
            tracker.stop()
        case .askPermission:
            AVCaptureDevice.requestAccess(for: .video) { isGranted in
                DispatchQueue.main.async { MainActor.assumeIsolated { self.answer(isGranted) } }
            }
        case .openSettings:
            guard let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") else { return }
            NSWorkspace.shared.open(settings)
        }
    }

    private func answer(_ isGranted: Bool) {
        checkWindow()
        send(.answered(isGranted))
    }

    private func reset() {
        gesture = HandGesture()
        view?.handCursors = []
        visibleHands = 0
    }

    private func receive(_ report: HandTracker.Report) {
        switch report {
        case .failed(let run): send(.failed(run: run))
        case .frame(let frame, let run): if control.accepts(run: run) { follow(frame) }
        }
    }

    private func follow(_ frame: HandTracker.Frame) {
        guard let view else { return }
        let motion = gesture.update(frame.hands)
        let mapping = HandMapping(size: view.bounds.size, aspect: frame.aspect)
        if let motion {
            view.pan(by: CGVector(dx: motion.pan.dx * mapping.scale, dy: motion.pan.dy * mapping.scale))
            if motion.zoom != 1 { view.zoom(by: motion.zoom, at: mapping.point(motion.anchor)) }
        }
        if visibleHands != gesture.cursors.count { visibleHands = gesture.cursors.count }
        view.handCursors = gesture.cursors.map { HandCursor(position: mapping.visiblePoint($0.position), isGrabbing: $0.isGrabbing) }
    }
}

struct HandButton: View {
    @ObservedObject var hands: HandControl
    private var help: String {
        hands.isOn
            ? "Hand control is on: pinch and move to pan, pinch with both hands and spread to zoom. Click to turn the camera off"
            : "Pan and zoom with your hands, through the camera"
    }
    private var status: String {
        switch hands.visibleHands {
        case 0: "Show a hand to the camera"
        case 1: "1 hand"
        default: "2 hands"
        }
    }
    var body: some View {
        if hands.isOn { Text(status).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1).fixedSize() }
        IconButton(symbol: hands.isOn ? "hand.raised.fill" : "hand.raised", help: help) { hands.toggle() }
            .background(hands.isOn ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}

extension GraphView {
    func drawHands(_ context: CGContext) {
        for hand in handCursors {
            let radius: CGFloat = hand.isGrabbing ? 11 : 17
            let rect = CGRect(x: hand.position.x - radius, y: hand.position.y - radius, width: radius * 2, height: radius * 2)
            context.setFillColor(NSColor.systemOrange.withAlphaComponent(hand.isGrabbing ? 0.9 : 0.25).cgColor)
            context.fillEllipse(in: rect)
            context.setStrokeColor(NSColor.systemOrange.cgColor)
            context.setLineWidth(3)
            context.strokeEllipse(in: rect)
        }
    }
}
