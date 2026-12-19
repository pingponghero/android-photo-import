import CryptoKit
import Foundation

/// Small JPEG thumbnails kept on disk, so the grid is instant the second time a folder is opened.
/// A file's key includes its path, size and modification time, so an edited photo gets a new thumbnail.
public struct ThumbnailCache: Sendable {
    public let directory: URL
    public let maxBytes: Int64

    public init(directory: URL = ThumbnailCache.defaultDirectory(), maxBytes: Int64 = 500 << 20) {
        self.directory = directory
        self.maxBytes = maxBytes
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// ~/Library/Caches/AndroidPhotoImport/thumbnails (macOS may clear Caches; that's fine, it refills).
    public static func defaultDirectory() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AndroidPhotoImport/thumbnails", isDirectory: true)
    }

    func url(for file: RemoteFile) -> URL {
        let id = "\(file.path)|\(file.size)|\(Int(file.mtime.timeIntervalSince1970))|v1"
        let hash = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hash + ".jpg")
    }

    public func data(for file: RemoteFile) -> Data? {
        let u = url(for: file)
        guard let d = try? Data(contentsOf: u) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: u.path)   // "recently used"
        return d
    }

    public func store(_ data: Data, for file: RemoteFile) {
        try? data.write(to: url(for: file), options: .atomic)
    }

    /// Deletes the least recently used thumbnails until the cache fits in `maxBytes`.
    public func trim() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        var entries = urls.compactMap { u -> (URL, Int64, Date)? in
            guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = v.fileSize, let date = v.contentModificationDate else { return nil }
            return (u, Int64(size), date)
        }
        var total = entries.reduce(Int64(0)) { $0 + $1.1 }
        guard total > maxBytes else { return }
        entries.sort { $0.2 < $1.2 }
        for e in entries where total > maxBytes {
            try? fm.removeItem(at: e.0); total -= e.1
        }
    }
}
