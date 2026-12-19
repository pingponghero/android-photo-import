import SwiftUI
import TransferKit

enum SidebarSelection: Hashable {
    case home                 // "Import new photos"
    case history
    case phone(String)        // a folder on the phone
}

/// The window once setup is done: a Finder-style layout. Sidebar on the left (Import, the
/// phone's folders, places on this Mac), content on the right.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SidebarSelection?

    init(initialSelection: SidebarSelection? = .home) { _selection = State(initialValue: initialSelection) }

    var body: some View {
        VStack(spacing: 0) {
            StatusBar()
            Divider()
            if model.connection.isConnected, let browser = model.browser {
                NavigationSplitView {
                    SidebarView(browser: browser, selection: $selection)
                        .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
                } detail: {
                    switch selection {
                    case .phone: BrowserDetail(model: browser)
                    case .history: HistoryView()
                    default:
                        if let importer = model.importer { ImportHomeView(model: importer) } else { ProgressView() }
                    }
                }
                .task { await browser.loadSidebar() }
                .onChange(of: selection) { _, new in
                    if case .phone(let path) = new { Task { await browser.open(path) } }
                }
            } else {
                DisconnectedView()
            }
        }
        .sheet(isPresented: Bindable(model).showGuide) { GuideSheet() }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    let browser: BrowserModel
    @Binding var selection: SidebarSelection?

    var body: some View {
        List(selection: $selection) {
            Section {
                Label("Import new photos", systemImage: "square.and.arrow.down").tag(SidebarSelection.home)
                Label("History", systemImage: "clock").tag(SidebarSelection.history)
            }
            ForEach(browser.groups) { group in
                Section(group.title) {
                    ForEach(group.folders) { folder in
                        Label(folder.name, systemImage: "folder").tag(SidebarSelection.phone(folder.path))
                    }
                }
            }
            Section("On this Mac") {
                if let library = model.settings.libraryURL { MacFolderRow(title: "Photo library", url: library, symbol: "photo.on.rectangle") }
                if let backup = model.settings.backupURL { MacFolderRow(title: "Backup drive", url: backup, symbol: "externaldrive") }
            }
        }
        .listStyle(.sidebar)
    }
}

/// A place on this Mac. Click to open it in Finder.
struct MacFolderRow: View {
    let title: String
    let url: URL
    let symbol: String

    var body: some View {
        Button { NSWorkspace.shared.open(url) } label: {
            Label(title, systemImage: symbol)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .help("Open in Finder")
        .accessibilityHint("Opens in Finder")
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(model.connection.isConnected ? Color.green : Color.orange).frame(width: 10, height: 10)
            Text(model.connection.headline).font(.headline)
            Spacer()
            Button("Setup guide") { model.showGuide = true }.buttonStyle(.link)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

struct DisconnectedView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Page(symbol: symbol, title: model.connection.headline, subtitle: model.connection.detail) {
            if case .unauthorized = model.connection {
                Notice(kind: .warning, text: "Waiting for you to tap Allow on the phone. This screen updates by itself.")
            } else {
                VStack(spacing: 14) {
                    WatchingIndicator()
                    Button("Show me how to turn on USB debugging") { model.showGuide = true }.controlSize(.large)
                }
            }
        }
    }
    private var symbol: String {
        switch model.connection {
        case .unauthorized: "hand.tap"
        case .multiple: "iphone.gen3.badge.plus"
        case .adbError: "exclamationmark.triangle"
        default: "cable.connector"
        }
    }
}
