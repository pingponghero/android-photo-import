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
