import XCTest
@testable import TransferKit

final class MonthsTests: EngineTestCase {
    func testMonthKeyParsingAndLabels() {
        XCTAssertEqual(MonthKey(code: "2026-01"), MonthKey(year: 2026, month: 1))
        XCTAssertNil(MonthKey(code: "2026-13")); XCTAssertNil(MonthKey(code: "jan"))
        XCTAssertEqual(MonthKey(year: 2026, month: 1).label, "January 2026")
        XCTAssertEqual(MonthKey(year: 2026, month: 1).code, "2026-01")
        XCTAssertTrue(MonthKey(year: 2025, month: 12) < MonthKey(year: 2026, month: 1))
    }

    func testPlanGroupsByMonthWithCountsAndFolders() async throws {
        let t = FakeTransport()
        t.add("\(cam)/20260105_100000.jpg", bytes: 10); t.add("\(cam)/20260120_100000.jpg", bytes: 20)
        t.add("\(cam)/20251231_100000.jpg", bytes: 5)
        let p = try await plan(t)
        let months = p.months(template: try FolderTemplate())
        XCTAssertEqual(months.map(\.key.code), ["2026-01", "2025-12"], "newest first")
        XCTAssertEqual(months[0].newCount, 2); XCTAssertEqual(months[0].newBytes, 30)
        XCTAssertEqual(months[0].folder, "2026/[1] January")
        XCTAssertEqual(months[1].folder, "2025/[12] December")
    }

    func testRestrictedPlanOnlyContainsChosenMonths() async throws {
        let t = FakeTransport()
        t.add("\(cam)/20260105_100000.jpg", bytes: 10); t.add("\(cam)/20250301_100000.jpg", bytes: 10)
        let p = try await plan(t)
        let jan = p.restricted(to: [MonthKey(year: 2026, month: 1)])
        XCTAssertEqual(jan.toCopy.map(\.remote.name), ["20260105_100000.jpg"])
        let r = await Importer(transport: t).run(plan: jan, destinationRoot: dest)
        XCTAssertEqual(r.copied.count, 1)
        XCTAssertTrue(exists("2026/[1] January/20260105_100000.jpg"))
        XCTAssertFalse(exists("2025"), "no folder is created for a month that wasn't chosen")
    }

    func testMonthWithEverythingImportedShowsAsDone() async throws {
        let t = FakeTransport(); t.add("\(cam)/20260105_100000.jpg", bytes: 10)
        _ = await Importer(transport: t).run(plan: try await plan(t), destinationRoot: dest)
        let m = try await plan(t).months(template: try FolderTemplate())
        XCTAssertEqual(m[0].newCount, 0); XCTAssertEqual(m[0].alreadyOnMac, 1); XCTAssertEqual(m[0].totalOnPhone, 1)
    }
}

final class ImportJobTests: EngineTestCase {
    var backup: URL!
    var histDir: URL!
    override func setUpWithError() throws {
        try super.setUpWithError()
        backup = FileManager.default.temporaryDirectory.appendingPathComponent("api-job-backup-\(UUID().uuidString)")
        histDir = FileManager.default.temporaryDirectory.appendingPathComponent("api-job-hist-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: backup); try? FileManager.default.removeItem(at: histDir); try super.tearDownWithError()
    }

    func makeJob(_ t: FakeTransport, withBackup: Bool) -> ImportJob {
        var job = ImportJob(transport: t, libraryRoot: dest, backupRoot: withBackup ? backup : nil,
                            history: ImportHistoryStore(directory: histDir))
        job.allowSameVolumeBackup = true
        return job
    }
    func phone(_ n: Int) -> FakeTransport {
        let t = FakeTransport()
        for i in 0..<n { t.add(String(format: "\(cam)/20260105_%06d.jpg", i), bytes: 50 + i, fill: UInt8(i + 1)) }
        t.add("\(cam)/20250301_000000.jpg", bytes: 30)
        return t
    }

    func testImportOneMonthBacksUpAndSavesRecord() async throws {
        let t = phone(5); let job = makeJob(t, withBackup: true)
        let plan = try await job.scan()
        let phases = PhaseLog()
        let record = await job.run(plan: plan, months: [MonthKey(year: 2026, month: 1)]) { _ in } onPhase: { phases.add($0) }
        XCTAssertEqual(record.files.count, 5)
        XCTAssertEqual(record.months, [MonthKey(year: 2026, month: 1)])
        XCTAssertEqual(record.backupCopied, 5)
        XCTAssertTrue(phases.sawCopying && phases.sawBackup)
        XCTAssertFalse(exists("2025"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.appendingPathComponent("2026/[1] January/20260105_000000.jpg").path))
        let saved = ImportHistoryStore(directory: histDir).all()
        XCTAssertEqual(saved.count, 1); XCTAssertEqual(saved[0].id, record.id)
        XCTAssertEqual(saved[0].files.count, 5, "history survives a restart")
    }

    func testRecordReportsConflictsAndFailures() async throws {
        let t = phone(3)
        let folder = dest.appendingPathComponent("2026/[1] January"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: 2).write(to: folder.appendingPathComponent("20260105_000001.jpg"))
        let job = makeJob(t, withBackup: false)
        let record = await job.run(plan: try await job.scan(), months: nil)
        XCTAssertEqual(record.files.count, 3, "2 January files + the 2025 file"); XCTAssertEqual(record.conflicts.count, 1)
        XCTAssertTrue(record.conflicts[0].detail.contains("different file"))
    }

    func testFreeUpSpaceTrialThenRestAndRecordUpdates() async throws {
        let t = phone(4); let job = makeJob(t, withBackup: true)
        var record = await job.run(plan: try await job.scan(), months: [MonthKey(year: 2026, month: 1)])
        XCTAssertNil(job.freeUpBlocker(for: record, requireBackup: true))
        let one = DeletionApproval(fileCount: 1, totalBytes: 1 << 20)
        let trial = await job.freeUpSpace(record: record, limit: 1, requireBackup: true, approval: one)
        XCTAssertEqual(trial.result.deleted.count, 1); XCTAssertTrue(trial.record.deletions[0].wasTrial)
        record = trial.record
        XCTAssertEqual(record.remainingOnPhone.count, 3)
        let rest = await job.freeUpSpace(record: record, requireBackup: true, approval: DeletionApproval(fileCount: 3, totalBytes: 1 << 20))
        XCTAssertEqual(rest.result.deleted.count, 3)
        XCTAssertEqual(t.deleteCalls.flatMap { $0 }.count, 4)
        XCTAssertNotNil(t.entry("\(cam)/20250301_000000.jpg"), "a month that was not imported is never touched")
        XCTAssertEqual(job.freeUpBlocker(for: rest.record, requireBackup: true)?.contains("already been removed"), true)
        XCTAssertEqual(ImportHistoryStore(directory: histDir).all().first?.deletedRemotePaths.count, 4)
    }

    func testDeleteBlockedWhenBackupDriveMissingAndNothingDeleted() async throws {
        let t = phone(2); var job = makeJob(t, withBackup: true)
        let record = await job.run(plan: try await job.scan(), months: nil)
        job.backupRoot = URL(fileURLWithPath: "/Volumes/Unplugged-\(UUID().uuidString)")
        XCTAssertNotNil(job.freeUpBlocker(for: record, requireBackup: true))
        // Even if the UI were bypassed, the engine skips everything because the backup copy can't be verified.
        let r = await job.freeUpSpace(record: record, requireBackup: true, approval: DeletionApproval(fileCount: 5, totalBytes: 1 << 20))
        XCTAssertTrue(r.result.deleted.isEmpty); XCTAssertTrue(t.deleteCalls.isEmpty)
    }

    func testFreeUpFromScanCoversFilesNoReportHolds() async throws {
        let t = phone(4); let job = makeJob(t, withBackup: true)
        _ = await job.run(plan: try await job.scan(), months: nil)       // that report is gone now
        let jan = MonthKey(year: 2026, month: 1)
        let plan = try await job.scan()
        let month = job.onMacRecord(plan: plan, months: [jan])
        XCTAssertEqual(month.files.count, 4, "rebuilt from the scan, not from an import record")
        XCTAssertFalse(month.files.contains { $0.remotePath.contains("20250301") }, "only the chosen month")
        let picked = job.onMacRecord(plan: plan, months: [jan], paths: [month.files[0].remotePath, "\(cam)/20250301_000000.jpg"])
        XCTAssertEqual(picked.files.map(\.remotePath), [month.files[0].remotePath], "a selection never reaches outside the month")

        let before = ImportHistoryStore(directory: histDir).all().count
        let r = await job.freeUpSpace(record: month, requireBackup: true,
                                      approval: DeletionApproval(fileCount: 4, totalBytes: 1 << 20), saveToHistory: false)
        XCTAssertEqual(r.result.deleted.count, 4)
        XCTAssertNotNil(t.entry("\(cam)/20250301_000000.jpg"))
        XCTAssertEqual(ImportHistoryStore(directory: histDir).all().count, before, "not an import, so not in history")
        let after = try await job.scan()
        XCTAssertTrue(job.onMacRecord(plan: after, months: [jan]).files.isEmpty)
    }

    func testFreeUpFromScanStillChecksEveryCopy() async throws {
        let t = phone(2); let job = makeJob(t, withBackup: false)
        _ = await job.run(plan: try await job.scan(), months: nil)
        let month = job.onMacRecord(plan: try await job.scan(), months: [MonthKey(year: 2026, month: 1)])
        try Data(repeating: 250, count: Int(month.files[0].size)).write(to: URL(fileURLWithPath: month.files[0].macPath))
        let r = await job.freeUpSpace(record: month, requireBackup: false,
                                      approval: DeletionApproval(fileCount: 2, totalBytes: 1 << 20), saveToHistory: false)
        XCTAssertEqual(r.result.deleted.count, 1)
        XCTAssertEqual(r.result.skipped.first?.reason, .checksumMismatch)
        XCTAssertNotNil(t.entry(month.files[0].remotePath), "same size, different bytes: kept")
    }

    func testCorruptedBackupBlocksOnlyThatFile() async throws {
        let t = phone(3); let job = makeJob(t, withBackup: true)
        let record = await job.run(plan: try await job.scan(), months: [MonthKey(year: 2026, month: 1)])
        let victim = record.files[1]
        let bad = BackupCopier.backupTarget(for: URL(fileURLWithPath: victim.macPath), libraryRoot: dest, backupRoot: backup)
        try Data(repeating: 250, count: Int(victim.size)).write(to: bad)
        let r = await job.freeUpSpace(record: record, requireBackup: true, approval: DeletionApproval(fileCount: 3, totalBytes: 1 << 20))
        XCTAssertEqual(r.result.deleted.count, 2)
        XCTAssertEqual(r.result.skipped.first?.reason, .checksumMismatch)
        XCTAssertNotNil(t.entry(victim.remotePath))
    }
}

final class PhaseLog: @unchecked Sendable {
    private let lock = NSLock(); private var c = false, b = false
    func add(_ p: ImportJob.Phase) { lock.lock(); if case .copying = p { c = true } else { b = true }; lock.unlock() }
    var sawCopying: Bool { lock.lock(); defer { lock.unlock() }; return c }
    var sawBackup: Bool { lock.lock(); defer { lock.unlock() }; return b }
}
