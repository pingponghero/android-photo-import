import Foundation

/// A regular file on the phone, as reported by the single device-side listing call.
public struct RemoteFile: Hashable, Sendable {
    public var path: String        // full path on the phone, e.g. /sdcard/DCIM/Camera/20250720_143022.jpg
    public var size: Int64
    public var mtime: Date

    public init(path: String, size: Int64, mtime: Date) {
        self.path = path
        self.size = size
        self.mtime = mtime
    }

    public var name: String { (path as NSString).lastPathComponent }
}

/// Where a file's date came from. Shown per file so the user can see why it landed in a folder.
public enum DateSource: String, Codable, Sendable {
    case filename   // Samsung style: 20250720_143022.jpg
    case exif       // EXIF DateTimeOriginal
    case mtime      // file modification time on the phone (last resort)
}

public struct ResolvedDate: Hashable, Sendable {
    public var year: Int
    public var month: Int
    public var day: Int
    public var source: DateSource
}

/// A phone as seen by `adb devices -l`.
public struct DeviceInfo: Equatable, Sendable {
    public var serial: String
    public var model: String?
}

/// What the UI needs to know about the phone connection. Each case gets a plain-language
/// explanation in the app (M2).
public enum ConnectionState: Equatable, Sendable {
    case noDevice
    case unauthorized(DeviceInfo)   // phone is showing the "Allow USB debugging?" prompt
    case offline(DeviceInfo)
    case connected(DeviceInfo)
    case multiple([DeviceInfo])
}

public enum TransferError: Error, CustomStringConvertible {
    case adbNotFound
    case adbFailed(String)
    case badListing(String)
    case invalidTemplate(String)
    case notConnected

    public var description: String {
        switch self {
        case .adbNotFound: return "adb not found"
        case .adbFailed(let m): return "adb failed: \(m)"
        case .badListing(let m): return "could not parse the phone's file listing: \(m)"
        case .invalidTemplate(let m): return "invalid folder template: \(m)"
        case .notConnected: return "no phone connected"
        }
    }
}
