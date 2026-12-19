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

    /// Files dropped onto a Mac folder in the sidebar arrive as temporary local files.
    /// Copy them in; never overwrite.
    func importDropped(_ urls: [URL], into folder: URL) -> String {
        var copied = 0, skipped = 0
        for url in urls {
            let target = folder.appendingPathComponent(url.lastPathComponent)
            if FileManager.default.fileExists(atPath: target.path) { skipped += 1; continue }
            if (try? FileManager.default.copyItem(at: url, to: target)) != nil { copied += 1 }
        }
        return "Copied \(copied) \(copied == 1 ? "file" : "files") to \(folder.lastPathComponent)." + (skipped > 0 ? " \(skipped) already there, left alone." : "")
    }
}
