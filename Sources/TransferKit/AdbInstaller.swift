import CryptoKit
import Foundation

public enum AdbInstallError: Error, CustomStringConvertible {
    case downloadFailed(String)
    case checksumMismatch(expected: String, actual: String)
    case unpackFailed(String)
    case adbMissingInArchive

    public var description: String {
        switch self {
        case .downloadFailed(let m): return "download failed: \(m)"
        case .checksumMismatch: return "the downloaded file did not match the expected checksum, so it was discarded"
        case .unpackFailed(let m): return "could not unpack the download: \(m)"
        case .adbMissingInArchive: return "the download did not contain adb"
        }
    }
}

/// Downloads Google's platform-tools (which contains adb) once, on the user's request.
///
/// Why download instead of bundling: Google's platform-tools zip is covered by the Android
/// SDK License Agreement, whose redistribution terms are unclear for a third-party app (see
/// DESIGN.md). Downloading it onto the user's own Mac means this project never redistributes
/// it. The download is pinned to one exact version and SHA-256, so we only ever run the file
/// we tested.
public struct AdbInstaller: Sendable {
    public static let pinnedVersion = "37.0.3"
    public static let pinnedURL = URL(string: "https://dl.google.com/android/repository/platform-tools_r37.0.3-darwin.zip")!
    public static let pinnedSHA256 = "df21339b9371fef9b19264404338dc686f59a88a1dce634b963da344909001d6"

    public var sourceURL: URL
    public var expectedSHA256: String
    public var installDirectory: URL

    public init(sourceURL: URL = AdbInstaller.pinnedURL,
                expectedSHA256: String = AdbInstaller.pinnedSHA256,
                installDirectory: URL = AdbInstaller.defaultInstallDirectory()) {
        self.sourceURL = sourceURL
        self.expectedSHA256 = expectedSHA256
        self.installDirectory = installDirectory
    }

    /// ~/Library/Application Support/AndroidPhotoImport
    public static func defaultInstallDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AndroidPhotoImport", isDirectory: true)
    }

    public var adbURL: URL { installDirectory.appendingPathComponent("platform-tools/adb") }
    public var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: adbURL.path) }

    /// Downloads, verifies, unpacks and installs. `progress` gets values 0...1 while downloading.
    /// On any failure nothing is installed and temporary files are removed.
    public func install(progress: @Sendable (Double) -> Void = { _ in }) async throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("api-adb-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // 1. Download to a temp file while hashing it.
        let zip = work.appendingPathComponent("platform-tools.zip")
        var hasher = SHA256()
        do {
            let (bytes, response) = try await URLSession.shared.bytes(from: sourceURL)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw AdbInstallError.downloadFailed("server answered \(http.statusCode)")
            }
            let total = Double(max(response.expectedContentLength, 1))
            fm.createFile(atPath: zip.path, contents: nil)
            let out = try FileHandle(forWritingTo: zip)
            defer { try? out.close() }
            var buffer = Data(); buffer.reserveCapacity(1 << 16)
            var received = 0.0
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= 1 << 16 {
                    hasher.update(data: buffer); try out.write(contentsOf: buffer)
                    received += Double(buffer.count); buffer.removeAll(keepingCapacity: true)
                    progress(min(received / total, 1))
                }
            }
            if !buffer.isEmpty { hasher.update(data: buffer); try out.write(contentsOf: buffer) }
            progress(1)
        } catch let e as AdbInstallError { throw e
        } catch is CancellationError { throw CancellationError()
        } catch { throw AdbInstallError.downloadFailed(error.localizedDescription) }

        // 2. Verify BEFORE unpacking anything.
        let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expectedSHA256.lowercased() else {
            throw AdbInstallError.checksumMismatch(expected: expectedSHA256, actual: actual)
        }

        // 3. Unpack with macOS's own ditto (keeps permissions and code signatures intact).
        let unpacked = work.appendingPathComponent("unpacked")
        let r = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", zip.path, unpacked.path])
        guard r.status == 0 else { throw AdbInstallError.unpackFailed(r.stderrString) }
        let adb = unpacked.appendingPathComponent("platform-tools/adb")
        guard fm.isExecutableFile(atPath: adb.path) else { throw AdbInstallError.adbMissingInArchive }
        // Belt and braces: URLSession doesn't quarantine, but make sure Gatekeeper never prompts.
        _ = try? await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/xattr"),
                                         ["-dr", "com.apple.quarantine", unpacked.path])

        // 4. Swap into place.
        try fm.createDirectory(at: installDirectory, withIntermediateDirectories: true)
        let finalDir = installDirectory.appendingPathComponent("platform-tools")
        try? fm.removeItem(at: finalDir)
        try fm.moveItem(at: unpacked.appendingPathComponent("platform-tools"), to: finalDir)
    }
}
