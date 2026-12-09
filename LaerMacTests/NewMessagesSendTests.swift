import Foundation
import os
import LaerCore
import LaerFixtures
import Testing
@testable import Laer

/// Sending is a write: one explicit action, never repeated by the app. These run on fixtures only.
@Suite(.serialized)
@MainActor
struct NewMessagesSendTests {
    private func file(_ name: String = "notes.txt") -> PickedFile {
        PickedFile(name: name, contentType: "text/plain", data: Data("synthetic".utf8))
    }

    private let upload = #"[{"Item1": "file-1", "Item2": "notes.txt"}]"#

    @Test func replyTextSurvivesReopeningTheAccountAndStaysWithItsConversation() async throws {
        let transport = RecordingTransport(writes: [:], reads: FixtureWorld())
        try await withTestModel(transport: transport) { model in
            guard case .ready(let person) = model.authState else {
                Issue.record("Expected a signed-in fixture")
                return
            }
            let navigation = model.navigation
            let reply = "Thanks for the field notes.\nI’ll bring the map."
            navigation.setRedesignedReplyDraft(reply, threadId: 300)
            navigation.setRedesignedReplyDraft("See you in the lab.", threadId: 301)
            navigation.show(.home)
            #expect(navigation.redesignedReplyDrafts[300] == reply)

            await model.startIsolatedSession(person: Person(personId: person.personId + 1))
            #expect(navigation.redesignedReplyDrafts.isEmpty)
            await model.startIsolatedSession(person: person)
            #expect(navigation.redesignedReplyDrafts[300] == reply)
            #expect(navigation.redesignedReplyDrafts[301] == "See you in the lab.")
            navigation.setRedesignedReplyDraft("", threadId: 300)
            await model.startIsolatedSession(person: person)
            #expect(navigation.redesignedReplyDrafts[300] == nil)
            #expect(navigation.redesignedReplyDrafts[301] == "See you in the lab.")
            #expect(transport.writes.isEmpty)
        }
    }

    @Test func typingDoesNotInvalidateTheThreadListAfterTheFirstKey() {
        let navigation = Navigation()
        navigation.setRedesignedReplyDraft("H", threadId: 300)
        let invalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = navigation.redesignedReplyDrafts[300]
        } onChange: {
            invalidated.withLock { $0 = true }
        }
        navigation.setRedesignedReplyDraft("He", threadId: 300)
        #expect(!invalidated.withLock { $0 })
    }

    @Test func fiftyKeystrokesWriteTheDraftFileOnceAndItSurvivesRelaunch() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "drafts.json")
        let navigation = Navigation()
        var writes = 0
        navigation.replyDraftWriter = { data, url in
            writes += 1
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
        navigation.restoreRedesignedReplyDrafts(from: url)
        var text = ""
        for index in 0..<50 {
            text += "k\(index) "
            navigation.setRedesignedReplyDraft(text, threadId: 300)
        }
        navigation.flushReplyDrafts()
        #expect(writes == 1)
        #expect(navigation.redesignedReplyDrafts[300] == text)

        let reopened = Navigation()
        reopened.restoreRedesignedReplyDrafts(from: url)
        #expect(reopened.redesignedReplyDrafts[300] == text)
        #expect(reopened.replyCompose(for: 300).replyText == text)
    }

    @Test func savedStateFilesDoNotExposeThePersonIdAndOldFilesAreMoved() async throws {
        try await withTestModel { model in
            let site = try #require(model.site)
            let person = Person(personId: 48271)
            let oldKey = "\(site.customerId)-\(person.personId)"
            let accounts = model.localDataRoot.appending(path: "Accounts", directoryHint: .isDirectory)
            let oldDrafts = accounts.appending(path: "Message Drafts", directoryHint: .isDirectory).appending(path: "\(oldKey).json")
            let oldHome = accounts.appending(path: "Home", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: oldDrafts.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: oldHome, withIntermediateDirectories: true)
            try Data(#"{"300":"Old draft"}"#.utf8).write(to: oldDrafts)
            try Data(#"["update/1/1"]"#.utf8).write(to: oldHome.appending(path: "\(oldKey).activity.json"))

            await model.startIsolatedSession(person: person)
            #expect(model.navigation.redesignedReplyDrafts[300] == "Old draft")
            let activity = try #require(model.homeStudyStateURL).deletingPathExtension().appendingPathExtension("activity.json")
            #expect(try JSONDecoder().decode([String].self, from: Data(contentsOf: activity)) == ["update/1/1"])
            #expect(!FileManager.default.fileExists(atPath: oldDrafts.path))

            model.navigation.setRedesignedReplyDraft("New draft", threadId: 301)
            model.navigation.flushReplyDrafts()
            let paths = FileManager.default.enumerator(at: accounts, includingPropertiesForKeys: nil)?
                .compactMap { ($0 as? URL)?.path(percentEncoded: false) } ?? []
            #expect(!paths.isEmpty)
            #expect(paths.allSatisfy { !$0.dropFirst(accounts.path.count).contains("48271") })
        }
    }

    @Test func sendNeedsTextOrAFileAndIsOffWhileSendingOrReadingFiles() {
        let compose = NewMessagesCompose()
        #expect(!compose.canSend(text: ""))
        #expect(!compose.canSend(text: " \n "))
        #expect(compose.canSend(text: "Hello"))
        #expect(!compose.canSend(text: "Hello", recipients: 0, needsRecipient: true))
        #expect(compose.canSend(text: "Hello", recipients: 1, needsRecipient: true))
        compose.attachments = AttachmentDraft(files: [file()])
        #expect(compose.canSend(text: ""))
    }

    @Test func aReplyIsOneWriteToItsThreadAndClearsTheFilesOnSuccess() async throws {
        let transport = RecordingTransport(writes: [
            "instantmessages/attachment/v1": .json(upload),
            "instantmessages/v2": .json("{\"InstantMessageThreadId\": 300}"),
        ], reads: FixtureWorld())
        try await withTestModel(transport: transport) { model in
            let compose = NewMessagesCompose()
            compose.attachments = AttachmentDraft(files: [file()])
            let reply = "  Thanks, see you Thursday.  "
            model.navigation.setRedesignedReplyDraft(reply, threadId: 300)
            model.navigation.setRedesignedReplyDraft("Another draft", threadId: 301)
            let sent = await compose.sendReply(text: reply, threadId: 300, using: model)
            #expect(sent)
            #expect(transport.writes.map(\.routeTemplate) == ["instantmessages/attachment/v1", "instantmessages/v2"])
            #expect(compose.attachments.files.isEmpty)
            #expect(compose.action.phase == .idle)
            #expect(model.navigation.redesignedReplyDrafts[300] == nil)
            #expect(model.navigation.redesignedReplyDrafts[301] == "Another draft")
            if case .ready(let person) = model.authState {
                await model.startIsolatedSession(person: person)
                #expect(model.navigation.redesignedReplyDrafts[300] == nil)
                #expect(model.navigation.redesignedReplyDrafts[301] == "Another draft")
            }
        }
    }

    @Test func aFailedSendKeepsTheFilesShowsWhyAndIsNotRetried() async throws {
        let transport = RecordingTransport(writes: [
            "instantmessages/attachment/v1": .json(upload),
            "instantmessages/v2": .json("{}", status: 500),
        ], reads: FixtureWorld())
        try await withTestModel(transport: transport) { model in
            let compose = NewMessagesCompose()
            compose.attachments = AttachmentDraft(files: [file()])
            model.navigation.setRedesignedReplyDraft("Hello", threadId: 300)
            let sent = await compose.sendReply(text: "Hello", threadId: 300, using: model)
            #expect(!sent)
            #expect(model.navigation.redesignedReplyDrafts[300] == "Hello")
            #expect(transport.writes.count == 2)
            #expect(compose.attachments.files.count == 1)
            if case .failed = compose.action.phase {} else { Issue.record("Expected the failure to be shown") }
            // Nothing happens by itself afterwards.
            try await Task.sleep(for: .milliseconds(100))
            #expect(transport.writes.count == 2)
        }
    }

    @Test func aBlankReplyWritesNothing() async throws {
        let transport = RecordingTransport(writes: [:], reads: FixtureWorld())
        try await withTestModel(transport: transport) { model in
            let compose = NewMessagesCompose()
            let sent = await compose.sendReply(text: "   ", threadId: 300, using: model)
            #expect(!sent)
            #expect(transport.writes.isEmpty)
        }
    }

    @Test func aNewMessageGoesToTheChosenPeopleAndReturnsItsConversation() async throws {
        let transport = RecordingTransport(writes: ["instantmessages/v2": .json("{\"InstantMessageThreadId\": 412}")], reads: FixtureWorld())
        try await withTestModel(transport: transport) { model in
            let compose = NewMessagesCompose()
            let threadId = await compose.sendNew(text: "Hello", to: [3, 4], using: model)
            #expect(threadId == 412)
            #expect(transport.writes.count == 1)
            let none = await compose.sendNew(text: "Hello", to: [], using: model)
            #expect(none == nil)
            #expect(transport.writes.count == 1)
        }
    }

    @Test func aReplyStillSendingBlocksAnotherSendAfterLeavingAndReturning() async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2")
        try await withTestModel(transport: transport) { model in
            let navigation = model.navigation
            let first = navigation.replyCompose(for: 300)
            let send = Task { await first.sendReply(text: "Hello", threadId: 300, using: model) }
            await transport.gate.waitUntilStarted()
            // The conversation view is rebuilt on return and asks for the same compose state.
            let again = navigation.replyCompose(for: 300)
            #expect(again === first)
            #expect(!again.canSend(text: "Hello"))
            #expect(again.action.isRunning)
            #expect(navigation.replyCompose(for: 301) !== first)
            let second = await again.sendReply(text: "Hello", threadId: 300, using: model)
            #expect(!second)
            #expect(transport.writes.count == 1)
            transport.gate.resume()
            #expect(await send.value)
            #expect(again.canSend(text: "Hello"))
        }
    }

    @Test func aFailureWhileAwayIsShownOnReturn() async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2", status: 500)
        try await withTestModel(transport: transport) { model in
            let send = Task { await model.navigation.replyCompose(for: 300).sendReply(text: "Hello", threadId: 300, using: model) }
            await transport.gate.waitUntilStarted()
            transport.gate.resume()
            #expect(!(await send.value))
            if case .failed = model.navigation.replyCompose(for: 300).action.phase {} else {
                Issue.record("Expected the failure to wait for the returning view")
            }
        }
    }

    @Test func replyFilesStayWithTheirConversationForTheSessionOnly() async throws {
        let transport = RecordingTransport(writes: [:], reads: FixtureWorld())
        try await withTestModel(transport: transport) { model in
            let navigation = model.navigation
            navigation.replyCompose(for: 300).attachments = AttachmentDraft(files: [file()])
            #expect(navigation.replyCompose(for: 300).attachments.files.count == 1)
            #expect(navigation.replyCompose(for: 301).attachments.files.isEmpty)
            navigation.resetForAccount()
            #expect(navigation.replyCompose(for: 300).attachments.files.isEmpty)
        }
    }

    @Test func aNewMessageDraftCountsTextRecipientsOrFiles() {
        let draft = NewMessageDraft()
        #expect(!draft.hasContent)
        draft.text = "  \n"
        #expect(!draft.hasContent)
        draft.text = "Hello"
        #expect(draft.hasContent)
        draft.text = ""
        draft.recipients = [Recipient(recipientId: 3, label: "Ida")]
        #expect(draft.hasContent)
        draft.recipients = []
        draft.compose.attachments = AttachmentDraft(files: [file()])
        #expect(draft.hasContent)
        draft.reset()
        #expect(!draft.hasContent)
    }
}

/// Answers every write with a fixed body, holding the named route until the test lets it go.
private final class HeldWriteTransport: WriteTransport, @unchecked Sendable {
    let gate = SuspendedOperation()
    private let held: String
    private let status: Int
    private let lock = NSLock()
    private var recorded: [WriteRequest] = []
    private let base = FixtureWorld()

    init(holding route: String, status: Int = 200) {
        held = route
        self.status = status
    }

    var writes: [WriteRequest] { lock.withLock { recorded } }

    func send(_ request: ReadRequest) async throws -> ReadResponse { try await base.send(request) }

    func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
        lock.withLock { recorded.append(request) }
        if request.routeTemplate == held { await gate.pause() }
        return .json("{\"InstantMessageThreadId\": 300}", status: status)
    }
}
