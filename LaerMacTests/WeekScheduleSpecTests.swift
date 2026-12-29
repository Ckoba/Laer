import Foundation
import LaerCore
import LaerFixtures
import Observation
import os
import Testing
@testable import Laer

@Suite(.serialized)
@MainActor
struct WeekScheduleSpecTests {
    /// The month grid reads its weeks at once, so opening a month costs one round trip, not one per week.
    /// A week that fails still says so while the others show.
    @Test func monthReadsItsWeeksTogetherAndKeepsAFailedWeekFailed() async throws {
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let base = RecordingTransport(fallback: FixtureTransport()) { request in
            guard request.routeTemplate == "calendar/events/v1" else { return nil }
            // The first week read is refused; which week that is does not matter.
            let fails = failures.withLock { count in
                defer { count += 1 }
                return count == 0
            }
            return fails ? ReadResponse(status: 403, contentType: "application/json", body: Data("{}".utf8)) : nil
        }
        let network = NetworkLoadTransport(base: base) { $0.routeTemplate == "calendar/events/v1" }
        try await withTestModel(transport: network) { model in
            let calendar = Calendar.current
            let position = NewCalendarPosition(mode: .month, date: WeekSchedule.defaultWeek(), selection: .none)
            let requests = position.weeks(now: WeekSchedule.defaultWeek(), calendar: calendar).map {
                ScheduleWeeks.Request(weekContaining: $0, model: model, calendar: calendar)
            }
            #expect(requests.count >= 4)
            let load = Task { await model.scheduleWeeks.loadCalendar(requests, using: model) }
            await network.waitUntilHeld(requests.count)
            #expect(network.heldCount == requests.count)
            network.releaseHeld()
            await load.value

            let weeks = requests.map { model.scheduleWeeks.week($0, on: .redesignedCalendar) }
            let failed = weeks.filter { if case .failed = $0.state.phase { true } else { false } }
            #expect(failed.count == 1)
            #expect(weeks.filter(\.hasResult).count == requests.count - 1)
        }
    }

    @Test func showsAllDayWeekendColumnOnlyInCalendar() async throws {
        let fixture = try WeekFixture()
        try await withTestModel(transport: fixture.transport(answer: .json(fixture.completePage))) { model in
            let request = ScheduleWeeks.Request(weekContaining: fixture.week, model: model)
            await model.scheduleWeeks.load(request, on: .home, using: model)

            let home = model.scheduleWeeks.week(request, on: .home)
            let calendar = model.scheduleWeeks.week(request, on: .redesignedCalendar)
            #expect(eventIDs(in: home.days) == [1, 2])
            #expect(eventIDs(in: calendar.days) == [1, 2])
            #expect(!home.visibleDays(on: .home).contains { $0.date == fixture.weekend })
            #expect(calendar.visibleDays(on: .redesignedCalendar).contains { $0.date == fixture.weekend })
            #expect(calendar.visibleDays(on: .redesignedCalendar, selectedDay: fixture.weekend).map(\.date) == [fixture.weekend])
        }
    }

    @Test(arguments: [false, true])
    func partialWeekKeepsTheCompleteSavedWeekOnBothSurfaces(returnsAnEvent: Bool) async throws {
        let fixture = try WeekFixture()
        let items = returnsAnEvent ? fixture.seminarJSON : ""
        let partial = #"{"EntityArray":[\#(items)],"Total":2,"CurrentPageIndex":0,"PageSize":100}"#
        try await withTestModel(transport: fixture.transport(answer: .json(partial))) { model in
            let store = try await fixture.save(in: model)
            let request = ScheduleWeeks.Request(weekContaining: fixture.week, model: model)
            await model.scheduleWeeks.load(request, on: .redesignedCalendar, using: model)

            let home = model.scheduleWeeks.week(request, on: .home)
            let calendar = model.scheduleWeeks.week(request, on: .redesignedCalendar)
            #expect(eventIDs(in: home.days) == [1, 2])
            #expect(home.state.lastSuccess == .distantPast)
            #expect(!home.state.isIncomplete)
            #expect(eventIDs(in: calendar.days) == [1, 2])
            #expect(calendar.state.lastSuccess == .distantPast)
            // Calendar says the newest read stopped early; Home shows the saved week as it was.
            #expect(calendar.state.isIncomplete)
            #expect(await store.saved(fixture.collection)?.records == fixture.events)
        }
    }

    @Test func partialWeekShowsOnCalendarWhenNothingCompleteIsSaved() async throws {
        let fixture = try WeekFixture()
        let partial = #"{"EntityArray":[\#(fixture.seminarJSON)],"Total":2,"CurrentPageIndex":0,"PageSize":100}"#
        try await withTestModel(transport: fixture.transport(answer: .json(partial))) { model in
            let request = ScheduleWeeks.Request(weekContaining: fixture.week, model: model)
            await model.scheduleWeeks.load(request, on: .redesignedCalendar, using: model)

            let calendar = model.scheduleWeeks.week(request, on: .redesignedCalendar)
            #expect(eventIDs(in: calendar.days) == [2])
            #expect(calendar.state.isIncomplete)
            #expect(calendar.state.lastSuccess == nil)
        }
    }

    @Test func showsSavedWeekWhileRefreshingAndDiscardsResultsFromThePreviousAccount() async throws {
        let fixture = try WeekFixture()
        let paused = SuspendedOperation()
        let transport = PausedCalendarTransport(paused: paused, response: .json(FixtureResponses.page("", count: 0)))
        try await withTestModel(transport: transport) { model in
            _ = try await fixture.save(in: model)
            let request = ScheduleWeeks.Request(weekContaining: fixture.week, model: model)
            let changed = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking {
                #expect(!model.scheduleWeeks.week(request, on: .redesignedCalendar).hasResult)
            } onChange: {
                changed.withLock { $0 = true }
            }
            let refresh = Task { await model.scheduleWeeks.load(request, on: .redesignedCalendar, using: model) }
            await paused.waitUntilStarted()

            let restoring = model.scheduleWeeks.week(request, on: .redesignedCalendar)
            #expect(changed.withLock { $0 })
            #expect(eventIDs(in: restoring.days) == [1, 2])
            #expect(restoring.state.phase == .loading)

            await model.installVerifiedIdentityForTesting(Person(personId: 2002))
            paused.resume()
            await refresh.value

            let next = ScheduleWeeks.Request(weekContaining: fixture.week, model: model)
            #expect(!model.scheduleWeeks.week(next, on: .redesignedCalendar).hasResult)
            #expect(eventIDs(in: model.scheduleWeeks.week(request, on: .redesignedCalendar).days).isEmpty)
        }
    }

    @Test func leavingCalendarKeepsHomesLoadOfTheSameWeek() async throws {
        let fixture = try WeekFixture()
        let paused = SuspendedOperation()
        let transport = PausedCalendarTransport(paused: paused, response: .json(fixture.completePage))
        try await withTestModel(transport: transport) { model in
            let request = ScheduleWeeks.Request(weekContaining: fixture.week, model: model)
            let home = Task { await model.scheduleWeeks.load(request, on: .home, using: model) }
            await paused.waitUntilStarted()

            // Both surfaces share the in-flight read. Wait for Calendar's own loading state.
            let changed = AsyncStream<Void>.makeStream()
            withObservationTracking {
                _ = model.scheduleWeeks.week(request, on: .redesignedCalendar)
            } onChange: {
                changed.continuation.yield()
                changed.continuation.finish()
            }
            let calendar = Task { await model.scheduleWeeks.load(request, on: .redesignedCalendar, using: model) }
            for await _ in changed.stream { break }

            calendar.cancel()
            await calendar.value
            paused.resume()
            await home.value

            let week = model.scheduleWeeks.week(request, on: .home)
            #expect(eventIDs(in: week.days) == [1, 2])
            #expect(week.state.lastSuccess != nil)
        }
    }

    @Test func homesPartialReadDoesNotReplaceTheCompleteWeekCalendarOpens() async throws {
        let fixture = try WeekFixture()
        let partial = #"{"EntityArray":[\#(fixture.seminarJSON)],"Total":2,"CurrentPageIndex":0,"PageSize":100}"#
        let answer = OSAllocatedUnfairLock(initialState: ReadResponse.json(partial))
        try await withTestModel(transport: fixture.transport { answer.withLock { $0 } }) { model in
            _ = try await fixture.save(in: model)
            let request = ScheduleWeeks.Request(weekContaining: fixture.week, model: model)
            await model.scheduleWeeks.load(request, on: .home, using: model)
            answer.withLock { $0 = .json("{}", status: 400) }
            await model.scheduleWeeks.load(request, on: .redesignedCalendar, using: model)

            #expect(eventIDs(in: model.scheduleWeeks.week(request, on: .home).days) == [1, 2])
            #expect(eventIDs(in: model.scheduleWeeks.week(request, on: .redesignedCalendar).days) == [1, 2])
        }
    }

    /// Once the plans are read, Home opens on the next lecture's week and looks back at this one. The two change places,
    /// and neither may be dropped between the two reads: Home then went back and forth, and could stay on "Loading".
    @Test func homesTwoWeeksChangePlacesWithoutLosingOne() async throws {
        let fixture = try WeekFixture()
        try await withTestModel(transport: fixture.transport(answer: .json(fixture.completePage))) { model in
            let weeks = model.scheduleWeeks
            let this = ScheduleWeeks.Request(weekContaining: fixture.week, model: model)
            let next = ScheduleWeeks.Request(weekContaining: fixture.week.addingTimeInterval(8 * 86_400), model: model)
            try #require(this != next)
            await weeks.load(this, on: .home, beside: [(this, .home), (next, .homeLookAhead)], using: model)
            await weeks.load(next, on: .homeLookAhead, beside: [(this, .home), (next, .homeLookAhead)], using: model)

            await weeks.load(next, on: .home, beside: [(next, .home), (this, .homeLookAhead)], using: model)
            #expect(weeks.week(this, on: .homeLookAhead).hasResult && weeks.week(next, on: .home).hasResult)
            await weeks.load(this, on: .homeLookAhead, beside: [(next, .home), (this, .homeLookAhead)], using: model)
            #expect(weeks.week(this, on: .homeLookAhead).hasResult && weeks.week(next, on: .home).hasResult)
        }
    }

    @Test func homeShowsLoadingAfterCalendarLeavesAnUnsavedWeek() async throws {
        let fixture = try WeekFixture()
        let paused = SuspendedOperation()
        let transport = PausedCalendarTransport(paused: paused, response: .json(fixture.completePage))
        try await withTestModel(transport: transport) { model in
            let request = ScheduleWeeks.Request(weekContaining: fixture.week, model: model)
            let calendar = Task { await model.scheduleWeeks.load(request, on: .redesignedCalendar, using: model) }
            await paused.waitUntilStarted()
            calendar.cancel()
            paused.resume()
            await calendar.value

            #expect(model.scheduleWeeks.week(request, on: .home).state.phase == .loading)
        }
    }

    private func eventIDs(in days: [ScheduleDay]) -> [Int] {
        days.flatMap(\.blocks).map(\.event.eventId).sorted()
    }
}

@MainActor
private struct WeekFixture {
    let week: Date
    let weekend: Date
    let collection: SnapshotCollection<CalendarEvent>
    let events: [CalendarEvent]
    let completePage: String
    let seminarJSON: String

    init() throws {
        let calendar = Calendar.current
        let week = WeekSchedule.defaultWeek()
        self.week = week
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: week) }
        let weekend = try #require(days.first(where: calendar.isDateInWeekend))
        self.weekend = weekend
        let nextDay = try #require(calendar.date(byAdding: .day, value: 1, to: weekend))
        let weekday = try #require(days.last { !calendar.isDateInWeekend($0) })
        let start = weekday.addingTimeInterval(12 * 3600)
        let end = start.addingTimeInterval(3600)
        events = [
            CalendarEvent(eventId: 1, title: "Open day", fromDate: weekend, toDate: nextDay),
            CalendarEvent(eventId: 2, title: "Seminar", fromDate: start, toDate: end)
        ]
        let seminar = #"{"EventId":2,"EventTitle":"Seminar","FromDate":"\#(start.ISO8601Format())","ToDate":"\#(end.ISO8601Format())"}"#
        seminarJSON = seminar
        completePage = FixtureResponses.page("""
            {"EventId":1,"EventTitle":"Open day","FromDate":"\(weekend.ISO8601Format())","ToDate":"\(nextDay.ISO8601Format())"},
            \(seminar)
            """, count: 2)
        collection = try #require(SnapshotCollection.weekEvents(containing: week))
    }

    func transport(answer: ReadResponse) -> RecordingTransport {
        transport { answer }
    }

    func transport(answer: @escaping @Sendable () -> ReadResponse) -> RecordingTransport {
        RecordingTransport(fallback: FixtureTransport()) { request in
            request.routeTemplate == "calendar/events/v1" ? answer() : nil
        }
    }

    func save(in model: AppModel) async throws -> SnapshotStore {
        let store = try #require(model.account?.snapshots)
        try await store.save(events, collection: collection.key, coverage: .complete, checkpoint: nil, at: .distantPast)
        return store
    }
}

private struct PausedCalendarTransport: ReadTransport {
    let paused: SuspendedOperation
    let response: ReadResponse

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        guard request.routeTemplate == "calendar/events/v1" else { return try await FixtureTransport().send(request) }
        await paused.pause()
        return response
    }
}
