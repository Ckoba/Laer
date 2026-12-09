import Foundation

/// The Plans overview: a thin rail of ticks that opens into one line per plan.
enum NewCourseOverviewOrder: String, CaseIterable, Identifiable {
    /// Chronological, no topics shown.
    case date
    /// Grouped by topic, still roughly chronological within and across topics.
    case topic

    var id: String { rawValue }
}

struct NewCourseOverviewRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case heading(isPast: Bool)
        case plan(isPast: Bool, isDim: Bool)
        /// The red line between what has passed and what has not.
        case now
        /// Between plans without dates and dated ones.
        case separator
    }

    var id: String
    var title: String
    var kind: Kind
    var planID: Int?
}

extension NewCoursePlansLayout {
    /// One row per plan, no numbers and no count. Pinned shortcuts are left out: pinned plans are listed in their place.
    func overviewRows(order: NewCourseOverviewOrder) -> [NewCourseOverviewRow] {
        func planRow(_ entry: NewCoursePlanEntry) -> NewCourseOverviewRow {
            NewCourseOverviewRow(
                id: "plan-\(entry.id)", title: entry.oneLineTitle,
                kind: .plan(isPast: entry.phase == .past, isDim: entry.title.isEmpty || entry.isCancelled),
                planID: entry.id
            )
        }
        let nowRow = NewCourseOverviewRow(id: "now", title: "", kind: .now, planID: nil)
        var rows: [NewCourseOverviewRow] = []
        switch order {
        case .topic:
            if !undated.isEmpty {
                rows.append(.init(id: "heading-undated", title: String(localized: "Undated"), kind: .heading(isPast: false), planID: nil))
                rows += undated.map(planRow)
            }
            for section in sections {
                if now == .beforeSection(section.id) { rows.append(nowRow) }
                if let name = section.name {
                    rows.append(.init(id: "heading-\(section.id)", title: name, kind: .heading(isPast: section.isPast), planID: nil))
                }
                for (position, entry) in section.entries.enumerated() {
                    if now == .beforeEntry(sectionID: section.id, index: position) { rows.append(nowRow) }
                    rows.append(planRow(entry))
                }
            }
        case .date:
            rows += undated.map(planRow)
            if !undated.isEmpty, !sections.isEmpty {
                rows.append(.init(id: "separator", title: "", kind: .separator, planID: nil))
            }
            for section in sections {
                if now == .beforeSection(section.id), !rows.isEmpty { rows.append(nowRow) }
                for (position, entry) in section.entries.enumerated() {
                    if now == .beforeEntry(sectionID: section.id, index: position) { rows.append(nowRow) }
                    rows.append(planRow(entry))
                }
            }
        }
        return rows
    }

    /// The plans the rail draws as ticks, in order, with where the red mark goes and where topics part.
    var railMarks: [NewCourseRailMark] {
        var marks: [NewCourseRailMark] = []
        for entry in undated { marks.append(.tick(planID: entry.id, isPast: false)) }
        for section in sections {
            if !marks.isEmpty { marks.append(.gap) }
            if now == .beforeSection(section.id) { marks.append(.now) }
            for (position, entry) in section.entries.enumerated() {
                if now == .beforeEntry(sectionID: section.id, index: position) { marks.append(.now) }
                marks.append(.tick(planID: entry.id, isPast: entry.phase == .past))
            }
        }
        return marks
    }
}

enum NewCourseRailMark: Equatable {
    case tick(planID: Int, isPast: Bool)
    case now
    /// Space between two topics.
    case gap
}
