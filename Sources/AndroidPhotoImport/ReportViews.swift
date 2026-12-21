import AppKit
import SwiftUI
import TransferKit

// MARK: the report

/// What happened in one import: counts, every list expandable, thumbnails, Show in Finder,
/// and the "free up space on the phone" controls.
struct ReportView: View {
    let record: ImportRecord
    let model: ImportModel?
    var onRecordChange: (ImportRecord) -> Void
    var doneTitle = "Done"
    var onDone: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                tiles
                if !record.files.isEmpty { ThumbnailStrip(files: record.files) }
                lists
                if !record.files.isEmpty { FreeUpSection(record: record, model: model, onRecordChange: onRecordChange) }
                HStack {
                    Button("Show in Finder") { showInFinder() }.disabled(record.files.isEmpty)
                    Spacer()
                    Button(doneTitle) { onDone() }.buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
            .padding(24)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            if record.cancelled {
                Label("Import cancelled", systemImage: "stop.circle.fill").font(.title2.weight(.semibold)).foregroundStyle(.orange)
                Text("Files copied so far are safe. Run the import again to continue where it stopped.").foregroundStyle(.secondary)
            } else if let why = record.abortReason {
                Label("Import stopped", systemImage: "exclamationmark.triangle.fill").font(.title2.weight(.semibold)).foregroundStyle(.orange)
                Text("\(why). Files copied so far are safe. Plug the phone back in and run it again to continue.").foregroundStyle(.secondary)
            } else {
                Label("Import finished", systemImage: "checkmark.circle.fill").font(.title2.weight(.semibold)).foregroundStyle(.green)
            }
            Text(record.date.formatted(date: .long, time: .shortened) + " · " + record.months.map(\.label).joined(separator: ", "))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var tiles: some View {
        let attention = record.conflicts.count + record.failed.count + record.vanished
        return HStack(alignment: .top, spacing: 12) {
            Tile(value: record.files.count.formatted(), title: "copied", detail: "\(byteString(record.copiedBytes)) · \(Int(record.megabytesPerSecond)) MB/s", color: .green)
            Tile(value: record.alreadyOnMac.formatted(), title: "already on your Mac", detail: "skipped", color: .secondary)
            Tile(value: attention.formatted(), title: "need attention", detail: attention == 0 ? "nothing lost" : "see below", color: attention == 0 ? .secondary : .orange)
            if record.backupPath != nil {
                let failed = record.backupFailed.count + (record.backupAbortReason == nil ? 0 : 1)
                Tile(value: (record.backupCopied + record.backupAlreadyThere).formatted(), title: "on backup drive",
                     detail: failed == 0 ? "verified" : (record.backupAbortReason ?? "\(failed) problems"), color: failed == 0 ? .blue : .orange)
            }
        }
    }

    @ViewBuilder private var lists: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !record.conflicts.isEmpty {
                ProblemList(title: "Left alone: same name, different file (\(record.conflicts.count))", problems: record.conflicts,
                            note: "These files were NOT copied and nothing on your Mac was changed.")
            }
            if !record.failed.isEmpty {
                ProblemList(title: "Couldn't copy (\(record.failed.count))", problems: record.failed, note: "These are still on your phone. Run the import again to retry.")
            }
            if record.vanished > 0 {
                Label("\(record.vanished) files were deleted on the phone while the import ran.", systemImage: "info.circle").foregroundStyle(.secondary)
            }
            if !record.backupFailed.isEmpty {
                ProblemList(title: "Not backed up (\(record.backupFailed.count))", problems: record.backupFailed, note: nil)
            }
            if record.datedByFallback > 0 {
                Label("\(record.datedByFallback) \(record.datedByFallback == 1 ? "file had" : "files had") no date in its name, so its folder came from the photo's EXIF date or the file date.", systemImage: "calendar").foregroundStyle(.secondary).font(.callout)
            }
            if !record.files.isEmpty {
                DisclosureGroup("Copied files (\(record.files.count.formatted()))") {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(record.files.prefix(500), id: \.remotePath) { f in
                            HStack {
                                Text(f.name).font(.caption.monospaced())
                                Text("→ " + ((f.macPath as NSString).deletingLastPathComponent as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.macPath)]) } label: { Image(systemName: "magnifyingglass.circle") }.accessibilityLabel("Show in Finder")
                                    .buttonStyle(.plain).help("Show in Finder").accessibilityLabel("Show \(f.name) in Finder")
                            }
                        }
                        if record.files.count > 500 { Text("…and \(record.files.count - 500) more.").font(.caption).foregroundStyle(.secondary) }
                    }.padding(.top, 6)
                }
            }
        }
    }

    private func showInFinder() {
        guard let first = record.files.first else { return }
        let folders = Set(record.files.map { ($0.macPath as NSString).deletingLastPathComponent })
        if folders.count == 1 { NSWorkspace.shared.open(URL(fileURLWithPath: folders.first!)) }
        else { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: first.macPath)]) }
    }
}

struct Tile: View {
    let value: String, title: String, detail: String
    let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 28, weight: .semibold, design: .rounded)).foregroundStyle(color)
            Text(title).font(.subheadline.weight(.medium))
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

struct ProblemList: View {
    let title: String
    let problems: [ProblemRecord]
    let note: String?
    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                ForEach(problems.prefix(200), id: \.self) { p in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.name).font(.caption.monospaced())
                        Text(p.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(.top, 6)
        } label: { Label(title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
    }
}

/// A strip of what was just copied. Made from the copies on the Mac, so it works after the phone is unplugged.
struct ThumbnailStrip: View {
    let files: [FileRecord]
    @State private var images: [NSImage] = []

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(images.enumerated()), id: \.offset) { _, img in
                    Image(nsImage: img).resizable().scaledToFill().frame(width: 84, height: 84).clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .frame(height: images.isEmpty ? 0 : 84)
        .accessibilityHidden(true)
        .task(id: files.count) {
            let picks = files.filter { MediaKind.of(name: $0.name) == .image }.prefix(14).map(\.macPath)
            images = await Task.detached(priority: .utility) {
                picks.compactMap { path -> NSImage? in
                    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe),
                          let jpeg = ThumbnailService.makeThumbnail(from: data, maxPixel: 200) else { return nil }
                    return NSImage(data: jpeg)
                }
            }.value
        }
    }
}

// MARK: free up space on the phone

struct FreeUpSection: View {
    let record: ImportRecord
    let model: ImportModel?
    var onRecordChange: (ImportRecord) -> Void
    /// What the files are, for "N files from ___ are safely copied".
    var scope = "this import"
    /// False for a month's free-up, which isn't an import.
    var saveToHistory = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Free up space on your phone", systemImage: "iphone.and.arrow.forward").font(.headline)
            content
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private var content: some View {
        if let model {
            if let blocker = model.blocker(for: record) {
                Text(blocker).foregroundStyle(.secondary)
            } else {
                controls(model)
            }
        } else {
            Text("Connect your phone to free up space.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func controls(_ model: ImportModel) -> some View {
        let remaining = record.remainingOnPhone
        let bytes = remaining.reduce(Int64(0)) { $0 + $1.size }
        switch model.cleanState {
        case .working:
            ProgressView("Checking copies and removing…")
        case .trialDone(let n, let name, let macPath):
            Notice(kind: .warning, text: "Removed \(n) \(n == 1 ? "photo" : "photos") from your phone as a test. Now open Google Photos (the app, and photos.google.com) and look for it.")
            if !name.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text("Removed: \(name)").font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if !macPath.isEmpty {
                        Button("Show on Mac") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: macPath)]) }
                            .help("Reveal this photo's copy on your Mac, to recognise it in Google Photos")
                    }
                }
                if !macPath.isEmpty { LocalPhotoPreview(path: macPath) }
            }
            Text("Is it still in Google Photos?").font(.subheadline.weight(.semibold))
            HStack {
                Button("Yes, it's still there") { model.confirmCloudTrial(); model.cleanState = .idle }.buttonStyle(.borderedProminent)
                Button("No, it's gone") { model.cleanState = .cloudWarning }
            }
        case .cloudWarning:
            Notice(kind: .warning, text: "Stop here. With your settings, removing a photo from the phone also removes its cloud copy. Don't remove any more until you've changed that in Google Photos and Samsung Gallery settings. The copies on your Mac and backup drive are untouched.")
        case .done(let message):
            Notice(kind: .good, text: message)
        case .idle:
            Text("\(remaining.count.formatted()) files (\(byteString(bytes))) from \(scope) are safely copied and can be removed from the phone. Each one is checked against your Mac\(model.requireBackup ? " and backup drive" : "") copy first.")
                .fixedSize(horizontal: false, vertical: true)
            Notice(kind: .warning, text: "Removing files over USB is permanent: they skip the phone's trash. Depending on your Google Photos and Samsung settings, it can also remove the cloud copy. Not sure? Try one photo first.")
            Toggle("Google Photos shows \"Backup complete\" on my phone", isOn: Bindable(model).cloudBackupChecked)
            HStack {
                if !model.cloudTrialConfirmed {
                    Button("Remove 1 photo first (recommended)") {
                        model.freeUpSpace(record: record, trial: true, saveToHistory: saveToHistory, update: onRecordChange)
                    }.disabled(!model.cloudBackupChecked)
                }
                Button("Remove all \(remaining.count.formatted()) from phone…") {
                    model.freeUpSpace(record: record, trial: false, saveToHistory: saveToHistory, update: onRecordChange)
                }
                .disabled(!model.cloudBackupChecked || !model.cloudTrialConfirmed)
                .help(model.cloudTrialConfirmed ? "" : "Try one photo first, and check Google Photos.")
            }
            if !model.cloudTrialConfirmed {
                Text("After the one-photo test you'll check Google Photos before the rest can be removed.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// "Free up space" for one month (or the photos selected in it), whichever import copied them.
/// Opened from the month list or the month's photos, so it never disappears with a report.
struct MonthFreeUpSheet: View {
    let model: ImportModel
    let freeUp: ImportModel.MonthFreeUp

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Free up space: \(freeUp.title)").font(.title2.weight(.semibold))
            Text("These are already on your Mac. Removing them from the phone keeps those copies; each one is checked against them first.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                FreeUpSection(record: freeUp.record, model: model, onRecordChange: { model.updateFreeUp($0) },
                              scope: freeUp.title, saveToHistory: false)
            }
            HStack {
                Spacer()
                Button("Done") { model.freeUpClosed() }
                    .keyboardShortcut(.cancelAction).controlSize(.large)
                    .disabled(model.cleanState == .working)
            }
        }
        .padding(24)
        .frame(width: 580, height: 460)
        .interactiveDismissDisabled(model.cleanState == .working)
    }
}

// MARK: history

struct HistoryView: View {
    @Environment(AppModel.self) private var app
    @State private var records: [ImportRecord] = []
    @State private var open: ImportRecord?

    var body: some View {
        Group {
            if let record = open {
                ReportView(record: record, model: app.importer, onRecordChange: { open = $0; reload() }, doneTitle: "Back to history") { open = nil }
            } else if records.isEmpty {
                Page(symbol: "clock", title: "No imports yet", subtitle: "Each import you run is listed here, with what was copied and where it went.") { EmptyView() }
            } else {
                List(records) { r in
                    Button { open = r } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.date.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                                Text(r.months.map(\.label).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text("\(r.files.count.formatted()) copied · \(byteString(r.copiedBytes))").font(.body.monospacedDigit())
                            if r.cancelled || r.abortReason != nil { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Not finished") }
                            if !r.deletedRemotePaths.isEmpty { Image(systemName: "iphone.slash").foregroundStyle(.secondary).help("Some files were removed from the phone").accessibilityLabel("Some files were removed from the phone") }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
        .onAppear { reload() }
    }
    private func reload() { records = app.history.all() }
}
