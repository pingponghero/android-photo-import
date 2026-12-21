import AppKit
import Observation
import TransferKit

enum ImportStage { case scanning, ready, running, finished }

/// Everything behind the Import screens: scan the phone, pick months, run, report, free up space.
/// The heavy lifting is TransferKit's `ImportJob`; this class only holds screen state.
@MainActor
@Observable
final class ImportModel {
    private unowned let app: AppModel

    var stage: ImportStage = .scanning
    var plan: ImportPlan?
    var months: [MonthSummary] = []
    var selected: Set<MonthKey> = []
    var scanError: String?
    var showPreflight = false

    // running
    var progress: ImportProgress?
    var backupProgress: (done: Int, total: Int)?
    var recentFiles: [String] = []
    var currentTask: Task<Void, Never>?

    // result
    var record: ImportRecord?

    // freeing up space
    enum CleanState: Equatable { case idle, working, trialDone(removed: Int, name: String, macPath: String), cloudWarning, done(String) }
    var cleanState: CleanState = .idle
    var cloudBackupChecked = false

    init(app: AppModel) {
        self.app = app
        Task { await scan() }
    }

    /// For offscreen previews.
    init(app: AppModel, stage: ImportStage, months: [MonthSummary], selected: Set<MonthKey> = [], record: ImportRecord? = nil,
         progress: ImportProgress? = nil) {
        self.app = app; self.stage = stage; self.months = months; self.selected = selected
        self.record = record; self.progress = progress
    }

    // MARK: job

    var job: ImportJob? {
        guard let transport = app.transport, let library = app.settings.libraryURL,
              let template = try? FolderTemplate(app.settings.folderTemplate) else { return nil }
        var j = ImportJob(transport: transport, libraryRoot: library, template: template, sources: app.settings.sources,
                          backupRoot: app.settings.backupURL, history: app.history)
        j.checksum = app.settings.checksumMode
        j.deletionLog = ManualDeletionLog()
        return j
    }
    var template: FolderTemplate { (try? FolderTemplate(app.settings.folderTemplate)) ?? (try! FolderTemplate()) }
    var libraryURL: URL? { app.settings.libraryURL }
    var backupURL: URL? { app.settings.backupURL }
    var requireBackup: Bool { app.settings.requireBackupForDelete && app.settings.backupPath != nil }
    var cloudTrialConfirmed: Bool { app.settings.cloudTrialConfirmed }
    func confirmCloudTrial() { app.settings.cloudTrialConfirmed = true }

    // MARK: scan

    func scan() async {
        guard let job else { scanError = "Choose a photo folder in Settings first."; stage = .ready; return }
        stage = .scanning; scanError = nil
        do {
            let plan = try await job.scan()
            self.plan = plan
            months = plan.months(template: template)
            selected = selected.filter { key in months.contains { $0.key == key && $0.newCount > 0 } }
            fillMonthBrowser()
        } catch {
            scanError = "Couldn't read the phone: \(error)"
        }
        stage = .ready
    }

    // MARK: looking inside a month

    var openMonthKey: MonthKey?
    private(set) var monthBrowser: BrowserModel?

    /// Shows the photos behind one month row, with thumbnails, before anything is imported.
    func openMonth(_ key: MonthKey) {
        guard let transport = app.transport, plan != nil else { return }
        let browser = BrowserModel(transport: transport, library: app.libraryIndex())
        browser.reloadOverride = { [weak self] in await self?.scan() }
        browser.bulkDeleteOverride = { [weak self] items in self?.openFreeUp(month: key, paths: Set(items.map(\.id))) }
        monthBrowser = browser
        openMonthKey = key
        fillMonthBrowser()
    }

    func closeMonth() { openMonthKey = nil; monthBrowser = nil }

    private func fillMonthBrowser() {
        guard let key = openMonthKey, let browser = monthBrowser, let plan else { return }
        var items: [BrowserItem] = []
        for f in plan.toCopy where MonthKey(f.date) == key { items.append(BrowserItem(file: f.remote, status: .notOnMac)) }
        for f in plan.alreadyPresent where MonthKey(f.date) == key { items.append(BrowserItem(file: f.remote, status: .onMac(f.target))) }
        for c in plan.conflicts where MonthKey(c.file.date) == key {
            if case .differentSizeAtTarget(let size) = c.reason {
                items.append(BrowserItem(file: c.file.remote, status: .differentFileThere(c.file.target, existingSize: size)))
            } else { items.append(BrowserItem(file: c.file.remote, status: .notOnMac)) }
        }
        if items.isEmpty { closeMonth(); return }
        browser.items = items.sorted { $0.file.mtime > $1.file.mtime }
        browser.selection = browser.selection.filter { id in items.contains { $0.id == id } }
    }

    // MARK: selection and totals

    var monthsWithNew: [MonthSummary] { months.filter { $0.newCount > 0 } }
    var allNewCount: Int { monthsWithNew.reduce(0) { $0 + $1.newCount } }
    var allNewBytes: Int64 { monthsWithNew.reduce(0) { $0 + $1.newBytes } }
    var selectedSummaries: [MonthSummary] { months.filter { selected.contains($0.key) } }
    var selectedCount: Int { selectedSummaries.reduce(0) { $0 + $1.newCount } }
    var selectedBytes: Int64 { selectedSummaries.reduce(0) { $0 + $1.newBytes } }
    var selectedFolderCount: Int { plan?.restricted(to: selected).targetFolders.count ?? selectedSummaries.count }

    func toggle(_ key: MonthKey) { if selected.contains(key) { selected.remove(key) } else { selected.insert(key) } }
    func selectAllNew() { selected = Set(monthsWithNew.map(\.key)) }
    func clearSelection() { selected = [] }

    /// Free space on the disk that holds `url` (or the nearest folder that exists).
    func freeSpace(at url: URL?) -> Int64? {
        guard var u = url else { return nil }
        while !FileManager.default.fileExists(atPath: u.path), u.path != "/" { u = u.deletingLastPathComponent() }
        return (try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }
    var backupAvailable: Bool {
        guard let b = backupURL else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: b.path, isDirectory: &isDir) && isDir.boolValue
    }

    // MARK: run

    /// months == nil means "everything new".
    func start(months chosen: Set<MonthKey>?) {
        guard let job, let plan, stage == .ready else { return }
        showPreflight = false
        stage = .running; progress = nil; backupProgress = nil; recentFiles = []; cleanState = .idle
        currentTask = Task {
            let record = await job.run(plan: plan, months: chosen) { [weak self] event in
                if case .copied(let file, _) = event { Task { @MainActor in self?.noteCopied(file.remote.name) } }
            } onPhase: { [weak self] phase in
                Task { @MainActor in
                    switch phase {
                    case .copying(let p): self?.progress = p
                    case .backingUp(let d, let t): self?.backupProgress = (d, t)
                    }
                }
            }
            self.record = record
            self.stage = .finished
            await app.browser?.reloadCurrentFolder()
        }
    }

    private func noteCopied(_ name: String) {
        recentFiles.append(name)
        if recentFiles.count > 8 { recentFiles.removeFirst(recentFiles.count - 8) }
    }

    /// Safe to press at any time: the importer stops after the file in flight and cleans up.
    func cancel() { currentTask?.cancel() }

    func finishAndRescan() { record = nil; Task { await scan() } }

    // MARK: free up phone space

    func blocker(for record: ImportRecord) -> String? { job?.freeUpBlocker(for: record, requireBackup: requireBackup) }

    // Free up space for a month, from what is on the Mac now. Unlike the report's, this is always
    // there: it is rebuilt from the latest scan, so leaving the report loses nothing.
    var freeUp: MonthFreeUp?
    private var freeUpRemovedSomething = false

    struct MonthFreeUp: Identifiable {
        var record: ImportRecord
        var title: String
        var id: UUID { record.id }
    }

    /// Opens "Free up space" for the files of `month` already on the Mac (or only those at `paths`).
    func openFreeUp(month: MonthKey, paths: Set<String>? = nil) {
        guard let job, let plan else { return }
        let record = job.onMacRecord(plan: plan, months: [month], paths: paths)
        guard !record.files.isEmpty else { return }
        cleanState = .idle
        freeUpRemovedSomething = false
        freeUp = MonthFreeUp(record: record, title: paths == nil ? month.label
                             : "\(record.files.count.formatted()) selected from \(month.label)")
    }

    func updateFreeUp(_ record: ImportRecord) {
        freeUp?.record = record
        if !record.deletedRemotePaths.isEmpty { freeUpRemovedSomething = true }
    }

    /// The sheet closed: re-read the phone if anything was removed, so counts and checkmarks are current.
    func freeUpClosed() {
        freeUp = nil
        cleanState = .idle
        if freeUpRemovedSomething { freeUpRemovedSomething = false; Task { await scan() } }
    }

    /// Asks the user, then deletes. `trial` = just one photo, to see what the cloud backup does.
    /// `saveToHistory` is false for a month's free-up, which isn't an import.
    func freeUpSpace(record original: ImportRecord, trial: Bool, saveToHistory: Bool = true,
                     update: @escaping (ImportRecord) -> Void) {
        guard let job else { return }
        let files = trial ? Array(original.remainingOnPhone.prefix(1)) : original.remainingOnPhone
        let bytes = files.reduce(Int64(0)) { $0 + $1.size }
        let testPhoto = trial ? original.remainingOnPhone.first : nil
        let before = cleanState
        cleanState = .working                       // also stops a second click while the preview loads
        Task {
            let preview = await LocalPreview.image(at: testPhoto?.macPath ?? "")
            guard Self.confirmDeletion(count: files.count, bytes: bytes, hasBackup: requireBackup,
                                       which: testPhoto.map(Self.describe), preview: preview) else { cleanState = before; return }
            let out = await job.freeUpSpace(record: original, limit: trial ? 1 : nil, requireBackup: requireBackup,
                                            approval: DeletionApproval(fileCount: files.count, totalBytes: bytes),
                                            saveToHistory: saveToHistory)
            update(out.record)
            if let why = out.result.abortReason { cleanState = .done("Stopped: \(why)"); return }
            let skipped = out.result.skipped.count
            if trial {
                cleanState = out.result.deleted.isEmpty ? .done("Nothing was removed (\(skipped) skipped).") : .trialDone(removed: out.result.deleted.count, name: Self.describe(testPhoto), macPath: testPhoto?.macPath ?? "")
            } else {
                cleanState = .done("Removed \(out.result.deleted.count) files and freed \(byteString(out.result.freedBytes))."
                                   + (skipped > 0 ? " \(skipped) were kept on the phone because their copies didn't verify." : ""))
            }
            await app.browser?.reloadCurrentFolder()
        }
    }

    /// "20260105_101500.jpg (3.2 MB, DCIM/Camera, 5 Jan 2026)": enough to recognise one photo.
    static func describe(_ f: FileRecord?) -> String {
        guard let f else { return "" }
        let name = (f.remotePath as NSString).lastPathComponent
        var folder = (f.remotePath as NSString).deletingLastPathComponent
        if folder.hasPrefix("/sdcard/") { folder.removeFirst("/sdcard/".count) }
        let date = DateComponents(calendar: .current, year: f.year, month: f.month, day: f.day).date?
            .formatted(date: .abbreviated, time: .omitted) ?? "\(f.year)-\(f.month)-\(f.day)"
        return "\(name) (\(byteString(f.size)), \(folder), \(date))"
    }

    /// The only place a deletion is confirmed. Cancel is the default button.
    static func confirmDeletion(count: Int, bytes: Int64, hasBackup: Bool, which: String? = nil, preview: NSImage? = nil) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete \(count.formatted()) \(count == 1 ? "photo" : "photos") (\(byteString(bytes))) from your phone?"
        let which = which.map { "Test photo: \($0)\n\n" } ?? ""
        alert.informativeText = which + "Each file is checked against the copy on your Mac\(hasBackup ? " and on your backup drive" : "") first, and any that don't match are kept.\n\nThis cannot be undone: files removed this way skip the phone's trash."
        if which != nil {
            let box = NSSize(width: 300, height: 220)
            let view = NSImageView(frame: NSRect(origin: .zero, size: box))
            view.imageScaling = .scaleProportionallyUpOrDown
            view.image = preview
            if preview == nil { alert.informativeText += "\n\n(No preview could be made from the copy on your Mac.)" }
            else { alert.accessoryView = view }
        }
        let cancel = alert.addButton(withTitle: "Cancel")
        let delete = alert.addButton(withTitle: "Delete from Phone")
        cancel.keyEquivalent = "\r"; delete.keyEquivalent = ""
        delete.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
