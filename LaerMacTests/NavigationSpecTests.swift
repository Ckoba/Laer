import AppKit
import Foundation
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// The fixture app's routes, with course plans from `records`.
private func scheduledPlans(_ records: [String]) -> RecordingTransport {
    let body = FixtureResponses.plansPage(records)
    return RecordingTransport(fallback: FixtureTransport()) { request in
        request.routeTemplate == "course/{id}/plans/all/v1" ? .json(body) : nil
    }
}

private func instant(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

private struct SuspendedPlanRead: ReadTransport {
    let gate: SuspendedOperation
    let body: String

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        if request.routeTemplate == "course/{id}/plans/all/v1", request.path.contains("/90/") {
            await gate.pause()
            return .json(body)
        }
        return try await FixtureTransport().send(request)
    }
}

@Suite(.serialized)
@MainActor
struct NavigationSpecTests {
    private func withTestNavigation(
        transport: (any ReadTransport)? = nil, _ body: (AppModel, Navigation) async throws -> Void
    ) async throws {
        try await withTestModel(transport: transport) { model in
            try await body(model, model.navigation)
        }
    }

    /// ⌃⌘1–4 name and order the course tabs as the head does.
    @Test func courseTabShortcutsFollowTheShownHead() async throws {
        try await withTestNavigation { _, navigation in
            #expect(navigation.menuCourseTabs().map(\.title) == ["Plans", "Resources", "Updates", "Calendar"])
        }
    }

    @Test func openingTheFolderAlreadyOpenAddsNoStepBack() async throws {
        try await withTestModel { model in
            await model.courses.refresh()
            let course = try #require(model.courses.all.first?.courseId)
            let navigation = model.navigation
            navigation.show(.home)
            let folder = Resource(elementId: 113, elementType: "Folder", title: "Readings", courseId: course)
            navigation.openStudyFile(folder, courseId: course)
            let opening = navigation.folder(for: course).opening
            navigation.openStudyFile(folder, courseId: course)
            #expect(navigation.folder(for: course).opening != opening, "Resources brings it into view again")
            navigation.goBack()
            #expect(model.selection == .home)
        }
    }

    /// Signing in as someone else starts at Home with no history, and the first moves afterwards stick,
    /// whether or not the main window has appeared yet.
    @Test func movesAfterAnAccountChangeStick() async throws {
        try await withTestNavigation { model, navigation in
            navigation.show(.messages)
            await model.content.loadPlans(courseId: 11)
            let plan = try #require(model.content.plans[11]?.first)
            await model.installWebsiteIdentityForTesting(Person(personId: 2002, fullName: "Second Student"))
            #expect(model.selection == .home)
            #expect(!navigation.canGoBack)

            navigation.show(.upcoming)
            #expect(model.selection == .upcoming)
            navigation.open(plan, courseId: 11)
            navigation.selectCourseTab(.updates, courseId: 11)
            #expect(model.selection == .course(11))
            #expect(navigation.tab(for: 11) == .updates)
            navigation.goBack()
            #expect(navigation.openedPlanId(in: 11) == plan.planId)
            navigation.goBack()
            #expect(model.selection == .upcoming)
        }
    }

    /// At launch the menus reach navigation before anyone has signed in.
    @Test func firstMovesAfterSigningInStick() async throws {
        try await withTestNavigation { model, navigation in
            await model.content.loadPlans(courseId: 11)
            let plan = try #require(model.content.plans[11]?.first)
            await model.signOut()
            navigation.show(.home)
            await model.installWebsiteIdentityForTesting(Person(personId: 2002, fullName: "Second Student"))

            navigation.show(.upcoming)
            #expect(model.selection == .upcoming)
            navigation.open(plan, courseId: 11)
            navigation.selectCourseTab(.updates, courseId: 11)
            #expect(model.selection == .course(11))
            #expect(navigation.tab(for: 11) == .updates)
        }
    }

    @Test func shellDestinationsEachRecordOneMove() async throws {
        try await withTestNavigation { model, navigation in
            let destinations: [AppModel.Selection] = [.upcoming, .calendar, .messages, .course(11), .home]
            for destination in destinations {
                navigation.show(destination)
            }
            for destination in destinations.dropLast().reversed() {
                navigation.goBack()
                #expect(model.selection == destination)
            }
            navigation.goBack()
            #expect(model.selection == .home)
            #expect(!navigation.canGoBack)
            for destination in destinations {
                navigation.goForward()
                #expect(model.selection == destination)
            }
            #expect(!navigation.canGoForward)
        }
    }

    @Test func backRestoresTheCurrentSavedRevisionAtThePreviousPage() async throws {
        try await withTestNavigation { model, navigation in
            let resource = Resource(elementId: 702, elementType: "LearningToolElement", title: "Syllabus.pdf", courseId: 11)
            navigation.show(.course(11))
            navigation.selectCourseTab(.materials, courseId: 11)
            await model.files.download(resource)
            let first = try #require(model.files.saved[resource.id])
            let store = try #require(model.account?.files.store)
            let oldURL = try #require(store.fileURLIfPresent(for: first))
            model.reader.item = ViewerItem(id: resource.id, title: resource.title, fileURL: oldURL, startPage: 2)
            navigation.viewerDidChange()
            navigation.selectCourseTab(.updates, courseId: 11)
            // While another file tab is active, save the new revision into the original tab.
            model.reader.item = ViewerItem(id: "other-file", title: "Other", fileURL: nil)
            await model.files.download(resource, replaceExisting: true)
            let newest = try #require(model.reader.tabs.first(where: { $0.id == resource.id })?.fileURL)
            try #require(newest != oldURL)
            try #require(!FileManager.default.fileExists(atPath: oldURL.path))

            navigation.goBack()
            #expect(navigation.tab(for: 11) == .materials)
            #expect(model.reader.item?.fileURL == newest)
            #expect(model.reader.item?.startPage == 2)
            #expect(model.reader.tabs.first(where: { $0.id == resource.id })?.fileURL == newest)
        }
    }

    @Test func backRestoresTheSavedRevisionAfterItsTabWasClosed() async throws {
        try await withTestNavigation { model, navigation in
            let resource = Resource(elementId: 702, elementType: "LearningToolElement", title: "Syllabus.pdf", courseId: 11)
            navigation.show(.course(11))
            navigation.selectCourseTab(.materials, courseId: 11)
            await model.files.download(resource)
            let store = try #require(model.account?.files.store)
            let original = try #require(model.files.saved[resource.id])
            let oldURL = try #require(store.fileURLIfPresent(for: original))
            let tab = ViewerItem(id: resource.id, title: resource.title, fileURL: oldURL, startPage: 2)
            model.reader.item = tab
            navigation.viewerDidChange()
            model.reader.closeTab(tab)
            navigation.viewerDidChange()

            await model.files.download(resource, replaceExisting: true)
            let revision = try #require(model.files.saved[resource.id])
            let newest = try #require(store.fileURLIfPresent(for: revision))
            try #require(!FileManager.default.fileExists(atPath: oldURL.path))
            try #require(model.reader.tabs.isEmpty)

            navigation.goBack()
            #expect(model.reader.item?.fileURL == newest)
            #expect(model.reader.item?.startPage == 2)
        }
    }

    @Test func changingCourseTabsAndReturningToAPlanRestoresTheExactPlace() async throws {
        try await withTestNavigation { model, navigation in
            await model.content.loadPlans(courseId: 11)
            let plan = try #require(model.content.plans[11]?.first)
            navigation.open(plan, courseId: 11)
            navigation.selectCourseTab(.updates, courseId: 11)
            #expect(navigation.tab(for: 11) == .updates)
            #expect(navigation.openedPlanId(in: 11) == nil)

            navigation.goBack()
            #expect(navigation.tab(for: 11) == .plans)
            #expect(navigation.openedPlanId(in: 11) == plan.planId)
        }
    }

    @Test func homeAndMessageListSelectThreadsInOneMoveEach() async throws {
        try await withTestNavigation { model, navigation in
            navigation.openThread(300)
            navigation.selectThread(301)

            navigation.goBack()
            #expect(model.selection == .messages)
            #expect(navigation.selectedThread == 300)
            navigation.goBack()
            #expect(model.selection == .home)
            #expect(navigation.selectedThread == nil)
            navigation.goForward()
            navigation.goForward()
            #expect(navigation.selectedThread == 301)
        }
    }

    @Test func messagesOpensOnTheConversationItWasLeftIn() async throws {
        try await withTestNavigation { model, navigation in
            navigation.show(.messages)
            navigation.selectThread(300)
            navigation.show(.calendar)
            navigation.show(.messages)
            #expect(navigation.selectedThread == 300)
            navigation.selectThread(nil)
            navigation.show(.home)
            navigation.show(.messages)
            #expect(navigation.selectedThread == nil)
        }
    }

    @Test func notificationAssignmentReplacesTheMountedAssignmentLoader() async throws {
        let transport = RecordingTransport(fallback: FixtureWorld()) { request in
            switch request.routeTemplate {
            case "tasks/v1":
                .json(FixtureResponses.page("""
                    {"TaskId":801,"Title":"First draft","ElementId":70,"ElementType":"LearningToolElement","LocationId":11},
                    {"TaskId":802,"Title":"Second draft","ElementId":71,"ElementType":"LearningToolElement","LocationId":11}
                    """, count: 2))
            case "assignments/{id}/v1" where request.path.contains("/71/"):
                .json(#"{"ElementId":71,"Title":"Second draft","Files":[]}"#)
            default:
                nil
            }
        }
        try await withTestNavigation(transport: transport) { model, navigation in
            await model.tasks.load()
            let first = try #require(model.tasks.all.first { $0.elementId == 70 })
            let second = try JSONDecoder().decode(ParityNotification.self, from: Data(#"""
                {"NotificationId":1,"ContentUrl":"/main.aspx?CourseID=11&ElementID=71&ElementType=131072"}
                """#.utf8))
            navigation.openTask(first, fromHome: true)

            let host = NSHostingView(rootView: UpcomingView().environment(model).environment(navigation))
            let window = unshownWindow(host, 900, 700, .borderless, deferred: true)
            defer { window.contentView = nil }

            @MainActor func readAssignment(_ elementId: Int) async throws -> Bool {
                try await host.layOut(40, every: 25, until: transport.requests.contains {
                    $0.routeTemplate == "assignments/{id}/v1" && $0.path.contains("/\(elementId)/")
                })
            }

            try #require(try await readAssignment(70))
            #expect(navigation.openNotification(second) == nil)
            try #require(navigation.openTask?.elementId == 71)
            #expect(try await readAssignment(71))
        }
    }

    /// Search can open one page task right after another, and Back goes from one to the other.
    @Test func openingAnotherPageTaskShowsItsOwnPage() async throws {
        let transport = RecordingTransport(fallback: FixtureWorld()) { request in
            switch request.routeTemplate {
            case "tasks/v1":
                return .json(FixtureResponses.page("""
                    {"TaskId":801,"Title":"First list","ElementId":70,"ElementType":"CustomActivity","LocationId":11},
                    {"TaskId":802,"Title":"Second list","ElementId":71,"ElementType":"CustomActivity","LocationId":11}
                    """, count: 2))
            case "pages/{id}/v1":
                let isFirst = request.path.contains("/70/")
                return .json(#"""
                    {"elementId": \#(isFirst ? 70 : 71), "title": "\#(isFirst ? "First" : "Second") list", "layout": "OneColumn", "isActive": true,
                     "contentBlocks": [{"contentBlockId": 1, "type": "Text", "order": 1,
                                        "processedText": "<p>\#(isFirst ? "Tidal pools" : "River deltas")</p>"}]}
                    """#)
            default:
                return nil
            }
        }
        try await withTestNavigation(transport: transport) { model, navigation in
            await model.tasks.load()
            let first = try #require(model.tasks.all.first { $0.elementId == 70 })
            let second = try #require(model.tasks.all.first { $0.elementId == 71 })
            navigation.openTask(first, fromHome: true)

            let host = NSHostingView(rootView: UpcomingView().environment(model).environment(navigation))
            let window = unshownWindow(host, 900, 700, .borderless, deferred: true)
            defer { window.contentView = nil }

            @MainActor func shows(_ text: String) async throws -> Bool {
                try await host.layOut(80, every: 25, until: AccessibilityTree.texts(in: host).contains { $0.contains(text) })
            }

            try #require(try await shows("Tidal pools"))
            navigation.openTask(second, fromHome: true)
            #expect(try await shows("River deltas"), "the second task shows the first one's page")
            navigation.goBack()
            try #require(navigation.openTask?.elementId == 70)
            #expect(try await shows("Tidal pools"))
        }
    }

    @Test func openingAndClosingAnAssignmentFromItsListAreSeparateMoves() async throws {
        try await withTestNavigation { model, navigation in
            await model.tasks.load()
            let task = try #require(model.tasks.all.first { $0.taskId == 801 })
            navigation.show(.upcoming)
            navigation.openTask(task)
            navigation.closeTask()

            navigation.goBack()
            #expect(navigation.openTask == task)
            navigation.goBack()
            #expect(model.selection == .upcoming)
            #expect(navigation.openTask == nil)
            navigation.goBack()
            #expect(model.selection == .home)
        }
    }

    @Test func movingPastEitherEndOfTheSidebarLeavesTheReaderExpanded() async throws {
        try await withTestNavigation { model, navigation in
            await model.refreshAll()
            let last = try #require(model.account?.courses.active.last)
            model.reader.openNewTab()
            navigation.show(.home)
            model.reader.setFull(true)
            navigation.moveCourse(by: -1)
            #expect(model.reader.isFull)
            navigation.show(.course(last.courseId))
            model.reader.setFull(true)
            navigation.moveCourse(by: 1)
            #expect(model.reader.isFull)
            navigation.moveCourse(by: -1)
            #expect(!model.reader.isFull)
        }
    }

    /// Next and Previous Course step through the sidebar, which has no Assignments.
    @Test func nextCourseFollowsTheSidebarOnScreen() async throws {
        try await withTestNavigation { model, navigation in
            navigation.show(.home)
            navigation.moveCourse(by: 1)
            #expect(model.selection == .calendar)
            navigation.moveCourse(by: -1)
            #expect(model.selection == .home)
        }
    }

    /// A task's own Back returns to where it was opened from. The task
    /// has already asked about an unsent answer by then, so leaving never asks a second time, and never drops the
    /// draft itself: the task discards it only when the person said so (an attachment still loading is not asked about).
    @Test(arguments: [false, true])
    func aTasksOwnBackReturnsToWhereItWasOpened(hadDraft: Bool) async throws {
        try await withTestNavigation { model, navigation in
            await model.tasks.load()
            let task = try #require(model.tasks.all.first { $0.taskId == 801 })
            navigation.show(.calendar)
            navigation.openTask(task, fromHome: true)
            let elementId = try #require(task.elementId)
            let draft = model.drafts.assignmentDraft(for: elementId)
            navigation.hasDraft = hadDraft
            navigation.leaveTask()

            #expect(model.drafts.assignmentDraft(for: elementId) === draft)
            #expect(navigation.openTask == nil)
            #expect(navigation.pendingMove == nil)
            #expect(model.selection == .calendar)
        }
    }

    @Test func removingRecognizedTextPurgesSavedSearchesInBothDirections() async throws {
        try await withTestNavigation { _, navigation in
            var scanned = SearchHit(id: "ocr", kind: .material, title: "Scan")
            scanned.document = SearchDocumentPosition(resourceKey: "scan", version: "v1", page: 1, recognizedText: true)
            let course = SearchHit(id: "course-11", kind: .course, title: "Course", courseId: 11)
            var state = searchState(for: scanned)
            state.localHits.append(course)
            navigation.openSearchResult(scanned, from: state)
            navigation.forgetRecognizedText()
            navigation.goBack()
            #expect(navigation.paletteRestore?.localHits.map(\.id) == [course.id])
            #expect(navigation.paletteRestore?.selectedID == nil)
            navigation.goForward()
            #expect(navigation.searchTarget == nil)
        }
    }

    @Test func openingAFileAfterACourseSearchKeepsTheCourseInHistory() async throws {
        try await withTestNavigation { model, navigation in
            let hit = SearchHit(id: "course-11", kind: .course, title: "Course", courseId: 11)
            navigation.openSearchResult(hit, from: searchState(for: hit))
            model.reader.item = ViewerItem(id: "file-1", title: "Reading", fileURL: nil)
            navigation.viewerDidChange(at: .now.addingTimeInterval(2))
            navigation.goBack()
            #expect(model.selection == .course(11))
            #expect(!navigation.isPaletteOpen)
        }
    }

    @Test func aDirectMoveDuringSearchArrivalFoldsIntoTheSearchEntry() async throws {
        try await withTestNavigation { model, navigation in
            let hit = SearchHit(id: "course-11", kind: .course, title: "Course", courseId: 11)
            navigation.openSearchResult(hit, from: searchState(for: hit))
            navigation.show(.messages)

            navigation.goBack()
            #expect(model.selection == .home)
            #expect(navigation.paletteRestore?.selectedID == hit.id)
            navigation.goForward()
            #expect(model.selection == .messages)
            #expect(navigation.searchTarget?.id == hit.id)
        }
    }

    @Test func historyRecordsMovesAndRestoresSearchPaletteState() async throws {
        try await withTestNavigation { model, navigation in
            #expect(!navigation.canGoBack && !navigation.canGoForward)

            navigation.show(.course(11))
            #expect(navigation.canGoBack)

            let hit = SearchHit(
                id: "plan-11-601", kind: .plan, title: "Week one",
                courseId: 11, destination: .plan(courseId: 11, planId: 601)
            )
            let returnState = SearchReturnState(
                text: "silted up",
                scope: .everywhere,
                kind: nil,
                fileType: nil,
                selectedID: hit.id,
                visibleCount: 20,
                localHits: [hit],
                onlineHits: [],
                onlineSummary: nil,
                expandedDocuments: []
            )
            navigation.openSearchResult(hit, from: returnState)
            #expect(navigation.openedPlanId(in: 11) == 601)

            navigation.goBack()
            #expect(navigation.isPaletteOpen)
            #expect(navigation.paletteRestore?.text == "silted up")
            #expect(navigation.paletteRestore?.localHits.map(\.id) == [hit.id])
            #expect(navigation.canGoForward)

            navigation.goForward()
            #expect(!navigation.isPaletteOpen)
            #expect(navigation.openedPlanId(in: 11) == 601)
        }
    }

    @Test func unsentDraftBlocksHistoryMoveUntilConfirmed() async throws {
        try await withTestNavigation { model, navigation in
            navigation.show(.messages)
            navigation.hasDraft = true

            navigation.goBack()
            #expect(navigation.pendingMove == .back)
            #expect(model.selection == .messages)

            navigation.move(.back, confirmed: true)
            #expect(navigation.pendingMove == nil)
            #expect(model.selection == .home)
        }
    }

    @Test func confirmedBackDiscardsAnAssignmentDraftEvenIfItsInFlightSubmitFails() async throws {
        try await withTestNavigation { model, navigation in
            await model.tasks.load()
            let task = try #require(model.tasks.all.first { $0.taskId == 801 })
            let elementId = try #require(task.elementId)
            navigation.show(.upcoming)
            navigation.openTask(task)
            let draft = model.drafts.assignmentDraft(for: elementId)
            draft.text = "Discard this fixture"
            navigation.hasDraft = true

            let (started, start) = AsyncStream<Void>.makeStream()
            let (finish, complete) = AsyncStream<Void>.makeStream()
            let result = Task {
                await draft.submit.run {
                    start.yield()
                    start.finish()
                    for await _ in finish {}
                    throw WriteError.unavailable
                }
            }
            for await _ in started {}
            #expect(draft.submit.isRunning)

            navigation.goBack()
            #expect(navigation.pendingMove == .back)
            navigation.move(.back, confirmed: true)
            #expect(navigation.openTask == nil)

            complete.finish()
            #expect(await result.value == false)
            navigation.openTask(task)
            let reopened = model.drafts.assignmentDraft(for: elementId)
            #expect(reopened !== draft)
            #expect(!reopened.hasInput)
        }
    }

    /// Files a teacher added are in Resources; the course's Updates list only what was written.
    @Test(arguments: [("Maja Holm added Slides 12.pptx and problem set.pdf in Ecology.", CourseTab.materials),
                      ("Maja Holm har tilføjet Øvelse.PDF i Ecology", .materials),
                      ("Maja Holm wrote in Ecology. See you at 10.15.", .updates)])
    func anUpdateAboutAddedFilesOpensResources(text: String, tab: CourseTab) async throws {
        try await withTestNavigation { model, navigation in
            await model.courses.refresh()
            var item = try #require(try await ItslearningClient(transport: FixtureTransport()).notifications().first)
            item.text = text
            #expect(navigation.openNotification(item) == nil)
            #expect(model.selection == .course(11))
            #expect(navigation.tab(for: 11) == tab)
        }
    }

    @Test func bellOpensCourseUpdatesAndPlanInTheWindow() async throws {
        try await withTestNavigation { model, navigation in
            await model.courses.refresh()
            let items = try await ItslearningClient(transport: FixtureTransport()).notifications()
            let courseUpdate = try #require(items.first)
            let plan = try #require(items.last)

            #expect(navigation.openNotification(courseUpdate) == nil)
            #expect(model.selection == .course(11))
            #expect(navigation.tab(for: 11) == .updates)

            #expect(navigation.openNotification(plan) == nil)
            #expect(navigation.tab(for: 11) == .plans)
            #expect(navigation.openedPlanId(in: 11) == 601)

            navigation.goBack()
            #expect(navigation.tab(for: 11) == .updates)
            navigation.goBack()
            #expect(model.selection == .home)
            navigation.goForward()
            navigation.goForward()
            #expect(navigation.openedPlanId(in: 11) == 601)
        }
    }

    @Test func scheduledEventOpensThePlanOrSelectsTheCalendarBlock() async throws {
        try await withTestNavigation { model, navigation in
            let start = try Date("2026-10-05T00:00:00Z", strategy: .iso8601)
            let event = CalendarEvent(eventId: 1, title: "Lecture", fromDate: start, courseId: 11)
            await navigation.openScheduledEvent(event, courseId: 11)
            #expect(model.selection == .course(11))
            #expect(navigation.tab(for: 11) == .plans)
            #expect(navigation.openedPlanId(in: 11) == 601)

            let nextWeek = start.addingTimeInterval(7 * 86_400)
            let unmatched = CalendarEvent(eventId: 2, title: "Workshop", fromDate: nextWeek, courseId: 11)
            await navigation.openScheduledEvent(unmatched, courseId: 11)
            #expect(model.selection == .calendar)
            #expect(navigation.searchTarget?.destination == .event(2))
            #expect(navigation.searchTarget?.date == nextWeek)
        }
    }

    @Test(arguments: ["Europe/Copenhagen", "America/New_York"])
    func ambiguousScheduledEventsOpenThePlansList(timeZone: String) async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: timeZone))
        let exact = try Date("2030-03-14T14:00:00Z", strategy: .iso8601)
        let plans = scheduledPlans([
            FixturePlans.plan(id: 1, start: exact, stop: nil, courseId: 11),
            FixturePlans.plan(id: 2, start: exact, stop: nil, courseId: 11),
            FixturePlans.plan(id: 3, start: instant("2030-03-15T19:00:00Z"), stop: nil, courseId: 11),
        ])
        try await withTestNavigation(transport: plans) { model, navigation in
            let tied = CalendarEvent(eventId: 1, fromDate: exact, courseId: 11)
            await navigation.openScheduledEvent(tied, calendar: calendar)
            #expect(model.selection == .course(11))
            #expect(navigation.tab(for: 11) == .plans)
            #expect(navigation.openedPlanId(in: 11) == nil)
            navigation.goBack()
            #expect(model.selection == .home)

            // The only plan on the lecture's day opens even though its times don't overlap.
            let lone = CalendarEvent(eventId: 2, fromDate: exact.addingTimeInterval(86_400), courseId: 11)
            await navigation.openScheduledEvent(lone, calendar: calendar)
            #expect(model.selection == .course(11))
            #expect(navigation.openedPlanId(in: 11) != nil)

        }
    }

    @Test func scheduledLecturesOpenTheirOwnPlansWhenPlanCourseIdsAreZero() async throws {
        let transport = scheduledPlans([
            FixturePlans.plan(id: 611, start: instant("2030-03-11T00:00:00Z"), stop: instant("2030-03-11T23:59:00Z")),
            FixturePlans.plan(id: 612, start: instant("2030-03-14T00:00:00Z"), stop: instant("2030-03-14T23:59:00Z")),
        ])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let monday = try Date("2030-03-11T12:00:00Z", strategy: .iso8601)
        let thursday = try Date("2030-03-14T12:00:00Z", strategy: .iso8601)

        try await withTestNavigation(transport: transport) { model, navigation in
            for (index, (start, planId)) in [(monday, 611), (thursday, 612)].enumerated() {
                let event = CalendarEvent(eventId: index + 1, title: "Lecture", fromDate: start,
                                          toDate: start.addingTimeInterval(2 * 3600), courseId: 11)
                await navigation.openScheduledEvent(event, calendar: calendar)
                #expect(model.selection == .course(11))
                #expect(navigation.openedPlanId(in: 11) == planId)
                navigation.goBack()
                #expect(model.selection == .home)
            }
        }
    }

    @Test func scheduledEventWaitsForAConcurrentCoursePlanRead() async throws {
        let gate = SuspendedOperation()
        let start = instant("2030-03-14T14:00:00Z")
        let body = FixtureResponses.plansPage([FixturePlans.plan(id: 1, start: start, stop: nil)])
        let transport = SuspendedPlanRead(gate: gate, body: body)
        try await withTestNavigation(transport: transport) { model, navigation in
            let read = Task { await model.content.loadPlans(courseId: 90) }
            await gate.waitUntilStarted()
            #expect(model.content.plansState[90]?.phase == .loading)

            let event = CalendarEvent(eventId: 1, fromDate: start, courseId: 90)
            let click = Task { await navigation.openScheduledEvent(event) }
            // Give navigation time to try its own load while the existing read is still held.
            try? await Task.sleep(for: .milliseconds(150))
            #expect(model.selection == .home)
            gate.resume()
            await read.value
            await click.value
            #expect(model.selection == .course(90))
            #expect(navigation.openedPlanId(in: 90) == 1)
        }
    }

    @Test func aCalendarControlSupersedesAPendingPlanLookup() async throws {
        let start = instant("2030-03-10T12:00:00Z")
        let gate = SuspendedOperation()
        let plans = FixtureResponses.plansPage([
            FixturePlans.plan(id: 1, start: start, stop: start + 3600, in: FixtureResponses.profileTimeZone)
        ])
        try await withTestNavigation(transport: SuspendedPlanRead(gate: gate, body: plans)) { model, navigation in
            navigation.show(.calendar)
            let event = CalendarEvent(eventId: 1, fromDate: start, courseId: 90)
            let click = Task { await navigation.openScheduledEvent(event, courseId: 90) }
            await gate.waitUntilStarted()

            // As every control in Calendar does.
            navigation.cancelScheduledEventOpening()
            gate.resume()
            await click.value

            #expect(model.selection == .calendar)
            #expect(navigation.openedPlanId(in: 90) == nil)
        }
    }

    @Test func scheduledEventUsesTheDayInThePlansProfileZone() async throws {
        let zone = FixtureResponses.profileTimeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let day = try #require(calendar.dateInterval(of: .day, for: instant("2026-11-02T13:00:00Z")))
        let lectureStart = day.end.addingTimeInterval(-60)
        try #require(!Calendar.current.isDate(day.start, inSameDayAs: lectureStart))
        let transport = scheduledPlans([
            FixturePlans.plan(id: 1, start: day.start, stop: nil, in: zone),
            FixturePlans.plan(id: 2, start: day.end, stop: nil, in: zone),
        ])

        try await withTestNavigation(transport: transport) { model, navigation in
            await model.content.loadPlans(courseId: 11)
            #expect(model.profileTimeZone == zone)
            #expect(model.content.plans[11]?.compactMap(\.start) == [day.start, day.end])
            let event = CalendarEvent(eventId: 1, fromDate: lectureStart, courseId: 11)
            #expect(model.content.plan(for: event)?.planId == 1)
            await navigation.openScheduledEvent(event)
            #expect(navigation.openedPlanId(in: 11) == 1)
        }
    }

    @Test(arguments: ["Europe/Copenhagen", "America/New_York"], [1, 2])
    func calendarTodayKeepsSaturdayAfternoonInView(timeZone: String, firstWeekday: Int) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: timeZone))
        calendar.firstWeekday = firstWeekday
        let saturday = try Date("2030-03-16T18:00:00Z", strategy: .iso8601)
        let today = ScheduleWeek.today(now: saturday, calendar: calendar)
        let daysSinceWeekStart = firstWeekday == 1 ? 6 : 5
        let weekStart = calendar.date(byAdding: .day, value: -daysSinceWeekStart, to: today.day)
        #expect(today.day == calendar.startOfDay(for: saturday))
        #expect(today.week == weekStart)
        #expect(WeekSchedule.defaultWeek(now: saturday, calendar: calendar) > today.week)

        let event = CalendarEvent(eventId: 1, fromDate: saturday)
        let days = WeekSchedule.days(events: [event], weekContaining: today.week, calendar: calendar)
        let week = ScheduleWeek(start: today.week, days: days, state: CollectionState(), hasResult: true)
        let visible = week.visibleDays(on: .redesignedCalendar, calendar: calendar)
        #expect(visible.first { $0.date == today.day }?.blocks.map(\.event) == [event])
    }

    @Test func scheduleBlockShowsTheEventTitleAndDistinctRoom() {
        let course = Course(courseId: 11, title: "Example course")
        var event = CalendarEvent(eventId: 1, title: "Workshop", courseId: 11)
        event.locationFriendlyName = "Room 204"
        let text = ScheduledEventText(event: event, courses: [course])
        #expect(text.heading == "Example course")
        #expect(text.title == "Workshop")
        #expect(text.room == "Room 204")

        event.locationFriendlyName = "Example course, Fall 30"
        #expect(ScheduledEventText(event: event, courses: [course]).room == nil)
    }

    @Test func nativeLinksOpenTheSpecificAssignmentAndFolder() async throws {
        try await withTestNavigation { model, navigation in
            await model.courses.refresh()
            await model.tasks.load()
            let assignment = try #require(model.absoluteURL("/main.aspx?CourseID=11&ElementID=70&ElementType=131072"))
            #expect(navigation.openSiteLink(assignment))
            #expect(model.selection == .upcoming)
            #expect(navigation.openTask?.taskId == 801)

            let folder = try #require(model.absoluteURL("/Resources?FolderID=701"))
            #expect(navigation.openSiteLink(folder, courseId: 11))
            #expect(model.selection == .course(11))
            #expect(navigation.tab(for: 11) == .materials)
            #expect(navigation.folder(for: 11).path.map(\.elementId) == [701])
        }
    }

    @Test func openingATaskKeepsTheFileBesideIt() async throws {
        try await withTestNavigation { model, navigation in
            await model.tasks.load()
            let file = ViewerItem(id: "file-1", title: "Reading", fileURL: nil)
            model.reader.item = file
            model.reader.isFull = true
            navigation.viewerDidChange()

            let assignment = try #require(model.absoluteURL("/main.aspx?CourseID=11&ElementID=70&ElementType=131072"))
            #expect(navigation.openSiteLink(assignment))
            #expect(navigation.openTask?.taskId == 801)
            #expect(model.reader.item?.id == file.id)
            #expect(!model.reader.isFull)
        }
    }

    /// A sidebar row, shortcut or menu item chosen while the reader fills the window brings the split back,
    /// so the destination shows. The file stays open beside it.
    @Test func choosingADestinationWhileTheReaderIsMaximisedRestoresTheSplit() async throws {
        try await withTestNavigation { model, navigation in
            let file = ViewerItem(id: "file-1", title: "Reading", fileURL: nil)
            model.reader.item = file
            model.reader.isFull = true
            navigation.viewerDidChange()

            navigation.show(.course(11), tab: .materials)
            #expect(model.selection == .course(11))
            #expect(!model.reader.isFull)
            #expect(model.reader.item?.id == file.id)

            // The course stays selected when a Go command changes its section.
            for focused in [false, true] {
                model.reader.setFull(true)
                model.reader.setFocused(focused)
                #expect(model.reader.isFocused == focused)
                let tab: CourseTab = focused ? .updates : .plans
                navigation.selectCourseTab(tab, courseId: 11)
                #expect(navigation.tab(for: 11) == tab)
                #expect(!model.reader.isFull)
                #expect(!model.reader.isFocused)
                #expect(model.reader.item?.id == file.id)
            }

            model.reader.setFull(true)
            navigation.goBack()
            #expect(navigation.tab(for: 11) == .plans)
            #expect(!model.reader.isFull)
            model.reader.setFocused(true)
            navigation.goForward()
            #expect(navigation.tab(for: 11) == .updates)
            #expect(!model.reader.isFocused)
            #expect(model.reader.item?.id == file.id)

            model.reader.isFull = true
            navigation.show(.messages)
            #expect(model.selection == .messages)
            #expect(!model.reader.isFull)
        }
    }

    /// In focus mode the file covers the course, so a plan or folder opened from the course already selected ends it.
    /// A file found with Search shows in focus mode itself.
    @Test func openingSomethingBehindTheFileEndsFocusMode() async throws {
        try await withTestNavigation { model, navigation in
            await model.courses.refresh()
            await model.content.loadPlans(courseId: 11)
            let course = try #require(model.courses.all.first { $0.courseId == 11 })
            let plan = try #require(model.content.plans[11]?.first)
            let file = ViewerItem(id: "file-1", title: "Reading", fileURL: nil)
            navigation.show(.course(11), tab: .plans)
            model.reader.item = file
            navigation.viewerDidChange()

            model.reader.setFocused(true)
            try #require(model.reader.isFocused)
            navigation.openMenuBarLecture(UpcomingLecture(course: course, plan: plan))
            #expect(!model.reader.isFocused, "The menu bar's lecture is behind the file")
            #expect(navigation.openedPlanId(in: 11) == plan.planId)

            let folder = Resource(elementId: 701, elementType: "Folder", title: "Readings", courseId: 11)
            let hits = [
                SearchHit(id: "plan-11-601", kind: .plan, title: "Week one", courseId: 11,
                          destination: .plan(courseId: 11, planId: 601)),
                SearchHit(resource: folder, courseId: 11, context: nil),
            ]
            for hit in hits {
                model.reader.setFocused(true)
                try #require(model.reader.isFocused)
                navigation.openSearchResult(hit, from: searchState(for: hit))
                #expect(model.selection == .course(11))
                #expect(!model.reader.isFocused, "\(hit.id) is behind the file")
                #expect(model.reader.item?.id == file.id)
            }

            let element = try #require(plan.elements?.first { $0.isResource == true })
            let found = SearchHit(resource: navigation.resource(for: element, courseId: 11), courseId: 11, context: nil)
            model.reader.setFocused(true)
            await navigation.openSearchResult(found, from: searchState(for: found))?.value
            #expect(model.reader.item?.id == "LearningToolElement-702")
            #expect(model.reader.isFocused, "The file found shows in focus mode")
        }
    }

    @Test func openingAnotherFileKeepsTheReaderMaximised() async throws {
        try await withTestNavigation { model, navigation in
            model.reader.item = ViewerItem(id: "file-1", title: "Reading", fileURL: nil)
            model.reader.isFull = true
            navigation.viewerDidChange()

            model.reader.item = ViewerItem(id: "file-2", title: "Slides", fileURL: nil)
            navigation.viewerDidChange()
            #expect(model.reader.isFull)
        }
    }

    @Test func unsupportedBellItemOpensCourseUpdates() async throws {
        try await withTestNavigation { model, navigation in
            await model.courses.refresh()
            let item = try JSONDecoder().decode(ParityNotification.self, from: Data(#"""
                {"NotificationId": 9, "Url": "https://example.org/main.aspx?CourseId=11",
                 "ContentUrl":"/main.aspx?CourseId=11&ElementID=70&ElementType=1"}
                """#.utf8))
            #expect(navigation.openNotification(item) == nil)
            #expect(model.selection == .course(11))
            #expect(navigation.tab(for: 11) == .updates)
        }
    }

    @Test func bellLinkWithoutAKnownCourseUsesItsWebsite() async throws {
        try await withTestNavigation { model, navigation in
            await model.courses.refresh()
            let item = try JSONDecoder().decode(ParityNotification.self, from: Data(#"""
                {"NotificationId": 9, "Url": "https://example.org/main.aspx?CourseId=11"}
                """#.utf8))
            #expect(navigation.openNotification(item) == URL(string: "https://example.org/main.aspx?CourseId=11"))
            #expect(model.selection == .home)
        }
    }

    @Test func materialClicksHaveAnExplicitDestinationForEachElementAndKnownTool() async throws {
        try await withTestNavigation { model, navigation in
            let url = try #require(model.absoluteURL("/material"))
            let cases: [(type: String, tool: Int?, destination: Navigation.MaterialDestination)] = [
                ("Folder", nil, .folder),
                ("LearningToolElement", nil, .file),
                ("LearningToolElement", 5, .reader),
                ("LearningToolElement", 5002, .reader),
                ("LearningToolElement", 5009, .file),
                ("CustomActivity", nil, .reader),
                ("Discussion", nil, .reader),
                ("LearningPath", nil, .reader),
                ("Note", nil, .reader),
                ("WebLink", nil, .reader),
                ("SomethingNew", nil, .reader),
            ]
            for row in cases {
                var resource = Resource(elementId: 79, elementType: row.type, title: row.type, courseId: 11,
                                        url: url.absoluteString)
                resource.learningToolId = row.tool
                #expect(navigation.materialDestination(for: resource, courseId: 11) == row.destination,
                        "Element type \(row.type), tool \(row.tool.map(String.init) ?? "unknown")")
                if row.destination == .reader {
                    navigation.openFilesRow(resource, courseId: 11)
                    #expect(navigation.tab(for: 11) == .materials)
                    #expect(navigation.folder(for: 11).reading == resource)
                }
            }
            let orphan = Resource(elementId: 79, elementType: "Note", title: "Orphan", url: url.absoluteString)
            // With no course, only the usable website address remains.
            #expect(navigation.materialDestination(for: orphan, courseId: nil) == .website(url))
        }
    }

    @Test func searchedEventsResolveToTheSamePlanOrSelectedCalendarBlock() async throws {
        try await withTestNavigation { model, navigation in
            let start = try Date("2026-10-05T00:00:00Z", strategy: .iso8601)
            let nextWeek = start.addingTimeInterval(7 * 86_400)
            let plan = SearchHit(id: "event-1", kind: .event, title: "Lecture", courseId: 11, date: start,
                                 destination: .event(1))
            await navigation.openSearchResult(plan, from: searchState(for: plan))?.value
            #expect(model.selection == .course(11))
            #expect(navigation.openedPlanId(in: 11) == 601)
            navigation.goBack()
            #expect(model.selection == .home)
            #expect(navigation.paletteRestore?.selectedID == plan.id)
            navigation.goForward()
            #expect(navigation.openedPlanId(in: 11) == 601)

            let unmatched = SearchHit(id: "event-2", kind: .event, title: "Workshop", courseId: 11, date: nextWeek,
                                      destination: .event(2))
            await navigation.openSearchResult(unmatched, from: searchState(for: unmatched))?.value
            #expect(model.selection == .calendar)
            #expect(navigation.searchTarget?.destination == .event(2))
            #expect(navigation.searchTarget?.date == nextWeek)
        }
    }

    @Test func planFoldersAndNonFilesOpenNativelyFromTheirClickPaths() async throws {
        try await withTestNavigation { model, navigation in
            await model.content.loadPlans(courseId: 11)
            let plan = try #require(model.content.plans[11]?.first)
            let folder = try #require(plan.elements?.first { $0.isFolder == true })
            navigation.openPlanElement(folder, courseId: 11)
            #expect(model.selection == .course(11))
            #expect(navigation.tab(for: 11) == .materials)
            #expect(navigation.folder(for: 11).path.map(\.elementId) == [701])

            let page = try JSONDecoder().decode(PlanPreview.Element.self, from: Data(#"""
                {"id": 79, "title": "Reading", "type": "CustomActivity", "isResource": false}
                """#.utf8))
            navigation.openPlanElement(page, courseId: 11)
            let resource = try #require(navigation.folder(for: 11).reading)
            #expect(resource.elementType == "CustomActivity")

            let hit = SearchHit(resource: resource, courseId: 11, context: nil)
            navigation.openSearchResult(hit, from: searchState(for: hit))
            #expect(navigation.tab(for: 11) == .materials)
            #expect(navigation.folder(for: 11).reading == resource)
        }
    }

    @Test func menuBarReadingOpensItsPlanAndFile() async throws {
        try await withTestNavigation { model, navigation in
            await model.courses.refresh()
            await model.content.loadPlans(courseId: 11)
            let course = try #require(model.courses.all.first { $0.courseId == 11 })
            let plan = try #require(model.content.plans[11]?.first)
            let file = try #require(plan.elements?.first { $0.isResource == true })
            await navigation.openMenuBarLecture(UpcomingLecture(course: course, plan: plan), reading: file)?.value
            #expect(model.selection == .course(11))
            #expect(navigation.tab(for: 11) == .plans)
            #expect(navigation.openedPlanId(in: 11) == 601)
            #expect(model.reader.item?.id == "LearningToolElement-702")
            #expect(model.reader.item?.fileURL != nil)
        }
    }

    @Test func websiteOnlyFileUsesANativeLinkOrThePageReader() async throws {
        try await withTestNavigation { model, navigation in
            await model.tasks.load()
            var resource = Resource(elementId: 79, elementType: "LearningToolElement", title: "Reading",
                                    courseId: 11, url: "/LearningToolElement/ViewLearningToolElement.aspx?LearningToolElementId=79")
            await model.files.download(resource)
            #expect(model.files.states[resource.id] == .websiteOnly)
            navigation.openFilesRow(resource, courseId: 11)
            #expect(navigation.tab(for: 11) == .materials)
            #expect(navigation.folder(for: 11).reading == resource)

            resource.url = "/main.aspx?CourseID=11&ElementID=70&ElementType=131072"
            navigation.openFilesRow(resource, courseId: 11)
            #expect(model.selection == .upcoming)
            #expect(navigation.openTask?.taskId == 801)
        }
    }

    private func searchState(for hit: SearchHit) -> SearchReturnState {
        SearchReturnState(
            text: hit.title, scope: .everywhere, kind: nil, fileType: nil, selectedID: hit.id,
            visibleCount: 20, localHits: [hit], onlineHits: [], onlineSummary: nil, expandedDocuments: []
        )
    }
}
