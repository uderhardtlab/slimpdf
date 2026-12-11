import SwiftUI
import SlimCore

@main
struct SlimApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Slim", id: "main") {
            ContentView(model: AppDelegate.model)
        }
        .defaultSize(width: 560, height: 470)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static let model = QueueModel(tools: try? Tools.locate())

    /// Files dropped on the Dock icon, or opened with "Open With", join the same list.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { Self.model.add(urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quitting while a file is under way stops it cleanly first, so no helper keeps running and nothing half-made stays behind.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard Self.model.isWorking else { return .terminateNow }
            Self.model.stop()
            Task { @MainActor in
                await Self.model.idle()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }
}
