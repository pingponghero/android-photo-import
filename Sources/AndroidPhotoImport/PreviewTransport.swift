import AppKit
import ImageIO
import TransferKit
import UniformTypeIdentifiers

/// A pretend phone with generated gradient "photos", used ONLY by the offscreen preview
/// renderer, so the browser can be reviewed without showing anyone's real pictures.
struct PreviewTransport: DeviceTransport {
    var fileCount = 36

    private func name(_ i: Int) -> String {
        let day = 28 - i / 3
        return String(format: "202612%02d_%02d%02d00.jpg", max(day, 1), 9 + i % 3, i)
    }

    func listFiles(in folder: String) async throws -> [RemoteFile] {
        guard folder.hasSuffix("Camera") else { return [] }
        var files = (0..<fileCount).map { i in
            RemoteFile(path: "\(folder)/\(name(i))", size: Int64(3_000_000 + i * 11_000),
                       mtime: Date(timeIntervalSince1970: 1_798_000_000 - Double(i) * 3600))
        }
        files.append(RemoteFile(path: "\(folder)/20261211_181025.mp4", size: 22_466_406, mtime: Date(timeIntervalSince1970: 1_797_900_000)))
        files.append(RemoteFile(path: "\(folder)/IMG_0042.jpg", size: 2_500_000, mtime: Date(timeIntervalSince1970: 1_797_800_000)))
        return files
    }

    /// Names of the preview files that should appear as "already on the Mac".
    func onMacNames() -> [(name: String, size: Int64, mtime: Date)] {
        var result: [(name: String, size: Int64, mtime: Date)] = []
        for i in 0..<fileCount where i % 3 != 0 {
            let size: Int64 = 3_000_000 + Int64(i) * 11_000
            let mtime = Date(timeIntervalSince1970: 1_798_000_000 - Double(i) * 3600)
            result.append((name: name(i), size: size, mtime: mtime))
        }
        return result
    }

    static func gradient(seed: Int, portrait: Bool) -> Data {
        let (w, h) = portrait ? (600, 800) : (800, 600)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let hue = CGFloat((seed * 37) % 100) / 100
        let c1 = NSColor(hue: hue, saturation: 0.55, brightness: 0.95, alpha: 1).cgColor
        let c2 = NSColor(hue: (hue + 0.18).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.55, alpha: 1).cgColor
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [c1, c2] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil); CGImageDestinationFinalize(dest)
        return out as Data
    }

    func pull(_ remotePaths: [String], into dir: URL) async throws {
        for p in remotePaths {
            let seed = abs(p.hashValue % 1000)
            try Self.gradient(seed: seed, portrait: seed % 4 == 0).write(to: dir.appendingPathComponent((p as NSString).lastPathComponent))
        }
    }
    func mediaStoreThumbnail(of remotePath: String, kind: MediaKind) async throws -> Data? { Self.gradient(seed: 7, portrait: false) }
    func listDirectories(in folder: String) async throws -> [String] {
        switch folder {
        case "/sdcard/DCIM": return ["/sdcard/DCIM/Camera", "/sdcard/DCIM/Screenshots"]
        case "/sdcard/Pictures": return ["/sdcard/Pictures/Messages", "/sdcard/Pictures/WhatsApp"]
        case "/sdcard": return ["/sdcard/Download", "/sdcard/Movies"]
        default: return []
        }
    }
    func remoteSize(of remotePath: String) async throws -> Int64? { nil }
    func readHead(of remotePath: String, count: Int) async throws -> Data { Data() }
    func sha256(of remotePath: String) async throws -> String { "" }
    func sha256s(of remotePaths: [String]) async throws -> [String: String] { [:] }
    func delete(_ remotePaths: [String]) async throws {}
    func rescanMedia(_ remotePaths: [String]) async {}
}
