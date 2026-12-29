import Foundation

public enum Appearance: String, Codable, Sendable, CaseIterable {
    case system, light, dark
}

public struct AppState: Codable, Sendable, Equatable {
    public var appearance: Appearance = .system
    public var pausedUntil: Date?

    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        appearance = (try? values.decodeIfPresent(Appearance.self, forKey: .appearance)) ?? .system
        pausedUntil = try values.decodeIfPresent(Date.self, forKey: .pausedUntil)
    }

    public var isPaused: Bool { pausedUntil.map { $0 > Date() } ?? false }

    public static var path: URL { Config.dir.appendingPathComponent("state.json") }

    public static func load() -> AppState {
        guard FileManager.default.fileExists(atPath: path.path) else { return AppState() }
        do { return try JSONDecoder().decode(AppState.self, from: Data(contentsOf: path)) } catch {
            Log.error("state.json unreadable: \(error)", "config")
            return AppState()
        }
    }

    public func save(to path: URL = AppState.path) throws {
        try JSONEncoder().encode(self).write(to: path, options: .atomic)
    }
}
