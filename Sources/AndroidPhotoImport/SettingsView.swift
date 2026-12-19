import SwiftUI
import TransferKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Photos on this Mac") {
                LabeledContent("Saved to", value: model.settings.libraryPath ?? "Not set")
                Button("Choose folder…") { model.chooseLibraryFolder() }
            }
            Section("Backup drive") {
                LabeledContent("Second copy", value: model.settings.backupPath ?? "None")
                if let problem = model.backupProblem { Text(problem).foregroundStyle(.orange) }
                HStack {
                    Button("Choose folder…") { model.chooseBackupFolder() }
                    if model.settings.backupPath != nil { Button("Remove") { model.skipBackup() } }
                }
                Toggle("Require the backup copy before freeing up phone space", isOn: $model.settings.requireBackupForDelete)
                    .disabled(model.settings.backupPath == nil)
            }
            Section("Tools") {
                if case .ready(let path) = model.adbStatus { LabeledContent("adb", value: path) }
                Button("Run setup again") { model.settings.setupCompleted = false; model.setupStep = .tools }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 420)
    }
}
