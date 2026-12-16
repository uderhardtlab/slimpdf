import CryptoKit
import Foundation
import Testing
@testable import SlimCore

/// SHA-256 of a file, or of every file below a folder with its relative path.
func fingerprint(_ url: URL) -> String {
    var hash = SHA256()
    var isDir: ObjCBool = false
    FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
    if isDir.boolValue {
        for path in KeynotePackage.files(under: url) {
            hash.update(data: Data(path.utf8))
            hash.update(data: (try? Data(contentsOf: url.appendingPathComponent(path))) ?? Data())
        }
    } else {
        hash.update(data: (try? Data(contentsOf: url)) ?? Data())
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

func listing(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

@Suite struct ShrinkerTests {
    let t = TempDir("shrinker")

    /// Runs with a private temp parent, so the test can see that nothing is left in it.
    func run(_ input: URL, level: Level = .balanced, out: URL? = nil, cancel: Bool = false, parent: URL? = nil,
             progress: @escaping @Sendable (ProgressEvent) -> Void = { _ in }) throws -> JobResult {
        try Shrinker.shrink(input, options: ShrinkOptions(level: level, outputFolder: out), tools: Movies.tools,
                            progress: progress, isCancelled: { cancel }, workParent: parent ?? t.sub("tmp"))
    }

    @Test func testIsCloudOnly() {
        #expect(Shrinker.isCloudOnly(fileSize: 5, allocatedSize: 0))
        #expect(!Shrinker.isCloudOnly(fileSize: 5, allocatedSize: 4096))
        #expect(!Shrinker.isCloudOnly(fileSize: 0, allocatedSize: 0))
    }

    @Test func testFilesWithNothingOnThisMacAreFound() {
        let home = t.sub("cloud")
        let local = t.file("cloud/a.pdf", [1, 2, 3])
        let away = home.appendingPathComponent("b.pdf"); sparse(away, 300_000)
        #expect(Shrinker.cloudOnlyFiles(in: away).map(\.lastPathComponent) == ["b.pdf"])
        #expect(Shrinker.cloudOnlyFiles(in: local).isEmpty)
        // A folder deck: only the files that are away, however small the others are.
        #expect(Shrinker.cloudOnlyFiles(in: home).map(\.lastPathComponent) == ["b.pdf"])
    }

    @Test func testStopDuringACloudDownloadEndsAtOnce() {
        let home = t.sub("home"), tmp = t.sub("tmp")
        let input = home.appendingPathComponent("talk.pdf"); sparse(input, 300_000)
        let stop = Locked(false), stages = Locked<[String]>([])
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let start = Date()
        #expect(throws: SlimError.cancelled) {
            try Shrinker.shrink(input, options: ShrinkOptions(level: .balanced, outputFolder: nil), tools: Movies.tools,
                                progress: { if case .stage(let s) = $0 { stages.update { $0.append(s) } } },
                                isCancelled: { stop.value }, workParent: tmp,
                                fetch: { _, _ in stop.update { $0 = true }; gate.wait() })      // a download that never ends
        }
        #expect(Date().timeIntervalSince(start) < 10)      // the gate is still shut: coming back at all is the proof
        #expect(stages.value == ["Downloading from the cloud"])
        #expect(listing(home) == ["talk.pdf"])
        #expect(listing(tmp).isEmpty)
    }

    @Test func testCloudFileThatCannotBeFetchedIsNamedAsSuch() {
        let input = t.sub("home").appendingPathComponent("talk.pdf"); sparse(input, 300_000)
        #expect(throws: SlimError.cannotDownload) {
            try Shrinker.shrink(input, options: ShrinkOptions(level: .balanced, outputFolder: nil), tools: Movies.tools,
                                progress: { _ in }, isCancelled: { false }, workParent: t.sub("tmp"),
                                fetch: { _, _ in throw CocoaError(.fileReadUnknown) })
        }
        #expect(SlimError.cannotDownload.plainMessage.contains("cloud"))
    }

    @Test func testCloudFilesAreFetchedBeforeTheDeckIsRead() throws {
        let k = KeynoteFixture(.folder)
        sparse(k.input.appendingPathComponent("Data/ghost-9.bin"), 200_000)
        let log = Locked<[String]>([])
        _ = try Shrinker.shrink(k.input, options: ShrinkOptions(level: .balanced, outputFolder: t.sub("out")), tools: Movies.tools,
                                progress: { if case .stage(let s) = $0 { log.update { $0.append(s) } } },
                                isCancelled: { false }, workParent: t.sub("tmp"),
                                fetch: { file, stopped in
                                    try Shrinker.readThrough(file, stopped: stopped)
                                    log.update { $0.append("fetched \(file.lastPathComponent)") }
                                })
        // "Reading" must not replace the download notice while the download is still under way.
        #expect(Array(log.value.prefix(3)) == ["Downloading from the cloud", "fetched ghost-9.bin", "Reading"])
    }

    @Test func testReadThroughStopsWhenAsked() throws {
        let file = t.file("big.bin", [UInt8](repeating: 7, count: 100_000))
        let asked = Locked(0)
        try Shrinker.readThrough(file, stopped: { asked.update { $0 += 1 }; return false })
        #expect(asked.value >= 1)
        try Shrinker.readThrough(file, stopped: { true })          // returns without reading
    }

    @Test func testCopyIsWrittenNextToTheOriginal() throws {
        let home = t.sub("home"), tmp = t.sub("tmp")
        let input = PDFs.pictureHeavy(home.appendingPathComponent("talk.pdf"))
        let old = size(input)
        guard case .written(let output, let oldBytes, let newBytes, let report) = try run(input, parent: tmp) else { Issue.record("no copy"); return }
        #expect(output == home.appendingPathComponent("talk-small.pdf"))
        #expect(oldBytes == old && newBytes == size(output) && newBytes < old / 2)
        #expect(report.saved(.picture) > 0)
        #expect(listing(home) == ["talk-small.pdf", "talk.pdf"])
        #expect(listing(tmp).isEmpty)
        // A second copy never overwrites the first.
        guard case .written(let second, _, _, _) = try run(input, parent: tmp) else { Issue.record("no second copy"); return }
        #expect(second.lastPathComponent == "talk-small 2.pdf")
    }

    @Test func testOutputFolderOption() throws {
        let home = t.sub("home"), out = t.sub("out")
        let input = PDFs.pictureHeavy(home.appendingPathComponent("talk.pdf"))
        guard case .written(let output, _, _, _) = try run(input, out: out) else { Issue.record("no copy"); return }
        #expect(output == out.appendingPathComponent("talk-small.pdf"))
        #expect(listing(home) == ["talk.pdf"])
    }

    @Test func testOriginalBytesUnchangedAfterEveryOutcome() throws {
        let home = t.sub("home")
        let heavy = PDFs.pictureHeavy(home.appendingPathComponent("heavy.pdf"))
        let words = PDFs.make(home.appendingPathComponent("words.pdf"), [PDFs.Page(text: "Only words")])
        let junk = t.file("home/junk.pptx", Array("not a deck".utf8))
        let keynote = KeynoteFixture(.folder)          // kept alive: its folder goes away with it
        var outcomes: [String] = []
        for (input, cancel) in [(heavy, false), (words, false), (junk, false), (heavy, true), (keynote.input, false)] {
            let before = fingerprint(input)
            do {
                switch try run(input, out: t.sub("out"), cancel: cancel) {
                case .written: outcomes.append("written")
                case .alreadySmall: outcomes.append("small")
                }
            } catch { outcomes.append("\(error)") }
            #expect(exists(input) && fingerprint(input) == before, "\(input.lastPathComponent) cancel \(cancel)")
        }
        #expect(outcomes == ["written", "small", "damaged", "cancelled", "written"])
    }

    // Review Focus 2
    @Test func testTextOnlyPDFIsAlreadySmall() throws {
        let home = t.sub("home")
        let input = PDFs.make(home.appendingPathComponent("words.pdf"), [PDFs.Page(text: "Only words"), PDFs.Page(text: "More words")])
        #expect(try run(input) == .alreadySmall(oldBytes: size(input)))
        #expect(listing(home) == ["words.pdf"])          // testUnderFivePercentWritesNoCopy
    }

    @Test func testACopyMustSaveEnoughToBeWorthASecondFile() {
        // At least 5 percent, and at least 100 KB.
        #expect(Shrinker.isWorthKeeping(oldBytes: 100_000_000, newBytes: 94_000_000))
        #expect(!Shrinker.isWorthKeeping(oldBytes: 100_000_000, newBytes: 96_000_000))
        #expect(!Shrinker.isWorthKeeping(oldBytes: 9_000, newBytes: 6_000))
        #expect(!Shrinker.isWorthKeeping(oldBytes: 1_000_000, newBytes: 950_000))
        #expect(Shrinker.isWorthKeeping(oldBytes: 1_000_000, newBytes: 890_000))
        #expect(!Shrinker.isWorthKeeping(oldBytes: 500, newBytes: 900))
    }

    @Test func testDeckWithoutMediaIsAlreadySmall() throws {
        let home = t.sub("home")
        let f = PPTXFixture(); f.addPart("ppt/slides/slide1.xml", shapes: "")
        let input = f.zip(to: home.appendingPathComponent("plain.pptx"))
        #expect(try run(input) == .alreadySmall(oldBytes: size(input)))
        #expect(listing(home) == ["plain.pptx"])
    }

    @Test func testCancelLeavesNoFilesBehind() {
        let home = t.sub("home"), tmp = t.sub("tmp")
        let input = PPTXFixture.mediaDeck().zip(to: home.appendingPathComponent("deck.pptx"))
        #expect(throws: SlimError.cancelled) { try run(input, cancel: true, parent: tmp) }
        #expect(listing(home) == ["deck.pptx"] && listing(tmp).isEmpty)
    }

    @Test func testCancelPartWayLeavesNoFilesBehind() {
        let home = t.sub("home"), tmp = t.sub("tmp")
        let input = PPTXFixture.mediaDeck().zip(to: home.appendingPathComponent("deck.pptx"))
        let stop = Locked<Bool>(false)
        #expect(throws: SlimError.cancelled) {
            try Shrinker.shrink(input, options: ShrinkOptions(), tools: Movies.tools,
                                progress: { if case .item = $0 { stop.update { $0 = true } } },      // stop once the first picture is done
                                isCancelled: { stop.value }, workParent: tmp)
        }
        #expect(listing(home) == ["deck.pptx"] && listing(tmp).isEmpty)
    }

    @Test func testWorkFolderRemovedOnError() {
        let home = t.sub("home"), tmp = t.sub("tmp")
        let junk = t.file("home/junk.key", Array("not a keynote file at all, just words".utf8))
        #expect(throws: SlimError.damaged) { try run(junk, parent: tmp) }
        #expect(listing(tmp).isEmpty && listing(home) == ["junk.key"])
    }

    @Test func testUnknownExtensionAndMissingFile() {
        #expect(throws: SlimError.unsupported) { try run(t.file("notes.txt", [1, 2, 3])) }
        #expect(throws: SlimError.unsupported) { try run(t.file("old.ppt", [1, 2, 3])) }
        #expect(throws: SlimError.damaged) { try run(t.url.appendingPathComponent("gone.pdf")) }
    }

    @Test func testFolderThatCannotBeWrittenIsNamedBeforeAnyWork() {
        let input = PDFs.pictureHeavy(t.url.appendingPathComponent("talk.pdf"))
        let missing = t.url.appendingPathComponent("no such folder")
        #expect(throws: SlimError.cannotWrite(folder: missing)) { try run(input, out: missing) }
    }

    // Review Focus 1
    @Test func testAwkwardPath() throws {
        let home = t.sub("#grants & applications @FAU/FOR???? Über")
        let name = String(repeating: "Zellen im Gewebe, ", count: 11) + "ä"          // 199 characters
        let input = PDFs.pictureHeavy(home.appendingPathComponent(name + ".pdf"))
        guard case .written(let output, _, _, _) = try run(input) else { Issue.record("no copy"); return }
        #expect(output.lastPathComponent == name + "-small.pdf")
        #expect(exists(output))
    }

    @Test func testVeryLongNameIsCutToFit() throws {
        let home = t.sub("home")
        let name = String(repeating: "ü", count: 120)                                 // 240 bytes: no room for "-small.pdf"
        let input = home.appendingPathComponent(name + ".pdf")
        let out = try OutputNaming.outputURL(for: input, in: nil)
        #expect(out.lastPathComponent.utf8.count <= 255)
        #expect(out.lastPathComponent.hasSuffix("-small.pdf") && out.lastPathComponent.hasPrefix("üüü"))
        #expect((try? Data([1]).write(to: out)) != nil)                               // the file system accepts the name
        let second = try OutputNaming.outputURL(for: input, in: nil)
        #expect(second != out && second.lastPathComponent.hasSuffix("-small 2.pdf") && second.lastPathComponent.utf8.count <= 255)
    }

    // Review Focus 3
    @Test func testTruncatedDeckThrowsDamagedAndLeavesNothing() throws {
        let home = t.sub("home"), tmp = t.sub("tmp")
        let whole = PPTXFixture.mediaDeck().zip(to: t.url.appendingPathComponent("whole.pptx"))
        let bytes = try Data(contentsOf: whole)
        let cut = t.file("home/cut.pptx", bytes.prefix(bytes.count / 2))
        #expect(throws: SlimError.damaged) { try run(cut, parent: tmp) }
        #expect(listing(home) == ["cut.pptx"] && listing(tmp).isEmpty)
    }

    @Test func testEncryptedPPTXThrowsPasswordProtected() {
        let locked = t.file("locked.pptx", [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1] + [UInt8](repeating: 0, count: 600))
        #expect(throws: SlimError.passwordProtected) { try run(locked) }
    }

    @Test(arguments: [FileKind.pptx, .keynote, .pdf]) func testRunTwiceSecondIsAlreadySmall(_ kind: FileKind) throws {
        let home = t.sub("home")
        let input: URL
        switch kind {
        case .pptx: input = PPTXFixture.mediaDeck().zip(to: home.appendingPathComponent("deck.pptx"))
        case .keynote:
            input = home.appendingPathComponent("deck.key")
            let fixture = KeynoteFixture(.singleFile)
            try FileManager.default.copyItem(at: fixture.input, to: input)
        case .pdf: input = PDFs.pictureHeavy(home.appendingPathComponent("deck.pdf"))
        }
        guard case .written(let first, _, let newBytes, _) = try run(input) else { Issue.record("no copy"); return }
        #expect(try run(first) == .alreadySmall(oldBytes: newBytes))
        #expect(listing(home).count == 2)
    }

    @Test func testKeynoteFolderFormGivesAFolder() throws {
        let home = t.sub("home")
        let input = home.appendingPathComponent("deck.key")
        let fixture = KeynoteFixture(.folder)
        try FileManager.default.copyItem(at: fixture.input, to: input)
        guard case .written(let output, let oldBytes, let newBytes, _) = try run(input) else { Issue.record("no copy"); return }
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: output.path, isDirectory: &isDir) && isDir.boolValue)
        #expect(output.lastPathComponent == "deck-small.key" && newBytes < oldBytes && oldBytes > 1_000_000)
    }

    @Test func testProgressNamesTheStages() throws {
        let log = EventLog()
        _ = try run(PDFs.pictureHeavy(t.url.appendingPathComponent("talk.pdf")), progress: { log.add($0) })
        #expect(log.all.contains(.stage("Reading")) && log.all.contains(.stage("Saving")))
    }
}

@Suite struct CommandLineTests {
    let t = TempDir("cli")

    final class Lines: @unchecked Sendable {
        private var all: [String] = []; private let lock = NSLock()
        func add(_ s: String) { lock.lock(); all.append(s); lock.unlock() }
        var value: [String] { lock.lock(); defer { lock.unlock() }; return all }
    }

    @Test func testOneLinePerFileAndExitCode() {
        let out = Lines()
        let fake: ShrinkFunction = { url, options, _, _, _ in
            switch url.lastPathComponent {
            case "big.key": return .written(output: url, oldBytes: 924_000_000, newBytes: 210_000_000, report: Report())
            case "lean.pdf": return .alreadySmall(oldBytes: 400_000)
            default: throw SlimError.passwordProtected
            }
        }
        let code = SlimCLI.run(["shrink", "/x/big.key", "/x/lean.pdf"], tools: Movies.tools, out: { out.add($0) }, shrink: fake)
        #expect(code == 0)
        #expect(out.value == ["big.key  924 MB → 210 MB  -77 %", "lean.pdf  already small, no copy made"])
        let failing = Lines()
        #expect(SlimCLI.run(["shrink", "/x/locked.pptx", "/x/big.key"], tools: Movies.tools, out: { failing.add($0) }, shrink: fake) == 1)
        #expect(failing.value == ["locked.pptx  This file is locked with a password.", "big.key  924 MB → 210 MB  -77 %"])
    }

    @Test func testOptionsReachTheShrinker() {
        let seen = Locked<[String]>([])
        let fake: ShrinkFunction = { url, options, _, _, _ in
            seen.update { $0.append("\(options.level.rawValue) \(options.outputFolder?.path ?? "-")") }
            return .alreadySmall(oldBytes: 1)
        }
        #expect(SlimCLI.run(["shrink", "--level", "strong", "--out", "/tmp/o", "a.pdf"], tools: Movies.tools, out: { _ in }, shrink: fake) == 0)
        #expect(SlimCLI.run(["shrink", "a.pdf"], tools: Movies.tools, out: { _ in }, shrink: fake) == 0)
        #expect(SlimCLI.run(["shrink", "--level", "smallest", "a.pdf"], tools: Movies.tools, out: { _ in }, shrink: fake) == 0)
        #expect(seen.value == ["strong /tmp/o", "balanced -", "smallest -"])
        #expect(SlimCLI.usage.contains("gentle|balanced|strong|smallest"))
    }

    @Test func testBadUsageExitsWithTwo() {
        let out = Lines()
        for args in [[], ["shrink"], ["shrink", "--level", "max", "a.pdf"], ["frobnicate"], ["shrink", "--out"], ["compare-folders", "/a"]] as [[String]] {
            #expect(SlimCLI.run(args, tools: Movies.tools, out: { out.add($0) }) == 2, "\(args)")
        }
        #expect(out.value.allSatisfy { $0.contains("slim shrink") })
    }

    @Test func testCompareFoldersListsWorstFirst() {
        let a = t.sub("a"), b = t.sub("b")
        let photo = Pictures.image(.photo, 200, 150)
        Pictures.write([photo], .png, to: a.appendingPathComponent("same.png"))
        Pictures.write([photo], .png, to: b.appendingPathComponent("same.png"))
        Pictures.write([photo], .png, to: a.appendingPathComponent("changed.png"))
        Pictures.write([Pictures.image(.flat, 200, 150)], .png, to: b.appendingPathComponent("changed.png"))
        Pictures.write([photo], .png, to: a.appendingPathComponent("only-here.png"))
        let out = Lines()
        #expect(SlimCLI.run(["compare-folders", a.path, b.path], tools: Movies.tools, out: { out.add($0) }) == 0)
        #expect(out.value.count == 3)
        #expect(out.value[0].hasPrefix("changed.png  mean 0.") && out.value[1] == "same.png  mean 1.0000  worst 1.0000")
        #expect(out.value[2] == "only-here.png  missing in the second folder")
    }

    @Test func testARealRunThroughTheCommandLine() {
        let input = PDFs.pictureHeavy(t.url.appendingPathComponent("talk.pdf"))
        let out = Lines()
        #expect(SlimCLI.run(["shrink", input.path], tools: Movies.tools, out: { out.add($0) }) == 0)
        #expect(out.value.count == 1 && out.value[0].hasPrefix("talk.pdf  ") && out.value[0].contains(" → ") && out.value[0].hasSuffix(" %"))
        #expect(exists(t.url.appendingPathComponent("talk-small.pdf")))
    }
}

@Suite struct AbandonableTests {
    @Test func testResultAndErrorsComeBack() throws {
        #expect(try Abandonable.run(isCancelled: { false }) { _ in 7 } == 7)
        #expect(throws: SlimError.damaged) { try Abandonable.run(isCancelled: { false }) { _ -> Int in throw SlimError.damaged } }
    }

    @Test func testStopDoesNotWaitForBlockedWork() {
        let gate = DispatchSemaphore(value: 0)
        let stop = Locked(false), told = Locked<Bool?>(nil)
        let start = Date()
        #expect(throws: SlimError.cancelled) {
            try Abandonable.run(isCancelled: { stop.value }) { stopped in
                stop.update { $0 = true }
                gate.wait()                                 // a read that does not come back
                told.update { $0 = stopped() }
            }
        }
        #expect(Date().timeIntervalSince(start) < 10)      // the gate is still shut: coming back at all is the proof
        // The work left behind learns that nobody waits for it any more.
        gate.signal()
        let limit = Date().addingTimeInterval(3)
        while told.value == nil, Date() < limit { Thread.sleep(forTimeInterval: 0.01) }
        #expect(told.value == true)
    }

    @Test func testWorkIsToldAboutAStopItCanSeeItself() throws {
        let stop = Locked(false)
        #expect(throws: SlimError.cancelled) {
            try Abandonable.run(isCancelled: { stop.value }) { stopped in
                stop.update { $0 = true }
                if stopped() { throw SlimError.cancelled }
            }
        }
    }
}
