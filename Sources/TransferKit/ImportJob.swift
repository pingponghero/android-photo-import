import Foundation

/// The whole "import" job from the user's point of view: scan, copy chosen months, make the
/// backup copy, remember what happened, and (separately, later) free up phone space.
/// The app's screens drive this; so can the command line.
public struct ImportJob: Sendable {
    public var transport: DeviceTransport
    public var libraryRoot: URL
    public var template: FolderTemplate
    public var sources: [String]
    public var backupRoot: URL?
    public var checksum = false
    public var allowSameVolumeBackup = false      // testing only
    public var history: ImportHistoryStore?

    public init(transport: DeviceTransport, libraryRoot: URL, template: FolderTemplate = try! FolderTemplate(),
                sources: [String] = PlanOptions.defaultSources, backupRoot: URL? = nil,
                history: ImportHistoryStore? = nil) {
        self.transport = transport; self.libraryRoot = libraryRoot; self.template = template
        self.sources = sources; self.backupRoot = backupRoot; self.history = history
    }

    /// Dry run of everything on the phone. Nothing is copied.
    public func scan() async throws -> ImportPlan {
        try await Planner.makePlan(transport: transport,
                                   options: PlanOptions(sources: sources, destinationRoot: libraryRoot, template: template))
    }

    public enum Phase: Sendable { case copying(ImportProgress), backingUp(done: Int, total: Int) }

    /// Copies the chosen months (nil = everything new), then backs them up, then saves a record.
    public func run(plan fullPlan: ImportPlan, months: Set<MonthKey>?,
                    onFile: @Sendable (ImportEvent) -> Void = { _ in },
                    onPhase: @Sendable (Phase) -> Void = { _ in }) async -> ImportRecord {
        let plan = months.map { fullPlan.restricted(to: $0) } ?? fullPlan
        var options = ImportOptions(); options.verifyChecksum = checksum
        let result = await Importer(transport: transport, options: options).run(plan: plan, destinationRoot: libraryRoot) { event in
            if case .copied(_, let p) = event { onPhase(.copying(p)) }
            onFile(event)
        }

        var backup: BackupResult?
        if let backupRoot, !result.cancelled {
            var copier = BackupCopier(); copier.allowSameVolume = allowSameVolumeBackup
            // Back up what was just copied AND files from the chosen months that were already on the Mac.
            backup = await copier.run(files: result.copied + plan.alreadyPresent, libraryRoot: libraryRoot, backupRoot: backupRoot) { d, t in
                onPhase(.backingUp(done: d, total: t))
            }
        }

        let monthList = months.map(Array.init) ?? Array(Set(plan.toCopy.map { MonthKey($0.date) }))
        let record = ImportRecord.make(plan: plan, result: result, months: monthList, backup: backup,
                                       backupRoot: backupRoot, libraryRoot: libraryRoot)
        history?.save(record)
        return record
    }

    // MARK: free up phone space

    /// Why "free up space" can't be offered right now, or nil if it can.
    public func freeUpBlocker(for record: ImportRecord, requireBackup: Bool) -> String? {
        if record.remainingOnPhone.isEmpty { return "Everything from this import has already been removed from the phone." }
        if requireBackup, let backupRoot {
            var isDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: backupRoot.path, isDirectory: &isDir) || !isDir.boolValue {
                return "Connect your backup drive first. Photos are only removed from the phone once they are safe in two places."
            }
        }
        return nil
    }

    /// Deletes (at most `limit`) files of an import from the phone, after re-verifying every copy
    /// by checksum. `approval` must come from the user's confirmation.
    public func freeUpSpace(record: ImportRecord, limit: Int? = nil, requireBackup: Bool,
                            approval: DeletionApproval,
                            onProgress: @Sendable (Int, Int) -> Void = { _, _ in }) async -> (record: ImportRecord, result: DeletionResult) {
        var files = record.remainingOnPhone
        if let limit { files = Array(files.prefix(limit)) }
        let candidates = files.map { f -> DeletionCandidate in
            var copies = [URL(fileURLWithPath: f.macPath)]
            if requireBackup, let backupRoot {
                copies.append(BackupCopier.backupTarget(for: URL(fileURLWithPath: f.macPath), libraryRoot: libraryRoot, backupRoot: backupRoot))
            }
            return DeletionCandidate(file: f.plannedFile, copies: copies)
        }
        let result = await PhoneCleaner(transport: transport).deleteVerified(candidates, approval: approval, onProgress: onProgress)
        var updated = record
        updated.deletedRemotePaths.formUnion(result.deleted.map(\.remote.path))
        updated.deletions.append(DeletionRecord(
            date: Date(), deletedCount: result.deleted.count, freedBytes: result.freedBytes,
            skipped: result.skipped.map { ProblemRecord(name: $0.file.remote.name, detail: $0.reason.rawValue) },
            wasTrial: limit != nil))
        history?.save(updated)
        return (updated, result)
    }
}
