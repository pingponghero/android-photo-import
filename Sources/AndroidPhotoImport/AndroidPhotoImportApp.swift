import AppKit
import SwiftUI
import TransferKit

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

/// "Check for Updates…": asks GitHub for the latest release and, if there is one, offers to open its page.
@MainActor
enum UpdatePrompt {
    static func run() async {
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        let result = await UpdateChecker().check(currentVersion: current)
        let alert = NSAlert()
        switch result {
        case .available(let version, let url):
            alert.messageText = "Version \(version) is available"
            alert.informativeText = "You have \(current). The download page opens in your browser; replace the app in Applications with the new one. Your settings and history are kept."
            alert.addButton(withTitle: "Open Download Page")
            alert.addButton(withTitle: "Not Now")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
        case .upToDate(let current):
            alert.messageText = "You're up to date"
            alert.informativeText = "Android Photo Import \(current) is the latest version."
            alert.runModal()
        case .failed(let why):
            alert.alertStyle = .warning
            alert.messageText = "Couldn't check for updates"
            alert.informativeText = why
            alert.runModal()
        }
    }
}

struct AndroidPhotoImportApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = AppModel.shared

    var body: some Scene {
        WindowGroup("Android Photo Import") {
            RootView().environment(model)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Task { await UpdatePrompt.run() } }
            }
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
        // Self-test of drag-out on a real phone: asks the same file-promise code Finder calls on a
        // drop to write one phone file to DEST. Usage: --selftest-promise /sdcard/Folder/name.jpg DEST_DIR
        if let i = args.firstIndex(of: "--selftest-promise"), i + 2 < args.count {
            selfTestPromise(remote: args[i + 1], destDir: URL(fileURLWithPath: args[i + 2]))
            return
        }
        if let i = args.firstIndex(of: "--render-import"), i + 1 < args.count {
            MainActor.assumeIsolated { PreviewRenderer.renderImport(to: URL(fileURLWithPath: args[i + 1])) }
            return
        }
        if let i = args.firstIndex(of: "--render-browser"), i + 1 < args.count {
            _ = NSApplication.shared
            var done = false
            Task { @MainActor in await PreviewRenderer.renderBrowser(to: URL(fileURLWithPath: args[i + 1])); done = true }
            while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            return
        }
        AndroidPhotoImportApp.main()
    }
}

/// See `--selftest-promise` above.
func selfTestPromise(remote: String, destDir: URL) {
    setvbuf(stdout, nil, _IONBF, 0)
    _ = NSApplication.shared
    guard let adb = try? AdbTransport.locateAdb() else { print("FAIL no adb"); exit(1) }
    let session = AdbSession(adbURL: adb)
    var finished = false
    var passed = false
    // Keep the main run loop turning while the async work runs: Foundation's Process needs it.
    Task.detached {
        defer { session.shutdown(); finished = true }
        guard case .connected = await session.currentState() else { print("FAIL phone not connected"); return }
        let folder = (remote as NSString).deletingLastPathComponent
        guard let file = (try? await session.transport.listFiles(in: folder))?.first(where: { $0.path == remote }) else {
            print("FAIL file not found on phone"); return
        }
        let delegate = PromiseDelegate(fetcher: FileFetcher(transport: session.transport))
        let provider = NSFilePromiseProvider(fileType: "public.data", delegate: delegate)
        provider.userInfo = PromiseInfo(file: file)
        let name = delegate.filePromiseProvider(provider, fileNameForType: "public.data")
        let target = destDir.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let started = Date()
        let error: Error? = await withCheckedContinuation { cont in
            delegate.filePromiseProvider(provider, writePromiseTo: target) { cont.resume(returning: $0) }
        }
        if let error { print("FAIL \(error)"); return }
        let attrs = try? FileManager.default.attributesOfItem(atPath: target.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value
        let mtime = attrs?[.modificationDate] as? Date
        print("name promised: \(name)")
        print("written: \(target.path)")
        print("size \(size ?? -1) (phone: \(file.size)), timestamp kept: \(mtime.map { abs($0.timeIntervalSince(file.mtime)) < 2 } ?? false), took \(String(format: "%.2f", Date().timeIntervalSince(started)))s")
        passed = size == file.size
    }
    while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    print(passed ? "PASS" : "FAIL")
    exit(passed ? 0 : 1)
}
