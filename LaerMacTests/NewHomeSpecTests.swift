import AppKit
import Foundation
import LaerCore
import LaerFixtures
import os
import PDFKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
@Suite struct NewHomeSpecTests {
    private let english = Locale(identifier: "en_US")

    private func calendar(_ locale: Locale? = nil, zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale ?? english
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ string: String) throws -> Date { try Date(string, strategy: .iso8601) }

    @Test func lectureCardKeepsItsHeightAsContentChanges() async throws {
        try await withTestModel { model in
            let title = String(repeating: "A long lecture title ", count: 8)
            let elements = (1...12).map { ["id": $0, "title": "Worksheet \($0).pdf"] as [String: Any] }
            let plan = try JSONDecoder().decode(PlanPreview.self, from: JSONSerialization.data(withJSONObject: [
                "id": 1, "title": title, "elements": elements,
            ]))
            let short = NewHomeLecture(courseTitle: "Ecology", courseId: 1, plan: nil, event: nil, room: nil)
            let long = NewHomeLecture(courseTitle: "Ecology", courseId: 1, plan: plan, event: nil, room: nil)
            model.briefs.isEnabled = true
            await model.briefs.record(GeneratedBrief(
                planId: plan.id, courseId: 1, lectureTitle: title, sourceKey: "fixture",
                readingTitles: ["Worksheet"], language: "en", generatedAt: Date(),
                summary: String(repeating: "Read about tidal pools. ", count: 20), keyQuestions: [],
                concepts: [BriefConcept(term: "Tidal range", definition: "The difference between low and high tide.")]
            ))
            @MainActor func height(_ lecture: NewHomeLecture, width: CGFloat, expanded: Bool = false) -> CGFloat {
                let card = NewHomeLectureCard(
                    lecture: lecture, now: Date(), empty: (CollectionState(), ""),
                    briefInitiallyExpanded: expanded
                )
                return NSHostingView(rootView: card.frame(width: width)
                    .environment(model).environment(model.navigation)).fittingSize.height
            }
            for width: CGFloat in [300, 600] {
                let shortHeight = height(short, width: width)
                #expect(height(long, width: width) == shortHeight)
                #expect(height(long, width: width, expanded: true) == shortHeight)
            }
        }
    }

    @Test func lectureFileMenuNamesTheDefaultAppAndFallsBackToOpen() {
        #expect(NewHomeLectureFileOpen.menuTitle(pathExtension: "PDF") { ext, _ in
            ext == "pdf" ? "Preview" : nil
        } == "Open in Preview")
        let saved = FileManager.default.temporaryDirectory.appending(path: "fixture.pdf")
        #expect(NewHomeLectureFileOpen.menuTitle(pathExtension: "pdf", localFile: saved) { _, file in
            file == saved ? "Skim" : nil
        } == "Open in Skim")
        #expect(NewHomeLectureFileOpen.menuTitle(pathExtension: "pdf") { _, _ in nil } == "Open")
        #expect(NewHomeLectureFileOpen.menuTitle(pathExtension: "zip") { _, _ in "Archive Utility" } == "Open")
    }

    @Test func ongoingLectureHasNoTimeWithOrWithoutACalendarRoom() throws {
        let start = try date("2026-03-09T10:00:00Z")
        let end = try date("2026-03-09T12:00:00Z")
        let event = CalendarEvent(eventId: 7, fromDate: start, toDate: end, courseId: 6)
        let now = try date("2026-03-09T11:07:00Z")
        let withRoom = NewHomeLecture(courseTitle: "Marine Ecology", courseId: 6, plan: nil, event: event, room: "Lab 2")
        let noRoom = NewHomeLecture(courseTitle: "Marine Ecology", courseId: 6, plan: nil, event: event, room: nil)
        #expect(withRoom.metadata(now: now, calendar: calendar(), locale: english) ==
                .init(course: "Marine Ecology", time: nil, room: "Lab 2"))
        #expect(noRoom.metadata(now: now, calendar: calendar(), locale: english) ==
                .init(course: "Marine Ecology", time: nil, room: nil))
        #expect(noRoom.time(now: start, calendar: calendar(), locale: english) == nil)
        #expect(noRoom.time(now: end, calendar: calendar(), locale: english) != nil)
    }

    @Test func lectureTimeUsesTheLocaleAndCalendarTimeZone() throws {
        let start = try date("2026-03-09T13:15:00Z")
        let end = try date("2026-03-09T15:15:00Z")
        let now = try date("2026-03-08T10:00:00Z")
        let event = CalendarEvent(eventId: 7, fromDate: start, toDate: end, courseId: 6)
        let lecture = NewHomeLecture(courseTitle: "Marine Ecology", courseId: 6, plan: nil, event: event, room: nil)
        let french = Locale(identifier: "fr_FR")
        let inFrance = calendar(french, zone: "Europe/Paris")
        let format = try #require(lecture.time(now: now, calendar: inFrance, locale: french))
        #expect(format == "lundi 14:15–16:15")
        let inUS = try #require(lecture.time(now: now, calendar: calendar(), locale: english))
        #expect(inUS.contains("Monday"))
        #expect(inUS.contains("1:15"))
        #expect(inUS.contains("3:15"))
        #expect(lecture.time(now: start.addingTimeInterval(-32 * 60 - 1), calendar: calendar(), locale: english) == "33 min")
        let earlier = start.addingTimeInterval(-2 * 3600 - 10 * 60)
        let remaining = try #require(lecture.time(now: earlier, calendar: inFrance, locale: french))
        #expect(remaining.contains("2"))
        #expect(remaining.contains("10"))
        #expect(!remaining.contains("14:15"))
        #expect(lecture.metadata(now: earlier, calendar: inFrance, locale: french) ==
                .init(course: "Marine Ecology", time: remaining, room: nil))
    }

    /// The weekday alone means the next one, so a week or more ahead, or before today, the date stands with it.
    @Test(arguments: [("2026-02-09", "Mon 9 Feb"), ("2026-02-23", "Mon 23 Feb"), ("2026-03-09", "Mon 9 Mar"), ("2026-03-03", "Tue 3 Mar"), ("2026-03-02", "Monday"), ("2026-02-27", "Friday")])
    func aLectureOutsideTheComingWeekNamesItsDate(day: String, expected: String) throws {
        let locale = Locale(identifier: "en_GB")
        let now = try date("2026-02-24T10:00:00Z")
        let start = try date("\(day)T09:00:00Z")
        let event = CalendarEvent(eventId: 7, fromDate: start, toDate: start.addingTimeInterval(7200), courseId: 6)
        let lecture = NewHomeLecture(courseTitle: "Marine Ecology", courseId: 6, plan: nil, event: event, room: nil)
        #expect(lecture.time(now: now, calendar: calendar(locale), locale: locale)?.replacing(",", with: "") == "\(expected) 09:00–11:00")
        let whole = CalendarEvent(eventId: 7, title: "Field trip", fromDate: try date("\(day)T00:00:00Z"),
                                  toDate: try date("\(day)T00:00:00Z").addingTimeInterval(86_400), courseId: 6)
        let trip = NewHomeLecture(courseTitle: "Marine Ecology", courseId: 6, plan: nil, event: whole, room: nil)
        #expect(trip.time(now: now, calendar: calendar(locale), locale: locale)?.replacing(",", with: "") == expected)
    }

    /// Home's week begins on the day the view's calendar says, not the Mac's.
    @Test func homeReadsTheWeekOfTheViewsCalendar() async throws {
        let wednesday = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 12)))
        var calendar = Calendar.current
        calendar.firstWeekday = 5
        try await withTestModel { model in
            await model.refreshAll()
            let host = NSHostingView(rootView: NewHomeView(activity: NewHomeActivity(), showUpdates: {}, fixedNow: wednesday)
                .environment(\.calendar, calendar).environment(model).environment(model.navigation))
            let window = unshownWindow(host, 1180, 760)
            defer { window.contentView = nil }
            let request = ScheduleWeeks.Request(weekContaining: wednesday, model: model, calendar: calendar)
            try await host.layOut(150, until: model.scheduleWeeks.cachedEvents(for: request) != nil)
            #expect(model.scheduleWeeks.cachedEvents(for: request) != nil)
        }
    }

    /// Coming back to Laer after the night, Home reads the week again, as Calendar does.
    @Test func homeReadsItsWeekAgainOnReturn() async throws {
        let now = CalendarDetailsFixture.start.addingTimeInterval(-3600)
        let fails = OSAllocatedUnfairLock(initialState: true)
        let transport = RecordingTransport(fallback: CalendarDetailsFixture.transport()) { request in
            request.routeTemplate == "calendar/events/v1" && fails.withLock { $0 } ? .json("{}", status: 500) : nil
        }
        try await withTestModel(transport: transport) { model in
            await model.courses.refresh()
            let calendar = CalendarDetailsFixture.calendar
            let host = NSHostingView(rootView: NewHomeView(activity: NewHomeActivity(), showUpdates: {}, fixedNow: now)
                .environment(\.calendar, calendar).environment(model).environment(model.navigation))
            let window = unshownWindow(host, 1180, 760)
            defer { window.contentView = nil }
            let request = ScheduleWeeks.Request(weekContaining: now, model: model, calendar: calendar)
            @MainActor func state() -> CollectionState { model.scheduleWeeks.week(request, on: .home).state }
            try await host.layOut(150, until: { if case .failed = state().phase { true } else { false } }())
            #expect(state().lastSuccess == nil)
            fails.withLock { $0 = false }
            await model.refreshIfStale()
            try await host.layOut(150, until: state().lastSuccess != nil)
            #expect(state().lastSuccess != nil)
        }
    }

    @Test func anAllDayEventNamesTheDayWithoutMidnight() throws {
        let start = try date("2026-03-09T00:00:00Z")
        for (days, expected) in [(1.0, "Monday"), (2.0, "Monday–Tuesday")] {
            let event = CalendarEvent(eventId: 7, title: "Field trip", fromDate: start, toDate: start.addingTimeInterval(days * 86_400), courseId: 6)
            let lecture = NewHomeLecture(courseTitle: "Marine Ecology", courseId: 6, plan: nil, event: event, room: nil)
            #expect(lecture.time(now: try date("2026-03-07T10:00:00Z"), calendar: calendar(), locale: english) == expected)
        }
    }

    @Test(arguments: [("2026-12-03T09:00:00Z", "3 Dec"), ("2024-12-03T09:00:00Z", "3 Dec 2024")])
    func aDateStampNamesTheYearOutsideThisOne(day: String, expected: String) throws {
        let locale = Locale(identifier: "en_GB")
        #expect(NewHomeDateStamp.label(try date(day), now: try date("2026-12-20T09:00:00Z"), calendar: calendar(locale), locale: locale) == expected)
    }

    /// The same post says how old it is on Home and in Updates, and both turn to the time after ten hours.
    @Test(arguments: [("en_GB", "8 hr ago", "59 min ago"), ("da_DK", "8 timer siden", "59 min. siden")])
    func aNewPostSaysHowLongAgoOnHomeToo(language: String, hours: String, minutes: String) throws {
        let locale = Locale(identifier: language), now = try date("2026-12-20T20:30:00Z")
        func label(_ day: String) throws -> String {
            NewHomeDateStamp.label(try date(day), now: now, calendar: calendar(locale), locale: locale)
        }
        #expect(try label("2026-12-20T12:27:00Z") == hours)
        #expect(try label("2026-12-20T19:31:00Z") == minutes)
        let older = try date("2026-12-20T10:29:00Z")
        #expect(UpdatesFeedTime.ago(older, now: now, locale: locale) == nil)
        #expect(try label("2026-12-20T10:29:00Z").contains("29"))
    }

    @Test func aPlanThatFillsItsDayNamesTheDayWithoutHours() throws {
        var plan = try JSONDecoder().decode(PlanPreview.self, from: Data(#"{"id":7,"title":"Reading day"}"#.utf8))
        plan.start = try date("2026-03-09T00:00:00Z")
        plan.stop = try date("2026-03-09T23:59:00Z")
        let lecture = NewHomeLecture(courseTitle: "Marine Ecology", courseId: 6, plan: plan, event: nil, room: nil)
        #expect(lecture.time(now: try date("2026-03-07T10:00:00Z"), calendar: calendar(), locale: english) == "Monday")
    }

    @Test func planMaterialAndBriefStatesMatchVisibility() throws {
        let decoder = JSONDecoder()
        let empty = try decoder.decode(PlanPreview.self, from: Data(#"{"id":7,"elements":[],"fields":[]}"#.utf8))
        let missing = try decoder.decode(PlanPreview.self, from: Data(#"{"id":7,"fields":[]}"#.utf8))
        let unread = try decoder.decode(PlanPreview.self, from: Data(#"{"id":7,"elements":[]}"#.utf8))
        let described = try decoder.decode(PlanPreview.self, from: Data(#"{"id":7,"displayDescription":"<p>Read chapter 4.</p>"}"#.utf8))
        let posted = try decoder.decode(PlanPreview.self, from: Data(#"{"id":7,"elements":[{"id":3,"title":"Field guide.pdf"},{"id":1,"title":"Workshop slides.pdf"}]}"#.utf8))
        func lecture(_ plan: PlanPreview?) -> NewHomeLecture {
            NewHomeLecture(courseTitle: "Marine Ecology", courseId: 6, plan: plan, event: nil, room: nil)
        }
        let ready = GeneratedBrief(planId: 7, courseId: 6, lectureTitle: nil, sourceKey: "fixture",
                                   readingTitles: ["Field guide.pdf"], language: "en", generatedAt: .distantPast,
                                   summary: "Read about shore habitats.", keyQuestions: [], concepts: [])
        #expect(lecture(empty).showsEmptyPlan)
        #expect(lecture(missing).showsEmptyPlan)
        #expect(!lecture(unread).showsEmptyPlan, "its reading list may still come")
        #expect(!lecture(described).showsEmptyPlan)
        #expect(!lecture(nil).showsEmptyPlan)
        #expect(!lecture(posted).showsEmptyPlan)
        #expect(lecture(posted).files.map(\.id) == [3, 1])
        #expect(lecture(posted).brief(enabled: false, workingPlanId: 7, generated: [7: ready]) == nil)
        #expect(lecture(posted).brief(enabled: true, workingPlanId: 7, generated: [:]) == .writing)
        #expect(lecture(posted).brief(enabled: true, workingPlanId: nil, generated: [7: ready]) == .ready(ready))
        #expect(lecture(posted).brief(enabled: true, workingPlanId: 8, generated: [:]) == nil)
    }

    @Test func sameNamedLectureFilesUseTheirReaderIDsForFocusReturn() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/resources/v1" else { return nil }
            return .json(#"""
                {"Resources":{"EntityArray":[
                    {"ElementId":8,"ElementType":"learningtoolelement","Title":"Lab handout.pdf"},
                    {"ElementId":9,"ElementType":"LearningToolElement","Title":"Handout.pdf"}
                ],"Total":2,"CurrentPageIndex":0}}
                """#)
        }
        try await withTestModel(transport: transport) { model in
            await model.content.loadFolder(courseId: 12, folderId: nil)
            let plan = try JSONDecoder().decode(PlanPreview.self, from: Data(#"""
                {"id":7,"elements":[{"id":8,"title":"Handout.pdf"},{"id":9,"title":"Handout.pdf"}]}
                """#.utf8))
            let lecture = NewHomeLecture(courseTitle: "Ecology", courseId: 12, plan: plan, event: nil, room: nil)
            let fileRows = lecture.fileRows(in: model.navigation)
            let rows = Set(fileRows.map(\.resource.id))
            let first = "learningtoolelement-8"
            let second = "LearningToolElement-9"
            #expect(rows == [first, second])
            #expect(fileRows.map(\.resource.title) == ["Handout.pdf", "Handout.pdf"])
            func focus(_ closed: String, openedFrom row: String? = nil) -> String? {
                NewHomeLectureMaterials.focus(afterClosing: closed, opened: row.map { .init(row: $0, resource: first) }, rows: rows)
            }
            #expect(focus(second, openedFrom: first) == second)
            #expect(focus("another-file", openedFrom: first) == first)
            #expect(focus(second) == second)
            // A reading in several files has a row of its own over theirs.
            #expect(focus(first, openedFrom: "reading/\(first)") == "reading/\(first)")
            #expect(focus("another-file", openedFrom: "reading/\(first)") == "reading/\(first)")
        }
    }

    /// Home's notifications, loaded once.
    private func withActivity(_ transport: RecordingTransport, _ body: (AppModel, NewHomeActivity) async throws -> Void) async throws {
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            let activity = NewHomeActivity()
            await activity.load(using: model)
            try await body(model, activity)
        }
    }

    @Test func stacksKeepConsecutiveKindsAndCoursesTogether() {
        func item(_ id: String, _ kind: NewHomeNotification.Kind, _ course: Int?) -> NewHomeNotification {
            NewHomeNotification(id: id, kind: kind, title: "Test", body: "", courseId: course)
        }
        let ordered = [
            item("a", .task, 1), item("b", .task, 1), item("c", .announcement, 1),
            item("d", .task, 1), item("e", .task, 2), item("f", .task, 2),
            item("g", .message, nil), item("h", .message, nil),
        ]
        let stacks = NewHomeNotification.stacks(ordered)
        #expect(stacks.map { $0.items.map(\.id) } == [["a", "b"], ["c"], ["d"], ["e", "f"], ["g"], ["h"]])
        #expect(NewHomeNotification.stacks([]).isEmpty)
        #expect(NewHomeNames.initials("Marin biologi", locale: english) == "MB")
        #expect(NewHomeNames.initials("地理学", locale: english) == "地理")
    }

    @Test func openStackAndCursorSurviveClearingTheTopAndRefreshing() throws {
        func update(_ id: String, course: Int = 1) -> NewHomeNotification {
            NewHomeNotification(id: id, kind: .announcement, title: "Test update", body: "", courseId: course)
        }
        let activity = NewHomeActivity()
        let remaining = [update("middle"), update("oldest"), update("other", course: 2), update("later run"), update("hidden")]
        let original = NewHomeNotification.stacks([update("top")] + remaining)
        activity.openStacks = [try #require(original.first).id]
        let originalIDs = activity.visibleItems(in: original).map(\.id)
        #expect(originalIDs == ["top", "middle", "oldest", "other", "later run"])

        let afterClear = activity.visibleItems(in: NewHomeNotification.stacks(remaining)).map(\.id)
        #expect(afterClear == ["middle", "oldest", "other", "later run"])
        #expect(NewHomeActivity.cursor("top", afterChangingVisibleIDsFrom: originalIDs, to: afterClear) == "middle")
        #expect(NewHomeActivity.cursor("oldest", afterChangingVisibleIDsFrom: originalIDs, to: afterClear) == "oldest")

        let afterRefresh = activity.visibleItems(in: NewHomeNotification.stacks([update("newest")] + remaining)).map(\.id)
        #expect(afterRefresh == ["newest", "middle", "oldest", "other", "later run"])
        #expect(NewHomeActivity.cursor("middle", afterChangingVisibleIDsFrom: afterClear, to: afterRefresh) == "middle")
    }

    @Test func filtersShowOneKindAndSearchShowsEveryMatch() {
        let items: [NewHomeNotification] = [
            .init(id: "a", kind: .announcement, title: "Lab notes", body: "", courseId: 1),
            .init(id: "b", kind: .announcement, title: "Workshop", body: "Bring your notes", courseId: 1),
            .init(id: "d", kind: .message, title: "Sender to Group", body: "Lab notes"),
            .init(id: "e", kind: .task, title: "Lab report", body: "", courseId: 1)
        ]
        let all = NewHomeNotification.displayedStacks(items, filter: nil, query: "")
        #expect(all.map { $0.items.map(\.id) } == [["a", "b"], ["d"], ["e"]])
        #expect(all[0].label == "1 more update")
        let three = NewHomeNotification.Stack(items: [items[0], items[1], items[0]])
        #expect(three.label == "2 more updates")

        let search = NewHomeNotification.displayedStacks(items, filter: .announcement, query: " notes ")
        #expect(search.map { $0.items.map(\.id) } == [["a"], ["b"], ["d"]], "a search looks past the filter it hides")
        let messages = NewHomeNotification.displayedStacks(items, filter: .message, query: "")
        #expect(messages.map(\.id) == ["d"])
        let tasks = NewHomeNotification.displayedStacks(items, filter: .task, query: "")
        #expect(tasks.map(\.id) == ["e"])
    }

    /// The stream reports a resource that is not a file (a folder, a link) as "Unknown", linked to
    /// the course's Resources and without a bulletin, the same shape as cached real data.
    @Test func resourceNoticesStayOffHomeWhatEverTheirElementType() throws {
        func update(_ json: String) throws -> CourseUpdate {
            try JSONDecoder().decode(CourseUpdate.self, from: Data(json.utf8))
        }
        let file = try update(#"{"NotificationId":1,"ElementId":9,"ElementType":"LearningToolElement","ContentUrl":"https://example.itslearning.com/LearningToolElement/ViewLearningToolElement.aspx?LearningToolElementId=9"}"#)
        let folder = try update(#"{"NotificationId":2,"ElementType":"Unknown","Url":"https://example.itslearning.com/ContentArea/ContentArea.aspx?LocationID=4","ContentUrl":"https://example.itslearning.com/Resources?ElementId=4"}"#)
        let post = try update(#"{"NotificationId":3,"ElementType":"Unknown","ContentUrl":"https://example.itslearning.com/Course/Course.aspx?CourseId=4","LightBulletin":{"Text":"Room change"}}"#)
        let plain = try update(#"{"NotificationId":4,"Url":"/course/12"}"#)
        #expect(NewHomeActivity.isMaterialNotice(file))
        #expect(NewHomeActivity.isMaterialNotice(folder))
        #expect(!NewHomeActivity.isMaterialNotice(post))
        #expect(!NewHomeActivity.isMaterialNotice(plain))
    }

    /// New material is in neither of the lists it comes from: the course's stream, and the site's own notices, whether
    /// the notice belongs to a stream entry or stands alone.
    @Test func newMaterialIsNeverListedOnHome() async throws {
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "courses/{id}/stream/v1":
                guard request.path.contains("/12/") else { return .json(FixtureResponses.page("", count: 0)) }
                return .json(FixtureResponses.page(#"""
                    {"NotificationId":601,"ElementType":"LearningToolElement","Text":"Handout added","Url":"/file/9",
                     "PublishedDate":"2026-10-30T10:00:00Z"},
                    {"NotificationId":602,"ElementType":"Unknown","Text":"Room change","PublishedDate":"2026-10-30T11:00:00Z"}
                    """#, count: 2))
            case "notifications/v2":
                return .json(FixtureResponses.page(#"""
                    {"NotificationId":701,"Type":"Element","Text":"Handout added","Url":"/file/9","IsRead":false,
                     "PublishedDate":"2026-10-30T10:00:00Z"},
                    {"NotificationId":702,"Type":"File","Text":"Slides added","IsRead":false,"PublishedDate":"2026-10-30T09:00:00Z"},
                    {"NotificationId":703,"Type":"Element","Text":"New notice","IsRead":false,"PublishedDate":"2026-10-30T08:00:00Z"}
                    """#, count: 3))
            default: return nil
            }
        }
        try await withActivity(transport) { model, activity in
            let updates = activity.items(in: model).filter { $0.kind == .announcement }
            #expect(updates.map(\.id) == ["update/12/602", "notification/703"])
        }
    }

    /// The site titles a post "X posted in <full course title>"; Home names the author and the
    /// course's short name, and keeps the post's own text as the body.
    @Test func postsAreTitledByAuthorAndShortCourseName() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/stream/v1" else { return nil }
            guard request.path.contains("/12/") else { return .json(FixtureResponses.page("", count: 0)) }
            return .json(FixtureResponses.page(#"""
                {"NotificationId":601,"ElementType":"Unknown","Text":"Sam Teacher posted in Marine Biology, autumn 2026. Campus. (MB101)",
                 "LightBulletin":{"Text":"<p>Dear all,</p><p>Room change.</p>"},"PublishedBy":{"FullName":"Sam Teacher"},
                 "PublishedDate":"2026-10-30T10:00:00Z"}
                """#, count: 1))
        }
        try await withActivity(transport) { model, activity in
            let course = try #require(model.courses.active.first { $0.id == 12 })
            let post = try #require(activity.items(in: model).first { $0.id == "update/12/601" })
            #expect(post.title == "Sam Teacher in \(course.shortTitle)")
            #expect(post.body.contains("Room change."))
        }
    }

    /// On a first launch the courses arrive after Home's list has loaded; their posts must follow
    /// without a manual refresh (persona David, exams fixture: posts appeared only after Refresh).
    @Test func postsOfCoursesThatArriveAfterTheFirstLoadReachTheList() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/stream/v1" else { return nil }
            guard request.path.contains("/12/") else { return .json(FixtureResponses.page("", count: 0)) }
            return .json(FixtureResponses.page(#"""
                {"NotificationId":602,"ElementType":"Unknown","Text":"Sam Teacher posted in Marine Biology",
                 "LightBulletin":{"Text":"<p>Exam room is 204.</p>"},"PublishedBy":{"FullName":"Sam Teacher"},
                 "PublishedDate":"2026-10-30T10:00:00Z"}
                """#, count: 1))
        }
        try await withTestModel(transport: transport) { model in
            let activity = NewHomeActivity()
            await activity.load(using: model)
            #expect(model.courses.active.isEmpty)
            await model.refreshAll()
            #expect(!activity.items(in: model).contains { $0.id == "update/12/602" })
            await activity.coursesChanged(using: model)
            #expect(activity.items(in: model).contains { $0.id == "update/12/602" })
        }
    }

    @Test func homeFoldsNotificationsWhenWidthOrReaderNeedsTheSpace() {
        #expect(NewHomeNotificationLayout.columnWidth(contentWidth: 915, readerOpen: false) == nil)
        #expect(NewHomeNotificationLayout.columnWidth(contentWidth: 916, readerOpen: false) == 288)
        #expect(NewHomeNotificationLayout.columnWidth(contentWidth: 965, readerOpen: false) == 328)
        #expect(NewHomeNotificationLayout.columnWidth(contentWidth: 1_300, readerOpen: true) == nil)
        #expect(NewHomeNotifications.popoverHeight(rowEnds: [63, 135, 205, 460], limit: 480) == 265)
    }

    /// Friday evening with no plan coming in any course: the week Home opens on has no lecture left, so the
    /// lecture card reads the following week and shows Monday's lecture instead of standing empty until
    /// Saturday noon. With a plan coming, or a lecture left this week, nothing extra is read.
    @Test func theLectureCardLooksIntoNextWeekWhenThisWeekIsDone() throws {
        var calendar = calendar()
        calendar.firstWeekday = 2
        let friday = try date("2026-12-18T19:00:00Z")
        let thisWeek = WeekSchedule.defaultWeek(now: friday, calendar: calendar)
        let earlier = CalendarEvent(eventId: 1, title: "Marine Ecology", fromDate: try date("2026-12-18T09:00:00Z"),
                                    toDate: try date("2026-12-18T10:30:00Z"), courseId: 11)
        let monday = CalendarEvent(eventId: 2, title: "Marine Ecology", fromDate: try date("2026-12-21T09:00:00Z"),
                                   toDate: try date("2026-12-21T10:30:00Z"), courseId: 11)
        let days = WeekSchedule.days(events: [earlier], weekContaining: thisWeek, calendar: calendar)
        let isCourse: (ScheduleBlock) -> Bool = { $0.event.courseId != nil }
        let left = NewHomeView.nextLectureBlock(in: days, now: friday, isCourse: isCourse)
        #expect(left == nil)

        let ahead = try #require(NewHomeView.lookAheadWeek(
            from: thisWeek, hasUpcomingPlan: false, weekLoaded: true, hasLectureLeft: left != nil, calendar: calendar
        ))
        let nextDays = WeekSchedule.days(events: [monday], weekContaining: ahead, calendar: calendar)
        #expect(NewHomeView.nextLectureBlock(in: nextDays, now: friday, isCourse: isCourse)?.event.eventId == 2)

        #expect(NewHomeView.lookAheadWeek(from: thisWeek, hasUpcomingPlan: true, weekLoaded: true, hasLectureLeft: false,
                                          calendar: calendar) == nil)
        #expect(NewHomeView.lookAheadWeek(from: thisWeek, hasUpcomingPlan: false, weekLoaded: true, hasLectureLeft: true,
                                          calendar: calendar) == nil)
        #expect(NewHomeView.lookAheadWeek(from: thisWeek, hasUpcomingPlan: false, weekLoaded: false, hasLectureLeft: false,
                                          calendar: calendar) == nil)
    }

    /// Friday evening, and the read of the week the card looks into failed: Refresh reads that week again too.
    @Test func refreshReadsTheWeekTheLectureCardLooksInto() async throws {
        let calendar = Calendar.current
        let week = try #require(calendar.date(byAdding: .weekOfYear, value: 4, to: ScheduleWeek.start(of: Date())))
        let nextWeek = try #require(calendar.date(byAdding: .weekOfYear, value: 1, to: week))
        let now = try #require(calendar.date(byAdding: .hour, value: 4 * 24 + 20, to: week))
        let lecture = nextWeek.addingTimeInterval(34 * 3600)
        let isOnline = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "calendar/events/v1":
                let from = request.query.first { $0.name == "fromDate" }?.value
                guard from == nextWeek.ISO8601Format() else { return .json(FixtureResponses.page("", count: 0)) }
                guard isOnline.withLock({ $0 }) else { return .json("{}", status: 500) }
                return .json(FixtureResponses.page("""
                    {"EventId": 70, "EventTitle": "Estuary seminar", "CourseId": 11, "EventType": "Course",
                     "FromDate": "\(lecture.ISO8601Format())", "ToDate": "\(lecture.addingTimeInterval(3600).ISO8601Format())"}
                    """, count: 1))
            case "course/{id}/plans/all/v1":
                return .json(FixtureResponses.plansPage([]))
            default:
                return nil
            }
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            let probe = RefreshProbe<AnyView>.Box()
            let host = NSHostingView(rootView: RefreshProbe(box: probe) {
                AnyView(NewHomeView(activity: NewHomeActivity(), showUpdates: {}, fixedNow: now)
                    .environment(model).environment(model.navigation))
            })
            let window = unshownWindow(host, 1180, 760)
            defer { window.contentView = nil }
            @MainActor func lookedInto() -> ScheduleWeek {
                model.scheduleWeeks.week(ScheduleWeeks.Request(weekContaining: nextWeek, model: model), on: .homeLookAhead)
            }
            @MainActor func hasFailed() -> Bool { if case .failed = lookedInto().state.phase { true } else { false } }
            try await host.layOut(200, until: hasFailed())
            try #require(hasFailed(), "Home did not look into the next week")
            isOnline.withLock { $0 = true }
            host.layoutSubtreeIfNeeded()
            await (try #require(probe.action, "Home gives no Refresh")).actions()
            // Home may ask for the same week again meanwhile, and its answer then replaces the one Refresh waits for.
            // Without Refresh nothing reads a failed week again.
            try await host.layOut(200, until: lookedInto().state.lastSuccess != nil)
            #expect(lookedInto().days.flatMap(\.blocks).map(\.event.eventId) == [70])
        }
    }

    /// The bell popover closes 2 s into the Undo offer and opens again 10 s later: the offer has ended.
    /// Hovering Undo holds it, and leaving gives the full time again.
    @Test func undoEndsOnTimeEvenWhileNoListIsShowing() {
        let activity = NewHomeActivity()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let deadline = activity.startUndoCountdown(at: start, duration: 4)
        #expect(activity.startUndoCountdown(at: start.addingTimeInterval(12), duration: 4) == deadline)
        activity.pauseUndoCountdown()
        #expect(activity.startUndoCountdown(at: start.addingTimeInterval(12), duration: 4) == start.addingTimeInterval(16))
    }

    /// With the list focused, a refresh that changes other rows brings the focused row back only while it is
    /// on screen; after the person scrolled it out of view, the list stays where they left it.
    @Test func aFocusedListOnlyReturnsToItsRowWhileTheRowIsInView() {
        #expect(NewHomeNotifications.revealsCursorAfterRowsChange(listFocused: true, cursor: "a", next: "a", cursorOnScreen: true))
        #expect(!NewHomeNotifications.revealsCursorAfterRowsChange(listFocused: true, cursor: "a", next: "a", cursorOnScreen: false))
        #expect(!NewHomeNotifications.revealsCursorAfterRowsChange(listFocused: false, cursor: "a", next: "a", cursorOnScreen: true))
        #expect(!NewHomeNotifications.revealsCursorAfterRowsChange(listFocused: true, cursor: "a", next: "b", cursorOnScreen: true))
    }

    @Test func notificationCommandZBelongsToTheListWhileUndoIsAvailable() {
        #expect(NewHomeInput.handlesNotificationUndo(listFocused: true, hasUndo: true, modifiers: .command))
        #expect(!NewHomeInput.handlesNotificationUndo(listFocused: false, hasUndo: true, modifiers: .command))
        #expect(!NewHomeInput.handlesNotificationUndo(listFocused: true, hasUndo: false, modifiers: .command))
        #expect(!NewHomeInput.handlesNotificationUndo(listFocused: true, hasUndo: true, modifiers: [.command, .shift]))
    }

    @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func focusedNotificationInlineActionsMeetTextContrast(_ scheme: ColorScheme, inPopover: Bool) {
        let tokens = NewUITokens(scheme: scheme)
        let surface = (inPopover ? tokens.notificationPopoverSurface : tokens.canvas).resolve(in: EnvironmentValues())
        let appearance = tokens.notificationActionFocus(inPopover: inPopover)

        for actionFill in [appearance.fill, appearance.pressedFill] {
            for rowFocused in [false, true] {
                let fill = tokens.notificationRowFill(expanded: true, focused: rowFocused, hovered: false, inPopover: inPopover)
                let background = composite(actionFill, over: composite(fill, over: surface))
                let destination = contrast(appearance.ink, on: background)
                let clear = contrast(appearance.ink, on: composite(tokens.tint, over: background))
                #expect(destination >= 4.5, "Focused destination action (row focus: \(rowFocused)) is \(destination):1")
                #expect(clear >= 4.5, "Focused Clear action (row focus: \(rowFocused)) is \(clear):1")
            }

            for expanded in [false, true] {
                let fill = tokens.notificationRowFill(expanded: expanded, focused: true, hovered: false, inPopover: inPopover)
                let background = composite(tokens.tint, over: composite(actionFill, over: composite(fill, over: surface)))
                let stack = contrast(appearance.ink, on: background)
                #expect(stack >= 4.5, "Focused stack action (expanded: \(expanded)) is \(stack):1")
            }
        }
    }

    @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func pressedNotificationsKeepSecondaryTextReadable(_ scheme: ColorScheme, inPopover: Bool) {
        let tokens = NewUITokens(scheme: scheme)
        let surface = (inPopover ? tokens.notificationPopoverSurface : tokens.canvas).resolve(in: EnvironmentValues())
        let muted = tokens.notificationRowSecondary(inPopover: inPopover)
        for (expanded, focused) in [(true, false), (true, true), (false, true)] {
            let fill = tokens.notificationRowFill(expanded: expanded, focused: focused, hovered: false, inPopover: inPopover)
            let press = tokens.notificationRowPress(expanded: expanded, focused: focused, hovered: false, inPopover: inPopover)
            let ratio = contrast(muted, on: composite(press, over: composite(fill, over: surface)))
            #expect(ratio >= 4.5, "Pressed (expanded: \(expanded), focused: \(focused)) is \(ratio):1")
        }
    }

    @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func notificationBadgesMeetContrast(_ scheme: ColorScheme, inPopover: Bool) {
        let tokens = NewUITokens(scheme: scheme)
        let surface = (inPopover ? tokens.notificationPopoverSurface : tokens.canvas).resolve(in: EnvironmentValues())
        let secondary = tokens.notificationRowSecondary(inPopover: inPopover)
        let kindFill = inPopover && scheme == .light ? Color(white: 0.92) : Color(surface)
        let states = [(false, false, false), (false, false, true), (false, true, false),
                      (true, false, false), (true, true, false)]
        for (expanded, focused, hovered) in states {
            let fill = tokens.notificationRowFill(expanded: expanded, focused: focused, hovered: hovered, inPopover: inPopover)
            let row = composite(fill, over: surface)
            let press = tokens.notificationRowPress(expanded: expanded, focused: focused, hovered: hovered, inPopover: inPopover)
            for pressed in [false, true] {
                let backdrop = pressed ? composite(press, over: row) : row
                let background = composite(tokens.notificationNeutralAvatar, over: backdrop)
                let ratio = contrast(secondary, on: background)
                #expect(ratio >= 3, "Person placeholder is \(ratio):1")
                let initialsRatio = contrast(tokens.notificationPersonInitialsInk, on: background)
                #expect(initialsRatio >= 4.5,
                        "Person initials (expanded: \(expanded), focused: \(focused), pressed: \(pressed)) are \(initialsRatio):1")
            }
        }

        for course in tokens.coursePalette {
            let tint = course.tint.resolve(in: EnvironmentValues())
            #expect(contrast(tokens.courseInk, on: tint) >= 4.5)
        }
        #expect(contrast(secondary, on: kindFill.resolve(in: EnvironmentValues())) >= 3)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func focusedPastEventCourseBarsMeetIncreasedContrast(_ scheme: ColorScheme) {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        environment._colorSchemeContrast = .increased
        let tokens = NewUITokens(scheme: scheme, increaseContrast: true)
        let look = NewScheduleBlockLook(tokens: tokens, state: .past)
        let surface = look.fill.resolve(in: environment)
        let background = composite(tokens.eventFocus, over: surface, environment: environment)
        for course in tokens.coursePalette {
            let stripe = composite(course.hue.opacity(look.barOpacity), over: background, environment: environment)
            let ratio = contrast(Color(stripe), on: background)
            #expect(ratio >= 3, "Focused past course bar is \(ratio):1")
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func opaqueBellPopoverSearchMeetsContrastWithReducedTransparency(_ scheme: ColorScheme) {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        environment._accessibilityReduceTransparency = true
        let tokens = NewUITokens(scheme: scheme)
        let surface = NewHomeBell.popoverSurface(scheme).resolve(in: environment)
        #expect(surface.opacity == 1)
        let track = composite(tokens.tint, over: surface, environment: environment)
        let placeholder = tokens.notificationSearchPlaceholder(inPopover: true).resolve(in: environment)
        // Check the surface and a brighter or darker material over it.
        for backdrop in [surface, track] {
            let ratio = contrast(Color(placeholder), on: backdrop)
            #expect(ratio >= 4.5, "Popover search placeholder is \(ratio):1")
        }
    }

    private func contrast(_ ink: Color, on background: Color.Resolved) -> Double {
        let foreground = luminance(composite(ink, over: background))
        let backdrop = luminance(background)
        return (max(foreground, backdrop) + 0.05) / (min(foreground, backdrop) + 0.05)
    }

    private func composite(
        _ color: Color, over background: Color.Resolved, environment: EnvironmentValues = EnvironmentValues()
    ) -> Color.Resolved {
        let foreground = color.resolve(in: environment)
        let alpha = foreground.opacity
        return Color.Resolved(
            red: foreground.red * alpha + background.red * (1 - alpha),
            green: foreground.green * alpha + background.green * (1 - alpha),
            blue: foreground.blue * alpha + background.blue * (1 - alpha)
        )
    }

    private func luminance(_ color: Color.Resolved) -> Double {
        Double(color.linearRed) * 0.2126 + Double(color.linearGreen) * 0.7152 + Double(color.linearBlue) * 0.0722
    }

    @Test func openingKeepsANotificationAndSettlingPersistsOnThisMac() async throws {
        let transport = specTransport { _ in nil }
        try await withActivity(transport) { model, activity in
            #expect(activity.items(in: model).contains { entry in
                if case .site = entry.destination { return true }
                return false
            })
            let item = try #require(activity.items(in: model).first)
            activity.popoverIsOpen = true
            activity.select(item, using: model)
            #expect(activity.selectedID == item.id)
            #expect(activity.popoverIsOpen)
            #expect(activity.items(in: model).contains { $0.id == item.id })

            activity.settle([item.id], using: model)
            #expect(activity.selectedID == nil)
            #expect(!activity.items(in: model).contains { $0.id == item.id })

            let reopened = NewHomeActivity()
            await reopened.load(using: model)
            #expect(!reopened.items(in: model).contains { $0.id == item.id })

            activity.undo(using: model)
            #expect(activity.items(in: model).contains { $0.id == item.id })
            #expect(transport.writes.isEmpty)
        }
    }

    @Test func settlingPreservesTheBytesOfAnUnreadableSettledFile() async throws {
        try await withTestModel { model in
            let file = try #require(model.accountFile("home.activity.json"))
            let folder = file.deletingLastPathComponent()
            let unreadable = Data("invalid saved notification state".utf8)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try unreadable.write(to: file)

            let activity = NewHomeActivity()
            await activity.load(using: model)
            #expect(!FileManager.default.fileExists(atPath: file.path))
            let id = try #require(activity.items(in: model).first?.id)
            activity.settle([id], using: model)

            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            let preserved = try #require(files.first { $0.lastPathComponent.hasPrefix(file.lastPathComponent + ".") })
            #expect(try Data(contentsOf: preserved) == unreadable)
            #expect(try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: file)) == [id])
        }
    }

    @Test func anUnreadableSettledFileThatIsNotCorruptStaysInPlace() async throws {
        try await withTestModel { model in
            let file = try #require(model.accountFile("home.activity.json"))
            let folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let saved = Data(#"["update/1/1"]"#.utf8)
            try saved.write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }

            let activity = NewHomeActivity()
            await activity.load(using: model)
            #expect(FileManager.default.fileExists(atPath: file.path))
            let id = try #require(activity.items(in: model).first?.id)
            activity.settle([id], using: model)
            #expect(activity.saveFailed)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            #expect(try Data(contentsOf: file) == saved)
        }
    }

    /// What was opened is kept as what was cleared is: a file that cannot be read now is not written over.
    @Test func anUnreadableListOfOpenedItemsStaysInPlace() async throws {
        try await withTestModel { model in
            let file = try #require(model.accountFile("home.activity-seen.json"))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let saved = Data(#"["update/1/1"]"#.utf8)
            try saved.write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
            let activity = NewHomeActivity()
            await activity.load(using: model)
            activity.select(try #require(activity.items(in: model).first), using: model)
            #expect(activity.saveFailed)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            #expect(try Data(contentsOf: file) == saved)
        }
    }

    /// A course update and the site's notice of it are one thing, whichever of the two could be read.
    @Test(arguments: [true, false])
    func aClearedNoticeStaysClearedUnderItsOtherID(noticeFirst: Bool) async throws {
        let updatesFail = OSAllocatedUnfairLock(initialState: noticeFirst)
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "courses/{id}/stream/v1":
                guard request.path.contains("/12/") else { return .json(FixtureResponses.page("", count: 0)) }
                if updatesFail.withLock({ $0 }) { return .json("{}", status: 500) }
                return .json(FixtureResponses.page(
                    #"{"NotificationId":501,"Text":"Reading posted","Url":"/course/12","PublishedDate":"2026-10-30T10:00:00Z"}"#, count: 1))
            case "notifications/v2":
                return .json(FixtureResponses.page(
                    #"{"NotificationId":711,"Text":"Reading posted","ContentUrl":"/course/12","PublishedDate":"2026-10-30T10:00:00Z","IsRead":false}"#, count: 1))
            default:
                return nil
            }
        }
        @MainActor func shown(_ activity: NewHomeActivity, _ model: AppModel) -> [String] {
            activity.items(in: model).filter { $0.title == "Reading posted" }.map(\.id)
        }
        try await withActivity(transport) { model, activity in
            let first = shown(activity, model)
            try #require(first.count == 1 && first[0].hasPrefix("notification/") == noticeFirst, "\(first)")
            activity.settle(Set(first), using: model)
            #expect(shown(activity, model).isEmpty)
            if noticeFirst {
                updatesFail.withLock { $0 = false }
                await activity.load(using: model, refreshing: true)
                #expect(shown(activity, model).isEmpty)
            } else {
                let saved = try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: try #require(model.accountFile("home.activity.json"))))
                #expect(saved.contains("notification/711"), "the notice alone, on a day the updates fail, comes back")
            }
            activity.undo(using: model)
            #expect(shown(activity, model).count == 1)
        }
    }

    @Test func bellCountsConfirmedUnreadAndRemembersOpenedItems() async throws {
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "courses/{id}/stream/v1":
                guard request.path.contains("/12/") else { return .json(FixtureResponses.page("", count: 0)) }
                return .json(FixtureResponses.page(#"""
                    {"NotificationId":501,"Text":"Reading posted","Url":"/course/12","PublishedDate":"2026-10-30T10:00:00Z"},
                    {"NotificationId":502,"Text":"Read update","Url":"/course/12","PublishedDate":"2026-10-29T10:00:00Z"},
                    {"NotificationId":503,"Text":"Stream-only update","Url":"/course/12","PublishedDate":"2026-10-28T10:00:00Z"}
                    """#, count: 3))
            case "notifications/v2":
                return .json(FixtureResponses.page(#"""
                    {"NotificationId":1,"Text":"Reading posted","ContentUrl":"/course/12","PublishedDate":"2026-10-30T10:00:00Z","IsRead":false},
                    {"NotificationId":2,"Text":"Read update","ContentUrl":"/course/12","PublishedDate":"2026-10-29T10:00:00Z","IsRead":true}
                    """#, count: 2))
            default:
                return nil
            }
        }
        try await withActivity(transport) { model, activity in
            let items = activity.items(in: model)
            let unread = items.filter(\.isUnread)
            #expect(items.count(where: { $0.title == "Reading posted" }) == 1)
            #expect(items.contains { $0.title == "Read update" && !$0.isUnread })
            #expect(items.contains { $0.title == "Stream-only update" && !$0.isUnread })
            #expect(unread.count == 2) // One site notification represented by its course update, and one message.
            let update = try #require(unread.first { $0.title == "Reading posted" })
            guard case .update = update.destination else {
                Issue.record("Expected the course update to represent the site notification")
                return
            }
            activity.select(update, using: model)
            #expect(activity.items(in: model).count(where: \.isUnread) == 1)

            let reopened = NewHomeActivity()
            await reopened.load(using: model)
            #expect(reopened.items(in: model).contains { $0.id == update.id && !$0.isUnread })
            #expect(reopened.items(in: model).count(where: \.isUnread) == 1)
            #expect(transport.writes.isEmpty)
        }
    }

    /// One unread notice, and a second one once the switch is on.
    private static func growingNotifications() -> (RecordingTransport, OSAllocatedUnfairLock<Bool>) {
        let includeSecond = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "notifications/v2" else { return nil }
            let notices = [("First", 10), ("Second", 11)].prefix(includeSecond.withLock { $0 } ? 2 : 1).map { name, hour in
                #"{"NotificationId":\#(hour),"Text":"\#(name) notice","ContentUrl":"/course/12","PublishedDate":"2026-10-30T\#(hour):00:00Z","IsRead":false}"#
            }
            return .json(FixtureResponses.page(notices.joined(separator: ","), count: notices.count))
        }
        return (transport, includeSecond)
    }

    @Test func bellBouncesOnlyWhenUnreadCountRisesAfterARefresh() async throws {
        let (transport, includeSecond) = Self.growingNotifications()
        try await withActivity(transport) { model, activity in
            #expect(activity.unreadCount(in: model) > 0)
            #expect(activity.bellBounceCount == 0)

            let firstUnread = activity.items(in: model).first { $0.isUnread }
            let first = try #require(firstUnread)
            activity.settle([first.id], using: model)
            #expect(activity.bellBounceCount == 0)

            activity.undo(using: model)
            #expect(activity.bellBounceCount == 0)

            await activity.load(using: model, refreshing: true)
            #expect(activity.bellBounceCount == 0)

            includeSecond.withLock { $0 = true }
            await activity.load(using: model, refreshing: true)
            #expect(activity.bellBounceCount == 1)
        }
    }

    @Test func theFirstRefreshOnActivationAfterLaunchDoesNotBounceTheBell() async throws {
        let (transport, includeSecond) = Self.growingNotifications()
        try await withActivity(transport) { model, activity in
            let before = activity.unreadCount(in: model)

            // The window activates just after launch and catches the list up with the site.
            includeSecond.withLock { $0 = true }
            await activity.refreshOnActivation(using: model)
            #expect(activity.unreadCount(in: model) > before)
            #expect(activity.bellBounceCount == 0)
        }
    }

    @Test func datedTasksSortByFirstSeenAndUndatedTasksAreHidden() async throws {
        let now = Date()
        let newer = now.addingTimeInterval(86_400).ISO8601Format()
        let older = now.addingTimeInterval(-86_400).ISO8601Format()
        let deadline = now.addingTimeInterval(21 * 86_400)
        func tasks(due: Date) -> ReadResponse {
            .json(FixtureResponses.page("""
                {"TaskId":801,"Title":"Dated task","LocationId":12,"Url":"/assignment/801","Deadline":"\(due.ISO8601Format())"},
                {"TaskId":802,"Title":"Undated task","LocationId":12},
                {"TaskId":803,"Title":"Placeholder deadline","LocationId":12,"Deadline":"9000-01-01T00:00:00Z"}
                """, count: 3))
        }
        let taskResponse = OSAllocatedUnfairLock(initialState: tasks(due: deadline))
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "courses/{id}/stream/v1":
                guard request.path.contains("/12/") else { return .json(FixtureResponses.page("", count: 0)) }
                return .json(FixtureResponses.page("""
                    {"NotificationId":501,"Text":"Newer update","PublishedDate":"\(newer)"},
                    {"NotificationId":502,"Text":"Older update","PublishedDate":"\(older)"}
                    """, count: 2))
            case "tasks/v1":
                return taskResponse.withLock { $0 }
            case "notifications/v2":
                return .json(FixtureResponses.page("""
                    {"NotificationId":701,"Text":"Assignment posted","Type":"Assignment",
                     "Url":"/assignment/801","PublishedDate":"\(older)"}
                    """, count: 1))
            default:
                return nil
            }
        }
        try await withActivity(transport) { model, activity in
            @MainActor func titles(in activity: NewHomeActivity) -> [String] {
                activity.items(in: model).filter { $0.courseId == 12 }.map(\.title)
            }
            #expect(titles(in: activity) == ["Newer update", "Dated task", "Older update"])

            let stateURL = try #require(model.accountFile("home.activity-task-first-seen.json"))
            let firstSeen = try Data(contentsOf: stateURL)
            let saved = try JSONDecoder().decode([Int: Date].self, from: firstSeen)
            let firstSeenDate = try #require(saved[801])
            #expect((now...Date()).contains(firstSeenDate))
            // The assignment notification is the dated task, not a second row.
            #expect(!activity.items(in: model).contains { $0.id == "notification/701" })

            taskResponse.withLock { $0 = .json(FixtureResponses.page("", count: 0)) }
            await model.tasks.refresh()
            #expect(model.tasks.all.isEmpty)
            #expect(titles(in: activity) == ["Newer update", "Older update"])
            #expect(try Data(contentsOf: stateURL) == firstSeen)

            taskResponse.withLock { $0 = .json("{}", status: 500) }
            await model.tasks.refresh()
            guard case .failed = model.tasks.state.phase else {
                Issue.record("Expected a failed task refresh")
                return
            }
            #expect(try Data(contentsOf: stateURL) == firstSeen)

            guard case .ready(let person) = model.authState else {
                Issue.record("Expected a signed-in fixture account")
                return
            }
            await model.installWebsiteIdentityForTesting(person)
            #expect(model.tasks.firstSeen[801] == firstSeenDate)
            #expect(model.tasks.all.isEmpty)

            let revisedDeadline = tasks(due: deadline.addingTimeInterval(86_400))
            taskResponse.withLock { $0 = revisedDeadline }
            await model.tasks.refresh()
            await model.courses.refresh()
            let reopened = NewHomeActivity()
            await reopened.load(using: model)
            #expect(titles(in: reopened) == ["Newer update", "Dated task", "Older update"])
            #expect(try Data(contentsOf: stateURL) == firstSeen)
        }
    }

    @Test func aRefreshDuringTheFirstLoadStillRefreshesTheNotifications() async throws {
        let transport = specTransport { _ in nil }
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            let activity = NewHomeActivity()
            let before = transport.requests.count { $0.routeTemplate == "notifications/v2" }
            let first = Task { await activity.load(using: model) }
            await Task.yield()
            await activity.load(using: model, refreshing: true)
            await first.value
            let reads = transport.requests.count { $0.routeTemplate == "notifications/v2" } - before
            #expect(reads >= 2)
        }
    }

    @Test(arguments: [("Open task posted", "Completed"), ("", "Submitted"), ("", "HandedIn"), ("", "Done")])
    func assignmentNotificationsFollowTheTaskRulesAndNeverDuplicateATask(text: String, finished: String) async throws {
        let soon = Date().addingTimeInterval(7 * 86_400).ISO8601Format()
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "tasks/v1":
                return .json(FixtureResponses.page("""
                    {"TaskId":811,"Title":"Open task","LocationId":12,"Url":"/assignment/811","Deadline":"\(soon)"},
                    {"TaskId":812,"Title":"Submitted task","LocationId":12,"Url":"/assignment/812","Deadline":"\(soon)","Status":"\(finished)"},
                    {"TaskId":813,"Title":"Archived task","LocationId":9999,"Url":"/assignment/813","Deadline":"\(soon)"}
                    """, count: 3))
            case "notifications/v2":
                return .json(FixtureResponses.page("""
                    {"NotificationId":711,"Text":"\(text)","Type":"Assignment","Url":"/assignment/811","IsRead":false},
                    {"NotificationId":712,"Text":"Submitted task posted","Type":"Assignment","Url":"/assignment/812"},
                    {"NotificationId":713,"Text":"Archived task posted","Type":"Assignment","Url":"/assignment/813"},
                    {"NotificationId":714,"Text":"Your work was assessed","Type":"AssignmentAssessed","Url":"/assignment/999"}
                    """, count: 4))
            default:
                return nil
            }
        }
        try await withActivity(transport) { model, activity in
            let items = activity.items(in: model)
            let titles = items.map(\.title)
            #expect(titles.contains("Open task"))
            #expect(!titles.contains("Open task posted"))
            #expect(!titles.contains("Submitted task") && !titles.contains("Submitted task posted"))
            #expect(!titles.contains("Archived task") && !titles.contains("Archived task posted"))
            let open = try #require(items.first { $0.title == "Open task" })
            #expect(open.isUnread && open.siteReadID == "notification/711")
            let feedback = try #require(items.first { $0.title == "Your work was assessed" })
            #expect(feedback.kind == .announcement)
        }
    }

    @Test(arguments: [
        ("en_GB", "Due Thu 23:59", "Due 28 Dec 23:59", "Due 28 Nov 23:59", "Due 8 Jan 2027 23:59"),
        ("da_DK", "Due tors. 23.59", "Due 28. dec. 23.59", "Due 28. nov. 23.59", "Due 8. jan. 2027 23.59"),
    ])
    func dueLineUsesTheWeekdayOnlyWithinTheCurrentWeek(
        localeID: String, thisWeek: String, future: String, lastMonth: String, nextYear: String
    ) throws {
        let locale = Locale(identifier: localeID)
        let calendar = calendar(locale, zone: "Europe/Copenhagen")
        let now = try date("2026-12-02T12:00:00Z")
        var task = NewHomeNotification(id: "task", kind: .task, title: "Test", body: "")
        #expect(task.due(now: now, calendar: calendar, locale: locale) == nil)

        task.deadline = try date("2026-12-03T22:59:00Z")
        #expect(task.due(now: now, calendar: calendar, locale: locale) == thisWeek)
        task.deadline = try date("2026-12-28T22:59:00Z")
        #expect(task.due(now: now, calendar: calendar, locale: locale) == future)
        task.deadline = try date("2026-11-28T22:59:00Z")
        // Past, but with no unfinished task behind it, so not overdue.
        #expect(task.due(now: now, calendar: calendar, locale: locale) == lastMonth)
        task.deadline = try date("2027-01-08T22:59:00Z")
        #expect(task.due(now: now, calendar: calendar, locale: locale) == nextYear)
    }

    /// Today's badge holds the bare number; the other days keep the locale's own date label.
    @Test(arguments: [("nb_NO", "11.", "11"), ("da_DK", "11.", "11"), ("en_US", "11", "11")])
    func todayBadgeDropsTheLocalesOrdinalPeriod(localeID: String, otherDay: String, today: String) throws {
        let locale = Locale(identifier: localeID)
        let calendar = calendar(locale, zone: "Europe/Oslo")
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let date = try date("2026-03-11T12:00:00Z")
        #expect(NewHomeScheduleLayout.dayNumber(date, today: false, style: style, calendar: calendar) == otherDay)
        #expect(NewHomeScheduleLayout.dayNumber(date, today: true, style: style, calendar: calendar) == today)
    }

    /// Red and "Overdue" mark unfinished work past its deadline, as the course's Updates word the same task.
    @Test(arguments: [(nil as String?, "Overdue · Tue 23:59"), ("Submitted", "Due Tue 23:59")])
    func bellMarksUnfinishedWorkPastItsDeadline(status: String?, expected: String) throws {
        let locale = Locale(identifier: "en_GB")
        let calendar = calendar(locale, zone: "Europe/Copenhagen")
        let now = try date("2026-12-02T12:00:00Z")
        let statusField = status.map { #", "Status": "\#($0)""# } ?? ""
        let task = try JSONDecoder().decode(
            StudyTask.self, from: Data(#"{"TaskId": 1, "Title": "Test"\#(statusField)}"#.utf8)
        )
        var item = NewHomeNotification(id: "task", kind: .task, title: "Test", body: "", destination: .task(task))
        item.deadline = try date("2026-12-01T22:59:00Z")
        #expect(item.due(now: now, calendar: calendar, locale: locale) == expected)
        #expect(item.isOverdue(now: now) == (status == nil))
        item.deadline = try date("2026-12-02T22:59:00Z")
        #expect(!item.isOverdue(now: now))
    }

    @Test func messageNotificationRecoversAttachmentLinkMissingFromTheList() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "instantmessages/messagethreads/{id}/messages/v3" else { return nil }
            return .json(#"""
                {"HasMore":false,"Messages":{"EntityArray":[
                    {"MessageId":12,"AttachmentName":"Outline.pdf","AttachmentUrl":"/file/11"}
                ],"Total":1}}
                """#)
        }
        try await withTestModel(transport: transport) { model in
            let message = try JSONDecoder().decode(InstantMessage.self, from: Data(
                #"{"MessageId":12,"AttachmentName":"Outline.pdf"}"#.utf8
            ))
            #expect(await model.files.openMessageAttachment(message, threadId: 300, fromNotification: true) == nil)
            let file = try #require(model.reader.item?.fileURL)
            #expect(FileManager.default.fileExists(atPath: file.path))
            #expect(model.reader.item?.title == "Outline.pdf")
            #expect(model.reader.item?.pagesRequest != nil)
            #expect(transport.requests.filter { $0.routeTemplate == "instantmessages/messagethreads/{id}/messages/v3" }.count == 1)
            #expect(transport.writes.isEmpty)
        }
    }

    @Test func assignmentAttachmentOpensTheSavedFileOrFallsBackToTheAssignment() async throws {
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "tasks/v1":
                return .json(FixtureResponses.page(#"""
                    {"TaskId":801,"Title":"Lab report","LocationId":12,"ElementId":70,
                     "ElementType":"LearningToolElement","Url":"/assignment/70","Deadline":"2026-12-29T10:00:00Z"}
                    """#, count: 1))
            case "assignments/{id}/v1":
                return .json(#"""
                    {"ElementId":70,"Files":[{"FileId":1,"Name":"Outline.pdf","MimeType":"application/pdf","Size":2048},
                     {"FileId":2,"Name":"Appendix.pdf"},{"FileId":3,"Name":"Missing.pdf"}]}
                    """#)
            case "assignments/{id}/files/{id}/v1":
                switch request.path {
                case "/restapi/personal/assignments/70/files/1/v1":
                    return ReadResponse(status: 302, contentType: "",
                        redirectLocation: URL(string: "https://example.itslearning.com/file/11"), body: Data())
                case "/restapi/personal/assignments/70/files/2/v1":
                    return ReadResponse(status: 302, contentType: "",
                        redirectLocation: URL(string: "http://example.itslearning.com/file/11"), body: Data())
                default:
                    return ReadResponse(status: 404, contentType: "", body: Data())
                }
            default:
                return nil
            }
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            let task = try #require(model.tasks.all.first { $0.id == 801 })
            let assignment = try await model.fetch(key: "assignment") { try await $0.assignment(elementId: 70) }
            let attachments = try #require(assignment.files)

            #expect(await model.files.openHomeAssignmentAttachment(attachments[0], task: task) == nil)
            let saved = try #require(model.reader.item?.fileURL)
            #expect(FileManager.default.fileExists(atPath: saved.path))
            #expect(model.reader.item?.title == "Outline.pdf")
            #expect(model.reader.item?.pagesRequest != nil)

            model.reader.close()
            #expect(await model.files.openHomeAssignmentAttachment(attachments[0], task: task) == nil)
            #expect(model.reader.item?.fileURL == saved)
            #expect(transport.requests.filter { $0.routeTemplate == "assignments/{id}/files/{id}/v1" }.map(\.accept) == [.fileRedirect])
            model.reader.close()

            for unavailable in attachments.dropFirst() {
                #expect(await model.files.openHomeAssignmentAttachment(unavailable, task: task) ==
                    URL(string: "https://example.itslearning.com/assignment/70"))
                #expect(model.reader.item == nil)
            }
        }
    }

    @Test func unsupportedAssignmentAttachmentIsNotSavedAndOpensTheAssignment() async throws {
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "tasks/v1":
                return .json(FixtureResponses.page(#"""
                    {"TaskId":801,"Title":"Lab report","LocationId":12,"ElementId":70,
                     "ElementType":"LearningToolElement","Url":"/assignment/70","Deadline":"2026-12-29T10:00:00Z"}
                    """#, count: 1))
            case "assignments/{id}/files/{id}/v1":
                return ReadResponse(status: 302, contentType: "",
                    redirectLocation: URL(string: "https://example.itslearning.com/file/archive"), body: Data())
            default:
                return nil
            }
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            let task = try #require(model.tasks.all.first { $0.id == 801 })
            let file = try JSONDecoder().decode(AssignmentFile.self, from: Data(#"{"FileId":4,"Name":"Bundle.zip"}"#.utf8))
            #expect(await model.files.openHomeAssignmentAttachment(file, task: task) ==
                URL(string: "https://example.itslearning.com/assignment/70"))
            #expect(model.reader.item == nil)
            #expect(await model.account?.files.store.allAssets().isEmpty == true)
        }
    }

    @Test func firstSeenTimesKeepOnlyTasksStillListedAfterACompleteRead() async throws {
        let taskResponse = OSAllocatedUnfairLock(initialState: ReadResponse.json(FixtureResponses.page("""
            {"TaskId":1,"Title":"First","LocationId":12},{"TaskId":2,"Title":"Second","LocationId":12}
            """, count: 2)))
        let transport = specTransport { request in
            request.routeTemplate == "tasks/v1" ? taskResponse.withLock { $0 } : nil
        }
        try await withTestModel(transport: transport) { model in
            await model.tasks.refresh()
            #expect(Set(model.tasks.firstSeen.keys) == [1, 2])

            taskResponse.withLock { $0 = .json("{}", status: 500) }
            await model.tasks.refresh()
            #expect(Set(model.tasks.firstSeen.keys) == [1, 2])

            taskResponse.withLock { $0 = .json(FixtureResponses.page("""
                {"TaskId":2,"Title":"Second","LocationId":12}
                """, count: 1)) }
            await model.tasks.refresh()
            #expect(Set(model.tasks.firstSeen.keys) == [2])
            let saved = try JSONDecoder().decode([Int: Date].self, from: Data(contentsOf: model.tasks.firstSeenFile))
            #expect(saved.keys.sorted() == [2])
        }
    }

    @Test func openedMaterialKeepsOnlyTheNewestFiveHundred() async throws {
        try await withTestModel { model in
            for index in 0..<520 {
                model.study.recordOpenedMaterial(
                    Resource(elementId: index + 1, elementType: "Resource", title: "File \(index)"))
            }
            #expect(model.study.openedMaterial.count == 500)
            let newest = Resource(elementId: 520, elementType: "Resource", title: "File 519")
            let oldest = Resource(elementId: 1, elementType: "Resource", title: "File 0")
            #expect(model.study.openedMaterial.contains(newest.id))
            #expect(!model.study.openedMaterial.contains(oldest.id))
            let saved = try JSONDecoder().decode([String].self, from: Data(contentsOf: model.study.openedMaterialFile))
            #expect(saved.count == 500)
        }
    }

    @Test func scheduleWeekControlsUseTheExistingHeaderHeight() async throws {
        let calendar = calendar()
        let now = try date("2026-03-11T12:00:00Z")
        let days = WeekSchedule.days(events: [], weekContaining: now, calendar: calendar)
        let week = ScheduleWeek(start: ScheduleWeek.start(of: now, calendar: calendar), days: days,
                                state: CollectionState(lastSuccess: now), hasResult: true)
        try await withTestModel { model in
            @MainActor func height(showsControls: Bool) -> CGFloat {
                let schedule = NewHomeSchedule(
                    week: week, scale: NewHomeScheduleScale(days: days, calendar: calendar),
                    now: now, selected: nil, width: 460, availableHeight: 300, todayScroll: 0,
                    select: { _ in }, weekControls: showsControls ? .init(previous: {}, today: {}, next: {}) : nil
                )
                return NSHostingView(rootView: schedule.environment(model).environment(\.calendar, calendar))
                    .fittingSize.height
            }

            #expect(height(showsControls: true) == height(showsControls: false))
        }
    }

    @Test func scheduleWeekControlsStayVisibleWhenTheColumnsScroll() async throws {
        let calendar = calendar()
        let now = try date("2026-03-11T12:00:00Z")
        let days = WeekSchedule.days(events: [], weekContaining: now, calendar: calendar)
        let week = ScheduleWeek(start: ScheduleWeek.start(of: now, calendar: calendar), days: days,
                                state: CollectionState(lastSuccess: now), hasResult: true)
        let width: CGFloat = 240
        try await withTestModel { model in
            try await withKeyboardWindow(
                NewHomeSchedule(
                    week: week, scale: NewHomeScheduleScale(days: days, calendar: calendar),
                    now: now, selected: nil, width: width, availableHeight: 300, todayScroll: 0,
                    select: { _ in }, weekControls: .init(previous: {}, today: {}, next: {})
                )
                .frame(width: width, height: 560, alignment: .top)
                .environment(\.calendar, calendar).environment(\.locale, english).environment(model),
                width: width
            ) { window, host in
                let viewport = window.convertToScreen(host.convert(host.bounds, to: nil))
                // Today shows only away from today's week; the shown week is today's here.
                for label in ["Previous week", "Next week"] {
                    let button = try await Self.accessibilityElement(in: host, description: label) {
                        AccessibilityTree.label(of: $0) == label || AccessibilityTree.title(of: $0) == label
                    }
                    let frame = try #require(button.accessibilityFrame?())
                    #expect(frame.minX >= viewport.minX && frame.maxX <= viewport.maxX,
                            "\(label) should be inside the schedule: \(frame) in \(viewport)")
                }
            }
        }
    }

    @Test func scheduleUsesTimetableParityAndSnapsOnlyTheFirstQuarterHour() throws {
        let calendar = calendar()
        let start = try date("2026-03-09T09:15:00Z")
        let veryNext = start.addingTimeInterval(60)
        let end = start.addingTimeInterval(3600)
        let events = [
            CalendarEvent(eventId: 1, fromDate: start, toDate: end, courseId: 6),
            CalendarEvent(eventId: 2, fromDate: veryNext, toDate: end, courseId: 6),
        ]
        let days = WeekSchedule.days(events: events, weekContaining: start, calendar: calendar)
        let day = try #require(days.first { calendar.isDate($0.date, inSameDayAs: start) })
        let scale = NewHomeScheduleScale(days: days, calendar: calendar)
        #expect(scale.parity == 1)
        #expect(scale.labels.first == 9)
        #expect(NewHomeScheduleScale.start(day.blocks[0], on: day.date, calendar: calendar) == 9)
        #expect(NewHomeScheduleScale.start(day.blocks[1], on: day.date, calendar: calendar) > 9.25)
    }

    private func eventFrames(_ events: [CalendarEvent], week: Date, calendar: Calendar) async throws -> [Int: CGRect] {
        let days = WeekSchedule.days(events: events, weekContaining: week, calendar: calendar)
        let shown = ScheduleWeek(start: ScheduleWeek.start(of: week, calendar: calendar), days: days,
                                 state: CollectionState(lastSuccess: week), hasResult: true)
        var frames: [Int: CGRect] = [:]
        try await withTestModel { model in
            try await withKeyboardWindow(
                NewHomeSchedule(week: shown, scale: NewHomeScheduleScale(days: days, calendar: calendar),
                                now: week, selected: nil, width: 1000, availableHeight: 540, todayScroll: 0, select: { _ in })
                    .frame(height: 560, alignment: .top)
                    .environment(\.calendar, calendar).environment(model),
                width: 1000
            ) { _, host in
                for event in events {
                    let element = try await Self.accessibilityElement(in: host) {
                        AccessibilityTree.label(of: $0)?.contains(event.title ?? "") == true
                    }
                    frames[event.eventId] = try #require(element.accessibilityFrame?())
                }
            }
        }
        return frames
    }

    /// The second's start draws from the hour line, but not over the lecture that ends there.
    @Test(arguments: ["10:15", "10:05"])
    func backToBackLecturesKeepTheWholeColumn(firstEnd: String) async throws {
        let day = try date("2026-03-11T00:00:00Z")
        let frames = try await eventFrames([
            CalendarEvent(eventId: 1, title: "First lecture", fromDate: try date("2026-03-11T09:15:00Z"), toDate: try date("2026-03-11T\(firstEnd):00Z")),
            CalendarEvent(eventId: 2, title: "Second lecture", fromDate: try date("2026-03-11T10:15:00Z"), toDate: try date("2026-03-11T11:15:00Z")),
        ], week: day, calendar: calendar())
        let first = try #require(frames[1]), second = try #require(frames[2])
        #expect(first.minX == second.minX && first.width == second.width, "\(first) beside \(second)")
        // Screen coordinates: the later lecture is lower.
        #expect(second.maxY <= first.minY, "\(first) over \(second)")
    }

    /// The hour labels are the clock's, so 10:00 is at one height on the days around a clock change and on it.
    @Test(arguments: ["2026-03-29", "2026-10-25"])
    func theGridFollowsTheClockOnTheDayItChanges(sunday: String) async throws {
        var calendar = calendar(zone: "Europe/Oslo")
        calendar.firstWeekday = 2
        let noon = try date("\(sunday)T12:00:00Z")
        let events = try (0...1).map { index in
            let day = try #require(calendar.date(byAdding: .day, value: -index, to: noon))
            return CalendarEvent(eventId: index + 1, title: "Lecture \(index + 1)",
                                 fromDate: calendar.date(bySettingHour: 10, minute: 0, second: 0, of: day),
                                 toDate: calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day))
        }
        let frames = try await eventFrames(events, week: noon, calendar: calendar)
        let changed = try #require(frames[1]), ordinary = try #require(frames[2])
        #expect(changed.minY == ordinary.minY && changed.height == ordinary.height, "\(changed) beside \(ordinary)")
    }

    @Test func aFailedReadOffersRetryInTheListAndTheWeek() async throws {
        let fails = OSAllocatedUnfairLock(initialState: true)
        let transport = specTransport { request in
            guard fails.withLock({ $0 }), ["calendar/events/v1", "tasks/v1"].contains(request.routeTemplate) else { return nil }
            return .json("{}", status: 500)
        }
        try await withHome(transport: transport) { model, activity, _, host in
            await activity.load(using: model)
            for id in ["home.redesigned.notifications.retry", "home.redesigned.schedule.retry"] {
                let retry = try await Self.accessibilityElement(in: host, description: id) { $0.accessibilityIdentifier?() == id }
                fails.withLock { $0 = false }
                #expect(retry.accessibilityPerformPress?() == true)
                for _ in 0..<60 where AccessibilityTree.first(in: host, where: { $0.accessibilityIdentifier?() == id }) != nil {
                    try await Self.updateReader(in: host)
                }
                #expect(AccessibilityTree.identified(id, in: host) == nil, "\(id) stayed after a read that worked")
            }
        }
    }

    /// Beside the reader the last day was widened to hold ‹ • › in its header and drew its blocks twice as
    /// wide, in a fuller form than the other days. Its blocks keep the other days' width instead.
    @Test(arguments: [
        // One lane each: the last day draws at the others' width, the rest of its column a margin.
        ([56, 56, 56, 56, 116], [30, 30, 30, 30, 30], [1, 1, 1, 1, 1], true, [56, 56, 56, 56, 56]),
        // Its own two lanes each match one lane of the others, within its column.
        ([56, 56, 56, 56, 116], [30, 30, 30, 30, 80], [1, 1, 1, 1, 2], true, [56, 56, 56, 56, 112]),
        // Two lanes on another day: the last day's single lane matches one lane, not the whole column.
        ([56, 112, 56, 56, 116], [30, 60, 30, 30, 30], [1, 2, 1, 1, 1], true, [56, 112, 56, 56, 56]),
        // Wide enough already, or not widened for the controls: unchanged.
        ([140, 140, 140, 140, 140], [30, 30, 30, 30, 30], [1, 1, 1, 1, 1], true, [140, 140, 140, 140, 140]),
        ([56, 116], [30, 30], [1, 1], false, [56, 116]),
    ] as [([CGFloat], [CGFloat], [Int], Bool, [CGFloat])])
    func narrowWeekDrawsTheLastDayAtTheOtherDaysWidth(
        columns: [CGFloat], minimums: [CGFloat], lanes: [Int], widened: Bool, expected: [CGFloat]
    ) {
        #expect(NewHomeScheduleLayout.blockWidths(columns, minimums: minimums, lanes: lanes,
                                                  widenedForControls: widened) == expected)
    }

    @Test func scheduleMonthAreaFitsAdjacentMonthLabelsInSampleLocales() {
        typealias Layout = NewHomeScheduleLayout
        for identifier in ["en_US", "da_DK", "de_DE", "fi_FI", "fr_FR", "nb_NO"] {
            let locale = Locale(identifier: identifier)
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = locale
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .month(.abbreviated)
            let font = NSFont.systemFont(ofSize: NewUITokens.TextSize.secondary.rawValue, weight: .semibold)
            let measure: (String) -> CGFloat = { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
            let area = Layout.monthAreaWidth(calendar: calendar, locale: locale, compact: false, measure: measure)
            let single = Layout.monthAreaWidth(calendar: calendar, locale: locale, compact: true, measure: measure)
            #expect(single <= area)
            let first = Date(timeIntervalSinceReferenceDate: 0)
            for offset in 0..<12 {
                let a = calendar.date(byAdding: .month, value: offset, to: first)!
                let b = calendar.date(byAdding: .month, value: offset + 1, to: first)!
                let label = Layout.monthRangeLabel(a.formatted(style), b.formatted(style))
                #expect(measure(label) <= area,
                        "\(label) must fit the month area in \(identifier)")
            }
        }
    }

    @Test(arguments: [460.0, 600.0])
    func scheduleMonthAndHourLabelsStayPutAcrossWeeks(width: CGFloat) async throws {
        var mondayCalendar = calendar()
        mondayCalendar.firstWeekday = 2
        let calendar = mondayCalendar
        let oneMonth = try date("2026-03-11T12:00:00Z")
        let twoMonths = try date("2026-04-01T12:00:00Z")
        try await withTestModel { model in
            @MainActor func positions(of now: Date) async throws -> (month: CGFloat, hour: CGFloat, monthWidth: CGFloat) {
                let event = CalendarEvent(eventId: 1, title: "Lecture", fromDate: now, toDate: now.addingTimeInterval(3600))
                let days = WeekSchedule.days(events: [event], weekContaining: now, calendar: calendar)
                let week = ScheduleWeek(start: ScheduleWeek.start(of: now, calendar: calendar), days: days,
                                        state: CollectionState(lastSuccess: now), hasResult: true)
                var bounds: [NewHomeScheduleAxisBounds.Label: CGRect] = [:]
                try await withKeyboardWindow(
                    NewHomeSchedule(week: week, scale: NewHomeScheduleScale(days: days, calendar: calendar),
                                    now: now, selected: nil, width: width, availableHeight: 340, todayScroll: 0,
                                    select: { _ in })
                        .frame(width: width, height: 560, alignment: .topLeading)
                        .overlayPreferenceValue(NewHomeScheduleAxisBounds.self) { anchors in
                            GeometryReader { proxy in
                                let frames = anchors.mapValues { proxy[$0] }
                                Color.clear.onChange(of: frames, initial: true) { _, frames in bounds = frames }
                            }
                        }
                        .environment(\.calendar, calendar).environment(\.locale, english).environment(model),
                    width: width
                ) { _, host in
                    for _ in 0..<20 where bounds[.month] == nil || bounds[.hour(12)] == nil {
                        try await Self.updateReader(in: host)
                    }
                }
                let month = try #require(bounds[.month])
                let hour = try #require(bounds[.hour(12)])
                return (month.minX, hour.minX, month.width)
            }

            let one = try await positions(of: oneMonth)
            let two = try await positions(of: twoMonths)
            #expect(one.month == two.month)
            #expect(one.hour == two.hour)
            #expect(one.month == one.hour)
            if width >= 480 {
                #expect(two.monthWidth > one.monthWidth)
            } else {
                #expect(two.monthWidth == one.monthWidth)
            }
        }
    }

    /// Home opens on a whole hour label, with the last points of a lecture ending on that hour above its line.
    @Test(arguments: [
        (70, 0, 1), // whole
        (70, 40, 1), // enough left to read it
        (70, 61, 0), // the strip above the hour line
        (70, 52, 0.5),
    ] as [(CGFloat, CGFloat, Double)])
    func aLectureCutToAStripAtTheSchedulesTopFadesOut(height: CGFloat, clippedTop: CGFloat, expected: Double) {
        #expect(NewHomeScheduleLayout.topEdgeOpacity(height: height, clippedTop: clippedTop) == expected)
    }

    @Test func scheduleArrowsFindTheNearestEventInTheirDirection() {
        let origin = CGRect(x: 100, y: 120, width: 40, height: 24)
        let events = [
            "left": CGRect(x: 50, y: 120, width: 40, height: 24),
            "right": CGRect(x: 150, y: 125, width: 40, height: 24),
            "rightFar": CGRect(x: 150, y: 260, width: 40, height: 24),
            "up": CGRect(x: 100, y: 60, width: 40, height: 24),
            "down": CGRect(x: 100, y: 160, width: 40, height: 24),
        ]
        #expect(NewHomeScheduleLayout.neighbor(from: origin, toward: .left, in: events) == "left")
        #expect(NewHomeScheduleLayout.neighbor(from: origin, toward: .right, in: events) == "right")
        #expect(NewHomeScheduleLayout.neighbor(from: origin, toward: .up, in: events) == "up")
        #expect(NewHomeScheduleLayout.neighbor(from: origin, toward: .down, in: events) == "down")
        #expect(NewHomeScheduleLayout.neighbor(from: origin, toward: .up, in: [
            "diagonal": CGRect(x: 180, y: 100, width: 40, height: 24),
        ]) == "diagonal")
    }

    @Test func scheduleRevealsFocusedEventsBeyondEitherViewportEdge() {
        #expect(NewHomeScheduleLayout.revealAnchor(event: 0...24, viewport: 20...100) == .top)
        #expect(NewHomeScheduleLayout.revealAnchor(event: 90...114, viewport: 20...100) == .bottom)
        #expect(NewHomeScheduleLayout.revealAnchor(event: 30...60, viewport: 20...100) == nil)
    }

    @Test func nowLineLeavesGapsAroundTextAndKeepsDrawingAcrossEmptySpace() {
        let text = [
            CGRect(x: 5, y: 1, width: 20, height: 15),
            CGRect(x: 23, y: 10, width: 8, height: 15),
            CGRect(x: 45, y: 25, width: 60, height: 15),
        ]
        #expect(NewHomeScheduleLayout.nowSegments(width: 80, y: 15, avoiding: text) == [0..<3, 33..<80])
        #expect(NewHomeScheduleLayout.nowSegments(width: 80, y: 30, avoiding: text) == [0..<43])
        #expect(NewHomeScheduleLayout.nowSegments(width: 80, y: 50, avoiding: text) == [0..<80])
    }

    @Test func scheduleOpeningScrollsOneHourBeforeTheSelectedLecture() {
        #expect(NewHomeScheduleLayout.initialOffset(eventTop: 117, eventHeight: 40, viewport: 100) == 81)
        #expect(NewHomeScheduleLayout.initialOffset(eventTop: 117, eventHeight: 80, viewport: 100) == 97)
        #expect(NewHomeScheduleLayout.initialOffset(eventTop: 15, eventHeight: 24, viewport: 100) == 0)
    }

    @Test func scheduleOpeningKeepsTheWholeHourLabelWhenTheLectureStillFits() {
        let labels: [CGFloat] = [36, 108]
        #expect(NewHomeScheduleLayout.initialOffset(eventTop: 82, eventHeight: 88, viewport: 189,
                                                    labelTops: labels) == 36)
        #expect(NewHomeScheduleLayout.initialOffset(eventTop: 82, eventHeight: 88, viewport: 130,
                                                    labelTops: labels) == 46)
    }

    @Test func scheduleOpeningDoesNotNudgeAGridThatOnlyJustOverflows() {
        // 6.5 pt of overflow, lecture fully visible at the top: the first hour label stays whole.
        #expect(NewHomeScheduleLayout.initialOffset(eventTop: 153, eventHeight: 40, viewport: 371.5,
                                                    labelTops: [0, 72], maxOffset: 6.5) == 0)
        // Real overflow still scrolls to the hour before the lecture.
        #expect(NewHomeScheduleLayout.initialOffset(eventTop: 300, eventHeight: 40, viewport: 200,
                                                    labelTops: [0, 72], maxOffset: 178) == 178)
    }

    @Test func allDayChipsKeepTheirTitleWhereTimedBlocksFallBackToInitials() {
        let layout = NewHomeScheduleLayout.self
        #expect(layout.usesInitials(isAllDay: true, narrow: true, lines: 1, hasSymbol: false) == false)
        #expect(layout.usesInitials(isAllDay: false, narrow: true, lines: 3, hasSymbol: false))
        #expect(layout.usesInitials(isAllDay: false, narrow: false, lines: 1, hasSymbol: false))
        #expect(layout.usesInitials(isAllDay: false, narrow: false, lines: 3, hasSymbol: false) == false)
        #expect(layout.usesInitials(isAllDay: false, narrow: true, lines: 1, hasSymbol: true) == false)
    }

    @Test(arguments: [false, true])
    func pageDownScrollsAfterTheFirstPDFDownload(previewsPDF: Bool) async throws {
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        try await withHomeReader(downloadGate: release.stream, previewsPDF: previewsPDF) { model, window, host, open in
            let opening = try open()
            defer { opening.cancel() }
            for _ in 0..<40 where model.reader.item == nil {
                try await Self.updateReader(in: host)
            }
            try #require(model.reader.item != nil && model.reader.item?.fileURL == nil)
            if previewsPDF {
                _ = try await Self.readerDocument(in: host, pageCount: 1)
            }

            release.continuation.finish()
            await opening.value
            let document = try await Self.readerDocument(in: host, pageCount: 2)
            try await Self.waitForFocus(on: document, in: window, host)
            #expect(window.firstResponder === document)
            let scroll = try #require(document.views(NSScrollView.self).first)
            let originalOffset = scroll.contentView.bounds.origin.y
            window.sendEvent(try NSEvent.key("\u{f72d}", 121, in: window))
            for _ in 0..<10 where scroll.contentView.bounds.origin.y == originalOffset {
                try await Self.updateReader(in: host)
            }
            #expect(scroll.contentView.bounds.origin.y != originalOffset)
        }
    }

    @Test func returningToNewHomeWithAnOpenPDFKeepsFocusOutOfTheReader() async throws {
        try await withHomeReader { model, window, host, open in
            try await open().value
            let document = try await Self.readerDocument(in: host)
            try await Self.waitForFocus(on: document, in: window, host)
            try #require(window.firstResponder === document)

            model.navigation.show(.course(12))
            try await Self.updateReader(in: host)
            try #require(window.makeFirstResponder(nil))
            model.navigation.show(.home)
            try await Self.updateReader(in: host)

            #expect(!(window.firstResponder is LaerPDFView))
        }
    }

    @Test func aDownloadedPDFDoesNotInterruptNotificationSearch() async throws {
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        try await withHomeReader(downloadGate: release.stream) { model, window, host, open in
            let opening = try open()
            defer { opening.cancel() }
            for _ in 0..<40 where model.reader.item == nil {
                try await Self.updateReader(in: host)
            }
            try #require(model.reader.item != nil && model.reader.item?.fileURL == nil)

            var query = ""
            let search = NSHostingView(rootView: NewHomeSearchField(
                text: Binding(get: { query }, set: { query = $0 }), cancel: {}
            ))
            search.frame = CGRect(x: 0, y: 0, width: 180, height: 24)
            window.contentView?.addSubview(search)
            @MainActor func field() -> NewHomeSearchField.Field? {
                search.views(NewHomeSearchField.Field.self).first
            }
            for _ in 0..<200 where field()?.currentEditor() == nil { try await Self.updateReader(in: host) }
            let editor = try #require(field()?.currentEditor())
            try #require(window.firstResponder === editor)
            window.sendEvent(try .key("t", 17, in: window))
            try #require(query == "t")

            release.continuation.finish()
            await opening.value
            _ = try await Self.readerDocument(in: host)
            #expect(window.firstResponder === editor)

            try #require(window.makeFirstResponder(nil))
            try await Self.updateReader(in: host)
            #expect(!(window.firstResponder is LaerPDFView))
        }
    }

    @Test func reopeningTheCurrentPDFReturnsFocusToTheDocument() async throws {
        try await withHomeReader { _, window, host, open in
            try await open().value
            let document = try await Self.readerDocument(in: host)
            try #require(window.firstResponder === document)
            try #require(window.makeFirstResponder(nil))

            try await open().value
            try await Self.updateReader(in: host)
            #expect(window.firstResponder === document)
        }
    }

    private func withHomeReader(
        downloadGate: AsyncStream<Void>? = nil,
        previewsPDF: Bool = false,
        _ body: (AppModel, NSWindow, NSView, @MainActor () throws -> Task<Void, Never>) async throws -> Void
    ) async throws {
        let element = try JSONDecoder().decode(PlanPreview.Element.self, from: Data(
            #"{"id":900,"title":"Handout.pdf","isResource":true}"#.utf8
        ))
        let (defaults, suite) = try makeTestDefaults("HomeReaderFocus")
        defer { discardTestDefaults(defaults, suite: suite) }
        let page = NSView(frame: CGRect(x: 0, y: 0, width: 240, height: 300))
        let firstPage = page.dataWithPDF(inside: page.bounds)
        let document = try #require(PDFDocument(data: firstPage))
        let secondPage = try #require(PDFDocument(data: firstPage)?.page(at: 0))
        document.insert(secondPage, at: 1)
        let pdf = try #require(document.dataRepresentation())
        try await withTestModel(fileFetcher: { resource, preview in
            if previewsPDF {
                try await Task.sleep(for: .milliseconds(80))
                preview?(firstPage)
            }
            if let downloadGate {
                for await _ in downloadGate {}
            }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try pdf.write(to: file)
            return .init(file: file, suggestedName: resource.title, contentType: "application/pdf")
        }) { model in
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760),
                                  styleMask: .titled, backing: .buffered, defer: false)
            let host = NSHostingView(rootView: MainView()
                .environment(model).environment(Updater()).defaultAppStorage(defaults))
            let container = NSView(frame: try #require(window.contentView).bounds)
            host.frame = container.bounds
            host.autoresizingMask = [.width, .height]
            container.addSubview(host)
            window.contentView = container
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()

            try await body(model, window, host) {
                try #require(model.navigation.openPlanElement(element, courseId: 12))
            }
            #expect(!window.isVisible)
        }
    }

    /// Focus follows the document in a later turn, which a busy Mac takes longer to reach.
    private static func waitForFocus(on document: NSView, in window: NSWindow, _ host: NSView) async throws {
        for _ in 0..<200 where window.firstResponder !== document { try await updateReader(in: host) }
    }

    private static func updateReader(in host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
    }

    private static func readerDocument(in host: NSView, pageCount: Int? = nil) async throws -> LaerPDFView {
        func matchingDocument() -> LaerPDFView? {
            host.views(LaerPDFView.self).first {
                pageCount == nil || $0.document?.pageCount == pageCount
            }
        }
        for _ in 0..<40 {
            try await updateReader(in: host)
            if let document = matchingDocument() {
                return document
            }
        }
        return try #require(matchingDocument(),
                            "The opened PDF never reached the reader")
    }

    @Test func trackpadSwipesSettleThePointedRowAndThenItsReplacement() async throws {
        let size = CGSize(width: 310, height: 350)
        let rows = SwipeRows()
        let host = NSHostingView(rootView: VStack(spacing: 0) {
            Color.clear.frame(height: 32)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(rows.ids, id: \.self) { id in
                            Color.clear.frame(height: 56)
                                .background {
                                    NewHomeNotificationSwipe(isEnabled: { !rows.settled.contains(id) }, move: { _ in },
                                                             finish: { dx, _ in
                                        guard dx > 40 else { return }
                                        rows.settled.append(id)
                                        withAnimation(.smooth(duration: 0.24)) { rows.ids.removeAll { $0 == id } }
                                    })
                                }
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                                    rows.frames[id] = $0
                                }
                        }
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 52) }
                .onAppear { rows.scroll = reader }
            }
        })
        let window = unshownWindow(host, size.width, size.height, .borderless, deferred: true)
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        for _ in 0..<20 where rows.scroll == nil || rows.frames[6] == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let initialRow = try #require(rows.frames[6])
        try #require(rows.scroll).scrollTo(5, anchor: .top)
        try await host.layOut(20, until: rows.frames[6] != initialRow)

        @MainActor func swipe(at id: Int) throws {
            let frame = try #require(rows.frames[id])
            try #require((84..<350).contains(frame.midY))
            let event = TrackpadScrollEvent()
            event.target = window
            event.point = CGPoint(x: frame.midX, y: size.height - frame.midY)
            for phase in [NSEvent.Phase.began, .changed, .ended] {
                event.scrollPhase = phase
                _ = NewHomeNotificationSwipe.Area.dispatch(event)
            }
        }

        try swipe(at: 6)
        #expect(rows.settled == [6])
        try await Task.sleep(for: .milliseconds(240))
        host.layoutSubtreeIfNeeded()
        try swipe(at: 7)
        #expect(rows.settled == [6, 7])
        #expect(!window.isVisible)
    }

    @Observable final class SwipeRows {
        var ids = Array(1...12)
        var settled: [Int] = []
        var frames: [Int: CGRect] = [:]
        var scroll: ScrollViewProxy?
    }

    private final class TrackpadScrollEvent: NSEvent {
        var target: NSWindow?
        var point: NSPoint = .zero
        var scrollPhase: NSEvent.Phase = []
        override var window: NSWindow? { target }
        override var locationInWindow: NSPoint { point }
        override var hasPreciseScrollingDeltas: Bool { true }
        override var phase: NSEvent.Phase { scrollPhase }
        override var momentumPhase: NSEvent.Phase { [] }
        override var isDirectionInvertedFromDevice: Bool { true }
        override var scrollingDeltaX: CGFloat { scrollPhase == .changed ? 90 : 0 }
        override var scrollingDeltaY: CGFloat { 0 }
        override var timestamp: TimeInterval { 0 }
    }

    @Test func aRevealedNotificationRowClearsTheBottomOfTheViewport() async throws {
        let id = "fixture-row"
        var scroll: ScrollViewProxy?
        var rowBottom: CGFloat?
        let host = NSHostingView(rootView: ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 160)
                    Color.clear.frame(height: 40)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("fixture-viewport")).maxY } action: {
                            rowBottom = $0
                        }
                        .notificationFocusTarget(id)
                    Color.clear.frame(height: 160)
                }
            }
            .coordinateSpace(name: "fixture-viewport")
            .onAppear { scroll = proxy }
        })
        let window = unshownWindow(host, 200, 100, .borderless, deferred: true)
        defer { window.contentView = nil }
        try await host.layOut(20, every: 50, until: scroll != nil && rowBottom != nil)
        let initialBottom = try #require(rowBottom)
        try #require(initialBottom > 100)
        try #require(scroll).scrollTo(id)
        try await host.layOut(20, every: 50, until: rowBottom != initialBottom)
        let revealedBottom = try #require(rowBottom)
        #expect((40...92).contains(revealedBottom), "Row bottom was \(revealedBottom) in a 100-point viewport")
        #expect(!window.isVisible)
    }

    /// Owner live walk, 8 Dec 2026: Tab into the notifications, Down, and two rows showed a fill. Real focus stayed
    /// on the first row while the cursor moved on, and a hovered row kept its fill.
    @Test func onlyTheKeyboardRowIsFilledWhileTheKeyboardDrivesTheList() {
        // Real focus left on row 1, the cursor on row 2: row 1 is not filled, row 2 is.
        #expect(!NewHomeInput.rowShowsKeyboardFill(listCursor: false, rowOrClearFocused: true, isCursor: false))
        #expect(NewHomeInput.rowShowsKeyboardFill(listCursor: true, rowOrClearFocused: false, isCursor: true))
        // Tab onto a row (real focus, cursor follows) still fills it.
        #expect(NewHomeInput.rowShowsKeyboardFill(listCursor: false, rowOrClearFocused: true, isCursor: true))
        // Opening the search field: SwiftUI can name the list as focused while the field holds the keyboard; no row fills.
        #expect(!NewHomeInput.rowShowsKeyboardFill(listCursor: true, rowOrClearFocused: true, isCursor: true, searchEditing: true))
        // Hover: one row, and none under a key press even when the pointer rests on it.
        #expect(NewHomeInput.rowShowsHover(hoveredID: "a", id: "a", keyboardDriven: false))
        #expect(!NewHomeInput.rowShowsHover(hoveredID: "a", id: "b", keyboardDriven: false))
        #expect(!NewHomeInput.rowShowsHover(hoveredID: "a", id: "a", keyboardDriven: true))
    }

    /// Owner, 9 Dec 2026: opening the notification search made a schedule lecture and a notification look selected,
    /// and closing it cleared them. The hold lasts from the field taking the keyboard until focus is back on the filters.
    @Test func searchHoldsKeyboardFillsFromTheFieldTakingTheKeyboardUntilFocusReturns() {
        let activity = NewHomeActivity()
        activity.searchIsOpen = true
        activity.searchFieldEditingChanged(true)
        #expect(activity.searchFieldIsEditing)
        activity.searchIsOpen = false
        activity.searchFieldEditingChanged(false)
        #expect(activity.searchFieldIsEditing, "the field letting go while the search closes does not end the hold")
        activity.searchFocusReturned()
        #expect(!activity.searchFieldIsEditing)
        activity.searchIsOpen = true
        activity.searchFieldEditingChanged(true)
        activity.searchFieldEditingChanged(false)
        #expect(!activity.searchFieldIsEditing, "clicking out of an open search ends the hold")
    }

    @Test func downFromANotificationRowInThePopoverMovesToTheNextRow() async throws {
        try await withTestModel { model in
            await model.refreshAll()
            let activity = NewHomeActivity()
            await activity.load(using: model)
            let rows = activity.visibleItems(in: NewHomeNotification.displayedStacks(
                activity.items(in: model), filter: nil, query: ""
            ))
            try #require(rows.count >= 2)
            try await withKeyboardWindow(
                NewHomeNotifications(activity: activity, now: Date(), inPopover: true, showUpdates: {})
                    .environment(model),
                width: 340
            ) { window, host in
                let first = try await Self.accessibilityElement(in: host) {
                    $0.accessibilityRole?() == .button
                        && (AccessibilityTree.title(of: $0)?.contains(rows[0].title) == true
                            || AccessibilityTree.label(of: $0)?.contains(rows[0].title) == true)
                }
                first.setAccessibilityFocused?(true)
                try await Self.updateReader(in: host)
                try #require(first.isAccessibilityFocused?() == true)
                _ = window.firstResponder?.tryToPerform(#selector(NSResponder.moveDown(_:)), with: nil)
                try await Self.updateReader(in: host)
                window.sendEvent(try NSEvent.key("\r", 36, in: window))
                try await Self.updateReader(in: host)
                #expect(activity.selectedID == rows[1].id)
            }
        }
    }

    @Test func scheduleMovesDownOnTheFirstPressAfterScrollingBackToTheTop() async throws {
        let calendar = calendar()
        let day = try date("2026-03-11T00:00:00Z")
        let events = [
            CalendarEvent(eventId: 1, title: "First lecture", fromDate: day.addingTimeInterval(8 * 3600),
                          toDate: day.addingTimeInterval(9 * 3600)),
            CalendarEvent(eventId: 2, title: "Second lecture", fromDate: day.addingTimeInterval(11 * 3600),
                          toDate: day.addingTimeInterval(12 * 3600))
        ]
        let days = WeekSchedule.days(events: events, weekContaining: day, calendar: calendar)
        let week = ScheduleWeek(start: ScheduleWeek.start(of: day, calendar: calendar), days: days,
                                state: CollectionState(lastSuccess: day), hasResult: true)
        try await withTestModel { model in
            var selectedLectures: [String?] = []
            try await withKeyboardWindow(
                NewHomeSchedule(week: week, scale: NewHomeScheduleScale(days: days, calendar: calendar),
                                now: day, selected: nil, width: 580, availableHeight: 151, todayScroll: 0,
                                select: { selectedLectures.append($0.event.title) })
                    .frame(height: 560, alignment: .top)
                    .environment(\.calendar, calendar).environment(model),
                width: 580
            ) { window, host in
                let first = try await Self.accessibilityElement(in: host) {
                    AccessibilityTree.label(of: $0)?.contains("First lecture") == true
                }
                first.setAccessibilityFocused?(true)
                try await Self.updateReader(in: host)
                try #require(first.isAccessibilityFocused?() == true)
                let sequence: [(String, UInt16, String)] = [
                    ("\u{F701}", 125, "Second lecture"),
                    ("\u{F700}", 126, "First lecture"),
                    ("\u{F701}", 125, "Second lecture")
                ]
                let scroll = try #require(host.views(NSScrollView.self).first)
                let viewport = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
                for (index, (arrow, code, title)) in sequence.enumerated() {
                    window.sendEvent(try NSEvent.key(arrow, code, in: window))
                    try await Self.updateReader(in: host)
                    let focused = try await Self.accessibilityElement(in: host) {
                        AccessibilityTree.label(of: $0)?.contains(title) == true
                    }
                    #expect(focused.isAccessibilityFocused?() == true, "Press \(index + 1) should focus \(title)")
                    let frame = try #require(focused.accessibilityFrame?())
                    #expect(frame.minY >= viewport.minY - 0.5 && frame.maxY <= viewport.maxY + 0.5,
                            "Press \(index + 1) should reveal \(title): \(frame) in \(viewport)")
                }
                #expect(selectedLectures == sequence.map { Optional($0.2) })
            }
        }
    }

    @Test func theArrowKeysMoveThroughMonthAsThroughWeek() async throws {
        let calendar = calendar()
        let day = try date("2026-03-11T00:00:00Z")
        func event(_ id: Int, _ title: String, days: Int, hour: Int) -> CalendarEvent {
            let start = day.addingTimeInterval(Double(days * 24 + hour) * 3600)
            return CalendarEvent(eventId: id, title: title, fromDate: start, toDate: start.addingTimeInterval(3600))
        }
        let events = [event(1, "First lecture", days: 0, hour: 8), event(2, "Second lecture", days: 0, hour: 11),
                      event(3, "Next day’s lecture", days: 1, hour: 11), event(4, "Next week’s lecture", days: 8, hour: 9)]
        let weeks = [day, day.addingTimeInterval(7 * 86_400)].map { date in
            ScheduleWeek(start: ScheduleWeek.start(of: date, calendar: calendar),
                         days: WeekSchedule.days(events: events, weekContaining: date, calendar: calendar),
                         state: CollectionState(lastSuccess: day), hasResult: true)
        }
        try await withTestModel { model in
            var selected: [String?] = []
            let actions = NewCalendarGridActions(
                details: .constant(nil), openDay: { _ in }, openWeek: { _ in }, selectEvent: { selected.append($0.event.title) },
                selectTask: { _ in }, openTask: { _ in }, clear: {}, eventDetails: { _ in AnyView(EmptyView()) },
                taskDetails: { _ in AnyView(EmptyView()) })
            try await withKeyboardWindow(
                NewCalendarMonth(weeks: weeks, anchor: day, now: day, deadlines: [:], width: 980, height: 560, selected: .none,
                                 actions: actions, navigation: .init(previous: {}, today: {}, next: {}), isToday: true)
                    .environment(\.calendar, calendar).environment(model),
                width: 980
            ) { window, host in
                let first = try await Self.accessibilityElement(in: host) {
                    AccessibilityTree.label(of: $0)?.contains("First lecture") == true
                }
                first.setAccessibilityFocused?(true)
                try await Self.updateReader(in: host)
                try #require(first.isAccessibilityFocused?() == true)
                let sequence: [(String, UInt16, String)] = [
                    ("\u{F701}", 125, "Second lecture"), ("\u{F703}", 124, "Next day’s lecture"),
                    ("\u{F701}", 125, "Next week’s lecture"), ("\u{F700}", 126, "Next day’s lecture")
                ]
                for (arrow, code, title) in sequence {
                    window.sendEvent(try NSEvent.key(arrow, code, in: window))
                    try await Self.updateReader(in: host)
                    let focused = try await Self.accessibilityElement(in: host) {
                        AccessibilityTree.label(of: $0)?.contains(title) == true
                    }
                    #expect(focused.isAccessibilityFocused?() == true, "\(title) should have the keyboard")
                }
                #expect(selected == sequence.map { Optional($0.2) })
            }
        }
    }

    @Test func compactAgendaRevealsAndSelectsTheNextLectureByKeyboard() async throws {
        let calendar = calendar()
        let day = try date("2026-03-11T00:00:00Z")
        let events = (1...3).map { id in
            let start = day.addingTimeInterval(Double(id + 7) * 3600)
            return CalendarEvent(eventId: id, title: "Lecture \(id)", fromDate: start, toDate: start.addingTimeInterval(3600))
        }
        let blocks = WeekSchedule.days(events: events, weekContaining: day, calendar: calendar).flatMap(\.blocks)
        try #require(blocks.count == 3)
        try await withTestModel { model in
            var selectedID: String?
            let agenda = NewHomeCompanionAgenda(
                day: day, blocks: blocks, state: CollectionState(lastSuccess: day), hasResult: true,
                showsControls: true, isToday: true, selectedID: nil, now: day,
                select: { selectedID = $0.id }, controls: .init(previous: {}, today: {}, next: {}), retry: {}
            )
            .frame(width: 285, height: 110)
            .environment(\.calendar, calendar).environment(model)
            try await withKeyboardWindow(agenda, width: 285) { window, host in
                let scroll = try #require(host.views(NSScrollView.self).first)
                let viewport = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
                let first = try await Self.accessibilityElement(in: host) {
                    AccessibilityTree.label(of: $0)?.contains("Lecture 1") == true
                }
                first.setAccessibilityFocused?(true)
                try await Self.updateReader(in: host)
                try #require(first.isAccessibilityFocused?() == true)
                for (index, code) in [(1, 125), (2, 125), (1, 126)] {
                    window.sendEvent(try NSEvent.key(code == 125 ? "\u{F701}" : "\u{F700}", UInt16(code), in: window))
                    for _ in 0..<20 where selectedID != blocks[index].id { try await Self.updateReader(in: host) }
                    try #require(selectedID == blocks[index].id, "The arrow key must select the adjacent lecture")
                    let target = try await Self.accessibilityElement(in: host) {
                        AccessibilityTree.label(of: $0)?.contains("Lecture \(index + 1)") == true
                    }
                    func revealed() -> Bool {
                        guard let frame = target.accessibilityFrame?() else { return false }
                        return frame.minY >= viewport.minY - 0.5 && frame.maxY <= viewport.maxY + 0.5
                    }
                    for _ in 0..<20 where !revealed() { try await Self.updateReader(in: host) }
                    #expect(target.isAccessibilityFocused?() == true)
                    #expect(revealed())
                }
            }
        }
    }

    private func withKeyboardWindow(
        _ view: some View, width: CGFloat,
        body: (NSWindow, NSView) async throws -> Void
    ) async throws {
        let host = NSHostingView(rootView: view)
        let window = unshownWindow(host, width, 560)
        defer { window.contentView = nil }
        try await Self.updateReader(in: host)
        try await body(window, host)
        #expect(!window.isVisible)
    }

    private static func accessibilityElement(
        in host: NSView, description: String = "", matching predicate: (AnyObject) -> Bool
    ) async throws -> AnyObject {
        for _ in 0..<20 {
            if let element = AccessibilityTree.first(in: host, where: predicate) { return element }
            try await updateReader(in: host)
        }
        let element = AccessibilityTree.first(in: host, where: predicate)
        return try #require(element, "\(description)")
    }

    @Test func typingTInTheNotificationSearchFieldTypesAT() async throws {
        try await withHome { model, activity, window, host in
            await activity.load(using: model)
            activity.searchIsOpen = true
            try await host.layOut(100, every: 50, until: !host.views(NewHomeSearchField.Field.self).isEmpty)
            let field = try #require(host.views(NewHomeSearchField.Field.self).first)
            for _ in 0..<20 where field.currentEditor() == nil { try await Task.sleep(for: .milliseconds(50)) }
            try #require(window.firstResponder is NSTextView && field.currentEditor() != nil,
                         "the search field must take focus and edit text")

            let shortcut = try #require(host.views(NewHomeTodayShortcut.KeyView.self).first)
            var todayCalls = 0
            shortcut.action = { todayCalls += 1 }
            let key = try NSEvent.key("t", 17, in: window)
            // A window that is not key never receives keys through NSApp. Run the local monitors
            // that way, then hand the key to the window as AppKit would.
            NSApp.sendEvent(key)
            window.sendEvent(key)
            #expect(todayCalls == 0)
            #expect(field.stringValue == "t")
            #expect(activity.query == "t")
        }
    }

    @Test func theFocusedNotificationSearchFieldTypesAtTheSizeOfItsPlaceholder() async throws {
        try await withHome { model, activity, window, host in
            await activity.load(using: model)
            activity.searchIsOpen = true
            try await host.layOut(100, every: 50, until: !host.views(NewHomeSearchField.Field.self).isEmpty)
            let field = try #require(host.views(NewHomeSearchField.Field.self).first)
            for _ in 0..<20 where field.currentEditor() == nil { try await Task.sleep(for: .milliseconds(50)) }
            let editor = try #require(field.currentEditor() as? NSTextView, "the search field must be editing")
            let size = NewUITokens.nativeFont(.content).pointSize
            #expect(field.font?.pointSize == size)
            #expect(editor.font?.pointSize == size)
            let placeholder = field.placeholderAttributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            #expect(placeholder?.pointSize == size)
        }
    }

    @Test func homeGoesToTodayOnTWhenNoTextIsBeingEdited() async throws {
        try await withHome { _, _, window, host in
            for _ in 0..<20 { await Task.yield() }
            host.layoutSubtreeIfNeeded()
            let shortcut = try #require(host.views(NewHomeTodayShortcut.KeyView.self).first)
            var todayCalls = 0
            shortcut.action = { todayCalls += 1 }
            try #require(window.makeFirstResponder(nil))
            NSApp.sendEvent(try .key("t", 17, in: window))
            #expect(todayCalls == 1)
        }
    }

    enum Cover: CaseIterable { case search, fullReader, welcome }

    /// With something over the page, T has nothing to move that can be seen.
    @Test(arguments: Cover.allCases) func tDoesNotMoveAPageThatIsCovered(cover: Cover) async throws {
        try await withHome { model, _, window, host in
            for _ in 0..<20 { await Task.yield() }
            host.layoutSubtreeIfNeeded()
            switch cover {
            case .search: model.navigation.openPalette()
            case .fullReader: model.reader.isFull = true
            case .welcome: model.onboarding.show(.welcome(2))
            }
            for _ in 0..<20 { await Task.yield() }
            host.layoutSubtreeIfNeeded()
            let shortcut = try #require(host.views(NewHomeTodayShortcut.KeyView.self).first)
            var todayCalls = 0
            shortcut.action = { todayCalls += 1 }
            try #require(window.makeFirstResponder(nil))
            NSApp.sendEvent(try .key("t", 17, in: window))
            #expect(todayCalls == 0)
        }
    }

    private func withHome(
        transport: (any ReadTransport)? = nil, now: Date? = nil,
        _ body: (AppModel, NewHomeActivity, NSWindow, NSView) async throws -> Void
    ) async throws {
        try await withTestModel(transport: transport) { model in
            if transport != nil { await model.refreshAll() }
            let activity = NewHomeActivity()
            let host = NSHostingView(rootView:
                NewHomeView(activity: activity, showUpdates: {}, fixedNow: now)
                    .environment(model).environment(model.navigation)
            )
            let window = unshownWindow(host, 1180, 760)
            defer { window.contentView = nil }
            try await body(model, activity, window, host)
        }
    }

    @Test func aSenderNamedLikeItsGroupIsSaidOnce() {
        #expect(NewHomeActivity.messageTitle(sender: "Example Faculty", group: "Example Faculty") == "Example Faculty")
        #expect(NewHomeActivity.messageTitle(sender: "Sam Teacher", group: "Seminar B") == "Sam Teacher to Seminar B")
    }

    @Test func todayShortcutHandlesOnlyBareTOutsideAnEditor() throws {
        var calls = 0
        let host = NSHostingView(rootView: Color.clear.background { NewHomeTodayShortcut { calls += 1 } })
        let window = unshownWindow(host, 240, 100, .borderless)
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try #require(!window.isVisible)

        let editor = NSTextView(frame: .zero)
        host.addSubview(editor)
        try #require(window.makeFirstResponder(editor))
        NSApp.sendEvent(try .key("t", 17, in: window))
        #expect(calls == 0)

        try #require(window.makeFirstResponder(nil))
        NSApp.sendEvent(try .key("t", 17, .shift, in: window))
        #expect(calls == 0)
        NSApp.sendEvent(try .key("t", 17, in: window))
        #expect(calls == 1)
    }

    /// The first minutes of the Monday before New Year, New Year's Eve, and a Wednesday in the middle of a term.
    @Test(arguments: [[2025, 12, 29, 0, 5], [2026, 12, 31, 10, 0], [2027, 3, 10, 9, 0]])
    func browsingWeeksAndReturningToTodayKeepsTheNextLecture(on day: [Int]) async throws {
        let calendar = Calendar.current
        let now = try #require(calendar.date(from: DateComponents(year: day[0], month: day[1], day: day[2], hour: day[3], minute: day[4])))
        let current = ScheduleWeek.start(of: now, calendar: calendar)
        // Noon two days into next week is within the ten days Home looks ahead on each of them.
        let thisWeek = try #require(calendar.date(byAdding: .day, value: 2, to: current))
        let first = try #require(calendar.date(byAdding: .weekOfYear, value: 1, to: thisWeek))
        let second = try #require(calendar.date(byAdding: .weekOfYear, value: 1, to: first))
        let currentTitle = "Tidal survey"
        let soon = "Shoreline workshop"
        let later = "Estuary workshop"
        // Home reads plans only for the starred courses, and the fixture stars course 12. A plan
        // anywhere else never becomes the upcoming lecture, so Home would open on the calendar's
        // default week, which depends on the weekday, instead of the lecture's week.
        let course = 12
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "calendar/events/v1":
                // This week's is the student's own, so no lecture comes before next week's.
                let events = [(70, currentTitle, thisWeek), (71, soon, first), (72, later, second)].map { id, title, day in
                    let start = day.addingTimeInterval(12 * 3600)
                    let kind = id == 70 ? #""EventType": "Personal""# : #""CourseId": \#(course), "EventType": "Course""#
                    return """
                    {"EventId": \(id), "EventTitle": "\(title)", \(kind),
                     "FromDate": "\(start.ISO8601Format())", "ToDate": "\(start.addingTimeInterval(3600).ISO8601Format())"}
                    """
                }
                return .json(FixtureResponses.page(events.joined(separator: ","), count: events.count))
            case "course/{id}/plans/all/v1":
                let plans = request.path.contains("/\(course)/") ? [
                    FixturePlans.plan(id: 611, title: soon, start: first.addingTimeInterval(12 * 3600),
                                      stop: first.addingTimeInterval(13 * 3600))
                ] : []
                return .json(FixtureResponses.plansPage(plans))
            default:
                return nil
            }
        }
        try await withHome(transport: transport, now: now) { _, _, window, host in
            @MainActor func button(_ name: String) async throws -> AnyObject {
                try await Self.accessibilityElement(in: host, description: name) {
                    AccessibilityTree.label(of: $0) == name || AccessibilityTree.title(of: $0) == name
                }
            }
            @MainActor func expectNextLecture() {
                // The card title is a link named after the lecture it opens.
                let headers = AccessibilityTree.elements(in: host).compactMap { AccessibilityTree.label(of: $0) }
                #expect(headers.contains { $0.hasSuffix(": \(soon)") })
                #expect(!headers.contains { $0.hasSuffix(": \(later)") })
                #expect(!headers.contains { $0.hasSuffix(": \(currentTitle)") })
            }
            @MainActor func waitForEvent(_ title: String, after action: String) async throws {
                _ = try await Self.accessibilityElement(in: host, description: "\(title) after \(action)") {
                    // A course's entry names the course first.
                    AccessibilityTree.label(of: $0).map { $0.contains(" · \(title) · ") || $0.hasPrefix("\(title) · ") } == true
                }
            }

            try await waitForEvent(soon, after: "opening Home")
            expectNextLecture()
            let next = try await button("Next week")
            try #require(next.accessibilityPerformPress?() == true)
            try await waitForEvent(later, after: "pressing Next")
            expectNextLecture()

            let previous = try await button("Previous week")
            try #require(previous.accessibilityPerformPress?() == true)
            try await waitForEvent(soon, after: "pressing Previous")
            expectNextLecture()

            // Each press reads the week its button was built for, so look the button up again after every change.
            let nextAgain = try await button("Next week")
            try #require(nextAgain.accessibilityPerformPress?() == true)
            try await waitForEvent(later, after: "pressing Next again")
            let today = try await button("Today (T)")
            try #require(today.accessibilityPerformPress?() == true)
            try await waitForEvent(currentTitle, after: "pressing Today")
            expectNextLecture()

            let nextFromCurrent = try await button("Next week")
            try #require(nextFromCurrent.accessibilityPerformPress?() == true)
            try await waitForEvent(soon, after: "pressing Next from the current week")
            try #require(window.makeFirstResponder(nil))
            NSApp.sendEvent(try .key("t", 17, in: window))
            try await waitForEvent(currentTitle, after: "typing T")
            expectNextLecture()
        }
    }

    /// The next plan is Monday's. Thursday's lecture has none, but it comes first: Home stays on this week until it is
    /// over, then goes on to Monday's.
    @Test(arguments: [(10, "Tidal survey"), (12, "Shoreline workshop")])
    func aLectureWithoutAPlanComesBeforeNextWeeksPlan(day: Int, expected: String) async throws {
        let calendar = Calendar.current
        let now = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: day, hour: 9)))
        let thursday = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: 11, hour: 12)))
        let monday = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: 15, hour: 12)))
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "calendar/events/v1":
                let events = [(70, "Tidal survey", thursday), (71, "Shoreline workshop", monday)].map { id, title, start in
                    """
                    {"EventId": \(id), "EventTitle": "\(title)", "CourseId": 12, "EventType": "Course",
                     "FromDate": "\(start.ISO8601Format())", "ToDate": "\(start.addingTimeInterval(3600).ISO8601Format())"}
                    """
                }
                return .json(FixtureResponses.page(events.joined(separator: ","), count: events.count))
            case "course/{id}/plans/all/v1":
                let plans = request.path.contains("/12/")
                    ? [FixturePlans.plan(id: 611, title: "Shoreline workshop", start: monday, stop: monday.addingTimeInterval(3600))] : []
                return .json(FixtureResponses.plansPage(plans))
            default:
                return nil
            }
        }
        try await withHome(transport: transport, now: now) { _, _, _, host in
            @MainActor func spoken() -> [String] {
                AccessibilityTree.elements(in: host).compactMap { AccessibilityTree.label(of: $0) }
            }
            // On the card and in the schedule.
            @MainActor func isShown() -> Bool {
                let labels = spoken()
                return labels.contains { $0.hasSuffix(": \(expected)") } && labels.contains { $0.contains(" · \(expected) · ") }
            }
            try await host.layOut(200, until: isShown())
            #expect(isShown(), "\(spoken())")
        }
    }

    /// Today pressed on Friday, and Home left open until Monday: both the week and the narrow column's day move on.
    @Test(arguments: [1180.0, 380.0]) func todayPressedOnFridayIsMondayOnMonday(width: Double) async throws {
        let calendar = Calendar.current
        let friday = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: 12, hour: 9)))
        let monday = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: 15, hour: 9)))
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "calendar/events/v1":
                let events = [(70, "Lab 101", friday), (71, "Lab 202", monday)].map { id, room, day in
                    let start = day.addingTimeInterval(3 * 3600)
                    return """
                    {"EventId": \(id), "EventTitle": "Tidal survey", "CourseId": 12, "EventType": "Course", "LocationTitle": "\(room)",
                     "FromDate": "\(start.ISO8601Format())", "ToDate": "\(start.addingTimeInterval(3600).ISO8601Format())"}
                    """
                }
                return .json(FixtureResponses.page(events.joined(separator: ","), count: events.count))
            case "course/{id}/plans/all/v1":
                return .json(FixtureResponses.plansPage([]))
            default:
                return nil
            }
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            let activity = NewHomeActivity()
            @MainActor func home(_ now: Date) -> some View {
                NewHomeView(activity: activity, showUpdates: {}, fixedNow: now)
                    .environment(model).environment(model.navigation)
            }
            let host = NSHostingView(rootView: home(friday))
            let window = unshownWindow(host, width, 760)
            defer { window.contentView = nil }
            @MainActor func shows(_ room: String) -> Bool {
                AccessibilityTree.elements(in: host).contains { AccessibilityTree.label(of: $0)?.contains(room) == true }
            }
            try await host.layOut(100, until: shows("Lab 101"))
            try #require(shows("Lab 101") && !shows("Lab 202"))
            try #require(window.makeFirstResponder(nil))
            NSApp.sendEvent(try .key("t", 17, in: window))
            try await host.layOut(5)
            try #require(shows("Lab 101"))

            host.rootView = home(monday)
            try await host.layOut(100, until: shows("Lab 202") && !shows("Lab 101"))
            #expect(shows("Lab 202") && !shows("Lab 101"), "Home still shows Friday")
        }
    }

    enum ReadAgain: CaseIterable { case refresh, comingBack }

    /// The week Home opens on can move while the plans are read again. The read then went on with the week from before it,
    /// which dropped the new one: Home said "Loading" until it was left.
    @Test(arguments: ReadAgain.allCases) func aWeekThatMovesOnDuringARefreshStays(way: ReadAgain) async throws {
        let calendar = Calendar.current
        let friday = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: 12, hour: 9)))
        let monday = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: 15, hour: 9)))
        let transport = PausedPlansTransport(paused: SuspendedOperation(), base: specTransport { request in
            switch request.routeTemplate {
            case "calendar/events/v1":
                let events = [(70, "Lab 101", friday), (71, "Lab 202", monday)].map { id, room, day in
                    let start = day.addingTimeInterval(3 * 3600)
                    return """
                    {"EventId": \(id), "EventTitle": "Tidal survey", "CourseId": 12, "EventType": "Course", "LocationTitle": "\(room)",
                     "FromDate": "\(start.ISO8601Format())", "ToDate": "\(start.addingTimeInterval(3600).ISO8601Format())"}
                    """
                }
                return .json(FixtureResponses.page(events.joined(separator: ","), count: events.count))
            case "course/{id}/plans/all/v1":
                return .json(FixtureResponses.plansPage([]))
            default:
                return nil
            }
        })
        try await withTestModel(transport: transport) { model in
            await model.courses.refresh()
            let activity = NewHomeActivity()
            let probe = RefreshProbe<AnyView>.Box()
            @MainActor func home(_ now: Date) -> RefreshProbe<AnyView> {
                RefreshProbe(box: probe) {
                    AnyView(NewHomeView(activity: activity, showUpdates: {}, fixedNow: now)
                        .environment(model).environment(model.navigation))
                }
            }
            let host = NSHostingView(rootView: home(friday))
            let window = unshownWindow(host, 1180, 760)
            defer { window.contentView = nil }
            @MainActor func opens(on day: Date) -> Bool {
                let week = ScheduleWeeks.Request(weekContaining: day, model: model)
                return model.scheduleWeeks.week(week, on: .home).hasResult
            }
            try await host.layOut(100, until: opens(on: friday))
            try #require(opens(on: friday))

            let reading = Task {
                switch way {
                case .refresh: await probe.action?.actions()
                case .comingBack: await model.refreshIfStale()
                }
            }
            try await host.layOut(5)
            await transport.paused.waitUntilStarted()
            host.rootView = home(monday)
            try await host.layOut(100, until: opens(on: monday))
            try #require(opens(on: monday))
            transport.paused.resume()
            await reading.value
            try await host.layOut(40, every: 5)
            #expect(opens(on: monday), "the week on screen was dropped")
        }
    }

    @Test func todayReturnsToTheCurrentWeekEvenWhenHomeOpensOnNextWeek() throws {
        var calendar = calendar()
        calendar.firstWeekday = 2
        let now = try date("2026-03-14T16:00:00Z")
        let landing = WeekSchedule.defaultWeek(now: now, calendar: calendar)
        let current = try date("2026-03-09T00:00:00Z")
        #expect(landing != current)
        var navigation = NewHomeScheduleNavigation()
        #expect(navigation.displayedWeek == nil)
        navigation.showToday(now: now, calendar: calendar)
        #expect(navigation.displayedWeek == current)
        let scroll = navigation.todayScroll
        navigation.showToday(now: now, calendar: calendar)
        #expect(navigation.todayScroll == scroll + 1)
    }
}

/// Holds every read of a course's plans.
private struct PausedPlansTransport: ReadTransport {
    let paused: SuspendedOperation
    let base: RecordingTransport

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        if request.routeTemplate == "course/{id}/plans/all/v1" { await paused.pause() }
        return try await base.send(request)
    }
}
