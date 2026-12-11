import AppKit
import Foundation
import SlimCore

enum RowState: Equatable {
    case waiting
    case working(String)
    case done(oldBytes: Int64, newBytes: Int64, output: URL)
    case alreadySmall
    case failed(String)
    case stopped
}

struct Row: Identifiable {
    let id: UUID
    let input: URL
    var state: RowState
    var report: Report?
    /// How far the current step is, 0 to 1. nil when that is not known.
    var fraction: Double?

    /// The words shown on the right of the row.
    var statusText: String {
        switch state {
        case .waiting: return "waiting"
        case .working(let text): return text
        case .done(let old, let new, _):
            return "\(ByteFormat.string(old)) → \(ByteFormat.string(new))  \(ByteFormat.percentSaved(old: old, new: new))"
        case .alreadySmall: return "already small, no copy"
        case .failed(let message): return message
        case .stopped: return "stopped"
        }
    }
}

/// Lets the window tell a job on another thread to stop.
final class StopFlag: @unchecked Sendable {
    private var stopped = false
    private let lock = NSLock()
    var value: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func set() { lock.lock(); stopped = true; lock.unlock() }
}

/// The list of dropped files. Works through them one at a time, in the order they came.
@MainActor
final class QueueModel: ObservableObject {
    @Published var rows: [Row] = []
    @Published var level: Level = .balanced
    @Published var selected: UUID?
    @Published private(set) var isWorking = false

    static let missingTools = "A part of Slim is missing. Install the app again."

    private let tools: Tools?
    private let shrink: ShrinkFunction
    private let chooseFolder: @MainActor () async -> URL?
    private var runner: Task<Void, Never>?
    private var current: StopFlag?
    /// Where copies go for originals in a folder that could not be written to, by that folder's path.
    private var otherFolders: [String: URL] = [:]

    init(tools: Tools?,
         shrink: @escaping ShrinkFunction = { try Shrinker.shrink($0, options: $1, tools: $2, progress: $3, isCancelled: $4) },
         chooseFolder: @escaping @MainActor () async -> URL? = QueueModel.askForFolder) {
        self.tools = tools
        self.shrink = shrink
        self.chooseFolder = chooseFolder
    }

    /// Adds PDF, Keynote and PowerPoint files to the end of the list. Anything else is ignored.
    func add(_ urls: [URL]) {
        let fresh = urls.filter { FileKind.detect($0) != nil }.map { Row(id: UUID(), input: $0, state: .waiting) }
        guard !fresh.isEmpty else { return }
        rows.append(contentsOf: fresh)
        guard runner == nil else { return }
        isWorking = true
        runner = Task { [weak self] in await self?.drain() }
    }

    /// Stops the file under way and everything still waiting.
    func stop() {
        current?.set()
        for i in rows.indices where rows[i].state == .waiting { rows[i].state = .stopped }
    }

    /// The copy "Show in Finder" would show: the picked row's, else the latest one made.
    var revealTarget: URL? {
        func output(_ row: Row) -> URL? { if case .done(_, _, let url) = row.state { return url } else { return nil } }
        if let selected, let row = rows.first(where: { $0.id == selected }), let url = output(row) { return url }
        return rows.reversed().lazy.compactMap(output).first
    }

    func reveal() {
        if let url = revealTarget { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// Returns when nothing is under way.
    func idle() async { await runner?.value }

    static func text(for event: ProgressEvent) -> String {
        switch event {
        case .stage(let name): return name.hasPrefix("Downloading") ? name : "working, " + name.lowercased()
        case .item(let done, let total, let label): return "working, \(label) \(min(done + 1, max(total, 1))) of \(total)"
        }
    }

    // MARK: Working through the list

    private func drain() async {
        // Long movies take a while: keep the Mac from going to sleep meanwhile.
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Making files smaller")
        while let next = rows.first(where: { $0.state == .waiting }) { await process(next.id) }
        ProcessInfo.processInfo.endActivity(awake)
        runner = nil
        current = nil
        isWorking = false
    }

    private func process(_ id: UUID) async {
        guard let input = rows.first(where: { $0.id == id })?.input else { return }
        guard let tools else { change(id) { $0.state = .failed(Self.missingTools) }; return }
        let flag = StopFlag()
        current = flag
        let home = input.deletingLastPathComponent().path
        var options = ShrinkOptions(level: level, outputFolder: otherFolders[home])
        change(id) { $0.state = .working("working"); $0.fraction = nil }
        var asked = false
        while true {
            switch await run(input, options, tools, flag, id) {
            case .success(.written(let output, let old, let new, let report)):
                change(id) { $0.state = .done(oldBytes: old, newBytes: new, output: output); $0.report = report }
            case .success(.alreadySmall):
                change(id) { $0.state = .alreadySmall }
            case .failure(.cancelled):
                change(id) { $0.state = .stopped }
            case .failure(.cannotWrite) where !asked && !flag.value:
                // The folder of the original cannot be written to: ask once where to save instead.
                asked = true
                if let folder = await chooseFolder() {
                    otherFolders[home] = folder
                    options.outputFolder = folder
                    continue
                }
                change(id) { $0.state = .failed(SlimError.cannotWrite(folder: input).plainMessage) }
            case .failure(let error):
                change(id) { $0.state = .failed(error.plainMessage) }
            }
            return
        }
    }

    private func run(_ input: URL, _ options: ShrinkOptions, _ tools: Tools, _ flag: StopFlag, _ id: UUID) async -> Result<JobResult, SlimError> {
        let shrink = self.shrink
        // The main queue keeps the events in the order they were sent.
        let progress: @Sendable (ProgressEvent) -> Void = { [weak self] event in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.note(event, for: id) } }
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: .success(try shrink(input, options, tools, progress, { flag.value })))
                } catch let error as SlimError {
                    continuation.resume(returning: .failure(error))
                } catch {
                    continuation.resume(returning: .failure(.toolFailed(error.localizedDescription)))
                }
            }
        }
    }

    private func note(_ event: ProgressEvent, for id: UUID) {
        change(id) { row in
            guard case .working = row.state else { return }        // a late event must not undo a finished row
            row.state = .working(Self.text(for: event))
            if case .item(let done, let total, _) = event, total > 0 { row.fraction = Double(done) / Double(total) } else { row.fraction = nil }
        }
    }

    private func change(_ id: UUID, _ edit: (inout Row) -> Void) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        edit(&rows[index])
    }

    static func askForFolder() async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Slim cannot save next to the original. Choose a folder for the smaller copy."
        panel.prompt = "Save here"
        return await panel.begin() == .OK ? panel.url : nil
    }
}
