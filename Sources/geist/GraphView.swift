import AppKit
import GeistCore

/// Colours and sizes shared by the canvas and the legend.
enum Style {
    static let kinds: [(kind: String, label: String, color: NSColor)] = [
        ("session", "Agent sessions", NSColor(srgbRed: 0.62, green: 0.45, blue: 0.95, alpha: 1)),
        ("pr", "Pull requests", NSColor(srgbRed: 0.25, green: 0.72, blue: 0.42, alpha: 1)),
        ("issue", "Issues", NSColor(srgbRed: 0.95, green: 0.58, blue: 0.20, alpha: 1)),
        ("repo", "Repos", NSColor(srgbRed: 0.45, green: 0.55, blue: 0.68, alpha: 1)),
        ("thread", "Slack threads", NSColor(srgbRed: 0.92, green: 0.35, blue: 0.60, alpha: 1)),
        ("channel", "Slack channels", NSColor(srgbRed: 0.72, green: 0.30, blue: 0.52, alpha: 1)),
        ("email", "Email", NSColor(srgbRed: 0.93, green: 0.78, blue: 0.22, alpha: 1)),
        ("doc", "Docs", NSColor(srgbRed: 0.26, green: 0.60, blue: 0.95, alpha: 1)),
        ("ticket", "Tickets", NSColor(srgbRed: 0.20, green: 0.72, blue: 0.72, alpha: 1)),
        ("person", "People", NSColor(srgbRed: 0.75, green: 0.60, blue: 0.45, alpha: 1)),
    ]
    static func color(_ kind: String) -> NSColor { kinds.first { $0.kind == kind }?.color ?? .systemGray }
    static func radius(_ n: GraphNode) -> CGFloat { 4 + 2.2 * CGFloat(Double(min(n.weight, 60)).squareRoot()) }
    static let later = NSColor(srgbRed: 1.0, green: 0.80, blue: 0.10, alpha: 1)
}

/// Draws the graph and handles the mouse: drag the background to pan, scroll or pinch to zoom, click a node to
/// select it, drag a node to move it, double-click to open its link.
final class GraphView: NSView {
    private(set) var nodes: [GraphNode] = []
    private(set) var edges: [(a: Int, b: Int, kind: GraphEdge.Kind, weight: Int)] = []
    private var index: [String: Int] = [:]
    private var neighbours: [Set<Int>] = []
    private(set) var layout = ForceLayout(count: 0, links: [])
    private var timer: Timer?
    var zoom: CGFloat = 1
    var offset = CGPoint.zero                    // world origin, in points from the view's centre
    var selected: String? { didSet { needsDisplay = true } }
    /// Lower-cased search text; matching nodes stay bright.
    var search = "" { didSet { needsDisplay = true } }
    private var hover: Int?
    private var drag: (node: Int?, start: CGPoint, origin: CGPoint, moved: Bool)?
    /// Until the user pans or zooms, the view keeps the whole graph in frame as it settles and resizes.
    private var userMoved = false
    var onSelect: ((String?) -> Void)?
    var onOpen: ((GraphNode) -> Void)?

    override init(frame: NSRect) { super.init(frame: frame); clipsToBounds = true }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    // MARK: data

    /// Show a graph. Nodes already on screen keep their place, so a refresh does not reshuffle the picture.
    func setGraph(_ g: Graph, settle: Bool = false) {
        var old: [String: ForceLayout.Point] = [:]
        for (i, n) in nodes.enumerated() where i < layout.position.count { old[n.id] = layout.position[i] }
        nodes = g.nodes
        index = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1.id, $0) })
        edges = g.edges.compactMap { e in
            guard let a = index[e.source], let b = index[e.target] else { return nil }
            return (a, b, e.kind, e.weight)
        }
        neighbours = [Set<Int>](repeating: [], count: nodes.count)
        for e in edges { neighbours[e.a].insert(e.b); neighbours[e.b].insert(e.a) }
        var start: [Int: ForceLayout.Point] = [:]
        for (i, n) in nodes.enumerated() {
            if let p = old[n.id] { start[i] = p; continue }
            // a new node starts next to a neighbour that already has a place
            if !old.isEmpty, let near = neighbours[i].first(where: { old[nodes[$0].id] != nil }) {
                start[i] = old[nodes[near].id]! + ForceLayout.Point(Double(i % 9) - 4, Double(i % 7) - 3) * 4
            }
        }
        layout = ForceLayout(count: nodes.count, links: edges.map { .init(a: $0.a, b: $0.b, length: $0.kind == .part ? 34 : 48) }, start: start)
        hover = nil; drag = nil
        if settle || old.isEmpty { layout.run(limit: 250); userMoved = false }
        if !userMoved { fit() }
        animate()
        needsDisplay = true
    }

    private func animate() {
        guard timer == nil, !layout.settled else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            self.layout.tick(); self.layout.tick()
            if !self.userMoved, self.drag == nil { self.fit() }
            self.needsDisplay = true
            if self.layout.settled { t.invalidate(); self.timer = nil }
        }
    }

    /// Finish the layout now instead of animating it.
    func settle() { layout.run(limit: 600); timer?.invalidate(); timer = nil; fit() }

    /// The Fit button: frame everything and go back to following the layout.
    func fitAll() { userMoved = false; fit() }

    /// Zoom and pan so every node is visible.
    func fit() {
        guard !nodes.isEmpty, bounds.width > 0 else { return }
        let xs = layout.position.map(\.x), ys = layout.position.map(\.y)
        let w = max(xs.max()! - xs.min()!, 200), h = max(ys.max()! - ys.min()!, 200)
        zoom = min(max(min((bounds.width - 120) / w, (bounds.height - 100) / h), 0.08), 2.5)
        offset = CGPoint(x: -(xs.max()! + xs.min()!) / 2 * zoom, y: -(ys.max()! + ys.min()!) / 2 * zoom)
        needsDisplay = true
    }

    /// Pan so a node is in the middle.
    func center(on id: String) {
        guard let i = index[id] else { return }
        let p = layout.position[i]
        if zoom < 0.7 { zoom = 1 }
        offset = CGPoint(x: -p.x * zoom, y: -p.y * zoom); userMoved = true; needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if !userMoved { fit() }
    }

    // MARK: geometry

    private func screen(_ p: ForceLayout.Point) -> CGPoint {
        CGPoint(x: bounds.midX + offset.x + p.x * zoom, y: bounds.midY + offset.y + p.y * zoom)
    }
    private func world(_ p: CGPoint) -> ForceLayout.Point {
        .init(Double((p.x - bounds.midX - offset.x) / zoom), Double((p.y - bounds.midY - offset.y) / zoom))
    }
    private func screenRadius(_ n: GraphNode) -> CGFloat { max(Style.radius(n) * min(max(zoom, 0.45), 1.6), 2.5) }

    private func node(at p: CGPoint) -> Int? {
        var best: (Int, CGFloat)?
        for (i, n) in nodes.enumerated() {
            let s = screen(layout.position[i]), d = hypot(s.x - p.x, s.y - p.y)
            if d <= screenRadius(n) + 4, d < best?.1 ?? .infinity { best = (i, d) }
        }
        return best?.0
    }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor(white: 0.10, alpha: 1) : NSColor(white: 0.98, alpha: 1)).setFill()
        ctx.fill(bounds)
        guard !nodes.isEmpty else { return }
        let sel = selected.flatMap { index[$0] }
        let focus: Set<Int>? = (sel ?? hover).map { neighbours[$0].union([$0]) }
        let matches: Set<Int>? = search.isEmpty ? nil : Set(nodes.indices.filter { nodes[$0].name.lowercased().contains(search) || nodes[$0].id.lowercased().contains(search) })
        func lit(_ i: Int) -> Bool { (focus?.contains(i) ?? true) && (matches?.contains(i) ?? true) || i == sel }
        let pts = layout.position.map(screen)
        let ink = dark ? NSColor.white : NSColor.black

        for e in edges {
            let a = pts[e.a], b = pts[e.b]
            guard bounds.insetBy(dx: -50, dy: -50).intersects(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x) + 1, height: abs(a.y - b.y) + 1)) else { continue }
            let on = focus.map { $0.contains(e.a) && $0.contains(e.b) && (e.a == (sel ?? hover) || e.b == (sel ?? hover)) } ?? false
            let base: CGFloat = e.kind == .part ? 0.10 : 0.16 + min(CGFloat(e.weight), 6) * 0.03
            ctx.setStrokeColor(ink.withAlphaComponent(on ? 0.75 : (focus == nil && matches == nil ? base : base * 0.35)).cgColor)
            ctx.setLineWidth(on ? 1.6 : (e.kind == .part ? 0.6 : 0.9))
            ctx.setLineDash(phase: 0, lengths: e.kind == .part ? [3, 3] : [])
            ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
        }
        ctx.setLineDash(phase: 0, lengths: [])

        // with nothing selected, the heaviest nodes are always named so a zoomed-out graph still reads
        let ranked = nodes.indices.sorted { nodes[$0].weight > nodes[$1].weight }
        let landmarks = Set(ranked.prefix(28))
        var labels: [(Int, CGPoint, CGFloat)] = []
        for (i, n) in nodes.enumerated() {
            let p = pts[i], r = screenRadius(n)
            guard bounds.insetBy(dx: -r - 4, dy: -r - 4).contains(p) else { continue }
            let finished = n.state == "merged" || n.state == "closed"
            let alpha: CGFloat = lit(i) ? (finished ? 0.45 : 1) : 0.12
            let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(Style.color(n.kind).withAlphaComponent(alpha).cgColor)
            if n.kind == "session" { ctx.fill(rect.insetBy(dx: r * 0.12, dy: r * 0.12)) } else { ctx.fillEllipse(in: rect) }
            if n.mark == Mark.later.rawValue {
                ctx.setStrokeColor(Style.later.withAlphaComponent(max(alpha, 0.6)).cgColor); ctx.setLineWidth(2.5)
                ctx.strokeEllipse(in: rect.insetBy(dx: -3.5, dy: -3.5))
            }
            if i == sel { ctx.setStrokeColor(ink.cgColor); ctx.setLineWidth(2); ctx.strokeEllipse(in: rect.insetBy(dx: -1.5, dy: -1.5)) }
            let wanted = i == sel || i == hover || (focus != nil && focus!.contains(i)) || (matches != nil && matches!.contains(i) && matches!.count <= 40)
                || n.mark == Mark.later.rawValue || (focus == nil && matches == nil && (zoom >= 1.5 || r * zoom >= 9 && zoom >= 0.5 || landmarks.contains(i)))
            if wanted && lit(i) { labels.append((i, p, r)) }
        }
        // labels last, biggest nodes first, skipping ones that would overlap
        var taken: [CGRect] = []
        for (i, p, r) in labels.sorted(by: { ($0.0 == sel ? 1 : 0, $0.2) > ($1.0 == sel ? 1 : 0, $1.2) }).prefix(160) {
            let n = nodes[i]
            let text = n.name.count > 46 ? String(n.name.prefix(45)) + "…" : n.name
            let s = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: i == sel ? 12 : 11, weight: i == sel || n.mark != nil ? .semibold : .regular),
                .foregroundColor: ink.withAlphaComponent(n.state == "merged" || n.state == "closed" ? 0.55 : 0.9)])
            let size = s.size(), rect = CGRect(x: p.x + r + 4, y: p.y - size.height / 2, width: size.width, height: size.height)
            if i != sel, i != hover, taken.contains(where: { $0.intersects(rect.insetBy(dx: -2, dy: -1)) }) { continue }
            taken.append(rect)
            (dark ? NSColor(white: 0.10, alpha: 0.7) : NSColor(white: 0.98, alpha: 0.7)).setFill()
            ctx.fill(rect.insetBy(dx: -2, dy: 0))
            s.draw(at: rect.origin)
        }
    }

    // MARK: mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil), hit = node(at: p)
        if event.clickCount == 2, let hit { onOpen?(nodes[hit]); return }
        drag = (hit, p, offset, false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard var d = drag else { return }
        let p = convert(event.locationInWindow, from: nil)
        if !d.moved, hypot(p.x - d.start.x, p.y - d.start.y) < 3 { return }
        d.moved = true; drag = d
        if let i = d.node {
            layout.pin(i, at: world(p)); layout.alphaTarget = 0.25; layout.reheat(0.25); animate()
        } else {
            userMoved = true
            offset = CGPoint(x: d.origin.x + p.x - d.start.x, y: d.origin.y + p.y - d.start.y)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let d = drag else { return }
        drag = nil
        if let i = d.node, d.moved { layout.pin(i, at: nil); layout.alphaTarget = 0; animate(); return }
        if !d.moved { onSelect?(d.node.map { nodes[$0].id }) }
    }

    override func mouseMoved(with event: NSEvent) {
        let h = node(at: convert(event.locationInWindow, from: nil))
        if h != hover { hover = h; needsDisplay = true }
    }

    private func zoom(by factor: CGFloat, at p: CGPoint) {
        let w = world(p)
        userMoved = true
        zoom = min(max(zoom * factor, 0.05), 6)
        offset = CGPoint(x: p.x - bounds.midX - w.x * zoom, y: p.y - bounds.midY - w.y * zoom)
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        // a trackpad scroll pans, like a map; a mouse wheel (or ⌘-scroll) zooms
        if event.hasPreciseScrollingDeltas, !event.modifierFlags.contains(.command) {
            offset.x += event.scrollingDeltaX; offset.y += event.scrollingDeltaY; userMoved = true; needsDisplay = true
        } else {
            zoom(by: pow(1.0025, event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 12)), at: p)
        }
    }

    override func magnify(with event: NSEvent) { zoom(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil)) }

    /// The view as a PNG, for `geist render`.
    func png() -> Data? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
