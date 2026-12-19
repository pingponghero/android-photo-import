import SwiftUI
import TransferKit

/// Right-hand side when a phone folder is selected: header, the photo grid, and a footer.
struct BrowserDetail: View {
    let model: BrowserModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ZStack {
                if model.isLoading {
                    ProgressView("Reading folder…")
                } else if let error = model.errorMessage {
                    Notice(kind: .warning, text: error)
                } else if model.items.isEmpty {
                    Text("This folder is empty.").foregroundStyle(.secondary)
                } else {
                    PhotoGrid(model: model, items: model.items, thumbSize: model.thumbSize, selection: model.selection)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let notice = model.notice {
                HStack {
                    Image(systemName: "info.circle").accessibilityHidden(true)
                    Text(notice)
                    Spacer()
                    Button("OK") { model.notice = nil }.buttonStyle(.link)
                }
                .padding(8).background(.thinMaterial)
            }
            Divider()
            footer
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text((model.currentFolder as NSString?)?.lastPathComponent ?? "").font(.title3.weight(.semibold))
                HStack(spacing: 4) {
                    Text("\(model.items.count.formatted()) items")
                    if model.library != nil {
                        Text("·")
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                        Text("\(model.onMacCount.formatted()) already on your Mac")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "photo").foregroundStyle(.secondary).accessibilityHidden(true)
            Slider(value: Bindable(model).thumbSize, in: 90...260).frame(width: 110)
                .accessibilityLabel("Thumbnail size")
            Image(systemName: "photo").font(.title3).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var footer: some View {
        HStack {
            if model.selection.isEmpty {
                if model.library != nil {
                    Text("A checkmark means a file with the same name and size is already in your photo folder. Files you moved or renamed there won't show one.")
                } else {
                    Text("Choose a photo folder in Settings to see which photos are already on your Mac.")
                }
            } else {
                let bytes = model.selectedItems.reduce(Int64(0)) { $0 + $1.file.size }
                Text("\(model.selection.count.formatted()) selected · \(byteString(bytes)). Drag to Finder, Space for Quick Look, Delete to remove from the phone.")
            }
            Spacer()
            Button("Copy to Mac…") { model.copySelectionWithPanel() }.disabled(model.selection.isEmpty)
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.vertical, 8)
    }
}
