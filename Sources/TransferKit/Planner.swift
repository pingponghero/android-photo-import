import Foundation

public struct PlannedFile: Hashable, Sendable {
    public var remote: RemoteFile
    public var sourceFolder: String
    public var date: ResolvedDate
    public var target: URL
    public init(remote: RemoteFile, sourceFolder: String, date: ResolvedDate, target: URL) {
        self.remote = remote; self.sourceFolder = sourceFolder; self.date = date; self.target = target
    }
}

public enum ConflictReason: Hashable, Sendable {
    case differentSizeAtTarget(existing: Int64)
    case sameTargetAsAnotherFile(otherPath: String)
}

public struct Conflict: Hashable, Sendable {
    public var file: PlannedFile
    public var reason: ConflictReason
}

public enum ExclusionReason: String, Sendable {
    case trashed   // Samsung ".trashed-<timestamp>-name.jpg": photos deleted on the phone, kept 30 days
    case hidden    // other dotfiles, e.g. ".pending-*" partial downloads
}

public struct PlanOptions: Sendable {
    public var sources: [String]
    public var destinationRoot: URL
    public var template: FolderTemplate
    public var includeTrashed: Bool

    public static let defaultSources = ["/sdcard/DCIM/Camera"]

    public init(sources: [String] = PlanOptions.defaultSources, destinationRoot: URL,
                template: FolderTemplate? = nil, includeTrashed: Bool = false) {
        self.sources = sources
        self.destinationRoot = destinationRoot
        self.template = template ?? (try! FolderTemplate())
        self.includeTrashed = includeTrashed
    }
}

/// The dry run: what an import WOULD do. Nothing is copied while planning.
public struct ImportPlan: Sendable {
    public var toCopy: [PlannedFile] = []
    public var alreadyPresent: [PlannedFile] = []     // target exists with the same size
    public var conflicts: [Conflict] = []             // never overwritten
    public var excluded: [(file: RemoteFile, reason: ExclusionReason)] = []

    public var totalBytes: Int64 { toCopy.reduce(0) { $0 + $1.remote.size } }
    public var targetFolders: Set<String> { Set(toCopy.map { $0.target.deletingLastPathComponent().path }) }
    public var dateSourceCounts: [DateSource: Int] {
        Dictionary(toCopy.map { ($0.date.source, 1) }, uniquingKeysWith: +)
    }
}

public enum Planner {
    public static func makePlan(transport: DeviceTransport, options: PlanOptions,
                                calendar: Calendar = .current) async throws -> ImportPlan {
        var plan = ImportPlan()
        var claimedTargets: [String: String] = [:]   // target path -> remote path that claimed it
        let resolver = DateResolver()

        for source in options.sources {
            let files = try await transport.listFiles(in: source).sorted { $0.path < $1.path }
            for file in files {
                if file.name.hasPrefix(".") {
                    let reason: ExclusionReason = file.name.hasPrefix(".trashed") ? .trashed : .hidden
                    if !(reason == .trashed && options.includeTrashed) {
                        plan.excluded.append((file, reason))
                        continue
                    }
                }
                try Task.checkCancellation()
                let date = await resolver.resolve(file, transport: transport, calendar: calendar)
                let folder = options.destinationRoot.appendingPathComponent(options.template.render(date))
                let planned = PlannedFile(remote: file, sourceFolder: source, date: date,
                                          target: folder.appendingPathComponent(file.name))

                if let size = existingSize(at: planned.target) {
                    if size == file.size { plan.alreadyPresent.append(planned) }
                    else { plan.conflicts.append(Conflict(file: planned, reason: .differentSizeAtTarget(existing: size))) }
                } else if let other = claimedTargets[planned.target.path] {
                    // Two phone files would land on one path, e.g. Camera/1.jpg and Screenshots/1.jpg.
                    plan.conflicts.append(Conflict(file: planned, reason: .sameTargetAsAnotherFile(otherPath: other)))
                } else {
                    claimedTargets[planned.target.path] = file.path
                    plan.toCopy.append(planned)
                }
            }
        }
        return plan
    }

    private static func existingSize(at url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.int64Value
    }
}
