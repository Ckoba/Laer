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
}
