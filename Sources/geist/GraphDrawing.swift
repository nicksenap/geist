import AppKit
import GeistCore

private struct Highlight {
    let selected: Int?
    let focus: Set<Int>?
    let matches: Set<Int>?
    let landmarks: Set<Int>
    let zoom: CGFloat

    var anchor: Int? { focus == nil ? nil : selected }
    var isPlain: Bool { focus == nil && matches == nil }

    func isLit(_ i: Int) -> Bool {
        i == selected || ((focus?.contains(i) ?? true) && (matches?.contains(i) ?? true))
    }

    func wantsLabel(_ i: Int, node: GraphNode, radius: CGFloat) -> Bool {
        if i == selected || node.isLater || focus?.contains(i) == true { return true }
        if let matches { return matches.contains(i) && matches.count <= 40 }
        guard focus == nil else { return false }
        return zoom >= 1.5 || (radius * zoom >= 9 && zoom >= 0.5) || landmarks.contains(i)
    }
}

private struct Label {
    let index: Int
    let center: CGPoint
    let radius: CGFloat
}

extension GraphView {
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        refitIfResized()
        Theme.paneNS.setFill()
        context.fill(bounds)
        defer { drawHands(context) }
        guard !nodes.isEmpty else { return }
        let highlight = makeHighlight()
        let points = layout.position.map(screen)
        drawEdges(context, points, highlight)
        let labels = drawNodes(context, points, highlight)
        drawLabels(context, labels, highlight)
    }

    private func makeHighlight() -> Highlight {
        let pivot = selectedIndex ?? hover
        let matches: Set<Int>? =
            search.isEmpty
            ? nil
            : Set(nodes.indices.filter { nodes[$0].name.lowercased().contains(search) || nodes[$0].id.lowercased().contains(search) })
        let heaviest = nodes.indices.sorted { nodes[$0].weight > nodes[$1].weight }.prefix(28)
        return Highlight(
            selected: pivot, focus: pivot.map { neighbours[$0].union([$0]) }, matches: matches, landmarks: Set(heaviest), zoom: zoom)
    }

    private func drawEdges(_ context: CGContext, _ points: [CGPoint], _ highlight: Highlight) {
        let visible = bounds.insetBy(dx: -50, dy: -50)
        let ink = Theme.textNS
        for edge in edges {
            let a = points[edge.a]
            let b = points[edge.b]
            let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x) + 1, height: abs(a.y - b.y) + 1)
            guard visible.intersects(box) else { continue }
            let isPart = edge.kind == .part
            let touchesAnchor = highlight.anchor.map { edge.a == $0 || edge.b == $0 } ?? false
            let base: CGFloat = isPart ? 0.10 : 0.16 + min(CGFloat(edge.weight), 6) * 0.03
            let alpha = touchesAnchor ? 0.75 : (highlight.isPlain ? base : base * 0.35)
            context.setStrokeColor(ink.withAlphaComponent(alpha).cgColor)
            context.setLineWidth(touchesAnchor ? 1.6 : (isPart ? 0.6 : 0.9))
            context.setLineDash(phase: 0, lengths: isPart ? [3, 3] : [])
            context.move(to: a)
            context.addLine(to: b)
            context.strokePath()
        }
        context.setLineDash(phase: 0, lengths: [])
    }

    private func drawNodes(_ context: CGContext, _ points: [CGPoint], _ highlight: Highlight) -> [Label] {
        var labels: [Label] = []
        for (i, node) in nodes.enumerated() {
            let center = points[i]
            let radius = screenRadius(node)
            guard bounds.insetBy(dx: -radius - 4, dy: -radius - 4).contains(center) else { continue }
            let lit = highlight.isLit(i)
            let alpha: CGFloat = lit ? (node.isFinished ? 0.45 : 1) : 0.12
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.setFillColor(Style.color(node.kind).withAlphaComponent(alpha).cgColor)
            if node.kind == "session" {
                context.fill(rect.insetBy(dx: radius * 0.12, dy: radius * 0.12))
            } else {
                context.fillEllipse(in: rect)
            }
            if node.isLater { ring(context, rect.insetBy(dx: -3.5, dy: -3.5), Style.later.withAlphaComponent(max(alpha, 0.6)), 2.5) }
            if i == selectedIndex { ring(context, rect.insetBy(dx: -1.5, dy: -1.5), Theme.textNS, 2) }
            if lit, i == hover || highlight.wantsLabel(i, node: node, radius: radius) {
                labels.append(Label(index: i, center: center, radius: radius))
            }
        }
        return labels
    }

    private func ring(_ context: CGContext, _ rect: CGRect, _ color: NSColor, _ width: CGFloat) {
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)
        context.strokeEllipse(in: rect)
    }

    private func drawLabels(_ context: CGContext, _ labels: [Label], _ highlight: Highlight) {
        let selected = selectedIndex
        let ordered = labels.sorted { ($0.index == selected ? 1 : 0, $0.radius) > ($1.index == selected ? 1 : 0, $1.radius) }
        var taken: [CGRect] = []
        for label in ordered.prefix(160) {
            let node = nodes[label.index]
            let isSelected = label.index == selected
            let name = node.name.count > 46 ? String(node.name.prefix(45)) + "…" : node.name
            let text = NSAttributedString(
                string: name,
                attributes: [
                    .font: NSFont.systemFont(ofSize: isSelected ? 12 : 11, weight: isSelected || node.mark != nil ? .semibold : .regular),
                    .foregroundColor: Theme.textNS.withAlphaComponent(node.isFinished ? 0.55 : 0.9),
                ])
            let size = text.size()
            let rect = CGRect(
                x: label.center.x + label.radius + 4, y: label.center.y - size.height / 2, width: size.width, height: size.height)
            let mustShow = isSelected || label.index == hover
            if !mustShow, taken.contains(where: { $0.intersects(rect.insetBy(dx: -2, dy: -1)) }) { continue }
            taken.append(rect)
            Theme.paneNS.withAlphaComponent(0.75).setFill()
            context.fill(rect.insetBy(dx: -2, dy: 0))
            text.draw(at: rect.origin)
        }
    }
}
