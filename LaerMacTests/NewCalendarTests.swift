import AppKit
import Foundation
import LaerCore
import LaerFixtures
import Observation
import os
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct NewCalendarTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func coursesWithCollidingIDsHaveDistinctScheduleHuesAndMatchingBadges(scheme: ColorScheme) async throws {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        let date = try #require(ISO8601DateFormatter().date(from: "2030-03-12T12:00:00Z"))
        let courseIDs = [103, 107, 111, 115]
        let courses = (courseIDs + [105]).enumerated().map { index, id in
            #"{"CourseId":\#(id),"Title":"Course \#(index + 1)"}"#
        }
        let lectures = courseIDs.enumerated().map { index, id in
            #"{"EventId":\#(index + 1),"EventTitle":"Workshop","EventType":"Course","CourseId":\#(id),"FromDate":"2030-03-12T12:00:00Z","ToDate":"2030-03-12T13:00:00Z"}"#
        }
        let personalEvent = #"{"EventId":99,"EventTitle":"Appointment","EventType":"Personal","FromDate":"2030-03-12T14:00:00Z","ToDate":"2030-03-12T15:00:00Z"}"#
        let events = lectures + [personalEvent]
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "courses/v4": .json(FixtureResponses.page(courses.joined(separator: ","), count: courses.count))
            case "calendar/events/v1": .json(FixtureResponses.page(events.joined(separator: ","), count: events.count))
            default: nil
            }
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            model.starredIds = Set(courseIDs)
            let request = ScheduleWeeks.Request(weekContaining: date, model: model, calendar: calendar)
            await model.scheduleWeeks.load(request, on: .home, using: model)
            let blocks = model.scheduleWeeks.week(request, on: .home).days.flatMap(\.blocks)
            let tokens = model.newUITokens(scheme: scheme)
            let scheduleIDs = blocks.compactMap { ScheduledEventText(event: $0.event, courses: model.courses).courseId }
            #expect(scheduleIDs.sorted() == courseIDs)
            let hues = scheduleIDs.map { tokens.courseColors(for: $0).hue }
            #expect(Set(hues).count == courseIDs.count)

            let personalBlock = try #require(blocks.first { $0.event.eventId == 99 })
            #expect(ScheduledEventText(event: personalBlock.event, courses: model.courses).courseId == nil)
            #expect(NewCalendarEventPresentation(personalBlock, model: model).course.courseId == nil)

            for block in blocks where block.event.eventId != 99 {
                let home = ScheduledEventText(event: block.event, courses: model.courses)
                let calendar = NewCalendarEventPresentation(block, model: model)
                let courseID = try #require(home.courseId)
                let sidebarCourse = try #require(model.activeCourses.first { $0.id == calendar.course.courseId })
                #expect(tokens.sidebarCourseBadgeFill(for: sidebarCourse.id) == tokens.courseColors(for: courseID).tint)
            }
        }
    }

    @Test(arguments: [
        ("Lecture - Northport A1A", "Northport A1A"),
        ("Team 2 - Exercises - Northport B31", "Northport B31"),
        ("Forelæsning - D14", "D14"),
        ("Lecture - Chapter 3", nil),
        ("Team discussion", nil),
        ("Exam - 2027", nil),
    ] as [(String, String?)])
    func roomComesFromATimetableTitleWhenTheLocationIsTheCourse(title: String, room: String?) {
        #expect(ScheduledEventText.room(inTitle: title) == room)
    }

    @Test(arguments: ["en_US", "en_GB"])
    func weekHeadersIncludeEveryDayInCalendarOrder(localeID: String) async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: localeID)
        calendar.timeZone = .gmt
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9)))
        let locale = Locale(identifier: localeID)
        let expected = WeekSchedule.days(events: [], weekContaining: date, calendar: calendar).map {
            $0.date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .weekday(.wide).month().day())
        }
        try await withTestModel { model in
            let view = NewCalendarView(position: .constant(.init(date: date, selection: .none)), fixedNow: date)
                .environment(\.calendar, calendar)
                .environment(\.locale, locale)
            try await withView(view, model: model) { host in
                let labels = AccessibilityTree.elements(in: host)
                    .filter { $0.accessibilityRole?() == .button }
                    .compactMap { AccessibilityTree.label(of: $0) }
                #expect(labels.filter { expected.contains($0) } == expected, "Calendar button labels: \(labels)")
            }
        }
    }

    @Test(arguments: [true, false])
    func inspectorTitleOpensPlanOrCalendarEvent(hasPlan: Bool) async throws {
        let start = try #require(ISO8601DateFormatter().date(from: "2026-12-09T12:00:00Z"))
        let end = start.addingTimeInterval(3600)
        let event = CalendarEvent(eventId: 42, title: "Field trip", fromDate: start, toDate: end, courseId: 11)
        let block = try #require(WeekSchedule.days(events: [event], weekContaining: start, calendar: .current)
            .flatMap(\.blocks).first)
        let plan = FixturePlans.plan(id: 7, title: "Tidal pools", start: start, stop: end, courseId: 11)
        let transport = specTransport { request in
            if request.routeTemplate == "course/{id}/plans/{planId}/v2" {
                return .json(#"{"fields":[{"headingText":"Readings","text":"Tidal handbook, chapter four","isPlainText":true,"type":0}]}"#)
            }
            guard request.routeTemplate == "course/{id}/plans/all/v1" else { return nil }
            return .json(FixtureResponses.plansPage(hasPlan ? [plan] : []))
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            await model.loadPlans(courseId: 11)
            model.navigation.show(.calendar)
            let view = NewCalendarInspector(event: block, task: nil, now: start, findTask: { _ in })
            try await withView(view, model: model) { host in
                if hasPlan {
                    #expect(AccessibilityTree.texts(in: host).contains { $0.contains("Tidal handbook") })
                }
                let buttons = AccessibilityTree.elements(in: host).filter {
                    $0.accessibilityRole?() == .button
                }
                #expect(!buttons.contains { AccessibilityTree.label(of: $0) == "Open plan" })
                let label = hasPlan ? "Open plan: Tidal pools" : "Open event: Field trip"
                let link = try #require(buttons.first { AccessibilityTree.label(of: $0) == label })
                #expect(link.accessibilityPerformPress?() == true)
            }
            if hasPlan {
                #expect(model.selection == .course(11))
                #expect(model.navigation.openedPlanId(in: 11) == 7)
                model.navigation.goBack()
                #expect(model.selection == .calendar)
            } else {
                #expect(model.selection == .calendar)
                #expect(model.navigation.selectedCalendarEvent == event)
            }
        }
    }

    /// Monday with the next lecture on Tuesday: Calendar marks it by itself, which says nothing about the day wanted.
    @Test func dayOpensTodayUntilTheStudentPicksSomething() async throws {
        let fixture = CalendarDetailsFixture.self
        let now = fixture.start.addingTimeInterval(-24 * 3600)
        try await withTestModel(transport: fixture.transport()) { model in
            await model.refreshCourses()
            var position = NewCalendarPosition(mode: .week)
            let requests = position.weeks(now: now, calendar: fixture.calendar).map {
                ScheduleWeeks.Request(weekContaining: $0, model: model, calendar: fixture.calendar)
            }
            await model.scheduleWeeks.loadCalendar(requests, using: model)
            @MainActor func day(after selection: NewCalendarPosition.Selection) async throws -> Date {
                position = NewCalendarPosition(mode: .week, selection: selection)
                let view = NewCalendarView(position: Binding(get: { position }, set: { position = $0 }), fixedNow: now)
                    .environment(\.calendar, fixture.calendar).environment(\.locale, fixture.locale)
                try await withView(view, model: model) { host in
                    let button = try #require(AccessibilityTree.first(in: host) {
                        $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0) == "Day"
                    })
                    #expect(button.accessibilityPerformPress?() == true)
                    await Task { @MainActor in }.value
                }
                return fixture.calendar.startOfDay(for: position.anchor(now: now))
            }
            let unpicked = try await day(after: .nextLecture)
            #expect(unpicked == fixture.calendar.startOfDay(for: now))
            let picked = try await day(after: .event(7))
            #expect(picked == fixture.calendar.startOfDay(for: fixture.start))
        }
    }

    /// The word Today shows only away from today, whatever is selected (docs/ui-redesign.md).
    @Test(arguments: [NewCalendarMode.day, .week, .month], [true, false])
    func theWordTodayShowsOnlyAwayFromToday(mode: NewCalendarMode, away: Bool) async throws {
        let fixture = CalendarDetailsFixture.self
        try await withTestModel(transport: fixture.transport()) { model in
            await model.refreshCourses()
            for selection in [NewCalendarPosition.Selection.nextLecture, .event(7), .none] {
                let date = away ? fixture.start.addingTimeInterval(40 * 24 * 3600) : nil
                let view = NewCalendarView(position: .constant(.init(mode: mode, date: date, selection: selection)), fixedNow: fixture.start)
                    .environment(\.calendar, fixture.calendar).environment(\.locale, fixture.locale)
                try await withView(view, model: model) { host in
                    @MainActor func button(_ label: String) -> Bool {
                        host.layoutSubtreeIfNeeded()
                        // Month's own name covers the labels of its buttons, so their help is read too.
                        return AccessibilityTree.first(in: host) {
                            [AccessibilityTree.label(of: $0), $0.accessibilityHelp?()].contains { $0?.hasPrefix(label) == true }
                        } != nil
                    }
                    for _ in 0..<60 where !(button("Next \(mode)") && button("Today (") == away) { try await Task.sleep(for: .milliseconds(20)) }
                    let today = button("Today (")
                    #expect(today == away, "\(mode) with \(selection)")
                }
            }
        }
    }

    /// The exam dates a student sets on Home stand in every view and in What's due, follow each change at once, and give
    /// way to itslearning's own exam for the course on that day.
    @Test(arguments: [NewCalendarMode.day, .week, .month], [true, false])
    func anExamDateSetOnHomeStandsInCalendar(mode: NewCalendarMode, siteHasIt: Bool) async throws {
        let fixture = CalendarDetailsFixture.self
        let calendar = fixture.calendar
        let now = fixture.start, day = calendar.startOfDay(for: now).addingTimeInterval(24 * 3600)
        let site = #"{"EventId":70,"EventTitle":"Written exam","EventType":"Exam","CourseId":12,"FromDate":"\#(day.addingTimeInterval(9 * 3600).ISO8601Format())","ToDate":"\#(day.addingTimeInterval(12 * 3600).ISO8601Format())"}"#
        let base = fixture.transport()
        let transport = RecordingTransport(fallback: base) { request in
            guard siteHasIt, request.routeTemplate == "calendar/events/v1" else { return nil }
            return .json(FixtureResponses.page(site, count: 1))
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            var position = NewCalendarPosition(mode: mode, date: day, selection: .none)
            let requests = position.weeks(now: now, calendar: calendar)
                .map { ScheduleWeeks.Request(weekContaining: $0, model: model, calendar: calendar) }
            await model.scheduleWeeks.loadCalendar(requests, using: model)
            let view = NewCalendarView(position: Binding(get: { position }, set: { position = $0 }), fixedNow: now)
                .environment(\.calendar, calendar).environment(\.locale, fixture.locale)
            try await withView(view, model: model) { host in
                @MainActor func shown(_ text: String) -> Int {
                    host.layoutSubtreeIfNeeded()
                    return AccessibilityTree.elements(in: host).count {
                        $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0)?.contains(text) == true
                    }
                }
                #expect(shown("Marine Ecology exam") == 0)
                model.setExamDay(day, courseId: 12, calendar: calendar)
                if siteHasIt {
                    try await waitUntil { shown("exam") > 0 }
                    try await Task.sleep(for: .milliseconds(100))
                    #expect(shown("Marine Ecology exam") == 0, "the exam stands twice")
                    let due = NewCalendarInspector(event: nil, task: nil, now: now, findTask: { _ in })
                        .environment(\.calendar, calendar).environment(\.locale, fixture.locale)
                    try await withView(due, model: model) { list in
                        let texts = AccessibilityTree.texts(in: list)
                        #expect(!texts.isEmpty && !texts.contains { $0.contains("Marine Ecology exam") }, "\(texts)")
                    }
                } else {
                    try await waitUntil { shown("Marine Ecology exam, Added by you") == 1 }
                }
                model.setExamDay(day.addingTimeInterval(60 * 24 * 3600), courseId: 12, calendar: calendar)
                try await waitUntil { shown("Marine Ecology exam") == 0 }
                model.setExamDay(day, courseId: 12, calendar: calendar)
                model.setExamDay(nil, courseId: 12, calendar: calendar)
                try await waitUntil { shown("Marine Ecology exam") == 0 }
            }
        }
    }

    @Test(arguments: [(-1, false), (0, true), (13, true), (15, false)])
    func anExamWithinTwoWeeksIsInWhatsDue(days: Int, shows: Bool) async throws {
        let fixture = CalendarDetailsFixture.self
        try await withTestModel(transport: fixture.transport()) { model in
            await model.refreshCourses()
            await model.loadTasks()
            model.setExamDay(fixture.calendar.date(byAdding: .day, value: days, to: fixture.start), courseId: 12, calendar: fixture.calendar)
            var found: OwnExamDay?
            let view = NewCalendarInspector(event: nil, task: nil, now: fixture.start, findTask: { _ in }, findExam: { found = $0 })
                .environment(\.calendar, fixture.calendar).environment(\.locale, fixture.locale)
            try await withView(view, model: model) { host in
                let row = AccessibilityTree.first(in: host) {
                    $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0)?.contains("Marine Ecology exam") == true
                }
                #expect((row != nil) == shows, "\(AccessibilityTree.texts(in: host))")
                #expect(!AccessibilityTree.texts(in: host).contains { $0.contains("Overdue") && $0.contains("exam") })
                if shows {
                    #expect(row?.accessibilityPerformPress?() == true)
                    #expect(found?.courseId == 12)
                }
            }
        }
    }

    /// Today, and the view switch on the current period, mean now: a calendar left open follows the date.
    @Test(arguments: ["Today", "Month"])
    func theCurrentPeriodFollowsTheDate(control: String) async throws {
        let fixture = CalendarDetailsFixture.self
        let now = fixture.start
        try await withTestModel(transport: fixture.transport()) { model in
            await model.refreshCourses()
            // Today is offered away from it.
            var position = NewCalendarPosition(mode: .week, date: control == "Today" ? now.addingTimeInterval(14 * 24 * 3600) : nil)
            let view = NewCalendarView(position: Binding(get: { position }, set: { position = $0 }), fixedNow: now)
                .environment(\.calendar, fixture.calendar).environment(\.locale, fixture.locale)
            try await withView(view, model: model) { host in
                let button = try #require(AccessibilityTree.first(in: host) {
                    $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0)?.hasPrefix(control) == true
                }, "\(AccessibilityTree.texts(in: host))")
                #expect(button.accessibilityPerformPress?() == true)
                await Task { @MainActor in }.value
            }
            #expect(fixture.calendar.isDate(position.anchor(now: now), inSameDayAs: now))
            let later = now.addingTimeInterval(40 * 24 * 3600)
            #expect(fixture.calendar.isDate(position.anchor(now: later), inSameDayAs: later))
        }
    }

    /// The events are read, the deadlines are not: a grid that looks free would be a lie. Coming back to Laer reads
    /// again what is old or was never read.
    @Test func calendarSaysWhenDeadlinesAreMissingAndReadsAgainOnReturn() async throws {
        let fixture = CalendarDetailsFixture.self
        let weekFails = OSAllocatedUnfairLock(initialState: true)
        let base = fixture.transport()
        let transport = RecordingTransport(fallback: base) { request in
            switch request.routeTemplate {
            case "tasks/v1": .json("{}", status: 500)
            case "calendar/events/v1": weekFails.withLock { $0 } ? .json("{}", status: 500) : nil
            default: nil
            }
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            await model.refreshTasks()
            let view = NewCalendarView(position: .constant(NewCalendarPosition(mode: .week)), fixedNow: fixture.start)
                .environment(\.calendar, fixture.calendar).environment(\.locale, fixture.locale)
            let request = ScheduleWeeks.Request(weekContaining: fixture.start, model: model, calendar: fixture.calendar)
            @MainActor func week() -> ScheduleWeek { model.scheduleWeeks.week(request, on: .redesignedCalendar) }
            try await withView(view, model: model) { host in
                try await waitUntil { if case .failed = week().state.phase { true } else { false } }
                weekFails.withLock { $0 = false }
                await model.refreshIfStale()
                try await waitUntil { week().state.lastSuccess != nil }
                try await waitUntil {
                    host.layoutSubtreeIfNeeded()
                    return AccessibilityTree.texts(in: host).contains("Deadlines couldn’t be loaded.")
                }
            }
        }
    }

    @Test(arguments: [NewCalendarMode.day, .week, .month])
    func pressingALectureWithAMatchingPlanKeepsCalendarOpen(mode: NewCalendarMode) async throws {
        let fixture = CalendarDetailsFixture.self
        let date = fixture.start
        let calendar = fixture.calendar
        try await withTestModel(transport: fixture.transport()) { model in
            await model.refreshCourses()
            await model.loadPlans(courseId: fixture.courseID)
            let block = try #require(fixture.block(room: "Lab 204"))
            #expect(model.plan(for: block.event, courseId: fixture.courseID)?.planId == fixture.planID)
            model.navigation.show(.calendar)
            var position = NewCalendarPosition(mode: mode, date: date, selection: .none)
            let requests = position.weeks(now: date, calendar: calendar).map {
                ScheduleWeeks.Request(weekContaining: $0, model: model, calendar: calendar)
            }
            await model.scheduleWeeks.loadCalendar(requests, using: model)

            let view = NewCalendarView(position: Binding(get: { position }, set: { position = $0 }),
                                       fixedNow: date)
                .environment(\.calendar, calendar)
                .environment(\.locale, fixture.locale)
            try await withView(view, model: model) { host in
                let button = try #require(AccessibilityTree.first(in: host) {
                    $0.accessibilityRole?() == .button
                        && AccessibilityTree.label(of: $0)?.contains("Marine Ecology") == true
                })
                #expect(button.accessibilityPerformPress?() == true)
                // Let any action enqueued by the button run on the main actor.
                await Task { @MainActor in }.value
                #expect(position.selection == .event(block.event.id))
                #expect(model.selection == .calendar)
            }
        }
    }

    @Test func escapeClosesOpenDetailsBeforeClearingTheSelection() {
        var position = NewCalendarPosition(mode: .week, date: nil, selection: .event(7))
        position.details = .event("7")
        position.escape()
        #expect(position.details == nil)
        #expect(position.selection == .event(7))
        position.escape()
        #expect(position.selection == .none)
    }

    @Test func closingOneChipsDetailsNeverClosesAnothers() {
        var open: NewCalendarDetails? = .task(1)
        let binding = Binding(get: { open }, set: { open = $0 })
        binding.isPresented(.event("7")).wrappedValue = false
        #expect(open == .task(1))
        binding.isPresented(.event("7")).wrappedValue = true
        binding.isPresented(.task(1)).wrappedValue = false
        #expect(open == .event("7"))
    }

    /// An overdue deadline says so in its spoken label and tooltip at any width (the visible words in Day are
    /// checked in the calendar snapshots), never by the red time alone (UI council, 16 Dec 2026); a finished one never does.
    @Test(arguments: [(260.0, true), (40.0, true), (260.0, false)])
    func overdueDeadlineChipSaysOverdueInWordsAndInItsLabel(width: Double, overdue: Bool) async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        let locale = Locale(identifier: "en_GB")
        let now = try Date("2026-12-15T12:00:00Z", strategy: .iso8601)
        let due = try Date("2026-12-15T09:00:00Z", strategy: .iso8601)
        let status = overdue ? "Not submitted" : "Submitted"
        let json = #"{"TaskId":1,"Title":"Vocabulary quiz","LocationId":12,"Deadline":"\#(due.ISO8601Format())","Status":"\#(status)"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let task = try decoder.decode(StudyTask.self, from: Data(json.utf8))
        let actions = NewCalendarGridActions(
            details: .constant(nil), openDay: { _ in }, openWeek: { _ in }, selectEvent: { _ in }, selectTask: { _ in }, openTask: { _ in },
            clear: {}, eventDetails: { _ in AnyView(EmptyView()) },
            taskDetails: { _ in AnyView(EmptyView()) })
        try await withTestModel { model in
            let view = NewCalendarChip(item: .task(task), isSelected: false, actions: actions, now: now)
                .environment(\.calendar, calendar).environment(\.locale, locale)
                .frame(width: width)
            try await withView(view, model: model) { host in
                let button = try #require(AccessibilityTree.first(in: host) { $0.accessibilityRole?() == .button })
                let label = try #require(AccessibilityTree.label(of: button))
                #expect(label.contains("Overdue") == overdue)
            }
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }

    private func withView(
        _ view: some View, model: AppModel, width: Double = 1180, body: (NSView) async throws -> Void
    ) async throws {
        let size = CGSize(width: width, height: 860)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .environment(model).environment(model.navigation))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        try await body(host)
        #expect(!window.isVisible)
    }

    /// Calendar's Day and Week start their hours at the period's first timed item and end an hour after its last
    /// (owner, 16 Dec 2026); Home's range is not this one. The rest of the day scrolls.
    @Test(arguments: [
        ([("08:00", "15:00")], 8...16),
        ([("08:30", "10:00")], 8...11),
        ([("06:15", "07:00"), ("13:00", "14:30")], 6...16),
        ([("21:00", "23:30")], 21...24),
        ([("10:00", "11:00"), ("09:00", "09:45")], 9...12),
        ([], 8...18),
    ] as [([(String, String)], ClosedRange<Int>)])
    func calendarHoursRunFromTheFirstItemToAnHourAfterTheLast(items: [(String, String)], expected: ClosedRange<Int>) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        let day = try Date("2026-12-09T12:00:00Z", strategy: .iso8601)
        let start = calendar.startOfDay(for: day)
        func at(_ clock: String) throws -> Date {
            let parts = clock.split(separator: ":").compactMap { Int($0) }
            return try #require(calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: start))
        }
        let events = try items.enumerated().map { index, item in
            CalendarEvent(eventId: index + 1, fromDate: try at(item.0), toDate: try at(item.1), courseId: 11)
        }
        let days = WeekSchedule.days(events: events, weekContaining: day, calendar: calendar)
        #expect(NewHomeScheduleLayout.calendarHours(days: days, calendar: calendar) == expected)
    }

    /// The hours grow taller to fill the window, never below the floor nor so tall that a short day's block turns
    /// into a poster; the margins above and below the hours are not part of the plot.
    @Test(arguments: [
        // Fills: (600 - 18) / 8.
        (600.0, 8, 72.75),
        // A short window keeps the floor and scrolls.
        (300.0, 8, NewHomeScheduleLayout.weekHourHeight),
        // A short day is spread over at least six hours, and never past the cap.
        (900.0, 3, NewHomeScheduleLayout.calendarMaxHourHeight),
        (400.0, 2, (400.0 - 18) / 6),
    ] as [(Double, Int, Double)])
    func calendarHourHeightFillsTheWindow(viewport: Double, hours: Int, expected: Double) {
        let height = NewHomeScheduleLayout.calendarHourHeight(viewport: viewport, hours: hours)
        #expect(abs(Double(height) - expected) < 0.001)
        #expect(height >= NewHomeScheduleLayout.hourHeight)
    }

    /// The grid opens with its first hour on the top edge, where scrolling rests a fraction of a point off it: that
    /// hour keeps its label, and one that is really cut goes.
    @Test(arguments: [(0.0, true), (0.3, true), (4.0, false)])
    func theFirstHourKeepsItsLabelWhereTheGridOpens(scrolledPast: Double, shows: Bool) {
        let top = 8 * 67.3
        let visible = CGFloat(top + scrolledPast)...CGFloat(top + 600)
        #expect(NewHomeScheduleLayout.showsHourLabel(center: top + NewHomeScheduleLayout.gridMargin, visible: visible) == shows)
    }

    /// A block's words stay whole, a step smaller when that is enough; a longer one is cut at its end, never broken.
    @Test(arguments: [
        ("Political Economy", "Political Economy", NewUITokens.TextSize.caption),
        ("Environmental History", "Environmental History", .micro),
        ("Samfundsvidenskab A", "Samfundsvide… A", .micro),
    ])
    func aBlocksWordsNeverBreakInTheMiddle(text: String, shown: String, size: NewUITokens.TextSize) {
        let fit = NewCalendarBlockText.fit(text, width: 72, sizes: [.caption, .micro]) { word, size in
            CGFloat(word.count) * size.rawValue / 2
        }
        #expect(fit.text == shown && fit.size == size)
    }

    @Test(arguments: [("2026-12-10T12:00:00Z", "Dec", "December", "Thu, Dec 10"),
                      ("2027-01-10T12:00:00Z", "Jan 2027", "January 2027", "Sun, Jan 10, 2027"),
                      ("2025-11-10T12:00:00Z", "Nov 2025", "November 2025", "Mon, Nov 10, 2025")])
    func monthTitleNamesTheYearOnlyOutsideThisOne(anchor: String, expected: String, heading: String, day: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        let style = Date.FormatStyle(locale: Locale(identifier: "en_US"), calendar: calendar, timeZone: calendar.timeZone)
        let date = try Date(anchor, strategy: .iso8601)
        let now = try Date("2026-12-10T09:00:00Z", strategy: .iso8601)
        #expect(NewCalendarMonth.title(date, now: now, style: style, calendar: calendar) == expected)
        // The heading over the grid names the month in full under the same rule.
        #expect(NewCalendarMonth.heading(date, now: now, style: style, calendar: calendar) == heading)
        // An event's day in the inspector follows the same rule.
        #expect(NewCalendarMonth.day(date, now: now, style: style, calendar: calendar) == day)
    }

    /// One chip form for the whole month: names (cut where needed) only where every lecture keeps a readable
    /// start beside its time, else initials for every chip, never a name beside initials.
    @Test func monthChipsShareOneFormAtAWidth() {
        let lectures = [("Mathematics A", "08.00"), ("Physical Education", "12.00"), ("Chemistry", "09.45")]
        let measure: (String) -> CGFloat = { CGFloat($0.count) * 6 }
        // Widest: "Physical…" (9) + "12.00" (5) at 6 pt a letter, plus 23 pt of chrome.
        #expect(NewCalendarChipForm.choose(lectures, cellWidth: 23 + 6 * 14, measure: measure) == .name)
        #expect(NewCalendarChipForm.choose(lectures, cellWidth: 23 + 6 * 14 - 1, measure: measure) == .initials)
        #expect(NewCalendarChipForm.choose([], cellWidth: 42, measure: measure) == .name)
    }

    /// Week and Day titles name the year of any month outside this one, on either side of a year boundary
    /// and in a 24-hour locale's Day view (Gemini review, 10 Dec 2026).
    @Test(arguments: [
        ("en_US", ["2026-12-28", "2027-01-03"], false, "Dec – Jan 2027"),
        ("en_US", ["2025-12-29", "2026-01-04"], false, "Dec 2025 – Jan"),
        // Both months in one other year name it once.
        ("en_US", ["2027-03-29", "2027-04-04"], false, "Mar – Apr 2027"),
        ("en_US", ["2026-12-07", "2026-12-13"], false, "Dec"),
        ("nb_NO", ["2027-01-12"], true, "2027"),
        ("nb_NO", ["2026-12-10"], true, nil),
    ])
    func scheduleTitleNamesTheYearOutsideThisOne(locale: String, days: [String], byMajority: Bool, expected: String?) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        let style = Date.FormatStyle(locale: Locale(identifier: locale), calendar: calendar, timeZone: calendar.timeZone)
        let now = try Date("2026-12-10T09:00:00Z", strategy: .iso8601)
        let dates = try days.map { try Date("\($0)T12:00:00Z", strategy: .iso8601) }
        let titles = NewCalendarMonth.scheduleTitles(days: dates, byMajority: byMajority, now: now, style: style, calendar: calendar)
        if let expected, locale == "en_US" {
            #expect(titles.range == expected)
        } else if let expected {
            #expect(titles.range.contains(expected))
        } else {
            #expect(titles.range == titles.first)
        }
    }

    /// Day and Week headings use Month's wide names first, each locale's own, with a year only outside this one.
    @Test(arguments: [
        ("en_US", "2026-12-15", "Tuesday, December 15", "Tue, Dec 15"),
        ("en_US", "2027-01-05", "Tuesday, January 5, 2027", "Tue, Jan 5, 2027"),
        ("nb_NO", "2026-12-15", "tirsdag 15. desember", "tir. 15. des."),
    ])
    func dayHeadingNamesTheDateInFullThenShorter(locale: String, day: String, full: String, short: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        let style = Date.FormatStyle(locale: Locale(identifier: locale), calendar: calendar, timeZone: calendar.timeZone)
        let now = try Date("2026-12-10T09:00:00Z", strategy: .iso8601)
        let date = try Date("\(day)T12:00:00Z", strategy: .iso8601)
        let headings = NewCalendarMonth.dayHeadings(date, now: now, style: style, calendar: calendar)
        #expect(headings.count == 3)
        #expect(headings[0] == full)
        #expect(headings[1] == short)
    }

    @Test(arguments: [
        ("en_US", ["2026-12-07", "2026-12-13"], ["December", "Dec"]),
        ("en_US", ["2026-12-28", "2027-01-03"], ["December – January 2027", "Dec – Jan 2027"]),
        ("en_US", ["2025-12-29", "2026-01-04"], ["December 2025 – January", "Dec 2025 – Jan"]),
        ("nb_NO", ["2026-12-07", "2026-12-13"], ["desember", "des"]),
    ])
    func weekHeadingNamesItsMonthsInFullThenShorter(locale: String, days: [String], expected: [String]) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        let style = Date.FormatStyle(locale: Locale(identifier: locale), calendar: calendar, timeZone: calendar.timeZone)
        let now = try Date("2026-12-10T09:00:00Z", strategy: .iso8601)
        let dates = try days.map { try Date("\($0)T12:00:00Z", strategy: .iso8601) }
        #expect(NewCalendarMonth.weekHeadings(days: dates, now: now, style: style, calendar: calendar) == expected)
    }

    @Test func monthRetainsEveryWeekAndItsCachedEventsWhenRefreshFails() async throws {
        let calendar = Calendar.current
        let now = Date()
        let next = try #require(calendar.date(byAdding: .weekOfYear, value: 1, to: now))
        let eventDay = try #require(calendar.date(byAdding: .day, value: 2, to: ScheduleWeek.start(of: now)))
        let start = eventDay.addingTimeInterval(10 * 3600)
        let end = start.addingTimeInterval(3600)
        let stamps = ISO8601DateFormatter()
        let events = """
            {"EventId": 951, "EventTitle": "Workshop", "FromDate": "\(stamps.string(from: start))",
             "ToDate": "\(stamps.string(from: end))"}
            """
        let fails = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "calendar/events/v1" else { return nil }
            return .json(FixtureResponses.page(events, count: 1), status: fails.withLock { $0 } ? 403 : 200)
        }
        try await withTestModel(transport: transport) { model in
            let requests = [now, next].map { ScheduleWeeks.Request(weekContaining: $0, model: model) }
            @MainActor func load() async {
                await model.scheduleWeeks.loadCalendar(requests, using: model)
            }
            @MainActor func week(_ index: Int) -> ScheduleWeek {
                model.scheduleWeeks.week(requests[index], on: .redesignedCalendar)
            }

            await load()
            #expect(week(0).days.flatMap(\.blocks).map(\.event.id) == [951])
            #expect(week(1).hasResult)
            #expect(week(1).days.flatMap(\.blocks).isEmpty)
            fails.withLock { $0 = true }

            await load()
            #expect(week(0).days.flatMap(\.blocks).map(\.event.id) == [951])
            #expect(week(1).hasResult)
            guard case .failed = week(0).state.phase, case .failed = week(1).state.phase else {
                Issue.record("Expected an error for each retained week")
                return
            }
        }
    }

    /// Scrolling the week grid must not rebuild `NewHomeSchedule.body`, while preserving top-edge sticky clipping
    /// and keyboard focus reveal.
    @Test func scrollingWeekGridAvoidsRebuildingScheduleAndKeepsClipAndKeyboardReveal() async throws {
        // 1. Direct tracker check: only blocks crossing the top edge notify observers; unclipped and passed blocks stay silent.
        let tracker = NewScheduleScrollTracker()
        let tracked = (0..<60).map { i in
            (id: "ev-\(i)", top: CGFloat((i % 10) * 60), height: CGFloat(50))
        }
        tracker.prepare(blocks: tracked, scrolls: true)
        func measureNotified(at offset: CGFloat) -> Set<String> {
            let changed = OSAllocatedUnfairLock(initialState: Set<String>())
            for block in tracked {
                if let clip = tracker.clip(for: block.id) {
                    withObservationTracking {
                        _ = clip.clippedTop
                    } onChange: {
                        changed.withLock { _ = $0.insert(block.id) }
                    }
                }
            }
            tracker.update(visibleGridTop: offset)
            return changed.withLock { $0 }
        }
        // Moving from 0 -> 20 only clips the 6 blocks at top=0 (height 50); the other 54 blocks stay untouched.
        let firstStep = measureNotified(at: 20)
        #expect(firstStep == Set((0..<60).filter { $0 % 10 == 0 }.map { "ev-\($0)" }))
        #expect(tracker.clip(for: "ev-0")?.clippedTop == 20)
        #expect(tracker.clip(for: "ev-1")?.clippedTop == 0)
        // Moving to 55 finishes clipping top=0 blocks (clamped at height=50) without touching top>=60 blocks.
        let secondStep = measureNotified(at: 55)
        #expect(secondStep == Set((0..<60).filter { $0 % 10 == 0 }.map { "ev-\($0)" }))
        #expect(tracker.clip(for: "ev-0")?.clippedTop == 50)
        // Moving from 55 -> 58 (between blocks: top=0 already clamped at 50, top=60 still at 0) notifies ZERO blocks.
        #expect(measureNotified(at: 58).isEmpty)
        // Resize / non-scrolling layout replaces stale clips without mutating previously observed ones.
        let oldClip = try #require(tracker.clip(for: "ev-0"))
        let mutatedDuringPrepare = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = oldClip.clippedTop
        } onChange: {
            mutatedDuringPrepare.withLock { $0 = true }
        }
        tracker.prepare(blocks: tracked, scrolls: false)
        #expect(!mutatedDuringPrepare.withLock { $0 })
        #expect(tracker.clip(for: "ev-0")?.clippedTop == 0)

        // 2. Live week grid: 0 NewHomeSchedule / NewHomeButton rebuilds on scroll, sticky-top clipping & keyboard reveal work.
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        let locale = Locale(identifier: "en_GB")
        let monday = try #require(ISO8601DateFormatter().date(from: "2030-03-11T00:00:00Z"))
        let now = monday.addingTimeInterval(10 * 3600)

        var events: [CalendarEvent] = [
            // Tall morning lecture on Monday so we can test sticky-top clipping directly (midY = 12:00).
            CalendarEvent(eventId: 1, title: "Morning Seminar",
                          fromDate: monday.addingTimeInterval(10 * 3600),
                          toDate: monday.addingTimeInterval(14 * 3600), courseId: 41),
            // Late evening lecture on Monday (starts off-screen below, only event below 12:00) to verify keyboard reveal.
            CalendarEvent(eventId: 2, title: "Evening Colloquium",
                          fromDate: monday.addingTimeInterval(19 * 3600),
                          toDate: monday.addingTimeInterval(21 * 3600), courseId: 42),
        ]
        // Fill the rest of the week with events across Tue–Sun (total 60 events, all midY < 12:00, fitting without horizontal scroll).
        for index in 0..<58 {
            let dayOffset = 1 + (index % 6)
            let slot = index / 6
            let start = monday.addingTimeInterval(Double(dayOffset) * 86_400 + Double(7 * 3600 + 1_800 + slot * 1_500))
            events.append(CalendarEvent(
                eventId: 100 + index, title: "Lecture \(index)",
                fromDate: start, toDate: start.addingTimeInterval(1_500), courseId: 41 + (index % 8)
            ))
        }
        let days = WeekSchedule.days(events: events, weekContaining: monday, calendar: calendar)
        let week = ScheduleWeek(start: ScheduleWeek.start(of: monday, calendar: calendar), days: days,
                                state: CollectionState(lastSuccess: now), hasResult: true)

        var selectedEventID: Int?
        let actions = NewCalendarGridActions(
            details: .constant(nil), openDay: { _ in }, openWeek: { _ in },
            selectEvent: { _ in }, selectTask: { _ in }, openTask: { _ in }, clear: {},
            eventDetails: { _ in AnyView(EmptyView()) }, taskDetails: { _ in AnyView(EmptyView()) }
        )
        let calendarPage = NewHomeSchedule.CalendarPage(
            days: days, mode: .week, isToday: true, deadlines: [:], selectedTaskID: nil,
            actions: actions
        )
        try await withTestModel { model in
            let size = CGSize(width: 1180, height: 420)
            let scale = NewHomeScheduleScale(days: days, calendar: calendar)
            let frames = GridFrames()
            let host = NSHostingView(rootView: Self.weekGrid(now: now, week: week, scale: scale, size: size, page: calendarPage, frames: frames,
                calendar: calendar, locale: locale, model: model) { selectedEventID = $0 })
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            // The grid opens scrolled to the first event, so the offset shows when that has happened.
            for _ in 0..<100 where (Self.verticalScrollView(in: host)?.contentView.bounds.minY ?? 0) <= 0 || frames.axis.isEmpty {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }

            let scroll = try #require(Self.verticalScrollView(in: host))
            try #require(scroll.contentView.bounds.minY > 0, "The grid should open scrolled to its first event")
            let docHeight = scroll.documentView?.frame.height ?? 0
            let clipHeight = scroll.contentView.bounds.height
            try #require(docHeight > clipHeight + 100, "Expected scrollable week grid (doc \(docHeight), clip \(clipHeight))")

            let maxOffset = docHeight - clipHeight
            let hourHeight = NewHomeScheduleLayout.weekHourHeight
            let topOffset = 8 * hourHeight
            let viewport = host.convert(scroll.contentView.bounds, from: scroll.contentView)
            let hour = 12 + scale.parity
            let hourCenter = CGFloat(hour) * hourHeight + NewHomeScheduleLayout.gridMargin

            // Returns once the grid has drawn itself at the new offset, however long that takes.
            @MainActor func move(to y: CGFloat) async throws -> CGRect {
                scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
                let expected = viewport.minY + hourCenter - y
                for _ in 0..<200 {
                    host.layoutSubtreeIfNeeded()
                    if let frame = frames.axis[.hour(hour)], abs(frame.midY - expected) < 1 { return frame }
                    try await Task.sleep(for: .milliseconds(10))
                }
                let frame = try #require(frames.axis[.hour(hour)])
                try #require(abs(frame.midY - expected) < 1)
                return frame
            }

            // The second pass follows a render made while scrolled (the minute tick, a selection), which must not
            // subscribe the whole schedule to the blocks it lays out.
            for pass in ["first render", "a later render"] {
                if pass == "a later render" {
                    NewScheduleRenders.reset()
                    host.rootView = Self.weekGrid(now: now.addingTimeInterval(60), week: week, scale: scale, size: size, page: calendarPage, frames: frames,
                        calendar: calendar, locale: locale, model: model) { selectedEventID = $0 }
                    for _ in 0..<200 where NewScheduleRenders.scheduleBodies == 0 {
                        host.layoutSubtreeIfNeeded()
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    try #require(NewScheduleRenders.scheduleBodies > 0, "The minute tick should render the schedule again")
                }
                _ = try await move(to: 0)
                NewScheduleRenders.reset()
                for step in 1...10 { _ = try await move(to: maxOffset * CGFloat(step) / 10) }
                #expect(NewScheduleRenders.scheduleBodies == 0, "Scrolling after \(pass) rebuilt the schedule")
                #expect(NewScheduleRenders.eventButtons == 0, "Scrolling after \(pass) rebuilt event buttons")
                // Only blocks crossing the top edge update their label, far below 60 blocks × 10 steps.
                #expect(NewScheduleRenders.eventLabels > 0 && NewScheduleRenders.eventLabels < 200,
                        "Scrolling after \(pass) updated \(NewScheduleRenders.eventLabels) labels")
            }

            // The button exposes one combined accessibility label. Its text anchors locate the
            // actual heading and time, even while the button itself extends above the viewport.
            @MainActor func seminarFrame() throws -> (block: CGRect, heading: CGRect) {
                let button = try #require(AccessibilityTree.first(in: host) {
                    AccessibilityTree.label(of: $0)?.contains("Morning Seminar") == true
                })
                let screen = try #require(button.accessibilityFrame?())
                let block = host.convert(window.convertFromScreen(screen), from: nil)
                let labels = frames.text.filter { !$0.isEmpty && block.contains($0) }
                try #require(labels.count == 2, "Expected both the seminar heading and its time")
                return (block, try #require(labels.min { $0.minY < $1.minY }))
            }

            @MainActor func hasInk(_ area: CGRect) throws -> Bool {
                let rect = area.intersection(viewport).integral
                try #require(!rect.isEmpty)
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: rect))
                host.cacheDisplay(in: rect, to: bitmap)
                let background = bitmap.colorAt(x: 0, y: 0)
                for y in 0..<bitmap.pixelsHigh {
                    for x in 0..<bitmap.pixelsWide where bitmap.colorAt(x: x, y: y) != background {
                        return true
                    }
                }
                return false
            }

            // Sample the same hour fully visible, then bisected by each viewport edge.
            let label = try await move(to: topOffset)
            let whole = try seminarFrame()
            #expect(viewport.contains(whole.heading))
            #expect(try hasInk(whole.heading))
            #expect(viewport.contains(label))
            #expect(try hasInk(label))
            let bottom = try await move(to: hourCenter - viewport.height)
            #expect(try !hasInk(bottom))
            let top = try await move(to: hourCenter)
            #expect(try !hasInk(top))

            // From 08:00 to noon the grid moves four hours, but the heading travels only
            // from the seminar's 10:00 start to the top of the viewport.
            _ = try await move(to: 12 * hourHeight)
            let sticky = try seminarFrame()
            #expect(abs(whole.block.minY - sticky.block.minY - 4 * hourHeight) <= 1)
            #expect(sticky.block.minY < viewport.minY)
            #expect(viewport.contains(sticky.heading))
            let inset = whole.heading.minY - whole.block.minY
            #expect(abs(sticky.heading.minY - viewport.minY - inset) <= 1)
            #expect(try hasInk(sticky.heading))

            // Keyboard focus reveal: from top (Morning Seminar visible, Evening Colloquium off-screen below),
            // pressing Down moves focus to Evening Colloquium and scrolls it into view.
            _ = try await move(to: topOffset)
            let offsetBeforeKey = scroll.contentView.bounds.minY
            let matches = AccessibilityTree.elements(in: host).filter {
                AccessibilityTree.label(of: $0)?.contains("Morning Seminar") == true
            }
            let morningFocusTarget = try #require(matches.first)
            morningFocusTarget.setAccessibilityFocused?(true)
            for _ in 0..<10 where morningFocusTarget.isAccessibilityFocused?() != true {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(morningFocusTarget.isAccessibilityFocused?() == true, "Morning Seminar must accept keyboard focus")
            host.layoutSubtreeIfNeeded()
            let downKey = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\u{F701}",
                charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125
            ))
            window.sendEvent(downKey)
            for _ in 0..<25 where scroll.contentView.bounds.minY <= offsetBeforeKey + 20 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(selectedEventID == 2, "Down arrow should select Evening Colloquium")
            #expect(scroll.contentView.bounds.minY > offsetBeforeKey + 20,
                    "Expected keyboard focus on off-screen evening event to scroll grid down (before \(offsetBeforeKey), after \(scroll.contentView.bounds.minY))")
            #expect(!window.isVisible)
        }
    }

    /// A week a few points too wide shows all its days: scrolled to a Sunday it hid Monday, a class and all.
    @Test func aWeekThatNearlyFitsShowsAllItsDays() async throws {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        let locale = Locale(identifier: "en_GB")
        let monday = try #require(ISO8601DateFormatter().date(from: "2030-03-11T00:00:00Z"))
        let events = (0..<5).map { day in
            CalendarEvent(eventId: day + 1, title: "Seminar \(day)", fromDate: monday.addingTimeInterval(Double(day) * 86_400 + 10 * 3600),
                          toDate: monday.addingTimeInterval(Double(day) * 86_400 + 12 * 3600), courseId: 41)
        }
        let days = WeekSchedule.days(events: events, weekContaining: monday, calendar: calendar)
        let week = ScheduleWeek(start: ScheduleWeek.start(of: monday, calendar: calendar), days: days,
                                state: CollectionState(lastSuccess: monday), hasResult: true)
        let page = NewHomeSchedule.CalendarPage(
            days: days, mode: .week, isToday: false, deadlines: [:], selectedTaskID: nil,
            actions: NewCalendarGridActions(
                details: .constant(nil), openDay: { _ in }, openWeek: { _ in }, selectEvent: { _ in }, selectTask: { _ in },
                openTask: { _ in }, clear: {}, eventDetails: { _ in AnyView(EmptyView()) }, taskDetails: { _ in AnyView(EmptyView()) }
            )
        )
        try await withTestModel { model in
            @MainActor func scrollsSideways(at width: CGFloat) async throws -> Bool {
                let size = CGSize(width: width, height: 620)
                let host = NSHostingView(rootView: Self.weekGrid(
                    now: monday.addingTimeInterval(6 * 86_400), week: week, scale: NewHomeScheduleScale(days: days, calendar: calendar),
                    size: size, page: page, frames: GridFrames(), calendar: calendar, locale: locale, model: model) { _ in })
                let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
                window.contentView = host
                defer { window.contentView = nil }
                for _ in 0..<8 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
                @MainActor func scrolls(_ view: NSView) -> [NSScrollView] { [view as? NSScrollView].compactMap { $0 } + view.subviews.flatMap(scrolls) }
                return scrolls(host).contains { ($0.documentView?.frame.width ?? 0) > $0.contentView.bounds.width + 1 }
            }
            // The days want 500 points here; down to 470 they give up 4 each.
            for width in [CGFloat(475), 490, 510] {
                let scrolls = try await scrollsSideways(at: width)
                #expect(!scrolls, "a day is out of view at \(width)")
            }
            let scrolls = try await scrollsSideways(at: 440)
            #expect(scrolls)
        }
    }

    /// Beside a file the seven days do not fit and scroll sideways. The hours stay where they are, and a day rests
    /// against them.
    @Test func theHoursStayWhileTheWeekScrollsSideways() async throws {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        let locale = Locale(identifier: "en_GB")
        let monday = try #require(ISO8601DateFormatter().date(from: "2030-03-11T00:00:00Z"))
        let events = (0..<5).map { day in
            CalendarEvent(eventId: day + 1, title: "Seminar \(day)", fromDate: monday.addingTimeInterval(Double(day) * 86_400 + 10 * 3600),
                          toDate: monday.addingTimeInterval(Double(day) * 86_400 + 12 * 3600), courseId: 41)
        }
        let days = WeekSchedule.days(events: events, weekContaining: monday, calendar: calendar)
        let week = ScheduleWeek(start: ScheduleWeek.start(of: monday, calendar: calendar), days: days,
                                state: CollectionState(lastSuccess: monday), hasResult: true)
        let page = NewHomeSchedule.CalendarPage(
            days: days, mode: .week, isToday: false, deadlines: [:], selectedTaskID: nil,
            actions: NewCalendarGridActions(
                details: .constant(nil), openDay: { _ in }, openWeek: { _ in }, selectEvent: { _ in }, selectTask: { _ in },
                openTask: { _ in }, clear: {}, eventDetails: { _ in AnyView(EmptyView()) }, taskDetails: { _ in AnyView(EmptyView()) }
            )
        )
        try await withTestModel { model in
            let size = CGSize(width: 380, height: 620)
            let frames = GridFrames()
            let host = NSHostingView(rootView: Self.weekGrid(
                now: monday.addingTimeInterval(-30 * 86_400), week: week, scale: NewHomeScheduleScale(days: days, calendar: calendar),
                size: size, page: page, frames: frames, calendar: calendar, locale: locale, model: model) { _ in })
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }
            @MainActor func scrolls(_ view: NSView) -> [NSScrollView] { [view as? NSScrollView].compactMap { $0 } + view.subviews.flatMap(scrolls) }
            @MainActor func sideways() -> NSScrollView? {
                scrolls(host).first { ($0.documentView?.frame.width ?? 0) > $0.contentView.bounds.width + 1 }
            }
            try await waitUntil { host.layoutSubtreeIfNeeded(); return sideways() != nil && !frames.axis.isEmpty }
            let scroll = try #require(sideways())
            // The hours with the corner above them, short of the line the days begin at.
            let edge = try #require(frames.axis.values.map(\.maxX).max())
            let hours = CGRect(x: 10, y: 0, width: (edge - 12).rounded(.down), height: size.height)
            @MainActor func picture(_ area: CGRect) throws -> Data {
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: area))
                host.cacheDisplay(in: area, to: bitmap)
                return try #require(bitmap.tiffRepresentation)
            }
            let all = CGRect(origin: .zero, size: size)
            let (hoursBefore, before) = (try picture(hours), try picture(all))
            NewScheduleRenders.reset()
            scroll.contentView.scroll(to: CGPoint(x: 150, y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
            for _ in 0..<20 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
            #expect(scroll.contentView.bounds.minX == 150)
            #expect(try picture(all) != before, "the days did not move")
            #expect(try picture(hours) == hoursBefore, "the hours moved or a day shows through them")
            #expect(NewScheduleRenders.scheduleBodies == 0)
        }
    }

    private final class GridFrames {
        var text: [CGRect] = []
        var axis: [NewHomeScheduleAxisBounds.Label: CGRect] = [:]
    }

    private static func weekGrid(
        now: Date, week: ScheduleWeek, scale: NewHomeScheduleScale, size: CGSize, page: NewHomeSchedule.CalendarPage,
        frames: GridFrames, calendar: Calendar, locale: Locale, model: AppModel, select: @escaping (Int) -> Void
    ) -> some View {
        NewHomeSchedule(
            week: week, scale: scale, now: now, selected: nil, width: size.width, availableHeight: size.height,
            todayScroll: 0, select: { select($0.event.eventId) }, calendarPage: page
        )
        .overlayPreferenceValue(NewHomeScheduleTextBounds.self) { anchors in
            GeometryReader { proxy in
                Color.clear.onChange(of: anchors.map { proxy[$0] }, initial: true) { _, value in frames.text = value }
            }
        }
        .overlayPreferenceValue(NewHomeScheduleAxisBounds.self) { anchors in
            GeometryReader { proxy in
                Color.clear.onChange(of: anchors.mapValues { proxy[$0] }, initial: true) { _, value in frames.axis = value }
            }
        }
        .environment(\.calendar, calendar)
        .environment(\.locale, locale)
        .environment(model)
        .environment(model.navigation)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private static func verticalScrollView(in root: NSView) -> NSScrollView? {
        var found: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView { found.append(scroll) }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found.max {
            (($0.documentView?.frame.height ?? 0) - $0.contentView.bounds.height)
                < (($1.documentView?.frame.height ?? 0) - $1.contentView.bounds.height)
        }
    }
}
