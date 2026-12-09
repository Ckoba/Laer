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

    private func withView(
        _ view: some View, model: AppModel, body: (NSView) async throws -> Void
    ) async throws {
        let size = CGSize(width: 1180, height: 860)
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
