import Foundation
import Testing
@testable import LaerCore

private func event(_ id: Int, from: String, to: String) -> CalendarEvent {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = APIDate.Rule.macZone.decoding
    return try! decoder.decode(CalendarEvent.self, from: Data("{\"EventId\":\(id),\"EventTitle\":\"E\",\"FromDate\":\"\(from)\",\"ToDate\":\"\(to)\"}".utf8))
}

@Suite struct WeekScheduleTests {
    @Test func placesBlocksOnTheirDaysInOrder() {
        let days = WeekSchedule.days(events: [
            event(2, from: "2030-03-12T14:00:00Z", to: "2030-03-12T16:00:00Z"),
            event(1, from: "2030-03-12T08:00:00Z", to: "2030-03-12T10:00:00Z"),
            event(3, from: "2030-03-20T08:00:00Z", to: "2030-03-20T10:00:00Z"),
        ], weekContaining: date("2030-03-13T12:00:00Z"), calendar: utc)
        #expect(days.count == 7)
        #expect(days[1].blocks.map(\.event.eventId) == [1, 2])
        #expect(days.flatMap(\.blocks).count == 2)
    }

    @Test func eventOverMidnightAppearsOnBothDays() {
        let days = WeekSchedule.days(events: [event(1, from: "2030-03-12T22:00:00Z", to: "2030-03-13T02:00:00Z")], weekContaining: date("2030-03-13T12:00:00Z"), calendar: utc)
        #expect(days[1].blocks.count == 1)
        #expect(days[2].blocks.count == 1)
    }

    @Test(arguments: ["Europe/Copenhagen", "America/New_York"])
    func allDayUsesOriginalLocalDayBoundaries(timeZone: String) throws {
        let calendar = scheduleCalendar(timeZone, firstWeekday: 2)
        let day = calendar.startOfDay(for: date("2030-03-13T12:00:00Z"))
        let start = day.addingTimeInterval(3600)
        let midnight = try #require(calendar.date(byAdding: .day, value: 1, to: day))
        let following = try #require(calendar.date(byAdding: .day, value: 1, to: midnight))
        let events = [
            CalendarEvent(eventId: 1, fromDate: day, toDate: midnight),
            CalendarEvent(eventId: 2, fromDate: start, toDate: midnight),
            CalendarEvent(eventId: 3, fromDate: start, toDate: following),
        ]
        let days = WeekSchedule.days(events: events, weekContaining: day, calendar: calendar)
        let blocks = days.flatMap(\.blocks)
        #expect(blocks.map(\.event.eventId) == [1, 2, 3, 3])
        #expect(blocks.map(\.isAllDay) == [true, false, false, false])
        #expect(WeekSchedule.hours(for: days, calendar: calendar) == 0...24)
    }

    @Test(arguments: [1, 2])
    func fallBackUsesElapsedTime(firstWeekday: Int) throws {
        let calendar = scheduleCalendar("Europe/Copenhagen", firstWeekday: firstWeekday)
        let lecture = event(1, from: "2030-10-27T00:50:00Z", to: "2030-10-27T01:10:00Z")
        let late = event(2, from: "2030-10-27T22:30:00Z", to: "2030-10-27T23:00:00Z")
        let now = try #require(lecture.fromDate)
        let days = WeekSchedule.days(events: [lecture, late], weekContaining: now, calendar: calendar)
        let day = try #require(days.first { !$0.blocks.isEmpty })
        let block = try #require(day.blocks.first)
        let startHour = WeekSchedule.hour(of: block.start, on: day.date, calendar: calendar)
        let endHour = WeekSchedule.hour(of: block.end, on: day.date, calendar: calendar)
        #expect(abs(startHour - (2 + 50.0 / 60)) < 0.000_001)
        #expect(abs(endHour - startHour - (20.0 / 60)) < 0.000_001)
        #expect(WeekSchedule.hours(for: days, calendar: calendar) == 2...25)
    }

    @Test(arguments: [1, 2])
    func springForwardUsesElapsedTimeAndKeepsTheShortDayAllDay(firstWeekday: Int) throws {
        let calendar = scheduleCalendar("America/New_York", firstWeekday: firstWeekday)
        let allDay = event(1, from: "2030-03-10T05:00:00Z", to: "2030-03-11T04:00:00Z")
        let lecture = event(2, from: "2030-03-10T06:45:00Z", to: "2030-03-10T07:15:00Z")
        let late = event(3, from: "2030-03-11T03:30:00Z", to: "2030-03-11T04:00:00Z")
        let now = try #require(lecture.fromDate)
        let days = WeekSchedule.days(events: [allDay, lecture, late], weekContaining: now, calendar: calendar)
        let day = try #require(days.first { !$0.blocks.isEmpty })
        #expect(day.blocks.map(\.isAllDay) == [true, false, false])
        let block = try #require(day.blocks.first { $0.event.eventId == 2 })
        #expect(WeekSchedule.hour(of: block.start, on: day.date, calendar: calendar) == 1.75)
        #expect(WeekSchedule.hour(of: block.end, on: day.date, calendar: calendar) == 2.25)
        #expect(WeekSchedule.hours(for: days, calendar: calendar) == 1...23)
    }

    /// The clock's hours beside the elapsed ones, on both days it changes and up to the midnight after.
    @Test(arguments: [("2030-03-31", 8.0, 23.0), ("2030-10-27", 10.0, 25.0)])
    func clockHoursAreWhatTheClockShowsOnTheDayItChanges(day: String, elapsed: Double, length: Double) throws {
        var calendar = utc
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Copenhagen"))
        let start = calendar.startOfDay(for: date("\(day)T12:00:00Z"))
        let nine = try #require(calendar.date(bySettingHour: 9, minute: 0, second: 0, of: start))
        let midnight = try #require(calendar.date(byAdding: .day, value: 1, to: start))
        #expect(WeekSchedule.hour(of: nine, on: start, calendar: calendar) == elapsed)
        #expect(WeekSchedule.clockHour(of: nine, on: start, calendar: calendar) == 9)
        #expect(WeekSchedule.hour(of: midnight, on: start, calendar: calendar) == length)
        #expect(WeekSchedule.clockHour(of: midnight, on: start, calendar: calendar) == 24)
        #expect(WeekSchedule.clockHour(of: start, on: start, calendar: calendar) == 0)
        let late = CalendarEvent(eventId: 1, title: "Late", fromDate: midnight.addingTimeInterval(-3600), toDate: midnight)
        let days = WeekSchedule.days(events: [late], weekContaining: start, calendar: calendar)
        #expect(WeekSchedule.clockHours(for: days, calendar: calendar) == 8...24)
    }

    @Test(arguments: [1, 2])
    func defaultWeekSwitchesAtLocalSaturdayNoon(firstWeekday: Int) throws {
        var calendar = utc
        calendar.firstWeekday = firstWeekday
        calendar.timeZone = TimeZone(secondsFromGMT: 2 * 3600)!
        let priorMonday = date("2030-03-11T10:00:00Z")
        let followingMonday = date("2030-03-18T10:00:00Z")
        let current = try #require(calendar.dateInterval(of: .weekOfYear, for: priorMonday)?.start)
        let upcoming = try #require(calendar.dateInterval(of: .weekOfYear, for: followingMonday)?.start)
        #expect(current != upcoming)
        #expect(WeekSchedule.defaultWeek(now: date("2030-03-16T09:59:59Z"), calendar: calendar) == current)
        #expect(WeekSchedule.defaultWeek(now: date("2030-03-16T10:00:00Z"), calendar: calendar) == upcoming)
        #expect(WeekSchedule.defaultWeek(now: date("2030-03-17T14:00:00Z"), calendar: calendar) == upcoming)
        #expect(WeekSchedule.defaultWeek(now: followingMonday, calendar: calendar) == upcoming)
    }

    @Test func hourRangeStartsAtEightOrEarlierAndPadsTheLastEvent() {
        let week = date("2030-03-12T00:00:00Z")
        let later = event(1, from: "2030-03-12T12:00:00Z", to: "2030-03-12T14:15:00Z")
        let early = event(2, from: "2030-03-13T07:45:00Z", to: "2030-03-13T09:00:00Z")
        let allDay = event(3, from: "2030-03-14T00:00:00Z", to: "2030-03-15T00:00:00Z")
        let overnight = event(4, from: "2030-03-14T22:00:00Z", to: "2030-03-15T02:00:00Z")

        func hours(_ events: [CalendarEvent]) -> ClosedRange<Int> {
            WeekSchedule.hours(for: WeekSchedule.days(events: events, weekContaining: week, calendar: utc), calendar: utc)
        }

        #expect(hours([allDay]) == 8...18)
        #expect(hours([later, allDay]) == 8...16)
        #expect(hours([later, early]) == 7...16)
        #expect(hours([early]) == 7...10)
        #expect(hours([overnight]) == 0...24)
    }

}
