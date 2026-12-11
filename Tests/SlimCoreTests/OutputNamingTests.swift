import Foundation
import Testing
@testable import SlimCore

@Suite struct OutputNamingTests {
    @Test func testAddsSmallBeforeExtension() throws {
        let t = TempDir(); let input = t.file("deck.key", [1])
        #expect(try OutputNaming.outputURL(for: input, in: nil).lastPathComponent == "deck-small.key")
    }

    @Test func testNumbersWhenNameIsTaken() throws {
        let t = TempDir(); let input = t.file("deck.key", [1])
        _ = t.file("deck-small.key", [1])
        #expect(try OutputNaming.outputURL(for: input, in: nil).lastPathComponent == "deck-small 2.key")
        _ = t.file("deck-small 2.key", [1])
        #expect(try OutputNaming.outputURL(for: input, in: nil).lastPathComponent == "deck-small 3.key")
    }

    @Test func testFolderFormDeckIsNamedLikeAFile() throws {
        let t = TempDir(); let deck = t.sub("talk.key")
        _ = t.sub("talk-small.key")
        #expect(try OutputNaming.outputURL(for: deck, in: nil).lastPathComponent == "talk-small 2.key")
    }

    @Test func testOtherFolderIsUsedWhenGiven() throws {
        let t = TempDir(); let input = t.file("a/paper.pdf", [1]); let other = t.sub("b")
        let out = try OutputNaming.outputURL(for: input, in: other)
        #expect(out.deletingLastPathComponent().standardizedFileURL == other.standardizedFileURL)
        #expect(out.lastPathComponent == "paper-small.pdf")
    }

    @Test func testNameWithDotsKeepsOnlyLastExtension() throws {
        let t = TempDir(); let input = t.file("v1.2 final.pptx", [1])
        #expect(try OutputNaming.outputURL(for: input, in: nil).lastPathComponent == "v1.2 final-small.pptx")
    }

    // Review Focus 5
    @Test func testReadOnlyFolderThrowsCannotWrite() throws {
        let t = TempDir(); let input = t.file("ro/deck.key", [1])
        let ro = input.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: ro.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ro.path) }
        #expect(throws: SlimError.cannotWrite(folder: ro)) { try OutputNaming.outputURL(for: input, in: nil) }
    }
}
