import AVFoundation
import AppKit
import GeistCore
import SwiftUI

@MainActor
final class HandControl: ObservableObject {
    @Published private(set) var isOn = false
    var isGraphShown = true { didSet { refresh() } }
    weak var view: GraphView?
    private var gesture = HandGesture()
    private var isRunning = false
    private lazy var tracker = HandTracker { [weak self] frame in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(frame) } }
    }

    init() {
        let changes = [
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            NSWindow.didChangeOcclusionStateNotification,
        ]
        for name in changes {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    func toggle() {
        if isOn {
            isOn = false
            return refresh()
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: turnOn()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async { MainActor.assumeIsolated { if granted { self.turnOn() } } }
            }
        default:
            guard let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") else { return }
            NSWorkspace.shared.open(settings)
        }
    }

    private func turnOn() {
        isOn = true
        refresh()
    }

    private func refresh() {
        let isVisible = view?.window?.occlusionState.contains(.visible) ?? false
        let wanted = isOn && isGraphShown && NSApp.isActive && isVisible
        guard wanted != isRunning else { return }
        isRunning = wanted
        gesture = HandGesture()
        view?.handCursors = []
        if wanted { tracker.start() } else { tracker.stop() }
    }

    private func receive(_ frame: HandTracker.Frame) {
        guard isRunning, let view else { return }
        let motion = gesture.update(frame.hands)
        let mapping = HandMapping(size: view.bounds.size, aspect: frame.aspect)
        if let motion {
            view.pan(by: CGVector(dx: motion.pan.dx * mapping.scale, dy: motion.pan.dy * mapping.scale))
            if motion.zoom != 1 { view.zoom(by: motion.zoom, at: mapping.point(motion.anchor)) }
        }
        view.handCursors = gesture.cursors.map { HandCursor(position: mapping.point($0.position), isGrabbing: $0.isGrabbing) }
    }
}

struct HandButton: View {
    @ObservedObject var hands: HandControl
    private var help: String {
        hands.isOn
            ? "Hand control is on: pinch and move to pan, pinch with both hands and spread to zoom. Click to turn the camera off"
            : "Pan and zoom with your hands, through the camera"
    }
    var body: some View {
        IconButton(symbol: hands.isOn ? "hand.raised.fill" : "hand.raised", help: help) { hands.toggle() }
            .background(hands.isOn ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}

extension GraphView {
    func drawHands(_ context: CGContext) {
        for hand in handCursors {
            let radius: CGFloat = hand.isGrabbing ? 9 : 14
            let rect = CGRect(x: hand.position.x - radius, y: hand.position.y - radius, width: radius * 2, height: radius * 2)
            context.setFillColor(NSColor.controlAccentColor.withAlphaComponent(hand.isGrabbing ? 0.85 : 0.15).cgColor)
            context.fillEllipse(in: rect)
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(2)
            context.strokeEllipse(in: rect)
        }
    }
}
