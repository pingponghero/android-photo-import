import Foundation

/// User choices, saved between launches.
public struct AppSettings: Codable, Equatable, Sendable {
    public var libraryPath: String?              // where photos go on the Mac
    public var backupPath: String?               // optional second copy on a backup drive
    public var backupQuestionAnswered = false    // first-run "Connect a backup hard drive?"
    public var requireBackupForDelete = true     // delete needs the drive copy whenever a drive is set up
    public var folderTemplate = FolderTemplate.defaultText
    public var sources = PlanOptions.defaultSources
    public var checksumMode = false
    public var setupCompleted = false
    /// The user tried deleting ONE photo and confirmed its cloud copy survived (see DESIGN.md section 7).
    public var cloudTrialConfirmed = false

    public init() {}

    public var libraryURL: URL? { libraryPath.map { URL(fileURLWithPath: $0) } }
    public var backupURL: URL? { backupPath.map { URL(fileURLWithPath: $0) } }
}

public struct SettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "settings.v1"
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> AppSettings {
        guard let data = defaults.data(forKey: key),
              let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }
    public func save(_ settings: AppSettings) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: key) }
    }
}
