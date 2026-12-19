import Foundation

/// One copied file, remembered so the report can show it and "free up space" can re-verify it later.
public struct FileRecord: Codable, Hashable, Sendable {
    public var remotePath: String
    public var sourceFolder: String
    public var size: Int64
    public var mtime: Date
    public var macPath: String
    public var dateSource: DateSource
    public var year: Int, month: Int, day: Int

    public init(_ f: PlannedFile) {
        remotePath = f.remote.path; sourceFolder = f.sourceFolder; size = f.remote.size; mtime = f.remote.mtime
        macPath = f.target.path; dateSource = f.date.source; year = f.date.year; month = f.date.month; day = f.date.day
    }

    public var plannedFile: PlannedFile {
        PlannedFile(remote: RemoteFile(path: remotePath, size: size, mtime: mtime), sourceFolder: sourceFolder,
                    date: ResolvedDate(year: year, month: month, day: day, source: dateSource),
                    target: URL(fileURLWithPath: macPath))
    }
    public var name: String { (remotePath as NSString).lastPathComponent }
}

public struct ProblemRecord: Codable, Hashable, Sendable {
    public var name: String
    public var detail: String
    public init(name: String, detail: String) { self.name = name; self.detail = detail }
}

public struct DeletionRecord: Codable, Sendable {
    public var date: Date
    public var deletedCount: Int
    public var freedBytes: Int64
    public var skipped: [ProblemRecord]
    public var wasTrial: Bool
}

/// Everything about one import run, saved to disk. This is the "what happened, and was anything lost" record.
public struct ImportRecord: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var date = Date()
    public var months: [MonthKey] = []
    public var files: [FileRecord] = []              // copied this run
    public var alreadyOnMac = 0
    public var conflicts: [ProblemRecord] = []
    public var failed: [ProblemRecord] = []
    public var vanished = 0                           // deleted on the phone mid-run
    public var datedByFallback = 0                    // dated by EXIF/mtime, not the filename
    public var seconds: Double = 0
    public var cancelled = false
    public var abortReason: String?
    public var backupPath: String?
    public var backupCopied = 0
    public var backupAlreadyThere = 0
    public var backupFailed: [ProblemRecord] = []
    public var backupAbortReason: String?
    /// Files (by phone path) that have been deleted from the phone, with how it went.
    public var deletedRemotePaths: Set<String> = []
    public var deletions: [DeletionRecord] = []

    public init() {}

    public var copiedBytes: Int64 { files.reduce(0) { $0 + $1.size } }
    public var megabytesPerSecond: Double { seconds > 0 ? Double(copiedBytes) / seconds / 1e6 : 0 }
    public var remainingOnPhone: [FileRecord] { files.filter { !deletedRemotePaths.contains($0.remotePath) } }
    public var backupVerifiedPaths: Set<String> = []  // phone paths whose backup copy is verified

    public static func make(plan: ImportPlan, result: ImportResult, months: [MonthKey], backup: BackupResult?,
                            backupRoot: URL?, libraryRoot: URL) -> ImportRecord {
        var r = ImportRecord()
        r.months = months.sorted(by: >)
        r.files = result.copied.map(FileRecord.init)
        r.alreadyOnMac = plan.alreadyPresent.count
        r.conflicts = plan.conflicts.map { ProblemRecord(name: $0.file.remote.name, detail: Self.describe($0.reason)) }
        r.failed = result.failed.map { ProblemRecord(name: $0.file.remote.name, detail: $0.reason) }
        r.vanished = result.vanished.count
        r.datedByFallback = result.copied.filter { $0.date.source != .filename }.count
        r.seconds = result.duration
        r.cancelled = result.cancelled
        r.abortReason = result.abortReason
        if let backupRoot, let backup {
            r.backupPath = backupRoot.path
            r.backupCopied = backup.copied.count
            r.backupAlreadyThere = backup.alreadyPresent.count
            r.backupFailed = backup.failed.map { ProblemRecord(name: $0.file.remote.name, detail: $0.reason) }
            r.backupAbortReason = backup.abortReason
            r.backupVerifiedPaths = Set(backup.verified.map(\.remote.path))
        } else if let backupRoot { r.backupPath = backupRoot.path }
        return r
    }

    static func describe(_ reason: ConflictReason) -> String {
        switch reason {
        case .differentSizeAtTarget(let size): return "A different file with this name is already in the folder (\(size) bytes). Left alone."
        case .sameTargetAsAnotherFile(let other): return "Same destination as another phone file (\((other as NSString).lastPathComponent)). Left alone."
        }
    }
}

/// Saves import records as JSON files, one per import.
public struct ImportHistoryStore: Sendable {
    public let directory: URL

    public init(directory: URL = ImportHistoryStore.defaultDirectory()) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public static func defaultDirectory() -> URL {
        AdbInstaller.defaultInstallDirectory().appendingPathComponent("history", isDirectory: true)
    }

    public func save(_ record: ImportRecord) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(record) else { return }
        try? data.write(to: directory.appendingPathComponent("\(record.id.uuidString).json"), options: .atomic)
    }

    /// Newest first. Unreadable files are skipped, not fatal.
    public func all() -> [ImportRecord] {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }
            .compactMap { try? dec.decode(ImportRecord.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
    }
}
