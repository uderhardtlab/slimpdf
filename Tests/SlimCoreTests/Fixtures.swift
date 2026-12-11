import Foundation
@testable import SlimCore

/// A throwaway folder for one test.
final class TempDir {
    let url: URL
    init(_ name: String = "slim-test") {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    func file(_ name: String, _ bytes: [UInt8]) -> URL {
        let u = url.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(bytes).write(to: u)
        return u
    }
    func file(_ name: String, _ data: Data) -> URL { file(name, [UInt8](data)) }
    func sub(_ name: String) -> URL {
        let u = url.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}

func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
func size(_ url: URL) -> Int64 { Int64((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) }
