import CryptoKit
import Foundation
@testable import TransferKit

/// An in-memory phone. Tests script its failures (partial pulls, unplugging, deleted files).
final class FakeTransport: DeviceTransport, @unchecked Sendable {
    struct Entry { var data: Data; var mtime: Date }

    private let lock = NSLock()
    private var files: [String: Entry] = [:]
    private(set) var pullCalls: [[String]] = []
    private(set) var listCalls = 0

    /// Called before each pull; may throw or write partial files to simulate trouble.
    var pullHook: (([String], URL, FakeTransport) async throws -> Void)?
    var phoneUnplugged = false
    var corruptedHashes: Set<String> = []
    var heads: [String: Data] = [:]

    func add(_ path: String, bytes: Int, fill: UInt8 = 7, mtime: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        lock.lock(); defer { lock.unlock() }
        files[path] = Entry(data: Data(repeating: fill, count: bytes), mtime: mtime)
    }
    func addData(_ path: String, _ data: Data, mtime: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        lock.lock(); defer { lock.unlock() }
        files[path] = Entry(data: data, mtime: mtime)
    }
    func remove(_ path: String) { lock.lock(); files[path] = nil; lock.unlock() }
    func entry(_ path: String) -> Entry? { lock.lock(); defer { lock.unlock() }; return files[path] }

    func listFiles(in folder: String) async throws -> [RemoteFile] {
        lock.lock(); defer { lock.unlock() }
        listCalls += 1
        return files.filter { ($0.key as NSString).deletingLastPathComponent == folder }
            .map { RemoteFile(path: $0.key, size: Int64($0.value.data.count), mtime: $0.value.mtime) }
    }

    func pull(_ remotePaths: [String], into dir: URL) async throws {
        lock.lock(); pullCalls.append(remotePaths); lock.unlock()
        if phoneUnplugged { throw TransferError.adbFailed("no devices/emulators found") }
        if let hook = pullHook { try await hook(remotePaths, dir, self) }
        try await Task.sleep(nanoseconds: 1_000_000)   // gives cancellation a chance to land
        for p in remotePaths {
            guard let e = entry(p) else { continue }   // like adb: skips what it can't read
            let url = dir.appendingPathComponent((p as NSString).lastPathComponent)
            try e.data.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: e.mtime], ofItemAtPath: url.path)
        }
    }

    func remoteSize(of path: String) async throws -> Int64? {
        if phoneUnplugged { throw TransferError.adbFailed("no devices") }
        return entry(path).map { Int64($0.data.count) }
    }
    func readHead(of path: String, count: Int) async throws -> Data {
        heads[path] ?? entry(path)?.data.prefix(count) ?? Data()
    }
    func sha256(of path: String) async throws -> String {
        guard let e = entry(path) else { throw TransferError.adbFailed("gone") }
        if corruptedHashes.contains(path) { return "deadbeef" }
        return SHA256.hash(data: e.data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: deletion support
    private(set) var deleteCalls: [[String]] = []
    private(set) var rescanned: [String] = []
    var undeletable: Set<String> = []

    func sha256s(of paths: [String]) async throws -> [String: String] {
        if phoneUnplugged { throw TransferError.adbFailed("no devices") }
        var out: [String: String] = [:]
        for p in paths { if let h = try? await sha256(of: p) { out[p] = h } }
        return out
    }
    func delete(_ paths: [String]) async throws {
        lock.lock(); deleteCalls.append(paths); lock.unlock()
        var failed = false
        for p in paths { if undeletable.contains(p) { failed = true } else { remove(p) } }
        if failed { throw TransferError.adbFailed("rm: failed") }
    }
    func rescanMedia(_ paths: [String]) async { lock.lock(); rescanned += paths; lock.unlock() }

    // MARK: browser support
    var directories: [String: [String]] = [:]
    var videoThumbnails: [String: Data] = [:]
    private(set) var videoThumbCalls = 0
    func listDirectories(in folder: String) async throws -> [String] { directories[folder] ?? [] }
    func mediaStoreThumbnail(of path: String, kind: MediaKind) async throws -> Data? {
        lock.lock(); videoThumbCalls += 1; lock.unlock()
        return videoThumbnails[path]
    }
}
