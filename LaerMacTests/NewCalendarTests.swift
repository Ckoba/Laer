import AppKit
import Foundation
import LaerCore
import LaerFixtures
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
            guard request.routeTemplate == "course/{id}/plans/all/v1" else { return nil }
            return .json(FixtureResponses.plansPage(hasPlan ? [plan] : []))
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            await model.loadPlans(courseId: 11)
            model.navigation.show(.calendar)
            let view = NewCalendarInspector(event: block, task: nil, now: start, findTask: { _ in })
            try await withView(view, model: model) { host in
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
            @MainActor func day(after selection: NewCalendarPosition.Selection) async throws -> Date? {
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
                return position.date.map(fixture.calendar.startOfDay)
            }
            let unpicked = try await day(after: .nextLecture)
            #expect(unpicked == fixture.calendar.startOfDay(for: now))
            let picked = try await day(after: .event(7))
            #expect(picked == fixture.calendar.startOfDay(for: fixture.start))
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

    /// An overdue deadline says so in its spoken label and tooltip at any width (the visible words in Day are
    /// checked in the calendar snapshots), never by the red time alone (UI council, 16 Dec 2026); a finished one never does.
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
}
