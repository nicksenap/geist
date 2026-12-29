import AppKit
import Combine
import GeistCore

/// What the window shows: the graph for the chosen time range, the filters on it, and the selected node.
@MainActor
final class GraphModel: ObservableObject {
    let store: Store
    @Published var days: Double = 14 { didSet { if days != oldValue { reload(settle: true) } } }
    @Published var filter = Graph.Filter() { didSet { if filter != oldValue { apply(settle: false) } } }
    @Published var search = "" { didSet { view?.search = search.lowercased() } }
    @Published private(set) var graph = Graph()
    @Published private(set) var shown = Graph()
    @Published private(set) var detail: NodeDetail?
    @Published var capturing = false
    @Published var accessibility = AXElement.trusted
    weak var view: GraphView? { didSet { apply(settle: true) } }

    init(store: Store) {
        self.store = store
        filter.hideIsolated = true
        reload(settle: true)
    }

    /// Kinds present in the time range, with how many nodes each has, in legend order.
    var kinds: [(kind: String, label: String, count: Int)] {
        let counts = Dictionary(graph.nodes.map { ($0.kind, 1) }, uniquingKeysWith: +)
        return Style.kinds.compactMap { k in counts[k.kind].map { (k.kind, k.label, $0) } }
    }

    func reload(settle: Bool = false) {
        do { graph = try store.graph(since: Date().addingTimeInterval(-days * 86400)) } catch { Log.error("graph failed: \(error)", "ui") }
        apply(settle: settle)
        if let id = detail?.node.id { select(id, center: false) }
    }

    private func apply(settle: Bool) {
        shown = graph.filtered(filter)
        view?.setGraph(shown, settle: settle)
    }

    func select(_ id: String?, center: Bool = true) {
        detail = id.flatMap { try? store.nodeDetail(key: $0) }
        view?.selected = detail?.node.id
        if center, let id = detail?.node.id { view?.center(on: id) }
    }

    func toggleKind(_ kind: String) {
        var on = filter.kinds ?? Set(kinds.map(\.kind))
        if on.contains(kind) { on.remove(kind) } else { on.insert(kind) }
        filter.kinds = on.count == kinds.count ? nil : on
    }
    func isOn(_ kind: String) -> Bool { filter.kinds?.contains(kind) ?? true }

    func mark(_ id: String, _ mark: Mark?, note: String? = nil) {
        do { try store.setMark(key: id, mark, note: note) } catch { Log.error("mark failed: \(error)", "ui") }
        let wasSelected = detail?.node.id == id
        reload()
        if wasSelected { select(mark == .hidden ? nil : id, center: false) }
    }

    func open(_ node: GraphNode) {
        if let u = node.url.flatMap(URL.init(string:)) { NSWorkspace.shared.open(u) }
        else if node.kind == "session", let d = try? store.nodeDetail(key: node.id), let p = d.path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
    }
}
