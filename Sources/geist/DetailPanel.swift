import AppKit
import GeistCore
import SwiftUI

struct DetailPanel: View {
    @ObservedObject var model: GraphModel
    let detail: NodeDetail
    @State private var note = ""
    private var node: GraphNode { detail.node }
    private var later: Bool { node.mark == Mark.later.rawValue }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeader(node: node) { model.select(nil) }
            Text(node.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(detail.cwd ?? node.id).font(.system(size: 11)).foregroundStyle(Theme.secondary).textSelection(.enabled).lineLimit(2)
            actions
            if later {
                TextField("Why come back to this?", text: $note).textFieldStyle(.plain).font(.system(size: 12))
                    .padding(.horizontal, 8).frame(height: 26).background(Theme.raised, in: RoundedRectangle(cornerRadius: 6))
                    .onSubmit { model.mark(node.id, .later, note: note.isEmpty ? nil : note) }
            }
            Theme.stroke.frame(height: 1)
            Text(node.kind == "session" ? "Wrote about" : "Seen in").font(.system(size: 11, weight: .medium)).foregroundStyle(
                Theme.secondary)
            SightingList(model: model, detail: detail)
        }
        .padding(12)
        .onAppear { note = node.note ?? "" }
        .onChange(of: node.id) { note = node.note ?? "" }
    }

    private var actions: some View {
        HStack(spacing: 6) {
            if node.url != nil {
                Button("Open") { model.open(node) }.buttonStyle(PillButtonStyle())
            } else if node.kind == "session" {
                Button("Show file") { model.open(node) }.buttonStyle(PillButtonStyle())
            }
            Button(later ? "Revisiting later" : "Revisit later") {
                model.mark(node.id, later ? nil : .later, note: note.isEmpty ? nil : note)
            }
            .buttonStyle(PillButtonStyle(active: later))
            Button("Hide") { model.mark(node.id, .hidden) }.buttonStyle(PillButtonStyle())
                .help("Remove from the graph; bring back from Hidden in the sidebar")
        }
    }
}

struct DetailHeader: View {
    let node: GraphNode
    let close: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Color(nsColor: Style.color(node.kind))).frame(width: 9, height: 9)
            Text(Style.kinds.first { $0.kind == node.kind }?.label ?? node.kind).font(.system(size: 12)).foregroundStyle(Theme.secondary)
            if let state = node.state {
                Text(state).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1).background(Theme.raised, in: Capsule())
            }
            Spacer()
            IconButton(symbol: "xmark", help: "Close", action: close)
        }
    }
}

struct SightingList: View {
    @ObservedObject var model: GraphModel
    let detail: NodeDetail
    static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM HH:mm"
        return formatter
    }()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(detail.sightings.enumerated()), id: \.offset) { _, sighting in
                    SightingRow(sighting: sighting, ofSession: detail.node.kind == "session") { open(sighting) }
                }
                if detail.sightings.isEmpty {
                    Text("No sightings recorded.").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
            }
        }
    }

    private func open(_ sighting: NodeDetail.Sighting) {
        if let node = sighting.node {
            model.select(node)
        } else if let url = sighting.url.flatMap(URL.init(string:)) {
            NSWorkspace.shared.open(url)
        }
    }
}

struct SightingRow: View {
    let sighting: NodeDetail.Sighting
    let ofSession: Bool
    let action: () -> Void
    @State private var hovering = false
    private var source: String {
        if ofSession { return "" }
        return ["session": "agent session", "visit": "browser", "focus": "window", "snapshot": "screen"][sighting.kind] ?? sighting.kind
    }
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(SightingList.time.string(from: Date(timeIntervalSince1970: sighting.ts)))
                    Text(source).opacity(0.7)
                }
                .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                Text(sighting.title.isEmpty ? "(untitled)" : sighting.title).font(.system(size: 12)).foregroundStyle(Theme.text).lineLimit(
                    2)
                if let context = sighting.context, !context.isEmpty, context != sighting.title {
                    Text(context).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(3)
                }
            }
            .padding(6).frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
    }
}
