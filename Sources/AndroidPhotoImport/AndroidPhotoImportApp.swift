import AppKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Group {
            if model.settings.setupCompleted { MainView() } else { SetupFlow() }
        }
        .frame(minWidth: 620, minHeight: 520)
    }
}

/// Stops the adb server on quit, but only if this app started it.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.shutdown() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct AndroidPhotoImportApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = AppModel.shared

    var body: some Scene {
        WindowGroup("Android Photo Import") {
            RootView().environment(model)
        }
        .commands {
            CommandGroup(after: .help) {
                Button("USB Debugging Guide") { model.showGuide = true }
            }
        }
        Settings { SettingsView().environment(model) }
    }
}

@main
enum Launcher {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-previews"), i + 1 < args.count {
            MainActor.assumeIsolated { PreviewRenderer.renderAll(to: URL(fileURLWithPath: args[i + 1])) }
            return
        }
        AndroidPhotoImportApp.main()
    }
}
