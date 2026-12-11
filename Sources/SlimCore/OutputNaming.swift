import Foundation

public enum OutputNaming {
    /// `<name>-small.<ext>`, then `<name>-small 2.<ext>`, and so on. Never an existing name.
    public static func outputURL(for input: URL, in folder: URL?) throws -> URL {
        let dir = folder ?? input.deletingLastPathComponent()
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue, fm.isWritableFile(atPath: dir.path) else {
            throw SlimError.cannotWrite(folder: dir)
        }
        let ext = input.pathExtension
        let stem = input.deletingPathExtension().lastPathComponent
        var n = 1
        while true {
            let name = n == 1 ? "\(stem)-small" : "\(stem)-small \(n)"
            let candidate = dir.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }
}
