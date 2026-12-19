import SwiftUI
import TransferKit

/// First-run flow: tools -> phone -> library folder -> backup drive.
struct SetupFlow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            StepDots(current: model.setupStep.rawValue, count: AppModel.SetupStep.allCases.count).padding(.top, 20)
            switch model.setupStep {
            case .tools: ToolsStep()
            case .phone: PhoneStep()
            case .library: LibraryStep()
            case .backup: BackupStep()
            }
        }
    }
}

// MARK: 1. one-time download of adb

struct ToolsStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(symbol: "arrow.down.circle", title: "One-time setup",
             subtitle: "To talk to your Android phone, this app needs a small tool from Google called platform-tools (about 17 MB).") {
            switch model.adbStatus {
            case .checking:
                ProgressView().controlSize(.small)
            case .missing:
                VStack(spacing: 12) {
                    Button("Download and set up") { model.installAdb() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    Text("Downloaded once from dl.google.com. It is checked against a known fingerprint before it is used. Nothing else is sent over the internet.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                }
            case .installing(let p):
                VStack(spacing: 8) {
                    ProgressView(value: p).frame(width: 280)
                    Text("Downloading… \(Int(p * 100))%").font(.caption).foregroundStyle(.secondary)
                }
            case .failed(let message):
                VStack(spacing: 12) {
                    Notice(kind: .warning, text: "The download didn't work: \(message)")
                    Button("Try again") { model.installAdb() }.controlSize(.large)
                }
            case .ready:
                VStack(spacing: 12) {
                    Notice(kind: .good, text: "Ready.")
                    Button("Continue") { model.setupStep = .phone }
                        .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                }
            }
        }
        .onChange(of: model.adbStatus) { _, new in
            if case .ready = new, model.setupStep == .tools { model.setupStep = .phone }
        }
    }
}

// MARK: 2. connect the phone

struct PhoneStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(symbol: model.connection.isConnected ? "iphone.gen3.circle.fill" : "iphone.gen3",
             title: model.connection.headline, subtitle: model.connection.detail) {
            VStack(spacing: 12) {
                if !model.connection.isConnected {
                    WatchingIndicator()
                    Button("Show me how to turn on USB debugging") { model.showGuide = true }
                        .controlSize(.large)
                }
                HStack {
                    Button("Skip for now") { model.setupStep = .library }.buttonStyle(.link)
                    Button("Continue") { model.setupStep = .library }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(!model.connection.isConnected).keyboardShortcut(.defaultAction)
                }
            }
        }
        .sheet(isPresented: Bindable(model).showGuide) { GuideSheet() }
    }
}

// MARK: 3. where photos go on the Mac

struct LibraryStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let path = model.settings.libraryPath
        Page(symbol: "folder", title: "Where should photos be saved?",
             subtitle: "Photos are sorted into folders by date, like 2025 / [7] July.") {
            VStack(spacing: 12) {
                if let path {
                    Notice(kind: .good, text: path)
                } else {
                    Button("Use \(AppModel.suggestedLibrary.replacingOccurrences(of: NSHomeDirectory(), with: "~"))") {
                        model.settings.libraryPath = AppModel.suggestedLibrary
                    }.controlSize(.large)
                }
                Button(path == nil ? "Choose another folder…" : "Choose a different folder…") { model.chooseLibraryFolder() }
                Button("Continue") { model.setupStep = .backup }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(path == nil).keyboardShortcut(.defaultAction)
            }
        }
    }
}

// MARK: 4. optional backup drive

struct BackupStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(symbol: "externaldrive", title: "Connect a backup hard drive?",
             subtitle: "A second copy on a separate drive keeps your photos safe if your Mac fails. This app can copy every import to it, and won't offer to free up space on your phone until both copies are checked.") {
            VStack(spacing: 12) {
                if let backup = model.settings.backupPath {
                    Notice(kind: .good, text: "Backup folder: \(backup)")
                    if let problem = model.backupProblem { Notice(kind: .warning, text: problem) }
                }
                Button(model.settings.backupPath == nil ? "Choose a folder on my backup drive…" : "Choose a different folder…") {
                    model.chooseBackupFolder()
                }.controlSize(.large)
                HStack {
                    if model.settings.backupPath == nil {
                        Button("No backup drive") { model.skipBackup(); model.finishSetup() }.buttonStyle(.link)
                    }
                    Button("Finish") { model.finishSetup() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(model.settings.backupPath == nil || model.backupProblem != nil)
                        .keyboardShortcut(.defaultAction)
                }
                Text("You can change this any time in Settings.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: USB debugging guide (also reachable from the main window)

struct GuideSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Turn on USB debugging (Samsung)").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(Guide.samsungUSBDebugging) { step in
                        HStack(alignment: .top, spacing: 14) {
                            Text("\(step.id)").font(.title3.weight(.bold)).frame(width: 30, height: 30)
                                .background(Color.accentColor.opacity(0.15), in: Circle())
                            VStack(alignment: .leading, spacing: 6) {
                                Text(step.title).font(.headline)
                                Text(step.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                GuideImage(name: step.imageName)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Notice(kind: model.connection.isConnected ? .good : .info,
                           text: model.connection.isConnected ? "Your phone is connected." : model.connection.headline + ". " + model.connection.detail)
                }
                .padding()
            }
        }
        .frame(width: 560, height: 620)
    }
}

/// Shows the step's screenshot, or a clear placeholder until screenshots are added.
struct GuideImage: View {
    let name: String?
    var body: some View {
        if let name, let image = NSImage(named: name) {
            Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 260).clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            RoundedRectangle(cornerRadius: 8).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                .foregroundStyle(.tertiary).frame(width: 220, height: 60)
                .overlay { Text("Screenshot coming").font(.caption).foregroundStyle(.tertiary) }
                .accessibilityHidden(true)
        }
    }
}
