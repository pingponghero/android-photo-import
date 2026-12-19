import XCTest
@testable import TransferKit

final class BackupCopierTests: EngineTestCase {
    var backup: URL!
    override func setUpWithError() throws {
        try super.setUpWithError()
        backup = FileManager.default.temporaryDirectory.appendingPathComponent("api-backup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: backup); try super.tearDownWithError() }

    func imported(_ n: Int) async throws -> (FakeTransport, [PlannedFile]) {
        let t = FakeTransport()
        for i in 0..<n { t.add(String(format: "\(cam)/20250720_%06d.jpg", i), bytes: 50 + i) }
        let p = try await plan(t)
        let r = await Importer(transport: t).run(plan: p, destinationRoot: dest)
        XCTAssertEqual(r.copied.count, n)
        return (t, r.copied)
    }
    var copier: BackupCopier { var c = BackupCopier(); c.allowSameVolume = true; return c }   // tests run on one disk

    func testCopiesWithSameRelativePathAndIsIdempotent() async throws {
        let (_, files) = try await imported(5)
        let r = await copier.run(files: files, libraryRoot: dest, backupRoot: backup)
        XCTAssertEqual(r.copied.count, 5)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.appendingPathComponent("2025/[7] July/20250720_000000.jpg").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.appendingPathComponent(BackupCopier.stagingFolderName).path))
        let again = await copier.run(files: files, libraryRoot: dest, backupRoot: backup)
        XCTAssertEqual(again.alreadyPresent.count, 5); XCTAssertTrue(again.copied.isEmpty)
    }

    func testUnpluggedDriveIsRefusedAndNothingIsCreated() async throws {
        let (_, files) = try await imported(2)
        let ghost = URL(fileURLWithPath: "/Volumes/NoSuchDrive-\(UUID().uuidString)/Photos")
        let r = await copier.run(files: files, libraryRoot: dest, backupRoot: ghost)
        XCTAssertNotNil(r.abortReason)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ghost.path))
    }

    func testSameDiskBackupIsRefusedByDefault() async throws {
        let (_, files) = try await imported(1)
        let r = await BackupCopier().run(files: files, libraryRoot: dest, backupRoot: backup)
        XCTAssertNotNil(r.abortReason, "temp dirs share a volume, so this must be refused")
        XCTAssertTrue(r.copied.isEmpty)
    }

    func testDifferentFileAlreadyOnBackupIsNeverOverwritten() async throws {
        let (_, files) = try await imported(1)
        let target = BackupCopier.backupTarget(for: files[0].target, libraryRoot: dest, backupRoot: backup)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 3).write(to: target)
        let r = await copier.run(files: files, libraryRoot: dest, backupRoot: backup)
        XCTAssertEqual(r.failed.count, 1)
        XCTAssertEqual(try Data(contentsOf: target).count, 3)
    }
}

final class PhoneCleanerTests: EngineTestCase {
    /// Imports n files and returns candidates whose only copy is the Mac library file.
    func setUpFiles(_ n: Int) async throws -> (FakeTransport, [DeletionCandidate]) {
        let t = FakeTransport()
        for i in 0..<n { t.add(String(format: "\(cam)/20250720_%06d.jpg", i), bytes: 50 + i, fill: UInt8(i + 1)) }
        let r = await Importer(transport: t).run(plan: try await plan(t), destinationRoot: dest)
        XCTAssertEqual(r.copied.count, n)
        return (t, r.copied.map { DeletionCandidate(file: $0, copies: [$0.target]) })
    }
    func approval(_ c: [DeletionCandidate]) -> DeletionApproval {
        DeletionApproval(fileCount: c.count, totalBytes: c.reduce(0) { $0 + $1.file.remote.size })
    }

    func testDeletesVerifiedFilesAndTriggersRescan() async throws {
        let (t, c) = try await setUpFiles(5)
        let r = await PhoneCleaner(transport: t).deleteVerified(c, approval: approval(c))
        XCTAssertEqual(r.deleted.count, 5)
        XCTAssertEqual(r.freedBytes, c.reduce(0) { $0 + $1.file.remote.size })
        for x in c { XCTAssertNil(t.entry(x.file.remote.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: x.file.target.path)) }
        XCTAssertEqual(t.rescanned.count, 5)
    }

    func testCorruptedMacCopyIsNeverTrustedEvenWithRightSize() async throws {
        let (t, c) = try await setUpFiles(3)
        try Data(repeating: 99, count: Int(c[1].file.remote.size)).write(to: c[1].copies[0])   // same size, wrong bytes
        let r = await PhoneCleaner(transport: t).deleteVerified(c, approval: approval(c))
        XCTAssertEqual(r.deleted.count, 2)
        XCTAssertEqual(r.skipped.map(\.reason), [.checksumMismatch])
        XCTAssertNotNil(t.entry(c[1].file.remote.path), "the phone file must survive")
    }

    func testMissingAndTruncatedCopiesAreSkipped() async throws {
        let (t, c) = try await setUpFiles(3)
        try FileManager.default.removeItem(at: c[0].copies[0])
        try Data(count: 2).write(to: c[1].copies[0])
        let r = await PhoneCleaner(transport: t).deleteVerified(c, approval: approval(c))
        XCTAssertEqual(r.deleted.count, 1)
        XCTAssertEqual(Set(r.skipped.map(\.reason)), [.copyMissing, .copyWrongSize])
        XCTAssertNotNil(t.entry(c[0].file.remote.path)); XCTAssertNotNil(t.entry(c[1].file.remote.path))
    }

    func testEveryCopyMustVerifyIncludingTheBackupDrive() async throws {
        let (t, c) = try await setUpFiles(2)
        let drive = dest.appendingPathComponent("drive"); try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        let good = drive.appendingPathComponent("a.jpg"), bad = drive.appendingPathComponent("b.jpg")
        try FileManager.default.copyItem(at: c[0].copies[0], to: good)
        try Data(repeating: 42, count: Int(c[1].file.remote.size)).write(to: bad)
        let withDrive = [DeletionCandidate(file: c[0].file, copies: [c[0].copies[0], good]),
                         DeletionCandidate(file: c[1].file, copies: [c[1].copies[0], bad])]
        let r = await PhoneCleaner(transport: t).deleteVerified(withDrive, approval: approval(withDrive))
        XCTAssertEqual(r.deleted.map(\.remote.name), [c[0].file.remote.name])
        XCTAssertEqual(r.skipped.first?.reason, .checksumMismatch)
    }

    func testPhoneFileChangedSinceImportIsSkipped() async throws {
        let (t, c) = try await setUpFiles(2)
        t.add(c[0].file.remote.path, bytes: Int(c[0].file.remote.size), fill: 200)   // edited on the phone, same size
        let r = await PhoneCleaner(transport: t).deleteVerified(c, approval: approval(c))
        XCTAssertEqual(r.deleted.count, 1)
        XCTAssertEqual(r.skipped.first?.reason, .checksumMismatch)
    }

    func testAlreadyGoneAndNoCopiesAreSkipped() async throws {
        let (t, c) = try await setUpFiles(2)
        t.remove(c[0].file.remote.path)
        let none = DeletionCandidate(file: c[1].file, copies: [])
        let r = await PhoneCleaner(transport: t).deleteVerified([c[0], none], approval: approval([c[0], none]))
        XCTAssertTrue(r.deleted.isEmpty)
        XCTAssertEqual(r.skipped.map(\.reason), [.goneFromPhone, .noCopies])
        XCTAssertNotNil(t.entry(c[1].file.remote.path))
    }

    func testRefusesToDeleteMoreThanTheUserApproved() async throws {
        let (t, c) = try await setUpFiles(4)
        let r = await PhoneCleaner(transport: t).deleteVerified(c, approval: DeletionApproval(fileCount: 3, totalBytes: 1 << 30))
        XCTAssertNotNil(r.abortReason)
        XCTAssertTrue(t.deleteCalls.isEmpty)
        let r2 = await PhoneCleaner(transport: t).deleteVerified(c, approval: DeletionApproval(fileCount: 10, totalBytes: 10))
        XCTAssertNotNil(r2.abortReason); XCTAssertTrue(t.deleteCalls.isEmpty)
    }

    func testUnpluggedPhoneDeletesNothing() async throws {
        let (t, c) = try await setUpFiles(3)
        t.phoneUnplugged = true
        let r = await PhoneCleaner(transport: t).deleteVerified(c, approval: approval(c))
        XCTAssertNotNil(r.abortReason); XCTAssertTrue(r.deleted.isEmpty); XCTAssertTrue(t.deleteCalls.isEmpty)
    }

    func testRmFailureFallsBackToPerFileAndReportsExactly() async throws {
        let (t, c) = try await setUpFiles(3)
        t.undeletable = [c[1].file.remote.path]
        let r = await PhoneCleaner(transport: t).deleteVerified(c, approval: approval(c))
        XCTAssertEqual(r.deleted.count, 2)
        XCTAssertEqual(r.skipped.map(\.reason), [.deleteFailed])
    }
}

final class DirectDeleterTests: XCTestCase {
    var logFile: URL!
    override func setUp() { logFile = FileManager.default.temporaryDirectory.appendingPathComponent("api-del-\(UUID().uuidString).log") }
    override func tearDown() { try? FileManager.default.removeItem(at: logFile) }

    func files(_ t: FakeTransport, _ n: Int) -> [RemoteFile] {
        (0..<n).map { i in
            t.add("/p/\(i).jpg", bytes: 100)
            return RemoteFile(path: "/p/\(i).jpg", size: 100, mtime: Date())
        }
    }

    func testDeletesApprovedFilesLogsThemAndRescans() async {
        let t = FakeTransport(); let fs = files(t, 3)
        let r = await DirectDeleter(transport: t, log: ManualDeletionLog(file: logFile)).delete(fs, approval: DeletionApproval(fileCount: 3, totalBytes: 300))
        XCTAssertEqual(r.deleted.count, 3); XCTAssertEqual(r.freedBytes, 300)
        XCTAssertNil(t.entry("/p/0.jpg")); XCTAssertEqual(t.rescanned.count, 3)
        let log = try? String(contentsOf: logFile)
        XCTAssertEqual(log?.split(separator: "\n").count, 3); XCTAssertTrue(log?.contains("/p/1.jpg") == true)
    }

    func testRefusesWithoutEnoughApprovalOrTooManyFiles() async {
        let t = FakeTransport(); let fs = files(t, 3)
        let d = DirectDeleter(transport: t, log: nil)
        let a = await d.delete(fs, approval: DeletionApproval(fileCount: 2, totalBytes: 300))
        XCTAssertNotNil(a.abortReason); XCTAssertTrue(t.deleteCalls.isEmpty)
        let big = files(t, DirectDeleter.maxFilesPerAction + 1)
        let b = await d.delete(big, approval: DeletionApproval(fileCount: 999, totalBytes: 1 << 30))
        XCTAssertNotNil(b.abortReason); XCTAssertTrue(t.deleteCalls.isEmpty)
    }

    func testReportsExactlyWhichFilesFailed() async {
        let t = FakeTransport(); let fs = files(t, 3); t.undeletable = ["/p/1.jpg"]
        let r = await DirectDeleter(transport: t, log: ManualDeletionLog(file: logFile)).delete(fs, approval: DeletionApproval(fileCount: 3, totalBytes: 300))
        XCTAssertEqual(r.deleted.map(\.path).sorted(), ["/p/0.jpg", "/p/2.jpg"]); XCTAssertEqual(r.failed.map(\.path), ["/p/1.jpg"])
        XCTAssertFalse((try? String(contentsOf: logFile))?.contains("/p/1.jpg") ?? false, "only files that were really deleted are logged")
    }
}
