import AppKit
import Foundation
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

@Suite(.serialized)
@MainActor
struct HomeContentSpecTests {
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
            await model.courses.refresh()
            model.courses.starred = [11, 12]
            await model.content.loadActivePlans()
            await model.content.loadPlans(courseId: 13)
            #expect(model.content.plans[13]?.map(\.planId) == [7])
            let next = model.content.upcomingLectures(now: now)
            #expect(next.map(\.id) == [5, 3])
            #expect(next.map { $0.course.courseId } == [12, 11])
            #expect(next.map(\.start) == [earlier, later])
            #expect(next.first?.readings.map(\.title) == ["Reading.pdf"])
            #expect(model.content.upcomingLectures(limit: 4, now: now).map(\.id) == [5, 3, 4, 6])
            #expect(model.content.upcomingLectures(limit: 0, now: now).isEmpty)

            let plans = try #require(model.content.plans[11])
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
            await model.courses.refresh()
            model.courses.starred = [11]
            await model.content.loadPlans(courseId: 11)
            let next = model.content.upcomingLectures(now: here.addingTimeInterval(-2 * 3600))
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

    /// Home asks for the exam plan while the first course list is still on its way.
    @Test func aSavedExamPlanIsMatchedAgainWhenTheCoursesChange() async throws {
        let courses = try await ItslearningClient(transport: FixtureTransport()).allCourses().items
        let named = courses.filter { [11, 12].contains($0.courseId) }.map(\.shortTitle)
        try #require(named.count == 2)

        try await withTestModel { model in
            let school = try #require(model.account?.school)
            school.examPlanAddress = "https://example.itslearning.com/exams.pdf"
            try readerFindFixture(pages: 2, landscape: true, slideCitations: named).write(to: school.examPlanFile)
            try #require(model.courses.all.isEmpty)
            await school.loadExamPlan(using: model)
            try #require(school.examPlan.fileURL != nil)
            #expect(school.examPlan.matches.isEmpty)

            await model.courses.refresh()
            model.courses.starred = [11]
            await school.loadExamPlan(using: model)
            #expect(school.examPlan.matches.map(\.courseId) == [11])
            #expect(school.examPlan.matches.first?.pages == [0])

            model.courses.starred = [11, 12]
            await school.loadExamPlan(using: model)
            #expect(Set(school.examPlan.matches.map(\.courseId)) == [11, 12])
        }
    }

    /// A reply can be cut off on the way, or be a PDF in name only.
    @Test func aBrokenExamPlanNeverReplacesTheSavedOne() async throws {
        let address = "https://example.itslearning.com/exams.pdf"
        StubNetwork.reset()
        URLProtocol.registerClass(StubNetwork.self)
        defer { URLProtocol.unregisterClass(StubNetwork.self) }

        try await withTestModel { model in
            let school = try #require(model.account?.school)
            school.examPlanAddress = address
            let saved = readerFindFixture(pages: 2)
            try saved.write(to: school.examPlanFile)
            StubNetwork.route(address, .file(Data("%PDF-1.7 cut off".utf8), type: "application/pdf"))
            await school.loadExamPlan(using: model, force: true)
            #expect(try Data(contentsOf: school.examPlanFile) == saved)
            #expect(school.examPlan.phase == .failed("Showing the saved copy. The update failed."))

            let newer = readerFindFixture(pages: 3)
            StubNetwork.route(address, .file(newer, type: "application/pdf"))
            await school.loadExamPlan(using: model, force: true)
            #expect(try Data(contentsOf: school.examPlanFile) == newer)
            #expect(school.examPlan.phase == .idle)
        }
    }

    /// The new plan is saved at the old one's address on disk, so nothing told the open tab.
    @Test func anOpenExamPlanShowsTheNewOneOnTheSamePage() async throws {
        let address = "https://example.itslearning.com/exams.pdf"
        StubNetwork.reset()
        URLProtocol.registerClass(StubNetwork.self)
        defer { URLProtocol.unregisterClass(StubNetwork.self) }

        try await withTestModel { model in
            let school = try #require(model.account?.school)
            school.examPlanAddress = address
            @MainActor func fetch(_ plan: Data) async {
                StubNetwork.route(address, .file(plan, type: "application/pdf"))
                await school.loadExamPlan(using: model, force: true)
            }
            await fetch(readerFindFixture(pages: 4))
            model.openExamPlan()
            let host = NSHostingView(rootView: FileViewerHost().environment(model).environment(model.navigation))
            let window = unshownWindow(host, 600, 500, .borderless)
            defer { window.contentView = nil }
            @MainActor func shown() -> PDFController? {
                host.layoutSubtreeIfNeeded()
                return PDFControllers.controller(for: school.examPlanFile)
            }
            await waitUntil { shown()?.pageCount == 4 }
            let first = try #require(shown())
            first.go(toPage: 2)
            await waitUntil { shown()?.pageIndex == 2 }
            try #require(first.pageIndex == 2)

            let newer = readerFindFixture(pages: 6)
            await fetch(newer)
            await waitUntil { shown()?.pageCount == 6 && shown()?.pageIndex == 2 }
            #expect(shown()?.pageCount == 6 && shown()?.pageIndex == 2)
            #expect(model.reader.tabs.count == 1)

            // Asked for again, and fetched again without a change, it stays as it is.
            let second = shown()
            model.openExamPlan()
            await fetch(newer)
            for _ in 0..<20 { _ = shown(); await Task.yield() }
            #expect(shown() === second && second?.pageIndex == 2)
        }
    }

    @Test func choosingTheSameExamPageAgainAsksForItAgain() async throws {
        try await withTestModel { model in
            model.account?.school.examPlan.fileURL = URL(filePath: "ExamPlan.pdf")
            model.openExamPlan(page: 5)
            let first = try #require(model.reader.item)
            model.openExamPlan(page: 5)
            #expect(model.reader.item?.startPage == 5)
            #expect(model.reader.item?.pageRequest != first.pageRequest)
        }
    }

    /// The profile's zone in the fixtures is never the Mac's.
    @Test func aWeekLongPlanKeepsTheSchoolsDatesOnAMacInAnotherZone() async throws {
        let zone = FixtureResponses.profileTimeZone
        var school = Calendar(identifier: .gregorian)
        school.timeZone = zone
        func day(_ day: Int, _ hour: Int, _ minute: Int, in calendar: Calendar) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute)))
        }
        let start = try day(5, 0, 0, in: school)
        let body = FixtureResponses.plansPage([
            FixturePlans.plan(id: 1, title: "Reading week", start: start, stop: try day(9, 23, 59, in: school), in: zone),
        ])
        let plan = try #require(try await ItslearningClient(
            transport: RecordingTransport(routes: ["course/{id}/plans/all/v1": body]), profileTimeZone: zone
        ).plans(courseId: 11).items.first)
        let now = start.addingTimeInterval(-3 * 24 * 3600)
        let expected = StudyDates.weekRange(try day(5, 0, 0, in: .current), try day(9, 23, 59, in: .current), now: now)
        #expect(StudyDates.lecture(plan, now: now, timeZone: zone) == expected)
    }
}
