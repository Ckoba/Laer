import Foundation
import LaerCore

/// The Plans overview: a thin rail of ticks that opens into one line per plan.
enum NewCourseOverviewOrder: String, CaseIterable, Identifiable {
    /// Chronological, no topics shown.
    case date
    /// Grouped by topic, still roughly chronological within and across topics.
    case topic

    var id: String { rawValue }

    /// The order in use: the one the person picked (`stored`), else the one that fits the course.
    static func effective(stored: String, plans: [PlanPreview]) -> Self {
        Self(rawValue: stored) ?? fitting(plans)
    }

    /// Date when nearly every dated lecture is its own topic (four in five, of at least four), as grouping
    /// by topic would then head almost every line; else Topic.
    static func fitting(_ plans: [PlanPreview]) -> Self {
        let dated = plans.filter { $0.start != nil || $0.stop != nil }
        let topics = Set(dated.compactMap(PlanTopics.name(of:)))
        return dated.count >= 4 && topics.count * 5 >= dated.count * 4 ? .date : .topic
    }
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
    var date: String?
    var topic: String?
}

extension NewCoursePlansLayout {
    /// One row per plan, no numbers and no count. Pinned shortcuts are left out: pinned plans are listed in their place.
    func overviewRows(order: NewCourseOverviewOrder, compact: Bool = false) -> [NewCourseOverviewRow] {
        func planRow(_ entry: NewCoursePlanEntry) -> NewCourseOverviewRow {
            NewCourseOverviewRow(
                id: "plan-\(entry.id)", title: entry.oneLineTitle,
                kind: .plan(isPast: entry.phase == .past, isDim: entry.title.isEmpty || entry.isCancelled),
                planID: entry.id, date: entry.when.date
            )
        }
        let nowRow = NewCourseOverviewRow(id: "now", title: "", kind: .now, planID: nil)
        var rows: [NewCourseOverviewRow] = []
        let showsTopics = !topicsOnlyRepeatTitles
        switch order {
        case .topic:
            if !undated.isEmpty {
                rows.append(.init(id: "heading-undated", title: String(localized: "Undated"), kind: .heading(isPast: false), planID: nil))
                rows += undated.map(planRow)
                if !showsTopics { rows.append(.init(id: "separator", title: "", kind: .separator, planID: nil)) }
            }
            // The list goes by date, so a topic that comes back has a section each time. Here each topic is one group,
            // and with groups that overlap in time no one place in them is now.
            let topics = Dictionary(grouping: sections, by: \.topicKey)
            let overlaps = topics.count < sections.count
            var listed = Set<String>()
            for first in sections where listed.insert(first.topicKey).inserted {
                let runs = topics[first.topicKey] ?? [first]
                if !overlaps, now == .beforeSection(first.id) { rows.append(nowRow) }
                if showsTopics, let name = first.name {
                    rows.append(.init(id: "heading-\(first.id)", title: name, kind: .heading(isPast: runs.allSatisfy(\.isPast)), planID: nil))
                } else if overlaps, showsTopics, !rows.isEmpty {
                    rows.append(.init(id: "separator-\(first.id)", title: "", kind: .separator, planID: nil))
                }
                for (position, entry) in runs.flatMap(\.entries).enumerated() {
                    if !overlaps, now == .beforeEntry(sectionID: first.id, index: position) { rows.append(nowRow) }
                    var row = planRow(entry)
                    if compact, showsTopics { row.topic = first.name }
                    rows.append(row)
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
        return compact ? rows.filter { $0.planID != nil } : rows
    }

    /// A course where every topic is one session named after it ("Fieldwork" over "4. Fieldwork"), so its
    /// headings would say each title twice. One topic that adds something keeps them all: without its own
    /// heading a plan would read as part of the topic above it.
    private var topicsOnlyRepeatTitles: Bool {
        !sections.isEmpty && sections.allSatisfy { section in
            guard let name = section.name, section.entries.count == 1, let entry = section.entries.first else { return false }
            return entry.oneLineTitle.localizedStandardContains(name)
        }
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
