import AppKit
import SwiftUI
import TransferKit

/// `AndroidPhotoImport --render-previews DIR` writes PNGs of the main screens in each state,
/// so the UI can be reviewed (and regression-checked) without a person clicking through it.
@MainActor
enum PreviewRenderer {
    static func renderAll(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let phone = DeviceInfo(serial: "EXAMPLE0SERIAL", model: "SM_S911U")
        var done = AppSettings(); done.libraryPath = "/Users/you/Pictures/Photos"; done.setupCompleted = true
        done.backupPath = "/Volumes/Backup/Photos"; done.backupQuestionAnswered = true
        var partial = AppSettings(); partial.libraryPath = "/Users/you/Pictures/Photos"

        let screens: [(String, AppModel)] = [
            ("1-setup-tools-missing", .forPreview(adb: .missing, connection: .noDevice, step: .tools)),
            ("2-setup-tools-installing", .forPreview(adb: .installing(0.42), connection: .noDevice, step: .tools)),
            ("3-setup-phone-nodevice", .forPreview(adb: .ready(path: "/x"), connection: .noDevice, step: .phone)),
            ("4-setup-phone-unauthorized", .forPreview(adb: .ready(path: "/x"), connection: .unauthorized(phone), step: .phone)),
            ("5-setup-phone-connected", .forPreview(adb: .ready(path: "/x"), connection: .connected(phone), step: .phone)),
            ("6-setup-library", .forPreview(adb: .ready(path: "/x"), connection: .connected(phone), settings: partial, step: .library)),
            ("7-setup-backup", .forPreview(adb: .ready(path: "/x"), connection: .connected(phone), settings: partial, step: .backup)),
            ("8-main-connected", .forPreview(adb: .ready(path: "/x"), connection: .connected(phone), settings: done,
                preview: PhonePreview(newCount: 2341, newBytes: 8_200_000_000, alreadySynced: 4118, folders: 14, conflicts: 0))),
            ("9-main-offline", .forPreview(adb: .ready(path: "/x"), connection: .offline(phone), settings: done)),
            ("10-main-multiple", .forPreview(adb: .ready(path: "/x"), connection: .multiple([phone, DeviceInfo(serial: "B", model: "Pixel_8")]), settings: done)),
        ]
        for (name, model) in screens { write(RootView().environment(model), name: name, dir: dir) }
        let guide = AppModel.forPreview(adb: .ready(path: "/x"), connection: .noDevice)
        write(GuideSheet().environment(guide).frame(width: 560, height: 620), name: "11-guide", dir: dir)
        print("rendered \(screens.count + 1) previews to \(dir.path)")
    }

    /// Renders through a real (never shown) window, so AppKit-backed controls such as buttons
    /// draw properly. SwiftUI's ImageRenderer shows them as placeholder boxes.
    /// Renders the phone browser with the pretend phone: grid, thumbnails, checkmarks, selection.
    static func renderBrowser(to dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let phone = PreviewTransport()
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("api-preview-lib-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: library) }
        let template = try! FolderTemplate()
        for f in phone.onMacNames() {                       // pretend these were imported earlier
            guard let date = DateResolver.dateFromFilename(f.name) else { continue }
            let folder = library.appendingPathComponent(template.render(date))
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data(count: Int(f.size)).write(to: folder.appendingPathComponent(f.name))
        }
        let cache = ThumbnailCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent("api-preview-cache-\(UUID().uuidString)"))
        let browser = BrowserModel(transport: phone, library: LibraryIndex(root: library, template: template), cache: cache)
        var settings = AppSettings(); settings.libraryPath = library.path; settings.setupCompleted = true
        let deviceInfo = DeviceInfo(serial: "EXAMPLE0SERIAL", model: "SM_S911U")
        let model = AppModel.forPreview(adb: .ready(path: "/x"), connection: .connected(deviceInfo), settings: settings, browser: browser)
        await browser.loadSidebar()
        browser.selection = Set(browser.items.prefix(3).map(\.id))
        let host = NSHostingView(rootView: MainView(initialSelection: .phone("/sdcard/DCIM/Camera")).environment(model)
            .background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 640)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        for _ in 0..<40 {                                    // let the cells appear and their thumbnails arrive
            host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
            // Suspend (don't spin a nested run loop): that lets the cells' own tasks run on the main actor.
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("20-browser.png"))
        }
        print("rendered browser to \(dir.path)")
    }

    private static func write<V: View>(_ view: V, name: String, dir: URL) {
        _ = NSApplication.shared
        let size = NSSize(width: 720, height: name.hasPrefix("11") ? 620 : 560)
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { print("no bitmap for \(name)"); return }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("\(name).png"))
        }
    }
}
