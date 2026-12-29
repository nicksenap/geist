import Foundation
import SQLite3

public struct GraphNode: Codable, Sendable, Equatable {
    public var id: String
    public var kind: String
    public var name: String
    public var url: String?
    public var first: Double
    public var last: Double
    public var weight: Int
    public var state: String?
    public var mark: String?
    public var note: String?
}

public struct GraphEdge: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case mention
        case seen
        case part
    }
    public var source: String
    public var target: String
    public var kind: Kind
    public var weight: Int
}

public struct Graph: Codable, Sendable {
    public var nodes: [GraphNode]
    public var edges: [GraphEdge]
    public var hidden: [GraphNode]
    public var since: Double

    public init(nodes: [GraphNode] = [], edges: [GraphEdge] = [], hidden: [GraphNode] = [], since: Double = 0) {
        self.nodes = nodes
        self.edges = edges
        self.hidden = hidden
        self.since = since
    }

    public struct Filter: Equatable, Sendable {
        public var kinds: Set<String>?
        public var hideFinished = false
        public var onlyLater = false
        public var hideIsolated = false
        public init() {}
    }

    public func filtered(_ f: Filter) -> Graph {
        var keep = Set(
            nodes.filter { n in
                if n.mark == Mark.later.rawValue { return true }
                if let k = f.kinds, !k.contains(n.kind) { return false }
                if f.hideFinished, n.state == "merged" || n.state == "closed" { return false }
                return true
            }.map(\.id))
        var e = edges.filter { keep.contains($0.source) && keep.contains($0.target) }
        if f.onlyLater {
            let later = Set(nodes.filter { $0.mark == Mark.later.rawValue }.map(\.id))
            e = e.filter { later.contains($0.source) || later.contains($0.target) }
            keep = later.union(e.flatMap { [$0.source, $0.target] })
        }
        if f.hideIsolated {
            let linked = Set(e.flatMap { [$0.source, $0.target] })
            let later = Set(nodes.filter { $0.mark == Mark.later.rawValue }.map(\.id))
            keep = keep.filter { linked.contains($0) || later.contains($0) }
        }
        return Graph(nodes: nodes.filter { keep.contains($0.id) }, edges: e, hidden: hidden, since: since)
    }
}

public struct NodeDetail: Codable, Sendable {
    public struct Sighting: Codable, Sendable {
        public var ts: Double
        public var kind: String
        public var title: String
        public var url: String?
        public var context: String?
        public var node: String?
    }
    public var node: GraphNode
    public var cwd: String?
    public var path: String?
    public var sightings: [Sighting]
}

public enum Mark: String, Codable, Sendable { case later, hidden }
