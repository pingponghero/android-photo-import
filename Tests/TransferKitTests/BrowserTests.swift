import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import TransferKit

func makeTestJPEG(width: Int, height: Int) -> Data {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil); CGImageDestinationFinalize(dest)
    return out as Data
}
func pixelSize(_ jpeg: Data) -> (Int, Int)? {
    guard let s = CGImageSourceCreateWithData(jpeg as CFData, nil),
          let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] else { return nil }
    return (p[kCGImagePropertyPixelWidth] as! Int, p[kCGImagePropertyPixelHeight] as! Int)
}

final class MediaKindTests: XCTestCase {
    func testKinds() {
        XCTAssertEqual(MediaKind.of(name: "a.JPG"), .image); XCTAssertEqual(MediaKind.of(name: "a.heic"), .image)
        XCTAssertEqual(MediaKind.of(name: "a.mp4"), .video); XCTAssertEqual(MediaKind.of(name: "a.pdf"), .other)
        XCTAssertEqual(MediaKind.of(name: "noext"), .other)
    }
}

final class ThumbnailTests: XCTestCase {
    var dir: URL!
    var cache: ThumbnailCache!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("api-thumbs-\(UUID().uuidString)")
        cache = ThumbnailCache(directory: dir, maxBytes: 1 << 20)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func file(_ path: String, size: Int = 100, mtime: TimeInterval = 1_700_000_000) -> RemoteFile {
        RemoteFile(path: path, size: Int64(size), mtime: Date(timeIntervalSince1970: mtime))
    }

    func testPhotoIsPulledShrunkAndCached() async throws {
        let t = FakeTransport(); let jpeg = makeTestJPEG(width: 2000, height: 1000)
        t.addData("/p/a.jpg", jpeg)
        let svc = ThumbnailService(transport: t, cache: cache, maxPixel: 200)
        let f = RemoteFile(path: "/p/a.jpg", size: Int64(jpeg.count), mtime: Date(timeIntervalSince1970: 1_700_000_000))
        let first = await svc.thumbnail(for: f)
        let (w, h) = try XCTUnwrap(pixelSize(try XCTUnwrap(first)))
        XCTAssertEqual(max(w, h), 200); XCTAssertEqual(w, 200); XCTAssertEqual(h, 100)
        XCTAssertEqual(t.pullCalls.count, 1)
        _ = await svc.thumbnail(for: f)
        XCTAssertEqual(t.pullCalls.count, 1, "second request is served from the disk cache")
    }

    func testEditedPhotoGetsANewThumbnail() throws {
        let a = file("/p/a.jpg", size: 10, mtime: 1), b = file("/p/a.jpg", size: 10, mtime: 2)
        XCTAssertNotEqual(cache.url(for: a), cache.url(for: b))
        XCTAssertNotEqual(cache.url(for: a), cache.url(for: file("/p/a.jpg", size: 11, mtime: 1)))
    }

    func testSimultaneousRequestsForOneFilePullOnce() async throws {
        let t = FakeTransport(); let jpeg = makeTestJPEG(width: 400, height: 400); t.addData("/p/a.jpg", jpeg)
        let svc = ThumbnailService(transport: t, cache: cache)
        let f = RemoteFile(path: "/p/a.jpg", size: Int64(jpeg.count), mtime: Date(timeIntervalSince1970: 1_700_000_000))
        async let x = svc.thumbnail(for: f); async let y = svc.thumbnail(for: f); async let z = svc.thumbnail(for: f)
        let results = await [x, y, z]
        XCTAssertTrue(results.allSatisfy { $0 != nil })
        XCTAssertEqual(t.pullCalls.count, 1)
    }

    func testVideoUsesMediaStoreAndOtherFilesGetNone() async throws {
        let t = FakeTransport()
        t.videoThumbnails["/p/v.mp4"] = makeTestJPEG(width: 640, height: 360)
        let svc = ThumbnailService(transport: t, cache: cache, maxPixel: 100)
        let v = await svc.thumbnail(for: file("/p/v.mp4", size: 5_000_000))
        XCTAssertEqual(pixelSize(try XCTUnwrap(v)).map { max($0.0, $0.1) }, 100)
        XCTAssertTrue(t.pullCalls.isEmpty, "videos are never pulled just for a thumbnail")
        let doc = await svc.thumbnail(for: file("/p/notes.pdf"))
        XCTAssertNil(doc)
        let noThumb = await svc.thumbnail(for: file("/p/other.mp4"))
        XCTAssertNil(noThumb)
    }

    func testCorruptOrVanishedPhotoGivesNilNotACrash() async {
        let t = FakeTransport(); t.add("/p/bad.jpg", bytes: 50)
        let svc = ThumbnailService(transport: t, cache: cache)
        let bad = await svc.thumbnail(for: file("/p/bad.jpg", size: 50))
        let gone = await svc.thumbnail(for: file("/p/gone.jpg", size: 50))
        XCTAssertNil(bad); XCTAssertNil(gone)
    }

    func testAtMostFourPhoneRequestsAtOnce() async throws {
        let t = FakeTransport(); let jpeg = makeTestJPEG(width: 100, height: 100)
        let counter = Concurrency()
        t.pullHook = { _, _, _ in counter.enter(); try await Task.sleep(nanoseconds: 30_000_000); counter.leave() }
        var files: [RemoteFile] = []
        for i in 0..<12 { t.addData("/p/\(i).jpg", jpeg); files.append(file("/p/\(i).jpg", size: jpeg.count)) }
        let svc = ThumbnailService(transport: t, cache: cache)
        await withTaskGroup(of: Void.self) { g in for f in files { g.addTask { _ = await svc.thumbnail(for: f) } } }
        XCTAssertLessThanOrEqual(counter.peak, 4); XCTAssertGreaterThan(counter.peak, 1)
    }

    func testScrolledAwayRequestsAreNotPulled() async throws {
        let t = FakeTransport(); let jpeg = makeTestJPEG(width: 100, height: 100)
        t.pullHook = { _, _, _ in try await Task.sleep(nanoseconds: 60_000_000) }
        var files: [RemoteFile] = []
        for i in 0..<40 { t.addData("/p/\(i).jpg", jpeg); files.append(file("/p/\(i).jpg", size: jpeg.count)) }
        let svc = ThumbnailService(transport: t, cache: cache, concurrency: 2)
        let tasks = files.map { f in Task { await svc.thumbnail(for: f) } }
        try await Task.sleep(nanoseconds: 100_000_000)
        tasks.forEach { $0.cancel() }                       // the user scrolled far away
        for task in tasks { _ = await task.value }
        XCTAssertLessThan(t.pullCalls.count, 20, "most queued photos must not be pulled after cancel")
        // The service still works afterwards.
        let again = await svc.thumbnail(for: files[39])
        XCTAssertNotNil(again)
    }

    func testCacheTrimRemovesOldestFirst() throws {
        let small = ThumbnailCache(directory: dir.appendingPathComponent("trim"), maxBytes: 250)
        let old = file("/p/old.jpg", mtime: 1), new = file("/p/new.jpg", mtime: 2)
        small.store(Data(repeating: 1, count: 200), for: old)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: small.url(for: old).path)
        small.store(Data(repeating: 2, count: 200), for: new)
        small.trim()
        XCTAssertNil(small.data(for: old)); XCTAssertNotNil(small.data(for: new))
    }
}

final class Concurrency: @unchecked Sendable {
    private let lock = NSLock(); private var now = 0; private(set) var peak = 0
    func enter() { lock.lock(); now += 1; peak = max(peak, now); lock.unlock() }
    func leave() { lock.lock(); now -= 1; lock.unlock() }
}

final class FileFetcherTests: EngineTestCase {
    func testFetchesToExactPathKeepingTimestamp() async throws {
        let t = FakeTransport(); t.add("/p/a.jpg", bytes: 40, mtime: Date(timeIntervalSince1970: 1_600_000_000))
        let f = RemoteFile(path: "/p/a.jpg", size: 40, mtime: Date(timeIntervalSince1970: 1_600_000_000))
        let dst = dest.appendingPathComponent("out/a.jpg")
        try await FileFetcher(transport: t).fetch(f, to: dst)
        XCTAssertEqual(try Data(contentsOf: dst).count, 40)
        let m = try FileManager.default.attributesOfItem(atPath: dst.path)[.modificationDate] as! Date
        XCTAssertEqual(m.timeIntervalSince1970, 1_600_000_000, accuracy: 1)
    }
    func testNeverOverwritesAndLeavesNoPartialFile() async throws {
        let t = FakeTransport(); t.add("/p/a.jpg", bytes: 40)
        let f = RemoteFile(path: "/p/a.jpg", size: 40, mtime: Date())
        let existing = dest.appendingPathComponent("a.jpg"); try Data(repeating: 9, count: 3).write(to: existing)
        do { try await FileFetcher(transport: t).fetch(f, to: existing); XCTFail() } catch FetchError.alreadyExists { }
        XCTAssertEqual(try Data(contentsOf: existing).count, 3)
        // Truncated pull: nothing may appear at the destination.
        t.pullHook = { _, dir, _ in try Data(count: 5).write(to: dir.appendingPathComponent("a.jpg")); throw TransferError.adbFailed("cut") }
        let target = dest.appendingPathComponent("b/a.jpg")
        do { try await FileFetcher(transport: t).fetch(f, to: target); XCTFail() } catch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }
    func testIncompleteCopyIsRejected() async throws {
        let t = FakeTransport(); t.add("/p/a.jpg", bytes: 10)
        let f = RemoteFile(path: "/p/a.jpg", size: 99, mtime: Date())     // phone file changed since listing
        let dst = dest.appendingPathComponent("a.jpg")
        do { try await FileFetcher(transport: t).fetch(f, to: dst); XCTFail() } catch FetchError.sizeMismatch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.path))
    }
}

final class LibraryIndexTests: EngineTestCase {
    func testStatuses() throws {
        let index = LibraryIndex(root: dest, template: try FolderTemplate())
        let f = RemoteFile(path: "/p/20250720_100000.jpg", size: 10, mtime: Date())
        XCTAssertEqual(index.quickStatus(for: f), .notOnMac)
        let folder = dest.appendingPathComponent("2025/[7] July"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("20250720_100000.jpg")
        try Data(count: 10).write(to: url)
        XCTAssertEqual(index.quickStatus(for: f), .onMac(url))
        try Data(count: 4).write(to: url)
        XCTAssertEqual(index.quickStatus(for: f), .differentFileThere(url, existingSize: 4))
    }
    func testNeedsAsyncWhenNameHasNoDate() async throws {
        let index = LibraryIndex(root: dest, template: try FolderTemplate())
        let f = RemoteFile(path: "/p/IMG_1.jpg", size: 10, mtime: Date(timeIntervalSince1970: 1_752_969_600))
        XCTAssertNil(index.quickStatus(for: f))
        let t = FakeTransport(); t.add("/p/IMG_1.jpg", bytes: 10)
        let s = await index.fullStatus(for: f, transport: t)
        XCTAssertEqual(s, .notOnMac)
    }
}
