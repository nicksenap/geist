import AppKit
import GeistCore
import SwiftUI

struct CapturePage: View {
    @ObservedObject var settings: SettingsModel
    @ObservedObject var model: GraphModel
    let actions: AppActions
    let isLocked: Bool

    private var intervals: [Double] { Set([5, 10, 30, 60, settings.config.snapshotIntervalSeconds]).sorted() }

    var body: some View {
        Section {
            HStack(spacing: 10) {
                PageIcon(page: .capture, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.captureTitle).fontWeight(.semibold)
                    Text("What is captured stays on this Mac.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if model.accessibility {
                    Button(model.capturing ? "Pause" : "Resume", action: actions.togglePause)
                } else {
                    Button("Grant Access…", action: actions.grantAccessibility)
                }
            }
        }
        Section("Record") {
            Toggle(isOn: settings.binding(\.focusLogEnabled)) {
                Text("Window in front")
                Text("Its app, title and web address.")
            }
            Toggle(isOn: settings.binding(\.snapshotEnabled)) {
                Text("Screen text")
                Text("The visible text of the window in front.")
            }
            Picker("Look at the screen every", selection: settings.binding(\.snapshotIntervalSeconds)) {
                ForEach(intervals, id: \.self) { Text("\($0.formatted()) seconds").tag($0) }
            }
            .disabled(!settings.config.snapshotEnabled)
            Toggle("Mask passwords, keys and card numbers", isOn: settings.binding(\.maskSecrets))
        }
        .disabled(isLocked)
        Section {
            RetentionPicker(title: "Window history", days: settings.binding(\.retainFocusDays))
            RetentionPicker(title: "Screen text", days: settings.binding(\.retainSnapshotDays))
        } header: {
            Text("Keep")
        } footer: {
            Text("Anything older is deleted from this Mac.").foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(
                maxWidth: .infinity, alignment: .leading)
        }
        .disabled(isLocked)
    }
}

struct GeneralPage: View {
    @ObservedObject var model: GraphModel
    let setAppearance: @MainActor (Appearance) -> Void

    private var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).map { "Version \($0)" } ?? "Development build"
    }

    var body: some View {
        Section {
            HStack(spacing: 10) {
                PageIcon(page: .capture, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Geist").fontWeight(.semibold)
                    Text(version).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        Section("Appearance") {
            HStack(spacing: 14) {
                ForEach(Appearance.allCases, id: \.self) { appearance in
                    AppearanceTile(appearance: appearance, isSelected: model.appearance == appearance) { setAppearance(appearance) }
                }
            }
            .padding(.vertical, 6)
        }
    }
}

struct SourcesPage: View {
    @ObservedObject var settings: SettingsModel

    private var readsSessions: Binding<Bool> {
        Binding(
            get: { !settings.config.piSessionsDir.isEmpty },
            set: { isOn in settings.change { $0.piSessionsDir = isOn ? Config().piSessionsDir : "" } })
    }

    var body: some View {
        Section {
            Toggle(isOn: settings.binding(\.browserHistory)) {
                Text("Browser history")
                Text("Pages opened in Chrome, Brave, Edge and Arc.")
            }
            Toggle(isOn: settings.binding(\.githubLookup)) {
                Text("GitHub titles and states")
                Text("Looked up with gh, using every account it is logged in to.")
            }
        }
        Section {
            Toggle(isOn: readsSessions) {
                Text("pi agent sessions")
                Text("What you asked and what the agent wrote about.")
            }
            if readsSessions.wrappedValue {
                LabeledContent("Sessions folder") {
                    Text(settings.config.piSessionsDir).lineLimit(1).truncationMode(.middle)
                    Button("Choose…", action: chooseFolder)
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: (settings.config.piSessionsDir as NSString).expandingTildeInPath)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.change { $0.piSessionsDir = (url.path as NSString).abbreviatingWithTildeInPath }
    }
}

struct AppsPage: View {
    @ObservedObject var settings: SettingsModel
    var body: some View {
        AppList(title: "Never capture these apps", empty: "None", apps: settings.binding(\.denylist))
        AppList(title: "Only take screen text from these apps", empty: "Every app", apps: settings.binding(\.snapshotAllowlist))
    }
}

struct SitesPage: View {
    @ObservedObject var settings: SettingsModel
    var body: some View {
        WordList(title: "Never capture these sites", prompt: "example.com", clean: Config.site, words: settings.binding(\.denyHosts))
    }
}

struct TitlesPage: View {
    @ObservedObject var settings: SettingsModel
    var body: some View {
        WordList(
            title: "Never capture windows with these words in the title", prompt: "Word or phrase",
            clean: { $0.trimmingCharacters(in: .whitespacesAndNewlines) }, words: settings.binding(\.denyTitlePatterns))
    }
}

struct AdvancedPage: View {
    @ObservedObject var settings: SettingsModel
    var body: some View {
        Section {
            LabeledContent {
                Button("Open", action: settings.openFile)
            } label: {
                Text("config.toml")
                Text((Config.configPath.path as NSString).abbreviatingWithTildeInPath)
            }
            LabeledContent("Rules", value: "\(settings.config.rules.count)")
            LabeledContent("Ignore list", value: "\(settings.config.ignore.count)")
            ForEach(settings.config.classifier.problems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        } footer: {
            Text("Rules, the ignore list and capture size limits are edited in this file. Geist picks up changes within seconds.")
                .foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
