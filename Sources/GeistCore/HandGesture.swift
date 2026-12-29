import CoreGraphics

public struct HandSample: Equatable, Sendable {
    public let grip: CGPoint
    public let pinch: CGFloat

    public init(grip: CGPoint, pinch: CGFloat) {
        self.grip = grip
        self.pinch = pinch
    }

    public init?(
        thumbTip: CGPoint, indexTip: CGPoint, wrist: CGPoint?, indexKnuckle: CGPoint?, middleKnuckle: CGPoint?, littleKnuckle: CGPoint?
    ) {
        let length = Self.distance(wrist, middleKnuckle ?? indexKnuckle)
        let width = Self.distance(indexKnuckle, littleKnuckle) * 1.3
        let size = max(length, width)
        guard size > 0.02 else { return nil }
        self.init(grip: thumbTip.midpoint(to: indexTip), pinch: thumbTip.distance(to: indexTip) / size)
    }

    private static func distance(_ a: CGPoint?, _ b: CGPoint?) -> CGFloat {
        guard let a, let b else { return 0 }
        return a.distance(to: b)
    }
}

public struct HandMotion: Equatable {
    public var pan = CGVector.zero
    public var zoom: CGFloat = 1
    public var anchor = CGPoint.zero
}

public struct HandCursor: Equatable {
    public let position: CGPoint
    public let isGrabbing: Bool

    public init(position: CGPoint, isGrabbing: Bool) {
        self.position = position
        self.isGrabbing = isGrabbing
    }
}

public struct HandGesture {
    private struct Track {
        let id: Int
        var position: CGPoint
        var isGrabbing: Bool
        var missed = 0
    }

    private struct Grip {
        let ids: [Int]
        let center: CGPoint
        let spread: CGFloat
    }

    static let grabBelow: CGFloat = 0.28
    static let releaseAbove: CGFloat = 0.45
    static let maxJump: CGFloat = 0.3
    static let maxMissed = 4
    static let minSpread: CGFloat = 0.08

    private var tracks: [Track] = []
    private var last: Grip?
    private var nextID = 0

    public init() {}

    public var cursors: [HandCursor] { tracks.map { HandCursor(position: $0.position, isGrabbing: $0.isGrabbing) } }

    public mutating func update(_ samples: [HandSample]) -> HandMotion? {
        follow(samples)
        let held = tracks.filter(\.isGrabbing)
        guard held.allSatisfy({ $0.missed == 0 }) else { return nil }
        let grip = Self.grip(held)
        defer { last = grip }
        guard let grip, let last, grip.ids == last.ids else { return nil }
        let pan = CGVector(dx: grip.center.x - last.center.x, dy: grip.center.y - last.center.y)
        guard hypot(pan.dx, pan.dy) <= Self.maxJump else { return nil }
        let zoom = grip.ids.count == 2 ? grip.spread / last.spread : 1
        return HandMotion(pan: pan, zoom: zoom, anchor: grip.center)
    }

    private static func grip(_ held: [Track]) -> Grip? {
        guard let first = held.first else { return nil }
        guard held.count > 1 else { return Grip(ids: [first.id], center: first.position, spread: 1) }
        let second = held[1]
        return Grip(
            ids: [first.id, second.id], center: first.position.midpoint(to: second.position),
            spread: max(first.position.distance(to: second.position), minSpread))
    }

    // MARK: tracking

    private mutating func follow(_ samples: [HandSample]) {
        let matches = match(samples)
        for i in tracks.indices {
            if let sample = matches[i] {
                tracks[i].position = Self.smooth(tracks[i].position, toward: samples[sample].grip)
                tracks[i].isGrabbing = samples[sample].pinch < (tracks[i].isGrabbing ? Self.releaseAbove : Self.grabBelow)
                tracks[i].missed = 0
            } else {
                tracks[i].missed += 1
            }
        }
        tracks.removeAll { $0.missed > Self.maxMissed }
        let known = Set(matches.values)
        for (i, sample) in samples.enumerated() where !known.contains(i) && tracks.count < 2 {
            tracks.append(Track(id: nextID, position: sample.grip, isGrabbing: sample.pinch < Self.grabBelow))
            nextID += 1
        }
    }

    private func match(_ samples: [HandSample]) -> [Int: Int] {
        let pairs = tracks.indices.flatMap { track in
            samples.indices.map { (track: track, sample: $0, distance: tracks[track].position.distance(to: samples[$0].grip)) }
        }
        var result: [Int: Int] = [:]
        var used: Set<Int> = []
        for pair in pairs.sorted(by: { $0.distance < $1.distance }) where pair.distance <= Self.maxJump {
            guard result[pair.track] == nil, !used.contains(pair.sample) else { continue }
            result[pair.track] = pair.sample
            used.insert(pair.sample)
        }
        return result
    }

    private static func smooth(_ from: CGPoint, toward to: CGPoint) -> CGPoint {
        let share = min(0.25 + from.distance(to: to) * 15, 0.9)
        return CGPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share)
    }
}

public struct HandMapping {
    static let reach: CGFloat = 1.15
    static let margin: CGFloat = 16
    let size: CGSize
    let aspect: CGFloat

    public init(size: CGSize, aspect: CGFloat) {
        self.size = size
        self.aspect = aspect
    }

    public var scale: CGFloat { size.width / aspect * Self.reach }

    public func point(_ camera: CGPoint) -> CGPoint {
        CGPoint(x: size.width / 2 + (camera.x - aspect / 2) * scale, y: size.height / 2 + (camera.y - 0.5) * scale)
    }

    public func visiblePoint(_ camera: CGPoint) -> CGPoint {
        let exact = point(camera)
        return CGPoint(
            x: min(max(exact.x, Self.margin), max(size.width - Self.margin, Self.margin)),
            y: min(max(exact.y, Self.margin), max(size.height - Self.margin, Self.margin)))
    }
}

extension CGPoint {
    fileprivate func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
    fileprivate func midpoint(to other: CGPoint) -> CGPoint { CGPoint(x: (x + other.x) / 2, y: (y + other.y) / 2) }
}
