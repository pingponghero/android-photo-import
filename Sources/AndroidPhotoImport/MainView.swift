import SwiftUI
import TransferKit

/// The window once setup is done. (M2: connection status + a dry-run preview. M3 adds the
/// browser, M4 the real "Import new photos" button.)
struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            StatusBar()
            Divider()
            if model.connection.isConnected { ConnectedView() } else { DisconnectedView() }
        }
        .sheet(isPresented: Bindable(model).showGuide) { GuideSheet() }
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
                Button("Show me how to turn on USB debugging") { model.showGuide = true }.controlSize(.large)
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

struct ConnectedView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(symbol: "photo.on.rectangle.angled", title: "Your phone is ready") {
            VStack(spacing: 14) {
                if let p = model.preview {
                    VStack(spacing: 4) {
                        Text("\(p.newCount.formatted()) new photos and videos").font(.title2.weight(.semibold))
                        Text("\(byteString(p.newBytes)) · \(p.folders) folders · \(p.alreadySynced.formatted()) already on this Mac")
                            .foregroundStyle(.secondary)
                    }
                    if p.conflicts > 0 {
                        Notice(kind: .warning, text: "\(p.conflicts) files have the same name as a different file already on your Mac. They will be left alone.")
                    }
                } else if model.previewBusy {
                    ProgressView("Looking at your phone…")
                } else if let error = model.previewError {
                    Notice(kind: .warning, text: error)
                }
                HStack {
                    Button("Check for new photos") { model.refreshPreview() }
                        .disabled(model.previewBusy || model.settings.libraryPath == nil)
                    Button("Import new photos") {}.buttonStyle(.borderedProminent).disabled(true)
                        .help("Coming in the next update")
                }.controlSize(.large)
                Text("Importing is coming in the next update. For now, this checks what's on your phone without copying anything.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
        }
        .task(id: model.connection) { if model.preview == nil { model.refreshPreview() } }
    }
}
