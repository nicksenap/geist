import AppKit
import ArgumentParser
import GeistCore

func out(_ s: String) { print(s) }

struct Geist: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "geist",
        abstract: "Everything you and your agents touched, as one graph.",
        subcommands: [AppCommand.self, Ingest.self, Status.self, Permissions.self, Render.self],
        defaultSubcommand: AppCommand.self)
}

struct AppCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "app", abstract: "Open the graph window and capture in the background (the default).")
    @Option(help: "Open with this node selected, e.g. github:acme/widget#12.") var select: String?
    @Flag(help: "Open on the timeline.") var timeline = false
    func run() throws {
        let store = try Store()
        let config = Config.load()
        MainActor.assumeIsolated { runApp(store: store, config: config, select: select, timeline: timeline) }
    }
}

struct Ingest: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "One pass without the app: episodes and entities from what was captured, agent sessions, GitHub titles.")
    func run() throws {
        let store = try Store()
        let config = try Config.read()
        for problem in config.classifier.problems { out("config     \(problem)") }
        let r = try Refiner.run(store: store, config: config, enrichLimit: 60, waiting: true)
        var looked = r.enriched
        var pending = config.githubLookup ? try store.pendingLookups() : 0
        while pending > 0 {
            looked += try Enricher.github(store: store, limit: 60, staleAfter: .infinity)
            let left = try store.pendingLookups()
            if left == pending { break }
            pending = left
        }
        out("episodes \(r.episodes), new mentions \(r.mentions), sessions read \(r.sessions), GitHub lookups \(looked)")
    }
}

struct Status: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "What is stored, and where.")
    func run() throws {
        let store = try Store()
        let s = try store.stats()
        let m = try store.memoryStats()
        out("data       \(Config.dir.path)  (\(s.dbBytes / 1024) KB)")
        let config = try Config.read()
        out("config     \(Config.configPath.path)  (\(config.rules.count) rules, \(config.ignore.count) ignored)")
        for problem in config.classifier.problems { out("           \(problem)") }
        out("screen     \(s.focus) focus events, \(s.snapshots) snapshots, \(m.episodes) episodes")
        out("sessions   \(try store.sessions().count)")
        out("graph      \(m.entities) entities, \(m.mentions) mentions")
        out("access     Accessibility \(AXElement.trusted ? "granted" : "NOT granted (geist permissions)")")
    }
}

struct Permissions: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Check or request the Accessibility permission that screen capture needs.")
    func run() throws {
        if AXElement.trusted {
            out("Accessibility: granted")
        } else {
            _ = AXElement.requestTrust()
            out("Accessibility: NOT granted. Approve Geist (or the terminal that runs it) in")
            out("System Settings → Privacy & Security → Accessibility, then run this again.")
        }
    }
}

struct Render: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Write the graph as a PNG.")
    @Option(help: "How many days back.") var days: Double = 14
    @Option(help: "Output file.") var out: String = "geist.png"
    @Option(help: "Select this node id (shows its neighbourhood).") var select: String?
    @Flag(help: "Leave out merged and closed pull requests and issues.") var hideFinished = false
    @Flag(help: "Keep nodes that have no link.") var unlinked = false
    @Flag(help: "Dark appearance.") var dark = false
    @Flag(help: "Draw the timeline instead of the graph.") var timeline = false
    func run() throws {
        let store = try Store()
        if timeline { return try renderTimeline(store) }
        var f = Graph.Filter()
        f.hideFinished = hideFinished
        f.hideIsolated = !unlinked
        let g = try store.graph(since: Date().addingTimeInterval(-days * 86400)).filtered(f)
        let data: Data? = MainActor.assumeIsolated {
            _ = NSApplication.shared
            let v = GraphView(frame: NSRect(x: 0, y: 0, width: 1600, height: 1000))
            v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            v.setGraph(g, settle: true)
            v.settle()
            if let select {
                v.selected = select
                v.center(on: select)
            }
            return v.png()
        }
        guard let data else { throw ValidationError("could not render") }
        try data.write(to: URL(fileURLWithPath: out))
        print("\(g.nodes.count) nodes, \(g.edges.count) links → \(out)")
    }
}

extension Render {
    func renderTimeline(_ store: Store) throws {
        let data = try store.timeline(since: Date().addingTimeInterval(-days * 86400))
        let png: Data? = MainActor.assumeIsolated {
            _ = NSApplication.shared
            let view = TimelineView(frame: NSRect(x: 0, y: 0, width: 1600, height: 1000))
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.hideFinished = hideFinished
            view.selected = select
            view.setData(data, refit: true)
            return view.png()
        }
        guard let png else { throw ValidationError("could not render") }
        try png.write(to: URL(fileURLWithPath: out))
        print("\(data.sessions.count) sessions, \(data.episodes.count) episodes, \(data.rows.count) rows → \(out)")
    }
}

Geist.main()
