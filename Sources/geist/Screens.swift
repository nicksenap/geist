import AppKit
import GeistCore
import SwiftUI

struct GraphCanvas: NSViewRepresentable {
    @ObservedObject var model: GraphModel
    func makeNSView(context: Context) -> GraphView {
        let v = GraphView()
        v.onSelect = { [weak model] id in model?.select(id, center: false) }
        v.onOpen = { [weak model] n in model?.open(n) }
        model.view = v
        return v
    }
    func updateNSView(_ v: GraphView, context: Context) {}
}

struct RootView: View {
    @ObservedObject var model: GraphModel
    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model)
            Divider()
            HStack(spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    GraphCanvas(model: model)
                    if model.shown.nodes.isEmpty { EmptyState(model: model).frame(maxWidth: .infinity, maxHeight: .infinity) }
                    Legend(model: model).padding(10)
                }
                if let d = model.detail {
                    Divider()
                    DetailPanel(model: model, detail: d).frame(width: 340)
                }
            }
        }
        .frame(minWidth: 760, minHeight: 520)
    }
}

struct TopBar: View {
    @ObservedObject var model: GraphModel
    static let ranges: [(String, Double)] = [("1d", 1), ("3d", 3), ("7d", 7), ("14d", 14), ("30d", 30), ("90d", 90)]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Picker("", selection: $model.days) { ForEach(Self.ranges, id: \.1) { Text($0.0).tag($0.1) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 250)
                TextField("Search", text: $model.search).textFieldStyle(.roundedBorder).frame(minWidth: 120, maxWidth: 260)
                Spacer()
                Text("\(model.shown.nodes.count) nodes · \(model.shown.edges.count) links").foregroundStyle(.secondary).monospacedDigit()
                Label(model.capturing ? "Capturing" : "Not capturing", systemImage: model.capturing ? "record.circle" : "pause.circle")
                    .foregroundStyle(model.capturing ? .green : .orange)
                    .help(model.capturing ? "Recording what is on screen" : (model.accessibility ? "Capture is paused" : "Grant Accessibility to capture the screen: menu bar → Geist"))
                Button("Fit") { model.view?.fitAll() }
            }
            HStack(spacing: 14) {
                Toggle("Hide finished", isOn: $model.filter.hideFinished).help("Hide merged and closed pull requests and issues")
                Toggle("Only revisit-later", isOn: $model.filter.onlyLater).help("Show what you marked and what it connects to")
                Toggle("Hide unlinked", isOn: $model.filter.hideIsolated).help("Hide nodes with no connection")
                Spacer()
                if !model.graph.hidden.isEmpty {
                    Menu("Hidden (\(model.graph.hidden.count))") {
                        ForEach(model.graph.hidden, id: \.id) { n in Button("Show \(n.name)") { model.mark(n.id, nil) } }
                    }.fixedSize()
                }
            }
        }
        .lineLimit(1).fixedSize(horizontal: false, vertical: true)
        .toggleStyle(.checkbox).padding(.horizontal, 12).padding(.vertical, 8)
    }
}

struct Legend: View {
    @ObservedObject var model: GraphModel
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(model.kinds, id: \.kind) { k in
                Button { model.toggleKind(k.kind) } label: {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: k.kind == "session" ? 2 : 5).fill(Color(nsColor: Style.color(k.kind))).frame(width: 10, height: 10)
                        Text(k.label); Text("\(k.count)").foregroundStyle(.secondary).monospacedDigit()
                    }.opacity(model.isOn(k.kind) ? 1 : 0.35)
                }.buttonStyle(.plain).help("Show or hide \(k.label.lowercased())")
            }
        }
        .font(.callout).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct EmptyState: View {
    @ObservedObject var model: GraphModel
    var body: some View {
        VStack(spacing: 8) {
            Text(model.graph.nodes.isEmpty ? "Nothing seen in this time range yet" : "Nothing matches these filters").font(.title3)
            Text(model.graph.nodes.isEmpty ? "Agent sessions are read every two minutes; the screen is captured once Accessibility is granted." : "Widen the time range or switch a filter off.")
                .foregroundStyle(.secondary)
        }
    }
}

struct DetailPanel: View {
    @ObservedObject var model: GraphModel
    let detail: NodeDetail
    @State private var note = ""
    static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "d MMM HH:mm"; return f }()
    private var node: GraphNode { detail.node }
    private var later: Bool { node.mark == Mark.later.rawValue }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle().fill(Color(nsColor: Style.color(node.kind))).frame(width: 10, height: 10)
                Text(Style.kinds.first { $0.kind == node.kind }?.label ?? node.kind).foregroundStyle(.secondary)
                if let s = node.state { Text(s).font(.caption).padding(.horizontal, 6).padding(.vertical, 1).background(.quaternary, in: Capsule()) }
                Spacer()
                Button { model.select(nil) } label: { Image(systemName: "xmark") }.buttonStyle(.plain).help("Close")
            }
            Text(node.name).font(.headline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(node.id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
            if let cwd = detail.cwd { Text(cwd).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2) }
            HStack {
                if node.url != nil { Button("Open") { model.open(node) } }
                else if node.kind == "session" { Button("Show file") { model.open(node) } }
                Button(later ? "Marked: revisit later" : "Revisit later") { model.mark(node.id, later ? nil : .later, note: note.isEmpty ? nil : note) }
                    .tint(later ? .yellow : nil)
                Button("Hide") { model.mark(node.id, .hidden) }.help("Remove from the graph; bring back from Hidden in the top bar")
            }
            if later {
                TextField("Why come back to this?", text: $note).textFieldStyle(.roundedBorder)
                    .onSubmit { model.mark(node.id, .later, note: note.isEmpty ? nil : note) }
            }
            Divider()
            Text(node.kind == "session" ? "Wrote about" : "Seen in").font(.subheadline).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(detail.sightings.enumerated()), id: \.offset) { _, s in
                        Button {
                            if let n = s.node { model.select(n) } else if let u = s.url.flatMap(URL.init(string:)) { NSWorkspace.shared.open(u) }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(Self.time.string(from: Date(timeIntervalSince1970: s.ts))).font(.caption).foregroundStyle(.secondary)
                                    Text(s.kind == "session" && node.kind != "session" ? "agent session" : (node.kind == "session" ? "" : s.kind)).font(.caption).foregroundStyle(.tertiary)
                                }
                                Text(s.title.isEmpty ? "(untitled)" : s.title).lineLimit(2)
                                if let c = s.context, !c.isEmpty, c != s.title { Text(c).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if detail.sightings.isEmpty { Text("No sightings recorded.").foregroundStyle(.secondary) }
                }
            }
        }
        .padding(12)
        .onAppear { note = node.note ?? "" }
        .onChange(of: node.id) { note = node.note ?? "" }
    }
}
