import AVFoundation
import GeistCore
import Vision

final class HandTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Frame: Sendable {
        let hands: [HandSample]
        let aspect: CGFloat
    }

    enum Report: Sendable {
        case frame(Frame, run: Int)
        case failed(run: Int)
    }

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "geist.hands", qos: .userInteractive)
    private let onReport: @Sendable (Report) -> Void
    private var isConfigured = false
    private var framesSinceReport = 0
    private var run = 0

    init(onReport: @escaping @Sendable (Report) -> Void) {
        self.onReport = onReport
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(sessionFailed), name: AVCaptureSession.runtimeErrorNotification, object: session)
    }

    static var camera: AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified)
            .devices.first { !$0.isContinuityCamera }
    }

    func start(run: Int) {
        queue.async { [self] in
            self.run = run
            if !isConfigured { isConfigured = configure() }
            if isConfigured, !session.isRunning { session.startRunning() }
            if !session.isRunning { onReport(.failed(run: run)) }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    @objc private func sessionFailed(_ notification: Notification) {
        let reason = "\(notification.userInfo?[AVCaptureSessionErrorKey] ?? "unknown")"
        queue.async { [self] in
            Log.error("the camera stopped: \(reason)", "hands")
            onReport(.failed(run: run))
        }
    }

    private func configure() -> Bool {
        guard let camera = Self.camera, let input = try? AVCaptureDeviceInput(device: camera) else {
            Log.error("no usable built-in camera", "hands")
            return false
        }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            Log.error("the camera cannot be attached", "hands")
            return false
        }
        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        return true
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let image = CMSampleBufferGetImageBuffer(buffer) else { return }
        let aspect = CGFloat(CVPixelBufferGetWidth(image)) / CGFloat(CVPixelBufferGetHeight(image))
        do {
            let seen = try Self.detect(in: VNImageRequestHandler(cvPixelBuffer: image))
            let hands = seen.compactMap { Self.sample($0, aspect: aspect) }
            report(seen, usable: hands)
            onReport(.frame(Frame(hands: hands, aspect: aspect), run: run))
        } catch {
            Log.error("hand detection failed: \(error)", "hands")
        }
    }

    private func report(_ seen: [VNHumanHandPoseObservation], usable: [HandSample]) {
        framesSinceReport += 1
        guard framesSinceReport >= 30 else { return }
        framesSinceReport = 0
        let joints = seen.map { hand in
            Self.joints.map { String(format: "%.2f", (try? hand.recognizedPoint($0))?.confidence ?? 0) }.joined(separator: " ")
        }
        let pinches = usable.map { String(format: "%.2f", $0.pinch) }
        Log.info("seen \(seen.count), usable \(usable.count), pinch \(pinches), joint confidence \(joints)", "hands")
    }

    // MARK: vision

    private static let joints: [VNHumanHandPoseObservation.JointName] = [.thumbTip, .indexTip, .wrist, .indexMCP, .middleMCP, .littleMCP]

    static func detect(in handler: VNImageRequestHandler) throws -> [VNHumanHandPoseObservation] {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        try handler.perform([request])
        return request.results ?? []
    }

    static func sample(_ hand: VNHumanHandPoseObservation, aspect: CGFloat) -> HandSample? {
        guard let points = try? hand.recognizedPoints(.all) else { return nil }
        func mirrored(_ name: VNHumanHandPoseObservation.JointName) -> CGPoint? {
            guard let joint = points[name], joint.confidence > 0.1 else { return nil }
            return CGPoint(x: (1 - joint.location.x) * aspect, y: 1 - joint.location.y)
        }
        guard let thumb = mirrored(.thumbTip), let index = mirrored(.indexTip) else { return nil }
        return HandSample(
            thumbTip: thumb, indexTip: index, wrist: mirrored(.wrist), indexKnuckle: mirrored(.indexMCP),
            middleKnuckle: mirrored(.middleMCP), littleKnuckle: mirrored(.littleMCP))
    }
}
