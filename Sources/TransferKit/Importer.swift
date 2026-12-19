import CryptoKit
import Foundation

public struct ImportOptions: Sendable {
    public var verifyChecksum = false          // sha256 on phone vs Mac; slower, off by default
    public var maxBatchFiles = 40              // files per `adb pull`
    public var maxBatchBytes: Int64 = 512 << 20
    public init() {}
}

public struct ImportProgress: Sendable {
    public var filesDone: Int
    public var filesTotal: Int
    public var bytesDone: Int64
    public var bytesTotal: Int64
    public var elapsed: TimeInterval
    public init(filesDone: Int, filesTotal: Int, bytesDone: Int64, bytesTotal: Int64, elapsed: TimeInterval) {
        self.filesDone = filesDone; self.filesTotal = filesTotal; self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal; self.elapsed = elapsed
    }
    public var bytesPerSecond: Double { elapsed > 0 ? Double(bytesDone) / elapsed : 0 }
    public var etaSeconds: Double {
        let rate = bytesPerSecond
        return rate > 0 ? Double(bytesTotal - bytesDone) / rate : 0
    }
}

public enum ImportEvent: Sendable {
    case copied(PlannedFile, ImportProgress)
    case failed(PlannedFile, reason: String)
    case vanished(PlannedFile)                  // deleted on the phone during the run
}

public struct ImportResult: Sendable {
    public var copied: [PlannedFile] = []
    public var failed: [(file: PlannedFile, reason: String)] = []
    public var vanished: [PlannedFile] = []
    public var cancelled = false
    public var abortReason: String?             // set if the run stopped early (e.g. cable unplugged)
    public var bytesCopied: Int64 = 0
    public var duration: TimeInterval = 0
    public var bytesPerSecond: Double { duration > 0 ? Double(bytesCopied) / duration : 0 }
}

/// Executes an `ImportPlan`.
///
/// Crash safety: every file is pulled into a staging folder ON THE DESTINATION VOLUME, size-
/// checked, then moved into place with a rename (atomic within one volume). So a file at its
/// final path is always complete, and killing the app loses at most the batch in flight.
/// The staging folder is wiped at the start and end of every run.
public struct Importer: Sendable {
    public static let stagingFolderName = ".android-photo-import-staging"

    let transport: DeviceTransport
    let options: ImportOptions

    public init(transport: DeviceTransport, options: ImportOptions = ImportOptions()) {
        self.transport = transport
        self.options = options
    }

    public func run(plan: ImportPlan, destinationRoot: URL,
                    onEvent: @Sendable (ImportEvent) -> Void = { _ in }) async -> ImportResult {
        let start = Date()
        var result = await execute(plan: plan, destinationRoot: destinationRoot, start: start, onEvent: onEvent)
        // Set here, not in a `defer`: a defer would run after the return value was already copied.
        result.duration = Date().timeIntervalSince(start)
        return result
    }

    private func execute(plan: ImportPlan, destinationRoot: URL, start: Date,
                         onEvent: @Sendable (ImportEvent) -> Void) async -> ImportResult {
        var result = ImportResult()
        let fm = FileManager.default
        let stagingRoot = destinationRoot.appendingPathComponent(Self.stagingFolderName)
        defer { try? fm.removeItem(at: stagingRoot) }

        do {
            try? fm.removeItem(at: stagingRoot)   // leftovers from a crashed run
            try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        } catch {
            result.abortReason = "cannot create staging folder: \(error.localizedDescription)"
            return result
        }

        let filesTotal = plan.toCopy.count
        let bytesTotal = plan.totalBytes
        var filesDone = 0
        var bytesDone: Int64 = 0

        for (batchIndex, batch) in makeBatches(plan.toCopy).enumerated() {
            let stagingDir = stagingRoot.appendingPathComponent("batch-\(batchIndex)")
            do {
                try Task.checkCancellation()
                try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

                // adb copies what it can and exits non-zero if any file failed. Don't give up
                // on the batch: verify each file below and retry the missing ones singly.
                do { try await transport.pull(batch.map { $0.remote.path }, into: stagingDir) }
                catch is CancellationError { throw CancellationError() }
                catch { /* verified per file below */ }

                for file in batch {
                    try Task.checkCancellation()
                    let staged = stagingDir.appendingPathComponent(file.remote.name)

                    if !hasSize(staged, file.remote.size) {
                        try? fm.removeItem(at: staged)
                        do { try await transport.pull([file.remote.path], into: stagingDir) }
                        catch is CancellationError { throw CancellationError() }
                        catch { /* classified below */ }
                    }
                    if !hasSize(staged, file.remote.size) {
                        try? fm.removeItem(at: staged)
                        // Why did it fail? Gone from the phone, or something worse?
                        let remoteSize: Int64?
                        do { remoteSize = try await transport.remoteSize(of: file.remote.path) }
                        catch is CancellationError { throw CancellationError() }
                        catch {
                            result.abortReason = "lost contact with the phone"
                            return result
                        }
                        if remoteSize == nil {
                            result.vanished.append(file); onEvent(.vanished(file))
                        } else {
                            let why = remoteSize == file.remote.size ? "copy failed" : "file changed on the phone during import"
                            result.failed.append((file, why)); onEvent(.failed(file, reason: why))
                        }
                        continue
                    }

                    if options.verifyChecksum {
                        let remoteHash = try await transport.sha256(of: file.remote.path)
                        if remoteHash != (try Self.sha256(of: staged)) {
                            try? fm.removeItem(at: staged)
                            let why = "checksum mismatch"
                            result.failed.append((file, why)); onEvent(.failed(file, reason: why))
                            continue
                        }
                    }

                    do {
                        try fm.createDirectory(at: file.target.deletingLastPathComponent(),
                                               withIntermediateDirectories: true)
                        // moveItem refuses to overwrite: if something appeared at the target since
                        // planning, we keep it and report this file as failed.
                        try fm.moveItem(at: staged, to: file.target)
                    } catch {
                        let why = "could not move into place: \(error.localizedDescription)"
                        result.failed.append((file, why)); onEvent(.failed(file, reason: why))
                        continue
                    }

                    filesDone += 1
                    bytesDone += file.remote.size
                    result.copied.append(file)
                    result.bytesCopied = bytesDone
                    onEvent(.copied(file, ImportProgress(
                        filesDone: filesDone, filesTotal: filesTotal, bytesDone: bytesDone,
                        bytesTotal: bytesTotal, elapsed: Date().timeIntervalSince(start))))
                }
                try? fm.removeItem(at: stagingDir)
            } catch is CancellationError {
                result.cancelled = true
                return result
            } catch {
                result.abortReason = error.localizedDescription
                return result
            }
        }
        return result
    }

    /// Batches never mix source folders (two folders may contain the same filename, and a
    /// batch is pulled into one flat staging folder), and are capped by count and bytes.
    func makeBatches(_ files: [PlannedFile]) -> [[PlannedFile]] {
        var batches: [[PlannedFile]] = []
        var current: [PlannedFile] = []
        var currentBytes: Int64 = 0
        for f in files {
            let full = current.count >= options.maxBatchFiles
                || currentBytes + f.remote.size > options.maxBatchBytes
                || (current.first.map { $0.sourceFolder != f.sourceFolder } ?? false)
            if full && !current.isEmpty {
                batches.append(current); current = []; currentBytes = 0
            }
            current.append(f); currentBytes += f.remote.size
        }
        if !current.isEmpty { batches.append(current) }
        return batches
    }

    private func hasSize(_ url: URL, _ size: Int64) -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let s = a[.size] as? NSNumber else { return false }
        return s.int64Value == size
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
