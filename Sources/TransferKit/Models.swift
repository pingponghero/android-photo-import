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

public enum MediaKind: Sendable {
    case image, video, other

    public static func of(name: String) -> MediaKind {
        switch (name as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "dng", "bmp", "avif": return .image
        case "mp4", "mov", "m4v", "3gp", "mkv", "webm": return .video
        default: return .other
        }
    }
}

extension RemoteFile {
    public var kind: MediaKind { MediaKind.of(name: name) }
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
    public init(year: Int, month: Int, day: Int, source: DateSource) {
        self.year = year; self.month = month; self.day = day; self.source = source
    }
}

/// A phone as seen by `adb devices -l`.
public struct DeviceInfo: Equatable, Sendable {
    public var serial: String
    public var model: String?
    public init(serial: String, model: String?) { self.serial = serial; self.model = model }
}

/// What the UI needs to know about the phone connection. Each case gets a plain-language
/// explanation in the app (M2).
public enum ConnectionState: Equatable, Sendable {
    case noDevice
    case unauthorized(DeviceInfo)   // phone is showing the "Allow USB debugging?" prompt
    case offline(DeviceInfo)
    case connected(DeviceInfo)
    case multiple([DeviceInfo])
    case adbError(String)           // adb itself could not run or answer
}

extension ConnectionState {
    /// Plain-language title and explanation for each state, written for someone who has
    /// never heard of adb. The app shows these verbatim.
    public var headline: String {
        switch self {
        case .noDevice: return "No phone found"
        case .unauthorized: return "Look at your phone"
        case .offline: return "Phone isn't responding"
        case .connected(let d): return "Connected to \(d.displayName)"
        case .multiple: return "More than one phone is connected"
        case .adbError: return "Something is wrong with the phone connection tool"
        }
    }

    public var detail: String {
        switch self {
        case .noDevice:
            return "Plug your phone into this Mac with a USB cable, then unlock the phone. If you have done that, check that USB debugging is on, and that the phone's USB mode is \"File transfer\" and not \"Charging only\"."
        case .unauthorized:
            return "Your phone is asking \"Allow USB debugging?\". Tap Allow, and tick \"Always allow from this computer\" so it doesn't ask again."
        case .offline:
            return "The phone is plugged in but isn't answering. Unplug the cable, wait a few seconds, and plug it back in. If that doesn't help, restart the phone."
        case .connected:
            return "Ready to go."
        case .multiple(let devices):
            return "Unplug all but one phone. Found: " + devices.map(\.displayName).joined(separator: ", ") + "."
        case .adbError(let message):
            return "Try quitting and reopening the app. Details: \(message)"
        }
    }

    public var isConnected: Bool { if case .connected = self { return true }; return false }
}

extension DeviceInfo {
    /// "SM_S911U" -> "Galaxy S23" for the one phone this app supports; otherwise the model code.
    public var displayName: String {
        guard let model else { return serial }
        if model.hasPrefix("SM_S911") { return "Galaxy S23 (\(model))" }
        return model.replacingOccurrences(of: "_", with: "-")
    }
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
