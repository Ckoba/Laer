import Foundation
import LaerCore

struct SidebarCourseInitials: Equatable {
    let text: String
    let isCollision: Bool

    static func make(for courses: [Course], locale: Locale) -> [Course.ID: Self] {
        let groups = Dictionary(grouping: courses.map { course in
            NamedCourse(course: course, words: significantWords(in: course.shortTitle))
        }) { named in
            named.words.map { String($0.prefix(1)).uppercased(with: locale) }.joined().nonEmpty ?? "–"
        }
        var reserved = Set(groups.keys)
        var badges: [Course.ID: Self] = [:]
        for (prefix, group) in groups.sorted(by: { $0.key < $1.key }) {
            if group.count == 1, let named = group.first {
                badges[named.course.id] = Self(text: prefix, isCollision: false)
                continue
            }

            let sorted = group.sorted { lhs, rhs in
                let order = lhs.course.displayTitle.compare(
                    rhs.course.displayTitle, options: [.caseInsensitive, .diacriticInsensitive, .numeric], locale: locale
                )
                return order == .orderedSame ? lhs.course.id < rhs.course.id : order == .orderedAscending
            }
            // Look at the same position in the last significant word of every course in the group.
            let endings = sorted.map { Array($0.words.last?.dropFirst() ?? "") }
            let candidateLabels = endings.first?.indices.lazy.compactMap { index -> [String]? in
                let labels = endings.compactMap { ending -> String? in
                    guard ending.indices.contains(index), ending[index].isLetter else { return nil }
                    return prefix + String(ending[index]).uppercased(with: locale)
                }
                guard labels.count == group.count, Set(labels).count == group.count,
                      reserved.isDisjoint(with: labels) else { return nil }
                return labels
            }.first

            for (index, named) in sorted.enumerated() {
                let text = candidateLabels?[index] ?? prefix + (index + 1).formatted(.number.grouping(.never).locale(locale))
                reserved.insert(text)
                badges[named.course.id] = Self(text: text, isCollision: true)
            }
        }
        return badges
    }

    private struct NamedCourse {
        let course: Course
        let words: [Substring]
    }

    private static func significantWords(in title: String) -> [Substring] {
        let words = title.split(whereSeparator: \.isWhitespace).filter { word in
            word.first?.isLetter == true && !word.allSatisfy("IVXL".contains)
        }
        let longerWords = words.count > 2 ? words.filter { $0.count > 2 } : words
        return Array((longerWords.isEmpty ? words : longerWords).prefix(2))
    }
}
