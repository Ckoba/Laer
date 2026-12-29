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
    let descriptionText: String
    /// The same with its line breaks taken out, as it stands folded. Kept: it is asked for at every step of a resize.
    let oneLineDescription: String
    var revealsDescription: Bool
    var when: NewCoursePlanTime
    /// A note that is only a web address, shown as a link row.
    var noteLink: URL?
    /// The plan's elements, in the order uploaded.
    var elements: [PlanPreview.Element]
    /// The same elements and readings as the list shows them: each reading with its files.
    var materials: NewCoursePlanMaterials
    /// The topic, written over the title where the list has no heading for it.
    var caption: String?
    /// What a search found in it.
    var marks: NewCourseSearchMarks?

    var id: Int { plan.planId }
    /// A topic named as the plan itself, one session each, would say the title twice.
    fileprivate func captioned(_ topic: String?) -> String? {
        topic.flatMap { oneLineTitle.localizedStandardContains($0) ? nil : $0 }
    }
    /// The title ends with the topic's own words, whatever their case, accents and the signs around them.
    fileprivate func ends(with topic: String) -> Bool {
        func words(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        }
        let title = words(oneLineTitle), topic = words(topic)
        guard !topic.isEmpty, title.hasSuffix(topic) else { return false }
        return title.dropLast(topic.count).last.map { !$0.isLetter && !$0.isNumber } ?? true
    }
    /// "Session 9:" and its subject on the line below are one title. Other lines stay as the teacher broke them.
    var displayTitle: String {
        guard !title.isEmpty else { return String(localized: "Untitled plan") }
        let lines = title.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.count == 2 && lines[0].hasSuffix(":") ? lines.joined(separator: " ") : title
    }
    var oneLineTitle: String { title.isEmpty ? displayTitle : title.replacingOccurrences(of: "\n", with: " ") }
    /// It says no more than what and when, and maybe that nothing is posted.
    var isBare: Bool { phase != .next && oneLineDescription.isEmpty && materials.isEmpty && noteLink == nil }
    /// "No materials posted." shows for a coming plan with nothing in it, unless it was cancelled: on a past one
    /// there is nothing to wait for, and until the plan's own columns are read nobody knows.
    var showsEmptyLine: Bool {
        elements.isEmpty && readings.isEmpty && noteLink == nil && !isCancelled && phase != .past && plan.columns != nil
    }
}

/// What the teacher put in a plan, as the Plans list shows it.
struct NewCoursePlanContents {
    let title: String
    /// The note as written.
    let raw: String
    /// A note that is only a web address.
    let noteLink: URL?
    /// The note, unless it is a link or only says the title again.
    let description: String
    let elements: [PlanPreview.Element]
    private let columns: [PlanPreview.Column]

    init(_ plan: PlanPreview) {
        title = NewCourseText.cleanTitle(plan.name)
        raw = plan.planDescription.map(PlainText.tidied) ?? ""
        noteLink = NewCourseReading.webAddress(raw)
        func plain(_ text: String) -> String { NewCourseText.fold(text).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        description = noteLink == nil && !plain(title).contains(plain(raw)) ? raw : ""
        elements = plan.elements ?? []
        columns = plan.columns ?? []
    }

    func readings(site: URL?) -> [NewCourseReading] { columns.flatMap { NewCourseReading.rows(in: $0, site: site) } }

    func materials(readings: [NewCourseReading]) -> NewCoursePlanMaterials {
        .make(readings: readings, files: elements.map { NewCourseText.oneLine($0.title) }, title: title, note: description)
    }

    /// How many things there are to read and open: a reading and the file that holds it are one, and a teacher's heading
    /// over the readings is none.
    func materialCount(site: URL?) -> Int {
        let materials = materials(readings: readings(site: site))
        return (noteLink == nil ? 0 : 1)
            + materials.readings.reduce(0) { $0 + ($1.isLabel ? 0 : max(1, $1.files.count)) }
            + materials.files.reduce(0) { $0 + 1 + $1.others.count }
    }
}

/// The Plans tab as data: undated plans, then dated plans in date order under their
/// topics, and where the list lands. Pure, so it is specified without a view.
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

    /// The pinned plans, in the list's order.
    var pinned: [NewCoursePlanEntry]
    var undated: [NewCoursePlanEntry]
    var sections: [Section]
    var nextPlanID: Int?
    /// The plan whose start sits whole under the head when the list opens: the one before the next
    /// plan, so the next plan is the first card below it. With no plan ahead, the one holding the file
    /// last opened here, else the first.
    var landingPlanID: Int?
    var isSearching: Bool
    private var holdersByFile: [String: FileHolders]

    var isEmpty: Bool { undated.isEmpty && sections.isEmpty }

    /// Every plan in reading order.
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
        // A plan that spans days and has begun (a term-long note, a project block) is not "next": the plans under it
        // carry on being taught.
        let standing = Set(plans.filter { Self.isStanding($0, now: now) }.map(\.planId))
        let nextID = PlanOrder.sections(plans.filter { !standing.contains($0.planId) }, now: now).next?.planId

        func anchor(_ plan: PlanPreview) -> Date? { plan.start ?? plan.stop }
        /// "oct" finds the month and "14 oct" that day; words beside them match the plan as ever. A number with no
        /// month is no date: "lecture 7" is not the 7th.
        func isDated(_ plan: PlanPreview, text: String) -> Bool {
            guard let date = anchor(plan) else { return false }
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            // The date as the list prints it, whatever its digits and order: "10月14日".
            let typed = NewCourseText.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
            if [style.weekday(.abbreviated).month(.abbreviated).day(), style.month(.wide).day(), style.month(.abbreviated).day()].contains(where: { NewCourseText.fold(date.formatted($0)) == typed }) { return true }
            let month = NewCourseText.fold(date.formatted(style.month(.wide)))
            // A month may be typed as it is printed, "okt." in Norwegian.
            var rest = words.filter {
                let word = $0.trimmingCharacters(in: .punctuationCharacters)
                return word.count < 3 || !month.hasPrefix(word)
            }
            guard rest.count < words.count else { return false }
            // "tue 27 oct": the day of the week goes with a date, and alone is no search for one.
            let weekday = NewCourseText.fold(date.formatted(style.weekday(.wide)))
            rest.removeAll { $0.count > 1 && weekday.hasPrefix($0.trimmingCharacters(in: .punctuationCharacters)) }
            let days = rest.compactMap { Int($0.trimmingCharacters(in: .punctuationCharacters)) }.filter { (1...31).contains($0) }
            if let day = days.first {
                guard days.count == 1, day == calendar.component(.day, from: date) else { return false }
                rest.removeAll { Int($0.trimmingCharacters(in: .punctuationCharacters)) == day }
            }
            return NewCourseText.matches(text, words: rest)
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
        let groups = PlanTopics.groups(datedPlans, topics: topics, now: now)
            ?? [PlanTopicGroup(id: "other", topicId: nil, name: nil, plans: datedPlans, isCurrent: true)]
        var groupOf: [Int: PlanTopicGroup] = [:]
        for group in groups + (undatedGroups ?? []) { for plan in group.plans { groupOf[plan.planId] = group } }

        /// The heading the plan stands under, whose name may come from the course or from another plan, and the plan's own.
        func topicNames(_ plan: PlanPreview) -> [String] {
            [groupOf[plan.planId]?.name ?? PlanTopics.displayName(of: plan, topics: topics), PlanTopics.name(of: plan)].compactMap { $0 }
        }
        func entry(_ plan: PlanPreview) -> NewCoursePlanEntry? {
            let contents = NewCoursePlanContents(plan)
            let (title, raw, link, description, elements) =
                (contents.title, contents.raw, contents.noteLink, contents.description, contents.elements)
            if searching {
                // A lecture that holds the words is shown whole: what stands around a match says whether it is the one.
                let lines = [title, raw] + topicNames(plan) + plan.columnsPlainText.components(separatedBy: .newlines) + elements.map { $0.title ?? "" }
                if !NewCourseText.matches(lines, words: words), !isDated(plan, text: lines.joined(separator: "\n")) { return nil }
            }
            let phase: NewCoursePlanEntry.Phase
            if let start = anchor(plan) {
                let end = plan.stop ?? start
                phase = plan.planId == nextID ? .next : (end < now ? .past : .future)
            } else {
                phase = .undated
            }
            let readings = contents.readings(site: site)
            let when = NewCoursePlanTime(
                plan, isWholeDay: wholeDays.contains(plan.planId), now: now, calendar: calendar, locale: locale
            )
            var materials = contents.materials(readings: readings)
            // One the teacher made and left without a name, a date or anything in it.
            if title.isEmpty, raw.isEmpty, phase == .undated, materials.isEmpty, plan.columns != nil { return nil }
            var marks: NewCourseSearchMarks?
            if searching {
                var lines = [title, description] + topicNames(plan) + readings.map(\.title) + elements.map { $0.title ?? "" }
                // A number alone was not looked for among the dates.
                if words.contains(where: { Int($0) == nil }) { lines.append(when.date ?? "") }
                marks = NewCourseSearchMarks(words: words, lines: lines)
                if let marks { materials.nameAuthors(found: marks) }
            }
            return NewCoursePlanEntry(
                plan: plan, phase: phase, title: title, isCancelled: NewCourseText.isCancelled(title),
                readings: readings,
                descriptionText: description, oneLineDescription: description.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                revealsDescription: marks?.places(in: description).isEmpty == false,
                when: when,
                noteLink: link, elements: elements,
                materials: materials, marks: marks
            )
        }

        var undated = undatedGroups == nil ? undatedPlans.compactMap(entry) : []
        // Under one heading, each run of a topic says which it is.
        var topicAbove: String?
        for index in undated.indices {
            let topic = PlanTopics.name(of: undated[index].plan)
            if topic != topicAbove { undated[index].caption = undated[index].captioned(topic) }
            topicAbove = topic
        }
        let pinned = (undatedPlans + datedPlans).filter { pinnedIDs.contains($0.planId) }.compactMap(entry)

        // Sections follow one another by date, whatever order the course lists its topics in. Topics can
        // overlap in time, so the dated plans are walked in date order and each unbroken run of one topic
        // is a section: a topic that comes back after another gets a second section with the same name.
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

        if !searching, Self.areCaptions(sections) {
            // A topic named as its one session says nothing twice. Where only some are, a missing line would make the
            // session look like part of the topic above, unless its title ends with the topic, which says it as well.
            let sayTitles = sections.filter { $0.entries[0].captioned($0.name) == nil }.count * 2 > sections.count
            for index in sections.indices {
                let name = sections[index].name
                sections[index].entries[0].caption = sayTitles ? sections[index].entries[0].captioned(name)
                    : name.flatMap { sections[index].entries[0].ends(with: $0) ? nil : $0 }
                sections[index].name = nil
            }
            // One heading stands over them all, so it folds them all.
            if !undated.isEmpty {
                let entries = sections.flatMap(\.entries)
                sections = [Section(
                    id: "other", topicKey: "other", name: nil,
                    range: Self.range(entries.map(\.plan), now: now, calendar: calendar, locale: locale),
                    entries: entries, isPast: entries.allSatisfy { $0.phase == .past }
                )]
            }
        }
        if !undated.isEmpty, let first = sections.first, first.name == nil {
            // Something has to say that the undated plans end here.
            // The span is its name and its range alike, which draws it as a quiet label and not as a topic.
            sections[0].name = first.range
        }

        let holdersByFile = Self.indexFiles(undated: undated, sections: sections)
        var layout = NewCoursePlansLayout(
            pinned: pinned, undated: undated, sections: sections,
            nextPlanID: nextID, landingPlanID: nil, isSearching: searching,
            holdersByFile: holdersByFile
        )
        guard !searching else { return layout }
        // With no sections there is only a file to go back to; with no plan ahead, the course is read again from its last file.
        // Practical notes with no date stand above the lectures, a scroll away as they are all term.
        let firstEntryID = sections.first(where: { !$0.entries.isEmpty })?.entries.first?.id ?? (sections.isEmpty ? nil : undated.first?.id)
        layout.landingPlanID = PlanOrder.hasPlanAhead(plans, now: now)
            ? Self.landing(sections, nextID: nextID)
            : Self.finishedLanding(firstEntryID: firstEntryID, holdersByFile: holdersByFile, lastOpened: lastOpened)
        return layout
    }

    /// A topic for nearly every plan, as one a week: headings would take more room than the plans and tell them apart no
    /// better, so each topic stands small over its first plan.
    private static func areCaptions(_ sections: [Section]) -> Bool {
        let named = sections.filter { $0.name != nil }
        // Every topic one session named after it: neither a heading nor a line of its own says anything new.
        if named.count > 1, named.count == sections.count,
           sections.allSatisfy({ $0.entries.count == 1 && $0.entries[0].captioned($0.name) == nil }) { return true }
        return named.count > 3 && Double(named.reduce(0) { $0 + $1.entries.count }) < 2.5 * Double(named.count)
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

/// When a plan takes place, as the Plans list writes it: the time before the date and no
/// clock icon ("10:15 AM–12:00 PM · Tue, Oct 27"), in the user's locale and on the Mac's clock. A plan
/// that fills its whole day shows its date only, and a plan with no dates shows nothing.
struct NewCoursePlanTime: Equatable {
    var time: String?
    /// The start alone, for where the whole time has no room.
    var start: String?
    var date: String?
    /// The date without its day of the week, for where that has no room.
    var day: String?

    /// `plan` is already on the Mac's clock (`NewCoursePlanZones.plan`), which is `calendar`'s.
    init(_ plan: PlanPreview, isWholeDay: Bool = false, now: Date, calendar: Calendar, locale: Locale) {
        guard let start = plan.start ?? plan.stop else { return }
        // A student plans by the day of the week. Of a course long past the year says more, and the two have no room together.
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        day = Self.day(start, month: .abbreviated, now: now, calendar: calendar, locale: locale)
        date = Self.namesYear(start, now: now, calendar: calendar)
            ? day
            : start.formatted(style.weekday(.abbreviated).day().month(.abbreviated))

        guard let stop = plan.stop, plan.start != nil, !isWholeDay else { return }
        let clock = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute()
        self.start = start.formatted(clock)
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

    /// "10:15 AM–12:00 PM · Tue, Oct 27", or whichever part exists.
    var line: String { [time, date].compactMap { $0 }.joined(separator: " · ") }
}

enum NewCourseRailMark: Equatable {
    /// One plan, or all those of a folded topic, by the first of them.
    case tick(planID: Int, folded: [Int] = [], isNext: Bool = false)
    /// Space between two topics.
    case gap
}

extension NewCoursePlansLayout {
    /// The plans the rail draws as ticks, in order, and where topics part.
    func railMarks(folded: Set<String> = []) -> [NewCourseRailMark] {
        var marks: [NewCourseRailMark] = []
        func add(_ entries: [NewCoursePlanEntry], isFolded: Bool) {
            guard let first = entries.first else { return }
            if !marks.isEmpty { marks.append(.gap) }
            if isFolded {
                marks.append(.tick(planID: first.id, folded: entries.map(\.id), isNext: entries.contains { $0.phase == .next }))
            } else {
                marks += entries.map { .tick(planID: $0.id, isNext: $0.phase == .next) }
            }
        }
        add(undated, isFolded: folded.contains(NewCourseCollapsedTopics.undatedKey))
        // Captions part the plans so little that a gap each would be all there is to see.
        if sections.allSatisfy({ $0.name == nil }) {
            add(sections.flatMap(\.entries), isFolded: false)
        } else {
            for section in sections { add(section.entries, isFolded: section.name != nil && folded.contains(section.foldKey)) }
        }
        return marks
    }
}
