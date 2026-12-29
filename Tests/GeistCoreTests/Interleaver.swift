import Foundation
import SQLite3

@testable import GeistCore

final class Interleaver: @unchecked Sendable {
    final class Side: @unchecked Sendable {
        let me: Int
        unowned let owner: Interleaver
        init(_ me: Int, _ owner: Interleaver) {
            self.me = me
            self.owner = owner
        }
        func pause() { owner.pause(me) }

        func open(_ path: URL) throws -> Store {
            try Store(path: path, beforeStatement: { [unowned self] in pause() }, prepare: yieldWhenBusy)
        }

        private func yieldWhenBusy(_ db: OpaquePointer) {
            sqlite3_busy_handler(
                db,
                { context, attempts in
                    guard let context, attempts < 200 else { return 0 }
                    Unmanaged<Side>.fromOpaque(context).takeUnretainedValue().yield()
                    return 1
                }, Unmanaged.passUnretained(self).toOpaque())
        }

        private func yield() { owner.handOver(from: me) }
    }

    private let condition = NSCondition()
    private let switches: Set<Int>
    private var turn: Int
    private var finished = [false, false]
    private var errors: [String] = []
    private(set) var steps = 0

    private init(first: Int, switches: Set<Int>) {
        turn = first
        self.switches = switches
    }

    private func pause(_ me: Int) {
        condition.lock()
        defer { condition.unlock() }
        steps += 1
        if switches.contains(steps), !finished[1 - me] { turn = 1 - me }
        condition.broadcast()
        while turn != me { condition.wait() }
    }

    private func handOver(from me: Int) {
        condition.lock()
        defer { condition.unlock() }
        if !finished[1 - me] { turn = 1 - me }
        condition.broadcast()
        while turn != me { condition.wait() }
    }

    private func work(_ me: Int, _ body: (Side) throws -> Void) {
        condition.lock()
        while turn != me { condition.wait() }
        condition.unlock()
        var problem: String?
        do { try body(Side(me, self)) } catch { problem = "\(error)" }
        condition.lock()
        if let problem { errors.append(problem) }
        finished[me] = true
        turn = 1 - me
        condition.broadcast()
        condition.unlock()
    }

    // MARK: exploring

    typealias Work = @Sendable (Side) throws -> Void

    private static func run(first: Int, switches: Set<Int>, _ works: [Work]) -> (steps: Int, errors: [String]) {
        let schedule = Interleaver(first: first, switches: switches)
        let group = DispatchGroup()
        for me in 0...1 {
            group.enter()
            Thread.detachNewThread {
                schedule.work(me, works[me])
                group.leave()
            }
        }
        group.wait()
        return (schedule.steps, schedule.errors)
    }

    static func firstFailure(
        maxSwitches: Int = 1, _ scenario: () throws -> (works: [Work], check: () throws -> String?)
    ) throws -> String? {
        for first in 0...1 {
            func attempt(_ switches: Set<Int>) throws -> (steps: Int, problem: String?) {
                let (works, check) = try scenario()
                let result = run(first: first, switches: switches, works)
                let problem = try result.errors.first ?? check()
                return (result.steps, problem.map { "\($0) when side \(first) starts and they swap at \(switches.sorted())" })
            }
            let base = try attempt([])
            if let problem = base.problem { return problem }
            for a in 1...max(base.steps, 1) {
                if let problem = try attempt([a]).problem { return problem }
                guard maxSwitches + Explorer.extraDepth > 1 else { continue }
                for b in stride(from: a + 1, through: base.steps, by: 1) {
                    if let problem = try attempt([a, b]).problem { return problem }
                }
            }
        }
        return nil
    }
}
