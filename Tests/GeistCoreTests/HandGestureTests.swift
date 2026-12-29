import CoreGraphics
import Testing

@testable import GeistCore

private func hand(_ x: CGFloat, _ y: CGFloat = 0.5, pinch: CGFloat = 0.1) -> HandSample {
    HandSample(grip: CGPoint(x: x, y: y), pinch: pinch)
}

@Test func openHandDoesNotMoveTheCanvas() {
    var gesture = HandGesture()
    let step5 = gesture.update([hand(0.5, pinch: 0.9)])
    #expect(step5 == nil)
    let step6 = gesture.update([hand(0.6, pinch: 0.9)])
    #expect(step6 == nil)
    #expect(gesture.cursors.map(\.isGrabbing) == [false])
}

@Test func onePinchedHandPansWithoutZooming() throws {
    var gesture = HandGesture()
    let step7 = gesture.update([hand(0.5)])
    #expect(step7 == nil)
    let step1 = gesture.update([hand(0.6)])
    let motion = try #require(step1)
    #expect(motion.pan.dx > 0)
    #expect(motion.pan.dy == 0)
    #expect(motion.zoom == 1)
}

@Test func spreadingTwoPinchedHandsZoomsAroundTheirMiddle() throws {
    var gesture = HandGesture()
    _ = gesture.update([hand(0.7), hand(1.1)])
    let step2 = gesture.update([hand(0.6), hand(1.2)])
    let motion = try #require(step2)
    #expect(motion.zoom > 1.2)
    #expect(abs(motion.anchor.x - 0.9) < 0.001)
    #expect(abs(motion.pan.dx) < 0.001)
    let step3 = gesture.update([hand(0.75), hand(1.05)])
    let back = try #require(step3)
    #expect(back.zoom < 1)
}

@Test func handsKeepTheirIdentityWhenVisionSwapsThem() throws {
    var gesture = HandGesture()
    _ = gesture.update([hand(0.6), hand(1.2)])
    let step4 = gesture.update([hand(1.2), hand(0.6)])
    let motion = try #require(step4)
    #expect(abs(motion.zoom - 1) < 0.001)
    #expect(abs(motion.pan.dx) < 0.001)
}

@Test func grabHoldsUntilTheFingersClearlyOpen() {
    var gesture = HandGesture()
    _ = gesture.update([hand(0.5)])
    _ = gesture.update([hand(0.5, pinch: 0.4)])
    #expect(gesture.cursors.map(\.isGrabbing) == [true])
    _ = gesture.update([hand(0.5, pinch: 0.5)])
    #expect(gesture.cursors.map(\.isGrabbing) == [false])
    _ = gesture.update([hand(0.5, pinch: 0.4)])
    #expect(gesture.cursors.map(\.isGrabbing) == [false])
}

@Test func secondHandJoiningDoesNotJump() {
    var gesture = HandGesture()
    _ = gesture.update([hand(0.5)])
    let step8 = gesture.update([hand(0.5), hand(1.2)])
    #expect(step8 == nil)
    let step9 = gesture.update([hand(0.5), hand(1.2)])
    #expect(step9?.zoom == 1)
}

@Test func briefDropoutKeepsTheGrabAndALongOneEndsIt() {
    var gesture = HandGesture()
    _ = gesture.update([hand(0.5)])
    let step10 = gesture.update([])
    #expect(step10 == nil)
    let step11 = gesture.update([hand(0.5)])
    #expect(step11 != nil)
    for _ in 0...HandGesture.maxMissed { _ = gesture.update([]) }
    #expect(gesture.cursors.isEmpty)
    let step12 = gesture.update([hand(0.5)])
    #expect(step12 == nil)
}

@Test func pinchIsRelativeToHandSize() throws {
    func sample(_ scale: CGFloat) -> HandSample? {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * scale, y: y * scale) }
        return HandSample(
            thumbTip: at(0.1, 0), indexTip: at(0.2, 0), wrist: at(0, 1), indexKnuckle: at(0.1, 0.6), middleKnuckle: at(0, 0.6),
            littleKnuckle: at(-0.1, 0.6))
    }
    let near = try #require(sample(1))
    let far = try #require(sample(0.4))
    #expect(abs(near.pinch - 0.25) < 0.001)
    #expect(abs(near.pinch - far.pinch) < 0.001)
    #expect(sample(0.01) == nil)
}

@Test func handIsUsableWithoutItsWristOrKnuckles() throws {
    let tip = CGPoint(x: 0.5, y: 0.5)
    let knuckle = CGPoint(x: 0.5, y: 0.7)
    let palmOnly = HandSample(
        thumbTip: tip, indexTip: tip, wrist: nil, indexKnuckle: knuckle, middleKnuckle: nil, littleKnuckle: CGPoint(x: 0.6, y: 0.7))
    let wristOnly = HandSample(
        thumbTip: tip, indexTip: tip, wrist: CGPoint(x: 0.5, y: 0.9), indexKnuckle: knuckle, middleKnuckle: nil, littleKnuckle: nil)
    #expect(palmOnly?.pinch == 0)
    #expect(wristOnly?.pinch == 0)
    #expect(HandSample(thumbTip: tip, indexTip: tip, wrist: nil, indexKnuckle: nil, middleKnuckle: nil, littleKnuckle: nil) == nil)
}

@Test func cameraCentreMapsToCanvasCentre() {
    let mapping = HandMapping(size: CGSize(width: 800, height: 600), aspect: 16.0 / 9)
    let center = mapping.point(CGPoint(x: 8.0 / 9, y: 0.5))
    #expect(abs(center.x - 400) < 0.001)
    #expect(abs(center.y - 300) < 0.001)
}

@Test func handsAtTheEdgeOfTheCameraStayVisible() {
    let mapping = HandMapping(size: CGSize(width: 800, height: 600), aspect: 16.0 / 9)
    #expect(mapping.visiblePoint(CGPoint(x: 0, y: 0.5)).x == HandMapping.margin)
    #expect(mapping.visiblePoint(CGPoint(x: 16.0 / 9, y: 0.5)).x == 800 - HandMapping.margin)
}
