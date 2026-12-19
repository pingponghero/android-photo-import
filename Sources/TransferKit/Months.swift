import Foundation

/// A calendar month, e.g. January 2026. The unit the user picks when importing.
public struct MonthKey: Hashable, Comparable, Codable, Sendable {
    public var year: Int
    public var month: Int
    public init(year: Int, month: Int) { self.year = year; self.month = month }

    public static func < (a: MonthKey, b: MonthKey) -> Bool { (a.year, a.month) < (b.year, b.month) }

    public var label: String { "\(FolderTemplate.monthNames[month - 1]) \(year)" }

    /// "2026-01" (for the command line)
    public var code: String { String(format: "%04d-%02d", year, month) }

    public init?(code: String) {
        let p = code.split(separator: "-").compactMap { Int($0) }
        guard p.count == 2, (1...12).contains(p[1]), p[0] > 1970 else { return nil }
        self.init(year: p[0], month: p[1])
    }

    public init(_ date: ResolvedDate) { self.init(year: date.year, month: date.month) }
}

/// What the phone holds for one month, and what an import of it would do.
public struct MonthSummary: Identifiable, Equatable, Sendable {
    public var key: MonthKey
    public var folder: String            // where it goes, e.g. "2026/[1] January"
    public var newCount = 0
    public var newBytes: Int64 = 0
    public var alreadyOnMac = 0
    public var conflicts = 0
    public var id: MonthKey { key }
    public init(key: MonthKey, folder: String, newCount: Int = 0, newBytes: Int64 = 0, alreadyOnMac: Int = 0, conflicts: Int = 0) {
        self.key = key; self.folder = folder; self.newCount = newCount; self.newBytes = newBytes
        self.alreadyOnMac = alreadyOnMac; self.conflicts = conflicts
    }
    public var totalOnPhone: Int { newCount + alreadyOnMac + conflicts }
}

extension ImportPlan {
    /// The plan grouped by month, newest first. Months whose files are all on the Mac are included
    /// too, so the user can see they're done.
    public func months(template: FolderTemplate) -> [MonthSummary] {
        var byMonth: [MonthKey: MonthSummary] = [:]
        func summary(_ d: ResolvedDate) -> MonthKey {
            let key = MonthKey(d)
            if byMonth[key] == nil {
                byMonth[key] = MonthSummary(key: key, folder: template.render(ResolvedDate(year: d.year, month: d.month, day: 1, source: d.source)))
            }
            return key
        }
        for f in toCopy { let k = summary(f.date); byMonth[k]!.newCount += 1; byMonth[k]!.newBytes += f.remote.size }
        for f in alreadyPresent { byMonth[summary(f.date)]!.alreadyOnMac += 1 }
        for c in conflicts { byMonth[summary(c.file.date)]!.conflicts += 1 }
        return byMonth.values.sorted { $0.key > $1.key }
    }

    /// The same plan, limited to the chosen months.
    public func restricted(to months: Set<MonthKey>) -> ImportPlan {
        var p = ImportPlan()
        p.toCopy = toCopy.filter { months.contains(MonthKey($0.date)) }
        p.alreadyPresent = alreadyPresent.filter { months.contains(MonthKey($0.date)) }
        p.conflicts = conflicts.filter { months.contains(MonthKey($0.file.date)) }
        return p
    }
}
