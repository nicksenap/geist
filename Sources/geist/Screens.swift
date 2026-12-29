import AppKit
import GeistCore
import SwiftUI

struct GraphCanvas: NSViewRepresentable {
    @ObservedObject var model: GraphModel
    func makeNSView(context: Context) -> GraphView {
        let view = GraphView()
        view.onSelect = { [weak model] id in model?.select(id, center: false) }
        view.onOpen = { [weak model] node in model?.open(node) }
        view.search = model.search.lowercased()
        model.view = view
        return view
    }
    func updateNSView(_ view: GraphView, context: Context) {}
}

struct TimelineCanvas: NSViewRepresentable {
    @ObservedObject var model: GraphModel
    func makeNSView(context: Context) -> TimelineView {
        let view = TimelineView()
        view.onSelect = { [weak model] id in model?.select(id, center: false) }
        view.onOpen = { [weak model] node in model?.open(node) }
        view.search = model.search.lowercased()
        view.selected = model.detail?.node.id
        model.timelineView = view
        return view
    }
    func updateNSView(_ view: TimelineView, context: Context) {}
}

struct RootView: View {
    @ObservedObject var model: GraphModel
    let actions: AppActions
    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model, actions: actions).frame(width: Theme.sidebarWidth)
            Pane(model: model).padding([.top, .bottom, .trailing], 8)
        }
        .background(Theme.canvas)
        .ignoresSafeArea()
        .frame(minWidth: 860, minHeight: 540)
    }
}

struct AppActions {
    let refresh: () -> Void
    let togglePause: () -> Void
    let grantAccessibility: () -> Void
    let setAppearance: @MainActor (Appearance) -> Void
}

struct AppearanceMenu: View {
    @ObservedObject var model: GraphModel
    let actions: AppActions
    var body: some View {
        Menu {
            Picker("Appearance", selection: Binding(get: { model.appearance }, set: { actions.setAppearance($0) })) {
                ForEach(Appearance.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: model.appearance.symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondary)
                .frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Appearance: \(model.appearance.title)")
    }
}

struct Sidebar: View {
    @ObservedObject var model: GraphModel
    let actions: AppActions
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Spacer()
                AppearanceMenu(model: model, actions: actions)
                IconButton(symbol: "arrow.clockwise", help: "Read sessions, history and GitHub now", action: actions.refresh)
            }
            .frame(height: Theme.titlebar).padding(.trailing, 8)
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(ViewMode.allCases, id: \.self) { mode in
                        SidebarRow(title: mode.title, selected: model.mode == mode) {
                            Image(systemName: mode.symbol).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                        } action: {
                            model.mode = mode
                        }
                    }
                    SectionHeader(title: "Show")
                    ForEach(model.kinds) { kind in
                        SidebarRow(title: kind.label, detail: "\(kind.count)", dimmed: !model.isOn(kind.kind)) {
                            RoundedRectangle(cornerRadius: kind.kind == "session" ? 2 : 5)
                                .fill(Color(nsColor: Style.color(kind.kind))).frame(width: 10, height: 10)
                        } action: {
                            model.toggleKind(kind.kind)
                        }
                    }
                    SectionHeader(title: "Filter")
                    FilterRow(title: "Hide finished", isOn: $model.filter.hideFinished)
                    FilterRow(title: "Only revisit later", isOn: $model.filter.onlyLater)
                    if model.mode == .graph { FilterRow(title: "Hide unlinked", isOn: $model.filter.hideIsolated) }
                    LaterList(model: model)
                    HiddenList(model: model)
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
            CaptureStatus(model: model, actions: actions)
        }
    }
}

struct FilterRow: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        SidebarRow(title: title) {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle").font(.system(size: 12))
                .foregroundStyle(isOn ? Color.accentColor : Theme.secondary)
        } action: {
            isOn.toggle()
        }
    }
}

struct LaterList: View {
    @ObservedObject var model: GraphModel
    var body: some View {
        if !model.later.isEmpty {
            SectionHeader(title: "Revisit later")
            ForEach(model.later, id: \.id) { node in
                SidebarRow(title: node.name, selected: model.detail?.node.id == node.id) {
                    Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(Color(nsColor: Style.later))
                } action: {
                    model.select(node.id)
                }
                .help(node.note ?? node.name)
            }
        }
    }
}

struct HiddenList: View {
    @ObservedObject var model: GraphModel
    var body: some View {
        if !model.graph.hidden.isEmpty {
            SectionHeader(title: "Hidden")
            ForEach(model.graph.hidden, id: \.id) { node in
                SidebarRow(title: node.name, dimmed: true) {
                    Image(systemName: "eye.slash").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                } action: {
                    model.mark(node.id, nil)
                }
                .help("Show again")
            }
        }
    }
}

struct CaptureStatus: View {
    @ObservedObject var model: GraphModel
    let actions: AppActions
    private var title: String {
        if !model.accessibility { return "Needs Accessibility" }
        return model.capturing ? "Capturing" : "Capture paused"
    }
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(model.capturing ? Color.green : Color.orange).frame(width: 7, height: 7)
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.secondary)
            Spacer()
            if !model.accessibility {
                IconButton(
                    symbol: "lock.open", help: "Grant Accessibility so the screen can be captured", action: actions.grantAccessibility)
            } else {
                IconButton(
                    symbol: model.capturing ? "pause.fill" : "play.fill",
                    help: model.capturing ? "Pause capture" : "Resume capture",
                    action: actions.togglePause)
            }
        }
        .padding(.leading, 16).padding(.trailing, 8).frame(height: 36)
    }
}

struct Pane: View {
    @ObservedObject var model: GraphModel
    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(model: model)
            Theme.stroke.frame(height: 1)
            HStack(spacing: 0) {
                ZStack {
                    switch model.mode {
                    case .graph: GraphCanvas(model: model)
                    case .timeline: TimelineCanvas(model: model)
                    }
                    if model.mode == .graph, model.shown.nodes.isEmpty { EmptyState(model: model) }
                }
                if let detail = model.detail {
                    Theme.stroke.frame(width: 1)
                    DetailPanel(model: model, detail: detail).frame(width: 330)
                }
            }
        }
        .background(Theme.pane)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.stroke))
    }
}

struct PaneHeader: View {
    @ObservedObject var model: GraphModel
    static let ranges: [(String, Double)] = [("1d", 1), ("3d", 3), ("7d", 7), ("14d", 14), ("30d", 30), ("90d", 90)]
    var body: some View {
        HStack(spacing: 12) {
            Text(model.mode.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            HStack(spacing: 1) {
                ForEach(Self.ranges, id: \.1) { range in
                    Button(range.0) { model.days = range.1 }
                        .buttonStyle(RangeButtonStyle(selected: model.days == range.1))
                }
            }
            .padding(2).background(Theme.raised, in: RoundedRectangle(cornerRadius: 7))
            SearchField(text: $model.search)
            Spacer()
            Text(model.summary).font(.system(size: 12)).foregroundStyle(Theme.secondary).monospacedDigit().lineLimit(1)
            if model.mode == .graph { HandButton(hands: model.hands) }
            IconButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Fit everything in view") { model.fit() }
        }
        .padding(.horizontal, 12).frame(height: 40)
    }
}

struct RangeButtonStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Theme.text : Theme.secondary)
            .frame(width: 36, height: 22)
            .background(selected ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
    }
}

struct SearchField: View {
    @Binding var text: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.secondary)
            TextField("Search", text: $text).textFieldStyle(.plain).font(.system(size: 12))
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.secondary)
            }
        }
        .padding(.horizontal, 8).frame(height: 26).frame(minWidth: 120, maxWidth: 240)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 7))
    }
}

struct EmptyState: View {
    @ObservedObject var model: GraphModel
    private var empty: Bool { model.graph.nodes.isEmpty }
    var body: some View {
        VStack(spacing: 6) {
            Text(empty ? "Nothing seen in this time range yet" : "Nothing matches these filters")
                .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
            Text(empty ? "Sessions and browser history are read every two minutes." : "Widen the time range or switch a filter off.")
                .font(.system(size: 12)).foregroundStyle(Theme.secondary)
        }
    }
}
