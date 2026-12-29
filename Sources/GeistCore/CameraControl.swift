public struct CameraControl: Equatable, Sendable {
    public enum Permission: Sendable { case granted, unasked, refused }

    public enum Event: Equatable, Sendable {
        case clicked(Permission)
        case answered(Bool)
        case front(Bool)
        case visible(Bool)
        case graphShown(Bool)
        case failed(run: Int)
    }

    public enum Effect: Equatable, Sendable {
        case start(run: Int)
        case stop
        case askPermission
        case openSettings
    }

    public private(set) var isOn = false
    public private(set) var isRunning = false
    private var isAsking = false
    private var isFront = false
    private var isVisible = false
    private var isGraphShown = true
    private var run = 0

    public init() {}

    public func accepts(run: Int) -> Bool { isRunning && run == self.run }

    public mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .clicked(let permission):
            if let effect = click(permission) { return [effect] }
        case .answered(let isGranted):
            if isAsking { isOn = isGranted }
            isAsking = false
        case .front(let value): isFront = value
        case .visible(let value): isVisible = value
        case .graphShown(let value): isGraphShown = value
        case .failed(let failed):
            if accepts(run: failed) { isOn = false }
        }
        return settle()
    }

    private mutating func click(_ permission: Permission) -> Effect? {
        if isOn || isAsking {
            isOn = false
            isAsking = false
            return nil
        }
        switch permission {
        case .granted: isOn = true
        case .unasked:
            isAsking = true
            return .askPermission
        case .refused: return .openSettings
        }
        return nil
    }

    private mutating func settle() -> [Effect] {
        let isWanted = isOn && isFront && isVisible && isGraphShown
        guard isWanted != isRunning else { return [] }
        isRunning = isWanted
        if isWanted { run += 1 }
        return [isWanted ? .start(run: run) : .stop]
    }
}
