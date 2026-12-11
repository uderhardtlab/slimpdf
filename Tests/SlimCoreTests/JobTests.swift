import Foundation
import Testing
@testable import SlimCore

@Suite struct JobTests {
    @Test func testFileKindByExtensionCaseInsensitive() {
        #expect(FileKind.detect(URL(fileURLWithPath: "/a/Talk.KEY")) == .keynote)
        #expect(FileKind.detect(URL(fileURLWithPath: "/a/deck.pptx")) == .pptx)
        #expect(FileKind.detect(URL(fileURLWithPath: "/a/paper.Pdf")) == .pdf)
        #expect(FileKind.detect(URL(fileURLWithPath: "/a/old.ppt")) == nil)
        #expect(FileKind.detect(URL(fileURLWithPath: "/a/notes.docx")) == nil)
    }

    @Test func testDiskSpaceNeedsThreeTimesInput() {
        #expect(DiskSpace.isEnough(inputBytes: 100, availableBytes: 299) == false)
        #expect(DiskSpace.isEnough(inputBytes: 100, availableBytes: 300) == true)
    }

    @Test func testDiskSpaceCheckThrowsWithNeededAmount() {
        let huge = Int64.max / 4
        #expect(throws: SlimError.notEnoughDiskSpace(needed: huge * 3)) {
            try DiskSpace.check(inputBytes: huge, at: FileManager.default.temporaryDirectory)
        }
    }

    @Test func testMessagesArePlain() {
        let all: [SlimError] = [.unsupported, .passwordProtected, .signedPDF, .damaged, .oldKeynote, .notEnoughDiskSpace(needed: 3_000_000_000),
                                .cannotWrite(folder: URL(fileURLWithPath: "/x")), .checkFailed("detail"), .qualityNotMet,
                                .toolFailed("ffmpeg exit 1"), .cancelled]
        for e in all {
            let m = e.plainMessage
            #expect(!m.isEmpty)
            #expect(m.count < 90, "too long: \(m)")
            #expect(!m.contains("—") && !m.contains("–"), "dash in: \(m)")
            #expect(!m.contains("ffmpeg") && !m.contains("detail"), "leaks internals: \(m)")
        }
        #expect(SlimError.notEnoughDiskSpace(needed: 3_000_000_000).plainMessage.contains("3 GB"))
        #expect(SlimError.oldKeynote.plainMessage.contains("Keynote"))
        #expect(Set(all.map(\.plainMessage)).count == all.count)
    }

    @Test func testByteFormat() {
        #expect(ByteFormat.string(924_000_000) == "924 MB")
        #expect(ByteFormat.string(4_800_000) == "4.8 MB")
        #expect(ByteFormat.string(1_250_000_000) == "1.3 GB")
        #expect(ByteFormat.string(410_000) == "410 KB")
        #expect(ByteFormat.string(0) == "0 KB")
        #expect(ByteFormat.string(8_000_000) == "8 MB")
        #expect(ByteFormat.string(9_960_000) == "10 MB")
        #expect(ByteFormat.string(3_000_000_000) == "3 GB")
        #expect(ByteFormat.percentSaved(old: 924, new: 210) == "-77 %")
    }

    @Test func testReportSumsSavingsPerKind() {
        let r = Report(items: [
            ItemReport(name: "a.png", kind: .picture, oldBytes: 10_000_000, newBytes: 2_000_000, action: .shrunk),
            ItemReport(name: "b.jpg", kind: .picture, oldBytes: 5_000_000, newBytes: 5_000_000, action: .kept(reason: "already small")),
            ItemReport(name: "c.mp4", kind: .movie, oldBytes: 100_000_000, newBytes: 40_000_000, action: .shrunk),
        ])
        #expect(r.saved(.picture) == 8_000_000)
        #expect(r.saved(.movie) == 60_000_000)
        #expect(r.plainSummary() == [
            "1 of 2 pictures made smaller, saved 8 MB",
            "1 of 1 movies made smaller, saved 60 MB",
            "Left as it was: 1 (already small)",
        ])
    }

    @Test func testEmptyReportSaysNothingToShrink() {
        #expect(Report(items: []).plainSummary() == ["No pictures or movies to make smaller"])
    }
}
