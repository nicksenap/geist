import AVFoundation
import GeistCore
import Vision

final class HandTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    struct Frame {
        let hands: [HandSample]
        let aspect: CGFloat
    }

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "geist.hands", qos: .userInteractive)
    private let onFrame: (Frame) -> Void
    private var isConfigured = false

    init(onFrame: @escaping (Frame) -> Void) {
        self.onFrame = onFrame
        super.init()
    }

    static var camera: AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified)
            .devices.first { !$0.isContinuityCamera }
    }

    func start() {
        queue.async { [self] in
            if !isConfigured { isConfigured = configure() }
            if isConfigured, !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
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
            let hands = try Self.hands(in: VNImageRequestHandler(cvPixelBuffer: image), aspect: aspect)
            onFrame(Frame(hands: hands, aspect: aspect))
        } catch {
            Log.debug("hand detection failed: \(error)", "hands")
        }
    }

    // MARK: vision

    static func hands(in handler: VNImageRequestHandler, aspect: CGFloat) throws -> [HandSample] {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        try handler.perform([request])
        return (request.results ?? []).compactMap { sample($0, aspect: aspect) }
    }

    private static func sample(_ hand: VNHumanHandPoseObservation, aspect: CGFloat) -> HandSample? {
        guard let joints = try? hand.recognizedPoints(.all) else { return nil }
        func mirrored(_ name: VNHumanHandPoseObservation.JointName) -> CGPoint? {
            guard let joint = joints[name], joint.confidence > 0.3 else { return nil }
            return CGPoint(x: (1 - joint.location.x) * aspect, y: 1 - joint.location.y)
        }
        guard let thumb = mirrored(.thumbTip), let index = mirrored(.indexTip), let wrist = mirrored(.wrist),
            let indexKnuckle = mirrored(.indexMCP), let middleKnuckle = mirrored(.middleMCP), let littleKnuckle = mirrored(.littleMCP)
        else { return nil }
        return HandSample(
            thumbTip: thumb, indexTip: index, wrist: wrist, indexKnuckle: indexKnuckle, middleKnuckle: middleKnuckle,
            littleKnuckle: littleKnuckle)
    }
}
