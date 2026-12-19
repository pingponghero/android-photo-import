import AppKit
import Observation
import TransferKit

/// What we know about the phone's new photos (a dry run; nothing is copied).
struct PhonePreview: Equatable {
    var newCount: Int
    var newBytes: Int64
    var alreadySynced: Int
    var folders: Int
    var conflicts: Int
}

/// All app state in one place. Views only read this and call its methods.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    enum AdbStatus: Equatable {
        case checking
        case missing                 // not installed yet: offer the one-time download
        case installing(Double)      // 0...1
        case failed(String)
        case ready(path: String)
    }

    enum SetupStep: Int, CaseIterable { case tools, phone, library, backup }

    var settings: AppSettings { didSet { store.save(settings) } }
    var adbStatus: AdbStatus = .checking
    var connection: ConnectionState = .noDevice
    var setupStep: SetupStep = .tools
    var showGuide = false
    var preview: PhonePreview?
    var previewBusy = false
    var previewError: String?
    /// The phone browser; exists only while a phone is connected.
    var browser: BrowserModel?

    private let store: SettingsStore
    private var installer = AdbInstaller()
    private var session: AdbSession?
    private var monitorTask: Task<Void, Never>?

    init(store: SettingsStore = SettingsStore(), startImmediately: Bool = true) {
        self.store = store
        self.settings = store.load()
        if startImmediately { locateAdb() }
    }

    /// For screenshots/previews: fixed state, no adb, no polling.
    static func forPreview(adb: AdbStatus, connection: ConnectionState, settings: AppSettings = AppSettings(),
                           step: SetupStep = .tools, preview: PhonePreview? = nil, browser: BrowserModel? = nil) -> AppModel {
        let m = AppModel(store: SettingsStore(defaults: UserDefaults(suiteName: "preview-\(UUID())")!), startImmediately: false)
        m.adbStatus = adb; m.connection = connection; m.settings = settings; m.setupStep = step; m.preview = preview; m.browser = browser
        return m
    }

    // MARK: adb tools

    func locateAdb() {
        if installer.isInstalled { start(adb: installer.adbURL); return }
        // Someone who already has adb (Android Studio, Homebrew) doesn't need the download.
        if let existing = try? AdbTransport.locateAdb() { start(adb: existing); return }
        adbStatus = .missing
    }

    /// The one-time download, started by the user's click on "Set up".
    func installAdb() {
        adbStatus = .installing(0)
        let installer = self.installer
        Task {
            do {
                try await installer.install { p in Task { @MainActor in self.adbStatus = .installing(p) } }
                start(adb: installer.adbURL)
            } catch {
                adbStatus = .failed("\(error)")
            }
        }
    }

    private func start(adb url: URL) {
        adbStatus = .ready(path: url.path)
        let session = AdbSession(adbURL: url)
        self.session = session
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            for await state in ConnectionMonitor.states(provider: { await session.currentState() }) {
                guard let self else { return }
                self.connection = state
                if state.isConnected {
                    if self.browser == nil { self.browser = BrowserModel(transport: session.transport, library: self.libraryIndex()) }
                } else {
                    self.preview = nil; self.browser = nil
                }
            }
        }
    }

    /// Called when the app quits.
    func shutdown() {
        monitorTask?.cancel()
        session?.shutdown()
    }

    /// "Is it already on the Mac?" rule for the current library folder and folder template.
    func libraryIndex() -> LibraryIndex? {
        guard let root = settings.libraryURL, let template = try? FolderTemplate(settings.folderTemplate) else { return nil }
        return LibraryIndex(root: root, template: template)
    }

    // MARK: phone preview (dry run)

    func refreshPreview() {
        guard let session, connection.isConnected, let library = settings.libraryURL, !previewBusy else { return }
        previewBusy = true; previewError = nil
        let sources = settings.sources
        let template = (try? FolderTemplate(settings.folderTemplate)) ?? (try! FolderTemplate())
        Task {
            do {
                let plan = try await Planner.makePlan(transport: session.transport,
                    options: PlanOptions(sources: sources, destinationRoot: library, template: template))
                preview = PhonePreview(newCount: plan.toCopy.count, newBytes: plan.totalBytes,
                                       alreadySynced: plan.alreadyPresent.count,
                                       folders: plan.targetFolders.count, conflicts: plan.conflicts.count)
            } catch {
                previewError = "\(error)"
            }
            previewBusy = false
        }
    }

    // MARK: setup

    func finishSetup() {
        settings.setupCompleted = true
    }

    func chooseLibraryFolder() {
        if let url = Self.chooseFolder(prompt: "Choose where photos should be saved on this Mac") {
            settings.libraryPath = url.path
        }
    }

    func chooseBackupFolder() {
        if let url = Self.chooseFolder(prompt: "Choose a folder on your backup hard drive") {
            settings.backupPath = url.path
            settings.backupQuestionAnswered = true
        }
    }

    func skipBackup() {
        settings.backupPath = nil
        settings.backupQuestionAnswered = true
    }

    /// Why the chosen backup folder can't be used, or nil if it's fine.
    var backupProblem: String? {
        guard let backup = settings.backupURL else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: backup.path, isDirectory: &isDir), isDir.boolValue else {
            return "That folder isn't available. Is the drive connected?"
        }
        if let library = settings.libraryURL, FileManager.default.fileExists(atPath: library.path),
           BackupCopier.sameVolume(backup, library) {
            return "That folder is on the same disk as your photo library, so it wouldn't protect you if that disk failed. Pick a folder on a different drive."
        }
        return nil
    }

    static func chooseFolder(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.message = prompt
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    static var suggestedLibrary: String {
        NSHomeDirectory() + "/Pictures/Photos"
    }
}
