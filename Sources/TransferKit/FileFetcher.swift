import Foundation

public enum FetchError: Error, CustomStringConvertible {
    case alreadyExists(URL)
    case sizeMismatch
    public var description: String {
        switch self {
        case .alreadyExists(let u): return "\(u.lastPathComponent) already exists there"
        case .sizeMismatch: return "the copied file was incomplete"
        }
    }
}

/// Copies ONE file from the phone to an exact destination path, the way a drag to Finder needs:
/// pull into a temp folder, check the size, then move into place. The destination never holds
/// a partial file and an existing file is never overwritten.
public struct FileFetcher: Sendable {
    let transport: DeviceTransport
    public init(transport: DeviceTransport) { self.transport = transport }

    public func fetch(_ file: RemoteFile, to destination: URL) async throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw FetchError.alreadyExists(destination) }
        let tmp = fm.temporaryDirectory.appendingPathComponent("api-fetch-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        try await transport.pull([file.path], into: tmp)            // -a keeps the original timestamps
        let pulled = tmp.appendingPathComponent(file.name)
        let size = (try? fm.attributesOfItem(atPath: pulled.path)[.size] as? NSNumber)?.int64Value
        guard size == file.size else { throw FetchError.sizeMismatch }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: pulled, to: destination)                // keeps the modification date
    }
}
