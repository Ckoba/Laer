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
    /// "No materials posted." shows for a coming plan with nothing in it, unless it was cancelled: on a past one
    /// there is nothing to wait for, and until the plan's own columns are read nobody knows.
    var showsEmptyLine: Bool {
        elements.isEmpty && readings.isEmpty && noteLink == nil && !isCancelled && phase != .past && plan.columns != nil
    }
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

    private struct FileHolders: Equatable {
        let first: Int
        var others: Set<Int> = []

        mutating func add(_ planID: Int) {
            if planID != first { others.insert(planID) }
        }

        func contains(_ planID: Int) -> Bool {
            planID == first || others.contains(planID)
        }
    }

    /// Pinned plans, which also stay in their own topic below.
    var pinned: [NewCoursePlanEntry]
    var undated: [NewCoursePlanEntry]
    var sections: [Section]
    var now: NowMark?
    var nextPlanID: Int?
    /// The plan whose start sits whole under the head when the list opens: the one before the next
    /// plan, so the next plan is the first card below it. With no plan ahead, the one holding the file
    /// last opened here, else the first.
    var landingPlanID: Int?
    var isSearching: Bool
    private var holdersByFile: [String: FileHolders]

    var isEmpty: Bool { pinned.isEmpty && undated.isEmpty && sections.isEmpty }

    /// Every plan in reading order, without the pinned shortcuts.
    var entriesInOrder: [NewCoursePlanEntry] { undated + sections.flatMap(\.entries) }

    /// The plan the index and the rail mark: the one holding the open file, else the one in view. A file that
    /// several plans hold marks the one in view when that is among them, else the first.
    func markedPlanID(openFile: String?, inView: Int?) -> Int? {
        #if DEBUG
        if Thread.isMainThread {
            MainActor.assumeIsolated { NewCourseRenders.note(.markedPlanLookup) }
        }
        #endif
        guard let openFile else { return inView }
        guard let holders = holdersByFile[openFile] else { return inView }
        if let inView, holders.contains(inView) { return inView }
        return holders.first
    }

    static func make(
        plans: [PlanPreview], topics: [LaerCore.Topic] = [], now: Date, pinned pinnedIDs: Set<Int> = [],
        query: String = "", zones: NewCoursePlanZones = .init(), locale: Locale = .current, site: URL? = nil,
        lastOpened: [String] = []
    ) -> NewCoursePlansLayout {
        let words = NewCourseText.words(query)
        let searching = !words.isEmpty
        // Asked at the school: a day-long assignment there may fill a day here without being one.
        let wholeDays = Set(plans.filter { NewCoursePlanZones.isWholeDay($0, in: zones.school ?? zones.mac) }.map(\.planId))
        let plans = plans.map(zones.plan)
        var calendar = Calendar.current
        calendar.timeZone = zones.mac
        calendar.locale = locale
        // A plan that spans days and has begun (a term-long note, a project block) neither is "next" nor
        // holds the now line: the plans under it carry on being taught.
        let standing = Set(plans.filter { Self.isStanding($0, now: now) }.map(\.planId))
        let nextID = PlanOrder.sections(plans.filter { !standing.contains($0.planId) }, now: now).next?.planId

        func anchor(_ plan: PlanPreview) -> Date? { plan.start ?? plan.stop }
        /// "oct" finds the month and "14 oct" that day; words beside them match the plan as ever. A number with no
        /// month is no date: "lecture 7" is not the 7th.
        func isDated(_ plan: PlanPreview, text: String) -> Bool {
            guard let date = anchor(plan) else { return false }
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            let month = NewCourseText.fold(date.formatted(style.month(.wide)))
            // A month may be typed as it is printed, "okt." in Norwegian.
            var rest = words.filter {
                let word = $0.trimmingCharacters(in: .punctuationCharacters)
                return word.count < 3 || !month.hasPrefix(word)
            }
            guard rest.count < words.count else { return false }
            let days = rest.compactMap { Int($0.trimmingCharacters(in: .punctuationCharacters)) }.filter { (1...31).contains($0) }
            if let day = days.first {
                guard days.count == 1, day == calendar.component(.day, from: date) else { return false }
                rest.removeAll { Int($0.trimmingCharacters(in: .punctuationCharacters)) == day }
            }
            return NewCourseText.matches(text, words: rest)
        }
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
                if !NewCourseText.matches(own, words: words), !isDated(plan, text: own) {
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
                when: NewCoursePlanTime(
                    plan, isWholeDay: wholeDays.contains(plan.planId), now: now, calendar: calendar, locale: locale
                ),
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

        // A teacher who dates nothing still sorts the course into topics, and those are its order.
        let undatedGroups = datedPlans.isEmpty ? PlanTopics.groups(undatedPlans, topics: topics, now: now) : nil
        let undated = undatedGroups == nil ? undatedPlans.compactMap(entry) : []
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
                range: Self.range(entries.map(\.plan), now: now, calendar: calendar, locale: locale),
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
        for group in undatedGroups ?? [] {
            let entries = group.plans.compactMap(entry)
            guard !entries.isEmpty else { continue }
            sections.append(Section(id: group.id, topicKey: group.id, name: group.name, range: nil, entries: entries, isPast: false))
        }

        let holdersByFile = Self.indexFiles(undated: undated, sections: sections)
        var layout = NewCoursePlansLayout(
            pinned: pinned, undated: undated, sections: sections,
            now: nil, nextPlanID: nextID, landingPlanID: nil, isSearching: searching,
            holdersByFile: holdersByFile
        )
        guard !searching else { return layout }
        layout.now = Self.nowMark(sections, standing: standing)
        // With no sections there is nothing to land on; with no plan ahead, the course is read again from its last file.
        let firstEntryID = undated.first?.id ?? sections.first(where: { !$0.entries.isEmpty })?.entries.first?.id
        layout.landingPlanID = sections.isEmpty || PlanOrder.hasPlanAhead(plans, now: now)
            ? Self.landing(sections, nextID: nextID)
            : Self.finishedLanding(firstEntryID: firstEntryID, holdersByFile: holdersByFile, lastOpened: lastOpened)
        return layout
    }

    /// Maps each file id to the plans that list it, in `entriesInOrder` order (`undated` then `sections`).
    private static func indexFiles(undated: [NewCoursePlanEntry], sections: [Section]) -> [String: FileHolders] {
        var map: [String: FileHolders] = [:]
        func add(_ entries: [NewCoursePlanEntry]) {
            for entry in entries {
                for element in entry.elements {
                    let fileID = Resource(planElement: element, courseId: nil).id
                    if map[fileID] == nil {
                        map[fileID] = FileHolders(first: entry.id)
                    } else {
                        map[fileID]?.add(entry.id)
                    }
                }
            }
        }
        add(undated)
        for section in sections { add(section.entries) }
        return map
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

    /// Where a finished course opens. `lastOpened` lists file ids, newest first; a file no plan holds is passed over.
    private static func finishedLanding(
        firstEntryID: Int?, holdersByFile: [String: FileHolders], lastOpened: [String]
    ) -> Int? {
        for file in lastOpened {
            if let holder = holdersByFile[file]?.first { return holder }
        }
        return firstEntryID
    }

    /// The span of a topic's plans in the plans' own date style ("Oct 27–Nov 3"), with the year
    /// only on a date outside the current one ("Dec 29–Jan 5, 2027"), once when both share it
    /// ("Jan 12–Jan 26, 2027").
    private static func range(_ plans: [PlanPreview], now: Date, calendar: Calendar, locale: Locale) -> String? {
        let dates = plans.compactMap { $0.start ?? $0.stop }
        guard let first = dates.min(), let last = dates.max() else { return nil }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(.abbreviated)
        func namesYear(_ date: Date) -> Bool { NewCoursePlanTime.namesYear(date, now: now, calendar: calendar) }
        func text(_ date: Date, year: Bool) -> String { date.formatted(year ? style.year() : style) }
        let end = text(last, year: namesYear(last))
        guard !calendar.isDate(first, inSameDayAs: last) else { return end }
        let sameYear = calendar.isDate(first, equalTo: last, toGranularity: .year)
        return "\(text(first, year: !sameYear && namesYear(first)))–\(end)"
    }
}

/// Plans are told by the Mac's clock, as on Home and in Calendar (decision 0031). A whole day at the school is the
/// same date wherever the student is, so it becomes that date's whole day here: order, "past" and every label then
/// read one clock.
struct NewCoursePlanZones: Equatable {
    var mac = TimeZone.current
    /// The zone of the person's itslearning profile, once it is known.
    var school: TimeZone?

    func plan(_ plan: PlanPreview) -> PlanPreview {
        guard let school, let start = plan.start,
              // At either end: the two zones may part or meet during the day, as the clocks change.
              [start, plan.stop ?? start].contains(where: { school.secondsFromGMT(for: $0) != mac.secondsFromGMT(for: $0) }),
              Self.isWholeDay(plan, in: school) else { return plan }
        var there = Calendar(identifier: .gregorian), here = there
        there.timeZone = school
        here.timeZone = mac
        func moved(_ date: Date) -> Date {
            here.date(from: there.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)) ?? date
        }
        var plan = plan
        plan.start = plan.start.map(moved)
        plan.stop = plan.stop.map(moved)
        return plan
    }

    /// From midnight, or a few minutes after, to the end of a day.
    static func isWholeDay(_ plan: PlanPreview, in zone: TimeZone) -> Bool {
        guard let start = plan.start else { return false }
        var calendar = Calendar.current
        calendar.timeZone = zone
        guard let day = calendar.dateInterval(of: .day, for: start), start.timeIntervalSince(day.start) <= 5 * 60 else { return false }
        guard let stop = plan.stop else { return true }
        return stop <= start || stop >= day.end.addingTimeInterval(-6 * 60)
    }
}

/// When a plan takes place, as the Plans list writes it: the time before the date, no weekday and no
/// clock icon ("10:15 AM–12:00 PM · Oct 27"), in the user's locale and on the Mac's clock. A plan
/// that fills its whole day shows its date only, and a plan with no dates shows nothing.
struct NewCoursePlanTime: Equatable {
    var time: String?
    var date: String?

    /// `plan` is already on the Mac's clock (`NewCoursePlanZones.plan`), which is `calendar`'s.
    init(_ plan: PlanPreview, isWholeDay: Bool = false, now: Date, calendar: Calendar, locale: Locale) {
        guard let start = plan.start ?? plan.stop else { return }
        date = Self.day(start, month: .abbreviated, now: now, calendar: calendar, locale: locale)

        guard let stop = plan.stop, plan.start != nil, !isWholeDay else { return }
        let clock = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute()
        time = stop > start ? "\(start.formatted(clock))–\(stop.formatted(clock))" : start.formatted(clock)
    }

    /// The day a plan was or will be held, in Plans and on Home.
    static func day(
        _ date: Date, month: Date.FormatStyle.Symbol.Month, now: Date, calendar: Calendar, locale: Locale
    ) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(month)
        return date.formatted(namesYear(date, now: now, calendar: calendar) ? style.year() : style)
    }

    /// Outside this year, and far enough off that the day could be taken for this year's. In January an autumn course
    /// would otherwise name last year on every line.
    static func namesYear(_ date: Date, now: Date, calendar: Calendar) -> Bool {
        calendar.component(.year, from: date) != calendar.component(.year, from: now)
            && abs(date.timeIntervalSince(now)) > 183 * 24 * 3600
    }

    /// "10:15 AM–12:00 PM · Oct 27", or whichever part exists.
    var line: String { [time, date].compactMap { $0 }.joined(separator: " · ") }
}
