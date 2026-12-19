import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes thumbnails on demand, only for what is on screen.
///
/// Photos: pull the file over adb (fast: ~150 MB/s) and shrink it with ImageIO. This was
/// measured against Android's MediaStore thumbnails, which take about 1 second EACH.
/// Videos: pulling a whole video is too heavy, so use the MediaStore thumbnail (slow, so the
/// UI asks for few at a time).
public actor ThumbnailService {
    private let transport: DeviceTransport
    private let cache: ThumbnailCache
    private let maxPixel: Int
    private var inFlight: [String: Task<Data?, Never>] = [:]
    /// How many callers still want each file. When a grid cell scrolls away it cancels its
    /// request; if nobody wants the file any more, we skip the phone work.
    private var interest: [String: Int] = [:]
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let limit: Int

    public init(transport: DeviceTransport, cache: ThumbnailCache = ThumbnailCache(),
                maxPixel: Int = 360, concurrency: Int = 4) {
        self.transport = transport; self.cache = cache; self.maxPixel = maxPixel; self.limit = concurrency
    }

    /// JPEG thumbnail data, or nil if the file has no thumbnail (not a photo/video, or unreadable).
    public func thumbnail(for file: RemoteFile) async -> Data? {
        if let hit = cache.data(for: file) { return hit }
        interest[file.path, default: 0] += 1
        let task: Task<Data?, Never>
        if let existing = inFlight[file.path] { task = existing }            // same file asked twice
        else { task = Task { await self.generate(file) }; inFlight[file.path] = task }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.loseInterest(in: file.path) }
        }
        if !Task.isCancelled { loseInterest(in: file.path) }
        if interest[file.path] == nil { inFlight[file.path] = nil }
        return result
    }

    private func loseInterest(in path: String) {
        let n = (interest[path] ?? 1) - 1
        interest[path] = n > 0 ? n : nil
    }

    private func generate(_ file: RemoteFile) async -> Data? {
        guard file.kind != .other else { return nil }
        await acquire(); defer { release() }
        guard interest[file.path] != nil else { return nil }       // everyone who asked has scrolled away
        let jpeg: Data?
        switch file.kind {
        case .image: jpeg = await fromFullImage(file)
        case .video:
            if let raw = try? await transport.mediaStoreThumbnail(of: file.path, kind: .video) {
                jpeg = Self.makeThumbnail(from: raw, maxPixel: maxPixel)
            } else { jpeg = nil }
        case .other: jpeg = nil
        }
        if let jpeg { cache.store(jpeg, for: file) }
        return jpeg
    }

    private func fromFullImage(_ file: RemoteFile) async -> Data? {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("api-thumb-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        do { try await transport.pull([file.path], into: tmp) } catch { return nil }
        let local = tmp.appendingPathComponent(file.name)
        guard let data = try? Data(contentsOf: local, options: .mappedIfSafe) else { return nil }
        return Self.makeThumbnail(from: data, maxPixel: maxPixel)
    }

    /// Shrinks image data to a JPEG whose longest side is `maxPixel`, honoring EXIF rotation.
    public static func makeThumbnail(from data: Data, maxPixel: Int) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    // Tiny async semaphore: at most `limit` phone requests at once.
    private func acquire() async {
        if running < limit { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    private func release() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() }
    }
}
