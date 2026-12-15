import Foundation

public enum KeynoteForm: Sendable, Equatable { case singleFile, folder }

/// A Keynote file unpacked into a private work folder. Keynote saves in two physical forms:
/// one zip file, or a folder that holds `Data/`, `Metadata/` and an `Index.zip`.
public struct KeynotePackage {
    public let form: KeynoteForm
    /// The unpacked tree. Holds `Data/` and, for the single-file form, `Index/` too.
    public let root: URL
    /// The folder that holds the unpacked `Index/`.
    public let indexRoot: URL
    /// Entries of the original zip (single file) or of its `Index.zip` (folder), in their original order.
    let entries: [ZipEntry]
    /// Relative paths of every file in the original folder form. Empty for the single-file form.
    let originalFiles: [String]

    static let checksumList = "Index/Metadata.iwa"

    /// Unpacks (single file) or copies (folder) the original into `workFolder`. The original is only read.
    /// `copy` copies one file of a folder deck; it stands in for the system's own copy in tests.
    public init(input: URL, workFolder: URL, isCancelled: @escaping @Sendable () -> Bool = { false },
                copy: @escaping @Sendable (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }) throws {
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: input.path, isDirectory: &isFolder) else { throw SlimError.damaged }
        root = workFolder.appendingPathComponent("key")
        func refuse(_ names: [String]) throws {
            if names.contains(".iwpv2") { throw SlimError.passwordProtected }
            // Keynote '09 and older kept the whole document in one XML file.
            if names.contains("index.apxl") || names.contains("index.apxl.gz") { throw SlimError.oldKeynote }
        }
        if isFolder.boolValue {
            form = .folder
            let top = (try? fm.contentsOfDirectory(atPath: input.path)) ?? []
            try refuse(top)
            let indexZip = input.appendingPathComponent("Index.zip")
            guard fm.fileExists(atPath: indexZip.path) else { throw SlimError.damaged }
            entries = try ZipArchive.list(indexZip)
            try fm.createDirectory(at: workFolder, withIntermediateDirectories: true)
            // File by file, on a thread a stop request can walk away from: one deck can hold many gigabytes.
            let target = root
            try Abandonable.run(isCancelled: isCancelled) { stopped in
                try Self.copyTree(from: input, to: target, stopped: stopped, copy: copy)
            }
            if isCancelled() { throw SlimError.cancelled }
            indexRoot = workFolder.appendingPathComponent("key-index")
            try fm.createDirectory(at: indexRoot, withIntermediateDirectories: true)
            try ZipArchive.extract(indexZip, to: indexRoot, isCancelled: isCancelled)
            originalFiles = Self.files(under: input)
        } else {
            form = .singleFile
            entries = try ZipArchive.list(input)
            try refuse(entries.map(\.name))
            guard entries.contains(where: { $0.name.hasPrefix("Index/") }) else { throw SlimError.damaged }
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try ZipArchive.extract(input, to: root, isCancelled: isCancelled)
            indexRoot = root
            originalFiles = []
        }
        guard fm.fileExists(atPath: indexRoot.appendingPathComponent(Self.checksumList).path) else { throw SlimError.oldKeynote }
    }

    /// Files under `Data/`, sorted, without the small preview copies Keynote keeps next to each picture.
    public func mediaFiles() -> [URL] {
        let data = root.appendingPathComponent("Data")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: data.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && !Self.isSmallCopy($0) }.sorted().compactMap { name in
            let url = data.appendingPathComponent(name)
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && !isFolder.boolValue ? url : nil
        }
    }

    /// "photo-small-12.jpg" and "photo-small-12": Keynote's own reduced copies.
    static func isSmallCopy(_ name: String) -> Bool {
        name.range(of: "-small-[0-9]+(\\.[^.]*)?$", options: .regularExpression) != nil
    }

    public var checksumListURL: URL { indexRoot.appendingPathComponent(Self.checksumList) }

    /// Writes the result. Single file: a zip with the original's names, order, storage and dates.
    /// Folder: the folder itself, with `Index.zip` rebuilt the same way when `indexChanged`.
    public func rebuild(to output: URL, indexChanged: Bool, isCancelled: @Sendable () -> Bool = { false }) throws {
        let fm = FileManager.default
        switch form {
        case .singleFile:
            try ZipArchive.create(from: root, entries: entries, to: output, isCancelled: isCancelled)
        case .folder:
            if indexChanged {
                let fresh = indexRoot.appendingPathComponent("Index.zip.new")
                try ZipArchive.create(from: indexRoot, entries: entries, to: fresh, isCancelled: isCancelled)
                let old = root.appendingPathComponent("Index.zip")
                try fm.removeItem(at: old)
                try fm.moveItem(at: fresh, to: old)
            }
            if isCancelled() { throw SlimError.cancelled }
            try fm.moveItem(at: root, to: output)
        }
    }

    /// The safety check of the design: the result holds exactly the names the original held.
    public func namesMatchOriginal(_ output: URL) throws -> Bool {
        switch form {
        case .singleFile:
            return try ZipArchive.list(output).map(\.name) == entries.map(\.name)
        case .folder:
            let inner = try ZipArchive.list(output.appendingPathComponent("Index.zip")).map(\.name)
            return Self.files(under: output) == originalFiles && inner == entries.map(\.name)
        }
    }

    /// Copies a folder like the system does (files, links, empty folders, tags and dates of folders),
    /// but one file at a time, and gives up between files once `stopped` says so.
    static func copyTree(from source: URL, to target: URL, stopped: () -> Bool, copy: (URL, URL) throws -> Void) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        var folders = [""]
        guard let walker = fm.enumerator(atPath: source.path) else { throw SlimError.damaged }
        for case let path as String in walker {
            if stopped() { throw SlimError.cancelled }
            let from = source.appendingPathComponent(path), to = target.appendingPathComponent(path)
            let type = (try? fm.attributesOfItem(atPath: from.path)[.type]) as? FileAttributeType
            if type == .typeDirectory {
                try fm.createDirectory(at: to, withIntermediateDirectories: true)
                folders.append(path)
            } else {
                try copy(from, to)
            }
        }
        // Tags, permissions and dates of the folders themselves, deepest first, after their contents are in place.
        for path in folders.reversed() {
            let from = path.isEmpty ? source : source.appendingPathComponent(path), to = path.isEmpty ? target : target.appendingPathComponent(path)
            copyfile(from.path, to.path, nil, copyfile_flags_t(COPYFILE_METADATA))
        }
    }

    /// Relative paths of every file below a folder, sorted.
    static func files(under folder: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(atPath: folder.path) else { return [] }
        var out: [String] = []
        for case let path as String in walker {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path, isDirectory: &isFolder), !isFolder.boolValue {
                out.append(path)
            }
        }
        return out.sorted()
    }
}
