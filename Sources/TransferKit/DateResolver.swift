import Foundation
import ImageIO

/// Decides which calendar date a photo belongs to (and therefore which folder it goes in).
/// Order: filename, then EXIF, then phone modification time.
public struct DateResolver: Sendable {
    public init() {}

    /// Samsung names look like 20250720_143022.jpg; screenshots look like
    /// Screenshot_20250720_143022_Chrome.jpg. Find 8 digits that are not part of a longer
    /// number and form a plausible date.
    static let datePattern = try! NSRegularExpression(pattern: #"(?<![0-9])((?:19|20)\d{2})(\d{2})(\d{2})(?![0-9])"#)

    public static func dateFromFilename(_ name: String) -> ResolvedDate? {
        let range = NSRange(name.startIndex..., in: name)
        for m in datePattern.matches(in: name, range: range) {
            guard let y = Int(name[Range(m.range(at: 1), in: name)!]),
                  let mo = Int(name[Range(m.range(at: 2), in: name)!]),
                  let d = Int(name[Range(m.range(at: 3), in: name)!]),
                  (1...12).contains(mo), (1...31).contains(d) else { continue }
            return ResolvedDate(year: y, month: mo, day: d, source: .filename)
        }
        return nil
    }

    /// Reads EXIF DateTimeOriginal ("2025:07:20 14:30:22") from the first bytes of a file.
    public static func dateFromEXIF(_ head: Data) -> ResolvedDate? {
        guard let src = CGImageSourceCreateWithData(head as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = (exif[kCGImagePropertyExifDateTimeOriginal] as? String)
                         ?? (exif[kCGImagePropertyExifDateTimeDigitized] as? String) else { return nil }
        let parts = text.prefix(10).split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3, parts[0] > 1970, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else {
            return nil
        }
        return ResolvedDate(year: parts[0], month: parts[1], day: parts[2], source: .exif)
    }

    public static func dateFromMTime(_ mtime: Date, calendar: Calendar = .current) -> ResolvedDate {
        let c = calendar.dateComponents([.year, .month, .day], from: mtime)
        return ResolvedDate(year: c.year!, month: c.month!, day: c.day!, source: .mtime)
    }

    /// Full resolution. Only touches the phone (to read EXIF) when the filename has no date.
    public func resolve(_ file: RemoteFile, transport: DeviceTransport,
                        calendar: Calendar = .current) async -> ResolvedDate {
        if let d = Self.dateFromFilename(file.name) { return d }
        if let head = try? await transport.readHead(of: file.path, count: 128 * 1024),
           let d = Self.dateFromEXIF(head) { return d }
        return Self.dateFromMTime(file.mtime, calendar: calendar)
    }
}
