import AppKit
import GeistCore

/// Activity over time. Agent sessions are bars at the top, screen episodes a strip below them, then one row per
/// entity with a dot for each sighting. Scroll sideways to move through time, up and down through rows; pinch or
/// ⌘-scroll to zoom time around the pointer; click a bar or a row to select it.
final class TimelineView: NSView {
    private var data = Timeline()
    private var rows: [Timeline.Row] = []
    private var lanes: [[Timeline.Bar]] = []          // sessions packed so that bars in one lane do not overlap
    var selected: String? { didSet { needsDisplay = true } }
    var search = "" { didSet { filter() } }
    var kinds: Set<String>? { didSet { filter() } }
    var hideFinished = false { didSet { filter() } }
    var onlyLater = false { didSet { filter() } }
    var onSelect: ((String?) -> Void)?
    var onOpen: ((GraphNode) -> Void)?

    private var t0 = 0.0                              // time at the left edge of the plot
    private var secondsPerPoint = 60.0
    private var scrollY: CGFloat = 0
    private var hoverRow: Int?
    private var fitted = false
    private let gutter: CGFloat = 250, header: CGFloat = 26, rowH: CGFloat = 22, barH: CGFloat = 18, laneH: CGFloat = 22, sectionH: CGFloat = 22

    override init(frame: NSRect) { super.init(frame: frame); clipsToBounds = true }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    func setData(_ d: Timeline, refit: Bool) {
        data = d
        if refit { fitted = false }
        filter()
    }

    private func filter() {
        let showSessions = kinds?.contains("session") ?? true
        func matches(_ name: String, _ id: String) -> Bool { search.isEmpty || name.lowercased().contains(search) || id.lowercased().contains(search) }
        rows = data.rows.filter { r in
            if onlyLater { return r.node.mark == Mark.later.rawValue }
            if r.node.mark == Mark.later.rawValue { return matches(r.node.name, r.node.id) }
            if let k = kinds, !k.contains(r.node.kind) { return false }
            if hideFinished, r.node.state == "merged" || r.node.state == "closed" { return false }
            return matches(r.node.name, r.node.id)
        }
        lanes = []
        if showSessions, !onlyLater {
            var laneEnds: [Double] = []
            for b in data.sessions where matches(b.title, b.node ?? "") {
                let end = occupiedUntil(b)
                if let i = laneEnds.firstIndex(where: { $0 <= b.start }) {
                    lanes[i].append(b); laneEnds[i] = end
                } else {
                    lanes.append([b]); laneEnds.append(end)
                }
            }
        }
        if !fitted, plotWidth > 0 { fit() }
        clampScroll(); needsDisplay = true
    }

    private var labelsBesideBars: Bool { secondsPerPoint < 400 }

    private func occupiedUntil(_ b: Timeline.Bar) -> Double {
        let width = max(CGFloat((b.end - b.start) / secondsPerPoint), 4)
        let label: CGFloat = width > 90 || !labelsBesideBars ? 0 : min(220, CGFloat(b.title.count) * 6.2) + 8
        return b.start + Double(width + label + 8) * secondsPerPoint
    }

    private var plotWidth: CGFloat { bounds.width - gutter }
    private var sessionsHeight: CGFloat { lanes.isEmpty ? 0 : sectionH + CGFloat(lanes.count) * laneH + 6 }
    private var episodesHeight: CGFloat { data.episodes.isEmpty ? 0 : sectionH + laneH + 6 }
    private var rowsTop: CGFloat { header + sessionsHeight + episodesHeight + sectionH }
    private var contentHeight: CGFloat { rowsTop + CGFloat(rows.count) * rowH + 12 }

    /// Show the whole range.
    func fit() {
        guard plotWidth > 40, data.until > data.since else { return }
        secondsPerPoint = (data.until - data.since) / Double(plotWidth - 24)
        t0 = data.since - secondsPerPoint * 8
        fitted = true
        let s = search; search = s      // repack lanes for the new scale
    }

    override func setFrameSize(_ newSize: NSSize) {
        let had = fitted && bounds.width > 0
        super.setFrameSize(newSize)
        if !had { fit() }
        clampScroll()
    }

    private func x(_ t: Double) -> CGFloat { gutter + CGFloat((t - t0) / secondsPerPoint) }
    private func time(_ x: CGFloat) -> Double { t0 + Double(x - gutter) * secondsPerPoint }
    private func clampScroll() { scrollY = min(max(scrollY, 0), max(contentHeight - bounds.height, 0)) }

    // MARK: drawing

    private static let dayFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE d MMM"; return f }()
    private static let hourFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()

    private func text(_ s: String, _ color: NSColor, size: CGFloat = 11, weight: NSFont.Weight = .regular) -> NSAttributedString {
        let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: p])
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        Theme.paneNS.setFill(); ctx.fill(bounds)
        let ink = Theme.textNS, dim = Theme.secondaryNS, line = Theme.strokeNS
        let plot = CGRect(x: gutter, y: 0, width: plotWidth, height: bounds.height)

        // time grid: days always, hours once a day is wide enough
        let cal = Calendar.current
        let dayWidth = CGFloat(86400 / secondsPerPoint)
        var day = cal.startOfDay(for: Date(timeIntervalSince1970: time(gutter)))
        let labelEvery = max(1, Int((70 / dayWidth).rounded(.up)))
        var n = 0
        while x(day.timeIntervalSince1970) < bounds.width {
            let dx = x(day.timeIntervalSince1970)
            if dx >= gutter {
                ctx.setStrokeColor(line.cgColor); ctx.setLineWidth(1)
                ctx.move(to: CGPoint(x: dx.rounded() + 0.5, y: 0)); ctx.addLine(to: CGPoint(x: dx.rounded() + 0.5, y: bounds.height)); ctx.strokePath()
            }
            if n % labelEvery == 0, dx + 4 > gutter - 60 {
                ctx.saveGState(); ctx.clip(to: plot)
                text(Self.dayFormat.string(from: day), dim).draw(at: CGPoint(x: max(dx, gutter) + 5, y: 6))
                ctx.restoreGState()
            }
            if dayWidth > 420 {
                let step = dayWidth > 1600 ? 1 : (dayWidth > 800 ? 3 : 6)
                for h in stride(from: step, to: 24, by: step) {
                    let hx = x(day.timeIntervalSince1970 + Double(h) * 3600)
                    guard hx > gutter, hx < bounds.width else { continue }
                    ctx.setStrokeColor(line.withAlphaComponent(0.045).cgColor)
                    ctx.move(to: CGPoint(x: hx.rounded() + 0.5, y: header)); ctx.addLine(to: CGPoint(x: hx.rounded() + 0.5, y: bounds.height)); ctx.strokePath()
                    text(String(format: "%02d:00", h), dim.withAlphaComponent(0.7), size: 10).draw(at: CGPoint(x: hx + 4, y: 8))
                }
            }
            day = cal.date(byAdding: .day, value: 1, to: day)!; n += 1
        }
        let nowX = x(Date().timeIntervalSince1970)
        if nowX > gutter, nowX < bounds.width {
            ctx.setStrokeColor(NSColor.systemRed.withAlphaComponent(0.7).cgColor); ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: nowX, y: header)); ctx.addLine(to: CGPoint(x: nowX, y: bounds.height)); ctx.strokePath()
        }

        ctx.saveGState(); ctx.clip(to: CGRect(x: 0, y: header, width: bounds.width, height: bounds.height - header))
        var y = header - scrollY
        func section(_ title: String, _ count: Int) {
            text("\(title)  \(count)", dim, size: 11, weight: .medium).draw(at: CGPoint(x: 12, y: y + 5)); y += sectionH
        }
        func bar(_ b: Timeline.Bar, _ color: NSColor, at y: CGFloat) {
            let x0 = x(b.start), x1 = max(x(b.end), x0 + 4)
            guard x1 > gutter, x0 < bounds.width else { return }
            let r = CGRect(x: x0, y: y + (laneH - barH) / 2, width: x1 - x0, height: barH)
            let on = b.node != nil && b.node == selected
            ctx.saveGState(); ctx.clip(to: plot)
            ctx.setFillColor(color.withAlphaComponent(on ? 1 : 0.55).cgColor)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(4, r.width / 2), cornerHeight: 4, transform: nil)); ctx.fillPath()
            if on { ctx.setStrokeColor(ink.cgColor); ctx.setLineWidth(1.5); ctx.addPath(CGPath(roundedRect: r.insetBy(dx: -1, dy: -1), cornerWidth: 5, cornerHeight: 5, transform: nil)); ctx.strokePath() }
            // the title sits inside a long bar, or after a short one when the next bar leaves room
            let label = text(b.title, r.width > 90 ? .white : ink.withAlphaComponent(0.85))
            if r.width > 90 { label.draw(in: CGRect(x: max(r.minX, gutter) + 6, y: r.minY + 2, width: r.maxX - max(r.minX, gutter) - 10, height: 14)) }
            else if labelsBesideBars { label.draw(in: CGRect(x: r.maxX + 5, y: r.minY + 2, width: 220, height: 14)) }
            ctx.restoreGState()
        }
        if !lanes.isEmpty {
            section("Agent sessions", lanes.reduce(0) { $0 + $1.count })
            for lane in lanes { if y > -laneH, y < bounds.height { for b in lane { bar(b, Style.color("session"), at: y) } }; y += laneH }
            y += 6
        }
        if !data.episodes.isEmpty {
            section("On screen", data.episodes.count)
            for b in data.episodes { bar(b, NSColor.systemGray, at: y) }
            y += laneH + 6
        }
        section("Seen", rows.count)
        let sel = selected
        for (i, r) in rows.enumerated() {
            let ry = y + CGFloat(i) * rowH
            guard ry > header - rowH, ry < bounds.height else { continue }
            let on = r.node.id == sel
            if on || i == hoverRow { (on ? Theme.selectedNS : Theme.hoverNS).setFill(); ctx.fill(CGRect(x: 4, y: ry, width: bounds.width - 8, height: rowH)) }
            let c = Style.color(r.node.kind), finished = r.node.state == "merged" || r.node.state == "closed"
            ctx.setFillColor(c.withAlphaComponent(finished ? 0.45 : 1).cgColor); ctx.fillEllipse(in: CGRect(x: 12, y: ry + rowH / 2 - 4, width: 8, height: 8))
            if r.node.mark == Mark.later.rawValue { ctx.setStrokeColor(Style.later.cgColor); ctx.setLineWidth(1.5); ctx.strokeEllipse(in: CGRect(x: 9.5, y: ry + rowH / 2 - 6.5, width: 13, height: 13)) }
            text(r.node.name, ink.withAlphaComponent(finished ? 0.55 : 0.95), size: 12, weight: on ? .semibold : .regular).draw(in: CGRect(x: 28, y: ry + 3, width: gutter - 36, height: 16))
            ctx.saveGState(); ctx.clip(to: plot)
            if let a = r.times.first, let b = r.times.last, b > a {
                ctx.setStrokeColor(c.withAlphaComponent(0.28).cgColor); ctx.setLineWidth(2)
                ctx.move(to: CGPoint(x: x(a), y: ry + rowH / 2)); ctx.addLine(to: CGPoint(x: x(b), y: ry + rowH / 2)); ctx.strokePath()
            }
            ctx.setFillColor(c.withAlphaComponent(finished ? 0.55 : 0.95).cgColor)
            for t in r.times { let dx = x(t); if dx > gutter - 4, dx < bounds.width + 4 { ctx.fillEllipse(in: CGRect(x: dx - 3, y: ry + rowH / 2 - 3, width: 6, height: 6)) } }
            ctx.restoreGState()
        }
        ctx.restoreGState()
        ctx.setStrokeColor(line.cgColor); ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: gutter + 0.5, y: 0)); ctx.addLine(to: CGPoint(x: gutter + 0.5, y: bounds.height))
        ctx.move(to: CGPoint(x: 0, y: header + 0.5)); ctx.addLine(to: CGPoint(x: bounds.width, y: header + 0.5)); ctx.strokePath()
    }

    // MARK: mouse

    /// What is under a point: a session bar's node, an entity row, or nothing.
    private func hit(_ p: CGPoint) -> (node: String?, row: Int?) {
        guard p.y > header else { return (nil, nil) }
        var y = header - scrollY
        if !lanes.isEmpty {
            y += sectionH
            for lane in lanes {
                if p.y >= y, p.y < y + laneH, p.x > gutter { return (lane.last(where: { p.x >= x($0.start) - 2 && p.x <= max(x($0.end), x($0.start) + 4) + 2 })?.node, nil) }
                y += laneH
            }
            y += 6
        }
        y += episodesHeight + sectionH
        let i = Int(((p.y - y) / rowH).rounded(.down))
        return p.y >= y && rows.indices.contains(i) ? (rows[i].node.id, i) : (nil, nil)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let h = hit(convert(event.locationInWindow, from: nil))
        if event.clickCount == 2, let i = h.row { onOpen?(rows[i].node); return }
        onSelect?(h.node)
    }

    override func mouseMoved(with event: NSEvent) {
        let r = hit(convert(event.locationInWindow, from: nil)).row
        if r != hoverRow { hoverRow = r; needsDisplay = true }
    }
    override func mouseExited(with event: NSEvent) { if hoverRow != nil { hoverRow = nil; needsDisplay = true } }

    private func zoom(by factor: Double, at px: CGFloat) {
        let t = time(max(px, gutter))
        secondsPerPoint = min(max(secondsPerPoint / factor, 0.5), 86400 * 2)
        t0 = t - Double(max(px, gutter) - gutter) * secondsPerPoint
        let s = search; search = s
    }

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || (!event.hasPreciseScrollingDeltas && event.modifierFlags.contains(.option)) {
            zoom(by: pow(1.0025, Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 1 : 12)), at: p.x)
        } else {
            let k: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
            t0 -= Double(event.scrollingDeltaX * k) * secondsPerPoint
            scrollY -= event.scrollingDeltaY * k; clampScroll(); needsDisplay = true
        }
    }
    override func magnify(with event: NSEvent) { zoom(by: 1 + Double(event.magnification), at: convert(event.locationInWindow, from: nil).x) }

    /// Scroll so a row is visible.
    func reveal(_ id: String) {
        guard let i = rows.firstIndex(where: { $0.node.id == id }) else { return }
        let top = rowsTop + CGFloat(i) * rowH
        if top - scrollY < header + sectionH || top - scrollY > bounds.height - rowH { scrollY = top - bounds.height / 2; clampScroll() }
        needsDisplay = true
    }

    func png() -> Data? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
