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
        // The month view: same grid, filtered to one month, opened from the month picker.
        let monthBrowser = BrowserModel(transport: phone, library: LibraryIndex(root: library, template: template), cache: cache)
        monthBrowser.items = browser.items
        monthBrowser.selection = Set(browser.items.prefix(2).map(\.id))
        let key = MonthKey(year: 2026, month: 12)
        let summary = MonthSummary(key: key, folder: "2026/[12] December", newCount: browser.items.count - browser.onMacCount,
                                   newBytes: 0, alreadyOnMac: browser.onMacCount)
        let imp = ImportModel(app: model, stage: .ready, months: [summary], selected: [key])
        let host2 = NSHostingView(rootView: MonthDetailView(model: imp, browser: monthBrowser, month: summary)
            .background(Color(nsColor: .windowBackgroundColor)))
        host2.frame = NSRect(x: 0, y: 0, width: 860, height: 600)
        let window2 = NSWindow(contentRect: host2.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window2.contentView = host2
        for _ in 0..<40 { host2.layoutSubtreeIfNeeded(); host2.displayIfNeeded(); try? await Task.sleep(nanoseconds: 100_000_000) }
        if let rep = host2.bitmapImageRepForCachingDisplay(in: host2.bounds) {
            host2.cacheDisplay(in: host2.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("21-month-detail.png"))
        }
        print("rendered browser to \(dir.path)")
    }

    /// Renders the import screens (month picker, pre-flight, progress, report) with made-up data.
    static func renderImport(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lib = FileManager.default.temporaryDirectory.appendingPathComponent("api-preview-import-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: lib) }
        var settings = AppSettings(); settings.libraryPath = lib.path; settings.setupCompleted = true
        settings.backupPath = "/Volumes/Backup/Photos"
        let app = AppModel.forPreview(adb: .ready(path: "/x"), connection: .connected(DeviceInfo(serial: "R3CW", model: "SM_S911U")), settings: settings)
        let template = try! FolderTemplate()
        func month(_ y: Int, _ m: Int, new: Int, gb: Double, have: Int = 0, conflicts: Int = 0) -> MonthSummary {
            var s = MonthSummary(key: MonthKey(year: y, month: m), folder: template.render(ResolvedDate(year: y, month: m, day: 1, source: .filename)))
            s.newCount = new; s.newBytes = Int64(gb * 1e9); s.alreadyOnMac = have; s.conflicts = conflicts; return s
        }
        let months = [month(2026, 12, new: 56, gb: 0.24), month(2026, 11, new: 35, gb: 0.43, have: 12), month(2026, 10, new: 0, gb: 0, have: 66),
                      month(2026, 9, new: 132, gb: 1.1, conflicts: 2), month(2026, 1, new: 59, gb: 0.41),
                      month(2025, 12, new: 78, gb: 0.4), month(2025, 11, new: 0, gb: 0, have: 63), month(2025, 10, new: 88, gb: 0.94)]
        let jan = MonthKey(year: 2026, month: 1), dec = MonthKey(year: 2026, month: 12)

        let ready = ImportModel(app: app, stage: .ready, months: months, selected: [jan, dec])
        write(ImportHomeView(model: ready).environment(app), name: "30-import-months", dir: dir, size: NSSize(width: 820, height: 620))
        write(PreflightSheet(model: ready), name: "31-import-preflight", dir: dir, size: NSSize(width: 560, height: 380))

        let p = ImportProgress(filesDone: 1203, filesTotal: 2341, bytesDone: 4_100_000_000, bytesTotal: 8_200_000_000, elapsed: 28)
        let running = ImportModel(app: app, stage: .running, months: months, progress: p)
        running.recentFiles = ["20260105_101500.jpg", "20260105_101502.jpg", "20260105_101512.mp4", "20260105_101540.jpg", "20260106_081000.jpg"]
        write(ImportHomeView(model: running).environment(app), name: "32-import-progress", dir: dir, size: NSSize(width: 820, height: 620))

        // A report whose files really exist on disk, so the thumbnail strip has something to show.
        var record = ImportRecord()
        record.months = [dec, jan]; record.seconds = 31; record.alreadyOnMac = 12
        for i in 0..<10 {
            let folder = lib.appendingPathComponent("2026/[1] January"); try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let path = folder.appendingPathComponent(String(format: "202601%02d_101500.jpg", i + 1))
            try? PreviewTransport.gradient(seed: i * 3 + 1, portrait: i % 3 == 0).write(to: path)
            record.files.append(FileRecord(PlannedFile(remote: RemoteFile(path: "/sdcard/DCIM/Camera/" + path.lastPathComponent, size: 3_900_000, mtime: Date()),
                sourceFolder: "/sdcard/DCIM/Camera", date: ResolvedDate(year: 2026, month: 1, day: i + 1, source: i == 9 ? .exif : .filename), target: path)))
        }
        record.datedByFallback = 1
        record.conflicts = [ProblemRecord(name: "20260108_090000.jpg", detail: "A different file with this name is already in the folder (2 bytes). Left alone.")]
        record.backupPath = "/Volumes/Backup/Photos"; record.backupCopied = 10
        let finished = ImportModel(app: app, stage: .finished, months: months, record: record)
        write(ImportHomeView(model: finished).environment(app), name: "33-import-report", dir: dir, size: NSSize(width: 820, height: 980))
        finished.cloudBackupChecked = true; finished.cleanState = .trialDone(removed: 1, name: "20260105_101500.jpg (3.2 MB, DCIM/Camera, Jan 5, 2026)", macPath: "")
        write(ImportHomeView(model: finished).environment(app), name: "34-import-report-trial", dir: dir, size: NSSize(width: 820, height: 980))
        print("rendered import screens to \(dir.path)")
    }

    private static func write<V: View>(_ view: V, name: String, dir: URL, size: NSSize) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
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
