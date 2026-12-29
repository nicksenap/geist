import AppKit
import GeistCore
import SwiftUI

@MainActor
final class SettingsModel: ObservableObject {
    @Published var config: Config
    @Published var fileProblem: String?
    @Published private(set) var saveProblem: String?
    @Published var history = PageHistory(SettingsPage.general)
    var onChange: (Config) -> Void = { _ in }

    init(config: Config) { self.config = config }

    func change(_ edit: (inout Config) -> Void) {
        do {
            config = try Config.update(edit)
            saveProblem = nil
            onChange(config)
        } catch {
            saveProblem = "\(error)"
            Log.error("saving settings failed: \(error)", "app")
        }
    }

    func binding<Value>(_ setting: WritableKeyPath<Config, Value>) -> Binding<Value> {
        Binding(get: { self.config[keyPath: setting] }, set: { value in self.change { $0[keyPath: setting] = value } })
    }

    func openFile() {
        let editor =
            NSWorkspace.shared.urlForApplication(toOpen: Config.configPath) ?? URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([Config.configPath], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }
}

enum SettingsPage: String, CaseIterable {
    case capture, general, sources, apps, sites, titles, advanced

    static let groups: [[SettingsPage]] = [[.general, .sources], [.apps, .sites, .titles], [.advanced]]

    var title: String { self == .titles ? "Window Titles" : rawValue.capitalized }

    var symbol: String {
        switch self {
        case .capture: "point.3.connected.trianglepath.dotted"
        case .general: "gearshape.fill"
        case .sources: "tray.full.fill"
        case .apps: "app.badge.checkmark.fill"
        case .sites: "globe"
        case .titles: "macwindow"
        case .advanced: "hammer.fill"
        }
    }

    var color: Color {
        switch self {
        case .capture: .teal
        case .general: .gray
        case .sources: .orange
        case .apps: .blue
        case .sites: .purple
        case .titles: .indigo
        case .advanced: Color(nsColor: .darkGray)
        }
    }

    var contents: [String] {
        switch self {
        case .capture:
            [
                "Pause capture", "Window in front", "Screen text", "Seconds between looks", "Mask passwords, keys and card numbers",
                "Keep window history", "Keep screen text",
            ]
        case .general: ["Appearance", "Light and dark", "Version"]
        case .sources: ["Browser history", "GitHub titles and states", "pi agent sessions", "Sessions folder"]
        case .apps: ["Never capture these apps", "Only take screen text from these apps"]
        case .sites: ["Never capture these sites"]
        case .titles: ["Never capture windows with these words"]
        case .advanced: ["config.toml", "Rules", "Ignore list"]
        }
    }

    func matches(_ search: String) -> [String] { contents.filter { $0.localizedCaseInsensitiveContains(search) } }
}

struct SettingsView: View {
    @ObservedObject var settings: SettingsModel
    @ObservedObject var model: GraphModel
    let actions: AppActions

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(settings: settings, model: model).frame(width: Theme.sidebarWidth).background(Theme.pane)
            VStack(spacing: 0) {
                header
                if let problem = settings.fileProblem ?? settings.saveProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 8)
                }
                Form { page }.formStyle(.grouped).scrollContentBackground(.hidden).id(settings.history.current)
            }
        }
        .background(Theme.canvas)
        .ignoresSafeArea()
        .frame(minWidth: 680, minHeight: 480)
    }

    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                IconButton(symbol: "chevron.left", help: "Back (⌘[)") { settings.history.goBack() }
                    .disabled(!settings.history.canGoBack).opacity(settings.history.canGoBack ? 1 : 0.4)
                    .keyboardShortcut("[")
                IconButton(symbol: "chevron.right", help: "Forward (⌘])") { settings.history.goForward() }
                    .disabled(!settings.history.canGoForward).opacity(settings.history.canGoForward ? 1 : 0.4)
                    .keyboardShortcut("]")
            }
            .padding(2).background(Theme.raised, in: Capsule()).overlay(Capsule().strokeBorder(Theme.stroke))
            Text(settings.history.current.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            Spacer()
        }
        .padding(.horizontal, 12).padding(.top, 8).frame(height: 44)
    }

    @ViewBuilder private var page: some View {
        let isLocked = settings.fileProblem != nil
        switch settings.history.current {
        case .capture: CapturePage(settings: settings, model: model, actions: actions, isLocked: isLocked)
        case .general: GeneralPage(model: model, setAppearance: actions.setAppearance)
        case .sources: SourcesPage(settings: settings).disabled(isLocked)
        case .apps: AppsPage(settings: settings).disabled(isLocked)
        case .sites: SitesPage(settings: settings).disabled(isLocked)
        case .titles: TitlesPage(settings: settings).disabled(isLocked)
        case .advanced: AdvancedPage(settings: settings)
        }
    }
}

// MARK: sidebar

private struct SettingsSidebar: View {
    @ObservedObject var settings: SettingsModel
    @ObservedObject var model: GraphModel
    @State private var search = ""

    private var results: [SettingsPage] {
        SettingsPage.allCases.filter { $0.title.localizedCaseInsensitiveContains(search) || !$0.matches(search).isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchField.padding(.top, Theme.titlebar + 6).padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if search.isEmpty { pages } else { found }
                }
            }
        }
        .padding(.horizontal, 10)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary)
            TextField("Search Settings", text: $search).textFieldStyle(.plain)
                .onSubmit { if let first = results.first { settings.history.visit(first) } }
                .onExitCommand { search = "" }
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.secondary)
                }
                .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 13)).padding(.horizontal, 10).frame(height: 28).background(Theme.hover, in: Capsule())
    }

    @ViewBuilder private var pages: some View {
        row(.capture, detail: model.captureTitle, iconSize: 28)
        ForEach(SettingsPage.groups, id: \.self) { group in
            VStack(spacing: 2) { ForEach(group, id: \.self) { row($0) } }.padding(.top, 14)
        }
    }

    @ViewBuilder private var found: some View {
        if results.isEmpty { Text("No results").font(.system(size: 12)).foregroundStyle(Theme.secondary).padding(8) }
        ForEach(results, id: \.self) { row($0, detail: $0.matches(search).first) }
    }

    private func row(_ page: SettingsPage, detail: String? = nil, iconSize: CGFloat = 20) -> some View {
        SettingsRow(page: page, detail: detail, iconSize: iconSize, isSelected: settings.history.current == page) {
            settings.history.visit(page)
        }
    }
}

private struct SettingsRow: View {
    let page: SettingsPage
    let detail: String?
    let iconSize: CGFloat
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                PageIcon(page: page, size: iconSize)
                VStack(alignment: .leading, spacing: 1) {
                    Text(page.title).font(.system(size: 13, weight: isSelected ? .semibold : .regular)).foregroundStyle(Theme.text)
                    if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(isSelected ? Theme.selected : (hovering ? Theme.hover : .clear), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }.accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct PageIcon: View {
    let page: SettingsPage
    let size: CGFloat
    var body: some View {
        Image(systemName: page.symbol).font(.system(size: size * 0.52, weight: .medium)).foregroundStyle(.white)
            .frame(width: size, height: size).background(page.color.gradient, in: RoundedRectangle(cornerRadius: size * 0.26))
    }
}
