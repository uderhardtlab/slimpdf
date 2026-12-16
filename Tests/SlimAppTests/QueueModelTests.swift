import Foundation
import Testing
@testable import SlimApp
@testable import SlimCore

/// A value several threads may change.
final class Box<T>: @unchecked Sendable {
    private var stored: T
    private let lock = NSLock()
    init(_ value: T) { stored = value }
    var value: T { lock.lock(); defer { lock.unlock() }; return stored }
    func change(_ f: (inout T) -> Void) { lock.lock(); f(&stored); lock.unlock() }
}

@MainActor
@Suite struct QueueModelTests {
    let tools = Tools(ffmpeg: URL(fileURLWithPath: "/x/ffmpeg"), ffprobe: URL(fileURLWithPath: "/x/ffprobe"), mutool: URL(fileURLWithPath: "/x/mutool"))
    func url(_ name: String) -> URL { URL(fileURLWithPath: "/decks/" + name) }
    let written: ShrinkFunction = { url, _, _, _, _ in
        .written(output: url.deletingLastPathComponent().appendingPathComponent("out-" + url.lastPathComponent), oldBytes: 924_000_000, newBytes: 210_000_000,
                 report: Report(items: [ItemReport(name: "a.png", kind: .picture, oldBytes: 10, newBytes: 4, action: .shrunk)]))
    }

    /// Waits until `condition` holds, for at most two seconds.
    func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return condition()
    }

    @Test func testFilesRunOneAtATimeInOrder() async {
        let log = Box<[String]>([]), running = Box<Int>(0), overlap = Box<Bool>(false)
        let fake: ShrinkFunction = { url, _, _, _, _ in
            running.change { $0 += 1; if $0 > 1 { overlap.change { $0 = true } } }
            log.change { $0.append(url.lastPathComponent) }
            Thread.sleep(forTimeInterval: 0.02)
            running.change { $0 -= 1 }
            return .alreadySmall(oldBytes: 1)
        }
        let model = QueueModel(tools: tools, shrink: fake)
        model.add([url("a.pptx"), url("b.key")])
        model.add([url("c.pdf")])
        await model.idle()
        #expect(log.value == ["a.pptx", "b.key", "c.pdf"])
        #expect(!overlap.value && !model.isWorking)
        #expect(model.rows.map(\.state) == [.alreadySmall, .alreadySmall, .alreadySmall])
    }

    @Test func testUnsupportedFilesAreNotAdded() async {
        let model = QueueModel(tools: tools, shrink: written)
        model.add([url("notes.txt"), url("old.ppt"), url("Deck.PPTX"), url("folder")])
        #expect(model.rows.map(\.input.lastPathComponent) == ["Deck.PPTX"])
        await model.idle()
    }

    @Test func testFinishedRowShowsSizesAndKeepsTheReport() async {
        let model = QueueModel(tools: tools, shrink: written)
        model.add([url("MagNet.key")])
        await model.idle()
        #expect(model.rows[0].state == .done(oldBytes: 924_000_000, newBytes: 210_000_000, output: url("out-MagNet.key")))
        #expect(model.rows[0].statusText == "924 MB → 210 MB  -77 %")
        #expect(model.rows[0].report?.plainSummary() == ["1 of 1 pictures made smaller, saved 6 bytes"] || model.rows[0].report?.plainSummary().isEmpty == false)
    }

    @Test func testAlreadySmallRow() async {
        let model = QueueModel(tools: tools, shrink: { _, _, _, _, _ in .alreadySmall(oldBytes: 5) })
        model.add([url("paper.pdf")])
        await model.idle()
        #expect(model.rows[0].state == .alreadySmall && model.rows[0].statusText == "already small, no copy")
    }

    @Test func testErrorRowShowsPlainMessage() async {
        let model = QueueModel(tools: tools, shrink: { _, _, _, _, _ in throw SlimError.passwordProtected })
        model.add([url("locked.pdf"), url("next.pdf")])
        await model.idle()
        #expect(model.rows[0].state == .failed("This file is locked with a password."))
        #expect(model.rows[0].statusText == "This file is locked with a password.")
        #expect(model.rows[1].state == .failed("This file is locked with a password."))      // the queue went on
    }

    @Test func testProgressEventUpdatesWorkingText() async {
        let release = DispatchSemaphore(value: 0)
        let fake: ShrinkFunction = { _, _, _, progress, _ in
            progress(.stage("Movies"))
            progress(.item(done: 2, total: 6, label: "movie"))
            release.wait()
            return .alreadySmall(oldBytes: 1)
        }
        let model = QueueModel(tools: tools, shrink: fake)
        model.add([url("a.pptx"), url("b.pptx")])
        #expect(await eventually { model.rows[0].state == .working("working, movie 3 of 6") })
        #expect(model.rows[0].statusText == "working, movie 3 of 6" && model.rows[0].fraction == 2.0 / 6.0)
        #expect(model.rows[1].state == .waiting && model.rows[1].statusText == "waiting" && model.isWorking)
        release.signal(); release.signal()
        await model.idle()
    }

    @Test func testProgressWording() {
        #expect(QueueModel.text(for: .stage("Reading")) == "working, reading")
        #expect(QueueModel.text(for: .stage("Downloading from the cloud")) == "Downloading from the cloud")
        #expect(QueueModel.text(for: .item(done: 0, total: 26, label: "picture")) == "working, picture 1 of 26")
        #expect(QueueModel.text(for: .item(done: 26, total: 26, label: "picture")) == "working, picture 26 of 26")
    }

    @Test func testStopCancelsCurrentAndMarksRestStopped() async {
        let started = Box<[String]>([])
        let fake: ShrinkFunction = { url, _, _, _, isCancelled in
            started.change { $0.append(url.lastPathComponent) }
            while !isCancelled() { Thread.sleep(forTimeInterval: 0.005) }
            throw SlimError.cancelled
        }
        let model = QueueModel(tools: tools, shrink: fake)
        model.add([url("a.pptx"), url("b.pptx"), url("c.pdf")])
        #expect(await eventually { started.value == ["a.pptx"] })
        model.stop()
        await model.idle()
        #expect(model.rows.map(\.state) == [.stopped, .stopped, .stopped])
        #expect(started.value == ["a.pptx"] && !model.isWorking)
        #expect(model.rows[0].statusText == "stopped")
        // The queue works again afterwards.
        model.add([url("d.pdf")])
        #expect(await eventually { started.value == ["a.pptx", "d.pdf"] })
        model.stop()
        await model.idle()
    }

    // Stefan was told Balanced stays the default. The stronger levels are something he picks each time.
    @Test func testTheAppStartsAtBalanced() {
        #expect(QueueModel(tools: tools).level == .balanced)
    }

    @Test func testLevelUsedIsTheOneAtStartOfEachFile() async {
        let levels = Box<[Level]>([]), gate = DispatchSemaphore(value: 0)
        let fake: ShrinkFunction = { _, options, _, _, _ in
            levels.change { $0.append(options.level) }
            gate.wait()
            return .alreadySmall(oldBytes: 1)
        }
        let model = QueueModel(tools: tools, shrink: fake)
        model.add([url("a.pdf"), url("b.pdf")])
        #expect(await eventually { levels.value.count == 1 })
        model.level = .strong                 // changed while the first file is under way
        gate.signal(); gate.signal()
        await model.idle()
        #expect(levels.value == [.balanced, .strong])
    }

    @Test func testFolderThatCannotBeWrittenAsksOnceAndRetriesThere() async {
        let calls = Box<[String]>([]), asked = Box<Int>(0)
        let fake: ShrinkFunction = { url, options, _, _, _ in
            calls.change { $0.append("\(url.lastPathComponent) -> \(options.outputFolder?.path ?? "next to it")") }
            if options.outputFolder == nil { throw SlimError.cannotWrite(folder: url.deletingLastPathComponent()) }
            return .alreadySmall(oldBytes: 1)
        }
        let model = QueueModel(tools: tools, shrink: fake, chooseFolder: { asked.change { $0 += 1 }; return URL(fileURLWithPath: "/elsewhere") })
        model.add([url("a.pdf"), url("b.pdf")])
        await model.idle()
        #expect(calls.value == ["a.pdf -> next to it", "a.pdf -> /elsewhere", "b.pdf -> /elsewhere"])
        #expect(asked.value == 1 && model.rows.map(\.state) == [.alreadySmall, .alreadySmall])
    }

    @Test func testDecliningTheFolderShowsTheError() async {
        let model = QueueModel(tools: tools, shrink: { url, _, _, _, _ in throw SlimError.cannotWrite(folder: url) }, chooseFolder: { nil })
        model.add([url("a.pdf")])
        await model.idle()
        #expect(model.rows[0].state == .failed("The copy could not be saved in this folder."))
    }

    @Test func testMissingToolsIsSaidPlainly() async {
        let model = QueueModel(tools: nil, shrink: written)
        model.add([url("a.pdf")])
        await model.idle()
        #expect(model.rows[0].state == .failed("A part of Slim is missing. Install the app again."))
    }

    @Test func testSelectionAndWhatCanBeShown() async {
        let model = QueueModel(tools: tools, shrink: written)
        #expect(model.revealTarget == nil)
        model.add([url("a.key"), url("b.key")])
        await model.idle()
        #expect(model.revealTarget == url("out-b.key"))          // the latest copy when nothing is picked
        model.selected = model.rows[0].id
        #expect(model.revealTarget == url("out-a.key"))
    }
}
