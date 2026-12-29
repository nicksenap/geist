import AppKit
import GeistCore

struct KindStyle {
    let kind: String
    let label: String
    let color: NSColor
}

enum Style {
    private static func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    static let kinds: [KindStyle] = [
        KindStyle(kind: "session", label: "Agent sessions", color: rgb(0.62, 0.45, 0.95)),
        KindStyle(kind: "pr", label: "Pull requests", color: rgb(0.25, 0.72, 0.42)),
        KindStyle(kind: "issue", label: "Issues", color: rgb(0.95, 0.58, 0.20)),
        KindStyle(kind: "repo", label: "Repos", color: rgb(0.45, 0.55, 0.68)),
        KindStyle(kind: "thread", label: "Slack threads", color: rgb(0.92, 0.35, 0.60)),
        KindStyle(kind: "channel", label: "Slack channels", color: rgb(0.72, 0.30, 0.52)),
        KindStyle(kind: "email", label: "Email", color: rgb(0.93, 0.78, 0.22)),
        KindStyle(kind: "doc", label: "Docs", color: rgb(0.26, 0.60, 0.95)),
        KindStyle(kind: "ticket", label: "Tickets", color: rgb(0.20, 0.72, 0.72)),
        KindStyle(kind: "person", label: "People", color: rgb(0.75, 0.60, 0.45)),
    ]
    static let later = rgb(1.0, 0.80, 0.10)

    static func color(_ kind: String) -> NSColor { kinds.first { $0.kind == kind }?.color ?? .systemGray }
    static func radius(_ node: GraphNode) -> CGFloat { 4 + 2.2 * CGFloat(Double(min(node.weight, 60)).squareRoot()) }
}

extension GraphNode {
    var isFinished: Bool { state == "merged" || state == "closed" }
    var isLater: Bool { mark == Mark.later.rawValue }
}

struct LaidOutEdge {
    let a: Int
    let b: Int
    let kind: GraphEdge.Kind
    let weight: Int
}

final class GraphView: NSView {
    private struct Drag {
        let node: Int?
        let start: CGPoint
        let origin: CGPoint
        var moved = false
    }

    private(set) var nodes: [GraphNode] = []
    private(set) var edges: [LaidOutEdge] = []
    private(set) var neighbours: [Set<Int>] = []
    private(set) var layout = ForceLayout(count: 0, links: [])
    private(set) var hover: Int?
    private var index: [String: Int] = [:]
    private var timer: Timer?
    private var drag: Drag?
    private var userMoved = false
    private var fittedSize = CGSize.zero
    var zoom: CGFloat = 1
    var offset = CGPoint.zero
    var selected: String? { didSet { needsDisplay = true } }
    var search = "" { didSet { needsDisplay = true } }
    var handCursors: [HandCursor] = [] { didSet { if handCursors != oldValue { needsDisplay = true } } }
    var onSelect: ((String?) -> Void)?
    var onOpen: ((GraphNode) -> Void)?

    var selectedIndex: Int? { selected.flatMap { index[$0] } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("GraphView is created in code") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    // MARK: data

    func setGraph(_ graph: Graph, settle: Bool = false) {
        let previous = Dictionary(uniqueKeysWithValues: zip(nodes.map(\.id), layout.position))
        nodes = graph.nodes
        index = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1.id, $0) })
        edges = graph.edges.compactMap { edge in
            guard let a = index[edge.source], let b = index[edge.target] else { return nil }
            return LaidOutEdge(a: a, b: b, kind: edge.kind, weight: edge.weight)
        }
        neighbours = [Set<Int>](repeating: [], count: nodes.count)
        for edge in edges {
            neighbours[edge.a].insert(edge.b)
            neighbours[edge.b].insert(edge.a)
        }
        let links = edges.map { ForceLayout.Link(a: $0.a, b: $0.b, length: $0.kind == .part ? 34 : 48) }
        layout = ForceLayout(count: nodes.count, links: links, start: startingPositions(from: previous))
        hover = nil
        drag = nil
        if settle || previous.isEmpty {
            layout.run(limit: 250)
            userMoved = false
        }
        if !userMoved { fit() }
        animate()
        needsDisplay = true
    }

    private func startingPositions(from previous: [String: ForceLayout.Point]) -> [Int: ForceLayout.Point] {
        var start: [Int: ForceLayout.Point] = [:]
        for (i, node) in nodes.enumerated() {
            if let known = previous[node.id] {
                start[i] = known
            } else if let near = neighbours[i].lazy.compactMap({ previous[self.nodes[$0].id] }).first {
                start[i] = near + ForceLayout.Point(Double(i % 9) - 4, Double(i % 7) - 3) * 4
            }
        }
        return start
    }

    private func animate() {
        guard timer == nil, !layout.settled else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            self.layout.tick()
            self.layout.tick()
            if !self.userMoved, self.drag == nil { self.fit() }
            self.needsDisplay = true
            if self.layout.settled {
                timer.invalidate()
                self.timer = nil
            }
        }
    }

    func settle() {
        layout.run(limit: 600)
        timer?.invalidate()
        timer = nil
        fit()
    }

    func fitAll() {
        userMoved = false
        fit()
    }

    func fit() {
        let xs = layout.position.map(\.x)
        let ys = layout.position.map(\.y)
        fittedSize = bounds.size
        guard bounds.width > 0, let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return }
        let width = max(maxX - minX, 200)
        let height = max(maxY - minY, 200)
        zoom = min(max(min((bounds.width - 160) / width, (bounds.height - 80) / height), 0.08), 2.5)
        offset = CGPoint(x: -(maxX + minX) / 2 * zoom, y: -(maxY + minY) / 2 * zoom)
        needsDisplay = true
    }

    func center(on id: String) {
        guard let i = index[id] else { return }
        let point = layout.position[i]
        if zoom < 0.7 { zoom = 1 }
        offset = CGPoint(x: -point.x * zoom, y: -point.y * zoom)
        userMoved = true
        needsDisplay = true
    }

    func refitIfResized() {
        if !userMoved, bounds.size != fittedSize { fit() }
    }

    // MARK: geometry

    func screen(_ point: ForceLayout.Point) -> CGPoint {
        CGPoint(x: bounds.midX + offset.x + point.x * zoom, y: bounds.midY + offset.y + point.y * zoom)
    }

    private func world(_ point: CGPoint) -> ForceLayout.Point {
        .init(Double((point.x - bounds.midX - offset.x) / zoom), Double((point.y - bounds.midY - offset.y) / zoom))
    }

    func screenRadius(_ node: GraphNode) -> CGFloat { max(Style.radius(node) * min(max(zoom, 0.45), 1.6), 2.5) }

    private func node(at point: CGPoint) -> Int? {
        let hits = nodes.indices.compactMap { i -> (index: Int, distance: CGFloat)? in
            let center = screen(layout.position[i])
            let distance = hypot(center.x - point.x, center.y - point.y)
            return distance <= screenRadius(nodes[i]) + 4 ? (i, distance) : nil
        }
        return hits.min { $0.distance < $1.distance }?.index
    }

    // MARK: mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let hit = node(at: point)
        if event.clickCount == 2, let hit {
            onOpen?(nodes[hit])
        } else {
            drag = Drag(node: hit, start: point, origin: offset)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard var current = drag else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !current.moved, hypot(point.x - current.start.x, point.y - current.start.y) < 3 { return }
        current.moved = true
        drag = current
        if let node = current.node {
            layout.pin(node, at: world(point))
            layout.alphaTarget = 0.25
            layout.reheat(0.25)
            animate()
        } else {
            userMoved = true
            offset = CGPoint(x: current.origin.x + point.x - current.start.x, y: current.origin.y + point.y - current.start.y)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let finished = drag else { return }
        drag = nil
        if !finished.moved {
            onSelect?(finished.node.map { nodes[$0].id })
        } else if let node = finished.node {
            layout.pin(node, at: nil)
            layout.alphaTarget = 0
            animate()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let under = node(at: convert(event.locationInWindow, from: nil))
        guard under != hover else { return }
        hover = under
        needsDisplay = true
    }

    func pan(by delta: CGVector) {
        offset.x += delta.dx
        offset.y += delta.dy
        userMoved = true
        needsDisplay = true
    }

    func zoom(by factor: CGFloat, at point: CGPoint) {
        let anchor = world(point)
        userMoved = true
        zoom = min(max(zoom * factor, 0.05), 6)
        offset = CGPoint(x: point.x - bounds.midX - anchor.x * zoom, y: point.y - bounds.midY - anchor.y * zoom)
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        let isTrackpad = event.hasPreciseScrollingDeltas
        if isTrackpad, !event.modifierFlags.contains(.command) {
            pan(by: CGVector(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY))
        } else {
            zoom(by: pow(1.0025, event.scrollingDeltaY * (isTrackpad ? 1 : 12)), at: convert(event.locationInWindow, from: nil))
        }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    func png() -> Data? {
        guard let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}
