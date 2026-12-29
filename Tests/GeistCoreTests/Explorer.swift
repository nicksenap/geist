import Foundation

struct Counterexample<Step>: CustomStringConvertible {
    let steps: [Step]
    let reason: String
    var description: String { "\(reason) after \(steps)" }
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

    private static func advance(_ digits: inout [Int], base: Int) -> Bool {
        for i in digits.indices.reversed() {
            digits[i] += 1
            if digits[i] < base { return true }
            digits[i] = 0
        }
        return false
    }
}
