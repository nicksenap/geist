import AppKit
import GeistCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: appearance

struct AppearanceTile: View {
    let appearance: Appearance
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                picture.frame(width: 84, height: 62)
                    .background(LinearGradient(colors: [.teal, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2.5))
                Text(appearance.title).font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(appearance.title).accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var picture: some View {
        switch appearance {
        case .light: MiniWindow(isDark: false)
        case .dark: MiniWindow(isDark: true)
        case .system: MiniWindow(isDark: false).overlay(MiniWindow(isDark: true).clipShape(RightHalf()))
        }
    }
}

private struct RightHalf: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX + 8, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX - 8, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

private struct MiniWindow: View {
    let isDark: Bool
    private var line: Color { isDark ? .white.opacity(0.22) : .black.opacity(0.15) }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 4, height: 4) }
            }
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 2).fill(line).frame(width: 11)
                RoundedRectangle(cornerRadius: 2).strokeBorder(line)
            }
        }
        .padding(5).frame(width: 52, height: 42)
        .background(isDark ? Color(white: 0.08) : .white, in: RoundedRectangle(cornerRadius: 5))
    }
}

// MARK: retention

struct RetentionPicker: View {
    let title: String
    @Binding var days: Int
    @State private var proposed: Int?

    private var choices: [Int] { Set([30, 90, 180, 365, days]).filter { $0 > 0 }.sorted() }

    private var selection: Binding<Int> {
        Binding(
            get: { max(days, 0) },
            set: { new in
                let isShorter = new > 0 && (days <= 0 || new < days)
                if isShorter { proposed = new } else { days = new }
            })
    }

    var body: some View {
        Picker(title, selection: selection) {
            ForEach(choices, id: \.self) { Text("\($0) days").tag($0) }
            Text("Forever").tag(0)
        }
        .alert(
            "Delete \(title.lowercased()) older than \(proposed ?? 0) days?",
            isPresented: Binding(get: { proposed != nil }, set: { if !$0 { proposed = nil } }), presenting: proposed
        ) { new in
            Button("Delete", role: .destructive) { days = new }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This cannot be undone.")
        }
    }
}

// MARK: lists

private struct RemovableRow<Content: View>: View {
    let name: String
    let remove: () -> Void
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack {
            content()
            Spacer()
            Button(action: remove) { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain).help("Remove \(name)").accessibilityLabel("Remove \(name)")
        }
    }
}

struct WordList: View {
    let title: String
    let prompt: String
    let clean: (String) -> String
    @Binding var words: [String]
    @State private var typed = ""

    var body: some View {
        Section(title) {
            ForEach(words, id: \.self) { word in
                RemovableRow(name: word, remove: { words.removeAll { $0 == word } }, content: { Text(word) })
            }
            HStack {
                TextField("Add", text: $typed, prompt: Text(prompt)).labelsHidden().onSubmit(add)
                Button("Add", action: add).disabled(clean(typed).isEmpty)
            }
        }
    }

    private func add() {
        let word = clean(typed)
        guard !word.isEmpty else { return }
        if !words.contains(word) { words.append(word) }
        typed = ""
    }
}

struct AppList: View {
    let title: String
    let empty: String
    @Binding var apps: [String]

    var body: some View {
        Section(title) {
            if apps.isEmpty { Text(empty).foregroundStyle(.secondary) }
            ForEach(apps, id: \.self) { id in
                RemovableRow(name: id, remove: { apps.removeAll { $0 == id } }, content: { AppName(id: id) })
            }
            Button("Add App…", action: choose)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        let new = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.filter { !apps.contains($0) }
        if !new.isEmpty { apps += new }
    }
}

private struct AppName: View {
    let id: String
    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 18, height: 18)
            Text(FileManager.default.displayName(atPath: url.path)).help(id)
        } else {
            Text(id)
        }
    }
}
