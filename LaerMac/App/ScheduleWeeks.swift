import Foundation
import LaerCore
import Observation

/// The weeks requested by Home and Calendar. Both read the same saved and refreshed events.
@MainActor
@Observable
final class ScheduleWeeks {
    enum Surface: Hashable {
        /// `homeLookAhead` is the other week Home's lecture card may need: the one after Home's when nothing is left in
        /// Home's week, or this week when the next plan is in a later one.
        /// `whatsDue` is the weeks of the student's own exam dates, which the calendar may not be showing.
        case home, homeBrowse, homeLookAhead, redesignedCalendar, whatsDue
    }

    struct Request: Equatable {
        let start: Date
        fileprivate let calendar: Calendar
        fileprivate let session: CollectionSession

        @MainActor init(weekContaining date: Date, model: AppModel, calendar: Calendar = .current) {
            start = ScheduleWeek.start(of: date, calendar: calendar)
            self.calendar = calendar
            session = CollectionSession(model)
        }
    }

    private struct Content {
        var events: [CalendarEvent]
        var lastSuccess: Date?
        var isIncomplete: Bool
    }

    private struct Entry {
        var content: Content?
        var phase: CollectionState.Phase = .idle
        /// Each screen's own load, so one screen leaving does not drop the other's result.
        var pending: [Surface: UUID] = [:]
        var retainedAfterPartial = false

        var hasCompleteContent: Bool {
            content?.lastSuccess != nil && content?.isIncomplete == false
        }
    }

    private struct DaysKey: Equatable {
        var week: Date
        var events: [CalendarEvent]
        var calendar: Calendar
    }

    private var entries: [Date: Entry] = [:]
    private var session: CollectionSession?
    @ObservationIgnored private var requestedWeeks: [Surface: Set<Date>] = [:]
    @ObservationIgnored private var daysMemo = Memo<DaysKey, [ScheduleDay]>()

    func reset() {
        session = nil
        entries = [:]
        requestedWeeks = [:]
        daysMemo = Memo()
    }

    func cachedEvents(for request: Request) -> [CalendarEvent]? {
        guard session == request.session else { return nil }
        return entries[request.start]?.content?.events
    }

    func week(_ request: Request, on surface: Surface, including selectedEvent: CalendarEvent? = nil) -> ScheduleWeek {
        let entry = session == request.session ? entries[request.start] : nil
        let content = entry?.content
        var events = content?.events ?? []
        if let selectedEvent, !events.contains(where: { $0.eventId == selectedEvent.eventId }) {
            events.append(selectedEvent)
        }
        let calendar = request.calendar
        let days = daysMemo.value(for: DaysKey(week: request.start, events: events, calendar: calendar)) {
            WeekSchedule.days(events: events, weekContaining: request.start, calendar: calendar)
        }
        var phase = entry?.phase ?? .idle
        // Home has no empty state of its own: until a week arrives it is loading.
        if surface == .home || surface == .homeBrowse || surface == .homeLookAhead {
            if content == nil, phase == .idle { phase = .loading }
        }
        let incomplete = content?.isIncomplete == true
            || (surface == .redesignedCalendar && entry?.retainedAfterPartial == true)
        return ScheduleWeek(
            start: request.start, days: days,
            state: CollectionState(
                phase: phase,
                lastSuccess: content?.lastSuccess, isIncomplete: incomplete
            ),
            hasResult: content != nil
        )
    }

    /// `others` are the weeks the screen shows beside this one. When two of its surfaces change places, each reads its
    /// new week by itself, and the first one would drop the week the other is about to need.
    func load(
        _ request: Request, on surface: Surface, beside others: [(request: Request?, surface: Surface)] = [], using model: AppModel
    ) async {
        guard prepare([request], on: surface, beside: others, using: model) else { return }
        await loadPrepared(request, on: surface, using: model)
    }

    /// Reads a week again if `surface` still shows it. After a wait the screen may have moved on, and asking for the old week
    /// with `load` would drop the new one.
    func reload(_ request: Request, on surface: Surface, using model: AppModel) async {
        guard session == request.session else { return }
        await loadPrepared(request, on: surface, using: model)
    }

    /// The month grid needs all its weeks together, including the days from neighboring months.
    func loadCalendar(_ requests: [Request], on surface: Surface = .redesignedCalendar, using model: AppModel) async {
        guard prepare(requests, on: surface, using: model) else { return }
        // The weeks are read together; each one still checks it is wanted before it shows.
        await withTaskGroup(of: Void.self) { group in
            for request in requests {
                group.addTask { await self.loadPrepared(request, on: surface, using: model) }
            }
        }
    }

    private func prepare(
        _ requests: [Request], on surface: Surface, beside others: [(request: Request?, surface: Surface)] = [], using model: AppModel
    ) -> Bool {
        guard let request = requests.first, request.session.isCurrent(model) else { return false }
        if session != request.session {
            reset()
            session = request.session
        }
        for case (let other?, let surface) in others { requestedWeeks[surface] = [other.start] }
        requestedWeeks[surface] = Set(requests.map(\.start))
        // A week neither screen is using can be restored from disk on the next visit.
        let inUse = Set(requestedWeeks.values.joined())
        entries = entries.filter { inUse.contains($0.key) }
        return true
    }

    private func loadPrepared(_ request: Request, on surface: Surface, using model: AppModel) async {
        guard request.session.isCurrent(model), requestedWeeks[surface]?.contains(request.start) == true else { return }
        let id = UUID()
        entries[request.start, default: Entry()].pending[surface] = id
        entries[request.start]?.phase = .loading
        defer {
            if var entry = entries[request.start], entry.pending[surface] == id {
                entry.pending[surface] = nil
                if entry.pending.isEmpty, entry.phase == .loading { entry.phase = .idle }
                entries[request.start] = entry
            }
        }
        func isCurrent() -> Bool {
            request.session.isCurrent(model) && requestedWeeks[surface]?.contains(request.start) == true
                && entries[request.start]?.pending[surface] == id
        }

        if entries[request.start]?.content == nil,
           let saved = await model.cachedWeekEvents(weekContaining: request.start, calendar: request.calendar) {
            guard isCurrent() else { return }
            entries[request.start]?.content = Content(
                events: saved.records, lastSuccess: saved.coverage == .complete ? saved.lastSuccess : nil,
                isIncomplete: saved.isIncomplete
            )
        }
        guard isCurrent() else { return }
        let result = await model.loadWeekEvents(weekContaining: request.start, calendar: request.calendar)
        guard isCurrent(), var entry = entries[request.start] else { return }
        switch result {
        case .loaded(let events, let isComplete):
            // A failure from the other screen's load no longer applies.
            if case .failed = entry.phase { entry.phase = .loading }
            // Keep a complete week over a partial read, matching every other screen.
            if !isComplete, entry.hasCompleteContent {
                entry.retainedAfterPartial = true
                entries[request.start] = entry
                return
            }
            // Keep the visible events when pagination stops before returning any.
            let visible = if !isComplete, events.isEmpty { entry.content?.events ?? [] } else { events }
            entry.retainedAfterPartial = false
            entry.content = Content(events: visible, lastSuccess: isComplete ? Date() : nil, isIncomplete: !isComplete)
        case .failed(let message):
            entry.phase = .failed(message)
        case .cancelled:
            return
        }
        entries[request.start] = entry
    }
}

struct ScheduleWeek {
    let start: Date
    let days: [ScheduleDay]
    let state: CollectionState
    let hasResult: Bool

    /// Home needs a timed block to show a weekend column. Calendar shows any scheduled event.
    func visibleDays(on surface: ScheduleWeeks.Surface, selectedDay: Date? = nil, calendar: Calendar = .current) -> [ScheduleDay] {
        if let selectedDay {
            let day = days.first { calendar.isDate($0.date, inSameDayAs: selectedDay) } ?? days.first
            return day.map { [$0] } ?? []
        }
        return days.filter { day in
            !calendar.isDateInWeekend(day.date) || day.blocks.contains { surface == .redesignedCalendar || !$0.isAllDay }
        }
    }

    static func start(of date: Date, calendar: Calendar = .current) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
    }

    static func today(now: Date, calendar: Calendar) -> (day: Date, week: Date) {
        let day = calendar.startOfDay(for: now)
        return (day, start(of: day, calendar: calendar))
    }

    static func upcomingBlocks(in days: [ScheduleDay], now: Date) -> [ScheduleBlock] {
        days.flatMap(\.blocks)
            .filter { !$0.isAllDay && $0.end > now }
            .sorted { $0.start < $1.start }
    }

    /// One chip per all-day event, spanning every visible day it covers; rows keep overlapping chips apart.
    struct AllDaySpan: Identifiable {
        var block: ScheduleBlock
        var first: Int
        var last: Int
        var row = 0
        var id: String { "\(block.event.eventId)-\(first)" }
    }

    static func allDaySpans(in days: [ScheduleDay]) -> [AllDaySpan] {
        var spans: [AllDaySpan] = []
        for (index, day) in days.enumerated() {
            for block in day.blocks.filter(\.isAllDay) {
                if let k = spans.firstIndex(where: { $0.block.event.eventId == block.event.eventId && $0.last == index - 1 }) {
                    spans[k].last = index
                } else {
                    spans.append(AllDaySpan(block: block, first: index, last: index))
                }
            }
        }
        // An exam takes the first row, since Month and Week have room for only the first ones.
        let exams = spans.indices.filter { OwnExamDay.isExam(spans[$0].block.event) }
        var rows: [[ClosedRange<Int>]] = []
        for k in exams + spans.indices.filter({ !exams.contains($0) }) {
            let days = spans[k].first...spans[k].last
            let row = rows.firstIndex { !$0.contains { $0.overlaps(days) } } ?? rows.count
            if row == rows.count { rows.append([days]) } else { rows[row].append(days) }
            spans[k].row = row
        }
        return spans
    }

    /// Lanes for overlapping events.
    static func lanes(_ blocks: [ScheduleBlock]) -> [String: (index: Int, count: Int)] {
        var result: [String: (Int, Int)] = [:]
        var cluster: [(ScheduleBlock, Int)] = []
        var laneEnds: [Date] = []
        var clusterEnd = Date.distantPast
        func flush() {
            for (block, lane) in cluster { result[block.id] = (lane, laneEnds.count) }
            cluster = []
            laneEnds = []
        }
        for block in blocks.sorted(by: { $0.start < $1.start }) {
            if block.start >= clusterEnd { flush() }
            let lane = laneEnds.firstIndex { $0 <= block.start } ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(block.end) } else { laneEnds[lane] = block.end }
            cluster.append((block, lane))
            clusterEnd = max(clusterEnd, block.end)
        }
        flush()
        return result
    }
}

/// The words and course used by an event block in either schedule.
struct ScheduledEventText {
    let courseId: Int?
    let heading: String
    let title: String?
    let room: String?

    init(event: CalendarEvent, courses: [Course]) {
        let eventTitle = event.title.map(Course.shortName).flatMap(\.nonEmpty)
        let location = event.displayLocation.flatMap(\.nonEmpty)
        let names = [eventTitle, location.map(Course.shortName)].compactMap { $0 }
        let course = if let id = event.courseId {
            courses.first { $0.courseId == id }
        } else {
            courses.first { names.contains($0.shortTitle) }
        }
        courseId = event.courseId ?? course?.courseId
        let heading = course?.shortTitle ?? eventTitle ?? String(localized: "Untitled event")
        self.heading = heading
        title = eventTitle == heading ? nil : eventTitle
        room = location.flatMap { Course.shortName($0).localizedCaseInsensitiveCompare(heading) == .orderedSame ? nil : $0 }
            ?? event.title.flatMap(Self.room(inTitle:))
    }

    /// Timetables imported into itslearning put the place in the event's title, after its kind:
    /// "Lecture - Northport A1A", "Team 2 - Exercises - Northport B31", while the event's location is
    /// the course. The last " - " part is the place when its last word is a room code, letters and
    /// digits together; anything else ("Lecture - Chapter 3") is left as title only. No words are read.
    static func room(inTitle title: String) -> String? {
        let parts = title.components(separatedBy: " - ")
        guard parts.count > 1, let place = parts.last?.trimmingCharacters(in: .whitespaces), !place.isEmpty,
              let code = place.split(separator: " ").last,
              code.contains(where: \.isLetter), code.contains(where: \.isNumber), code.count <= 8 else { return nil }
        return place
    }
}

enum CalendarWeekLoad {
    case loaded([CalendarEvent], isComplete: Bool)
    case failed(String)
    case cancelled
}

extension AppModel {
    /// Saved events for a week, for showing before the refresh returns.
    func cachedWeekEvents(weekContaining date: Date, calendar: Calendar = .current) async -> CollectionSnapshot<CalendarEvent>? {
        let session = CollectionSession(self)
        guard let collection = SnapshotCollection.weekEvents(containing: date, calendar: calendar) else { return nil }
        let cached = await session.store?.saved(collection)
        return session.isCurrent(self) ? cached : nil
    }

    func cachedEvents(weekContaining date: Date) async -> [CalendarEvent] {
        await cachedWeekEvents(weekContaining: date)?.records ?? []
    }

    /// A week's events for callers that can use the saved copy when refresh fails.
    func events(weekContaining date: Date) async -> [CalendarEvent] {
        let session = CollectionSession(self)
        switch await loadWeekEvents(weekContaining: date) {
        case .loaded(let items, _): return session.isCurrent(self) ? items : []
        case .failed:
            guard session.isCurrent(self) else { return [] }
            return await cachedEvents(weekContaining: date)
        case .cancelled: return []
        }
    }

    func loadWeekEvents(weekContaining date: Date, calendar: Calendar = .current) async -> CalendarWeekLoad {
        let session = CollectionSession(self), search = account?.search
        guard let reads = account?.reads else { return .cancelled }
        guard let collection = SnapshotCollection.weekEvents(containing: date, calendar: calendar) else {
            return .failed(String(localized: "The week couldn’t be loaded."))
        }
        do {
            // Only full weeks are stored. The live calendar can show partial results.
            let (result, saved) = try await reads.readAndCommit(collection, savePartial: false)
            guard session.isCurrent(self), !result.isComplete || saved != nil else { return .cancelled }
            await search?.indexEvents(result.items)
            guard session.isCurrent(self) else { return .cancelled }
            return .loaded(result.items, isComplete: result.isComplete)
        } catch is CancellationError {
            return .cancelled
        } catch RefreshError.staleGeneration {
            return .cancelled
        } catch {
            guard session.isCurrent(self) else { return .cancelled }
            return .failed(message(for: error))
        }
    }
}
