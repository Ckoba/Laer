import Foundation
import LaerCore
import LaerFixtures
import Testing
@testable import Laer

@Suite(.serialized)
@MainActor
struct HomeContentSpecTests {
    private let content = HomeContent()

    @Test func dueShowsOnlyDatedWorkFromActiveCoursesInTheHomeWindow() async throws {
        try await withTestModel(transport: HomeFixtures(.stress)) { model in
            await model.refreshCourses()
            await model.refreshStarred()
            await model.loadTasks()
            let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
            let tiles = content.tiles(in: model, days: [], threads: HomeContent.messageThreads(), now: now, hasLoaded: true)

            #expect(tiles.due.overdue.map(\.taskId) == [803])
            #expect(tiles.dueItems.map(\.taskId) == [803])
            #expect(tiles.shows(.due))
        }
    }

    @Test func schedulePreviewKeepsOngoingAndFutureTimedBlocksInStartOrder() async throws {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        try await withTestModel(transport: HomeFixtures(.empty, scheduleAt: now)) { model in
            let result = await model.loadWeekEvents(weekContaining: now)
            guard case .loaded(let events, true) = result else {
                Issue.record("Expected a complete fixture week")
                return
            }
            let days = WeekSchedule.days(events: events, weekContaining: now, calendar: .current)
            let tiles = content.tiles(in: model, days: days, threads: HomeContent.messageThreads(), now: now, hasLoaded: true)

            #expect(tiles.schedule.map(\.event.eventId) == [3, 2])
            #expect(ScheduleWeek.preview(from: tiles.schedule, now: now).map(\.event.eventId) == [3, 2])
            #expect(tiles.shows(.schedule))
        }
    }

    @Test func messagesUseTheFirstTenThreadsAndTheServerUnreadTotal() async throws {
        try await withTestModel(transport: HomeFixtures(.stress)) { model in
            await model.refreshUnreadThreadCount()
            let threads = HomeContent.messageThreads()
            await threads.load(using: model)
            let tiles = content.tiles(in: model, days: [], threads: threads, now: Date(), hasLoaded: true)

            #expect(threads.records.count == 30)
            #expect(tiles.messages.map(\.threadId) == Array(400..<410))
            #expect(tiles.messages.filter(\.isUnread).map(\.threadId) == [400, 403, 406, 409])
            #expect(tiles.messages.first?.place.hasPrefix("A conversation with a very long name") == true)
            #expect(tiles.messages.first?.senderName == "Robin Example")
            #expect(tiles.unreadCount == 10)
            #expect(tiles.latestMessage?.threadId == 400)
            #expect(tiles.messageColumns.left.map(\.threadId) == [400, 403, 406, 409])
            #expect(tiles.messageColumns.right.map(\.threadId) == [401, 402, 404, 405])
            #expect(tiles.shows(.messages))
        }
    }

    @Test func updatesKeepTheSixNewestAcrossActiveCourses() async throws {
        try await withTestModel(transport: HomeFixtures(.showcase)) { model in
            await model.refreshCourses()
            await model.refreshStarred()
            await model.loadActiveUpdates()
            let tiles = content.tiles(in: model, days: [], threads: HomeContent.messageThreads(), now: Date(), hasLoaded: true)

            #expect(tiles.updates.count == 6)
            #expect(tiles.updates.allSatisfy { $0.update.notificationId == $0.course.courseId * 100 + 1 })
            #expect(Set(tiles.updates.map(\.course.courseId)).count == 6)
            #expect(tiles.shows(.updates))
        }
    }

    @Test func plansExcludeEndedLecturesAndKeepTheNextTwentyFourInOrder() async throws {
        try await withTestModel(transport: HomeFixtures(.showcase)) { model in
            await model.refreshCourses()
            await model.refreshStarred()
            await model.loadActivePlans()
            let tiles = content.tiles(in: model, days: [], threads: HomeContent.messageThreads(), now: Date(), hasLoaded: true)

            #expect(tiles.lectures.count == 24)
            #expect(tiles.lectures.map { $0.plan.planId % 10 } == Array(repeating: 1, count: 8)
                + Array(repeating: 2, count: 8) + Array(repeating: 5, count: 8))
            #expect(tiles.lectures.first?.readings.count == 2)
            #expect(tiles.lecturesThisWeek.map { $0.plan.planId % 10 } == [1, 1, 1])
            #expect(tiles.secondaryLectures == tiles.lecturesThisWeek)
            #expect(tiles.emptyLectures == nil)
            #expect(tiles.shows(.plans))
        }
    }

    @Test func nextLecturesRankAcrossCoursesAndKeepSourceOrderForTies() async throws {
        let now = try Date("2030-03-14T14:00:00Z", strategy: .iso8601)
        let earlier = now.addingTimeInterval(-3600)
        let later = now.addingTimeInterval(3600)
        let records = [
            "11": FixtureResponses.plansPage([
                FixturePlans.plan(id: 1, start: nil, stop: nil),
                FixturePlans.plan(id: 2, start: earlier, stop: earlier),
                FixturePlans.plan(id: 3, start: nil, stop: later),
                FixturePlans.plan(id: 4, start: later, stop: nil),
            ]),
            "12": FixtureResponses.plansPage([
                FixturePlans.plan(id: 5, start: earlier, stop: now, resources: [(1, "Reading.pdf")]),
                FixturePlans.plan(id: 6, start: later, stop: nil),
            ]),
            "13": FixtureResponses.plansPage([
                FixturePlans.plan(id: 7, start: earlier, stop: later),
            ]),
        ]
        let transport = RecordingTransport(fallback: FixtureTransport()) { request in
            guard request.routeTemplate == "course/{id}/plans/all/v1",
                  let course = request.path.split(separator: "/").dropLast(3).last else { return nil }
            return records[String(course)].map { .json($0) }
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            model.starredIds = [11, 12]
            await model.loadActivePlans()
            await model.loadPlans(courseId: 13)
            #expect(model.plans[13]?.map(\.planId) == [7])
            let next = model.upcomingLectures(now: now)
            #expect(next.map(\.id) == [5, 3])
            #expect(next.map { $0.course.courseId } == [12, 11])
            #expect(next.map(\.start) == [earlier, later])
            #expect(next.first?.readings.map(\.title) == ["Reading.pdf"])
            #expect(model.upcomingLectures(limit: 4, now: now).map(\.id) == [5, 3, 4, 6])
            #expect(model.upcomingLectures(limit: 0, now: now).isEmpty)

            let plans = try #require(model.plans[11])
            let undated = try #require(plans.first { $0.planId == 1 })
            let ended = try #require(plans.first { $0.planId == 2 })
            let stopOnly = try #require(plans.first { $0.planId == 3 })
            let startOnly = try #require(plans.first { $0.planId == 4 })
            #expect(StudyDates.lecture(undated, now: now, timeZone: model.profileTimeZone) == nil)
            #expect(StudyDates.lecture(ended, now: now, timeZone: model.profileTimeZone) == String(localized: "Ended"))
            #expect(StudyDates.lecture(stopOnly, now: later, timeZone: model.profileTimeZone) == String(localized: "Now"))
            let laterLabel = StudyDates.lecture(startOnly, now: later.addingTimeInterval(60), timeZone: model.profileTimeZone)
            #expect(laterLabel != nil && laterLabel != String(localized: "Ended"))
        }
    }

    /// The profile's zone in the fixtures is never the Mac's, so the school's midnight is another hour here.
    @Test func aWholeDayAtTheSchoolIsNextFromMidnightOnTheMac() async throws {
        let zone = FixtureResponses.profileTimeZone
        var school = Calendar(identifier: .gregorian)
        school.timeZone = zone
        let there = try #require(school.date(from: DateComponents(year: 2026, month: 11, day: 10)))
        let here = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 10)))
        try #require(there != here)
        let lastHour = here.addingTimeInterval(-3600)
        let body = FixtureResponses.plansPage([
            FixturePlans.plan(id: 1, title: "Reading day", start: there, stop: there.addingTimeInterval(24 * 3600 - 60), in: zone),
            FixturePlans.plan(id: 2, title: "Evening lecture", start: lastHour, stop: here, in: zone),
        ])
        let transport = RecordingTransport(fallback: FixtureTransport()) { request in
            request.routeTemplate == "course/{id}/plans/all/v1" && request.path.contains("/11/") ? .json(body) : nil
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            model.starredIds = [11]
            await model.loadPlans(courseId: 11)
            let next = model.upcomingLectures(now: here.addingTimeInterval(-2 * 3600))
            #expect(next.map(\.id) == [2, 1])
            #expect(next.last?.start == here)
        }
    }

    @Test func profileMidnightPlanShowsDayNotRelativeTimeOnMacInAnotherZone() async throws {
        let zone = FixtureResponses.profileTimeZone
        var profileCalendar = Calendar(identifier: .gregorian)
        profileCalendar.timeZone = zone
        let midnight = try #require(profileCalendar.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 0, minute: 0)))
        try #require(zone.secondsFromGMT(for: midnight) != TimeZone.current.secondsFromGMT(for: midnight))
        try #require(midnight != Calendar.current.startOfDay(for: midnight))

        let macMidnight = Calendar.current.startOfDay(for: midnight)
        try #require(macMidnight != profileCalendar.startOfDay(for: macMidnight))

        let now = midnight.addingTimeInterval(-36 * 3600)
        let body = FixtureResponses.plansPage([
            FixturePlans.plan(id: 901, title: "Date-only lecture", start: midnight, stop: nil, in: zone),
            FixturePlans.plan(id: 902, title: "Timed lecture at Mac midnight", start: macMidnight, stop: nil, in: zone),
            FixturePlans.plan(id: 903, title: "Timed lecture at profile midnight", start: midnight, stop: midnight.addingTimeInterval(3600), in: zone),
        ])
        let plans = try await ItslearningClient(
            transport: RecordingTransport(routes: ["course/{id}/plans/all/v1": body]),
            profileTimeZone: zone
        ).plans(courseId: 11).items
        let dateOnly = try #require(plans.first { $0.planId == 901 })
        let timed = try #require(plans.first { $0.planId == 902 })
        let timedAtProfileMidnight = try #require(plans.first { $0.planId == 903 })

        var displayCalendar = Calendar.current
        displayCalendar.timeZone = zone
        let expectedDay = midnight.formatted(
            Date.FormatStyle(calendar: displayCalendar, timeZone: zone)
                .weekday(.abbreviated).day().month(.abbreviated)
        )
        let label = StudyDates.lecture(dateOnly, now: now, timeZone: zone)
        #expect(label == expectedDay)
        #expect(label != StudyDates.relative(midnight, now: now))
        #expect(StudyDates.lecture(timed, now: now, timeZone: zone) == StudyDates.relative(macMidnight, now: now))
        #expect(StudyDates.lecture(timedAtProfileMidnight, now: now, timeZone: zone) == StudyDates.relative(midnight, now: now))
    }

    @Test func examsRequireAnAddressAndShowMatchesLoadingOrFailure() async throws {
        try await withTestModel(transport: HomeFixtures(.empty)) { model in
            let defaults = UserDefaults.standard
            let domain = UserDefaults.argumentDomain
            let original = defaults.volatileDomain(forName: domain)
            defaults.removeVolatileDomain(forName: domain)
            defer {
                defaults.removeVolatileDomain(forName: domain)
                defaults.setVolatileDomain(original, forName: domain)
            }
            let threads = HomeContent.messageThreads()
            @MainActor func tiles() -> HomeContent.Tiles {
                content.tiles(in: model, days: [], threads: threads, now: Date(), hasLoaded: true)
            }

            let match = ExamPlanMatch(courseId: 21, courseTitle: "Example Course", pages: [0, 2])
            model.examPlan.matches = [match]
            #expect(!tiles().shows(.exams), "No exam plan address, no Exams tile")
            var arguments = original
            arguments["examPlanAddress"] = "https://example.itslearning.com/exams.pdf"
            defaults.setVolatileDomain(arguments, forName: domain)

            #expect(tiles().shows(.exams))
            #expect(tiles().exams.matches == [match])
            model.examPlan = ExamPlanState()
            #expect(tiles().shows(.exams))
            model.examPlan.phase = .loading
            #expect(tiles().shows(.exams))
            model.examPlan.fileURL = URL(filePath: "ExamPlan.pdf")
            #expect(tiles().shows(.exams), "A placed Exams tile with no matches says so rather than disappearing")
            model.examPlan.phase = .failed("Fixture failed")
            #expect(tiles().shows(.exams))
            #expect(tiles().exams.phase == .failed("Fixture failed"))
        }
    }

    @Test func emptyAndExpiredSessionsHaveDifferentTileVisibility() async throws {
        try await withTestModel(transport: HomeFixtures(.empty)) { model in
            await model.refreshCourses()
            await model.loadTasks()
            let threads = HomeContent.messageThreads()
            await threads.load(using: model)
            let tiles = content.tiles(in: model, days: [], threads: threads, now: Date(), hasLoaded: true)

            #expect(!tiles.hasSessionNotice)
            #expect(tiles.dueItems.isEmpty && tiles.schedule.isEmpty && tiles.messages.isEmpty)
            #expect(tiles.updates.isEmpty && tiles.lectures.isEmpty && tiles.exams.matches.isEmpty)
            // Every placed tile shows, empty or not, so edit mode never adds one.
            #expect(HomeBlock.allCases.filter { tiles.shows($0) } == [.due, .schedule, .updates, .messages, .plans])
            #expect(tiles.emptyLectures?.message == "No active courses")
            #expect(tiles.emptyLectures?.state.lastSuccess != nil)
            #expect(tiles.messagesState.lastSuccess != nil)
            #expect(tiles.dueState.lastSuccess != nil)
        }

        try await withTestModel(transport: FixtureTransport(isSignedOut: { true })) { model in
            await model.refreshCourses()
            let tiles = content.tiles(in: model, days: [], threads: HomeContent.messageThreads(), now: Date(), hasLoaded: true)

            #expect(model.sessionNotice == "Your session has ended.")
            #expect(tiles.hasSessionNotice)
            // Nothing saved and nothing to read: no tile shows, in or out of edit mode.
            #expect(HomeBlock.allCases.allSatisfy { !tiles.shows($0) })
        }
    }
}

private struct HomeFixtures: ReadTransport {
    enum Account { case empty, showcase, stress }

    let account: Account
    let scheduleAt: Date?

    init(_ account: Account, scheduleAt: Date? = nil) {
        self.account = account
        self.scheduleAt = scheduleAt
    }

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        let body: String?
        if account == .empty {
            switch request.routeTemplate {
            case "calendar/events/v1":
                body = scheduleAt.map(Self.schedule) ?? FixtureResponses.page("", count: 0)
            case "courses/v4", "courses/cards/starred/v1", "tasks/v1":
                body = FixtureResponses.page("", count: 0)
            case "instantmessages/messagethreads/v4":
                body = #"{"Threads":{"EntityArray":[],"Total":0},"HasMore":false}"#
            case "instantmessages/messagethreads/unread/count/v1":
                body = "0"
            default:
                body = nil
            }
        } else {
            let responses = FixtureResponses(showcase: account == .showcase, stress: account == .stress)
            body = responses.readBody(for: request)
        }
        guard let body else { return try await FixtureTransport().send(request) }
        return ReadResponse(status: 200, contentType: "application/json", body: Data(body.utf8))
    }

    private static func schedule(at now: Date) -> String {
        let day = Calendar.current.dateInterval(of: .day, for: now)!
        let events: [(Int, Date, Date)] = [
            (1, day.start, day.end),
            (2, now.addingTimeInterval(3600), now.addingTimeInterval(7200)),
            (3, now.addingTimeInterval(-1800), now.addingTimeInterval(1800)),
            (4, now.addingTimeInterval(-7200), now),
        ]
        let rows = events.map { id, start, end in
            #"{"EventId":\#(id),"EventTitle":"Example event","FromDate":"\#(start.ISO8601Format())","ToDate":"\#(end.ISO8601Format())"}"#
        }
        return FixtureResponses.page(rows.joined(separator: ","), count: rows.count)
    }
}
