import XCTest
@testable import TransferKit

class EngineTestCase: XCTestCase {
    var dest: URL!
    let cam = "/sdcard/DCIM/Camera"
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    override func setUpWithError() throws {
        dest = FileManager.default.temporaryDirectory.appendingPathComponent("api-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dest) }

    func plan(_ t: FakeTransport, sources: [String]? = nil, includeTrashed: Bool = false) async throws -> ImportPlan {
        try await Planner.makePlan(transport: t,
            options: PlanOptions(sources: sources ?? [cam], destinationRoot: dest, includeTrashed: includeTrashed),
            calendar: utc)
    }
    func path(_ rel: String) -> String { dest.appendingPathComponent(rel).path }
    func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: path(rel)) }
    func stagingExists() -> Bool { exists(Importer.stagingFolderName) }
}

final class PlannerTests: EngineTestCase {
    func testOrganizesByDateIntoTemplateFolders() async throws {
        let t = FakeTransport()
        t.add("\(cam)/20250720_143022.jpg", bytes: 10)
        t.add("\(cam)/20250105_090000.mp4", bytes: 20)
        let p = try await plan(t)
        XCTAssertEqual(Set(p.toCopy.map { $0.target.path }),
                       [path("2025/[7] July/20250720_143022.jpg"), path("2025/[1] January/20250105_090000.mp4")])
        XCTAssertEqual(p.totalBytes, 30)
        XCTAssertEqual(p.targetFolders.count, 2)
        XCTAssertEqual(t.listCalls, 1, "one listing call per source folder, never per file")
    }

    func testSkipsExistingSameSizeAndReportsConflictsWithoutTouchingThem() async throws {
        let t = FakeTransport()
        t.add("\(cam)/20250720_100000.jpg", bytes: 10)   // already there, same size
        t.add("\(cam)/20250720_110000.jpg", bytes: 10)   // there with different size
        let folder = dest.appendingPathComponent("2025/[7] July")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 10).write(to: folder.appendingPathComponent("20250720_100000.jpg"))
        try Data(repeating: 1, count: 3).write(to: folder.appendingPathComponent("20250720_110000.jpg"))
        let p = try await plan(t)
        XCTAssertEqual(p.alreadyPresent.count, 1)
        XCTAssertEqual(p.toCopy.count, 0)
        XCTAssertEqual(p.conflicts.count, 1)
        XCTAssertEqual(p.conflicts[0].reason, .differentSizeAtTarget(existing: 3))
        let result = await Importer(transport: t).run(plan: p, destinationRoot: dest)
        XCTAssertTrue(result.copied.isEmpty)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("20250720_110000.jpg")).count, 3, "never overwritten")
    }

    func testExcludesTrashedAndHiddenByDefault() async throws {
        let t = FakeTransport()
        t.add("\(cam)/20250720_100000.jpg", bytes: 10)
        t.add("\(cam)/.trashed-1753000000-20250720_100001.jpg", bytes: 10)
        t.add("\(cam)/.pending-1-20250720_100002.jpg", bytes: 10)
        let p = try await plan(t)
        XCTAssertEqual(p.toCopy.count, 1)
        XCTAssertEqual(p.excluded.map(\.reason).sorted { $0.rawValue < $1.rawValue }, [.hidden, .trashed])
        let withTrash = try await plan(t, includeTrashed: true)
        XCTAssertEqual(withTrash.toCopy.count, 2)
    }

    func testBurstSuffixesAreSeparateFiles() async throws {
        let t = FakeTransport()
        for n in ["20250720_143022.jpg", "20250720_143022_001.jpg", "20250720_143022_002.jpg"] { t.add("\(cam)/\(n)", bytes: 5) }
        let p = try await plan(t)
        XCTAssertEqual(p.toCopy.count, 3)
        XCTAssertTrue(p.toCopy.allSatisfy { $0.date.source == .filename })
    }

    func testSameNameInTwoSourcesIsAConflictNotAnOverwrite() async throws {
        let t = FakeTransport()
        t.add("\(cam)/20250720_100000.jpg", bytes: 10)
        t.add("/sdcard/Pictures/Screenshots/20250720_100000.jpg", bytes: 20)
        let p = try await plan(t, sources: [cam, "/sdcard/Pictures/Screenshots"])
        XCTAssertEqual(p.toCopy.count, 1)
        XCTAssertEqual(p.conflicts.count, 1)
        guard case .sameTargetAsAnotherFile = p.conflicts[0].reason else { return XCTFail() }
    }

    func testFallbackDateSourceIsReported() async throws {
        let t = FakeTransport()
        t.add("\(cam)/IMG_0001.jpg", bytes: 10, mtime: Date(timeIntervalSince1970: 1_752_969_600))
        let p = try await plan(t)
        XCTAssertEqual(p.toCopy[0].date.source, .mtime)
        XCTAssertEqual(p.dateSourceCounts[.mtime], 1)
        XCTAssertTrue(p.toCopy[0].target.path.hasSuffix("2025/[7] July/IMG_0001.jpg"))
    }
}

final class ImporterTests: EngineTestCase {
    func fill(_ t: FakeTransport, count: Int, prefix: String = "20250720_") {
        for n in 0..<count { t.add(String(format: "\(cam)/\(prefix)%06d.jpg", n), bytes: 100 + n) }
    }

    func testCopiesIntoPlaceKeepsTimestampsAndLeavesNoStaging() async throws {
        let t = FakeTransport()
        t.add("\(cam)/20250720_143022.jpg", bytes: 50, mtime: Date(timeIntervalSince1970: 1_752_000_000))
        let p = try await plan(t)
        let r = await Importer(transport: t).run(plan: p, destinationRoot: dest)
        XCTAssertEqual(r.copied.count, 1)
        XCTAssertTrue(exists("2025/[7] July/20250720_143022.jpg"))
        let attrs = try FileManager.default.attributesOfItem(atPath: path("2025/[7] July/20250720_143022.jpg"))
        XCTAssertEqual((attrs[.modificationDate] as! Date).timeIntervalSince1970, 1_752_000_000, accuracy: 1)
        XCTAssertFalse(stagingExists())
        // The phone is untouched.
        XCTAssertNotNil(t.entry("\(cam)/20250720_143022.jpg"))
    }

    func testBatchesAreBoundedAndPullsAreBatched() async throws {
        let t = FakeTransport(); fill(t, count: 95)
        let p = try await plan(t)
        var opts = ImportOptions(); opts.maxBatchFiles = 40
        let r = await Importer(transport: t, options: opts).run(plan: p, destinationRoot: dest)
        XCTAssertEqual(r.copied.count, 95)
        XCTAssertEqual(t.pullCalls.map(\.count), [40, 40, 15])
    }

    func testBatchesNeverMixSourceFolders() async throws {
        let t = FakeTransport()
        t.add("\(cam)/20250720_100000.jpg", bytes: 10)
        t.add("/sdcard/Pictures/Screenshots/20250721_100000.png", bytes: 10)
        let p = try await plan(t, sources: [cam, "/sdcard/Pictures/Screenshots"])
        let r = await Importer(transport: t).run(plan: p, destinationRoot: dest)
        XCTAssertEqual(r.copied.count, 2)
        XCTAssertEqual(t.pullCalls.count, 2)
    }

    func testIdempotentRerun() async throws {
        let t = FakeTransport(); fill(t, count: 12)
        let first = await Importer(transport: t).run(plan: try await plan(t), destinationRoot: dest)
        XCTAssertEqual(first.copied.count, 12)
        let again = try await plan(t)
        XCTAssertEqual(again.toCopy.count, 0)
        XCTAssertEqual(again.alreadyPresent.count, 12)
        let pullsBefore = t.pullCalls.count
        let second = await Importer(transport: t).run(plan: again, destinationRoot: dest)
        XCTAssertTrue(second.copied.isEmpty)
        XCTAssertEqual(t.pullCalls.count, pullsBefore, "nothing pulled on a re-run")
    }

    func testPartialPullInsideBatchIsRetriedPerFile() async throws {
        let t = FakeTransport(); fill(t, count: 5)
        let victim = "\(cam)/20250720_000002.jpg"
        var first = true
        t.pullHook = { paths, dir, _ in
            // First (batch) call: leave a truncated file for the victim, then fail like adb does.
            if first, paths.count > 1 {
                first = false
                try Data(repeating: 7, count: 3).write(to: dir.appendingPathComponent("20250720_000002.jpg"))
                throw TransferError.adbFailed("connection reset")
            }
        }
        let r = await Importer(transport: t).run(plan: try await plan(t), destinationRoot: dest)
        XCTAssertEqual(r.copied.count, 5, "failed batch is retried file by file")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path("2025/[7] July/20250720_000002.jpg"))).count,
                       t.entry(victim)!.data.count, "truncated staging file was never promoted")
    }

    func testUnplugMidRunLeavesOnlyCompleteFilesAndResumes() async throws {
        let t = FakeTransport(); fill(t, count: 10)
        var opts = ImportOptions(); opts.maxBatchFiles = 4
        let p = try await plan(t)
        var calls = 0
        t.pullHook = { paths, dir, fake in
            calls += 1
            if calls == 2 {   // cable yanked during batch 2, after one truncated file landed
                try Data(repeating: 7, count: 2).write(to: dir.appendingPathComponent((paths[0] as NSString).lastPathComponent))
                fake.phoneUnplugged = true
                throw TransferError.adbFailed("device offline")
            }
        }
        let r1 = await Importer(transport: t, options: opts).run(plan: p, destinationRoot: dest)
        XCTAssertEqual(r1.copied.count, 4, "only batch 1 completed")
        XCTAssertNotNil(r1.abortReason)
        XCTAssertFalse(stagingExists())
        // Every file at a final path is complete.
        for f in r1.copied { XCTAssertEqual(try Data(contentsOf: f.target).count, Int(f.remote.size)) }
        let onDisk = try FileManager.default.contentsOfDirectory(atPath: path("2025/[7] July"))
        XCTAssertEqual(onDisk.count, 4)

        // Plug back in, re-run: picks up exactly the rest.
        t.pullHook = nil; t.phoneUnplugged = false
        let p2 = try await plan(t)
        XCTAssertEqual(p2.alreadyPresent.count, 4); XCTAssertEqual(p2.toCopy.count, 6)
        let r2 = await Importer(transport: t, options: opts).run(plan: p2, destinationRoot: dest)
        XCTAssertEqual(r2.copied.count, 6)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: path("2025/[7] July")).count, 10)
    }

    func testStagingLeftoversFromACrashAreClearedAtStart() async throws {
        let t = FakeTransport(); fill(t, count: 2)
        let stale = dest.appendingPathComponent("\(Importer.stagingFolderName)/batch-0")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        try Data(repeating: 9, count: 1).write(to: stale.appendingPathComponent("20250720_000000.jpg"))  // truncated leftover
        let r = await Importer(transport: t).run(plan: try await plan(t), destinationRoot: dest)
        XCTAssertEqual(r.copied.count, 2)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path("2025/[7] July/20250720_000000.jpg"))).count, 100,
                       "the stale partial file must not be promoted")
        XCTAssertFalse(stagingExists())
    }

    func testFileDeletedOnPhoneMidRunIsReportedNotFatal() async throws {
        let t = FakeTransport(); fill(t, count: 4)
        t.pullHook = { _, _, fake in fake.remove("\(fake.cam)/20250720_000001.jpg") }
        let r = await Importer(transport: t).run(plan: try await plan(t), destinationRoot: dest)
        XCTAssertEqual(r.copied.count, 3)
        XCTAssertEqual(r.vanished.map(\.remote.name), ["20250720_000001.jpg"])
        XCTAssertTrue(r.failed.isEmpty)
        XCTAssertNil(r.abortReason)
    }

    func testCancelStopsCleanly() async throws {
        let t = FakeTransport(); fill(t, count: 30)
        var opts = ImportOptions(); opts.maxBatchFiles = 5
        let p = try await plan(t)
        let dest = self.dest!
        t.pullHook = { _, _, _ in try await Task.sleep(nanoseconds: 50_000_000) }
        let task = Task { await Importer(transport: t, options: opts).run(plan: p, destinationRoot: dest) }
        try await Task.sleep(nanoseconds: 120_000_000)
        task.cancel()
        let r = await task.value
        XCTAssertTrue(r.cancelled)
        XCTAssertLessThan(r.copied.count, 30)
        XCTAssertFalse(stagingExists())
        for f in r.copied { XCTAssertEqual(try Data(contentsOf: f.target).count, Int(f.remote.size)) }
    }

    func testChecksumModeRejectsCorruptCopy() async throws {
        let t = FakeTransport(); fill(t, count: 3)
        t.corruptedHashes = ["\(cam)/20250720_000001.jpg"]
        var opts = ImportOptions(); opts.verifyChecksum = true
        let r = await Importer(transport: t, options: opts).run(plan: try await plan(t), destinationRoot: dest)
        XCTAssertEqual(r.copied.count, 2)
        XCTAssertEqual(r.failed.map(\.file.remote.name), ["20250720_000001.jpg"])
        XCTAssertFalse(exists("2025/[7] July/20250720_000001.jpg"))
    }

    func testChecksumModeAcceptsGoodCopy() async throws {
        let t = FakeTransport(); fill(t, count: 3)
        var opts = ImportOptions(); opts.verifyChecksum = true
        let r = await Importer(transport: t, options: opts).run(plan: try await plan(t), destinationRoot: dest)
        XCTAssertEqual(r.copied.count, 3)
    }

    func testProgressEventsAndThroughput() async throws {
        let t = FakeTransport(); fill(t, count: 3)
        let events = EventLog()
        let r = await Importer(transport: t).run(plan: try await plan(t), destinationRoot: dest) { events.add($0) }
        XCTAssertEqual(events.progress.map(\.filesDone), [1, 2, 3])
        XCTAssertEqual(events.progress.last?.bytesDone, r.bytesCopied)
        XCTAssertGreaterThan(r.bytesPerSecond, 0)
    }
}

final class EventLog: @unchecked Sendable {
    private let lock = NSLock(); private var items: [ImportProgress] = []
    func add(_ e: ImportEvent) { if case .copied(_, let p) = e { lock.lock(); items.append(p); lock.unlock() } }
    var progress: [ImportProgress] { lock.lock(); defer { lock.unlock() }; return items }
}

extension FakeTransport { var cam: String { "/sdcard/DCIM/Camera" } }
