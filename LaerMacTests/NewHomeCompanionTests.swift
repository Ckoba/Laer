import AppKit
import Foundation
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

@MainActor
@Suite struct NewHomeCompanionTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }

    private func date(_ iso: String) throws -> Date { try Date("\(iso)T00:00:00Z", strategy: .iso8601) }

    /// Browsed to the week of 21 Dec in wide mode, then narrowed with a lecture (or stored day) in the week
    /// of 14 Dec: the list is in the displayed week, today when it holds today, else the same weekday.
    @Test func listsADayOfTheDisplayedWeek() throws {
        let now = try Date("2026-12-16T09:00:00Z", strategy: .iso8601)
        let nextWeek = try date("2026-12-21")
        let thursday = try Date("2026-12-17T10:00:00Z", strategy: .iso8601)
        func shown(_ preferred: Date, _ weekStart: Date) -> Date {
            NewHomeCompanion.shownDay(preferred: preferred, weekStart: weekStart, now: now, calendar: calendar)
        }
        #expect(shown(thursday, nextWeek) == (try date("2026-12-24")))
        #expect(shown(thursday, try date("2026-12-14")) == (try date("2026-12-17")))
        #expect(shown(try date("2026-12-27"), try date("2026-12-14")) == (try date("2026-12-16")))
        #expect(shown(try Date("2026-12-27T00:00:00Z", strategy: .iso8601), try date("2026-12-28")) == (try date("2027-01-03")))
        #expect(shown(thursday, try date("2026-12-07")) == (try date("2026-12-10")))
    }

    // MARK: Width changes on the real Home

    private static let wideWidth: CGFloat = 900
    /// Left column 312 pt: under the 360 pt the day list takes over from the week grid.
    private static let narrowWidth: CGFloat = 360

    private struct HomeFixture {
        let first = "Shoreline workshop"
        let second = "Estuary workshop"
        let firstRoom = "B2.14"
        let secondRoom = "C3.07"
    }

    /// Two lectures with plans in next week (always upcoming), a Brief for the first, Wednesday and Friday.
    private func briefTransport(_ fixture: HomeFixture) throws -> RecordingTransport {
        let calendar = Calendar.current
        let nextWeek = try #require(calendar.date(byAdding: .weekOfYear, value: 1, to: ScheduleWeek.start(of: Date(), calendar: calendar)))
        func noon(_ offset: Int) throws -> Date {
            let day = try #require(calendar.date(byAdding: .day, value: offset, to: nextWeek))
            return day.addingTimeInterval(12 * 3600)
        }
        let lectures = [(70, fixture.first, fixture.firstRoom, try noon(2)), (71, fixture.second, fixture.secondRoom, try noon(4))]
        return specTransport { request in
            switch request.routeTemplate {
            case "calendar/events/v1":
                let events = lectures.map { id, title, room, start in
                    """
                    {"EventId": \(id), "EventTitle": "\(title)", "CourseId": 12, "EventType": "Course",
                     "LocationFriendlyName": "\(room)",
                     "FromDate": "\(start.ISO8601Format())", "ToDate": "\(start.addingTimeInterval(3600).ISO8601Format())"}
                    """
                }
                return .json(FixtureResponses.page(events.joined(separator: ","), count: events.count))
            case "course/{id}/plans/all/v1":
                let plans = request.path.contains("/12/") ? lectures.enumerated().map { index, lecture in
                    FixturePlans.plan(id: 611 + index, title: lecture.1, start: lecture.3, stop: lecture.3.addingTimeInterval(3600))
                } : []
                return .json(FixtureResponses.plansPage(plans))
            default:
                return nil
            }
        }
    }

    private func withHome(
        _ fixture: HomeFixture, width: CGFloat, body: (AppModel, NSWindow, NSView) async throws -> Void
    ) async throws {
        try await withTestModel(transport: try briefTransport(fixture)) { model in
            await model.refreshAll()
            model.briefs.isEnabled = true
            await model.briefs.record(GeneratedBrief(
                planId: 611, courseId: 12, lectureTitle: fixture.first, sourceKey: "fixture",
                readingTitles: [], language: "en", generatedAt: Date(), summary: "Both readings follow the tide.",
                keyQuestions: [], concepts: [BriefConcept(term: "Tidal range", definition: "The gap between high and low water.")]
            ))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 760),
                                  styleMask: .titled, backing: .buffered, defer: false)
            let host = NSHostingView(rootView: NewHomeView(activity: NewHomeActivity(), showUpdates: {})
                .environment(model).environment(model.navigation))
            window.contentView = host
            defer { window.contentView = nil }
            try await body(model, window, host)
        }
    }

    private func settle(_ host: NSView) async throws {
        for _ in 0..<6 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(40))
        }
        host.layoutSubtreeIfNeeded()
    }

    private func resize(_ window: NSWindow, _ host: NSView, to width: CGFloat) async throws {
        window.setContentSize(CGSize(width: width, height: 760))
        try await settle(host)
    }

    private func labels(in host: NSView) -> [String] {
        AccessibilityTree.elements(in: host).compactMap { AccessibilityTree.label(of: $0) }
    }

    private func press(_ host: NSView, _ matches: (String) -> Bool, _ what: String) async throws {
        var element: AnyObject?
        for _ in 0..<40 where element == nil {
            element = AccessibilityTree.first(in: host) { $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0).map(matches) == true }
            if element == nil { try await settle(host) }
        }
        let found = try #require(element, "\(what) not found")
        #expect(found.accessibilityPerformPress?() == true)
        try await settle(host)
    }

    private func waitFor(_ host: NSView, _ what: String, _ condition: ([String]) -> Bool) async throws {
        for _ in 0..<40 where !condition(labels(in: host)) { try await settle(host) }
        #expect(condition(labels(in: host)), "\(what)\n\(labels(in: host))")
    }

    @Test func anOpenBriefSurvivesNarrowingAndWideningHome() async throws {
        let fixture = HomeFixture()
        try await withHome(fixture, width: Self.wideWidth) { _, window, host in
            try await waitFor(host, "the lecture card") { $0.contains { $0.hasSuffix(": \(fixture.first)") } }
            try await press(host, { $0.hasPrefix("Brief") }, "the Brief disclosure")
            try await waitFor(host, "the open Brief") { $0.contains { $0 == "Key concepts" } }
            for width in [Self.narrowWidth, Self.wideWidth, Self.narrowWidth] {
                try await resize(window, host, to: width)
                try await waitFor(host, "the open Brief at \(width) pt") { $0.contains { $0 == "Key concepts" } }
            }
        }
    }

    @Test func theDayListFollowsALectureChosenInTheGridAfterBrowsingByDay() async throws {
        let fixture = HomeFixture()
        try await withHome(fixture, width: Self.narrowWidth) { _, window, host in
            try await waitFor(host, "the first lecture listed") { $0.contains { $0.contains(fixture.first) } }
            try await press(host, { $0 == "Next day" }, "Next day")
            try await resize(window, host, to: Self.wideWidth)
            try await press(host, { $0.contains(" · \(fixture.second) · ") }, "the second lecture in the grid")
            try await waitFor(host, "the second lecture on the card") { $0.contains { $0.hasSuffix(": \(fixture.second)") } }
            try await resize(window, host, to: Self.narrowWidth)
            // Only the room tells the two days' rows apart: same course, same time.
            try await waitFor(host, "the day list on the chosen lecture's day") { labels in
                let rows = labels.filter { $0.hasPrefix("Course two, ") }
                return rows.contains { $0.contains(fixture.secondRoom) } && !rows.contains { $0.contains(fixture.firstRoom) }
            }
        }
    }
}
