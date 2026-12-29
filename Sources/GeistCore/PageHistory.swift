public struct PageHistory<Page: Equatable & Sendable>: Equatable, Sendable {
    public private(set) var current: Page
    private var past: [Page] = []
    private var future: [Page] = []

    public init(_ first: Page) { current = first }

    public var canGoBack: Bool { !past.isEmpty }
    public var canGoForward: Bool { !future.isEmpty }

    public mutating func visit(_ page: Page) {
        guard page != current else { return }
        past.append(current)
        future = []
        current = page
    }

    public mutating func goBack() {
        guard let page = past.popLast() else { return }
        future.append(current)
        current = page
    }

    public mutating func goForward() {
        guard let page = future.popLast() else { return }
        past.append(current)
        current = page
    }
}
