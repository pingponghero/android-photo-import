import SwiftUI
import TransferKit

/// "Import new photos": pick months, check the plan, watch progress.
struct ImportHomeView: View {
    let model: ImportModel

    var body: some View {
        switch model.stage {
        case .scanning:
            Page(symbol: "iphone.gen3.radiowaves.left.and.right", title: "Looking at your phone…",
                 subtitle: "Reading your photo list. This takes a few seconds.") { ProgressView() }
        case .ready:
            Group {
                if let key = model.openMonthKey, let browser = model.monthBrowser, let month = model.months.first(where: { $0.key == key }) {
                    MonthDetailView(model: model, browser: browser, month: month)
                } else {
                    MonthPicker(model: model)
                }
            }
            .sheet(isPresented: Bindable(model).showPreflight) { PreflightSheet(model: model) }
            .sheet(item: Bindable(model).freeUp, onDismiss: { model.freeUpClosed() }) { MonthFreeUpSheet(model: model, freeUp: $0) }
        case .running:
            ImportProgressView(model: model)
        case .finished:
            if let record = model.record {
                ReportView(record: record, model: model, onRecordChange: { model.record = $0 }, doneTitle: "Done") { model.finishAndRescan() }
            }
        }
    }
}

// MARK: month picker

struct MonthPicker: View {
    let model: ImportModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let error = model.scanError {
                Notice(kind: .warning, text: error).padding()
                Spacer()
            } else if model.months.isEmpty {
                Page(symbol: "checkmark.circle", title: "Nothing to import",
                     subtitle: "No photos or videos were found in the folders being watched.") { EmptyView() }
            } else {
                list
            }
            Divider()
            footer
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Import by month").font(.title2.weight(.semibold))
                if model.allNewCount > 0 {
                    Text("\(model.allNewCount.formatted()) new photos and videos on your phone (\(byteString(model.allNewBytes)))")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Everything on your phone is already on your Mac.").foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button { Task { await model.scan() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        }
        .padding(14)
    }

    private var list: some View {
        let years = Dictionary(grouping: model.months, by: { $0.key.year }).keys.sorted(by: >)
        return List {
            ForEach(years, id: \.self) { year in
                Section(String(year)) {
                    ForEach(model.months.filter { $0.key.year == year }) { m in MonthRow(month: m, model: model) }
                }
            }
        }
        .listStyle(.inset)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Select all with new photos") { model.selectAllNew() }.disabled(model.monthsWithNew.isEmpty)
            Button("Clear") { model.clearSelection() }.disabled(model.selected.isEmpty)
            Spacer()
            if model.selected.isEmpty {
                Text("Tick the months you want to import.").foregroundStyle(.secondary)
            }
            Button {
                model.showPreflight = true
            } label: {
                Text(model.selected.isEmpty ? "Import selected months" :
                        "Import \(model.selectedSummaries.count) \(model.selectedSummaries.count == 1 ? "month" : "months") · \(model.selectedCount.formatted()) files · \(byteString(model.selectedBytes))")
            }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(model.selected.isEmpty)
            .keyboardShortcut(.defaultAction)
        }
        .padding(12)
    }
}

struct MonthRow: View {
    let month: MonthSummary
    let model: ImportModel

    var body: some View {
        let done = month.newCount == 0
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(get: { model.selected.contains(month.key) }, set: { _ in model.toggle(month.key) }))
                .toggleStyle(.checkbox).labelsHidden().disabled(done)
            VStack(alignment: .leading, spacing: 2) {
                Text(month.key.label).font(.headline)
                Text("Goes to \(month.folder)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if done {
                Label("All on your Mac", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(month.newCount.formatted()) new · \(byteString(month.newBytes))").font(.body.monospacedDigit())
                    if month.alreadyOnMac > 0 { Text("\(month.alreadyOnMac.formatted()) already on your Mac").font(.caption).foregroundStyle(.secondary) }
                }
            }
            if month.conflicts > 0 {
                Label("\(month.conflicts)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help("\(month.conflicts) files have the same name as a different file already on your Mac. They are left alone.")
            }
            if month.alreadyOnMac > 0 {
                Button { model.openFreeUp(month: month.key) } label: { Label("Free up space", systemImage: "iphone.and.arrow.forward") }
                    .buttonStyle(.bordered).controlSize(.regular)
                    .help("Remove the \(month.alreadyOnMac.formatted()) photos and videos from \(month.key.label) that are already on your Mac from the phone, after checking each copy")
                    .accessibilityLabel("Free up space: \(month.key.label)")
            }
            Button { model.openMonth(month.key) } label: { Label("View photos", systemImage: "photo.on.rectangle") }
                .buttonStyle(.bordered).controlSize(.regular).help("See the photos in \(month.key.label)")
                .accessibilityLabel("See photos in \(month.key.label)")
        }
        .contentShape(Rectangle())
        .onTapGesture { if done { model.openMonth(month.key) } else { model.toggle(month.key) } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(month.key.label), \(done ? "all on your Mac" : "\(month.newCount) new, \(byteString(month.newBytes))")")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: pre-flight

/// "Here's what will happen", shown before anything is copied.
struct PreflightSheet: View {
    let model: ImportModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Here's what will happen").font(.title2.weight(.semibold))
            VStack(alignment: .leading, spacing: 12) {
                line("1.circle.fill", "Copy \(model.selectedCount.formatted()) photos and videos (\(byteString(model.selectedBytes))) from your phone to your Mac, into \(model.selectedFolderCount) \(model.selectedFolderCount == 1 ? "folder" : "folders") like \(model.selectedSummaries.first?.folder ?? "").",
                     detail: macDetail)
                if let backup = model.backupURL {
                    line("2.circle.fill", "Then copy them to your backup drive: \(backup.path).", detail: backupDetail, warn: !model.backupAvailable || backupProblem != nil)
                }
                line("checkmark.shield.fill", "Nothing is deleted from your phone. Afterwards you can choose to free up space, once the copies have been checked.")
            }
            Spacer(minLength: 0)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Start copying") { model.start(months: model.selected) }
                    .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                    .disabled(enoughSpace == false)
            }
        }
        .padding(24)
        .frame(width: 560, height: 380)
    }

    private var enoughSpace: Bool? {
        model.freeSpace(at: model.libraryURL).map { $0 > model.selectedBytes + (1 << 30) }
    }
    private var macDetail: String {
        guard let free = model.freeSpace(at: model.libraryURL) else { return model.libraryURL?.path ?? "" }
        let path = model.libraryURL?.path ?? ""
        return free > model.selectedBytes + (1 << 30) ? "\(path). \(byteString(free)) free: enough room."
                                                       : "\(path). Only \(byteString(free)) free: not enough room for this import."
    }
    private var backupProblem: String? { model.libraryURL == nil ? nil : AppModelBackupCheck.problem(backup: model.backupURL, library: model.libraryURL) }
    private var backupDetail: String {
        guard model.backupAvailable else { return "Your backup drive isn't connected. Connect it first, or the backup copy will be skipped." }
        if let p = backupProblem { return p }
        if let free = model.freeSpace(at: model.backupURL) { return "\(byteString(free)) free on the drive." }
        return ""
    }

    private func line(_ symbol: String, _ text: String, detail: String? = nil, warn: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(warn ? .orange : .accentColor).font(.title3).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                if let detail { Text(detail).font(.caption).foregroundStyle(warn ? .orange : .secondary) }
            }
        }
    }
}

enum AppModelBackupCheck {
    static func problem(backup: URL?, library: URL?) -> String? {
        guard let backup, let library, FileManager.default.fileExists(atPath: backup.path),
              FileManager.default.fileExists(atPath: library.path) else { return nil }
        return BackupCopier.sameVolume(backup, library) ? "That's the same disk as your photo library, so the backup copy will be skipped. Choose a folder on a different drive in Settings." : nil
    }
}

// MARK: progress

struct ImportProgressView: View {
    let model: ImportModel

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            if let backup = model.backupProgress, model.progress.map({ $0.filesDone == $0.filesTotal }) ?? true {
                Text("Copying to your backup drive…").font(.title2.weight(.semibold))
                ProgressView(value: Double(backup.done), total: Double(max(backup.total, 1))).frame(width: 380)
                Text("\(backup.done.formatted()) of \(backup.total.formatted())").foregroundStyle(.secondary)
            } else if let p = model.progress {
                Text("Copying to your Mac…").font(.title2.weight(.semibold))
                ProgressView(value: Double(p.filesDone), total: Double(max(p.filesTotal, 1))).frame(width: 380)
                Text("\(Int(100 * Double(p.filesDone) / Double(max(p.filesTotal, 1))))%  ·  \(p.filesDone.formatted()) of \(p.filesTotal.formatted()) files")
                    .font(.body.monospacedDigit())
                Text("\(byteString(p.bytesDone)) of \(byteString(p.bytesTotal))  ·  \(Int(p.bytesPerSecond / 1e6)) MB/s  ·  about \(eta(p.etaSeconds)) left")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                ProgressView("Starting…")
            }
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(model.recentFiles.enumerated()), id: \.offset) { _, name in
                    Label(name, systemImage: "checkmark").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            .frame(width: 380, height: 150, alignment: .bottomLeading).clipped()
            Button("Cancel") { model.cancel() }.controlSize(.large)
            Text("Safe to cancel any time: files already copied stay, and nothing is left half-copied. Run it again to continue.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func eta(_ seconds: Double) -> String {
        let t = Int(seconds)
        return t >= 3600 ? "\(t / 3600)h \((t % 3600) / 60)m" : t >= 60 ? "\(t / 60)m \(t % 60)s" : "\(t)s"
    }
}

// MARK: inside one month

/// The photos behind a month row: thumbnails, which are already on the Mac, and an import checkbox.
struct MonthDetailView: View {
    let model: ImportModel
    let browser: BrowserModel
    let month: MonthSummary

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            PhotoGrid(model: browser, items: browser.items, thumbSize: browser.thumbSize, selection: browser.selection)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let notice = browser.notice {
                HStack {
                    Image(systemName: "info.circle").accessibilityHidden(true); Text(notice); Spacer()
                    Button("OK") { browser.notice = nil }.buttonStyle(.link)
                }
                .padding(8).background(.thinMaterial)
            }
            Divider()
            footer
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { model.closeMonth() } label: { Label("All months", systemImage: "chevron.left") }
            VStack(alignment: .leading, spacing: 2) {
                Text(month.key.label).font(.title3.weight(.semibold))
                Text("\(month.newCount.formatted()) new · \(month.alreadyOnMac.formatted()) already on your Mac · goes to \(month.folder)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Slider(value: Bindable(browser).thumbSize, in: 90...260).frame(width: 110).accessibilityLabel("Thumbnail size")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(browser.selection.isEmpty
                 ? "A checkmark means it's already on your Mac and will be skipped. Space for Quick Look, Delete to remove from the phone."
                 : "\(browser.selection.count.formatted()) selected. Drag to Finder, or press Delete to remove from the phone.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            if month.alreadyOnMac > 0 {
                Button(freeUpTitle) { model.openFreeUp(month: month.key, paths: selectedOnMac.isEmpty ? nil : selectedOnMac) }
                    .help("Removes photos already on your Mac from the phone, after checking each copy")
            }
            if month.newCount > 0 {
                Toggle("Import this month", isOn: Binding(get: { model.selected.contains(month.key) }, set: { _ in model.toggle(month.key) }))
                    .toggleStyle(.checkbox)
                Button("Back to months") { model.closeMonth() }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    /// Selected photos that are already on the Mac: "Free up space" takes just these when there are any.
    private var selectedOnMac: Set<String> {
        Set(browser.selectedItems.compactMap { item in if case .onMac = item.status { return item.id } else { return nil } })
    }
    private var freeUpTitle: String {
        selectedOnMac.isEmpty ? "Free up space (\(month.alreadyOnMac.formatted()))…" : "Free up space (\(selectedOnMac.count.formatted()) selected)…"
    }
}
