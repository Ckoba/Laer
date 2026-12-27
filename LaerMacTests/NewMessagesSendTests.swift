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
            let activity = try #require(model.accountFile("home.activity.json"))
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

    @Test func sendNeedsTextOrAFileAndARecipient() {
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
            guard case .ready(let person) = model.authState else {
                Issue.record("Expected a signed-in fixture")
                return
            }
            await model.startIsolatedSession(person: person)
            #expect(model.navigation.redesignedReplyDrafts[300] == nil)
            #expect(model.navigation.redesignedReplyDrafts[301] == "Another draft")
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

    @Test(arguments: [500, 200])
    func aNewMessageLeftWhileItSendsIsKeptUntilItHasGone(status: Int) async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2", status: status)
        try await withTestModel(transport: transport) { model in
            let navigation = model.navigation
            navigation.show(.messages)
            navigation.writeNewMessage()
            let draft = navigation.newMessage
            draft.add(Recipient(recipientId: 3, label: "Ida Berg"))
            draft.text = "Is the lab open?"
            let send = Task { await draft.send(using: model) }
            await transport.gate.waitUntilStarted()
            navigation.closeNewMessage()
            draft.reset()
            draft.add(Recipient(recipientId: 4, label: "Anna Holm"))
            #expect(draft.recipients.map(\.recipientId) == [3], "who gets it is fixed once it is on its way")
            #expect(navigation.newMessage.text == "Is the lab open?", "closing the pane must not empty a message still being sent")
            transport.gate.resume()
            #expect(await send.value == (status == 200 ? 300 : nil))
            #expect(navigation.newMessage.hasContent == (status != 200))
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
            let navigation = model.navigation
            let draft = navigation.newMessage
            draft.add(Recipient(recipientId: 3, label: "Ida Berg"))
            draft.text = "Is the lab open?"
            navigation.flushReplyDrafts()
            @MainActor func kept() -> Bool {
                let root = FileManager.default.enumerator(at: model.localDataRoot, includingPropertiesForKeys: nil)
                return root?.contains { ($0 as? URL)?.lastPathComponent == "new-message.json" } == true
            }
            try #require(kept())
            let sent = await draft.send(using: model) {
                navigation.flushReplyDrafts()
                #expect(!kept(), "it would return as unsent after quitting here")
                #expect(draft.hasContent, "it stays on screen until its conversation takes its place")
            }
            #expect(sent == 412 && !draft.hasContent && !kept())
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
            let navigation = model.navigation
            let draft = navigation.newMessage
            draft.add(Recipient(recipientId: 3, label: "Ida Berg"))
            draft.text = "Is the lab open?"
            let send = Task { await draft.send(using: model) }
            await transport.gate.waitUntilStarted()
            await model.startIsolatedSession(person: Person(personId: person.personId + 1))
            await model.startIsolatedSession(person: person)
            try #require(navigation.newMessage !== draft && navigation.newMessage.text == "Is the lab open?")
            if writesAnother {
                navigation.newMessage.text = "Another one"
                navigation.flushReplyDrafts()
            }
            transport.gate.resume()
            _ = await send.value
            await model.startIsolatedSession(person: Person(personId: person.personId + 1))
            await model.startIsolatedSession(person: person)
            #expect(navigation.newMessage.text == (writesAnother ? "Another one" : ""))
        }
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
            navigation.newMessage.add(Recipient(recipientId: 3, label: "Ida Berg", userName: "ida"))
            navigation.newMessage.text = "Is the lab open?"
            navigation.newMessage.compose.attachments = AttachmentDraft(files: [file()])
            navigation.show(.home)
            #expect(!navigation.isWritingNewMessage)
            navigation.goBack()
            #expect(navigation.isWritingNewMessage && navigation.pendingMove == nil, "Back returns to it, with nothing to ask")
            navigation.selectThread(300)
            #expect(!navigation.isWritingNewMessage && navigation.newMessage.hasContent)

            await model.startIsolatedSession(person: Person(personId: person.personId + 1))
            #expect(!navigation.newMessage.hasContent)
            await model.startIsolatedSession(person: person)
            #expect(navigation.newMessage.recipients.map(\.label) == ["Ida Berg"])
            #expect(navigation.newMessage.text == "Is the lab open?")
            #expect(navigation.newMessage.missingFiles == [file().name], "its files are not kept, and it says so")
            let twins = NewMessageDraft(.init(recipients: [], text: "", files: ["notes.pdf", "notes.pdf"]))
            twins.attachedFilesChanged(from: [], to: ["notes.pdf"])
            twins.attachedFilesChanged(from: ["notes.pdf"], to: ["notes.pdf", "photo.png"])
            #expect(twins.missingFiles == ["notes.pdf"], "two files can share a name")
            navigation.newMessage.reset()
            await model.startIsolatedSession(person: person)
            #expect(!navigation.newMessage.hasContent)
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

    /// The message field of either interface, counting what it sends.
    @MainActor final class Field {
        @Observable final class State {
            var text = ""
            var isOff = false
            @ObservationIgnored var sent: [String] = []
        }

        struct Redesigned: View {
            @Bindable var state: State
            @SwiftUI.State private var compose = NewMessagesCompose()
            var body: some View {
                NewMessagesComposer(compose: compose, text: $state.text, placeholder: "Message", sendLabel: "Study group",
                                    needsRecipient: state.isOff) { _ in state.sent.append(state.text) }
            }
        }

        struct Classic: View {
            @Bindable var state: State
            var body: some View {
                MessageComposerBar(label: "Message", text: $state.text, canSend: !state.isOff && !state.text.isBlank, isSending: false,
                                   onAttach: {}, onSend: { state.sent.append(state.text) })
            }
        }

        let state = State()
        let page: NewMessagesLayoutTests.Hosted
        let editor: NSTextView

        init(redesigned: Bool, isOff: Bool = false) async throws {
            state.isOff = isOff
            let view = redesigned ? AnyView(Redesigned(state: state)) : AnyView(Classic(state: state))
            let page = NewMessagesLayoutTests.Hosted(view.frame(width: 600, height: 200), width: 600, height: 200)
            func field(in view: NSView) -> NSTextField? {
                (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap { field(in: $0) }.first
            }
            try await page.wait("the field") { field(in: page.host) != nil }
            page.window.makeFirstResponder(field(in: page.host))
            self.page = page
            editor = try #require(page.window.firstResponder as? NSTextView)
        }

        func type(_ text: String) { editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }

        func press(_ characters: String = "\r", _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false) async throws {
            let key = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: page.window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: characters == "\r" ? 36 : 76))
            // Between two keys the view takes in the first.
            page.host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
            // As the app does: a shortcut first, then the field.
            if !(flags.contains(.command) && page.window.performKeyEquivalent(with: key)) { page.window.sendEvent(key) }
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    @Test(arguments: [true, false]) func returnSendsOnceAndLeavesTheTextAlone(redesigned: Bool) async throws {
        let field = try await Field(redesigned: redesigned)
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

    @Test(arguments: [true, false]) func returnDoesNothingWhileSendIsOff(redesigned: Bool) async throws {
        let field = try await Field(redesigned: redesigned, isOff: true)
        defer { field.page.close() }
        field.type("Hello")
        try await field.press()
        field.type("!")
        #expect(field.state.sent.isEmpty)
        #expect(field.state.text == "Hello!")
    }

    @Test(arguments: [true, false], [NSEvent.ModifierFlags.command.rawValue, NSEvent.ModifierFlags.shift.rawValue])
    func commandOrShiftReturnStartsANewLineAtTheCursor(redesigned: Bool, flags: UInt) async throws {
        let field = try await Field(redesigned: redesigned)
        defer { field.page.close() }
        field.type("Hello there")
        field.editor.setSelectedRange(NSRange(location: 5, length: 0))
        try await field.press("\r", NSEvent.ModifierFlags(rawValue: flags))
        field.type("x")
        #expect(field.state.text == "Hello\nx there")
        #expect(field.state.sent.isEmpty)
    }

    /// An accent or Japanese being typed: Return belongs to the word.
    @Test(arguments: [true, false]) func returnThatEndsAWordBeingComposedDoesNotSend(redesigned: Bool) async throws {
        let field = try await Field(redesigned: redesigned)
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
    @Test(arguments: [true, false]) func pastingSeveralLinesDoesNotSend(redesigned: Bool) async throws {
        let field = try await Field(redesigned: redesigned)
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

    private static func fields(in view: NSView) -> [NSTextField] {
        [view as? NSTextField].compactMap { $0 }.filter(\.isEditable) + view.subviews.flatMap(fields)
    }

    private static func key(_ characters: String, _ code: UInt16, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// The real reply field of either interface beside another field, with a reply typed in it.
    private func withReply(
        redesigned: Bool, transport: HeldWriteTransport,
        _ body: @MainActor (AppModel, NewMessagesLayoutTests.Hosted, NSTextField, @escaping @MainActor () -> String) async throws -> Void
    ) async throws {
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            model.navigation.selectThread(300)
            let thread = MessageFixture.thread(300, name: "Group work", with: ["Maja Holm", "Jonas Lind"])
            let view = redesigned
                ? AnyView(NewConversationView(thread: thread, me: 1, back: nil, onChange: { _ in })) : AnyView(MessagesView())
            let page = NewMessagesLayoutTests.Hosted(
                VStack { TextField("Other", text: .constant("")); view }.environment(model).environment(model.navigation), width: 1_000)
            defer { page.close() }
            try await page.wait("the reply field") { Self.fields(in: page.host).count == 2 }
            let reply = try #require(Self.fields(in: page.host).first { $0.placeholderString != "Other" })
            let other = try #require(Self.fields(in: page.host).first { $0 !== reply })
            page.window.makeFirstResponder(reply)
            let editor = try #require(page.window.firstResponder as? NSTextView)
            editor.insertText("Hello", replacementRange: NSRange(location: NSNotFound, length: 0))
            for _ in 0..<5 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
            try await body(model, page, other) {
                redesigned ? model.navigation.replyCompose(for: 300).replyText : model.navigation.replyDrafts[300] ?? ""
            }
        }
    }

    private func settle(_ page: NewMessagesLayoutTests.Hosted) async throws {
        for _ in 0..<15 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
    }

    /// The next message is typed on without a click; after a failure the kept text is typed on too.
    @Test(arguments: [true, false], [200, 500]) func typingGoesOnAfterASend(redesigned: Bool, status: Int) async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2", status: status)
        try await withReply(redesigned: redesigned, transport: transport) { _, page, _, text in
            page.window.sendEvent(try Self.key("\r", 36, in: page.window))
            await transport.gate.waitUntilStarted()
            try await settle(page)
            transport.gate.resume()
            try await page.wait("the end of the send") { status == 500 || text().isEmpty }
            try await settle(page)
            page.window.sendEvent(try Self.key("x", 7, in: page.window))
            try await settle(page)
            #expect(text() == (status == 200 ? "x" : "Hellox"))
            #expect(transport.writes.count == 1)
        }
    }

    /// Someone who went on to another field meanwhile keeps the cursor there.
    @Test(arguments: [true, false]) func aSendThatEndsLeavesTheCursorWhereThePersonWent(redesigned: Bool) async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2")
        try await withReply(redesigned: redesigned, transport: transport) { _, page, other, text in
            page.window.sendEvent(try Self.key("\r", 36, in: page.window))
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
    @Test(arguments: [true, false]) func twoQuickReturnsSendOnce(redesigned: Bool) async throws {
        let transport = HeldWriteTransport(holding: "instantmessages/v2")
        try await withReply(redesigned: redesigned, transport: transport) { _, page, _, text in
            let key = try Self.key("\r", 36, in: page.window)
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
            let page = NewMessagesLayoutTests.Hosted(NewMessagesNewConversation(draft: draft, back: nil, onClose: {}, onSent: { _ in })
                .environment(model).environment(model.navigation), width: 900)
            defer { page.close() }
            try await page.wait("the fields") { Self.fields(in: page.host).count == 2 }
            page.window.makeFirstResponder(Self.fields(in: page.host).first { $0.stringValue.isEmpty })
            let editor = try #require(page.window.firstResponder as? NSTextView)
            editor.insertText("rob", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await page.wait("the suggestion") { page.element("Robin Example") != nil }
            page.window.sendEvent(try Self.key("\r", 36, in: page.window))
            try await settle(page)
            #expect(draft.recipients.map(\.recipientId) == [9, 3])
            #expect(transport.writes.isEmpty)
            #expect(draft.text == "Hello")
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
