import Foundation

/// `DeviceTransport` implemented by running the `adb` command-line tool.
public struct AdbTransport: DeviceTransport {
    public let adbURL: URL
    /// The adb server port. Default 5037, shared with any adb server already running (Android
    /// Studio, scrcpy...). A private port would NOT work: only one adb server at a time can own
    /// the phone's USB connection, so ours would see no devices while another server holds it.
    public let serverPort: Int
    public var serial: String?

    public init(adbURL: URL, serverPort: Int = 5037, serial: String? = nil) {
        self.adbURL = adbURL
        self.serverPort = serverPort
        self.serial = serial
    }

    /// Finds adb: explicit path, then $ADB_PATH, then ./.tools (development), then $PATH.
    public static func locateAdb(explicit: String? = nil) throws -> URL {
        var candidates: [String] = []
        if let explicit { candidates.append(explicit) }
        if let env = ProcessInfo.processInfo.environment["ADB_PATH"] { candidates.append(env) }
        candidates.append(FileManager.default.currentDirectoryPath + "/.tools/platform-tools/adb")
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        candidates += path.split(separator: ":").map { "\($0)/adb" }
        candidates += systemAdbCandidates
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) {
            return URL(fileURLWithPath: c)
        }
        throw TransferError.adbNotFound
    }

    /// Places an adb may live that a Mac app's minimal PATH would miss (Homebrew, Android Studio).
    public static var systemAdbCandidates: [String] {
        ["/opt/homebrew/bin/adb", "/usr/local/bin/adb",
         NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb"]
    }

    // MARK: adb plumbing

    private func baseArgs() -> [String] {
        var a = ["-P", String(serverPort)]
        if let serial { a += ["-s", serial] }
        return a
    }

    private func adb(_ args: [String]) async throws -> ProcessResult {
        try await ProcessRunner.run(adbURL, baseArgs() + args)
    }

    /// Runs a shell command on the phone. `exec-out` (unlike `shell`) gives raw bytes with no
    /// CR/LF translation, which matters for binary data and exact filenames.
    private func shell(_ command: String) async throws -> ProcessResult {
        try await adb(["exec-out", command])
    }

    /// Quotes a value for the phone's shell: 'it'\''s' style.
    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: connection

    public func connectionState() async throws -> ConnectionState {
        // `devices` must not be pinned to a serial, or "multiple devices" could never be seen.
        let r = try await ProcessRunner.run(adbURL, ["-P", String(serverPort), "devices", "-l"])
        guard r.status == 0 else { throw TransferError.adbFailed(r.stderrString) }
        return ListingParser.parseDevices(String(decoding: r.stdout, as: UTF8.self))
    }

    /// True if something is already listening on the adb server port.
    public static func isServerRunning(port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    /// Stops the adb server. Only call this if YOU started it (check `isServerRunning` before
    /// the first adb command); otherwise you would break the user's other adb tools.
    public func killServer() async {
        _ = try? await ProcessRunner.run(adbURL, ["-P", String(serverPort), "kill-server"])
    }

    // MARK: DeviceTransport

    public func listFiles(in folder: String) async throws -> [RemoteFile] {
        let cmd = "find \(Self.quote(folder)) -maxdepth 1 -type f -exec stat -c '%s %Y %n' {} +"
        let r = try await shell(cmd)
        // `find` exits non-zero for a missing folder; an empty folder is fine.
        if r.status != 0 && r.stdout.isEmpty { throw TransferError.adbFailed(r.stderrString) }
        return try ListingParser.parse(String(decoding: r.stdout, as: UTF8.self))
    }

    public func pull(_ remotePaths: [String], into localDirectory: URL) async throws {
        guard !remotePaths.isEmpty else { return }
        // -a keeps timestamps. The trailing slash makes adb treat the destination as a folder.
        let r = try await adb(["pull", "-a"] + remotePaths + [localDirectory.path + "/"])
        if r.status != 0 { throw TransferError.adbFailed(r.stderrString) }
    }

    public func remoteSize(of remotePath: String) async throws -> Int64? {
        let r = try await shell("stat -c %s \(Self.quote(remotePath))")
        guard r.status == 0 else { return nil }
        return Int64(String(decoding: r.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func readHead(of remotePath: String, count: Int) async throws -> Data {
        let r = try await shell("head -c \(count) \(Self.quote(remotePath))")
        guard r.status == 0 else { throw TransferError.adbFailed(r.stderrString) }
        return r.stdout
    }

    public func sha256(of remotePath: String) async throws -> String {
        let r = try await shell("sha256sum \(Self.quote(remotePath))")
        guard r.status == 0,
              let hash = String(decoding: r.stdout, as: UTF8.self).split(separator: " ").first else {
            throw TransferError.adbFailed(r.stderrString)
        }
        return String(hash)
    }

    public func sha256s(of remotePaths: [String]) async throws -> [String: String] {
        var out: [String: String] = [:]
        for chunk in stride(from: 0, to: remotePaths.count, by: 40).map({ Array(remotePaths[$0..<min($0 + 40, remotePaths.count)]) }) {
            // Missing files make sha256sum exit non-zero but the others are still printed,
            // so ignore the exit status and keep whatever parsed.
            let r = try await shell("sha256sum " + chunk.map(Self.quote).joined(separator: " "))
            // Each line: "<64 hex chars>  <path>"
            for line in String(decoding: r.stdout, as: UTF8.self).split(separator: "\n") where line.count > 66 {
                let hash = String(line.prefix(64))
                let path = String(line.dropFirst(66))
                if chunk.contains(path) { out[path] = hash }
            }
        }
        return out
    }

    public func delete(_ remotePaths: [String]) async throws {
        guard !remotePaths.isEmpty else { return }
        // No -f: we WANT a non-zero exit if any file could not be removed.
        let r = try await shell("rm -- " + remotePaths.map(Self.quote).joined(separator: " "))
        if r.status != 0 { throw TransferError.adbFailed(r.stderrString) }
    }

    public func rescanMedia(_ remotePaths: [String]) async {
        for path in remotePaths {
            _ = try? await shell("am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d " +
                                 Self.quote("file://" + path))
        }
    }

    public func listDirectories(in folder: String) async throws -> [String] {
        let r = try await shell("find \(Self.quote(folder)) -mindepth 1 -maxdepth 1 -type d")
        // A missing folder is not an error here: the sidebar just doesn't show it.
        return String(decoding: r.stdout, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    public func mediaStoreThumbnail(of remotePath: String, kind: MediaKind) async throws -> Data? {
        guard kind != .other else { return nil }
        let table = kind == .video ? "video" : "images"
        // The MediaStore knows files by their real path; /sdcard is a symlink to it.
        let real = remotePath.hasPrefix("/sdcard/") ? "/storage/emulated/0/" + remotePath.dropFirst(8) : remotePath
        let sqlPath = real.replacingOccurrences(of: "'", with: "''")        // SQL escaping
        let uri = "content://media/external/\(table)/media"
        let cmd = "id=$(content query --uri \(uri) --projection _id --where \(Self.quote("_data='\(sqlPath)'"))"
                + " | sed -n 's/.*_id=\\([0-9]*\\).*/\\1/p' | head -1); "
                + "[ -n \"$id\" ] && content read --uri \(uri)/$id/thumbnail"
        let r = try await shell(cmd)
        return r.status == 0 && !r.stdout.isEmpty ? r.stdout : nil
    }
}
