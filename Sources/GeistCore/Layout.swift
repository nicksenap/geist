import Foundation

public struct ForceLayout: Sendable {
    public typealias Point = SIMD2<Double>
    public struct Link: Sendable {
        public var a: Int, b: Int, length: Double
        public init(a: Int, b: Int, length: Double) {
            self.a = a
            self.b = b
            self.length = length
        }
    }

    public private(set) var position: [Point]
    var velocity: [Point]
    let links: [Link]
    let degree: [Double]
    public var pinned: [Int: Point] = [:]
    public var alpha = 1.0
    public var alphaTarget = 0.0
    public var repulsion = 220.0
    public var gravity = 0.06
    let alphaDecay = 0.0228, alphaMin = 0.002, velocityDecay = 0.6, reach = 600.0

    public var settled: Bool { alpha < alphaMin && alphaTarget == 0 }

    public init(count: Int, links: [Link], start: [Int: Point] = [:]) {
        self.links = links.filter { $0.a != $0.b && $0.a < count && $0.b < count && $0.a >= 0 && $0.b >= 0 }
        var d = [Double](repeating: 0, count: count)
        for l in self.links {
            d[l.a] += 1
            d[l.b] += 1
        }
        degree = d
        velocity = [Point](repeating: .zero, count: count)
        position = (0..<count).map { i in
            if let p = start[i] { return p }
            let r = 12 * (0.5 + Double(i)).squareRoot()
            let a = Double(i) * 2.399963229728653
            return Point(r * cos(a), r * sin(a))
        }
        if !start.isEmpty, start.count < count { alpha = 0.5 } else if start.count == count, count > 0 { alpha = 0.1 }
    }

    public mutating func reheat(_ to: Double = 0.5) { alpha = max(alpha, to) }

    public mutating func tick() {
        let n = position.count
        guard n > 0 else { return }
        alpha += (alphaTarget - alpha) * alphaDecay
        for l in links {
            var d = position[l.b] + velocity[l.b] - position[l.a] - velocity[l.a]
            if d == .zero { d = Point(1e-3, 1e-3) }
            let dist = (d * d).sum().squareRoot()
            let k = (dist - l.length) / dist * alpha / min(degree[l.a], degree[l.b])
            let bias = degree[l.a] / (degree[l.a] + degree[l.b])
            velocity[l.b] -= d * (k * bias)
            velocity[l.a] += d * (k * (1 - bias))
        }
        let reach2 = reach * reach
        for i in 0..<n {
            let pi = position[i]
            let ci = repulsion * (1 + degree[i].squareRoot() / 2) * alpha
            var vi = velocity[i]
            for j in (i + 1)..<n {
                var d = position[j] - pi
                var d2 = (d * d).sum()
                if d2 >= reach2 { continue }
                if d2 < 1e-6 {
                    d = Point(Double(i % 7) - 3, Double(j % 5) - 2) * 0.1
                    d2 = (d * d).sum()
                }
                let cj = repulsion * (1 + degree[j].squareRoot() / 2) * alpha
                let inv = 1 / max(d2, 16)
                vi -= d * (cj * inv)
                velocity[j] += d * (ci * inv)
            }
            velocity[i] = vi
        }
        for i in 0..<n {
            velocity[i] -= position[i] * (gravity * alpha)
            if let p = pinned[i] {
                position[i] = p
                velocity[i] = .zero
                continue
            }
            velocity[i] *= velocityDecay
            position[i] += velocity[i]
        }
    }

    public mutating func run(limit: Int = 400) {
        var i = 0
        while !settled, i < limit {
            tick()
            i += 1
        }
    }

    public mutating func pin(_ i: Int, at p: Point?) {
        pinned[i] = p
        if let p { position[i] = p }
    }
}
