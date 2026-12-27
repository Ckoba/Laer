import Foundation
import LaerCore
import Testing
@testable import Laer

@MainActor
struct NewCourseCalendarGroupingTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func date(_ iso: String) -> Date { try! Date(iso, strategy: .iso8601) }

    @Test func eventsWithoutAStartDateAreStillListedInTheirOwnGroup() throws {
        let events = [
            CalendarEvent(eventId: 1, title: "Open lab", fromDate: nil, courseId: 11),
            CalendarEvent(eventId: 2, title: "Seminar", fromDate: date("2026-12-08T09:00:00Z"), courseId: 11),
            CalendarEvent(eventId: 3, title: "Reading group", fromDate: nil, courseId: 11),
        ]
        let groups = NewCourseCalendarView.groups(events, calendar: calendar)
        try #require(groups.count == 2)
        #expect(groups.map(\.events.count) == [1, 2])
        #expect(groups[0].day != nil)
        #expect(groups[1].day == nil)
        #expect(groups[1].events.map(\.eventId) == [1, 3])
    }

    @Test func aResponseOfOnlyUndatedEventsIsNotEmpty() throws {
        let events = [CalendarEvent(eventId: 1, title: "Open lab", fromDate: nil, courseId: 11)]
        let groups = NewCourseCalendarView.groups(events, calendar: calendar)
        try #require(groups.count == 1)
        #expect(groups[0].day == nil)
    }

    @Test func datedEventsGroupByDayInTimeOrder() {
        let events = [
            CalendarEvent(eventId: 1, title: "Late", fromDate: date("2026-12-08T15:00:00Z"), courseId: 11),
            CalendarEvent(eventId: 2, title: "Early", fromDate: date("2026-12-08T08:00:00Z"), courseId: 11),
            CalendarEvent(eventId: 3, title: "Next day", fromDate: date("2026-12-09T08:00:00Z"), courseId: 11),
        ]
        let groups = NewCourseCalendarView.groups(events, calendar: calendar)
        #expect(groups.map { $0.events.map(\.eventId) } == [[2, 1], [3]])
        #expect(NewCourseCalendarView.groups([], calendar: calendar).isEmpty)
    }
    private func plan(_ json: String) throws -> PlanPreview {
        try JSONDecoder().decode(PlanPreview.self, from: Data(json.utf8))
    }

    @Test func aMatchedPlanCountsItsFilesReadingsAndLinkNote() throws {
        let plan = try plan("""
        {"id": 5, "title": "Lecture 3", "displayDescription": "https://example.itslearning.com/notes",
         "elements": [{"id": 1, "title": "Slides.pdf"}, {"id": 2, "title": "Data.xlsx"}],
         "fields": [{"headingText": "Readings", "text": "Example handbook, ch. 4\\nSecond citation", "isPlainText": true, "type": 0}]}
        """)
        #expect(NewCourseCalendarView.materialCount(plan, site: nil) == 5)
    }

    /// "Readings:" written over a list says what follows; it is nothing to read itself.
    @Test func aHeadingOverReadingsIsNoMaterial() throws {
        let plan = try plan("""
        {"id": 5, "title": "Lecture 3", "elements": [{"id": 1, "title": "Slides.pdf"}],
         "fields": [{"headingText": "Readings", "text": "Readings:\\nExample handbook, ch. 4\\nSecond citation", "isPlainText": true, "type": 0}]}
        """)
        #expect(NewCourseCalendarView.materialCount(plan, site: nil) == 3)
    }

    @Test func aPlanWithNothingPostedCountsNone() throws {
        let plan = try plan(#"{"id": 6, "title": "Lecture 4", "displayDescription": "Bring a laptop."}"#)
        #expect(NewCourseCalendarView.materialCount(plan, site: nil) == 0)
    }

    /// Imported timetables title every event "Lecture - <room>" and give the course as its location.
    @Test func aRowIsNamedAfterItsPlanWithTheRoomFromTheTitle() throws {
        var event = CalendarEvent(eventId: 1, title: "Lecture - Northport A1A",
                                  fromDate: date("2026-12-08T08:00:00Z"), courseId: 11)
        event.locationTitle = "Marine Ecology"
        let names = ["Marine Ecology"]
        let named = NewCourseCalendarView.naming(event, plan: try plan(#"{"id": 7, "title": "Tidal zones"}"#), courseNames: names)
        #expect(named.title == "Tidal zones")
        #expect(named.room == "Northport A1A")
        let unmatched = NewCourseCalendarView.naming(event, plan: nil, courseNames: names)
        #expect(unmatched.title == "Lecture - Northport A1A")
        #expect(unmatched.room == nil)
    }
}
