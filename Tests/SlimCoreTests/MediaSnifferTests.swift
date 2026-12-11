import Foundation
import Testing
@testable import SlimCore

@Suite struct MediaSnifferTests {
    let t = TempDir()
    private func type(_ bytes: [UInt8], name: String = "x") -> MediaType { MediaSniffer.type(of: t.file(name, bytes)) }
    private func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }

    @Test func testJPEG() { #expect(type([0xFF, 0xD8, 0xFF, 0xE0, 0, 16]) == .jpeg) }
    @Test func testPNG() { #expect(type([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]) == .png) }
    @Test func testTIFFBothByteOrders() {
        #expect(type(ascii("II") + [42, 0, 8, 0, 0, 0]) == .tiff)
        #expect(type(ascii("MM") + [0, 42, 0, 0, 0, 8]) == .tiff)
    }
    @Test func testGIF() { #expect(type(ascii("GIF89a") + [1, 0]) == .gif) }
    @Test func testHEIC() { #expect(type([0, 0, 0, 24] + ascii("ftypheic") + [0, 0, 0, 0]) == .heic) }
    @Test func testMP4Movie() { #expect(type([0, 0, 0, 24] + ascii("ftypisom") + [0, 0, 2, 0]) == .movie) }
    @Test func testQuickTimeMovieWithoutFtyp() { #expect(type([0, 0, 0, 8] + ascii("wide") + [0, 0, 0, 0] + ascii("mdat")) == .movie) }
    @Test func testAVIMovie() { #expect(type(ascii("RIFF") + [0, 0, 0, 0] + ascii("AVI LIST")) == .movie) }
    @Test func testWaveAudioIsNotAMovie() { #expect(type(ascii("RIFF") + [0, 0, 0, 0] + ascii("WAVEfmt ")) == .other) }
    @Test func testMovieWithoutExtensionIsStillAMovie() {
        #expect(type([0, 0, 0, 24] + ascii("ftypmp42") + [0, 0, 0, 0], name: "Hu2") == .movie)
    }
    @Test func testExtensionIsIgnored() { #expect(type([0xFF, 0xD8, 0xFF, 0xE1], name: "really.png") == .jpeg) }
    @Test func testZeroByteAndUnknownAreOther() {
        #expect(type([]) == .other)
        #expect(type(ascii("hello world, not media")) == .other)
        #expect(MediaSniffer.type(of: t.url.appendingPathComponent("missing")) == .other)
    }
}
