import AppKit
import Quartz
import SwiftUI
import TransferKit
import UniformTypeIdentifiers

// MARK: - Drag out to Finder

/// What a dragged item remembers about its file.
final class PromiseInfo {
    let file: RemoteFile
    init(file: RemoteFile) { self.file = file }
}

/// Limits how many phone copies run at once (a drag of 200 photos must not open 200 adb pulls).
actor AsyncGate {
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let limit: Int
    init(limit: Int) { self.limit = limit }
    func enter() async {
        if running < limit { running += 1 } else { await withCheckedContinuation { waiting.append($0) } }
    }
    func leave() { if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() } }
}

/// Fulfils "file promises". When you drag a photo out of the window, nothing is copied yet.
/// Finder (or any app) receives a PROMISE; only when it is dropped does macOS call
/// `writePromiseTo` with the exact place to write, and only then do we pull the file from the
/// phone. These callbacks arrive on a background queue, so this class touches no UI state.
final class PromiseDelegate: NSObject, NSFilePromiseProviderDelegate {
    private let fetcher: FileFetcher
    private let gate = AsyncGate(limit: 2)
    private let queue: OperationQueue = { let q = OperationQueue(); q.qualityOfService = .userInitiated; return q }()

    init(fetcher: FileFetcher) { self.fetcher = fetcher }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        (provider.userInfo as? PromiseInfo)?.file.name ?? "file"
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        guard let file = (provider.userInfo as? PromiseInfo)?.file else { completionHandler(CocoaError(.fileNoSuchFile)); return }
        Task {
            await gate.enter()
            do { try await fetcher.fetch(file, to: url); await gate.leave(); completionHandler(nil) }   // keeps name + timestamps
            catch { await gate.leave(); completionHandler(error) }
        }
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { queue }
}

// MARK: - The grid

struct PhotoGrid: NSViewRepresentable {
    let model: BrowserModel
    let items: [BrowserItem]
    let thumbSize: Double
    let selection: Set<String>

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let grid = GridCollectionView()
        grid.coordinator = context.coordinator
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 10; layout.minimumLineSpacing = 10
        layout.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        grid.collectionViewLayout = layout
        grid.dataSource = context.coordinator
        grid.delegate = context.coordinator
        grid.isSelectable = true
        grid.allowsMultipleSelection = true             // click, shift-click, cmd-click work as in Finder
        grid.backgroundColors = [.clear]
        grid.register(PhotoCell.self, forItemWithIdentifier: PhotoCell.identifier)
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)   // drag out to Finder / Desktop
        grid.setDraggingSourceOperationMask(.copy, forLocal: true)
        grid.setAccessibilityLabel("Photos on your phone")
        context.coordinator.grid = grid

        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.sync(items: items, thumbSize: thumbSize, selection: selection)
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate,
                             NSCollectionViewDelegateFlowLayout, QLPreviewPanelDataSource {
        let model: BrowserModel
        weak var grid: GridCollectionView?
        private(set) var items: [BrowserItem] = []
        private let memory = NSCache<NSString, NSImage>()
        private var suppressSelectionEvents = false
        private let promises: PromiseDelegate
        private var previewURL: URL?

        init(model: BrowserModel) {
            self.model = model
            self.promises = PromiseDelegate(fetcher: model.fetcher)
            memory.countLimit = 600
        }

        // Keep the AppKit grid in step with SwiftUI's state.
        func sync(items newItems: [BrowserItem], thumbSize: Double, selection: Set<String>) {
            guard let grid else { return }
            if let layout = grid.collectionViewLayout as? NSCollectionViewFlowLayout {
                let size = NSSize(width: thumbSize, height: thumbSize + PhotoCellView.labelHeight)
                if layout.itemSize != size { layout.itemSize = size; layout.invalidateLayout() }
            }
            if newItems.map(\.id) != items.map(\.id) {
                items = newItems
                grid.reloadData()
            } else if newItems != items {
                var changed = Set<IndexPath>()
                for i in newItems.indices where newItems[i] != items[i] { changed.insert(IndexPath(item: i, section: 0)) }
                items = newItems
                grid.reloadItems(at: changed)
            }
            let wanted = Set(items.indices.filter { selection.contains(items[$0].id) }.map { IndexPath(item: $0, section: 0) })
            if grid.selectionIndexPaths != wanted {
                suppressSelectionEvents = true
                grid.selectionIndexPaths = wanted
                suppressSelectionEvents = false
            }
        }

        // MARK: data source

        func collectionView(_ cv: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

        func collectionView(_ cv: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let cell = cv.makeItem(withIdentifier: PhotoCell.identifier, for: indexPath) as! PhotoCell
            let item = items[indexPath.item]
            cell.configure(item, image: memory.object(forKey: item.id as NSString))
            if memory.object(forKey: item.id as NSString) == nil, item.file.kind != .other {
                cell.loadTask = Task { [weak self, weak cell] in
                    guard let self else { return }
                    guard let data = await self.model.thumbnails.thumbnail(for: item.file),
                          !Task.isCancelled, let image = NSImage(data: data) else { return }
                    self.memory.setObject(image, forKey: item.id as NSString)
                    cell?.showThumbnail(image, forPath: item.id)
                }
            }
            return cell
        }

        // MARK: selection

        func collectionView(_ cv: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { publishSelection() }
        func collectionView(_ cv: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { publishSelection() }
        private func publishSelection() {
            guard !suppressSelectionEvents, let grid else { return }
            let ids = Set(grid.selectionIndexPaths.compactMap { $0.item < items.count ? items[$0.item].id : nil })
            if ids != model.selection { model.selection = ids }
        }

        // MARK: drag out

        func collectionView(_ cv: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
            let file = items[indexPath.item].file
            let type = UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data
            let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: promises)
            provider.userInfo = PromiseInfo(file: file)
            return provider
        }

        // MARK: context menu

        func menu(forItemAt indexPath: IndexPath) -> NSMenu {
            if let grid, !grid.selectionIndexPaths.contains(indexPath) { grid.selectionIndexPaths = [indexPath]; publishSelection() }
            let menu = NSMenu()
            menu.addItem(withTitle: "Quick Look", action: #selector(quickLook), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Copy to Mac…", action: #selector(copyToMac), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Delete from Phone…", action: #selector(deleteFromPhone), keyEquivalent: "").target = self
            if case .onMac = items[indexPath.item].status {
                menu.addItem(withTitle: "Show Copy in Finder", action: #selector(showInFinder), keyEquivalent: "").target = self
            }
            return menu
        }
        @objc func copyToMac() { model.copySelectionWithPanel() }
        @objc func deleteFromPhone() { model.deleteSelectionFromPhone() }
        @objc func showInFinder() {
            let urls = model.selectedItems.compactMap { item -> URL? in if case .onMac(let u) = item.status { return u } else { return nil } }
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }

        // MARK: Quick Look (space bar)

        @objc func quickLook() {
            guard let panel = QLPreviewPanel.shared() else { return }
            if panel.isVisible { panel.orderOut(nil); return }
            guard let item = model.selectedItems.first else { return }
            let file = item.file
            // Quick Look needs a real file, so pull this one into a temporary preview folder first.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("api-preview", isDirectory: true)
            let target = dir.appendingPathComponent(file.name)
            Task {
                if !FileManager.default.fileExists(atPath: target.path) {
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    do { try await model.fetcher.fetch(file, to: target) } catch { model.notice = "Couldn't preview: \(error)"; return }
                }
                previewURL = target
                panel.dataSource = self
                panel.reloadData()
                panel.makeKeyAndOrderFront(nil)
            }
        }
        nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }
        nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
            MainActor.assumeIsolated { previewURL as NSURL? }
        }
    }
}

/// NSCollectionView plus: space bar = Quick Look, right-click menu.
final class GridCollectionView: NSCollectionView {
    weak var coordinator: PhotoGrid.Coordinator?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: coordinator?.deleteFromPhone()          // Delete and forward-delete keys
        default:
            if event.characters == " " { coordinator?.quickLook() } else { super.keyDown(with: event) }
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        return coordinator?.menu(forItemAt: ip)
    }
}

// MARK: - One cell

final class PhotoCell: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("PhotoCell")
    var loadTask: Task<Void, Never>?
    private(set) var representedPath: String?
    private var cellView: PhotoCellView { view as! PhotoCellView }

    override func loadView() { view = PhotoCellView() }

    override var isSelected: Bool { didSet { cellView.showSelected(isSelected) } }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel(); loadTask = nil          // scrolled away: stop waiting for this thumbnail
        representedPath = nil
    }

    func configure(_ item: BrowserItem, image: NSImage?) {
        representedPath = item.id
        cellView.configure(item, image: image)
    }

    func showThumbnail(_ image: NSImage, forPath path: String) {
        guard representedPath == path else { return }   // the cell was reused for another photo
        cellView.setImage(image)
    }
}

final class PhotoCellView: NSView {
    static let labelHeight: CGFloat = 34
    private let imageView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let badge = NSImageView()
    private let videoMark = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true; imageView.layer?.cornerRadius = 6; imageView.layer?.masksToBounds = true
        label.font = .systemFont(ofSize: 11); label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle; label.maximumNumberOfLines = 2
        label.cell?.truncatesLastVisibleLine = true
        badge.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Already on your Mac")
        badge.contentTintColor = .systemGreen
        badge.wantsLayer = true; badge.layer?.backgroundColor = NSColor.white.cgColor
        badge.layer?.cornerRadius = 9
        videoMark.image = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: "Video")
        videoMark.contentTintColor = .white
        [imageView, label, badge, videoMark].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = Self.labelHeight
        imageView.frame = NSRect(x: 6, y: h, width: bounds.width - 12, height: bounds.height - h - 6)
        label.frame = NSRect(x: 4, y: 2, width: bounds.width - 8, height: h - 4)
        badge.frame = NSRect(x: bounds.width - 30, y: bounds.height - 30, width: 18, height: 18)
        videoMark.frame = NSRect(x: 12, y: h + 6, width: 22, height: 22)
    }

    func configure(_ item: BrowserItem, image: NSImage?) {
        label.stringValue = item.file.name
        let isMedia = item.file.kind != .other
        if let image { setImage(image) }
        else if isMedia { imageView.image = NSImage(systemSymbolName: item.file.kind == .video ? "video" : "photo", accessibilityDescription: nil); imageView.contentTintColor = .tertiaryLabelColor }
        else { imageView.image = NSWorkspace.shared.icon(for: UTType(filenameExtension: (item.file.name as NSString).pathExtension) ?? .data); imageView.contentTintColor = nil }
        var onMac = false
        if case .onMac = item.status { onMac = true }
        badge.isHidden = !onMac
        videoMark.isHidden = item.file.kind != .video
        var description = item.file.name
        switch item.status {
        case .onMac: description += ", already on your Mac"
        case .differentFileThere: description += ", a different file with this name is on your Mac"
        default: break
        }
        setAccessibilityElement(true); setAccessibilityRole(.image); setAccessibilityLabel(description)
        toolTip = description
    }

    func setImage(_ image: NSImage) { imageView.image = image; imageView.contentTintColor = nil }

    func showSelected(_ on: Bool) {
        layer?.backgroundColor = on ? NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor : nil
    }
}
