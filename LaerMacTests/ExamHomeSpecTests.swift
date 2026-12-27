import AppKit
import Foundation
import LaerCore
import LaerFixtures
import os
import SwiftUI
import Testing
@testable import Laer

/// Home once teaching is over: the lecture read last instead of the next, and a room that stays booked is no lecture.
@MainActor
struct ExamHomeSpecTests {
    /// A Wednesday at noon. Home moves to the next week on Saturday, so what it shows must not depend on the day the
    /// tests run.
    nonisolated private static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 12))!

    private func withSemester(
        _ phase: SemesterFixtures.Phase, questionsIn days: Int? = nil, _ body: (AppModel) async throws -> Void
    ) async throws {
        let transport = FixtureWorld(FixtureResponses(semester: SemesterFixtures(phase: phase, questionsIn: days, now: Self.now)))
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            for course in model.activeCourses { await model.loadPlans(courseId: course.courseId) }
            try await body(model)
        }
    }

    /// The booking with no plan: next Monday in the exams, next week's Friday while teaching. It is read by its own
    /// day, since the week around any other day depends on the day weeks start.
    private func booking(in model: AppModel, _ phase: SemesterFixtures.Phase) async throws -> CalendarEvent {
        let day = try #require(Calendar.current.date(byAdding: .day, value: phase == .exams ? 5 : 9, to: Self.now))
        return try #require(await model.events(weekContaining: day).first { $0.eventId == 31_990 })
    }

    @Test func aRoomStillBookedInTheExamsIsAPlainBooking() async throws {
        try await withSemester(.exams) { model in
            #expect(model.upcomingLectures(now: Self.now).isEmpty)
            #expect(model.upcomingPlansState.lastSuccess != nil)
            let booking = try await booking(in: model, .exams)
            #expect(model.isPlainBooking(booking, courseId: 31))
            // A course whose plans were never read can't say that teaching has ended.
            #expect(!model.isPlainBooking(booking, courseId: 35))
        }
    }

    @Test func anEntryWithoutAPlanDuringTeachingIsStillALecture() async throws {
        try await withSemester(.teaching) { model in
            #expect(!model.upcomingLectures(now: Self.now).isEmpty)
            let booking = try await booking(in: model, .teaching)
            #expect(!model.isPlainBooking(booking, courseId: 31))
        }
    }

    /// The booking seen on a real account: days after the last plan, well inside the gap that still counts as
    /// teaching, and already over.
    @Test func anEndedBookingAfterTheLastPlanLeavesTheWeekEmpty() async throws {
        try await withSemester(.exams) { model in
            let day: TimeInterval = 24 * 3600
            let lastPlan = try #require(model.plans[31]?.compactMap { $0.stop ?? $0.start }.max())
            var booking = try await booking(in: model, .exams)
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
                           openedAt: Self.now.addingTimeInterval(-age))
            }
            model.recentFiles = [try opened(read, 60), try opened(other, 3600)]
            let home = HostedHome(model: model)
            defer { home.close() }
            let title = try #require(read.name)
            try await home.settle { home.shows(title) }
            #expect(home.shows(title))
            #expect(!home.shows(String(localized: "Next week")), "the empty week is still drawn")
            let before = try #require(home.frame("home.desk.course.32"))
            model.studyCoursePick = (32, Self.now)
            try await home.settle { !home.shows(title) }
            #expect(!home.shows(title), "the first course's lecture is still there")
            #expect(home.frame("home.desk.course.32") == before, "the clicked course moved")
            let exam = Self.now.addingTimeInterval(9 * 86_400)
            model.setExamDay(exam, courseId: 32, calendar: .current)
            let day = exam.formatted(.dateTime.day().month(.abbreviated))
            try await home.settle { home.shows(day) }
            #expect(home.shows(day), "the exam date does not reach its course")
        }
    }

    /// Back finds Home as far down as it was left and with every earlier exam in view; any other way in starts at the top.
    @Test func backReturnsToWhereHomeWasLeft() async throws {
        try await withSemester(.exams) { model in
            var home = HostedHome(model: model, height: 300)
            try await home.settle { (home.reach ?? 0) > 90 }
            let left: CGFloat = 90
            try #require((home.reach ?? 0) > left, "Home is too short to scroll")
            home.scroll(to: left)
            model.navigation.homeOnScreen?.showsAllSets = true

            model.navigation.show(.messages)
            home.close()
            model.navigation.goBack()
            #expect(model.navigation.canGoForward)
            home = HostedHome(model: model, height: 300)
            try await home.settle { home.scrolled == left }
            #expect(home.scrolled == left)
            #expect(model.navigation.homeOnScreen == NewHomePlace(scrolled: left, showsAllSets: true))

            model.navigation.show(.messages)
            home.close()
            model.navigation.show(.home)
            home = HostedHome(model: model, height: 300)
            defer { home.close() }
            try await home.settle { (home.reach ?? 0) > left }
            #expect(home.scrolled == 0)
            #expect(model.navigation.homeOnScreen == NewHomePlace())
        }
    }

    /// Starring an archived course reads it while the page stays, also when that read fails.
    @Test(arguments: [true, false]) func starringACourseKeepsThePageWhileItLoads(succeeds: Bool) async throws {
        let isStarred = OSAllocatedUnfairLock(initialState: false)
        let world = FixtureWorld(FixtureResponses(semester: SemesterFixtures(phase: .exams, now: Self.now)),
                                 isStarred: { id, initially in id == 35 ? isStarred.withLock { $0 } : initially })
        let gate = Gate()
        let transport = RecordingTransport(
            writes: ["courses/{id}/toggleFavorite/v1": .json("{}")], reads: HeldPlans(world: world, gate: gate, succeeds: succeeds))
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            await model.refreshStarred()
            let archived = try #require(model.archivedCourses.first { $0.courseId == 35 })
            let home = HostedHome(model: model)
            defer { home.close() }
            try await home.settle { home.frame("home.desk.course.31") != nil }
            try #require(home.frame("home.desk.course.31") != nil)

            isStarred.withLock { $0 = true }
            try await model.toggleActive(archived)
            try await home.settle { home.frame("home.desk.course.35") != nil && gate.isWaitedFor }
            #expect(gate.isWaitedFor, "nobody reads the new course")
            #expect(home.frame("home.desk.course.31") != nil, "the page went while the course loads")
            gate.open()
            try await home.settle { ![nil, .idle, .loading].contains(model.plansState[35]?.phase) || model.plansState[35]?.lastSuccess != nil }
            #expect((model.plansState[35]?.lastSuccess != nil) == succeeds)
            home.host.layoutSubtreeIfNeeded()
            #expect(home.frame("home.desk.course.31") != nil)
            #expect(!home.shows("Unavailable until the next refresh"))
        }
    }

    private final class Gate: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (isWaitedFor: false, isOpen: false))
        var isWaitedFor: Bool { state.withLock { $0.isWaitedFor } }
        func open() { state.withLock { $0.isOpen = true } }
        func pass() async throws {
            state.withLock { $0.isWaitedFor = true }
            while !state.withLock({ $0.isOpen }) { try await Task.sleep(for: .milliseconds(5)) }
        }
    }

    /// Holds the plans of the archived course.
    private struct HeldPlans: ReadTransport {
        let world: FixtureWorld
        let gate: Gate
        let succeeds: Bool
        func send(_ request: ReadRequest) async throws -> ReadResponse {
            guard request.routeTemplate.hasPrefix("course/{id}/plans"), request.path.contains("35") else { return try await world.send(request) }
            try await gate.pass()
            return succeeds ? try await world.send(request) : ReadResponse(status: 404, contentType: "application/json", body: Data("{}".utf8))
        }
    }

    /// One question session two weeks into the exams is no return to teaching: it is named first, whichever course is
    /// showing, and the course being read stays. A session next week is ordinary teaching.
    @Test(arguments: [(days: 14, isTeaching: false), (days: 5, isTeaching: true)])
    func aLoneSessionInTheExamsKeepsTheCourse(days: Int, isTeaching: Bool) async throws {
        try await withSemester(.exams, questionsIn: days) { model in
            let read = try #require(model.plans[31]?.first { ($0.elements?.count ?? 0) > 1 })
            model.recentFiles = [RecentFile(resource: Resource(planElement: try #require(read.elements?.first), courseId: 31), openedAt: Self.now)]
            let home = HostedHome(model: model)
            defer { home.close() }
            try await home.settle { home.shows("Questions before the exam") }
            #expect(home.shows("Questions before the exam"))
            #expect(home.shows(try #require(read.name)) == !isTeaching)
            #expect((home.frame("home.desk.next.plan.33900") != nil) == !isTeaching)
        }
    }

    /// Beside a file at the narrowest windows the course's buttons go on a second line rather than past the edge.
    /// They stay on one line for as long as they fit: text is rounded to whole pixels, so how wide that is depends on the screen.
    @Test func theCoursesButtonsFitTheirColumn() async throws {
        try await withSemester(.exams) { model in
            @MainActor func buttons(width: CGFloat) async throws -> [CGRect] {
                let home = HostedHome(model: model, width: width)
                defer { home.close() }
                let ids = ["plans", "resources", "examDate"].map { "home.desk.\($0)" }
                try await home.settle { ids.allSatisfy { home.frame($0) != nil } }
                let edge = home.window.frame.maxX
                let frames = try ids.map { try #require(home.frame($0)) }
                #expect(frames.allSatisfy { $0.maxX <= edge && $0.minX >= home.window.frame.minX }, "\(frames), edge \(edge)")
                return frames
            }
            @MainActor func lines(_ frames: [CGRect]) -> Int { Set(frames.map(\.minY)).count }
            let narrow = try await buttons(width: 280)
            #expect(lines(narrow) == 2, "\(narrow)")
            let needed = narrow.reduce(0) { $0 + $1.width } + 2 * (NewUITokens.inset + Space.s16 - Space.rowInset)
            for (width, expected) in [(needed.rounded(.up) + 1, 1), (needed.rounded(.down) - 3, 2), (700, 1)] {
                let frames = try await buttons(width: width)
                #expect(lines(frames) == expected, "\(width) wide, \(needed) needed: \(frames)")
            }
        }
    }

    /// An exam tomorrow in a course with nothing in it is no reason to open Home on an empty page.
    @Test func aCourseWithNothingInItIsNotChosen() async throws {
        try await withSemester(.exams) { model in
            let empty = try #require(model.activeCourses.first { $0.courseId == 35 })
            let read = try #require(model.plans[31]?.first { ($0.elements?.count ?? 0) > 1 })
            model.recentFiles = [RecentFile(resource: Resource(planElement: try #require(read.elements?.first), courseId: 31), openedAt: Self.now)]
            model.setExamDay(Self.now.addingTimeInterval(86_400), courseId: 35, calendar: .current)
            let home = HostedHome(model: model)
            defer { home.close() }
            let title = try #require(read.name)
            try await home.settle { home.shows(title) }
            #expect(home.shows(title))
            model.studyCoursePick = (35, Self.now)
            try await home.settle { home.shows("No plans or files yet") }
            #expect(home.shows(empty.shortTitle), "it can still be opened by hand")
            model.studyCoursePick = (999, Self.now)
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

    /// A date that could not be removed from the file is gone from the page, and Remove went with it: only setting the date
    /// again brought it back. It stays, to be tried again.
    @Test @MainActor func aDateThatCouldNotBeRemovedCanBeRemovedAgain() throws {
        final class Log: ObservableObject {
            @Published var exam: Date? = Date()
            @Published var isUnsaved = false
            var removals = 0
        }
        struct Popover: View {
            @ObservedObject var log: Log
            var body: some View {
                NewHomeDeskDatePopover(course: Course(courseId: 1, title: "Course"), exam: log.exam, now: Date(), isUnsaved: log.isUnsaved) { date in
                    log.exam = date
                    log.removals += date == nil ? 1 : 0
                    log.isUnsaved = log.removals == 1
                }
            }
        }
        let log = Log(), host = NSHostingView(rootView: Popover(log: log))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 220, height: 320), styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func remove() -> AnyObject? {
            host.layoutSubtreeIfNeeded()
            return AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "home.desk.examDate.remove" }
        }
        #expect(try #require(remove()).accessibilityPerformPress?() == true)
        #expect(log.exam == nil && log.isUnsaved)
        let again = try #require(remove(), "Remove is gone though the date is still in the file")
        #expect(again.accessibilityPerformPress?() == true)
        #expect(log.removals == 2)
        #expect(remove() == nil, "Remove stays with no date left")
    }

    /// The exam date popover marks no day until one is chosen (a tester took today for the exam), saves the day that is
    /// clicked and the day the arrow keys reach, and says where the date comes from.
    @Test @MainActor func aDayPickedInTheCalendarIsTheExamsDate() async throws {
        final class Picked: ObservableObject { @Published var days: [Date] = [] }
        struct Popover: View {
            @ObservedObject var picked: Picked
            let now: Date
            var body: some View {
                NewHomeDeskDatePopover(course: Course(courseId: 1, title: "Course"), exam: picked.days.last, now: now) {
                    if let day = $0 { picked.days.append(day) }
                }
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let picked = Picked(), now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)))
        let host = NSHostingView(rootView: Popover(picked: picked, now: now)
            .environment(\.calendar, calendar).environment(\.locale, Locale(identifier: "en_GB")))
        let window = KeyboardStops.Window(contentRect: CGRect(x: 0, y: 0, width: 220, height: 360), styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func chosen() -> [String] {
            host.layoutSubtreeIfNeeded()
            return AccessibilityTree.elements(in: host).filter { $0.accessibilityRole?() == .button && $0.isAccessibilitySelected?() == true }
                .compactMap { AccessibilityTree.label(of: $0) }
        }
        func press(_ label: String) {
            host.layoutSubtreeIfNeeded()
            let button = AccessibilityTree.first(in: host) {
                $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0)?.contains(label) == true
            }
            #expect(button?.accessibilityPerformPress?() == true, "\(label) in \(AccessibilityTree.texts(in: host))")
        }
        #expect(chosen().isEmpty, "a day looks chosen before one is: \(chosen())")
        #expect(AccessibilityTree.texts(in: host).contains { $0.contains("you add it yourself") })
        press("21 December 2026")
        #expect(picked.days.last.map { calendar.component(.day, from: $0) } == 21)
        #expect(chosen().count == 1)
        press("Next month")
        press("6 January 2027")
        let saved = try #require(picked.days.last)
        #expect(calendar.dateComponents([.year, .month, .day], from: saved) == DateComponents(year: 2027, month: 1, day: 6))

        window.makeFirstResponder(host)
        let focused = AccessibilityTree.first(in: host) { AccessibilityTree.label(of: $0)?.contains("6 January 2027") == true }
        focused?.setAccessibilityFocused?(true)
        for _ in 0..<100 where picked.days.count == 2 {
            host.layoutSubtreeIfNeeded()
            _ = window.firstResponder?.tryToPerform(#selector(NSResponder.moveDown(_:)), with: nil)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(picked.days.last.map { calendar.component(.day, from: $0) } == 13, "the arrow keys move the day without saving it")
    }

    @MainActor private struct HostedHome {
        let window: NSWindow
        let host: NSView

        init(model: AppModel, width: CGFloat = 1180, height: CGFloat = 760) {
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                              styleMask: .titled, backing: .buffered, defer: false)
            host = NSHostingView(rootView: NewHomeView(activity: NewHomeActivity(), showUpdates: {}, fixedNow: ExamHomeSpecTests.now)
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

        /// Home's own column: the widest scroll view on the page.
        private var column: NSScrollView? {
            func all(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
            return all(host).max { $0.frame.width < $1.frame.width }
        }

        /// How far the column can scroll, and how far it is scrolled.
        var reach: CGFloat? { column.map { ($0.documentView?.frame.height ?? 0) - $0.contentView.bounds.height } }
        var scrolled: CGFloat? { column?.contentView.bounds.minY }

        func scroll(to offset: CGFloat) {
            guard let column else { return }
            column.contentView.scroll(to: CGPoint(x: 0, y: offset))
            column.reflectScrolledClipView(column.contentView)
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
