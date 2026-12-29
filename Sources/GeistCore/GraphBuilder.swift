import Foundation

struct MentionRow: Sendable {
    let key: String
    let kind: String
    let ref: Int64
    let ts: Double
}

struct EpisodeSpan: Sendable {
    let id: Int64
    let start: Double
    let end: Double
}

struct MarkRow: Sendable {
    let state: String
    let note: String?
}

struct GraphInputs {
    var since: Double
    var entities: [String: Entity] = [:]
    var sessions: [AgentSession] = []
    var sessionsMarkedLater: [AgentSession] = []
    var mentions: [MentionRow] = []
    var episodes: [EpisodeSpan] = []
    var marks: [String: MarkRow] = [:]
    var states: [String: String] = [:]
}

extension GraphNode {
    init(_ entity: Entity, state: String? = nil) {
        self.init(
            id: entity.key, kind: entity.kind.rawValue, name: entity.name, url: entity.url,
            first: entity.firstSeen.timeIntervalSince1970, last: entity.lastSeen.timeIntervalSince1970, weight: 0, state: state)
    }

    init(_ session: AgentSession) {
        self.init(
            id: session.key, kind: "session", name: session.label, url: nil,
            first: session.start.timeIntervalSince1970, last: session.end.timeIntervalSince1970, weight: 0)
    }

    static func parent(ofKey key: String) -> GraphNode? {
        if key.hasPrefix("github:"), let hash = key.lastIndex(of: "#") {
            let repo = String(key[key.index(key.startIndex, offsetBy: 7)..<hash])
            return GraphNode(
                id: "github:" + repo, kind: "repo", name: repo, url: "https://github.com/" + repo, first: 0, last: 0, weight: 0)
        }
        if key.hasPrefix("slack:"), let slash = key.firstIndex(of: "/") {
            let channel = String(key[key.index(key.startIndex, offsetBy: 6)..<slash])
            return GraphNode(id: "slack:" + channel, kind: "channel", name: "#" + channel, url: nil, first: 0, last: 0, weight: 0)
        }
        return nil
    }
}

struct GraphBuilder {
    private struct Link: Hashable {
        let source: String
        let target: String
        let kind: GraphEdge.Kind
    }

    let input: GraphInputs
    let maxGroup: Int
    private var nodes: [String: GraphNode] = [:]
    private var places: [String: Set<String>] = [:]
    private var groups: [String: [String: Int]] = [:]
    private var links: [Link: Int] = [:]
    private var sessionKeys: [Int64: String] = [:]

    init(_ input: GraphInputs, maxGroup: Int = 8) {
        self.input = input
        self.maxGroup = maxGroup
    }

    mutating func build() -> Graph {
        addSessions()
        collectPlaces()
        addEntities()
        linkSessionMentions()
        linkGroups()
        addMarkedLater()
        addParents()
        let hidden = applyMarks()
        let edges = links.filter { nodes[$0.key.source] != nil && nodes[$0.key.target] != nil }
            .map { GraphEdge(source: $0.key.source, target: $0.key.target, kind: $0.key.kind, weight: $0.value) }
            .sorted { ($0.source, $0.target, $0.kind.rawValue) < ($1.source, $1.target, $1.kind.rawValue) }
        return Graph(nodes: nodes.values.sorted { $0.id < $1.id }, edges: edges, hidden: hidden, since: input.since)
    }

    private mutating func link(_ a: String, _ b: String, _ kind: GraphEdge.Kind) {
        guard a != b else { return }
        links[Link(source: min(a, b), target: max(a, b), kind: kind), default: 0] += 1
    }

    private mutating func addSessions() {
        for session in input.sessions {
            sessionKeys[session.id ?? 0] = session.key
            nodes[session.key] = GraphNode(session)
        }
    }

    private func episode(at ts: Double) -> Int64? {
        var low = 0
        var high = input.episodes.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let span = input.episodes[mid]
            if ts < span.start { high = mid - 1 } else if ts > span.end { low = mid + 1 } else { return span.id }
        }
        return nil
    }

    private mutating func collectPlaces() {
        for mention in input.mentions {
            if mention.kind == Kind.session.rawValue {
                guard let session = sessionKeys[mention.ref] else { continue }
                places[mention.key, default: []].insert(session)
                places[session, default: []].insert(mention.key)
            } else if mention.ts >= input.since {
                collectScreenPlace(mention)
            }
        }
    }

    private mutating func collectScreenPlace(_ mention: MentionRow) {
        let place = mention.kind + ":\(mention.ref)"
        places[mention.key, default: []].insert(place)
        if mention.kind == Kind.snapshot.rawValue { groups[place, default: [:]][mention.key, default: 0] += 1 }
        if mention.kind != Kind.visit.rawValue, let episode = episode(at: mention.ts) {
            groups["episode:\(episode)", default: [:]][mention.key, default: 0] += 1
        }
    }

    private func isReal(_ key: String) -> Bool {
        guard let entity = input.entities[key], input.states[key] != "missing" else { return false }
        return entity.url != nil || (places[key]?.count ?? 0) >= 2
    }

    private mutating func addEntities() {
        for (key, seen) in places {
            guard let entity = input.entities[key], isReal(key) else { continue }
            var node = GraphNode(entity, state: input.states[key])
            node.weight = seen.count
            nodes[key] = node
        }
        for session in input.sessions {
            let weight = places[session.key]?.filter(isReal).count ?? 0
            nodes[session.key]?.weight = weight
        }
    }

    private mutating func linkSessionMentions() {
        for mention in input.mentions where mention.kind == Kind.session.rawValue {
            if let session = sessionKeys[mention.ref], nodes[mention.key] != nil { link(session, mention.key, .mention) }
        }
    }

    private mutating func linkGroups() {
        for members in groups.values {
            let top = members.filter { nodes[$0.key] != nil }
                .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .prefix(maxGroup).map(\.key)
            for (index, a) in top.enumerated() {
                for b in top[(index + 1)...] { link(a, b, .seen) }
            }
        }
    }

    private mutating func addMarkedLater() {
        for (key, mark) in input.marks where mark.state == Mark.later.rawValue && nodes[key] == nil {
            if let entity = input.entities[key] { nodes[key] = GraphNode(entity, state: input.states[key]) }
        }
        for session in input.sessionsMarkedLater where nodes[session.key] == nil {
            nodes[session.key] = GraphNode(session)
        }
    }

    private mutating func addParents() {
        var inferred: Set<String> = []
        for (key, child) in nodes.sorted(by: { $0.key < $1.key }) {
            guard var parent = GraphNode.parent(ofKey: key) else { continue }
            if nodes[parent.id] == nil {
                if let known = input.entities[parent.id] { parent = GraphNode(known, state: input.states[parent.id]) }
                if parent.first == 0 {
                    parent.first = child.first
                    parent.last = child.last
                    inferred.insert(parent.id)
                }
                nodes[parent.id] = parent
            } else if inferred.contains(parent.id), let known = nodes[parent.id] {
                nodes[parent.id]?.first = min(known.first, child.first)
                nodes[parent.id]?.last = max(known.last, child.last)
            }
            link(key, parent.id, .part)
        }
    }

    private mutating func applyMarks() -> [GraphNode] {
        var hidden: [GraphNode] = []
        for (key, mark) in input.marks {
            if mark.state == Mark.hidden.rawValue {
                if let node = nodes.removeValue(forKey: key) { hidden.append(node) }
            } else {
                nodes[key]?.mark = mark.state
                nodes[key]?.note = mark.note
            }
        }
        return hidden.sorted { $0.id < $1.id }
    }
}
