import AppKit
import LaerCore
import os
import SwiftUI
import Testing
@testable import Laer

/// A typed answer waits on this Mac until it is sent or discarded, as an unsent message does. Nothing is sent by itself.
@MainActor
@Suite(.serialized)
struct AssignmentDraftTests {
    @Test func anUnsentAnswerIsThereAfterSigningInAgainAndNamesItsFiles() async throws {
        let site = Site()
        try await withTestModel(transport: site) { model in
            let draft = model.drafts.assignmentDraft(for: 70)
            draft.text = "High water at noon"
            await attach("tides.pdf", to: draft)
            try await signInAgain(model)

            let back = model.drafts.assignmentDraft(for: 70)
            #expect(back !== draft && back.text == "High water at noon")
            try await open(model) { page in
                try await page.wait("the file to attach again") { page.element("Attach again before sending: tides.pdf") != nil }
                await attach("tides.pdf", to: back)
                try await page.wait("the file is back") { page.element("Attach again") == nil }
            }
            #expect(site.writes == 0)
        }
    }

    /// Typing alone saves it, after a pause. Laer may be ended without being asked to quit.
    @Test func typingSavesTheAnswerByItself() async throws {
        try await withTestModel(transport: Site()) { model in
            try await open(model) { _ in
                model.drafts.assignmentDraft(for: 70).text = "High water at noon"
                await waitUntil { kept(model)?.contains("High water at noon") == true }
                #expect(kept(model)?.contains("High water at noon") == true)
            }
        }
    }

    /// The text waits on this Mac, so Back need not ask to discard it. An attached file lasts only until Laer quits.
    @Test func leavingAsksOnlyWhenSomethingWouldBeLost() async throws {
        try await withTestModel(transport: Site()) { model in
            let draft = model.drafts.assignmentDraft(for: 70)
            draft.text = "High water at noon"
            var asks: Bool?, closed = 0
            let page = NewMessagesLayoutTests.Hosted(
                AssignmentView(elementId: 70, title: "Tide table", draft: draft) { closed += 1 }
                    .onPreferenceChange(UnsentDraftKey.self) { value in MainActor.assumeIsolated { asks = value } }
                    .environment(model).environment(model.navigation), width: 720)
            defer { page.close() }
            try await page.wait("the text") { page.button("Submit") != nil }
            #expect(asks != true, "the history's Back would ask")
            #expect(page.button("Back")?.accessibilityPerformPress?() == true)
            #expect(closed == 1 && draft.text == "High water at noon")

            await attach("tides.pdf", to: draft)
            try await page.wait("the question for the file") { asks == true }
        }
        let draft = AssignmentDraft()
        draft.text = "High water at noon"
        #expect(draft.losesContent(saveFailed: true) && !draft.losesContent(saveFailed: false))
    }

    /// A send that failed may have arrived or not, so the text stays.
    @Test(arguments: [200, 500])
    func onlyASendThatWentThroughForgetsTheAnswer(status: Int) async throws {
        let site = Site(status: status)
        try await withTestModel(transport: site) { model in
            model.drafts.assignmentDraft(for: 70).text = "High water at noon"
            model.drafts.assignmentDraft(for: 71).text = "Another answer"
            model.drafts.flush()
            try await open(model) { page in
                try await submit(page)
                await waitUntil { site.writes == 1 && !model.drafts.assignmentDraft(for: 70).submit.isRunning }
            }
            try await signInAgain(model)
            #expect(model.drafts.assignmentDraft(for: 70).text == (status == 200 ? "" : "High water at noon"))
            #expect(model.drafts.assignmentDraft(for: 71).text == "Another answer")
            #expect(site.writes == 1)
        }
    }

    /// The account may have left, and come back, before the site answered. What was written since stays.
    @Test(arguments: [false, true], [false, true])
    func aLateSuccessForgetsOnlyTheAnswerThatWent(isBack: Bool, writesAnother: Bool) async throws {
        let site = Site(holds: true)
        try await withTestModel(transport: site) { model in
            let person = try #require(model.account?.person)
            let draft = model.drafts.assignmentDraft(for: 70)
            draft.text = "High water at noon"
            model.drafts.assignmentDraft(for: 71).text = "Another answer"
            try await open(model) { page in
                try await submit(page)
                await site.gate.waitUntilStarted()
            }
            try await signInAgain(model)
            #expect(model.drafts.assignmentDraft(for: 70).text == "High water at noon")
            if writesAnother { model.drafts.assignmentDraft(for: 70).text = "Low water at six" }
            if !isBack { await model.startIsolatedSession(person: Person(personId: person.personId + 1)) }
            site.gate.resume()
            await waitUntil { !draft.submit.isRunning }
            for _ in 0..<20 { await Task.yield() }
            #expect(isBack || model.drafts.assignmentDraft(for: 70).text.isEmpty)
            await model.startIsolatedSession(person: Person(personId: person.personId + 2))
            await model.startIsolatedSession(person: person)
            #expect(model.drafts.assignmentDraft(for: 70).text == (writesAnother ? "Low water at six" : ""))
            #expect(model.drafts.assignmentDraft(for: 71).text == "Another answer")
            #expect(site.writes == 1)
        }
    }

    /// Signed out and in again before the site answered: the text is back, and submitting it again would hand it in twice.
    @Test(arguments: [200, 500])
    func aSubmissionUnderWayIsKnownWhenItsAccountIsBack(status: Int) async throws {
        let site = Site(status: status, holds: true)
        try await withTestModel(transport: site) { model in
            let person = try #require(model.account?.person)
            model.drafts.assignmentDraft(for: 70).text = "High water at noon"
            try await open(model) { page in
                try await submit(page)
                await site.gate.waitUntilStarted()
            }
            await model.startIsolatedSession(person: Person(personId: person.personId + 1))
            #expect(!model.drafts.assignmentDraft(for: 70).submit.isRunning, "it is the other account's")
            await model.startIsolatedSession(person: person)
            let back = model.drafts.assignmentDraft(for: 70)
            try #require(back.text == "High water at noon" && back.submit.isRunning)
            try await open(model) { page in
                try await submit(page)
                #expect(page.element("Loading") != nil)
                #expect(await back.send(to: 70, using: model) == false)
                #expect(site.writes == 1)
                site.gate.resume()
                if status == 200 {
                    try await page.wait("the answer") { page.element("Submitted") != nil }
                } else {
                    try await page.wait("why it failed") { page.element("Check whether it went through") != nil }
                }
            }
            #expect(!back.submit.isRunning && back.text == (status == 200 ? "" : "High water at noon"))
            #expect(site.writes == 1)
        }
    }

    /// Discarding the text does not end its submission, so the next answer waits for it.
    @Test func aDiscardedAnswerStillBeingSubmittedHoldsTheNextOne() async throws {
        let site = Site(holds: true)
        try await withTestModel(transport: site) { model in
            let draft = model.drafts.assignmentDraft(for: 70)
            draft.text = "High water at noon"
            let first = Task { await draft.send(to: 70, using: model) }
            await site.gate.waitUntilStarted()
            model.drafts.discardAssignmentDraft(for: 70)
            let next = model.drafts.assignmentDraft(for: 70)
            next.text = "Low water at six"
            #expect(await next.send(to: 70, using: model) == false)
            site.gate.resume()
            #expect(await first.value)
            #expect(next.text == "Low water at six" && site.writes == 1)
        }
    }

    @Test func aDiscardedAnswerDoesNotComeBack() async throws {
        try await withTestModel(transport: Site()) { model in
            model.drafts.assignmentDraft(for: 70).text = "High water at noon"
            model.drafts.flush()
            try #require(kept(model)?.contains("High water at noon") == true)
            model.drafts.discardAssignmentDraft(for: 70)
            #expect(kept(model) == nil)
            try await signInAgain(model)
            #expect(!model.drafts.assignmentDraft(for: 70).hasInput)
        }
    }

    /// Closed, or answered on the website meanwhile: the text can still be read and copied, and nothing is sent.
    @Test(arguments: [#""CanSubmitOrEditAnswer": false"#, #""AnswerId": 900"#])
    func theTextStillShowsWhenTheAssignmentHasChanged(change: String) async throws {
        let site = Site(assignment: change)
        try await withTestModel(transport: site) { model in
            let draft = model.drafts.assignmentDraft(for: 70)
            draft.text = "High water at noon"
            await attach("tides.pdf", to: draft)
            try await signInAgain(model)
            try await open(model) { page in
                try await page.wait("the text") { page.element("High water at noon") != nil }
                try await page.wait("its file") { page.element("tides.pdf") != nil }
                #expect((page.button("Submit") == nil) == change.contains("false"))
            }
            #expect(site.writes == 0)
            #expect(kept(model)?.contains("High water at noon") == true)
        }
    }

    /// What Laer cannot read may still be read by someone, or by another version of Laer.
    @Test func aFileThatCannotBeReadIsSetAsideAndNotWrittenOver() async throws {
        try await withTestModel(transport: Site()) { model in
            let file = try #require(model.account?.folder.appending(path: Self.fileName))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{damaged: High water".utf8).write(to: file)
            try await signInAgain(model)
            #expect(try String(contentsOf: file, encoding: .utf8) == "{damaged: High water")
            model.drafts.assignmentDraft(for: 70).text = "Low water at six"
            try await signInAgain(model)
            #expect(model.drafts.assignmentDraft(for: 70).text == "Low water at six")
            let names = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
            let aside = try #require(names.first { $0.hasPrefix("assignment-drafts") && $0 != Self.fileName })
            #expect(try String(contentsOf: file.deletingLastPathComponent().appending(path: aside), encoding: .utf8)
                == "{damaged: High water")
        }
    }

    // MARK: - Steps

    private static let fileName = "assignment-drafts.json"

    private func kept(_ model: AppModel) -> String? {
        (model.account?.folder.appending(path: Self.fileName)).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    private func signInAgain(_ model: AppModel) async throws {
        await model.startIsolatedSession(person: try #require(model.account?.person))
    }

    private func attach(_ name: String, to draft: AssignmentDraft) async {
        let file = PickedFile(name: name, contentType: "application/pdf", data: Data("synthetic".utf8))
        await draft.attachments.pick(choose: { [URL(filePath: "/dev/null")] }, read: { _, _ in [file] })
    }

    private func submit(_ page: NewMessagesLayoutTests.Hosted) async throws {
        try await page.wait("Submit") { page.button("Submit") != nil }
        _ = page.button("Submit")?.accessibilityPerformPress?()
    }

    private func open(_ model: AppModel, _ check: (NewMessagesLayoutTests.Hosted) async throws -> Void) async throws {
        let page = NewMessagesLayoutTests.Hosted(
            AssignmentView(elementId: 70, title: "Tide table", draft: model.drafts.assignmentDraft(for: 70)) {}
                .environment(model).environment(model.navigation), width: 720)
        defer { page.close() }
        try await page.wait("the assignment") { page.element("Measure the harbour") != nil }
        try await check(page)
    }

    private final class Site: WriteTransport, Sendable {
        let gate = SuspendedOperation()
        private let sent = OSAllocatedUnfairLock(initialState: 0)
        private let status: Int, holds: Bool, assignment: String

        init(status: Int = 200, holds: Bool = false, assignment: String = #""AnswerId": null"#) {
            (self.status, self.holds, self.assignment) = (status, holds, assignment)
        }

        var writes: Int { sent.withLock { $0 } }

        func send(_ request: ReadRequest) async throws -> ReadResponse {
            switch request.routeTemplate {
            case "assignments/{id}/v1":
                .json(#"{"ElementId": 70, "Title": "Tide table", "Text": "<p>Measure the harbour.</p>", \#(assignment)}"#)
            case "assignments/{id}/answers/persons/{id}/v1":
                .json(#"{"AnswerId": 900, "IsDraft": false, "Text": "<p>From the website</p>", "Files": []}"#)
            default: try await FixtureTransport(searchDelay: .milliseconds(1)).send(request)
            }
        }

        func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
            sent.withLock { $0 += 1 }
            if holds { await gate.pause() }
            return .json(#"{"AnswerId": 901}"#, status: status)
        }
    }
}
