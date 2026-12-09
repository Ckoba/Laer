import Foundation

/// The Plans topic sections the person folded shut in one course, by section fold key. Kept on this Mac only.
enum NewCourseCollapsedTopics {
    /// A key without dots, so `@AppStorage` observes it directly.
    static func key(courseId: Int) -> String { "courseCollapsedTopics\(courseId)" }

    /// The plans without a date fold as a topic does, under this key, which no section's can be: sections are
    /// keyed by their topic's id ("t" and digits, then "~" and a number after the first) or "other".
    static let undatedKey = "undated"

    static func decode(_ stored: String) -> Set<String> {
        Set(stored.split(separator: "\n").map(String.init))
    }

    static func encode(_ keys: Set<String>) -> String { keys.sorted().joined(separator: "\n") }

    static func toggling(_ foldKey: String, in stored: String) -> String {
        var keys = decode(stored)
        if !keys.insert(foldKey).inserted { keys.remove(foldKey) }
        return encode(keys)
    }

    static func expanding(_ foldKey: String, in stored: String) -> String {
        encode(decode(stored).subtracting([foldKey]))
    }
}

extension NewCoursePlansLayout {
    /// The section that holds a plan, if it is a dated one.
    func section(containing planID: Int) -> Section? {
        sections.first { $0.entries.contains { $0.id == planID } }
    }

    /// The fold keys of sections a person can fold: only those under a header.
    func foldableKeys() -> Set<String> {
        Set(sections.filter { $0.name != nil }.map(\.foldKey))
    }
}
