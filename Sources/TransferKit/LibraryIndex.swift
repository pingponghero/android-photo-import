import Foundation

public enum LibraryStatus: Equatable, Sendable {
    case onMac(URL)                              // same path and size already in the library
    case notOnMac
    case differentFileThere(URL, existingSize: Int64)
}

/// Answers "is this phone file already in my Mac library?" using the same rule as the importer:
/// the path the folder template would give it, and the same size. FAST BY DESIGN: a file that was
/// moved or renamed inside the library is NOT recognized (the app says so in its UI).
public struct LibraryIndex: Sendable {
    public let root: URL
    public let template: FolderTemplate
    public init(root: URL, template: FolderTemplate) { self.root = root; self.template = template }

    public func target(for file: RemoteFile, date: ResolvedDate) -> URL {
        root.appendingPathComponent(template.render(date)).appendingPathComponent(file.name)
    }

    public func status(for file: RemoteFile, date: ResolvedDate) -> LibraryStatus {
        let url = target(for: file, date: date)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        else { return .notOnMac }
        return size == file.size ? .onMac(url) : .differentFileThere(url, existingSize: size)
    }

    /// Instant answer when the filename carries the date; nil when EXIF would be needed.
    public func quickStatus(for file: RemoteFile) -> LibraryStatus? {
        DateResolver.dateFromFilename(file.name).map { status(for: file, date: $0) }
    }

    /// Full answer (may read EXIF from the phone for files whose names have no date).
    public func fullStatus(for file: RemoteFile, transport: DeviceTransport) async -> LibraryStatus {
        status(for: file, date: await DateResolver().resolve(file, transport: transport))
    }
}
