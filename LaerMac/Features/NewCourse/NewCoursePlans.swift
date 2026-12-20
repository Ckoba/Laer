import Foundation
import LaerCore

/// One plan as the redesigned Plans list shows it.
struct NewCoursePlanEntry: Identifiable, Equatable {
    enum Phase: Equatable { case past, next, future, undated }

    var plan: PlanPreview
    var phase: Phase
    /// The title as written, only tidied (`NewCourseText.cleanTitle`). Empty for an untitled plan.
    var title: String
    var isCancelled: Bool
    /// Teacher-defined fields (including readings) stay inline, independent of the description.
    var readings: [NewCourseReading]
    var note: String { readings.map(\.title).joined(separator: "\n") }
    var descriptionText: String
    var revealsDescription: Bool
    var when: NewCoursePlanTime
    /// A note that is only a web address, shown as a link row.
    var noteLink: URL?
    /// The plan's elements, in the order uploaded. While searching, only the matching ones.
    var elements: [PlanPreview.Element]

    var id: Int { plan.planId }
    var displayTitle: String { title.isEmpty ? String(localized: "Untitled plan") : title }
    var oneLineTitle: String { title.isEmpty ? displayTitle : title.replacingOccurrences(of: "\n", with: " ") }
    /// "No materials posted." shows for a plan with nothing in it, unless it was cancelled.
    var showsEmptyLine: Bool { elements.isEmpty && readings.isEmpty && noteLink == nil && !isCancelled }
}

/// The Plans tab as data: the pinned group, undated plans, then dated plans in date order under their
/// topics, with the one now line and where the list lands. Pure, so it is specified without a view.
struct NewCoursePlansLayout: Equatable {
    struct Section: Identifiable, Equatable {
        var id: String
        /// Shared by every section of one topic. A topic that overlaps others in time is split into runs,
        /// each its own section, so the list keeps moving forward in time.
        var topicKey: String
        /// What the section folds under: its own id, so each header folds only the plans under it, even where
        /// one topic comes back under the same name (owner, 9 Dec 2026: "when one ... iss collpased/expanded
        /// they all do , lets do so its only one"). A topic's first section keeps the key the whole topic had.
        var foldKey: String { id }
        /// The topic's name; nil for plans that have no topic.
        var name: String?
        /// "Oct 27 – Nov 10", the span of the topic's plans.
        var range: String?
        var entries: [NewCoursePlanEntry]
        var isPast: Bool
    }

    enum NowMark: Equatable {
        /// Between two topics, above this topic's header.
        case beforeSection(String)
        /// Inside a topic, above the plan at this index.
        case beforeEntry(sectionID: String, index: Int)
    }

    /// Pinned plans, which also stay in their own topic below.
    var pinned: [NewCoursePlanEntry]
    var undated: [NewCoursePlanEntry]
    var sections: [Section]
    var now: NowMark?
    var nextPlanID: Int?
    /// The plan whose start sits whole under the head when the list opens: the one before the next
    /// plan, so the next plan is the first card below it.
    var landingPlanID: Int?
    var isSearching: Bool

    var isEmpty: Bool { pinned.isEmpty && undated.isEmpty && sections.isEmpty }

    /// Every plan in reading order, without the pinned shortcuts.
    var entriesInOrder: [NewCoursePlanEntry] { undated + sections.flatMap(\.entries) }

    /// The plan the index and the rail mark: the one holding the open file, else the one in view. A file that
    /// several plans hold marks the one in view when that is among them, else the first.
    func markedPlanID(openFile: String?, courseId: Int, inView: Int?) -> Int? {
        guard let openFile else { return inView }
        let holders = entriesInOrder.filter { entry in
            entry.elements.contains { Resource(planElement: $0, courseId: courseId).id == openFile }
        }.map(\.id)
        return inView.flatMap { holders.contains($0) ? $0 : nil } ?? holders.first ?? inView
    }

    static func make(
        plans: [PlanPreview], topics: [LaerCore.Topic] = [], now: Date, pinned pinnedIDs: Set<Int> = [],
        query: String = "", timeZone: TimeZone = .current, locale: Locale = .current, site: URL? = nil
    ) -> NewCoursePlansLayout {
        let words = NewCourseText.words(query)
        let searching = !words.isEmpty
        // A plan that spans days and has begun (a term-long note, a project block) neither is "next" nor
        // holds the now line: the plans under it carry on being taught.
        let standing = Set(plans.filter { Self.isStanding($0, now: now) }.map(\.planId))
        let nextID = PlanOrder.sections(plans.filter { !standing.contains($0.planId) }, now: now).next?.planId

        func anchor(_ plan: PlanPreview) -> Date? { plan.start ?? plan.stop }
        func entry(_ plan: PlanPreview) -> NewCoursePlanEntry? {
            let title = NewCourseText.cleanTitle(plan.name)
            let raw = plan.planDescription.map(PlainText.tidied) ?? ""
            let link = NewCourseReading.webAddress(raw)
            let description = link == nil ? raw : ""
            let all = plan.elements ?? []
            var kept = all
            // Only files matched: the plan shows just those, without its unrelated readings and link.
            var fileOnly = false
            if searching {
                let own = [title, plan.columnsPlainText, raw, PlanTopics.name(of: plan) ?? ""].joined(separator: " ")
                if !NewCourseText.matches(own, words: words) {
                    kept = all.filter { NewCourseText.matches($0.title ?? "", words: words) }
                    if kept.isEmpty { return nil }
                    fileOnly = true
                }
            }
            let phase: NewCoursePlanEntry.Phase
            if let start = anchor(plan) {
                let end = plan.stop ?? start
                phase = plan.planId == nextID ? .next : (end < now ? .past : .future)
            } else {
                phase = .undated
            }
            return NewCoursePlanEntry(
                plan: plan, phase: phase, title: title, isCancelled: NewCourseText.isCancelled(title),
                readings: fileOnly ? [] : (plan.columns ?? []).flatMap { NewCourseReading.rows(in: $0, site: site) },
                descriptionText: description,
                revealsDescription: words.contains { NewCourseText.matches(description, words: [$0]) },
                when: NewCoursePlanTime(plan, now: now, timeZone: timeZone, locale: locale),
                noteLink: fileOnly ? nil : link, elements: kept
            )
        }

        let undatedPlans = plans.filter { anchor($0) == nil }
        let datedPlans = plans.enumerated().filter { anchor($0.element) != nil }
            .sorted { lhs, rhs in
                let (a, b) = (anchor(lhs.element)!, anchor(rhs.element)!)
                return a == b ? lhs.offset < rhs.offset : a < b
            }
            .map(\.element)

        let undated = undatedPlans.compactMap(entry)
        let pinned = (undatedPlans + datedPlans).filter { pinnedIDs.contains($0.planId) }.compactMap(entry)

        // Sections follow one another by date, whatever order the course lists its topics in. Topics can
        // overlap in time, so the dated plans are walked in date order and each unbroken run of one topic
        // is a section: a topic that comes back after another gets a second section with the same name.
        let groups = PlanTopics.groups(datedPlans, topics: topics, now: now)
            ?? [PlanTopicGroup(id: "other", topicId: nil, name: nil, plans: datedPlans, isCurrent: true)]
        var groupOf: [Int: PlanTopicGroup] = [:]
        for group in groups { for plan in group.plans { groupOf[plan.planId] = group } }
        var sections: [Section] = []
        var runsOfTopic: [String: Int] = [:]
        var run: (group: PlanTopicGroup, entries: [NewCoursePlanEntry])?
        func closeRun() {
            guard let (group, entries) = run else { return }
            let index = runsOfTopic[group.id, default: 0]
            runsOfTopic[group.id] = index + 1
            sections.append(Section(
                id: index == 0 ? group.id : "\(group.id)~\(index)", topicKey: group.id, name: group.name,
                range: Self.range(entries.compactMap { anchor($0.plan) }, now: now, timeZone: timeZone, locale: locale),
                entries: entries, isPast: entries.allSatisfy { $0.phase == .past }
            ))
            run = nil
        }
        for plan in datedPlans {
            guard let group = groupOf[plan.planId], let made = entry(plan) else { continue }
            if let open = run, open.group.id != group.id { closeRun() }
            if run == nil { run = (group, []) }
            run?.entries.append(made)
        }
        closeRun()

        var layout = NewCoursePlansLayout(
            pinned: pinned, undated: undated, sections: sections,
            now: nil, nextPlanID: nextID, landingPlanID: nil, isSearching: searching
        )
        guard !searching else { return layout }
        layout.now = Self.nowMark(sections, standing: standing)
        layout.landingPlanID = Self.landing(sections, nextID: nextID)
        return layout
    }

    /// A plan that spans days and has begun, and has not ended.
    static func isStanding(_ plan: PlanPreview, now: Date) -> Bool {
        guard let start = plan.start, let stop = plan.stop else { return false }
        return start <= now && stop >= now && stop.timeIntervalSince(start) > 36 * 3600
    }

    /// The red line goes above the first plan that is still to come (a standing plan does not count),
    /// when something before it is over: at a topic boundary between sections, else inside one.
    private static func nowMark(_ sections: [Section], standing: Set<Int>) -> NowMark? {
        var seenPast = false
        for section in sections {
            let firstOpen = section.entries.firstIndex { $0.phase != .past && !standing.contains($0.id) }
            let pastBefore = section.entries.prefix(firstOpen ?? section.entries.count).contains { $0.phase == .past }
            if let firstOpen {
                guard seenPast || pastBefore else { return nil }
                return firstOpen == 0 ? .beforeSection(section.id) : .beforeEntry(sectionID: section.id, index: firstOpen)
            }
            seenPast = seenPast || section.entries.contains { $0.phase == .past }
        }
        return nil
    }

    private static func landing(_ sections: [Section], nextID: Int?) -> Int? {
        let dated = sections.flatMap(\.entries)
        guard let nextID, let index = dated.firstIndex(where: { $0.id == nextID }) else { return dated.last?.id }
        return index > 0 ? dated[index - 1].id : nextID
    }

    /// The span of a topic's plans in the plans' own date style ("Oct 27–Nov 3"), with the year
    /// only on a date outside the current one ("Dec 29–Jan 5, 2027"), once when both share it
    /// ("Jan 12–Jan 26, 2027").
    private static func range(_ dates: [Date], now: Date, timeZone: TimeZone, locale: Locale) -> String? {
        guard let first = dates.min(), let last = dates.max() else { return nil }
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        calendar.locale = locale
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).day().month(.abbreviated)
        let thisYear = calendar.component(.year, from: now)
        func day(_ date: Date) -> String {
            date.formatted(calendar.component(.year, from: date) == thisYear ? style : style.year())
        }
        if calendar.isDate(first, inSameDayAs: last) { return day(first) }
        let sharesYear = calendar.component(.year, from: first) == calendar.component(.year, from: last)
        return "\(sharesYear ? first.formatted(style) : day(first))–\(day(last))"
    }
}

/// When a plan takes place, as the Plans list writes it: the time before the date, no weekday and no
/// clock icon ("10:15 AM–12:00 PM · Oct 27"), in the user's locale and the profile's time zone. A plan
/// that fills its whole day shows its date only, and a plan with no dates shows nothing.
struct NewCoursePlanTime: Equatable {
    var time: String?
    var date: String?

    init(_ plan: PlanPreview, now: Date, timeZone: TimeZone, locale: Locale) {
        guard let start = plan.start ?? plan.stop else { return }
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        calendar.locale = locale
        let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: now)
        var dateStyle = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).day().month(.abbreviated)
        if !sameYear { dateStyle = dateStyle.year() }
        date = start.formatted(dateStyle)

        guard let stop = plan.stop, plan.start != nil else { return }
        let clock = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).hour().minute()
        let dayStart = calendar.startOfDay(for: start)
        let wholeDay = start.timeIntervalSince(dayStart) <= 5 * 60
            && stop.timeIntervalSince(dayStart) >= 24 * 3600 - 5 * 60 - 60
        if wholeDay { return }
        time = stop > start ? "\(start.formatted(clock))–\(stop.formatted(clock))" : start.formatted(clock)
    }

    /// "10:15 AM–12:00 PM · Oct 27", or whichever part exists.
    var line: String { [time, date].compactMap { $0 }.joined(separator: " · ") }
}
