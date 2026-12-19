import Foundation

/// Turns a date into a folder path under the destination root.
/// Default "{YYYY}/[{M}] {MMMM}" gives "2025/[7] July", matching the existing library.
///
/// Tokens: {YYYY} {YY} {MM} {M} {DD} {D} {MMMM} (July) {MMM} (Jul)
public struct FolderTemplate: Equatable, Sendable {
    public static let defaultText = "{YYYY}/[{M}] {MMMM}"
    static let monthNames = ["January", "February", "March", "April", "May", "June", "July",
                             "August", "September", "October", "November", "December"]

    public let text: String

    public init(_ text: String = FolderTemplate.defaultText) throws {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { throw TransferError.invalidTemplate("template is empty") }
        guard !t.hasPrefix("/") else { throw TransferError.invalidTemplate("must be relative to the destination folder") }
        // Check every {token} is one we know.
        let known: Set<String> = ["YYYY", "YY", "MM", "M", "DD", "D", "MMMM", "MMM"]
        var rest = Substring(t)
        while let open = rest.firstIndex(of: "{") {
            guard let close = rest[open...].firstIndex(of: "}") else {
                throw TransferError.invalidTemplate("unclosed {")
            }
            let token = String(rest[rest.index(after: open)..<close])
            guard known.contains(token) else { throw TransferError.invalidTemplate("unknown token {\(token)}") }
            rest = rest[rest.index(after: close)...]
        }
        guard !t.split(separator: "/").contains("..") else {
            throw TransferError.invalidTemplate("'..' is not allowed")
        }
        self.text = t
    }

    /// Relative folder path for a date, e.g. "2025/[7] July".
    public func render(_ d: ResolvedDate) -> String {
        let name = Self.monthNames[d.month - 1]
        let values: [String: String] = [
            "YYYY": String(format: "%04d", d.year), "YY": String(format: "%02d", d.year % 100),
            "MM": String(format: "%02d", d.month), "M": String(d.month),
            "DD": String(format: "%02d", d.day), "D": String(d.day),
            "MMMM": name, "MMM": String(name.prefix(3)),
        ]
        var out = text
        for (k, v) in values { out = out.replacingOccurrences(of: "{\(k)}", with: v) }
        return out
    }
}
