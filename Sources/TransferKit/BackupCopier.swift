import Foundation

public struct BackupResult: Sendable {
    public var copied: [PlannedFile] = []
    public var alreadyPresent: [PlannedFile] = []
    public var failed: [(file: PlannedFile, reason: String)] = []
    public var cancelled = false
    public var abortReason: String?
    /// Files whose backup copy is verified present (copied now or already there).
    public var verified: [PlannedFile] { copied + alreadyPresent }
}

public enum BackupError: Error, CustomStringConvertible {
    case driveNotAvailable(URL)
    case sameVolumeAsLibrary
    public var description: String {
        switch self {
        case .driveNotAvailable(let u): return "backup folder \(u.path) is not available. Is the drive connected?"
        case .sameVolumeAsLibrary: return "the backup is on the same disk as the Mac library, so it would not protect against that disk failing"
        }
    }
}

/// Copies already-imported files from the Mac library to a second location (a backup drive),
/// using the same rules as the phone import: staging folder on the destination volume, size
/// check, atomic rename, never overwrite, safe to kill and re-run.
public struct BackupCopier: Sendable {
    public static let stagingFolderName = ".android-photo-import-staging"
    /// Testing only: a backup on the same disk is useless as a backup, so it is refused unless this is set.
    public var allowSameVolume = false

    public init() {}

    /// Where a library file goes on the backup drive: the same relative path as in the library.
    public static func backupTarget(for libraryFile: URL, libraryRoot: URL, backupRoot: URL) -> URL {
        let root = libraryRoot.standardizedFileURL.path
        let full = libraryFile.standardizedFileURL.path
        let relative = full.hasPrefix(root + "/") ? String(full.dropFirst(root.count + 1)) : libraryFile.lastPathComponent
        return backupRoot.appendingPathComponent(relative)
    }

    public func run(files: [PlannedFile], libraryRoot: URL, backupRoot: URL,
                    onProgress: @Sendable (Int, Int) -> Void = { _, _ in }) async -> BackupResult {
        var result = BackupResult()
        let fm = FileManager.default
        var isDir: ObjCBool = false
        // The folder must already exist. We never create it: if the drive is unplugged,
        // "/Volumes/MyDrive/Photos" would otherwise be created on the Mac's own disk.
        guard fm.fileExists(atPath: backupRoot.path, isDirectory: &isDir), isDir.boolValue else {
            result.abortReason = String(describing: BackupError.driveNotAvailable(backupRoot)); return result
        }
        if !allowSameVolume, Self.sameVolume(backupRoot, libraryRoot) {
            result.abortReason = String(describing: BackupError.sameVolumeAsLibrary); return result
        }
        let staging = backupRoot.appendingPathComponent(Self.stagingFolderName)
        try? fm.removeItem(at: staging)
        do { try fm.createDirectory(at: staging, withIntermediateDirectories: true) }
        catch { result.abortReason = "cannot create staging folder: \(error.localizedDescription)"; return result }
        defer { try? fm.removeItem(at: staging) }

        for (i, file) in files.enumerated() {
            if Task.isCancelled { result.cancelled = true; return result }
            let source = file.target
            let target = Self.backupTarget(for: source, libraryRoot: libraryRoot, backupRoot: backupRoot)
            if let existing = size(of: target) {
                if existing == file.remote.size { result.alreadyPresent.append(file) }
                else { result.failed.append((file, "a different file already exists on the backup")) }
                onProgress(i + 1, files.count); continue
            }
            guard size(of: source) == file.remote.size else {
                result.failed.append((file, "library copy is missing or has the wrong size")); onProgress(i + 1, files.count); continue
            }
            let tmp = staging.appendingPathComponent("\(i)-\(file.remote.name)")
            do {
                try fm.copyItem(at: source, to: tmp)    // keeps the modification date
                guard size(of: tmp) == file.remote.size else { throw CocoaError(.fileWriteUnknown) }
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: tmp, to: target)
                result.copied.append(file)
            } catch {
                try? fm.removeItem(at: tmp)
                result.failed.append((file, "copy failed: \(error.localizedDescription)"))
            }
            onProgress(i + 1, files.count)
            await Task.yield()
        }
        return result
    }

    private func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    public static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        func dev(_ u: URL) -> Int? { (try? FileManager.default.attributesOfItem(atPath: u.path)[.systemNumber] as? NSNumber)?.intValue }
        guard let x = dev(a), let y = dev(b) else { return false }
        return x == y
    }
}
