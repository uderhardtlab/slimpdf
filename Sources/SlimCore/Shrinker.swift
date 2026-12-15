import Foundation

public typealias ShrinkFunction = @Sendable (URL, ShrinkOptions, Tools,
    @escaping @Sendable (ProgressEvent) -> Void, @escaping @Sendable () -> Bool) throws -> JobResult

/// The one entry point: makes a smaller copy of a PDF, Keynote or PowerPoint file. The original is only read.
public enum Shrinker {
    /// A copy is kept only if it saves at least 5 percent and at least 100 KB. Less is not worth a second file.
    static func isWorthKeeping(oldBytes: Int64, newBytes: Int64) -> Bool {
        Double(newBytes) <= 0.95 * Double(oldBytes) && oldBytes - newBytes >= 100_000
    }

    /// True when a file has a size but none of it is on this Mac yet (Google Drive, iCloud and the like).
    public static func isCloudOnly(fileSize: Int64, allocatedSize: Int64) -> Bool {
        fileSize > 0 && allocatedSize == 0
    }

    /// The files of `input` (itself, or everything inside a folder deck) that are not on this Mac yet.
    static func cloudOnlyFiles(in input: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        func isAway(_ u: URL) -> Bool {
            guard let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true else { return false }
            return isCloudOnly(fileSize: Int64(v.fileSize ?? 0), allocatedSize: Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0))
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: input.path, isDirectory: &isFolder), isFolder.boolValue else { return isAway(input) ? [input] : [] }
        var out: [URL] = []
        if let walker = FileManager.default.enumerator(at: input, includingPropertiesForKeys: Array(keys)) {
            for case let u as URL in walker where isAway(u) { out.append(u) }
        }
        return out.sorted { $0.path < $1.path }
    }

    /// Brings one file onto this Mac. `stopped` says that nobody waits for it any more.
    typealias Fetcher = @Sendable (_ file: URL, _ stopped: @escaping @Sendable () -> Bool) throws -> Void

    /// Reads a file from start to end, which makes the cloud service download it.
    static func readThrough(_ file: URL, stopped: @escaping @Sendable () -> Bool) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var more = true
        while more, !stopped() {
            more = try autoreleasepool { (try handle.read(upToCount: 4 << 20))?.isEmpty == false }
        }
    }

    public static func shrink(_ input: URL, options: ShrinkOptions, tools: Tools,
                              progress: @escaping @Sendable (ProgressEvent) -> Void,
                              isCancelled: @escaping @Sendable () -> Bool) throws -> JobResult {
        try shrink(input, options: options, tools: tools, progress: progress, isCancelled: isCancelled,
                   workParent: FileManager.default.temporaryDirectory)
    }

    static func shrink(_ input: URL, options: ShrinkOptions, tools: Tools,
                       progress: @escaping @Sendable (ProgressEvent) -> Void,
                       isCancelled: @escaping @Sendable () -> Bool, workParent: URL,
                       fetch: @escaping Fetcher = Shrinker.readThrough) throws -> JobResult {
        guard let kind = FileKind.detect(input) else { throw SlimError.unsupported }
        let fm = FileManager.default
        guard fm.fileExists(atPath: input.path) else { throw SlimError.damaged }
        if isCancelled() { throw SlimError.cancelled }
        // Find out now whether the copy can be saved, not after minutes of work.
        _ = try OutputNaming.outputURL(for: input, in: options.outputFolder)

        let oldBytes = sizes(of: input).size
        try DiskSpace.check(inputBytes: oldBytes, at: workParent)

        // A download cannot be interrupted, so it happens here, on a thread a stop request can walk away from.
        // Everything after this reads files that are on this Mac.
        let away = cloudOnlyFiles(in: input)
        if !away.isEmpty {
            progress(.stage("Downloading from the cloud"))
            do {
                try Abandonable.run(isCancelled: isCancelled) { stopped in
                    for file in away where !stopped() { try fetch(file, stopped) }
                }
            } catch {
                throw isCancelled() || error as? SlimError == .cancelled ? SlimError.cancelled : SlimError.cannotDownload
            }
            if isCancelled() { throw SlimError.cancelled }
        }

        let work = workParent.appendingPathComponent("Slim-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }
        let result = work.appendingPathComponent("result"), scratch = work.appendingPathComponent("work")
        do {
            try fm.createDirectory(at: result, withIntermediateDirectories: true)
            try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        } catch { throw SlimError.cannotWrite(folder: workParent) }
        let built = result.appendingPathComponent(input.lastPathComponent)
        let context = HandlerContext(level: options.level, tools: tools, workFolder: scratch, progress: progress, isCancelled: isCancelled)

        let report: Report
        do {
            switch kind {
            case .pptx: report = try PPTXHandler.shrink(input: input, output: built, context: context)
            case .keynote: report = try KeynoteHandler.shrink(input: input, output: built, context: context)
            case .pdf: report = try PDFHandler.shrink(input: input, output: built, context: context)
            }
        } catch let error as SlimError {
            throw error
        } catch {
            // A stop request can surface as some other failure of a step that was under way.
            throw isCancelled() ? SlimError.cancelled : SlimError.toolFailed(error.localizedDescription)
        }
        if report.alreadySmall { return .alreadySmall(oldBytes: oldBytes) }

        let newBytes = sizes(of: built).size
        guard newBytes > 0 else { throw SlimError.checkFailed("the result is empty") }
        if !isWorthKeeping(oldBytes: oldBytes, newBytes: newBytes) { return .alreadySmall(oldBytes: oldBytes) }
        if isCancelled() { throw SlimError.cancelled }

        let output = try OutputNaming.outputURL(for: input, in: options.outputFolder)
        // The copy arrives under a hidden name and gets its real name only when it is whole.
        let folder = output.deletingLastPathComponent()
        let partial = folder.appendingPathComponent(".slim-\(UUID().uuidString).partial")
        do {
            try fm.moveItem(at: built, to: partial)
            try fm.moveItem(at: partial, to: output)
        } catch {
            try? fm.removeItem(at: partial)
            throw SlimError.cannotWrite(folder: folder)
        }
        return .written(output: output, oldBytes: oldBytes, newBytes: newBytes, report: report)
    }

    /// Byte size and bytes actually on disk, for a file or for everything inside a folder.
    static func sizes(of url: URL) -> (size: Int64, onDisk: Int64) {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        func one(_ u: URL) -> (Int64, Int64) {
            let v = try? u.resourceValues(forKeys: keys)
            return (Int64(v?.fileSize ?? 0), Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0))
        }
        guard (try? url.resourceValues(forKeys: keys))?.isDirectory == true else { return one(url) }
        var total: (Int64, Int64) = (0, 0)
        if let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) {
            for case let u as URL in walker where (try? u.resourceValues(forKeys: keys))?.isDirectory != true {
                let s = one(u)
                total.0 += s.0; total.1 += s.1
            }
        }
        return total
    }
}
