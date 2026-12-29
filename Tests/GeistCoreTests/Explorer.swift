import Foundation

struct Counterexample<Step>: CustomStringConvertible {
    let steps: [Step]
    let reason: String
    var description: String { "\(reason) after \(steps)" }
}

enum Fuzz {
    static let factor = ProcessInfo.processInfo.environment["GEIST_FUZZ"].flatMap(Int.init) ?? 1
    static func runs(_ count: Int) -> Int { count * factor }
}

enum Explorer {
    static let extraDepth = ProcessInfo.processInfo.environment["GEIST_EXTRA_DEPTH"].flatMap(Int.init) ?? 0

    static func shortestFailure<Step>(
        _ alphabet: [Step], depth: Int, replay: ([Step]) throws -> String?
    ) rethrows -> Counterexample<Step>? {
        for length in 1...(depth + extraDepth) {
            var digits = [Int](repeating: 0, count: length)
            repeat {
                let steps = digits.map { alphabet[$0] }
                if let reason = try replay(steps) { return Counterexample(steps: steps, reason: reason) }
            } while advance(&digits, base: alphabet.count)
        }
        return nil
    }

    static func randomFailure<Step>(
        _ alphabet: [Step], runs: Int, length: ClosedRange<Int>, replay: ([Step]) throws -> String?
    ) rethrows -> Counterexample<Step>? {
        for _ in 0..<Fuzz.runs(runs) {
            let steps = (0..<Int.random(in: length)).compactMap { _ in alphabet.randomElement() }
            if let reason = try replay(steps) { return try shrink(Counterexample(steps: steps, reason: reason), replay: replay) }
        }
        return nil
    }

    private static func shrink<Step>(
        _ failure: Counterexample<Step>, replay: ([Step]) throws -> String?
    ) rethrows -> Counterexample<Step> {
        var smallest = failure
        var i = 0
        while i < smallest.steps.count {
            var fewer = smallest.steps
            fewer.remove(at: i)
            if let reason = try replay(fewer) {
                smallest = Counterexample(steps: fewer, reason: reason)
                i = 0
            } else {
                i += 1
            }
        }
        return smallest
    }

    private static func advance(_ digits: inout [Int], base: Int) -> Bool {
        for i in digits.indices.reversed() {
            digits[i] += 1
            if digits[i] < base { return true }
            digits[i] = 0
        }
        return false
    }
}
