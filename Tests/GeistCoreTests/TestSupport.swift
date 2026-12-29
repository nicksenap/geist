import Foundation

@testable import GeistCore

private let scratch: URL = {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("geist-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    setenv("GEIST_HOME", directory.path, 1)
    return directory
}()

func tempStore() throws -> Store {
    try Store(path: scratch.appendingPathComponent("\(UUID().uuidString).db"))
}

func memoryStore() throws -> Store {
    _ = scratch
    return try Store(path: URL(string: "file::memory:")!)
}
