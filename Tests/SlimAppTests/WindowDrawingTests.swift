import AppKit
import SwiftUI
import Testing
@testable import SlimApp
@testable import SlimCore

/// A helper, not a check: draws the app's window content into a PNG without ever showing a window.
/// `SLIM_DRAW_WINDOW=<folder> swift test --filter drawTheWindowContentWithoutShowingIt`
/// Nothing appears on screen: the process may not become an app (no Dock icon, no focus), and the
/// window that holds the view is never ordered in.
@MainActor
@Suite struct WindowDrawingTests {
    @Test func drawTheWindowContentWithoutShowingIt() throws {
        guard let folder = ProcessInfo.processInfo.environment["SLIM_DRAW_WINDOW"] else { return }
        NSApplication.shared.setActivationPolicy(.prohibited)
        for level in Level.allCases {
            let model = QueueModel(tools: nil)
            model.level = level
            let view = NSHostingView(rootView: ContentView(model: model).background(Color(nsColor: .windowBackgroundColor)))
            view.appearance = NSAppearance(named: .aqua)
            view.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
            let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("window-\(level.rawValue).png"))
            print("CAL \(level.rawValue): ideal size \(view.fittingSize), window visible \(window.isVisible)")
        }
    }
}
