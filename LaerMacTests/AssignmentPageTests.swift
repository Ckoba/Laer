import Foundation
import LaerCore
import LaerFixtures
import os
import SwiftUI
import Testing
@testable import Laer

/// What a task's page says about the task and the student's own answer, in both interfaces.
@Suite(.serialized)
@MainActor
struct AssignmentPageTests {
    nonisolated private static let past = "2026-01-10T22:00:00Z"

    nonisolated private static func transport(
        status: String = "NotStarted", assignment extra: String = "", answer: ReadResponse? = nil, links: String = #""Url": "/assignment/70""#
    ) -> RecordingTransport {
        specTransport { request in
            switch request.routeTemplate {
            case "tasks/v1":
                .json(FixtureResponses.page(#"""
                    {"TaskId": 801, "Title": "Tide table", "LocationId": 11, "ElementId": 70, "ElementType": "LearningToolElement",
                     "Deadline": "\#(past)", "Status": "\#(status)", \#(links)}
                    """#, count: 1))
            case "assignments/{id}/v1":
                .json(#"{"ElementId": 70, "Title": "Tide table", "Text": "<p>Measure the harbour.</p>", "Deadline": "\#(past)"\#(extra)}"#)
            case "assignments/{id}/answers/persons/{id}/v1": answer ?? .json("{}", status: 404)
            default: nil
            }
        }
    }

    /// Opens the page, waits until `ready` is among its texts, and hands them over.
    private func texts(
        _ transport: RecordingTransport, redesigned: Bool, allowsSubmission: Bool = true, until ready: String,
        _ check: (AppModel, NewMessagesLayoutTests.Hosted, [String]) async throws -> Void
    ) async throws {
        let suite = "AssignmentPage-\(UUID())"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { discardTestDefaults(preferences, suite: suite) }
        preferences.set(redesigned, forKey: HomeInterface.preferenceKey)
        try await withTestModel(transport: transport) { model in
            await model.loadTasks()
            let view = AssignmentView(elementId: 70, title: "Tide table", draft: AssignmentDraft(), allowsSubmission: allowsSubmission) {}
                .environment(model).environment(model.navigation).defaultAppStorage(preferences)
            let page = NewMessagesLayoutTests.Hosted(view, width: 720)
            defer { page.close() }
            try await page.wait(ready) { AccessibilityTree.texts(in: page.host).contains { $0.contains(ready) } }
            try await check(model, page, AccessibilityTree.texts(in: page.host))
        }
    }

    @Test(arguments: [true, false], [true, false])
    func aFinishedTaskSaysDoneAndNothingAboutLateAnswers(redesigned: Bool, allowsSubmission: Bool) async throws {
        let transport = Self.transport(status: "Completed", assignment: #", "IsSubmissionAfterDeadlineAllowed": false"#)
        try await texts(transport, redesigned: redesigned, allowsSubmission: allowsSubmission, until: "Measure the harbour") { _, page, texts in
            #expect(texts.contains("Done"), "\(texts)")
            for claim in ["deadline has passed", "late answers", "anded in", "ubmitted"] {
                #expect(!texts.contains { $0.contains(claim) }, "\(claim): \(texts)")
            }
            #expect(page.button("Submit") == nil)
        }
    }

    /// Opened from the course's Resources the same task is a page. It says when it was due and that it is done, too.
    @Test(arguments: [true, false]) func aTaskOpenedFromItsCourseSaysWhenItWasDueAndThatItIsDone(redesigned: Bool) async throws {
        let suite = "AssignmentPage-\(UUID())"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { discardTestDefaults(preferences, suite: suite) }
        preferences.set(redesigned, forKey: HomeInterface.preferenceKey)
        try await withTestModel(transport: Self.transport(status: "Completed")) { model in
            await model.loadTasks()
            let resource = Resource(elementId: 70, elementType: "LearningToolElement", title: "Tide table", courseId: 11)
            let page = NewMessagesLayoutTests.Hosted(
                PageReaderView(resource: resource) {}.environment(model).environment(model.navigation).defaultAppStorage(preferences),
                width: 720)
            defer { page.close() }
            try await page.wait("the due date and Done") {
                AccessibilityTree.texts(in: page.host).contains { $0.hasPrefix("Due ") && $0.hasSuffix("· Done") }
            }
        }
    }

    @Test(arguments: [(nil, "The deadline has passed"), (false, "The deadline has passed and late answers are not accepted")] as [(Bool?, String)])
    func anUnfinishedTaskSaysOnlyWhatItslearningSaid(late: Bool?, reason: String) async throws {
        let transport = Self.transport(assignment: late.map { #", "IsSubmissionAfterDeadlineAllowed": \#($0)"# } ?? "")
        try await texts(transport, redesigned: true, until: "The deadline has passed") { _, page, texts in
            #expect(texts.contains(reason), "\(texts)")
            #expect(!texts.contains("Done"))
            #expect(page.button("Submit") == nil)
        }
    }

    // MARK: The student's own answer

    nonisolated private static func answer(isDraft: Bool = false) -> ReadResponse {
        .json(#"""
            {"AnswerId": 900, "IsDraft": \#(isDraft), "Submitted": "2026-01-09T10:00:00Z", "Text": "<p>High water at <b>noon</b>.</p>",
             "Files": [{"FileId": 5, "Name": "Harbour depths.pdf", "Size": 2048}]}
            """#)
    }

    /// The course's own Tasks page has no form, and the classic interface has other rows: the answer is on all of them.
    @Test(arguments: [true, false], [true, false])
    func theAnswerShowsWhenItWasHandedInItsTextAndItsFiles(redesigned: Bool, allowsSubmission: Bool) async throws {
        let transport = Self.transport(assignment: #", "AnswerId": 900"#, answer: Self.answer())
        try await texts(transport, redesigned: redesigned, allowsSubmission: allowsSubmission, until: "High water at noon") { _, page, texts in
            #expect(texts.contains { $0.hasPrefix("Handed in ") }, "\(texts)")
            #expect(!texts.contains { $0.contains("on file") || $0 == "Draft" }, "\(texts)")
            #expect(page.element("Harbour depths") != nil)
        }
        #expect(transport.requests.filter { $0.routeTemplate == "assignments/{id}/answers/persons/{id}/v1" }.map(\.path)
            == ["/restapi/personal/assignments/70/answers/persons/1001/v1"])
    }

    @Test func aDraftIsCalledADraftAndNeverHandedIn() async throws {
        let transport = Self.transport(assignment: #", "AnswerId": 900"#, answer: Self.answer(isDraft: true))
        try await texts(transport, redesigned: true, until: "High water at noon") { _, _, texts in
            #expect(texts.contains("Draft"), "\(texts)")
            #expect(!texts.contains { $0.contains("anded in") }, "\(texts)")
        }
    }

    /// The answer exists, so neither a missing one nor a failed read may read as "not handed in".
    @Test(arguments: [(404, "itslearning couldn’t find it"), (500, "The service had a problem")])
    func anAnswerThatCannotBeReadStaysOnFile(status: Int, reason: String) async throws {
        let transport = Self.transport(assignment: #", "AnswerId": 900"#, answer: .json("{}", status: status))
        try await texts(transport, redesigned: true, until: reason) { _, page, texts in
            #expect(texts.contains { $0.hasPrefix("An answer is on file.") }, "\(texts)")
            #expect(!texts.contains { $0.contains("anded in") || $0.contains("ubmitted") }, "\(texts)")
            #expect((page.button("Retry") != nil) == (status == 500))
        }
    }

    @Test(arguments: ["", #", "AnswerId": null"#, #", "AnswerId": 0"#])
    func withoutAnAnswerNothingIsAskedOrClaimed(extra: String) async throws {
        let transport = Self.transport(assignment: extra)
        try await texts(transport, redesigned: true, until: "The deadline has passed") { _, _, texts in
            #expect(!texts.contains { $0.contains("on file") || $0.contains("ubmitted") || $0.contains("anded in") }, "\(texts)")
        }
        #expect(!transport.requests.contains { $0.routeTemplate == "assignments/{id}/answers/persons/{id}/v1" })
    }

    // MARK: Which answer is current

    /// An account whose assignment and answer change while the page is open, as they do on the website.
    private final class Site: WriteTransport, Sendable {
        struct State {
            var named: Int?
            /// The ID the answer route gives; its text names the same ID.
            var answered = 900
            var assignmentStatus = 200
            /// The assignment reads that start while this is set wait for `released`.
            var holds = false
            var released = false
            var reads: [String] = []
            var writes = 0
        }

        let state: OSAllocatedUnfairLock<State>
        init(_ state: State) { self.state = OSAllocatedUnfairLock(initialState: state) }

        func count(_ template: String) -> Int { state.withLock { $0.reads.count { $0 == template } } }

        func send(_ request: ReadRequest) async throws -> ReadResponse {
            let now = state.withLock { state in
                state.reads.append(request.routeTemplate)
                return state
            }
            switch request.routeTemplate {
            case "assignments/{id}/v1":
                while now.holds, !state.withLock({ $0.released }) { try await Task.sleep(for: .milliseconds(5)) }
                let named = now.named.map(String.init) ?? "null"
                return .json(#"{"ElementId": 70, "Title": "Tide table", "Text": "<p>Measure the harbour.</p>", "AnswerId": \#(named)}"#,
                             status: now.assignmentStatus)
            case "assignments/{id}/answers/persons/{id}/v1":
                return .json(#"{"AnswerId": \#(now.answered), "IsDraft": false, "Text": "<p>Answer \#(now.answered)</p>", "Files": []}"#)
            default: return try await FixtureTransport(searchDelay: .milliseconds(1)).send(request)
            }
        }

        func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
            state.withLock { $0.writes += 1; $0.named = 901; $0.answered = 901 }
            return .json(#"{"AnswerId": 901}"#)
        }
    }

    private static let answerRoute = "assignments/{id}/answers/persons/{id}/v1"

    /// Opens the page on `site` with `draft`, and gives its own View > Refresh.
    private func open(
        _ site: Site, draft: AssignmentDraft,
        _ check: (AppModel, NewMessagesLayoutTests.Hosted, @escaping @MainActor () async throws -> Void) async throws -> Void
    ) async throws {
        try await withTestModel(transport: site) { model in
            let probe = RefreshProbe<AnyView>.Box()
            let page = NewMessagesLayoutTests.Hosted(RefreshProbe(box: probe) {
                AnyView(AssignmentView(elementId: 70, title: "Tide table", draft: draft) {}
                    .environment(model).environment(model.navigation))
            }, width: 720)
            defer { page.close() }
            try await page.wait("the assignment") { page.element("Measure the harbour") != nil }
            try await check(model, page) { await (try #require(probe.action, "the page gives no Refresh")).actions() }
        }
    }

    private func settle(_ page: NewMessagesLayoutTests.Hosted) async throws -> String {
        for _ in 0..<10 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        return AccessibilityTree.texts(in: page.host).joined(separator: " | ")
    }

    /// The route gives the person's answer, not one by its ID: a late reply can hold the one before.
    @Test(arguments: [(901, 900, "Submitted"), (nil, 902, "An answer is on file."), (nil, 0, "An answer is on file.")] as [(Int?, Int, String)])
    func onlyTheAnswerAskedForIsShown(submitted: Int?, given: Int, line: String) async throws {
        let site = Site(.init(named: submitted == nil ? 900 : nil, answered: given))
        let draft = AssignmentDraft()
        try await open(site, draft: draft) { model, page, _ in
            if let submitted { draft.submittedAnswer = submitted }
            await waitUntil { await model.snapshots?.saved(.assignmentAnswer(elementId: 70, personId: 1001)) != nil }
            let texts = try await settle(page)
            #expect(site.count(Self.answerRoute) > 0)
            #expect(texts.contains(line) && !texts.contains("Answer \(given)"), "\(texts)")
        }
    }

    /// Withdrawn on the website after it was sent from here. Only a read that succeeds may say so.
    @Test func anAnswerWithdrawnOnTheWebsiteIsGoneAfterARefresh() async throws {
        let site = Site(.init(named: nil))
        let draft = AssignmentDraft()
        draft.text = "Noon"
        try await open(site, draft: draft) { model, page, refresh in
            try await page.wait("Submit") { page.button("Submit") != nil }
            _ = page.button("Submit")?.accessibilityPerformPress?()
            _ = page.button("Submit")?.accessibilityPerformPress?()
            try await page.wait("the sent answer") { page.element("Answer 901") != nil }
            #expect(site.state.withLock(\.writes) == 1)

            site.state.withLock { $0.named = nil; $0.assignmentStatus = 500 }
            try await refresh()
            #expect(try await settle(page).contains("Answer 901"))

            site.state.withLock { $0.assignmentStatus = 200 }
            let asked = site.count(Self.answerRoute)
            try await refresh()
            let texts = try await settle(page)
            #expect(!texts.contains("Answer 901") && !texts.contains("Submitted") && !texts.contains("on file"), "\(texts)")
            #expect(site.count(Self.answerRoute) == asked)
            _ = page.button("Submit")?.accessibilityPerformPress?()
            _ = try await settle(page)
            #expect(site.state.withLock(\.writes) == 1)
            #expect(!model.submittingAssignments.contains(70))
        }
    }

    /// A read under way when the answer was sent knows nothing of it. A refresh after it asks again instead of joining it.
    @Test func aReadFromBeforeTheSubmitNeverWins() async throws {
        let site = Site(.init(named: nil))
        let draft = AssignmentDraft()
        try await open(site, draft: draft) { model, page, refresh in
            site.state.withLock { $0.holds = true }
            let route = "assignments/{id}/v1"
            let before = site.count(route)
            let early = Task { await CollectionLoader(.assignment(elementId: 70)).refresh(using: model) }
            await waitUntil { site.count(route) == before + 1 }
            draft.submittedAnswer = 901
            site.state.withLock { $0.named = 902; $0.answered = 902 }
            let late = Task { try await refresh() }
            await waitUntil { site.count(route) == before + 2 }
            #expect(site.count(route) == before + 2)
            site.state.withLock { $0.released = true }
            await early.value
            try await late.value
            try await page.wait("the answer the website names") { page.element("Answer 902") != nil }
        }
    }

    /// The same for every other screen's read: it neither joins that read nor lets it replace what is saved.
    @Test func aReadFromBeforeTheSubmitIsNeverSaved() async throws {
        let site = Site(.init(named: nil, holds: true))
        try await withTestModel(transport: site) { model in
            let route = "assignments/{id}/v1"
            let collection = SnapshotCollection.assignment(elementId: 70)
            let early = CollectionLoader(collection), late = CollectionLoader(collection)
            let earlyRead = Task { await early.refresh(using: model) }
            await waitUntil { site.count(route) == 1 }
            site.state.withLock { $0.holds = false }
            _ = try await model.submitAssignment(elementId: 70, text: "Noon", attachments: [])
            let lateRead = Task { await late.refresh(using: model) }
            await waitUntil { site.count(route) == 3 }
            await waitUntil { late.records.first?.answerId == 901 }
            site.state.withLock { $0.released = true }
            await earlyRead.value
            await lateRead.value
            #expect(late.records.first?.answerId == 901)
            #expect(early.records.first?.answerId == 901)
            #expect(await model.snapshots?.saved(collection)?.records.first?.answerId == 901)
        }
    }

    /// Handed in from Home, then opened in the course while the saved assignment still names no answer.
    @Test func theCoursesPageShowsAnAnswerJustHandedInElsewhere() async throws {
        let site = Site(.init(named: 901, answered: 901))
        try await withTestModel(transport: site) { model in
            await model.refreshCourses()
            await model.loadTasks()
            let store = try #require(model.snapshots)
            let before = try JSONDecoder().decode(Assignment.self, from: Data(#"{"ElementId": 70, "Text": "<p>Measure the harbour.</p>"}"#.utf8))
            _ = await store.commit(PagedResult(items: [before], isComplete: true), to: .assignment(elementId: 70), at: Date())
            model.navigation.assignmentDraft(for: 70).submittedAnswer = 901
            let course = try #require(model.courses.first { $0.courseId == 11 })
            model.navigation.show(.course(11), tab: .updates)
            model.navigation.openTask(try #require(model.tasks.first { $0.elementId == 70 }))
            let page = NewMessagesLayoutTests.Hosted(
                NewCourseUpdatesView(course: course, width: 720).environment(model).environment(model.navigation), width: 720)
            defer { page.close() }
            try await page.wait("the assignment") { page.element("Measure the harbour") != nil }
            try await page.wait("the answer") { page.element("Answer 901") != nil }
            #expect(page.button("Submit") == nil)
        }
    }

    // MARK: Files and failures

    /// No route for an answer's files has been seen, so none is guessed: the assignment's page on the website has them.
    /// An empty address is none, so the other one is used.
    @Test(arguments: [true, false], [#""Url": "/assignment/70""#, #""Url": "", "ContentUrl": "/assignment/70""#])
    func aFileOfTheAnswerOpensTheAssignmentOnTheWebsite(redesigned: Bool, links: String) async throws {
        let transport = Self.transport(assignment: #", "AnswerId": 900"#, answer: Self.answer(), links: links)
        let tell = WebsiteDown.tell
        defer { WebsiteDown.end(); WebsiteDown.tell = tell }
        var told = 0
        WebsiteDown.tell = { told += 1 }
        WebsiteDown.begin(host: "example.itslearning.com")
        try await texts(transport, redesigned: redesigned, until: "High water at noon") { model, page, _ in
            #expect(page.element("Opens on the website") != nil)
            let row = try #require(page.button("Harbour depths"))
            _ = row.accessibilityPerformPress?()
            await waitUntil { told > 0 }
            #expect(told == 1)
            #expect(model.viewerItem == nil)
        }
        #expect(!transport.requests.contains { $0.routeTemplate == "assignments/{id}/files/{id}/v1" })
    }

    @Test func aRefusedAnswerSaysWhyAndStaysOnFile() async throws {
        let transport = Self.transport(assignment: #", "AnswerId": 900"#, answer: .json("{}", status: 403))
        try await texts(transport, redesigned: true, until: "You don't have access to this.") { _, page, texts in
            #expect(texts.contains { $0.hasPrefix("An answer is on file.") }, "\(texts)")
            #expect(page.button("Retry") != nil)
        }
    }

    @Test func aLoginPageIsAnEndedSessionAndNoAnswer() async throws {
        let login = ReadResponse(status: 200, contentType: "text/html", body: Data("<html><form>Log in here</form></html>".utf8))
        let transport = Self.transport(assignment: #", "AnswerId": 900"#, answer: login)
        try await texts(transport, redesigned: true, until: "An answer is on file.") { model, page, _ in
            await waitUntil { model.sessionNotice != nil }
            #expect(model.sessionNotice != nil)
            let texts = try await settle(page)
            #expect(texts.contains("An answer is on file.") && !texts.contains("Log in here") && !texts.contains("anded in"), "\(texts)")
            #expect(await model.snapshots?.saved(.assignmentAnswer(elementId: 70, personId: 1001)) == nil)
        }
    }

    @Test func aSavedAnswerShowsOffline() async throws {
        let transport = specTransport { request in
            if request.routeTemplate.hasPrefix("assignments/") { throw APIError.offline }
            return nil
        }
        try await withTestModel(transport: transport) { model in
            let store = try #require(model.snapshots)
            let hourAgo = Date(timeIntervalSinceNow: -3600)
            let assignment = try JSONDecoder().decode(Assignment.self, from: Data(#"{"ElementId": 70, "AnswerId": 900}"#.utf8))
            let answer = try JSONDecoder().decode(AssignmentAnswer.self, from: Data(#"{"AnswerId": 900, "Text": "<p>Noon</p>"}"#.utf8))
            _ = await store.commit(PagedResult(items: [assignment], isComplete: true), to: .assignment(elementId: 70), at: hourAgo)
            _ = await store.commit(PagedResult(items: [answer], isComplete: true),
                                   to: .assignmentAnswer(elementId: 70, personId: 1001), at: hourAgo)
            let page = NewMessagesLayoutTests.Hosted(
                AssignmentView(elementId: 70, title: "Tide table", draft: AssignmentDraft()) {}
                    .environment(model).environment(model.navigation), width: 720)
            defer { page.close() }
            // Once for the assignment and once for the answer.
            try await page.wait("both saved copies") {
                AccessibilityTree.texts(in: page.host).count { $0.contains("Showing the saved copy.") } == 2
            }
            #expect(page.element("Noon") != nil)
        }
    }
}
