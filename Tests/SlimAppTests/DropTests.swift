import AppKit
import Foundation
import Testing
@testable import SlimApp

@MainActor
@Suite struct DropTests {
    /// What a drag from Finder hands over: one provider per file, each carrying a file address.
    @Test func testDroppedFilesArriveAsAddressesInOrder() async {
        let files = ["/decks/#grants & more/Über uns.key", "/decks/b.pptx", "/decks/c.pdf"].map { URL(fileURLWithPath: $0) }
        var providers = files.map { NSItemProvider(object: $0 as NSURL) }
        providers.insert(NSItemProvider(object: "just some text" as NSString), at: 1)      // not a file: ignored
        let got: [URL] = await withCheckedContinuation { done in
            ContentView.urls(from: providers) { done.resume(returning: $0) }
        }
        #expect(got.map(\.path) == files.map(\.path))
    }

    @Test func testNothingUsableDeliversAnEmptyList() async {
        let got: [URL] = await withCheckedContinuation { done in
            ContentView.urls(from: [NSItemProvider(object: "text" as NSString)]) { done.resume(returning: $0) }
        }
        #expect(got.isEmpty)
    }
}
