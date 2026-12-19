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
