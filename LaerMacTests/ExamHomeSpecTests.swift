import AppKit
import Foundation
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// Home once teaching is over: the lecture read last instead of the next, and a room that stays booked is no lecture.
@MainActor
struct ExamHomeSpecTests {
    private func withSemester(
        _ phase: SemesterFixtures.Phase, questionsIn days: Int? = nil, _ body: (AppModel) async throws -> Void
    ) async throws {
        let transport = FixtureWorld(FixtureResponses(semester: SemesterFixtures(phase: phase, questionsIn: days)))
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            for course in model.activeCourses { await model.loadPlans(courseId: course.courseId) }
            try await body(model)
        }
    }

    private func booking(in model: AppModel, weeksAhead: Int) async throws -> CalendarEvent {
        let week = try #require(Calendar.current.date(byAdding: .day, value: 7 * weeksAhead, to: Date()))
        return try #require(await model.events(weekContaining: week).first { $0.eventId == 31_990 })
    }

    @Test func aRoomStillBookedInTheExamsIsAPlainBooking() async throws {
        try await withSemester(.exams) { model in
            #expect(model.upcomingLectures().isEmpty)
            #expect(model.upcomingPlansState.lastSuccess != nil)
            let booking = try await booking(in: model, weeksAhead: 1)
            #expect(model.isPlainBooking(booking, courseId: 31))
            // A course whose plans were never read can't say that teaching has ended.
            #expect(!model.isPlainBooking(booking, courseId: 35))
        }
    }

    @Test func anEntryWithoutAPlanDuringTeachingIsStillALecture() async throws {
        try await withSemester(.teaching) { model in
            #expect(!model.upcomingLectures().isEmpty)
            let booking = try await booking(in: model, weeksAhead: 1)
            #expect(!model.isPlainBooking(booking, courseId: 31))
        }
    }

    /// The booking seen on a real account: days after the last plan, well inside the gap that still counts as
    /// teaching, and already over.
    @Test func anEndedBookingAfterTheLastPlanLeavesTheWeekEmpty() async throws {
        try await withSemester(.exams) { model in
            let day: TimeInterval = 24 * 3600
            let lastPlan = try #require(model.plans[31]?.compactMap { $0.stop ?? $0.start }.max())
            var booking = try await booking(in: model, weeksAhead: 1)
            booking.fromDate = lastPlan.addingTimeInterval(5 * day)
            booking.toDate = lastPlan.addingTimeInterval(5 * day + 7200)
            let planned = try #require(await model.events(weekContaining: lastPlan).first {
                if case .plan = model.planMatch(for: $0, courseId: 31) { true } else { false }
            })
            @MainActor func week(_ events: [CalendarEvent], at date: Date) -> ScheduleWeek {
                ScheduleWeek(start: date, days: WeekSchedule.days(events: events, weekContaining: date, calendar: .current),
                             state: CollectionState(), hasResult: true)
            }
            @MainActor func shown(_ week: ScheduleWeek, now: Date) -> Int {
                model.withoutLeftovers(week, now: now).days.flatMap(\.blocks).count
            }
            let alone = week([booking], at: booking.fromDate!)
            #expect(shown(alone, now: lastPlan.addingTimeInterval(6 * day)) == 0)
            #expect(shown(alone, now: lastPlan.addingTimeInterval(4 * day)) == 1, "a booking still ahead stays")
            // Weeks after the last plan it may be the exam itself, which has no plan either.
            booking.fromDate = lastPlan.addingTimeInterval(40 * day)
            booking.toDate = lastPlan.addingTimeInterval(40 * day + 7200)
            let exam = week([booking], at: booking.fromDate!)
            #expect(shown(exam, now: lastPlan.addingTimeInterval(38 * day)) == 1)
            #expect(shown(exam, now: lastPlan.addingTimeInterval(41 * day)) == 0)
            var sameWeek = booking
            sameWeek.fromDate = planned.fromDate!.addingTimeInterval(day)
            sameWeek.toDate = planned.toDate!.addingTimeInterval(day)
            let mixed = week([planned, sameWeek], at: planned.fromDate!)
            #expect(shown(mixed, now: lastPlan.addingTimeInterval(20 * day)) == 2, "a planned lecture keeps the week")
        }
    }

    /// With nothing real in the week, Home shows the course read last with its lecture, and no empty week. Choosing
    /// another course swaps the page under the same row of courses.
    @Test func homeShowsTheCourseReadLast() async throws {
        try await withSemester(.exams) { model in
            let plans = try #require(model.plans[31]).filter { ($0.elements?.count ?? 0) > 1 }
            let read = try #require(plans.first), other = try #require(plans.last)
            func opened(_ plan: PlanPreview, _ age: TimeInterval) throws -> RecentFile {
                RecentFile(resource: Resource(planElement: try #require(plan.elements?.first), courseId: 31),
                           openedAt: Date(timeIntervalSinceNow: -age))
            }
            model.recentFiles = [try opened(read, 60), try opened(other, 3600)]
            let home = HostedHome(model: model)
            defer { home.close() }
            let title = try #require(read.name)
            try await home.settle { home.shows(title) }
            #expect(home.shows(title))
            #expect(!home.shows(String(localized: "Next week")), "the empty week is still drawn")
            let before = try #require(home.frame("home.desk.course.32"))
            model.studyCoursePick = (32, Date())
            try await home.settle { !home.shows(title) }
            #expect(!home.shows(title), "the first course's lecture is still there")
            #expect(home.frame("home.desk.course.32") == before, "the clicked course moved")
            let exam = Date(timeIntervalSinceNow: 9 * 86_400)
            model.setExamDay(exam, courseId: 32, calendar: .current)
            let day = exam.formatted(.dateTime.day().month(.abbreviated))
            try await home.settle { home.shows(day) }
            #expect(home.shows(day), "the exam date does not reach its course")
        }
    }

    /// One question session two weeks into the exams is no return to teaching: it is named first, whichever course is
    /// showing, and the course being read stays. A session next week is ordinary teaching.
    @Test(arguments: [(days: 14, isTeaching: false), (days: 5, isTeaching: true)])
    func aLoneSessionInTheExamsKeepsTheCourse(days: Int, isTeaching: Bool) async throws {
        try await withSemester(.exams, questionsIn: days) { model in
            let read = try #require(model.plans[31]?.first { ($0.elements?.count ?? 0) > 1 })
            model.recentFiles = [RecentFile(resource: Resource(planElement: try #require(read.elements?.first), courseId: 31), openedAt: Date())]
            let home = HostedHome(model: model)
            defer { home.close() }
            try await home.settle { home.shows("Questions before the exam") }
            #expect(home.shows("Questions before the exam"))
            #expect(home.shows(try #require(read.name)) == !isTeaching)
            #expect((home.frame("home.desk.next.plan.33900") != nil) == !isTeaching)
        }
    }

    /// An exam tomorrow in a course with nothing in it is no reason to open Home on an empty page.
    @Test func aCourseWithNothingInItIsNotChosen() async throws {
        try await withSemester(.exams) { model in
            let empty = try #require(model.activeCourses.first { $0.courseId == 35 })
            let read = try #require(model.plans[31]?.first { ($0.elements?.count ?? 0) > 1 })
            model.recentFiles = [RecentFile(resource: Resource(planElement: try #require(read.elements?.first), courseId: 31), openedAt: Date())]
            model.setExamDay(Date(timeIntervalSinceNow: 86_400), courseId: 35, calendar: .current)
            let home = HostedHome(model: model)
            defer { home.close() }
            let title = try #require(read.name)
            try await home.settle { home.shows(title) }
            #expect(home.shows(title))
            model.studyCoursePick = (35, Date())
            try await home.settle { home.shows("No plans or files yet") }
            #expect(home.shows(empty.shortTitle), "it can still be opened by hand")
            model.studyCoursePick = (999, Date())
            try await home.settle { home.shows(title) }
            #expect(home.shows(title), "a chosen course that is gone leaves the choice to Laer")
        }
    }

    /// The page turned to right before quitting or signing out is kept, and so is a log Laer cannot read.
    @Test func theStudyLogSurvivesSigningOutAndDamage() async throws {
        try await withSemester(.exams) { model in
            let file = Resource(elementId: 1, elementType: "LearningToolElement", title: "Lecture 1.pdf", courseId: 31)
            let url = try #require(model.studyLogURL)
            model.studyLog.read(file.id, page: 4, of: 9, at: Date())
            model.saveStudyLog(after: .seconds(60))
            model.flushStudyLog()
            model.studyLog = StudyLog()
            model.loadStudyLog()
            #expect(model.studyLog.positions[file.id]?.page == 4)

            // One entry of the file is damaged: the rest is back at once, saved again, and the file kept aside.
            let damaged = Data(#"{"opens": [7], "examDays": {"31": {"year": 2027, "month": 1, "day": 6}}}"#.utf8)
            try damaged.write(to: url)
            model.loadStudyLog()
            model.flushStudyLog()
            #expect(model.examDays[31]?.month == 1)
            #expect(try JSONDecoder().decode(StudyLog.self, from: Data(contentsOf: url)).examDays[31]?.day == 6)
            let kept = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
                .contains { (try? Data(contentsOf: $0)) == damaged }
            #expect(kept)
        }
    }

    /// An exam date that could not be written is not taken for saved: it waits, and goes to the file once it can.
    @Test func anExamDateThatCouldNotBeSavedIsKeptForTheNextTry() async throws {
        try await withSemester(.exams) { model in
            let url = try #require(model.studyLogURL)
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url.appending(path: "in the way"), withIntermediateDirectories: true)
            model.setExamDay(Date(timeIntervalSince1970: 1_799_236_800), courseId: 31, calendar: .current)
            model.flushStudyLog()
            #expect(model.studyLogSaveFailed)
            try FileManager.default.removeItem(at: url)
            model.flushStudyLog()
            #expect(!model.studyLogSaveFailed)
            let saved = try JSONDecoder().decode(StudyLog.self, from: Data(contentsOf: url))
            #expect(saved.examDays[31] != nil)
            #expect(saved.examDays[31] == model.examDays[31])
        }
    }

    /// The calendar in the exam date popover saves the day that is clicked, and the day the arrow keys reach.
    @Test @MainActor func aDayPickedInTheCalendarIsTheExamsDate() throws {
        final class Picked { var days: [Date?] = [] }
        let picked = Picked(), calendar = Calendar.current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)))
        let host = NSHostingView(rootView: NewHomeDeskDatePopover(course: Course(courseId: 1, title: "Course"), exam: nil, now: now) {
            picked.days.append($0)
        })
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 220, height: 260), styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        func picker(in view: NSView) -> NSDatePicker? {
            view as? NSDatePicker ?? view.subviews.lazy.compactMap { picker(in: $0) }.first
        }
        let month = try #require(picker(in: host))
        window.makeFirstResponder(month)
        month.keyDown(with: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125
        )))
        #expect(picked.days.map { $0.map { calendar.component(.day, from: $0) } } == [16], "the arrow keys move the day without saving it")
        month.dateValue = try #require(calendar.date(byAdding: .day, value: 12, to: now))
        month.sendAction(month.action, to: month.target)
        #expect(picked.days.last?.map { calendar.component(.day, from: $0) } == 21)
    }

    @MainActor private struct HostedHome {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760),
                              styleMask: .titled, backing: .buffered, defer: false)
        let host: NSView

        init(model: AppModel) {
            host = NSHostingView(rootView: NewHomeView(activity: NewHomeActivity(), showUpdates: {})
                .environment(model).environment(model.navigation))
            window.contentView = host
        }

        func close() { window.contentView = nil }

        func settle(until done: () -> Bool) async throws {
            for _ in 0..<300 where !done() {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        func shows(_ text: String) -> Bool {
            AccessibilityTree.first(in: host) {
                [AccessibilityTree.label(of: $0), AccessibilityTree.text(of: $0)].compactMap { $0 }.contains { $0.contains(text) }
            } != nil
        }

        func frame(_ identifier: String) -> CGRect? {
            AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == identifier }?.accessibilityFrame()
        }
    }
}
