import AppKit
import os
import LaerCore
import LaerFixtures
import SwiftUI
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
            model.drafts.setRedesignedReplyDraft(reply, threadId: 300)
            model.drafts.setRedesignedReplyDraft("See you in the lab.", threadId: 301)
            navigation.show(.home)
            #expect(model.drafts.redesignedReplyDrafts[300] == reply)

            await model.startIsolatedSession(person: Person(personId: person.personId + 1))
            #expect(model.drafts.redesignedReplyDrafts.isEmpty)
            await model.startIsolatedSession(person: person)
            #expect(model.drafts.redesignedReplyDrafts[300] == reply)
            #expect(model.drafts.redesignedReplyDrafts[301] == "See you in the lab.")
            model.drafts.setRedesignedReplyDraft("", threadId: 300)
            await model.startIsolatedSession(person: person)
            #expect(model.drafts.redesignedReplyDrafts[300] == nil)
            #expect(model.drafts.redesignedReplyDrafts[301] == "See you in the lab.")
            #expect(transport.writes.isEmpty)
        }
    }

    @Test func typingDoesNotInvalidateTheThreadListAfterTheFirstKey() {
        let drafts = AccountDrafts(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        drafts.setRedesignedReplyDraft("H", threadId: 300)
        let invalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = drafts.redesignedReplyDrafts[300]
        } onChange: {
            invalidated.withLock { $0 = true }
        }
        drafts.setRedesignedReplyDraft("He", threadId: 300)
        #expect(!invalidated.withLock { $0 })
    }

    @Test func fiftyKeystrokesWriteTheDraftFileOnceAndItSurvivesRelaunch() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = AccountDrafts(folder: root)
        var writes = 0
        drafts.writer = { data, url in
            writes += 1
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
        var text = ""
        for index in 0..<50 {
            text += "k\(index) "
            drafts.setRedesignedReplyDraft(text, threadId: 300)
        }
        drafts.flush()
        #expect(writes == 1)
        #expect(drafts.redesignedReplyDrafts[300] == text)

        let reopened = AccountDrafts(folder: root)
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
            #expect(model.drafts.redesignedReplyDrafts[300] == "Old draft")
            let activity = try #require(model.accountFile("home.activity.json"))
            #expect(try JSONDecoder().decode([String].self, from: Data(contentsOf: activity)) == ["update/1/1"])
            #expect(!FileManager.default.fileExists(atPath: oldDrafts.path))

            model.drafts.setRedesignedReplyDraft("New draft", threadId: 301)
            model.drafts.flush()
            let paths = FileManager.default.enumerator(at: accounts, includingPropertiesForKeys: nil)?
                .compactMap { ($0 as? URL)?.path(percentEncoded: false) } ?? []
            #expect(!paths.isEmpty)
            #expect(paths.allSatisfy { !$0.dropFirst(accounts.path.count).contains("48271") })
        }
    }

    /// A message sent while its files are still being read would go without them.
    @Test func sendIsOffWhileFilesAreBeingRead() async throws {
        let compose = NewMessagesCompose()
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        let picked = file()
        let pick = Task {
            await compose.attachments.pick(choose: { [URL(filePath: "/notes.txt")] }, read: { _, _ in
                start.yield()
                release.wait()
                return [picked]
            })
        }
        for await _ in started { break }
        #expect(compose.attachments.isLoading)
        #expect(!compose.canSend(text: "Hello"))
        release.signal()
        await pick.value
        #expect(compose.attachments.files.map(\.name) == ["notes.txt"])
        #expect(compose.canSend(text: "Hello"))
    }

    /// While the person is still choosing, nothing is being read, and a second panel never opens over the first.
    @Test func filesAreOnlyReadOnceChosen() async throws {
        let attachments = AttachmentDraft()
        var wasLoading: Bool?
        await attachments.pick(choose: {
            wasLoading = attachments.isLoading
            return []
        })
        #expect(wasLoading == false)
        #expect(!attachments.isLoading)
    }

    @Test func sendNeedsTextOrAFileAndARecipient() {
        let compose = NewMessagesCompose()
        #expect(!compose.canSend(text: ""))
        #expect(!compose.canSend(text: " \n "))
        #expect(compose.canSend(text: "Hello"))
        #expect(!compose.canSend(text: "Hello", recipients: 0))
        #expect(compose.canSend(text: "Hello", recipients: 1))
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
            model.drafts.setRedesignedReplyDraft(reply, threadId: 300)
            model.drafts.setRedesignedReplyDraft("Another draft", threadId: 301)
            let sent = await compose.sendReply(text: reply, threadId: 300, using: model)
            #expect(sent)
            #expect(transport.writes.map(\.routeTemplate) == ["instantmessages/attachment/v1", "instantmessages/v2"])
            #expect(compose.attachments.files.isEmpty)
            #expect(compose.action.phase == .idle)
            #expect(model.drafts.redesignedReplyDrafts[300] == nil)
            #expect(model.drafts.redesignedReplyDrafts[301] == "Another draft")
            guard case .ready(let person) = model.authState else {
                Issue.record("Expected a signed-in fixture")
                return
            }
            await model.startIsolatedSession(person: person)
            #expect(model.drafts.redesignedReplyDrafts[300] == nil)
            #expect(model.drafts.redesignedReplyDrafts[301] == "Another draft")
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
            model.drafts.setRedesignedReplyDraft("Hello", threadId: 300)
            let sent = await compose.sendReply(text: "Hello", threadId: 300, using: model)
            #expect(!sent)
            #expect(model.drafts.redesignedReplyDrafts[300] == "Hello")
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
            let draft = NewMessageDraft()
            for id in [3, 4] { draft.add(Recipient(recipientId: id, label: "Person \(id)")) }
            draft.text = "Hello"
            #expect(await draft.send(using: model) == 412)
            #expect(transport.writes.count == 1)
            draft.text = "Hello"
            #expect(draft.recipients.isEmpty)
            #expect(await draft.send(using: model) == nil)
            #expect(transport.writes.count == 1)
        }
    }

    @Test func aReplyStillSendingBlocksAnotherSendAfterLeavingAndReturning() async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2")
        try await withTestModel(transport: transport) { model in
            let first = model.drafts.replyCompose(for: 300)
            let send = Task { await first.sendReply(text: "Hello", threadId: 300, using: model) }
            await transport.gate.waitUntilStarted()
            // The conversation view is rebuilt on return and asks for the same compose state.
            let again = model.drafts.replyCompose(for: 300)
            #expect(again === first)
            #expect(!again.canSend(text: "Hello"))
            #expect(again.action.isRunning)
            #expect(model.drafts.replyCompose(for: 301) !== first)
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
            let send = Task { await model.drafts.replyCompose(for: 300).sendReply(text: "Hello", threadId: 300, using: model) }
            await transport.gate.waitUntilStarted()
            transport.gate.resume()
            #expect(!(await send.value))
            if case .failed = model.drafts.replyCompose(for: 300).action.phase {} else {
                Issue.record("Expected the failure to wait for the returning view")
            }
        }
    }

    @Test func replyFilesStayWithTheirConversationForTheSessionOnly() async throws {
        let transport = RecordingTransport(writes: [:], reads: FixtureWorld())
        try await withTestModel(transport: transport) { model in
            let person = try #require(model.account?.person)
            model.drafts.replyCompose(for: 300).attachments = AttachmentDraft(files: [file()])
            #expect(model.drafts.replyCompose(for: 300).attachments.files.count == 1)
            #expect(model.drafts.replyCompose(for: 301).attachments.files.isEmpty)
            await model.startIsolatedSession(person: person)
            #expect(model.drafts.replyCompose(for: 300).attachments.files.isEmpty)
        }
    }

    /// "See attached" must not go out without its file and without a word: the reply names what to attach again.
    @Test(arguments: ["See attached", ""])
    func aReplyNamesTheFilesItLost(text: String) async throws {
        let transport = RecordingTransport(writes: ["instantmessages/v2": .json("{\"InstantMessageThreadId\": 300}")], reads: FixtureWorld())
        try await withTestModel(transport: transport) { model in
            let person = try #require(model.account?.person)
            let thread = MessageFixture.thread(300, name: "Group work", with: ["Maja Holm", "Jonas Lind"])
            @MainActor func open() async throws -> NewMessagesLayoutTests.Hosted {
                let page = NewMessagesLayoutTests.Hosted(
                    NewConversationView(drafts: model.drafts, thread: thread, me: 1, back: nil, onChange: { _ in })
                        .environment(model).environment(model.navigation), width: 1_000)
                try await page.wait("the reply field") { page.button("Attach files") != nil }
                return page
            }
            @MainActor func note(_ page: NewMessagesLayoutTests.Hosted) -> String? {
                let words = "Attach again before sending"
                return page.element(words).flatMap { element in
                    [AccessibilityTree.label(of: element), AccessibilityTree.title(of: element), AccessibilityTree.text(of: element)]
                        .compactMap { $0 }.first { $0.contains(words) }
                }
            }
            model.drafts.setRedesignedReplyDraft(text, threadId: 300)
            model.drafts.replyCompose(for: 300).attachments = AttachmentDraft(files: [file("Figures.pdf"), file("Notes.pdf")])
            // The second time, nobody opened the conversation in between.
            await model.startIsolatedSession(person: person)
            await model.startIsolatedSession(person: person)

            let page = try await open()
            defer { page.close() }
            #expect(model.drafts.replyCompose(for: 300).replyText == text)
            try await page.wait("the files to attach again", tries: 200) {
                note(page)?.contains("Figures.pdf") == true && note(page)?.contains("Notes.pdf") == true
            }
            #expect(page.button("Discard draft") != nil)
            let picked = file("Figures.pdf")
            await model.drafts.replyCompose(for: 300).attachments.pick(choose: { [URL(filePath: "/dev/null")] }, read: { _, _ in [picked] })
            try await page.wait("only the other one", tries: 200) {
                note(page)?.contains("Notes.pdf") == true && note(page)?.contains("Figures.pdf") == false
            }
            model.drafts.replyCompose(for: 300).attachments.clear()
            #expect(await model.drafts.replyCompose(for: 300).sendReply(text: "Never mind the file", threadId: 300, using: model))
            try await page.wait("the note to go", tries: 200) { note(page) == nil }
            await model.startIsolatedSession(person: person)
            let after = try await open()
            defer { after.close() }
            #expect(note(after) == nil, "what was sent is not asked for again")
        }
    }

    @Test(arguments: [500, 200])
    func aNewMessageLeftWhileItSendsIsKeptUntilItHasGone(status: Int) async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2", status: status)
        try await withTestModel(transport: transport) { model in
            let navigation = model.navigation
            navigation.show(.messages)
            navigation.writeNewMessage()
            let draft = model.drafts.newMessage
            draft.add(Recipient(recipientId: 3, label: "Ida Berg"))
            draft.text = "Is the lab open?"
            let send = Task { await draft.send(using: model) }
            await transport.gate.waitUntilStarted()
            navigation.closeNewMessage()
            draft.reset()
            draft.add(Recipient(recipientId: 4, label: "Anna Holm"))
            #expect(draft.recipients.map(\.recipientId) == [3], "who gets it is fixed once it is on its way")
            #expect(model.drafts.newMessage.text == "Is the lab open?", "closing the pane must not empty a message still being sent")
            transport.gate.resume()
            #expect(await send.value == (status == 200 ? 300 : nil))
            #expect(model.drafts.newMessage.hasContent == (status != 200))
            #expect(transport.writes.count == 1)
        }
    }

    /// The message is with the site while the list is still being read. Quitting then must not bring it back as unsent.
    @Test func aMessageTheSiteHasIsNoLongerKeptAsADraft() async throws {
        let transport = RecordingTransport(writes: ["instantmessages/v2": .json("{\"InstantMessageThreadId\": 412}")], reads: FixtureWorld())
        try await withTestModel(transport: transport) { model in
            guard case .ready(let person) = model.authState else {
                Issue.record("Expected a signed-in fixture")
                return
            }
            await model.startIsolatedSession(person: person)
            let draft = model.drafts.newMessage
            draft.add(Recipient(recipientId: 3, label: "Ida Berg"))
            draft.text = "Is the lab open?"
            model.drafts.flush()
            @MainActor func kept() -> Bool {
                let root = FileManager.default.enumerator(at: model.localDataRoot, includingPropertiesForKeys: nil)
                return root?.contains { ($0 as? URL)?.lastPathComponent == "new-message.json" } == true
            }
            try #require(kept())
            let sent = await draft.send(using: model) {
                model.drafts.flush()
                #expect(!kept(), "it would return as unsent after quitting here")
                #expect(draft.hasContent, "it stays on screen until its conversation takes its place")
            }
            #expect(sent == 412 && !draft.hasContent && !kept())
        }
    }

    /// The message may have arrived, so it must not come back as an ordinary draft, which invites a second send.
    @Test(arguments: [false, true], [false, true])
    func quittingDuringASendSaysItMayHaveGone(isReply: Bool, crashes: Bool) async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2")
        try await withTestModel(transport: transport) { model in
            let account = try #require(model.account)
            @MainActor func compose(_ drafts: AccountDrafts) -> NewMessagesCompose {
                isReply ? drafts.replyCompose(for: 300) : drafts.newMessage.compose
            }
            @MainActor func text(_ drafts: AccountDrafts) -> String {
                isReply ? drafts.replyCompose(for: 300).replyText : drafts.newMessage.text
            }
            model.drafts.setRedesignedReplyDraft("Another draft", threadId: 301)
            let send: Task<Bool, Never>
            if isReply {
                model.drafts.setRedesignedReplyDraft("Hello", threadId: 300)
                let reply = compose(model.drafts)
                send = Task { await reply.sendReply(text: "Hello", threadId: 300, using: model) }
            } else {
                let draft = model.drafts.newMessage
                draft.add(Recipient(recipientId: 3, label: "Ida Berg"))
                draft.text = "Hello"
                send = Task { await draft.send(using: model) != nil }
            }
            await transport.gate.waitUntilStarted()
            // What quitting does; a crash does nothing. The next launch has the files and nothing else, so it gets a copy:
            // sends under way in this process are known by their folder.
            if !crashes { model.drafts.flush() }
            let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: copy) }
            try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
            for name in ["message-drafts.json", "reply-files.json", "new-message.json", "unfinished-sends.json"] {
                let file = account.folder.appending(path: name)
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                try FileManager.default.copyItem(at: file, to: copy.appending(path: name))
            }
            let unconfirmed = WriteAction.Phase.failed(ItslearningWriter.failureMessage(for: WriteError.unconfirmed))
            for opens in [false, true, true] {
                let drafts = AccountDrafts(folder: copy)
                if opens {
                    #expect(text(drafts) == "Hello")
                    #expect(compose(drafts).action.phase == unconfirmed)
                    #expect(compose(drafts).canSend(text: "Hello", recipients: isReply ? nil : 1), "sending it again is theirs to choose")
                }
                #expect(drafts.replyCompose(for: 301).action.phase == .idle)
                drafts.flush()
            }
            #expect(transport.writes.count == 1)

            transport.gate.resume()
            #expect(await send.value)
            let later = AccountDrafts(folder: account.folder)
            #expect(text(later).isEmpty && compose(later).action.phase == .idle, "it arrived, so there is nothing to say")
        }
    }

    /// Its account may have signed out, and in again, before the site answered. What was written since stays.
    @Test(arguments: [false, true])
    func aLateAnswerRemovesOnlyTheMessageThatWent(writesAnother: Bool) async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2")
        try await withTestModel(transport: transport) { model in
            guard case .ready(let person) = model.authState else {
                Issue.record("Expected a signed-in fixture")
                return
            }
            await model.startIsolatedSession(person: person)
            let draft = model.drafts.newMessage
            draft.add(Recipient(recipientId: 3, label: "Ida Berg"))
            draft.text = "Is the lab open?"
            let send = Task { await draft.send(using: model) }
            await transport.gate.waitUntilStarted()
            await model.startIsolatedSession(person: Person(personId: person.personId + 1))
            await model.startIsolatedSession(person: person)
            try #require(model.drafts.newMessage !== draft && model.drafts.newMessage.text == "Is the lab open?")
            if writesAnother {
                model.drafts.newMessage.text = "Another one"
                model.drafts.flush()
            }
            transport.gate.resume()
            _ = await send.value
            await model.startIsolatedSession(person: Person(personId: person.personId + 1))
            await model.startIsolatedSession(person: person)
            #expect(model.drafts.newMessage.text == (writesAnother ? "Another one" : ""))
        }
    }

    /// Signed out and in again before the site answered: the text is back, and sending it again would send it twice.
    @Test(arguments: [200, 500], [false, true])
    func aSendUnderWayIsKnownWhenItsAccountIsBack(status: Int, isReply: Bool) async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2", status: status)
        try await withTestModel(transport: transport) { model in
            let person = try #require(model.account?.person)
            @MainActor func compose() -> NewMessagesCompose {
                isReply ? model.drafts.replyCompose(for: 300) : model.drafts.newMessage.compose
            }
            @MainActor func text() -> String { isReply ? model.drafts.replyCompose(for: 300).replyText : model.drafts.newMessage.text }
            @MainActor func send() -> Task<Bool, Never> {
                let compose = compose(), draft = model.drafts.newMessage
                return Task {
                    if isReply { return await compose.sendReply(text: "Hello", threadId: 300, using: model) }
                    return await draft.send(using: model) != nil
                }
            }
            if isReply {
                model.drafts.setRedesignedReplyDraft("Hello", threadId: 300)
            } else {
                model.drafts.newMessage.add(Recipient(recipientId: 3, label: "Ida Berg"))
                model.drafts.newMessage.text = "Hello"
            }
            let first = send()
            await transport.gate.waitUntilStarted()
            await model.startIsolatedSession(person: Person(personId: person.personId + 1))
            #expect(!compose().action.isRunning, "it is the other account's")
            await model.startIsolatedSession(person: person)
            try #require(text() == "Hello")
            try #require(compose().action.isRunning)
            #expect(await send().value == false)
            #expect(transport.writes.count == 1)
            transport.gate.resume()
            #expect(await first.value == (status == 200))
            #expect(!compose().action.isRunning)
            #expect(text() == (status == 200 ? "" : "Hello"))
            #expect(model.drafts.newMessage.hasContent == (!isReply && status != 200))
            if status != 200 {
                #expect(compose().canSend(text: "Hello"))
                if case .failed = compose().action.phase {} else { Issue.record("Expected the failure to be shown") }
            }
        }
    }

    /// The same for a reply, whether its account is back or not when the site answers.
    @Test(arguments: [false, true], [false, true])
    func aLateAnswerRemovesOnlyTheReplyThatWent(isBack: Bool, writesAnother: Bool) async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2")
        try await withTestModel(transport: transport) { model in
            let person = try #require(model.account?.person)
            let other = Person(personId: person.personId + 1)
            model.drafts.setRedesignedReplyDraft("Hello", threadId: 300)
            model.drafts.setRedesignedReplyDraft("Another draft", threadId: 301)
            let compose = model.drafts.replyCompose(for: 300)
            let send = Task { await compose.sendReply(text: "Hello", threadId: 300, using: model) }
            await transport.gate.waitUntilStarted()
            await model.startIsolatedSession(person: other)
            if isBack || writesAnother { await model.startIsolatedSession(person: person) }
            if writesAnother { model.drafts.setRedesignedReplyDraft("Another one", threadId: 300) }
            if !isBack { await model.startIsolatedSession(person: other) }
            transport.gate.resume()
            #expect(await send.value)
            #expect(model.drafts.redesignedReplyDrafts[300] == (isBack && writesAnother ? "Another one" : nil))
            await model.startIsolatedSession(person: other)
            await model.startIsolatedSession(person: person)
            #expect(model.drafts.redesignedReplyDrafts[300] == (writesAnother ? "Another one" : nil))
            #expect(model.drafts.redesignedReplyDrafts[301] == "Another draft")
        }
    }

    @Test func anEmptiedMessageNoLongerSaysItCouldNotBeSaved() {
        let drafts = AccountDrafts(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        drafts.writer = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        drafts.newMessage.text = "Hello"
        drafts.flush()
        #expect(drafts.newMessageSaveFailed)
        drafts.newMessage.text = ""
        drafts.flush()
        #expect(!drafts.newMessageSaveFailed)
    }

    /// What Laer cannot read may still be read by someone, or by another version of Laer.
    @Test(arguments: ["message-drafts.json", "new-message.json"])
    func messagesThatCannotBeReadAreSetAsideAndNotWrittenOver(name: String) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let damaged = Data("{damaged: Hello".utf8)
        try damaged.write(to: folder.appending(path: name))
        let drafts = AccountDrafts(folder: folder)
        drafts.flush()
        #expect(try Data(contentsOf: folder.appending(path: name)) == damaged)
        for text in ["First", "Second"] {
            drafts.setRedesignedReplyDraft(text, threadId: 300)
            drafts.newMessage.text = text
            drafts.flush()
        }
        let reopened = AccountDrafts(folder: folder)
        #expect(reopened.redesignedReplyDrafts[300] == "Second" && reopened.newMessage.text == "Second")
        let others = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { !["message-drafts.json", "new-message.json"].contains($0) }
        #expect(others.count == 1)
        #expect(try others.map { try Data(contentsOf: folder.appending(path: $0)) } == [damaged])
    }

    @Test func aNewMessageWaitsWhereverThePersonGoesAndAfterARelaunch() async throws {
        try await withTestModel(transport: RecordingTransport(writes: [:], reads: FixtureWorld())) { model in
            guard case .ready(let person) = model.authState else {
                Issue.record("Expected a signed-in fixture")
                return
            }
            let navigation = model.navigation
            navigation.show(.messages)
            navigation.writeNewMessage()
            model.drafts.newMessage.add(Recipient(recipientId: 3, label: "Ida Berg", userName: "ida"))
            model.drafts.newMessage.text = "Is the lab open?"
            model.drafts.newMessage.compose.attachments = AttachmentDraft(files: [file()])
            navigation.show(.home)
            #expect(!navigation.isWritingNewMessage)
            navigation.goBack()
            #expect(navigation.isWritingNewMessage && navigation.pendingMove == nil, "Back returns to it, with nothing to ask")
            navigation.selectThread(300)
            #expect(!navigation.isWritingNewMessage && model.drafts.newMessage.hasContent)

            await model.startIsolatedSession(person: Person(personId: person.personId + 1))
            #expect(!model.drafts.newMessage.hasContent)
            await model.startIsolatedSession(person: person)
            #expect(model.drafts.newMessage.recipients.map(\.label) == ["Ida Berg"])
            #expect(model.drafts.newMessage.text == "Is the lab open?")
            #expect(model.drafts.newMessage.compose.attachments.missing == [file().name], "its files are not kept, and it says so")
            // No page is open: a file can take so long to read that its page was left meanwhile.
            let twins = NewMessageDraft(.init(recipients: [], text: "", files: ["notes.pdf", "notes.pdf"]))
            for name in ["notes.pdf", "photo.png"] {
                let picked = file(name)
                await twins.compose.attachments.pick(choose: { [URL(filePath: "/dev/null")] }, read: { _, _ in [picked] })
            }
            #expect(twins.compose.attachments.missing == ["notes.pdf"], "two files can share a name")
            #expect(twins.saved?.files == ["notes.pdf", "notes.pdf", "photo.png"])
            model.drafts.newMessage.reset()
            await model.startIsolatedSession(person: person)
            #expect(!model.drafts.newMessage.hasContent)
        }
    }

    /// Return adds the first match, so matches from before the last keystrokes may only be people the text still names.
    @Test func aNameTypedOnIsNeverAnsweredWithSomeoneElse() async throws {
        let people = #"[{"Id": 3, "Label": "Jan Lind", "UserName": "jan"}, {"Id": 4, "Label": "Anna Holm", "UserName": "anna"}]"#
        let transport = specTransport { $0.routeTemplate == "instantmessages/recipients/search/v1" ? .json(people) : nil }
        try await withTestModel(transport: transport) { model in
            let search = RecipientSearch()
            #expect(await search.run(for: "an", using: model))
            #expect(search.matches("an").map(\.recipientId) == [3, 4])
            #expect(search.matches("anna").map(\.recipientId) == [4])
            #expect(search.matches("ind").isEmpty, "a name is matched from the start of its words")
            #expect(search.matches("annika").isEmpty && !search.hasAnswered("annika"))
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
        let ida = Recipient(recipientId: 3, label: "Ida")
        draft.add(ida)
        #expect(draft.hasContent)
        draft.remove(ida)
        draft.compose.attachments = AttachmentDraft(files: [file()])
        #expect(draft.hasContent)
        draft.reset()
        #expect(!draft.hasContent)
    }

    // MARK: Return

    /// The message field, counting what it sends.
    @MainActor final class Field {
        @Observable final class State {
            var text = ""
            var isOff = false
            @ObservationIgnored var sent: [String] = []
        }

        struct Host: View {
            @Bindable var state: State
            @SwiftUI.State private var compose = NewMessagesCompose()
            var body: some View {
                NewMessagesComposer(compose: compose, text: $state.text, placeholder: "Message", sendLabel: "Study group",
                                    recipients: state.isOff ? 0 : nil) { _ in state.sent.append(state.text) }
            }
        }

        let state = State()
        let page: NewMessagesLayoutTests.Hosted
        let editor: NSTextView

        init(isOff: Bool = false) async throws {
            state.isOff = isOff
            let view = Host(state: state)
            let page = NewMessagesLayoutTests.Hosted(view.frame(width: 600, height: 200), width: 600, height: 200)
            try await page.wait("the field") { page.host.views(NSTextField.self).first { $0.isEditable } != nil }
            page.window.makeFirstResponder(page.host.views(NSTextField.self).first { $0.isEditable })
            self.page = page
            editor = try #require(page.window.firstResponder as? NSTextView)
        }

        func type(_ text: String) { editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }

        func press(_ characters: String = "\r", _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false) async throws {
            let key = try NSEvent.key(characters, characters == "\r" ? 36 : 76, flags, isRepeat: isRepeat, in: page.window)
            // Between two keys the view takes in the first.
            page.host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
            // As the app does: a shortcut first, then the field.
            if !(flags.contains(.command) && page.window.performKeyEquivalent(with: key)) { page.window.sendEvent(key) }
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    @Test func returnSendsOnceAndLeavesTheTextAlone() async throws {
        let field = try await Field()
        defer { field.page.close() }
        field.type("Hello there")
        try await field.press()
        #expect(field.state.sent == ["Hello there"])
        try await field.press(isRepeat: true)
        #expect(field.state.sent.count == 1, "a held key sent again")
        field.type("!")
        #expect(field.state.text == "Hello there!", "the next key erased the text")
        try await field.press("\u{3}")
        #expect(field.state.sent == ["Hello there", "Hello there!"], "Enter on the number pad")
    }

    @Test func returnDoesNothingWhileSendIsOff() async throws {
        let field = try await Field(isOff: true)
        defer { field.page.close() }
        field.type("Hello")
        try await field.press()
        field.type("!")
        #expect(field.state.sent.isEmpty)
        #expect(field.state.text == "Hello!")
    }

    @Test(arguments: [NSEvent.ModifierFlags.command.rawValue, NSEvent.ModifierFlags.shift.rawValue])
    func commandOrShiftReturnStartsANewLineAtTheCursor(flags: UInt) async throws {
        let field = try await Field()
        defer { field.page.close() }
        field.type("Hello there")
        field.editor.setSelectedRange(NSRange(location: 5, length: 0))
        try await field.press("\r", NSEvent.ModifierFlags(rawValue: flags))
        field.type("x")
        #expect(field.state.text == "Hello\nx there")
        #expect(field.state.sent.isEmpty)
    }

    /// An accent or Japanese being typed: Return belongs to the word.
    @Test func returnThatEndsAWordBeingComposedDoesNotSend() async throws {
        let field = try await Field()
        defer { field.page.close() }
        field.type("Hello there")
        field.editor.setSelectedRange(NSRange(location: 5, length: 0))
        field.editor.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(field.editor.hasMarkedText())
        try await field.press()
        #expect(field.state.sent.isEmpty)
        field.type("x")
        #expect(field.state.text.hasPrefix("Hello") && field.state.text.hasSuffix("x there"), "\(field.state.text)")
    }

    /// Lines pasted in are text, not a Return for each.
    @Test func pastingSeveralLinesDoesNotSend() async throws {
        let field = try await Field()
        defer { field.page.close() }
        // Not the person's own clipboard.
        let board = NSPasteboard(name: .init("LaerTests-\(UUID())"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("One\nTwo\nThree", forType: .string)
        #expect(field.editor.readSelection(from: board, type: .string))
        try await field.press("\r", .shift)
        #expect(field.state.sent.isEmpty)
        #expect(field.state.text == "One\nTwo\nThree\n")
    }

    // MARK: The keyboard after a send

    /// The real reply field beside another field, with a reply typed in it.
    private func withReply(
        transport: HeldWriteTransport,
        _ body: @MainActor (AppModel, NewMessagesLayoutTests.Hosted, NSTextField, @escaping @MainActor () -> String) async throws -> Void
    ) async throws {
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            model.navigation.selectThread(300)
            let thread = MessageFixture.thread(300, name: "Group work", with: ["Maja Holm", "Jonas Lind"])
            let view = NewConversationView(drafts: model.drafts, thread: thread, me: 1, back: nil, onChange: { _ in })
            let page = NewMessagesLayoutTests.Hosted(
                VStack { TextField("Other", text: .constant("")); view }.environment(model).environment(model.navigation), width: 1_000)
            defer { page.close() }
            try await page.wait("the reply field") { page.host.views(NSTextField.self).filter(\.isEditable).count == 2 }
            let reply = try #require(page.host.views(NSTextField.self).filter(\.isEditable).first { $0.placeholderString != "Other" })
            let other = try #require(page.host.views(NSTextField.self).filter(\.isEditable).first { $0 !== reply })
            page.window.makeFirstResponder(reply)
            let editor = try #require(page.window.firstResponder as? NSTextView)
            editor.insertText("Hello", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await page.host.layOut(5)
            try await body(model, page, other) {
                model.drafts.replyCompose(for: 300).replyText
            }
        }
    }

    private func settle(_ page: NewMessagesLayoutTests.Hosted) async throws {
        try await page.host.layOut(15)
    }

    /// The next message is typed on without a click; after a failure the kept text is typed on too.
    @Test(arguments: [200, 500]) func typingGoesOnAfterASend(status: Int) async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2", status: status)
        try await withReply(transport: transport) { _, page, _, text in
            page.window.sendEvent(try NSEvent.key("\r", 36, in: page.window))
            await transport.gate.waitUntilStarted()
            try await settle(page)
            transport.gate.resume()
            try await page.wait("the end of the send") { status == 500 || text().isEmpty }
            try await settle(page)
            page.window.sendEvent(try NSEvent.key("x", 7, in: page.window))
            try await settle(page)
            #expect(text() == (status == 200 ? "x" : "Hellox"))
            #expect(transport.writes.count == 1)
        }
    }

    /// The conversation a new message starts takes the keyboard, unless the person went on to the list's search meanwhile.
    @Test(arguments: [false, true]) func typingGoesOnInTheConversationANewMessageStarts(goesElsewhere: Bool) async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2")
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            model.navigation.writeNewMessage()
            model.drafts.newMessage.add(Recipient(recipientId: 9, label: "Ida Berg"))
            model.drafts.newMessage.text = "Hello"
            let page = NewMessagesLayoutTests.Hosted(
                NewMessagesView().environment(model).environment(model.navigation), width: 1_100)
            defer { page.close() }
            @MainActor func field(_ prompt: String) -> NSTextField? {
                page.host.views(NSTextField.self).filter(\.isEditable).first { $0.placeholderString?.hasPrefix(prompt) == true || $0.placeholderAttributedString?.string.hasPrefix(prompt) == true }
            }
            try await page.wait("the message field") { field("Message") != nil && field("Search") != nil }
            try await settle(page)
            page.window.makeFirstResponder(field("Message"))
            page.window.sendEvent(try NSEvent.key("\r", 36, in: page.window))
            await transport.gate.waitUntilStarted()
            try await settle(page)
            if goesElsewhere { page.window.makeFirstResponder(field("Search")) }
            transport.gate.resume()
            try await page.wait("the conversation") { model.navigation.selectedThread == 300 }
            try await settle(page)
            page.window.sendEvent(try NSEvent.key("x", 7, in: page.window))
            try await settle(page)
            #expect(model.drafts.replyCompose(for: 300).replyText == (goesElsewhere ? "" : "x"))
            #expect(transport.writes.count == 1)
        }
    }

    /// The page a message was sent from reads what came of it. Someone who left and came back has another page, which
    /// must show it too, or they send it again. Staying costs the one read of the list it always did.
    @Test(arguments: [false, true], [false, true])
    func aSentMessageShowsAlsoOnThePageOpenedMeanwhile(isNew: Bool, leaves: Bool) async throws {
        let list = "instantmessages/messagethreads/v4", text = "Thursday at ten"
        let hasArrived = OSAllocatedUnfairLock(initialState: false)
        let site = specTransport { request in
            let arrived = hasArrived.withLock { $0 }
            let first = #"{"MessageId": 1, "Created": "2026-12-03T09:00:00Z", "CreatedBy": 2, "Text": "When?"}"#
            let sent = #"{"MessageId": 2, "Created": "2026-12-03T10:00:00Z", "CreatedBy": 1001, "Text": "\#(text)"}"#
            func thread(_ id: Int, _ name: String, _ last: String) -> String {
                #"""
                {"InstantMessageThreadId": \#(id), "Name": "\#(name)", "SortIndex": \#(1_000 - id), "LastReadInstantMessageId": 2,
                 "Participants": [{"PersonId": 1001, "FullName": "Alex Example"}, {"PersonId": 2, "FullName": "Maja Holm"}],
                 "LastMessage": \#(last)}
                """#
            }
            switch request.routeTemplate {
            case list:
                let theirs = isNew && !arrived ? [] : [thread(300, "Lab partners", arrived ? sent : first)]
                let threads = theirs + [thread(301, "Seminar group 3", first)]
                return .json(#"{"Threads": \#(FixtureResponses.page(threads.joined(separator: ","), count: threads.count)), "HasMore": false}"#)
            case "instantmessages/messagethreads/{id}/messages/v3":
                let messages = (arrived ? [sent] : []) + (isNew ? [] : [first])
                return .json(#"{"HasMore": false, "Messages": \#(FixtureResponses.page(messages.joined(separator: ","), count: messages.count))}"#)
            default:
                return nil
            }
        }
        let transport = HeldWriteTransport(holding: "instantmessages/v2", reads: site)
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            let navigation = model.navigation
            @MainActor func open() -> NewMessagesLayoutTests.Hosted {
                navigation.show(.messages)
                if isNew { navigation.writeNewMessage() } else { navigation.selectThread(300) }
                return NewMessagesLayoutTests.Hosted(NewMessagesView().environment(model).environment(navigation), width: 1_100)
            }
            if isNew {
                model.drafts.newMessage.add(Recipient(recipientId: 2, label: "Maja Holm"))
                model.drafts.newMessage.text = text
            } else {
                model.drafts.setRedesignedReplyDraft(text, threadId: 300)
            }
            let sender = open()
            defer { sender.close() }
            try await sender.wait("the page") { sender.button("Send to") != nil && sender.button("Seminar group 3") != nil }
            #expect(sender.button("Send to")?.accessibilityPerformPress?() == true)
            await transport.gate.waitUntilStarted()
            if leaves {
                sender.close()
                navigation.show(.home)
            }
            let page = leaves ? open() : sender
            defer { page.close() }
            try await page.wait("the page, also after coming back") { page.button("Seminar group 3") != nil }
            try await settle(page)
            let reads = site.requests.count { $0.routeTemplate == list }
            hasArrived.withLock { $0 = true }
            transport.gate.resume()
            try await page.wait("the sent message in its conversation", tries: 500) {
                AccessibilityTree.first(in: page.host) {
                    AccessibilityTree.label(of: $0).map { $0.hasPrefix("You") && $0.contains(text) } == true
                } != nil
            }
            try await settle(page)
            #expect(navigation.selectedThread == 300)
            #expect(transport.writes.count == 1)
            if !leaves { #expect(site.requests.count { $0.routeTemplate == list } == reads + 1) }
        }
    }

    /// Reading a conversation marks it read. What was sent elsewhere must not do that to one with something new in it,
    /// while nobody has it in front of them: with Laer behind another app, or under a file that fills the window.
    @Test(arguments: [false, true]) func whatWasSentElsewhereLeavesAnUnreadConversationUnread(underAFile: Bool) async throws {
        let list = "instantmessages/messagethreads/v4"
        let hasArrived = OSAllocatedUnfairLock(initialState: false)
        let site = specTransport { request in
            let arrived = hasArrived.withLock { $0 }
            func message(_ id: Int) -> String { #"{"MessageId": \#(id), "Created": "2026-12-03T09:00:00Z", "CreatedBy": 2, "Text": "When?"}"# }
            func thread(_ id: Int, _ name: String, last: Int) -> String {
                #"""
                {"InstantMessageThreadId": \#(id), "Name": "\#(name)", "SortIndex": \#(1_000 - id), "LastReadInstantMessageId": 1,
                 "Participants": [{"PersonId": 1001, "FullName": "Alex Example"}, {"PersonId": 2, "FullName": "Maja Holm"}],
                 "LastMessage": \#(message(last))}
                """#
            }
            switch request.routeTemplate {
            case list:
                let threads = [thread(300, "Lab partners", last: 1), thread(301, "Seminar group 3", last: arrived ? 5 : 1)]
                return .json(#"{"Threads": \#(FixtureResponses.page(threads.joined(separator: ","), count: 2)), "HasMore": false}"#)
            case "instantmessages/messagethreads/{id}/messages/v3":
                return .json(#"{"HasMore": false, "Messages": \#(FixtureResponses.page(message(1), count: 1))}"#)
            default:
                return nil
            }
        }
        let transport = HeldWriteTransport(holding: "instantmessages/v2", reads: site)
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            let reply = model.drafts.replyCompose(for: 300)
            model.drafts.setRedesignedReplyDraft("Hello", threadId: 300)
            let send = Task { await reply.sendReply(text: "Hello", threadId: 300, using: model) }
            await transport.gate.waitUntilStarted()
            model.navigation.show(.messages)
            model.navigation.selectThread(301)
            let page = NewMessagesLayoutTests.Hosted(NewMessagesView().environment(model).environment(model.navigation), width: 1_100)
            defer { page.close() }
            @MainActor func reads(_ route: String) -> Int { site.requests.count { $0.routeTemplate == route } }
            let conversation = "instantmessages/messagethreads/{id}/messages/v3"
            try await page.wait("the other conversation") { page.button("Lab partners") != nil && reads(conversation) > 0 }
            try await settle(page)
            if underAFile {
                model.reader.isFull = true
                page.setFront(key: true)
                try await settle(page)
            }
            let before = reads(conversation), lists = reads(list)
            hasArrived.withLock { $0 = true }
            transport.gate.resume()
            #expect(await send.value)
            try await page.wait("the list to be read again") { reads(list) > lists }
            try await settle(page)
            #expect(reads(conversation) == before)
        }
    }

    /// The next account must not read, mark as read or save what the one before it wrote to.
    @Test(arguments: [false, true])
    func whatFollowsAWriteReadsNothingAsTheNextAccount(isReply: Bool) async throws {
        let site = specTransport { _ in nil }
        let transport = HeldWriteTransport(
            holding: isReply ? "instantmessages/v2" : "lightbulletins/{id}/comments/v2", reads: site)
        let route = isReply ? "instantmessages/messagethreads/{id}/messages/v3" : "lightbulletins/{id}/comments/v1"
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            let person = try #require(model.account?.person)
            let reply = model.drafts.replyCompose(for: 300), comment = model.drafts.commentDraft(for: 5)
            let bulletin = try JSONDecoder().decode(Bulletin.self, from: Data(#"{"LightBulletinId": 5, "AllowComments": true}"#.utf8))
            let thread = MessageFixture.thread(300, name: "Group work", with: ["Maja Holm", "Jonas Lind"])
            model.drafts.setRedesignedReplyDraft("Hello", threadId: 300)
            comment.text = "Hello"
            let page = NewMessagesLayoutTests.Hosted(
                Group {
                    if isReply {
                        NewConversationView(drafts: model.drafts, thread: thread, me: 1, back: nil, onChange: { _ in })
                    } else {
                        BulletinComments(bulletin: bulletin)
                    }
                }
                .environment(model).environment(model.navigation), width: 1_000)
            defer { page.close() }
            @MainActor func reads() -> Int { site.requests.count { $0.routeTemplate == route } }
            let button = isReply ? "Send to" : "Post"
            try await page.wait("the page") { page.button(button) != nil && reads() > 0 }
            try await settle(page)
            #expect(page.button(button)?.accessibilityPerformPress?() == true)
            await transport.gate.waitUntilStarted()
            page.close()
            await model.startIsolatedSession(person: Person(personId: person.personId + 1))
            let before = reads()
            transport.gate.resume()
            let action = isReply ? reply.action : comment.post
            await waitUntil { !action.isRunning }
            try #require(action.phase == .idle, "it went, so what follows it is due")
            try await settle(page)
            #expect(reads() == before)
            let saved = await model.account?.snapshots.saved(.bulletinComments(bulletinId: 5))
            #expect(saved == nil)
        }
    }

    /// Someone who went on to another field meanwhile keeps the cursor there.
    @Test func aSendThatEndsLeavesTheCursorWhereThePersonWent() async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2")
        try await withReply(transport: transport) { _, page, other, text in
            page.window.sendEvent(try NSEvent.key("\r", 36, in: page.window))
            await transport.gate.waitUntilStarted()
            try await settle(page)
            page.window.makeFirstResponder(other)
            transport.gate.resume()
            try await page.wait("the end of the send") { text().isEmpty }
            try await settle(page)
            #expect((page.window.firstResponder as? NSTextView)?.delegate === other)
        }
    }

    /// Before the first has had any time to start.
    @Test func twoQuickReturnsSendOnce() async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2")
        try await withReply(transport: transport) { _, page, _, text in
            let key = try NSEvent.key("\r", 36, in: page.window)
            page.window.sendEvent(key)
            page.window.sendEvent(key)
            await transport.gate.waitUntilStarted()
            try await settle(page)
            #expect(transport.writes.count == 1)
            transport.gate.resume()
            try await page.wait("the end of the send") { text().isEmpty }
            try await settle(page)
            #expect(transport.writes.count == 1)
        }
    }

    @Test func returnOnASuggestedPersonPicksThemAndDoesNotSend() async throws {
        let transport = HeldWriteTransport(holding: "none")
        try await withTestModel(transport: transport) { model in
            let draft = NewMessageDraft()
            draft.add(Recipient(recipientId: 9, label: "Ida Berg"))
            draft.text = "Hello"
            let page = NewMessagesLayoutTests.Hosted(NewMessagesNewConversation(draft: draft, back: nil, onClose: {}, onSent: { _, _ in })
                .environment(model).environment(model.navigation), width: 900)
            defer { page.close() }
            try await page.wait("the fields") { page.host.views(NSTextField.self).filter(\.isEditable).count == 2 }
            page.window.makeFirstResponder(page.host.views(NSTextField.self).filter(\.isEditable).first { $0.stringValue.isEmpty })
            let editor = try #require(page.window.firstResponder as? NSTextView)
            editor.insertText("rob", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await page.wait("the suggestion") { page.element("Robin Example") != nil }
            page.window.sendEvent(try NSEvent.key("\r", 36, in: page.window))
            try await settle(page)
            #expect(draft.recipients.map(\.recipientId) == [9, 3])
            #expect(transport.writes.isEmpty)
            #expect(draft.text == "Hello")
        }
    }

    /// Two people match: the arrows move the lit name, and Return adds that one, not the first.
    @Test func theArrowsChooseAmongSuggestedPeople() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "instantmessages/recipients/search/v1" else { return nil }
            return .json(#"""
            [{"Id": 3, "Label": "Nora Teacher", "UserName": "a", "TypeName": "Person", "CanReceive": true},
             {"Id": 4, "Label": "Nora Student", "UserName": "b", "TypeName": "Person", "CanReceive": true},
             {"Id": 5, "Label": "Nora Third", "UserName": "c", "TypeName": "Person", "CanReceive": true}]
            """#)
        }
        // Down twice, up once.
        for (keys, chosen) in [([125], 4), ([125, 125, 126], 4), ([125, 125, 125], 5), ([], 3)] as [([UInt16], Int)] {
            try await withTestModel(transport: transport) { model in
                let draft = NewMessageDraft()
                let page = NewMessagesLayoutTests.Hosted(NewMessagesNewConversation(draft: draft, back: nil, onClose: {}, onSent: { _, _ in })
                    .environment(model).environment(model.navigation), width: 900)
                defer { page.close() }
                try await page.wait("the fields") { page.host.views(NSTextField.self).filter(\.isEditable).count == 2 }
                let to = page.host.views(NSTextField.self).filter(\.isEditable).max { fromBottom($0) < fromBottom($1) }
                page.window.makeFirstResponder(to)
                let editor = try #require(page.window.firstResponder as? NSTextView)
                editor.insertText("nora", replacementRange: NSRange(location: NSNotFound, length: 0))
                try await page.wait("the suggestions", tries: 200) { page.element("Nora Third") != nil }
                for code in keys {
                    let arrow = String(UnicodeScalar(code == 125 ? NSDownArrowFunctionKey : NSUpArrowFunctionKey)!)
                    page.window.sendEvent(try NSEvent.key(arrow, code, [.numericPad, .function], in: page.window))
                    try await page.host.layOut(3)
                }
                page.window.sendEvent(try NSEvent.key("\r", 36, in: page.window))
                try await page.wait("the person") { !draft.recipients.isEmpty }
                #expect(draft.recipients.map(\.recipientId) == [chosen], "after \(keys)")
            }
        }
    }

    private func fromBottom(_ view: NSView) -> CGFloat { view.convert(view.bounds, to: nil).midY }

    /// A reply is thrown away only after a yes, as a new message is, and no other conversation's with it. Spaces alone
    /// are nothing to lose.
    @Test(arguments: [("A long answer", true), ("  ", false)])
    func discardingAReplyAsksFirst(text: String, asks: Bool) async throws {
        try await withTestModel { model in
            await model.refreshAll()
            let thread = MessageFixture.thread(300, name: "Group work", with: ["Maja Holm", "Jonas Lind"])
            let page = NewMessagesLayoutTests.Hosted(
                NewConversationView(drafts: model.drafts, thread: thread, me: 1, back: nil, onChange: { _ in })
                    .environment(model).environment(model.navigation), width: 1_000)
            defer { page.close() }
            model.drafts.setRedesignedReplyDraft(text, threadId: 300)
            model.drafts.setRedesignedReplyDraft("Another draft", threadId: 2)
            try await page.wait("Discard draft") { page.button("Discard draft") != nil }
            #expect(page.button("Discard draft")?.accessibilityPerformPress?() == true)
            guard asks else {
                try await page.wait("the spaces to go") { model.drafts.replyCompose(for: 300).replyText.isEmpty }
                return
            }
            try await page.wait("the question", tries: 200) { page.window.attachedSheet != nil }
            #expect(model.drafts.replyCompose(for: 300).replyText == text, "it went without an answer")
            let sheet = try #require(page.window.attachedSheet?.contentView)
            let buttons = sheet.views(NSButton.self)
            #expect(Set(buttons.map(\.title)).isSuperset(of: ["Discard", "Keep Editing"]))
            buttons.first { $0.title == "Discard" }?.performClick(nil)
            try await page.wait("the reply to go") { model.drafts.replyCompose(for: 300).replyText.isEmpty }
            #expect(model.drafts.redesignedReplyDrafts[2] == "Another draft")
        }
    }
}

/// Answers every write with a fixed body, holding the named route until the test lets it go.
private final class HeldWriteTransport: WriteTransport, @unchecked Sendable {
    let gate = SuspendedOperation()
    private let held: String
    private let status: Int
    private let lock = NSLock()
    private var recorded: [WriteRequest] = []
    private let base: any ReadTransport

    init(holding route: String, status: Int = 200, reads: any ReadTransport = FixtureWorld()) {
        held = route
        self.status = status
        base = reads
    }

    var writes: [WriteRequest] { lock.withLock { recorded } }

    func send(_ request: ReadRequest) async throws -> ReadResponse { try await base.send(request) }

    func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
        lock.withLock { recorded.append(request) }
        if request.routeTemplate == held { await gate.pause() }
        return .json(#"{"InstantMessageThreadId": 300, "Id": 77}"#, status: status)
    }
}
