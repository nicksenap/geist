import AppKit
import Combine
import GeistCore

enum ViewMode: String, CaseIterable {
    case graph, timeline
    var title: String { self == .graph ? "Graph" : "Timeline" }
    var symbol: String { self == .graph ? "point.3.connected.trianglepath.dotted" : "chart.bar.xaxis" }
}

struct KindCount: Identifiable {
    let kind: String
    let label: String
    let count: Int
    var id: String { kind }
}

@MainActor
final class GraphModel: ObservableObject {
    let store: Store
    let hands = HandControl()
    @Published var mode = ViewMode.graph {
        didSet {
            guard mode != oldValue else { return }
            hands.isGraphShown = mode == .graph
            reload(settle: true)
        }
    }
    @Published var days: Double = 14 { didSet { if days != oldValue { reload(settle: true) } } }
    @Published var filter = Graph.Filter() { didSet { if filter != oldValue { apply(settle: false) } } }
    @Published var search = "" { didSet { applySearch() } }
    @Published private(set) var graph = Graph()
    @Published private(set) var shown = Graph()
    @Published private(set) var timeline = Timeline()
    @Published private(set) var detail: NodeDetail?
    @Published var capturing = false
    @Published var appearance = Appearance.system
    @Published var accessibility = AXElement.trusted
    weak var view: GraphView? {
        didSet {
            hands.view = view
            apply(settle: true)
        }
    }
    weak var timelineView: TimelineView? { didSet { applyTimeline(refit: true) } }

    init(store: Store) {
        self.store = store
        filter.hideIsolated = true
        reload(settle: true)
    }

    var kinds: [KindCount] {
        let nodes = mode == .graph ? graph.nodes : timeline.rows.map(\.node)
        var counts = Dictionary(nodes.map { ($0.kind, 1) }, uniquingKeysWith: +)
        if mode == .timeline, !timeline.sessions.isEmpty { counts["session"] = timeline.sessions.count }
        return Style.kinds.compactMap { k in counts[k.kind].map { KindCount(kind: k.kind, label: k.label, count: $0) } }
    }

    var later: [GraphNode] { graph.nodes.filter { $0.mark == Mark.later.rawValue } }

    var captureTitle: String {
        if !accessibility { return "Needs Accessibility" }
        return capturing ? "Capturing" : "Capture paused"
    }

    var summary: String {
        switch mode {
        case .graph: "\(shown.nodes.count) nodes · \(shown.edges.count) links"
        case .timeline: "\(timeline.sessions.count) sessions · \(timeline.rows.count) items"
        }
    }

    func reload(settle: Bool = false) {
        let since = Date().addingTimeInterval(-days * 86400)
        do {
            graph = try store.graph(since: since)
            if mode == .timeline { timeline = try store.timeline(since: since) }
        } catch {
            Log.error("reload failed: \(error)", "ui")
        }
        apply(settle: settle)
        applyTimeline(refit: settle)
        if let id = detail?.node.id { select(id, center: false) }
    }

    private func apply(settle: Bool) {
        shown = graph.filtered(filter)
        view?.setGraph(shown, settle: settle)
        applyTimeline(refit: false)
    }

    private func applyTimeline(refit: Bool) {
        guard let v = timelineView else { return }
        v.kinds = filter.kinds
        v.hideFinished = filter.hideFinished
        v.onlyLater = filter.onlyLater
        v.setData(timeline, refit: refit)
    }

    private func applySearch() {
        view?.search = search.lowercased()
        timelineView?.search = search.lowercased()
    }

    func select(_ id: String?, center: Bool = true) {
        detail = id.flatMap { try? store.nodeDetail(key: $0) }
        let selected = detail?.node.id
        view?.selected = selected
        timelineView?.selected = selected
        guard center, let selected else { return }
        view?.center(on: selected)
        timelineView?.reveal(selected)
    }

    func toggleKind(_ kind: String) {
        var on = filter.kinds ?? Set(Style.kinds.map(\.kind))
        if on.contains(kind) { on.remove(kind) } else { on.insert(kind) }
        filter.kinds = on.count == Style.kinds.count ? nil : on
    }

    func isOn(_ kind: String) -> Bool { filter.kinds?.contains(kind) ?? true }

    func mark(_ id: String, _ mark: Mark?, note: String? = nil) {
        do { try store.setMark(key: id, mark, note: note) } catch { Log.error("mark failed: \(error)", "ui") }
        let wasSelected = detail?.node.id == id
        reload()
        if wasSelected { select(mark == .hidden ? nil : id, center: false) }
    }

    func open(_ node: GraphNode) {
        if let url = node.url.flatMap(URL.init(string:)) {
            NSWorkspace.shared.open(url)
        } else if node.kind == "session", let path = (try? store.nodeDetail(key: node.id))?.path {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    func fit() {
        if mode == .graph { view?.fitAll() } else { timelineView?.fitAll() }
    }
}
