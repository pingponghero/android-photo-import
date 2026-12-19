import Foundation

/// A phone file plus every verified copy of it (Mac library, and the backup drive if one is set up).
public struct DeletionCandidate: Sendable {
    public var file: PlannedFile
    public var copies: [URL]
    public init(file: PlannedFile, copies: [URL]) { self.file = file; self.copies = copies }
}

/// Proof that the user saw and confirmed "Delete N photos (X GB)?". The UI creates one only
/// after the confirmation dialog. The engine refuses to delete more than was approved.
public struct DeletionApproval: Sendable {
    public let fileCount: Int
    public let totalBytes: Int64
    public init(fileCount: Int, totalBytes: Int64) { self.fileCount = fileCount; self.totalBytes = totalBytes }
}

public enum SkipReason: String, Sendable {
    case noCopies = "no verified copy to check against"
    case goneFromPhone = "already gone from the phone"
    case copyMissing = "a copy is missing"
    case copyWrongSize = "a copy has the wrong size"
    case checksumMismatch = "a copy does not match the phone's file"
    case deleteFailed = "the phone refused to delete it"
}

public struct DeletionResult: Sendable {
    public var deleted: [PlannedFile] = []
    public var skipped: [(file: PlannedFile, reason: SkipReason)] = []
    public var freedBytes: Int64 { deleted.reduce(0) { $0 + $1.remote.size } }
    public var cancelled = false
    public var abortReason: String?
}

/// Frees phone storage, but only for files whose copies are re-verified RIGHT NOW.
///
/// For each file: the SHA-256 computed on the phone must equal the SHA-256 of every copy on
/// the Mac / backup drive. Equal hashes prove the bytes are identical, so this also covers
/// "the phone file changed since import". Any doubt (missing hash, missing copy, parse
/// trouble) means the file is skipped, never deleted.
public struct PhoneCleaner: Sendable {
    let transport: DeviceTransport
    public init(transport: DeviceTransport) { self.transport = transport }

    public func deleteVerified(_ candidates: [DeletionCandidate], approval: DeletionApproval,
                               onProgress: @Sendable (Int, Int) -> Void = { _, _ in }) async -> DeletionResult {
        var result = DeletionResult()
        let bytes = candidates.reduce(Int64(0)) { $0 + $1.file.remote.size }
        guard candidates.count <= approval.fileCount, bytes <= approval.totalBytes else {
            result.abortReason = "more files than the user approved (\(candidates.count) vs \(approval.fileCount))"
            return result
        }
        var done = 0
        for start in stride(from: 0, to: candidates.count, by: 40) {
            if Task.isCancelled { result.cancelled = true; return result }
            let chunk = Array(candidates[start..<min(start + 40, candidates.count)])
            let hashes: [String: String]
            do { hashes = try await transport.sha256s(of: chunk.map { $0.file.remote.path }) }
            catch is CancellationError { result.cancelled = true; return result }
            catch { result.abortReason = "lost contact with the phone"; return result }

            var safe: [DeletionCandidate] = []
            for c in chunk {
                switch verify(c, remoteHash: hashes[c.file.remote.path]) {
                case nil: safe.append(c)
                case .some(let why): result.skipped.append((c.file, why))
                }
            }
            guard !safe.isEmpty else { done += chunk.count; onProgress(done, candidates.count); continue }
            do {
                try await transport.delete(safe.map { $0.file.remote.path })
                result.deleted += safe.map(\.file)
            } catch is CancellationError {
                result.cancelled = true; return result
            } catch {
                // Some failed. Retry one by one so we know exactly which.
                for c in safe {
                    do { try await transport.delete([c.file.remote.path]); result.deleted.append(c.file) }
                    catch { result.skipped.append((c.file, .deleteFailed)) }
                }
            }
            await transport.rescanMedia(safe.map { $0.file.remote.path })
            done += chunk.count
            onProgress(done, candidates.count)
        }
        return result
    }

    /// nil = safe to delete.
    private func verify(_ c: DeletionCandidate, remoteHash: String?) -> SkipReason? {
        if c.copies.isEmpty { return .noCopies }
        guard let remoteHash else { return .goneFromPhone }
        for copy in c.copies {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: copy.path),
                  let size = attrs[.size] as? NSNumber else { return .copyMissing }
            if size.int64Value != c.file.remote.size { return .copyWrongSize }
            guard let localHash = try? Importer.sha256(of: copy), localHash == remoteHash else { return .checksumMismatch }
        }
        return nil
    }
}

// MARK: - deleting files you don't want to keep

public struct DirectDeletionResult: Sendable {
    public var deleted: [RemoteFile] = []
    public var failed: [RemoteFile] = []
    public var abortReason: String?
    public var freedBytes: Int64 { deleted.reduce(0) { $0 + $1.size } }
}

/// Deletes files that are NOT worth keeping (blurry shots, duplicates, junk), straight from the
/// phone with NO copy check, because there is nothing to compare against. This is a different,
/// riskier path from `PhoneCleaner.deleteVerified`, so the app limits how many files one
/// action may delete and always asks first (`DeletionApproval`).
public struct DirectDeleter: Sendable {
    /// More than this in one action must go through Import + "Free up space", which keeps a verified copy.
    public static let maxFilesPerAction = 50

    let transport: DeviceTransport
    let log: ManualDeletionLog?
    public init(transport: DeviceTransport, log: ManualDeletionLog? = ManualDeletionLog()) {
        self.transport = transport; self.log = log
    }

    public func delete(_ files: [RemoteFile], approval: DeletionApproval) async -> DirectDeletionResult {
        var result = DirectDeletionResult()
        let bytes = files.reduce(Int64(0)) { $0 + $1.size }
        guard files.count <= Self.maxFilesPerAction else {
            result.abortReason = "Too many files for one delete (limit \(Self.maxFilesPerAction))."; return result
        }
        guard files.count <= approval.fileCount, bytes <= approval.totalBytes else {
            result.abortReason = "More files than the user approved."; return result
        }
        guard !files.isEmpty else { return result }
        do {
            try await transport.delete(files.map(\.path))
            result.deleted = files
        } catch is CancellationError {
            result.abortReason = "cancelled"; return result
        } catch {
            for f in files {                                   // find out exactly which ones went
                do { try await transport.delete([f.path]); result.deleted.append(f) }
                catch { result.failed.append(f) }
            }
        }
        await transport.rescanMedia(result.deleted.map(\.path))
        log?.append(result.deleted)
        return result
    }
}

/// A plain text record of files deleted by hand, so "what did I delete?" always has an answer.
public struct ManualDeletionLog: Sendable {
    public let file: URL
    public init(file: URL = AdbInstaller.defaultInstallDirectory().appendingPathComponent("deleted-from-phone.log")) {
        self.file = file
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    public func append(_ files: [RemoteFile]) {
        guard !files.isEmpty else { return }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let lines = files.map { "\(stamp)\t\($0.size)\t\($0.path)\n" }.joined()
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd(); try? handle.write(contentsOf: Data(lines.utf8))
        } else {
            try? lines.write(to: file, atomically: true, encoding: .utf8)
        }
    }
}
