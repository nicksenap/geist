import Foundation
import os

/// Append-only file log at ~/Library/Application Support/Geist/geist.log with size rotation.
/// Also mirrors to os_log (subsystem "dev.geist") so `log stream --predicate 'subsystem == "dev.geist"'` works.
public enum Log {
    public enum Level: String, Comparable { case debug, info, warn, error
        var rank: Int { ["debug": 0, "info": 1, "warn": 2, "error": 3][rawValue]! }
        public static func < (a: Level, b: Level) -> Bool { a.rank < b.rank }
    }

    public static var path: URL { Config.dir.appendingPathComponent("geist.log") }
    public static var minLevel: Level = ProcessInfo.processInfo.environment["GEIST_DEBUG"] != nil ? .debug : .info
    public static var echoToStderr = ProcessInfo.processInfo.environment["GEIST_VERBOSE"] != nil
    static let maxBytes = 10_000_000
    static let q = DispatchQueue(label: "geist.log")
    static let osl = Logger(subsystem: "dev.geist", category: "geist")
    static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f }()
    static var handle: FileHandle?

    public static func debug(_ m: @autoclosure () -> String, _ tag: String = "") { write(.debug, tag, m) }
    public static func info(_ m: @autoclosure () -> String, _ tag: String = "") { write(.info, tag, m) }
    public static func warn(_ m: @autoclosure () -> String, _ tag: String = "") { write(.warn, tag, m) }
    public static func error(_ m: @autoclosure () -> String, _ tag: String = "") { write(.error, tag, m) }

    /// Time a block and log its duration at debug level.
    public static func timed<T>(_ what: String, _ tag: String = "", _ body: () throws -> T) rethrows -> T {
        let t0 = DispatchTime.now()
        defer { debug("\(what) took \(Int(Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1e6))ms", tag) }
        return try body()
    }

    private static func write(_ level: Level, _ tag: String, _ m: () -> String) {
        guard level >= minLevel else { return }
        let msg = m()
        let line = "\(fmt.string(from: Date())) \(level.rawValue.uppercased().padding(toLength: 5, withPad: " ", startingAt: 0)) [\(ProcessInfo.processInfo.processIdentifier)]\(tag.isEmpty ? "" : " \(tag)") \(msg)\n"
        switch level {
        case .debug: osl.debug("\(tag, privacy: .public) \(msg, privacy: .public)")
        case .info: osl.info("\(tag, privacy: .public) \(msg, privacy: .public)")
        case .warn: osl.warning("\(tag, privacy: .public) \(msg, privacy: .public)")
        case .error: osl.error("\(tag, privacy: .public) \(msg, privacy: .public)")
        }
        if echoToStderr { FileHandle.standardError.write(Data(line.utf8)) }
        q.async {
            rotateIfNeeded()
            if handle == nil {
                if !FileManager.default.fileExists(atPath: path.path) { FileManager.default.createFile(atPath: path.path, contents: nil) }
                handle = try? FileHandle(forWritingTo: path)
                handle?.seekToEndOfFile()
            }
            handle?.write(Data(line.utf8))
        }
    }

    private static func rotateIfNeeded() {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path.path)[.size] as? Int), size > maxBytes else { return }
        handle?.closeFile(); handle = nil
        let old = path.deletingPathExtension().appendingPathExtension("1.log")
        try? FileManager.default.removeItem(at: old)
        try? FileManager.default.moveItem(at: path, to: old)
    }

    /// Last `n` lines of the log file.
    public static func tail(_ n: Int) -> String {
        guard let s = try? String(contentsOf: path, encoding: .utf8) else { return "" }
        return s.split(separator: "\n", omittingEmptySubsequences: false).suffix(n).joined(separator: "\n")
    }
}
