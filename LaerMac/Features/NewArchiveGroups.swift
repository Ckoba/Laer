import Foundation
import LaerCore

struct NewArchiveGroup: Identifiable {
    let title: String
    let courses: [Course]
    var id: String { title }

    static func matching(_ courses: [Course], query: String) -> [Self] {
        let words = query.split(whereSeparator: \.isWhitespace)
        var terms: [String] = []
        var byTerm: [String: [Course]] = [:]
        var withoutTerm: [Course] = []

        for course in courses {
            let term = termSuffix(in: course.title) ?? termSuffix(in: course.displayTitle)
            let fields = [course.title, course.displayTitle, course.courseCode, term].compactMap { $0 }
            guard words.allSatisfy({ word in fields.contains { $0.localizedStandardContains(String(word)) } }) else { continue }
            if let term {
                if byTerm[term] == nil { terms.append(term) }
                byTerm[term, default: []].append(course)
            } else {
                withoutTerm.append(course)
            }
        }

        var groups = terms.map { Self(title: $0, courses: byTerm[$0, default: []]) }
        if !withoutTerm.isEmpty {
            groups.append(Self(title: String(localized: "Projects and other courses"), courses: withoutTerm))
        }
        return groups
    }

    /// The course API has no term or project field. Read the label through its year from
    /// the trailing comma suffix used by Course.shortTitle, without translating its words.
    private static func termSuffix(in title: String) -> String? {
        guard let comma = title.lastIndex(of: ",") else { return nil }
        let suffix = title[title.index(after: comma)...].trimmingCharacters(in: .whitespacesAndNewlines)
        let termPattern = #"^(?:[\p{L}\p{M}][\p{L}\p{M}\s-]*\s[0-9]{2}(?:[0-9]{2})?|[0-9]{4})(?![\p{L}\p{N}])"#
        guard let range = suffix.range(of: termPattern, options: .regularExpression) else { return nil }
        return suffix[range].split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
