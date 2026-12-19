import Foundation

/// Everything the engine needs from a phone. `AdbTransport` implements it with adb;
/// tests use a fake; a native adb-protocol implementation could replace it later.
public protocol DeviceTransport: Sendable {
    /// Lists regular files directly inside `folder` with ONE device-side command
    /// (never one call per file: that per-call overhead is what makes MTP slow).
    func listFiles(in folder: String) async throws -> [RemoteFile]

    /// Copies files into `localDirectory`, keeping each file's name and modification time
    /// (`adb pull -a`). Several files per call, because per-call overhead is large.
    /// Like adb, it may copy some files and then throw if others fail.
    func pull(_ remotePaths: [String], into localDirectory: URL) async throws

    /// Size of one remote file, or nil if it no longer exists (e.g. deleted mid-run).
    func remoteSize(of remotePath: String) async throws -> Int64?

    /// First `count` bytes of a file. Enough to read EXIF without pulling a whole photo.
    func readHead(of remotePath: String, count: Int) async throws -> Data

    /// Hex SHA-256 computed on the phone (checksum mode).
    func sha256(of remotePath: String) async throws -> String

    /// SHA-256 of many files in one call. Files that are missing or unreadable are simply
    /// ABSENT from the result (callers must treat absent as "do not delete").
    func sha256s(of remotePaths: [String]) async throws -> [String: String]

    /// Permanently deletes files from the phone. adb bypasses Samsung's trash, so there is no
    /// undo. Throws if any file could not be removed (the others may still have been removed).
    func delete(_ remotePaths: [String]) async throws

    /// Full paths of the folders directly inside `folder` (for the browser's sidebar).
    func listDirectories(in folder: String) async throws -> [String]

    /// Android's own thumbnail for a file, from the MediaStore. Slow (about a second per call,
    /// because Android starts a Java process), so only used for videos. nil if there is none.
    func mediaStoreThumbnail(of remotePath: String, kind: MediaKind) async throws -> Data?

    /// Best effort: asks Android to refresh its media database so Gallery stops showing
    /// deleted files. Never throws for "didn't work".
    func rescanMedia(_ remotePaths: [String]) async
}
