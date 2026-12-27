import Foundation
import LaerCore
import LaerFixtures
import Testing
@testable import Laer

enum CalendarDetailsFixture {
    static let courseID = 12
    static let planID = 630
    static let start = Date(timeIntervalSince1970: 1_773_131_400)
    static let end = start.addingTimeInterval(90 * 60)
    static let locale = Locale(identifier: "en_GB")

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = .gmt
        return calendar
    }

    static func transport() -> RecordingTransport {
        specTransport { request in
            switch request.routeTemplate {
            case "courses/v4":
                return .json(FixtureResponses.page(
                    #"{"CourseId":12,"Title":"Marine Ecology","Url":"/Course/12"}"#, count: 1
                ))
            case "calendar/events/v1":
                return .json(FixtureResponses.page(#"""
                    {"EventId":7,"EventTitle":"Marine Ecology","EventType":"Course","CourseId":12,
                     "LocationTitle":"Lab 204","FromDate":"\#(start.ISO8601Format())","ToDate":"\#(end.ISO8601Format())"}
                    """#, count: 1))
            case "course/{id}/plans/all/v1":
                guard request.path.contains("/12/") else { return .json(FixtureResponses.plansPage([])) }
                let plan = FixturePlans.plan(
                    id: planID, title: "Life at the shoreline", start: start, stop: end, courseId: courseID,
                    description: "Compare how plants adapt to changing tides.",
                    resources: [(607, "Field methods in tidal marshes.pdf")]
                )
                return .json(FixtureResponses.plansPage([plan]))
            default:
                return nil
            }
        }
    }

    static func block(room: String?) -> ScheduleBlock? {
        var event = CalendarEvent(eventId: 7, title: "Marine Ecology", fromDate: start, toDate: end, courseId: courseID)
        event.locationTitle = room
        return WeekSchedule.days(events: [event], weekContaining: start, calendar: calendar).flatMap(\.blocks).first
    }
}

@MainActor
struct CalendarDetailsSpecTests {
    @Test(arguments: [nil, "Lab 204"] as [String?])
    func copyUsesTheAbsoluteTimeAndOmitsAMissingRoom(room: String?) async throws {
        try await withTestModel(transport: CalendarDetailsFixture.transport()) { model in
            let event = try #require(CalendarDetailsFixture.block(room: room))
            let details = NewCalendarEventPresentation(event, model: model)
            let copied = details.timeAndRoom(calendar: CalendarDetailsFixture.calendar, locale: CalendarDetailsFixture.locale)

            #expect(copied.contains("10 Mar"))
            #expect(copied.contains("08:30") && copied.contains("10:00"))
            if let room {
                #expect(copied.hasSuffix(" · \(room)"))
            } else {
                #expect(!copied.hasSuffix(" · "))
            }
        }
    }

    /// The inspector's same-day range is the one the Week and Day blocks draw: both ends through the user's
    /// clock format, so a locale whose time separator differs from the interval formatter's (a regional
    /// override such as "en_US@rg=dkzzzz" writes "8.30 AM" for one time but "8:30" for a range) and one
    /// that writes AM/PM once still agree.
    @Test(arguments: ["en_US", "en_GB", "da_DK", "de_DE", "en_US@rg=dkzzzz"])
    func sameDayRangeMatchesTheBlocksClockFormat(localeID: String) async throws {
        let locale = Locale(identifier: localeID)
        var calendar = CalendarDetailsFixture.calendar
        calendar.locale = locale
        try await withTestModel(transport: CalendarDetailsFixture.transport()) { model in
            let event = try #require(CalendarDetailsFixture.block(room: nil))
            let format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute()
            let expected = "\(CalendarDetailsFixture.start.formatted(format))–\(CalendarDetailsFixture.end.formatted(format))"

            let time = NewCalendarEventPresentation(event, model: model).exactTime(calendar: calendar, locale: locale)

            #expect(time.hasSuffix(" · \(expected)"), "\(time)")
            #expect(StudyDates.timeRange(
                CalendarDetailsFixture.start, CalendarDetailsFixture.end, calendar: calendar, locale: locale
            ) == expected)
        }
    }

    @Test func rangeUsesTheCalendarsTimeZoneAndAnEmptyRangeGivesTheStartAlone() {
        var calendar = CalendarDetailsFixture.calendar
        calendar.timeZone = TimeZone(secondsFromGMT: 2 * 3600) ?? .gmt
        let locale = CalendarDetailsFixture.locale
        let start = CalendarDetailsFixture.start

        #expect(StudyDates.timeRange(start, start.addingTimeInterval(5400), calendar: calendar, locale: locale)
            == "10:30–12:00")
        #expect(StudyDates.timeRange(start, start, calendar: calendar, locale: locale) == "10:30")
    }

    @Test func blockRangeKeepsTheFullRangeAndShortensItOnTheHour() {
        let calendar = CalendarDetailsFixture.calendar
        let locale = Locale(identifier: "en_US")
        let start = CalendarDetailsFixture.start.addingTimeInterval(-30 * 60)

        let onHour = StudyDates.blockRange(start, start.addingTimeInterval(7200), calendar: calendar, locale: locale)
        let offHour = StudyDates.blockRange(
            CalendarDetailsFixture.start, CalendarDetailsFixture.end, calendar: calendar, locale: locale
        )

        #expect(onHour.full == StudyDates.timeRange(start, start.addingTimeInterval(7200), calendar: calendar, locale: locale))
        #expect(onHour.compact == "8–10")
        #expect(offHour.compact == "8:30")
    }

    @Test func theCourseCalendarTellsWholeDaysAndEventsThatEndOnAnotherDay() throws {
        let calendar = Calendar.current
        func date(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute)))
        }
        func text(_ start: Date, _ end: Date) -> String {
            CourseEventText.time(CalendarEvent(eventId: 1, fromDate: start, toDate: end))
        }
        #expect(text(try date(10, 0), try date(11, 0)) == "All day")
        #expect(text(try date(10, 0), try date(10, 23, 59)) == "All day")
        let start = try date(9, 9), end = try date(11, 17)
        let long = text(start, end)
        #expect(long != StudyDates.timeRange(start, end))
        #expect(long.hasPrefix(StudyDates.time(start)))
        #expect(long.contains(end.formatted(.dateTime.day().month(.abbreviated))))
        #expect(long.hasSuffix(StudyDates.time(end)))
        let evening = try date(10, 20), midnight = try date(11, 0)
        #expect(text(evening, midnight) == StudyDates.timeRange(evening, midnight))
    }
}
