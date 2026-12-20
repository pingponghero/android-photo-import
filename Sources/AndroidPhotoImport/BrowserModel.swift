import AppKit
import Observation
import TransferKit

struct BrowserItem: Identifiable, Equatable {
    var file: RemoteFile
    /// nil = not known (yet), or not applicable (no library folder, or not a photo/video).
    var status: LibraryStatus?
    var id: String { file.path }
}

struct SidebarFolder: Identifiable, Hashable {
    let path: String
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

struct SidebarGroup: Identifiable {
    let title: String
    var folders: [SidebarFolder]
    var id: String { title }
}

/// State of the "browse the phone" window: which folder is open, its files, what is selected.
@MainActor
@Observable
final class BrowserModel {
    let transport: DeviceTransport
    let thumbnails: ThumbnailService
    let fetcher: FileFetcher
    var library: LibraryIndex?

    var groups: [SidebarGroup] = []
    var currentFolder: String?
    var items: [BrowserItem] = []
    var selection: Set<String> = []
    var isLoading = false
    var errorMessage: String?
    var thumbSize: Double = 150
    var notice: String?

    init(transport: DeviceTransport, library: LibraryIndex?, cache: ThumbnailCache = ThumbnailCache()) {
        self.transport = transport
        self.library = library
        self.thumbnails = ThumbnailService(transport: transport, cache: cache)
        self.fetcher = FileFetcher(transport: transport)
        cache.trim()
    }

    var onMacCount: Int { items.filter { if case .onMac = $0.status { return true } else { return false } }.count }
    var selectedItems: [BrowserItem] { items.filter { selection.contains($0.id) } }

    // MARK: sidebar

    func loadSidebar() async {
        var result: [SidebarGroup] = []
        for (title, root) in [("Camera roll", "/sdcard/DCIM"), ("Pictures", "/sdcard/Pictures")] {
            let dirs = ((try? await transport.listDirectories(in: root)) ?? [])
                .filter { !($0 as NSString).lastPathComponent.hasPrefix(".") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            if !dirs.isEmpty { result.append(SidebarGroup(title: title, folders: dirs.map(SidebarFolder.init))) }
        }
        let top = Set(((try? await transport.listDirectories(in: "/sdcard")) ?? []).map { ($0 as NSString).lastPathComponent })
        let other = ["Download", "Movies", "Documents"].filter(top.contains).map { SidebarFolder(path: "/sdcard/\($0)") }
        if !other.isEmpty { result.append(SidebarGroup(title: "Other", folders: other)) }
        groups = result
        if currentFolder == nil {
            let camera = "/sdcard/DCIM/Camera"
            if result.flatMap(\.folders).contains(where: { $0.path == camera }) { await open(camera) }
        }
    }

    // MARK: folder contents

    /// Re-reads the open folder (after an import or a delete) so checkmarks and files are current.
    func reloadCurrentFolder() async {
        if let reload = reloadOverride { await reload() } else if let f = currentFolder { await open(f) }
    }

    /// Set when this browser shows something other than a phone folder (the month view in Import).
    var reloadOverride: (() async -> Void)?
    /// Set by the month view in Import: Delete on more than the limit, all already on the Mac,
    /// goes to that month's checked "Free up space" instead of being refused.
    var bulkDeleteOverride: (@MainActor ([BrowserItem]) -> Void)?

    func open(_ folder: String) async {
        currentFolder = folder; isLoading = true; errorMessage = nil; selection = []; items = []
        do {
            let files = try await transport.listFiles(in: folder)
                .filter { !$0.name.hasPrefix(".") }
                .sorted { $0.mtime > $1.mtime }              // newest first, like a camera roll
            guard currentFolder == folder else { return }
            items = files.map { f in
                BrowserItem(file: f, status: f.kind == .other ? nil : library?.quickStatus(for: f))
            }
            isLoading = false
            await resolveSlowStatuses(in: folder)
        } catch {
            guard currentFolder == folder else { return }
            errorMessage = "Couldn't read this folder: \(error)"
            isLoading = false
        }
    }

    /// Files whose names carry no date need EXIF read from the phone to know their folder.
    private func resolveSlowStatuses(in folder: String) async {
        guard let library else { return }
        for index in items.indices where items[index].status == nil && items[index].file.kind != .other {
            guard currentFolder == folder, index < items.count else { return }
            let file = items[index].file
            let status = await library.fullStatus(for: file, transport: transport)
            guard currentFolder == folder, index < items.count, items[index].file == file else { return }
            items[index].status = status
        }
    }

    // MARK: copying to the Mac

    /// Copies the selected files into a Mac folder. Never overwrites.
    func copySelection(to folder: URL) async {
        let files = selectedItems.map(\.file)
        var copied = 0, skipped = 0, failed = 0
        for file in files {
            do { try await fetcher.fetch(file, to: folder.appendingPathComponent(file.name)); copied += 1 }
            catch FetchError.alreadyExists { skipped += 1 }
            catch { failed += 1 }
        }
        var parts = ["Copied \(copied) \(copied == 1 ? "file" : "files") to \(folder.lastPathComponent)."]
        if skipped > 0 { parts.append("\(skipped) already there, left alone.") }
        if failed > 0 { parts.append("\(failed) failed.") }
        notice = parts.joined(separator: " ")
    }

    func copySelectionWithPanel() {
        guard !selection.isEmpty,
              let folder = AppModel.chooseFolder(prompt: "Choose where to copy the selected files") else { return }
        Task { await copySelection(to: folder) }
    }

    // MARK: deleting files you don't want

    /// Delete key / right-click: remove the selected files straight from the phone, after a
    /// confirmation that says plainly which of them are NOT copied anywhere.
    func deleteSelectionFromPhone() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        let limit = DirectDeleter.maxFilesPerAction
        let onMac = items.filter { if case .onMac = $0.status { return true } else { return false } }.count
        guard items.count <= limit else {
            if let bulk = bulkDeleteOverride, onMac == items.count { bulk(items); return }
            if bulkDeleteOverride != nil {
                let notCopied = items.count - onMac
                notice = "\(notCopied.formatted()) of the selected \(notCopied == 1 ? "file isn't" : "files aren't") on your Mac yet. Import them first, then use \"Free up space\", or select \(limit) or fewer to delete them without a copy."
            } else {
                notice = "Select \(limit) or fewer files to delete at once. To clear lots of space, open the month in Import and use \"Free up space\": it only removes files whose Mac copy checks out."
            }
            return
        }
        let files = items.map(\.file)
        let bytes = files.reduce(Int64(0)) { $0 + $1.size }
        guard Self.confirmDirectDelete(count: files.count, bytes: bytes, onMac: onMac) else { return }
        Task {
            let result = await DirectDeleter(transport: transport).delete(files, approval: DeletionApproval(fileCount: files.count, totalBytes: bytes))
            if let why = result.abortReason { notice = "Nothing was deleted: \(why)"; return }
            notice = "Deleted \(result.deleted.count) \(result.deleted.count == 1 ? "file" : "files") from the phone (\(byteString(result.freedBytes)))."
                + (result.failed.isEmpty ? "" : " \(result.failed.count) could not be deleted.")
            await reloadCurrentFolder()
        }
    }

    /// Cancel is the default button.
    static func confirmDirectDelete(count: Int, bytes: Int64, onMac: Int) -> Bool {
        let notCopied = count - onMac
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete \(count.formatted()) \(count == 1 ? "file" : "files") (\(byteString(bytes))) from your phone?"
        var lines: [String] = []
        if notCopied == 0 { lines.append(count == 1 ? "This file is already on your Mac." : "All \(count) are already on your Mac.") }
        else {
            if onMac > 0 { lines.append("\(onMac) of these \(onMac == 1 ? "is" : "are") already on your Mac.") }
            lines.append("\(notCopied) \(notCopied == 1 ? "is" : "are") NOT copied anywhere and will be gone for good.")
        }
        lines.append("")
        lines.append("This skips the phone's trash and can't be undone. If Google Photos backup is on, its copy may be deleted too.")
        alert.informativeText = lines.joined(separator: "\n")
        let cancel = alert.addButton(withTitle: "Cancel")
        let delete = alert.addButton(withTitle: "Delete from Phone")
        cancel.keyEquivalent = "\r"; delete.keyEquivalent = ""
        delete.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
