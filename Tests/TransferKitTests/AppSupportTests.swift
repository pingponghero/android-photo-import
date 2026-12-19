import CryptoKit
import XCTest
@testable import TransferKit

final class AdbInstallerTests: XCTestCase {
    var work: URL!
    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("api-inst-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: work) }

    /// Builds a zip that looks like Google's: platform-tools/adb (executable script).
    func makeZip(includeAdb: Bool = true) throws -> (url: URL, sha: String) {
        let src = work.appendingPathComponent("src/platform-tools")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        if includeAdb {
            let adb = src.appendingPathComponent("adb")
            try "#!/bin/sh\necho fake adb\n".write(to: adb, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)
        } else {
            try "x".write(to: src.appendingPathComponent("README"), atomically: true, encoding: .utf8)
        }
        let zip = work.appendingPathComponent("pt.zip")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--keepParent", src.path, zip.path]; try p.run(); p.waitUntilExit()
        let sha = SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
        return (zip, sha)
    }

    func testInstallsVerifiedArchive() async throws {
        let z = try makeZip()
        let dir = work.appendingPathComponent("install")
        let installer = AdbInstaller(sourceURL: z.url, expectedSHA256: z.sha, installDirectory: dir)
        XCTAssertFalse(installer.isInstalled)
        let seen = ProgressLog()
        try await installer.install { seen.add($0) }
        XCTAssertTrue(installer.isInstalled)
        XCTAssertEqual(seen.last, 1)
        let r = try await ProcessRunner.run(installer.adbURL, [])
        XCTAssertEqual(String(decoding: r.stdout, as: UTF8.self), "fake adb\n")
    }

    func testWrongChecksumInstallsNothing() async throws {
        let z = try makeZip()
        let dir = work.appendingPathComponent("install")
        let installer = AdbInstaller(sourceURL: z.url, expectedSHA256: String(repeating: "0", count: 64), installDirectory: dir)
        do { try await installer.install(); XCTFail("should have thrown") }
        catch AdbInstallError.checksumMismatch { }
        XCTAssertFalse(installer.isInstalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("platform-tools").path))
    }

    func testArchiveWithoutAdbIsRejected() async throws {
        let z = try makeZip(includeAdb: false)
        let installer = AdbInstaller(sourceURL: z.url, expectedSHA256: z.sha, installDirectory: work.appendingPathComponent("i"))
        do { try await installer.install(); XCTFail() } catch AdbInstallError.adbMissingInArchive { }
        XCTAssertFalse(installer.isInstalled)
    }

    func testMissingFileReportsDownloadFailure() async throws {
        let installer = AdbInstaller(sourceURL: work.appendingPathComponent("nope.zip"), expectedSHA256: "aa",
                                     installDirectory: work.appendingPathComponent("i"))
        do { try await installer.install(); XCTFail() } catch AdbInstallError.downloadFailed { }
    }

    func testReinstallReplacesOldVersion() async throws {
        let z = try makeZip()
        let installer = AdbInstaller(sourceURL: z.url, expectedSHA256: z.sha, installDirectory: work.appendingPathComponent("i"))
        try await installer.install(); try await installer.install()
        XCTAssertTrue(installer.isInstalled)
    }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock(); private var values: [Double] = []
    func add(_ v: Double) { lock.lock(); values.append(v); lock.unlock() }
    var last: Double? { lock.lock(); defer { lock.unlock() }; return values.last }
}

final class ConnectionMonitorTests: XCTestCase {
    func testEmitsOnlyChanges() async {
        let script = Script([.noDevice, .noDevice, .unauthorized(DeviceInfo(serial: "A", model: nil)),
                             .unauthorized(DeviceInfo(serial: "A", model: nil)), .connected(DeviceInfo(serial: "A", model: nil))])
        let stream = ConnectionMonitor.states(every: .milliseconds(5)) { await script.next() }
        var seen: [ConnectionState] = []
        for await s in stream { seen.append(s); if s.isConnected { break } }
        XCTAssertEqual(seen.count, 3)
        XCTAssertEqual(seen.first, .noDevice)
    }
}
actor Script {
    var items: [ConnectionState]
    init(_ i: [ConnectionState]) { items = i }
    func next() -> ConnectionState { items.count > 1 ? items.removeFirst() : items[0] }
}

final class AppSettingsTests: XCTestCase {
    func testRoundTripAndDefaults() {
        let defaults = UserDefaults(suiteName: "api-test-\(UUID().uuidString)")!
        let store = SettingsStore(defaults: defaults)
        var s = store.load()
        XCTAssertFalse(s.setupCompleted); XCTAssertTrue(s.requireBackupForDelete)
        XCTAssertEqual(s.folderTemplate, FolderTemplate.defaultText); XCTAssertEqual(s.sources, ["/sdcard/DCIM/Camera"])
        s.libraryPath = "/Users/x/Pictures/Photos"; s.backupPath = "/Volumes/Backup/Photos"; s.setupCompleted = true
        store.save(s)
        XCTAssertEqual(store.load(), s)
        XCTAssertEqual(store.load().backupURL?.path, "/Volumes/Backup/Photos")
    }
}

final class ConnectionTextTests: XCTestCase {
    func testEveryStateHasPlainLanguageText() {
        let d = DeviceInfo(serial: "A", model: "SM_S911U")
        let states: [ConnectionState] = [.noDevice, .unauthorized(d), .offline(d), .connected(d), .multiple([d, d]), .adbError("boom")]
        for s in states { XCTAssertFalse(s.headline.isEmpty); XCTAssertFalse(s.detail.isEmpty) }
        XCTAssertTrue(ConnectionState.unauthorized(d).detail.contains("Allow"))
        XCTAssertEqual(d.displayName, "Galaxy S23 (SM_S911U)")
        XCTAssertFalse(ConnectionState.noDevice.headline.lowercased().contains("adb"))
    }
}

final class UpdateCheckerTests: XCTestCase {
    private func checker(_ json: String) -> UpdateChecker {
        UpdateChecker(endpoint: URL(string: "https://example.invalid/x")!, fetch: { _ in Data(json.utf8) })
    }
    func testVersionComparison() {
        XCTAssertTrue(UpdateChecker.isNewer("0.10.0", than: "0.9.2"))
        XCTAssertTrue(UpdateChecker.isNewer("1.0", than: "0.9.9"))
        XCTAssertFalse(UpdateChecker.isNewer("0.1.0", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.1", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.0.9", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.1.0-beta", than: "0.1.0"))
    }
    func testNewerReleaseIsReported() async {
        let r = await checker(#"{"tag_name":"v0.2.0","html_url":"https://github.com/o/r/releases/tag/v0.2.0"}"#).check(currentVersion: "0.1.0")
        XCTAssertEqual(r, .available(version: "0.2.0", url: URL(string: "https://github.com/o/r/releases/tag/v0.2.0")!))
    }
    func testSameVersionIsUpToDate() async {
        let r = await checker(#"{"tag_name":"v0.1.0","html_url":"https://github.com/o/r/releases/tag/v0.1.0"}"#).check(currentVersion: "0.1.0")
        XCTAssertEqual(r, .upToDate(current: "0.1.0"))
    }
    func testGarbageAndErrorsFailGently() async {
        if case .failed = await checker("not json").check(currentVersion: "0.1.0") {} else { XCTFail() }
        let broken = UpdateChecker(endpoint: URL(string: "https://example.invalid/x")!, fetch: { _ in throw URLError(.notConnectedToInternet) })
        if case .failed = await broken.check(currentVersion: "0.1.0") {} else { XCTFail() }
    }
}
