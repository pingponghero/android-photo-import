import Foundation

/// Parses the output of `find DIR -maxdepth 1 -type f -exec stat -c '%s %Y %n' {} +`.
/// Each record is "<size> <mtime-epoch> <path>" on its own line.
///
/// A filename may in theory contain a newline. Rather than rely on NUL separators (which
/// the phone's toybox `stat` may not support), a line that does not start with
/// "<digits> <digits> /" is treated as the continuation of the previous path.
enum ListingParser {
    private static let recordStart = try! NSRegularExpression(pattern: #"^(\d+) (\d+) (/.*)$"#)

    static func parse(_ output: String) throws -> [RemoteFile] {
        var records: [(size: Int64, mtime: Int64, path: String)] = []
        // Swift treats "\r\n" as ONE character, so normalize before splitting on "\n".
        // (Defensive: plain `adb shell` adds CRs; `exec-out` does not.)
        let normalized = output.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }   // output ends with a newline
        for rawLine in lines {
            let line = String(rawLine)
            let range = NSRange(line.startIndex..., in: line)
            if let m = recordStart.firstMatch(in: line, range: range),
               let size = Int64(line[Range(m.range(at: 1), in: line)!]),
               let mtime = Int64(line[Range(m.range(at: 2), in: line)!]) {
                records.append((size, mtime, String(line[Range(m.range(at: 3), in: line)!])))
            } else if !records.isEmpty {
                records[records.count - 1].path += "\n" + line
            } else if !line.isEmpty {
                throw TransferError.badListing(line)
            }
        }
        return records.map { RemoteFile(path: $0.path, size: $0.size,
                                        mtime: Date(timeIntervalSince1970: TimeInterval($0.mtime))) }
    }

    /// Parses `adb devices -l`.
    static func parseDevices(_ output: String) -> ConnectionState {
        var online: [DeviceInfo] = []
        var unauthorized: DeviceInfo?
        var offline: DeviceInfo?
        for line in output.split(whereSeparator: \.isNewline).dropFirst() {   // first line is a header
            if line.hasPrefix("*") { continue }                                // "* daemon started ..."
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 2 else { continue }
            let model = parts.first(where: { $0.hasPrefix("model:") }).map { String($0.dropFirst(6)) }
            let info = DeviceInfo(serial: parts[0], model: model)
            switch parts[1] {
            case "device": online.append(info)
            case "unauthorized": unauthorized = info
            case "offline": offline = info
            default: break
            }
        }
        if online.count > 1 { return .multiple(online) }
        if let d = online.first { return .connected(d) }
        if let d = unauthorized { return .unauthorized(d) }
        if let d = offline { return .offline(d) }
        return .noDevice
    }
}
