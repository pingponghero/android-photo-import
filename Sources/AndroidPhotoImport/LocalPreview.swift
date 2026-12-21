import AppKit
import SwiftUI
import QuickLookThumbnailing

/// Renders a photo or video from its copy on the Mac, the way Finder would. Used to show exactly
/// which photo a one-photo test is about to remove (or just removed), since a filename alone
/// doesn't let you recognise it.
enum LocalPreview {
    static func image(at path: String, maxSide: CGFloat = 360) async -> NSImage? {
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path),
                                                   size: CGSize(width: maxSide, height: maxSide),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                   representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }
}

struct LocalPhotoPreview: View {
    let path: String
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: 360, maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Preview of the removed photo, from its copy on your Mac")
            } else if failed {
                Text("No preview available for the copy on your Mac.").font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: path) {
            image = await LocalPreview.image(at: path)
            failed = image == nil
        }
    }
}
