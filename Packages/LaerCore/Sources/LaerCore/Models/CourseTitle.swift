import Foundation

extension Course {
    /// The course name without a trailing term or campus, such as ", spring 26. City."
    /// The full title stays available for tooltips.
    public var shortTitle: String { Self.shortName(displayTitle) }

    /// The same shortening for names that arrive as plain text, such as an event's location.
    public static func shortName(_ source: String) -> String {
        guard let range = source.range(of: #",[^,]*\d{2,4}[^,]*$"#, options: .regularExpression) else {
            return source.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let name = source[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? source : name
    }
}
