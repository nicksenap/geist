import AppKit
import GeistCore

enum TimelineMetrics {
    static let gutter: CGFloat = 250
    static let header: CGFloat = 26
    static let row: CGFloat = 22
    static let bar: CGFloat = 18
    static let lane: CGFloat = 22
    static let section: CGFloat = 22
    static let sectionGap: CGFloat = 6
    static let labelBesideBarBelow = 400.0
    static let wideBar: CGFloat = 90
}

struct TimelineHit {
    var node: String?
    var row: Int?
}

final class TimelineView: NSView {
    private(set) var data = Timeline()
    private(set) var rows: [Timeline.Row] = []
    private(set) var lanes: [[Timeline.Bar]] = []
    private(set) var origin = 0.0
    private(set) var secondsPerPoint = 60.0
    private(set) var scrollY: CGFloat = 0
    private(set) var hoverRow: Int?
    private var userMoved = false
    private var fittedSize = CGSize.zero
    var selected: String? { didSet { needsDisplay = true } }
    var search = "" { didSet { filter() } }
    var kinds: Set<String>? { didSet { filter() } }
    var hideFinished = false { didSet { filter() } }
    var onlyLater = false { didSet { filter() } }
    var onSelect: ((String?) -> Void)?
    var onOpen: ((GraphNode) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("TimelineView is created in code") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        let options: NSTrackingArea.Options = [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: bounds, options: options, owner: self))
    }

    // MARK: data

    func setData(_ timeline: Timeline, refit: Bool) {
        data = timeline
        if refit { userMoved = false }
        if !userMoved { fit() }
        filter()
    }

    private func matchesSearch(_ name: String, _ id: String) -> Bool {
        search.isEmpty || name.lowercased().contains(search) || id.lowercased().contains(search)
    }

    private func isShown(_ node: GraphNode) -> Bool {
        if onlyLater { return node.isLater }
        if !node.isLater {
            if let kinds, !kinds.contains(node.kind) { return false }
            if hideFinished, node.isFinished { return false }
        }
        return matchesSearch(node.name, node.id)
    }

    private func filter() {
        rows = data.rows.filter { isShown($0.node) }
        let showSessions = !onlyLater && (kinds?.contains("session") ?? true)
        lanes = showSessions ? packed(data.sessions.filter { matchesSearch($0.title, $0.node ?? "") }) : []
        clampScroll()
        needsDisplay = true
    }

    private func packed(_ bars: [Timeline.Bar]) -> [[Timeline.Bar]] {
        var packed: [[Timeline.Bar]] = []
        var ends: [Double] = []
        for bar in bars {
            let end = occupiedUntil(bar)
            if let lane = ends.firstIndex(where: { $0 <= bar.start }) {
                packed[lane].append(bar)
                ends[lane] = end
            } else {
                packed.append([bar])
                ends.append(end)
            }
        }
        return packed
    }

    var labelsBesideBars: Bool { secondsPerPoint < TimelineMetrics.labelBesideBarBelow }

    private func occupiedUntil(_ bar: Timeline.Bar) -> Double {
        let width = max(CGFloat((bar.end - bar.start) / secondsPerPoint), 4)
        let hasSideLabel = width <= TimelineMetrics.wideBar && labelsBesideBars
        let label: CGFloat = hasSideLabel ? min(220, CGFloat(bar.title.count) * 6.2) + 8 : 0
        return bar.start + Double(width + label + 8) * secondsPerPoint
    }

    // MARK: geometry

    var plotWidth: CGFloat { bounds.width - TimelineMetrics.gutter }
    var plot: CGRect { CGRect(x: TimelineMetrics.gutter, y: 0, width: plotWidth, height: bounds.height) }

    var sessionsHeight: CGFloat {
        lanes.isEmpty ? 0 : TimelineMetrics.section + CGFloat(lanes.count) * TimelineMetrics.lane + TimelineMetrics.sectionGap
    }

    var episodesHeight: CGFloat {
        data.episodes.isEmpty ? 0 : TimelineMetrics.section + TimelineMetrics.lane + TimelineMetrics.sectionGap
    }

    var rowsTop: CGFloat { TimelineMetrics.header + sessionsHeight + episodesHeight + TimelineMetrics.section }
    private var contentHeight: CGFloat { rowsTop + CGFloat(rows.count) * TimelineMetrics.row + 12 }

    func x(_ time: Double) -> CGFloat { TimelineMetrics.gutter + CGFloat((time - origin) / secondsPerPoint) }
    func time(_ x: CGFloat) -> Double { origin + Double(x - TimelineMetrics.gutter) * secondsPerPoint }

    private func clampScroll() { scrollY = min(max(scrollY, 0), max(contentHeight - bounds.height, 0)) }

    func fitAll() {
        userMoved = false
        fit()
        filter()
    }

    private func fit() {
        fittedSize = bounds.size
        guard plotWidth > 40, data.until > data.since else { return }
        secondsPerPoint = (data.until - data.since) / Double(plotWidth - 24)
        origin = data.since - secondsPerPoint * 8
    }

    func refitIfResized() {
        guard bounds.size != fittedSize else { return }
        if userMoved { fittedSize = bounds.size } else { fit() }
        filter()
    }

    func reveal(_ id: String) {
        guard let i = rows.firstIndex(where: { $0.node.id == id }) else { return }
        let top = rowsTop + CGFloat(i) * TimelineMetrics.row - scrollY
        if top < TimelineMetrics.header + TimelineMetrics.section || top > bounds.height - TimelineMetrics.row {
            scrollY += top - bounds.height / 2
            clampScroll()
        }
        needsDisplay = true
    }

    // MARK: mouse

    private func hit(_ point: CGPoint) -> TimelineHit {
        guard point.y > TimelineMetrics.header else { return TimelineHit() }
        var y = TimelineMetrics.header - scrollY
        if !lanes.isEmpty {
            y += TimelineMetrics.section
            let lane = Int(((point.y - y) / TimelineMetrics.lane).rounded(.down))
            if point.y >= y, lanes.indices.contains(lane) { return TimelineHit(node: bar(in: lanes[lane], at: point.x)?.node) }
            y += CGFloat(lanes.count) * TimelineMetrics.lane + TimelineMetrics.sectionGap
        }
        y += episodesHeight + TimelineMetrics.section
        let row = Int(((point.y - y) / TimelineMetrics.row).rounded(.down))
        guard point.y >= y, rows.indices.contains(row) else { return TimelineHit() }
        return TimelineHit(node: rows[row].node.id, row: row)
    }

    private func bar(in lane: [Timeline.Bar], at px: CGFloat) -> Timeline.Bar? {
        guard px > TimelineMetrics.gutter else { return nil }
        return lane.last { px >= x($0.start) - 2 && px <= max(x($0.end), x($0.start) + 4) + 2 }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let under = hit(convert(event.locationInWindow, from: nil))
        if event.clickCount == 2, let row = under.row {
            onOpen?(rows[row].node)
        } else {
            onSelect?(under.node)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        setHover(hit(convert(event.locationInWindow, from: nil)).row)
    }

    override func mouseExited(with event: NSEvent) { setHover(nil) }

    private func setHover(_ row: Int?) {
        guard row != hoverRow else { return }
        hoverRow = row
        needsDisplay = true
    }

    private func zoom(by factor: Double, at px: CGFloat) {
        let anchorX = max(px, TimelineMetrics.gutter)
        let anchor = time(anchorX)
        userMoved = true
        secondsPerPoint = min(max(secondsPerPoint / factor, 0.5), 86400 * 2)
        origin = anchor - Double(anchorX - TimelineMetrics.gutter) * secondsPerPoint
        filter()
    }

    override func scrollWheel(with event: NSEvent) {
        let isTrackpad = event.hasPreciseScrollingDeltas
        let step: CGFloat = isTrackpad ? 1 : 10
        if event.modifierFlags.contains(.command) {
            let point = convert(event.locationInWindow, from: nil)
            zoom(by: pow(1.0025, Double(event.scrollingDeltaY * (isTrackpad ? 1 : 12))), at: point.x)
        } else {
            if event.scrollingDeltaX != 0 { userMoved = true }
            origin -= Double(event.scrollingDeltaX * step) * secondsPerPoint
            scrollY -= event.scrollingDeltaY * step
            clampScroll()
            needsDisplay = true
        }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + Double(event.magnification), at: convert(event.locationInWindow, from: nil).x)
    }

    func png() -> Data? {
        guard let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}
