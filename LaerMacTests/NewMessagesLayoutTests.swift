import AppKit
import LaerCore
import LaerFixtures
import os
import SwiftUI
import Testing
@testable import Laer

/// What the redesigned Messages page shows around an empty inbox, a new message and a draft.
/// Hand-written threads with made-up names, example host.
@Suite(.serialized)
@MainActor
struct NewMessagesLayoutTests {
    private static let thread = #"""
    {"InstantMessageThreadId": 1, "Name": "Seminar group 3", "SortIndex": 900, "LastReadInstantMessageId": 110,
     "Participants": [{"PersonId": 1001, "FullName": "Alex Example"}, {"PersonId": 2, "FullName": "Maja Holm"}],
     "LastMessage": {"MessageId": 110, "Created": "2026-12-03T09:00:00Z", "CreatedBy": 2, "CreatedByName": "Maja Holm",
                     "Text": "See you Thursday."}}
    """#

    private func transport(threads: [String]) -> RecordingTransport {
        specTransport { request in
            switch request.routeTemplate {
            case "instantmessages/messagethreads/v4":
                return .json(#"{"Threads": \#(FixtureResponses.page(threads.joined(separator: ","), count: threads.count)), "HasMore": false}"#)
            case "instantmessages/messagethreads/unread/count/v1":
                return .json("0")
            case "instantmessages/messagethreads/{id}/messages/v3":
                return .json(#"{"HasMore": false, "Messages": \#(FixtureResponses.page("", count: 0))}"#)
            default:
                return nil
            }
        }
    }

    /// Hosts the page and waits until its texts satisfy `done`.
    private func texts(
        of page: some View, width: CGFloat, until done: ([String]) -> Bool
    ) async throws -> (texts: [String], host: NSView) {
        let size = CGSize(width: width, height: 700)
        let host = NSHostingView(rootView: page.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        var texts: [String] = []
        for _ in 0..<400 {
            host.layoutSubtreeIfNeeded()
            texts = AccessibilityTree.texts(in: host)
            if done(texts) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        return (texts, host)
    }

    private func messages(_ model: AppModel) -> some View {
        NewMessagesView().environment(model).environment(model.navigation)
    }

    @Test(arguments: [1_100.0, 600.0])
    func anEmptyInboxIsOnePaneWithOneNewMessageActionAndNoStrandedSearchBar(width: CGFloat) async throws {
        try await withTestModel(transport: transport(threads: [])) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            let (texts, host) = try await texts(of: messages(model), width: width) { $0.contains("No messages") }
            try #require(texts.contains("No messages"), "The empty inbox never said so: \(texts)")
            #expect(!texts.contains("Search messages"), "A search bar is stranded above an empty inbox")
            let actions = AccessibilityTree.elements(in: host).filter { AccessibilityTree.label(of: $0) == "New message" }
            #expect(actions.count == 1, "New message is offered \(actions.count) times")
        }
    }

    @Test func anInboxWithConversationsKeepsItsSearchAndNewMessage() async throws {
        try await withTestModel(transport: transport(threads: [Self.thread])) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            let (texts, _) = try await texts(of: messages(model), width: 1_100) { $0.contains("Search messages") }
            #expect(texts.contains("Search messages"))
            #expect(texts.contains("New message"))
            #expect(!texts.contains("No messages"))
        }
    }

    // MARK: The open conversation

    private nonisolated static func conversation(_ id: Int, _ name: String, last: Int, lastRead: Int) -> String {
        #"""
        {"InstantMessageThreadId": \#(id), "Name": "\#(name)", "SortIndex": \#(1_000 - id), "LastReadInstantMessageId": \#(lastRead),
         "Participants": [{"PersonId": 1001, "FullName": "Alex Example"}, {"PersonId": 2, "FullName": "Maja Holm"}],
         "LastMessage": {"MessageId": \#(last), "Created": "2026-12-03T09:00:00Z", "CreatedBy": 2, "Text": "Message \#(last)"}}
        """#
    }

    private nonisolated static func messages(_ ids: [Int], hasMore: Bool = false, noticeAt notice: Int? = nil) -> ReadResponse {
        let items = ids.sorted(by: >).map {
            #"{"MessageId": \#($0), "Created": "2026-12-03T09:00:00Z", "CreatedBy": 2, "Text": "Message \#($0)", "IsSystemMessage": \#($0 == notice)}"#
        }
        return .json(#"{"HasMore": \#(hasMore), "Messages": \#(FixtureResponses.page(items.joined(separator: ","), count: ids.count))}"#)
    }

    private final class FrontWindow: NSWindow {
        var isKey = false
        var isShown = false
        override var isKeyWindow: Bool { isKey }
        override var occlusionState: NSWindow.OcclusionState { isShown ? .visible : [] }
    }

    @MainActor final class Hosted {
        let window: NSWindow
        let host: NSView

        init(_ page: some View, width: CGFloat, height: CGFloat = 700) {
            window = FrontWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled],
                              backing: .buffered, defer: false)
            host = NSHostingView(rootView: page)
            window.contentView = host
        }

        func close() { window.contentView = nil }

        /// Stands in for the window server, which never puts a test's window in front.
        func setFront(key: Bool, visible: Bool = true) {
            guard let window = window as? FrontWindow else { return }
            window.isKey = key
            window.isShown = visible
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }

        /// Ends as soon as it is done; the many tries are only for a very busy Mac.
        func wait(_ what: String, tries: Int = 3_000, until done: @MainActor () -> Bool) async throws {
            for _ in 0..<tries {
                host.layoutSubtreeIfNeeded()
                if done() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(done(), "\(what): \(AccessibilityTree.texts(in: host))")
        }

        func element(_ text: String) -> AnyObject? {
            AccessibilityTree.first(in: host) {
                [AccessibilityTree.label(of: $0), AccessibilityTree.title(of: $0), AccessibilityTree.text(of: $0)]
                    .contains { $0?.contains(text) == true }
            }
        }

        func button(_ text: String) -> AnyObject? {
            AccessibilityTree.first(in: host) {
                $0.accessibilityRole?() == .button
                    && [AccessibilityTree.label(of: $0), AccessibilityTree.title(of: $0)].contains { $0?.contains(text) == true }
            }
        }

        /// Scrolls with wheel events, as far as `distance` or the edge. Moving the clip view itself goes past
        /// SwiftUI, which may then put it back.
        func scroll(_ scroll: NSScrollView, by distance: CGFloat) async throws {
            var left = distance
            var isAtEdge: Bool {
                let y = scroll.contentView.bounds.minY
                return distance < 0 ? y <= -scroll.contentInsets.top
                    : y >= (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
            }
            while abs(left) >= 1, !isAtEdge {
                let part = max(-2_000, min(2_000, left)), before = scroll.contentView.bounds.minY
                let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-part), wheel2: 0, wheel3: 0))
                let wheel = try #require(NSEvent(cgEvent: event))
                var tries = 0
                // SwiftUI undoes a scroll that comes before its own, from opening the page, has ended: then again.
                try await wait("the transcript did not scroll") {
                    if scroll.contentView.bounds.minY != before || isAtEdge { return true }
                    if tries % 10 == 0 { scroll.scrollWheel(with: wheel) }
                    tries += 1
                    return false
                }
                // SwiftUI hears of it in the run loop, as it does between a person's own events.
                await withCheckedContinuation { turn in RunLoop.main.perform { turn.resume() } }
                left -= part
            }
        }

        var scrollViews: [NSScrollView] {
            func all(_ view: NSView) -> [NSScrollView] { [view as? NSScrollView].compactMap { $0 } + view.subviews.flatMap(all) }
            return all(host)
        }
    }

    /// One conversation on the site. Reading its messages marks it read there, and each answer is as it was when asked for.
    private final class Site: ReadTransport, Sendable {
        struct State {
            var newest = 6
            var lastRead = 6
            var isListOnline = true
            var delays: [String: Duration] = [:]
            var log: [String] = []
        }

        static let list = "instantmessages/messagethreads/v4"
        static let count = "instantmessages/messagethreads/unread/count/v1"
        static let messages = "instantmessages/messagethreads/{id}/messages/v3"
        private let state = OSAllocatedUnfairLock(initialState: State())
        private let fallback = FixtureTransport()

        func change(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
        func reads(_ route: String) -> Int { state.withLock { $0.log.count { $0 == route } } }

        func send(_ request: ReadRequest) async throws -> ReadResponse {
            let route = request.routeTemplate
            let (answer, delay) = state.withLock { state -> (ReadResponse?, Duration?) in
                state.log.append(route)
                let delay = state.delays[route]
                switch route {
                case Self.list:
                    guard state.isListOnline else { return (.json("{}", status: 500), delay) }
                    let row = conversation(1, "Seminar group 3", last: state.newest, lastRead: state.lastRead)
                    return (.json(#"{"Threads": \#(FixtureResponses.page(row, count: 1)), "HasMore": false}"#), delay)
                case Self.count:
                    return (.json(state.newest > state.lastRead ? "1" : "0"), delay)
                case Self.messages:
                    state.lastRead = state.newest
                    return (NewMessagesLayoutTests.messages(Array(4...state.newest)), delay)
                default:
                    return (nil, nil)
                }
            }
            if let delay { try await Task.sleep(for: delay) }
            if let answer { return answer }
            return try await fallback.send(request)
        }
    }

    /// Lets whatever is still under way end, for what must not have happened.
    private func settle(_ page: Hosted) async throws {
        for _ in 0..<50 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
    }

    /// Refresh reads what is on screen: the conversation as well as the list. So does pressing the open one's row.
    @Test(arguments: [true, false])
    func theOpenConversationIsReadAgainByRefreshOrItsRow(refreshes: Bool) async throws {
        let isOnline = OSAllocatedUnfairLock(initialState: false)
        let hasRead = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "instantmessages/messagethreads/v4":
                let row = Self.conversation(1, "Seminar group 3", last: 6, lastRead: hasRead.withLock { $0 } ? 6 : 4)
                return .json(#"{"Threads": \#(FixtureResponses.page(row, count: 1)), "HasMore": false}"#)
            case "instantmessages/messagethreads/unread/count/v1":
                return .json(hasRead.withLock { $0 } ? "0" : "1")
            case "instantmessages/messagethreads/{id}/messages/v3":
                guard isOnline.withLock({ $0 }) else { return .json("{}", status: 500) }
                hasRead.withLock { $0 = true }
                return Self.messages([4, 5, 6])
            default:
                return nil
            }
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            model.navigation.selectThread(1)
            let probe = RefreshProbe<AnyView>.Box()
            let page = Hosted(RefreshProbe(box: probe) { AnyView(messages(model)) }, width: 1_100)
            defer { page.close() }
            @MainActor func reads() -> Int { transport.requests.count { $0.routeTemplate.hasSuffix("/messages/v3") } }
            try await page.wait("the conversation was not read") { reads() > 0 && page.button("Seminar group 3") != nil }
            let failed = reads()
            isOnline.withLock { $0 = true }
            if refreshes {
                await (try #require(probe.action, "the page gives no Refresh")).actions()
            } else {
                #expect(page.button("Seminar group 3")?.accessibilityPerformPress?() == true)
            }
            try await page.wait("the conversation still shows only what the list knows") { page.element("Message 5") != nil }
            #expect(reads() > failed)
            #expect(hasRead.withLock { $0 })
        }
    }

    /// Reading the messages marks them read on the site, so a timed check does it only for a conversation the person has
    /// in front of them. One that is not is read once its window comes to the front.
    @Test(arguments: [(key: true, visible: true), (key: false, visible: true), (key: true, visible: false)])
    func aTimedCheckReadsANewMessageOnlyInTheConversationInFront(key: Bool, visible: Bool) async throws {
        let site = Site()
        try await withTestModel(transport: site) { model in
            await model.refreshAll()
            let saved = ConversationLoader()
            await saved.load(using: model)
            _ = await model.account?.snapshots.commit(PagedResult(items: saved.records, isComplete: true), to: .conversations(),
                                              at: Date(timeIntervalSinceNow: -3_600))
            site.change { $0.isListOnline = false }
            model.navigation.show(.messages)
            model.navigation.selectThread(1)
            let page = Hosted(messages(model), width: 1_100)
            defer { page.close() }
            try await page.wait("the conversation") { page.element("Message 5") != nil && page.element("Showing the saved copy") != nil }
            page.setFront(key: key, visible: visible)
            let reads = site.reads(Site.messages)
            site.change { $0.isListOnline = true; $0.newest = 7 }
            await model.refreshIfStale()
            try await page.wait("the timed check did not read the list") { page.button("Seminar group 3. Message 7") != nil }
            if !key || !visible {
                try await settle(page)
                #expect(site.reads(Site.messages) == reads, "the timed check read a conversation that is not in front")
                #expect(page.button("Unread. Seminar group 3") != nil)
                #expect(model.unreadThreadCount == 1)
                page.setFront(key: true)
            }
            try await page.wait("the conversation in front was not read") {
                model.unreadThreadCount == 0 && page.button("Unread. Seminar group 3") == nil
            }
            try await settle(page)
            #expect(page.element("Message 7") != nil)
            #expect(site.reads(Site.messages) == reads + 1)
        }
    }

    /// The list's answer can be from before the conversation was read, and still arrive after it.
    @Test func aSlowListDoesNotLeaveAConversationReadHereUnread() async throws {
        let site = Site()
        try await withTestModel(transport: site) { model in
            await model.refreshAll()
            await ConversationLoader().load(using: model)
            site.change { $0.newest = 7; $0.delays[Site.list] = .milliseconds(500) }
            await model.refreshUnreadThreadCount()
            try #require(model.unreadThreadCount == 1)
            model.navigation.show(.messages)
            model.navigation.selectThread(1)
            let lists = site.reads(Site.list)
            let page = Hosted(messages(model), width: 1_100)
            defer { page.close() }
            try await page.wait("the conversation") { page.element("Message 7") != nil }
            #expect(site.reads(Site.list) == lists + 1)
            try await page.wait("the count was not asked for again") { model.unreadThreadCount == 0 }
            try await settle(page)
            #expect(page.button("Seminar group 3") != nil)
            #expect(page.button("Unread. Seminar group 3") == nil)
            #expect(site.reads(Site.messages) == 1)
        }
    }

    /// One Refresh reads the conversation once. Reading it again before the list has caught up does not leave the
    /// count as it was before.
    @Test(arguments: [false, true])
    func theUnreadCountFollowsARefreshOfTheOpenConversation(pressesRow: Bool) async throws {
        let site = Site()
        try await withTestModel(transport: site) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            model.navigation.selectThread(1)
            let probe = RefreshProbe<AnyView>.Box()
            let page = Hosted(RefreshProbe(box: probe) { AnyView(messages(model)) }, width: 1_100)
            defer { page.close() }
            try await page.wait("the conversation") { page.element("Message 5") != nil && page.button("Seminar group 3") != nil }
            try await settle(page)
            let reads = site.reads(Site.messages)
            site.change {
                $0.newest = 7
                $0.delays = [Site.messages: .milliseconds(100), Site.count: .milliseconds(300), Site.list: .milliseconds(400)]
            }
            await (try #require(probe.action, "the page gives no Refresh")).actions()
            #expect(model.unreadThreadCount == 1)
            let lists = site.reads(Site.list)
            try await page.wait("the list was not read after the conversation") { site.reads(Site.list) > lists }
            if pressesRow { #expect(page.button("Seminar group 3")?.accessibilityPerformPress?() == true) }
            try await page.wait("the count still has the message that was read") { model.unreadThreadCount == 0 }
            try await settle(page)
            #expect(site.reads(Site.messages) == reads + (pressesRow ? 2 : 1))
            #expect(page.button("Unread. Seminar group 3") == nil)
        }
    }

    /// The banner over the window says the session has ended. Without a list, nothing is known of the conversation.
    @Test func aConversationIsNotCalledUnavailableWhenTheSessionEndedBeforeTheListWasRead() async throws {
        let login = ReadResponse(status: 200, contentType: "text/html", body: Data("<html><form></form></html>".utf8))
        let transport = specTransport { $0.routeTemplate == Site.list ? login : nil }
        try await withTestModel(transport: transport) { model in
            model.navigation.show(.messages)
            model.navigation.selectThread(77)
            let page = Hosted(messages(model), width: 600)
            defer { page.close() }
            try await page.wait("the session did not end") { model.sessionNotice != nil }
            try await settle(page)
            #expect(page.element("unavailable") == nil)
        }
    }

    /// The row the reader was at stays under the button, whichever kind of row it is.
    @Test(arguments: [nil, 31]) func earlierMessagesKeepTheReadingPosition(notice: Int?) async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "instantmessages/messagethreads/{id}/messages/v3" else { return nil }
            return request.query.contains { $0.name == "fromId" }
                ? Self.messages(Array(1...30)) : Self.messages(Array(31...60), hasMore: true, noticeAt: notice)
        }
        try await withTestModel(transport: transport) { model in
            let thread = MessageFixture.thread(1, name: "Seminar group 3", with: ["Maja Holm", "Jonas Lind"])
            let page = Hosted(NewConversationView(drafts: model.drafts, thread: thread, me: 1, back: nil, onChange: { _ in })
                .environment(model).environment(model.navigation), width: 900, height: 500)
            defer { page.close() }
            try await page.wait("the newest page") { page.element("Message 60") != nil && page.button("Load earlier messages") != nil }
            let scroll = try #require(page.scrollViews.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
            try await page.scroll(scroll, by: -.infinity)
            #expect(page.button("Load earlier messages")?.accessibilityPerformPress?() == true)
            try await page.wait("the earlier page") { page.element("Message 30") != nil && page.button("Load earlier messages") == nil }
            let view = page.window.convertToScreen(page.host.convert(page.host.bounds, to: nil))
            try await page.wait("Message 31 is not where it was read, in \(view)", tries: 50) {
                guard let frame = page.element("Message 31")?.accessibilityFrame?() else { return false }
                return frame.midY < view.maxY && frame.midY > view.midY
            }
        }
    }

    /// Return at half screen gives the reply field the keyboard. Once the list is beside the conversation again,
    /// going through it leaves the keyboard there.
    @Test func onlyTheConversationOpenedByReturnTakesTheKeyboard() async throws {
        let rows = [Self.conversation(1, "Seminar group 3", last: 4, lastRead: 4), Self.conversation(2, "Lab partners", last: 5, lastRead: 5)]
        try await withTestModel(transport: transport(threads: rows)) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            let page = Hosted(messages(model), width: 600)
            defer { page.close() }
            try await page.wait("the list") { page.button("Lab partners") != nil }
            @MainActor func key(_ characters: String, _ code: UInt16) throws -> NSEvent {
                try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: page.window.windowNumber,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            }
            for _ in 0..<12 where model.navigation.selectedThread == nil {
                page.element("Conversations")?.setAccessibilityFocused?(true)
                try await Task.sleep(for: .milliseconds(30))
                _ = page.window.firstResponder?.tryToPerform(#selector(NSResponder.moveDown(_:)), with: nil)
                try await Task.sleep(for: .milliseconds(30))
                page.window.sendEvent(try key("\r", 36))
                try await Task.sleep(for: .milliseconds(30))
            }
            // The list marks its first row as it gets the keyboard, so Down may already stand on the second.
            let opened = try #require(model.navigation.selectedThread, "Return opened no conversation")
            try await page.wait("the reply field") { page.window.firstResponder is NSTextView }
            page.window.setContentSize(CGSize(width: 1_100, height: 700))
            try await page.wait("two columns") { page.button("Lab partners") != nil }
            for _ in 0..<10 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
            page.window.makeFirstResponder(nil)
            model.navigation.selectThread(opened == 1 ? 2 : 1)
            for _ in 0..<20 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
            #expect(!(page.window.firstResponder is NSTextView), "the next conversation took the keyboard from the list")
        }
    }

    // MARK: Beside a document

    /// Beside a document at half screen the page gets about 230 points. Send stays whole, with and without a draft and
    /// files, and a message reads as lines of text, not as a column of single words.
    @Test(arguments: [false, true]) func aConversationFitsBesideADocumentAtHalfScreen(hasDraft: Bool) async throws {
        let width = ReaderSweepLayout(windowWidth: 658, sidebarWidth: 53, progress: 0).detailWidth.rounded()
        let text = "Has anybody an example of the difference between the two models?"
        let items = [(3, 1001), (2, 2)].map { id, sender in
            #"{"MessageId": \#(id), "Created": "2026-12-03T09:00:00Z", "CreatedBy": \#(sender), "CreatedByName": "Maja Holm", "Text": "\#(text)"}"#
        }.joined(separator: ",")
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "instantmessages/messagethreads/v4":
                .json(#"{"Threads": \#(FixtureResponses.page(Self.groupThread, count: 1)), "HasMore": false}"#)
            case "instantmessages/messagethreads/{id}/messages/v3":
                .json(#"{"HasMore": false, "Messages": \#(FixtureResponses.page(items, count: 2))}"#)
            default: nil
            }
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            model.navigation.selectThread(1)
            if hasDraft {
                model.drafts.setRedesignedReplyDraft("Can somebody send me the example text where the two are compared?", threadId: 1)
                model.drafts.replyCompose(for: 1).attachments = AttachmentDraft(files: ["Example one.pdf", "Example two.pdf"].map {
                    PickedFile(name: $0, contentType: "application/pdf", data: Data("x".utf8))
                })
            }
            let page = Hosted(messages(model).frame(width: width, height: 700).clipped(), width: width)
            defer { page.close() }
            try await page.wait("the messages") { page.element(text) != nil && (!hasDraft || page.element("Discard draft") != nil) }
            for _ in 0..<10 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
            let edge = page.window.convertToScreen(page.host.convert(page.host.bounds, to: nil))
            for name in ["Send", "Attach files", "Everyone in the conversation"] + (hasDraft ? ["Discard draft"] : []) {
                let frame = try #require(page.button(name)?.accessibilityFrame?())
                #expect(frame.minX >= edge.minX && frame.maxX <= edge.maxX, "\(name) is cut off: \(frame) in \(edge)")
            }
            for sender in ["Maja Holm", "You"] {
                let bubble = try #require(AccessibilityTree.first(in: page.host) {
                    AccessibilityTree.label(of: $0).map { $0.hasPrefix(sender) && $0.contains(text) } == true
                }?.accessibilityFrame?())
                // Some twenty letters to a line make four lines of it.
                #expect(bubble.height < 130, "64 letters are \(bubble.height) points tall")
            }
        }
    }

    @Test func aNewMessageFitsBesideADocumentAtHalfScreen() async throws {
        let width = ReaderSweepLayout(windowWidth: 658, sidebarWidth: 53, progress: 0).detailWidth.rounded()
        try await withTestModel(transport: transport(threads: [Self.thread])) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            model.drafts.newMessage.text = "Can somebody send me the example text where the two are compared?"
            model.navigation.writeNewMessage()
            let page = Hosted(messages(model).frame(width: width, height: 700).clipped(), width: width)
            defer { page.close() }
            try await page.wait("the new message") { page.button("Discard draft") != nil }
            let edge = page.window.convertToScreen(page.host.convert(page.host.bounds, to: nil))
            for name in ["Send", "Attach files", "Discard draft", "Close new message", "Back to conversations"] {
                let frame = try #require(page.button(name)?.accessibilityFrame?())
                #expect(frame.minX >= edge.minX && frame.maxX <= edge.maxX, "\(name) is cut off: \(frame) in \(edge)")
            }
        }
    }

    private nonisolated static let groupThread = #"""
    {"InstantMessageThreadId": 1, "Name": "Study group", "SortIndex": 900, "LastReadInstantMessageId": 3,
     "Participants": [{"PersonId": 1001, "FullName": "Alex Example"}, {"PersonId": 2, "FullName": "Maja Holm"}, {"PersonId": 3, "FullName": "Jonas Lind"}],
     "LastMessage": {"MessageId": 3, "Created": "2026-12-03T09:00:00Z", "CreatedBy": 1001, "Text": "Example"}}
    """#

    /// ⌘N puts the cursor in To, not in the list's Search, whether or not a conversation or a field had the keyboard.
    @Test(arguments: [nil, 1], [false, true])
    func aNewMessageStartsInTo(thread: Int?, fieldHadKeyboard: Bool) async throws {
        try await withTestModel(transport: transport(threads: [Self.thread])) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            if let thread { model.navigation.selectThread(thread) }
            let page = Hosted(messages(model), width: 1_100)
            defer { page.close() }
            try await page.wait("the list") { page.element("Search messages") != nil && (thread == nil || page.element("Message to") != nil || page.element("Message ") != nil) }
            for _ in 0..<20 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
            if !fieldHadKeyboard { page.window.makeFirstResponder(nil) } else { page.window.selectNextKeyView(nil) }
            model.navigation.writeNewMessage()
            try await page.wait("the new message") { page.element("Close new message") != nil }
            for _ in 0..<30 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
            let editor = try #require(page.window.firstResponder as? NSTextView, "no field has the keyboard")
            // The list with its Search is at most 336 points wide.
            #expect(editor.convert(editor.bounds, to: nil).minX > 340, "Search has the cursor")
        }
    }

    /// In one column the new message takes the list's place, and its To the keyboard.
    @Test(arguments: [nil, 1]) func aNewMessageStartsInToInANarrowWindow(thread: Int?) async throws {
        try await withTestModel(transport: transport(threads: [Self.thread])) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            if let thread { model.navigation.selectThread(thread) }
            let page = Hosted(messages(model), width: 600)
            defer { page.close() }
            for _ in 0..<30 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
            page.window.makeFirstResponder(nil)
            model.navigation.writeNewMessage()
            try await page.wait("the new message") { page.element("Close new message") != nil }
            for _ in 0..<30 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
            let editor = try #require(page.window.firstResponder as? NSTextView, "no field has the keyboard")
            // To stands at the top, the message at the foot.
            #expect(editor.convert(editor.bounds, to: nil).midY > 500, "the cursor is in the message")
        }
    }

    /// ⌘N with the new message already open: the cursor is back in To, and what was written stays.
    @Test func askingForANewMessageAgainPutsTheCursorInTo() async throws {
        try await withTestModel(transport: transport(threads: [Self.thread])) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            model.drafts.newMessage.text = "See you there"
            model.navigation.writeNewMessage()
            let page = Hosted(messages(model), width: 1_100)
            defer { page.close() }
            try await page.wait("the cursor in To") { page.window.firstResponder is NSTextView }
            for _ in 0..<2 {
                page.window.makeFirstResponder(nil)
                for _ in 0..<10 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
                try #require(!(page.window.firstResponder is NSTextView))
                model.navigation.writeNewMessage()
                try await page.wait("the cursor back in To", tries: 50) { page.window.firstResponder is NSTextView }
                #expect((page.window.firstResponder as? NSTextView)?.string == "", "the cursor is in the message")
            }
            #expect(model.drafts.newMessage.text == "See you there")
        }
    }

    /// Messages left open over midnight: what came today is then yesterday's, in the list, the conversation and for
    /// VoiceOver, each on the view's own clock.
    @Test func midnightTurnsTodayIntoYesterday() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Pacific/Auckland"))
        let locale = Locale(identifier: "en_GB")
        // Message 4 is from 09:00 UTC on 3 December: 22:00 in Auckland.
        let now = OSAllocatedUnfairLock(initialState: try Date("2026-12-03T10:30:00Z", strategy: .iso8601))
        let row = Self.conversation(1, "Seminar group 3", last: 4, lastRead: 4)
        try await withTestModel(transport: transport(threads: [row])) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            model.navigation.selectThread(1)
            let page = Hosted(NewMessagesView(clock: { now.withLock { $0 } }).environment(model).environment(model.navigation)
                .environment(\.calendar, calendar).environment(\.locale, locale), width: 1_100)
            defer { page.close() }
            try await page.wait("the conversation") { page.element("Unknown sender, ") != nil }
            @MainActor func label(_ start: String) -> String { page.element(start).flatMap { AccessibilityTree.label(of: $0) } ?? "" }
            #expect(label("Unknown sender, ").contains("Today 22:00"), "\(label("Unknown sender, "))")
            #expect(page.element("Today 22:00") != nil)
            let help = AccessibilityTree.elements(in: page.host).compactMap { $0.accessibilityHelp?() }
            #expect(help.contains { $0.contains("3 December 2026") && $0.contains("22:00") }, "\(help)")
            #expect(label("Seminar group 3. ").hasSuffix("22:00"), "\(label("Seminar group 3. "))")

            now.withLock { $0 = $0.addingTimeInterval(3600) }
            NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
            for _ in 0..<100 where page.element("Today 22:00") != nil {
                page.host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(page.element("Today 22:00") == nil)
            #expect(label("Unknown sender, ").contains("Yesterday 22:00"), "\(label("Unknown sender, "))")
            #expect(label("Seminar group 3. ").hasSuffix("Yesterday"), "\(label("Seminar group 3. "))")
        }
    }

    enum DraftPart: CaseIterable { case person, lostFile }

    /// The unsent new message says what it holds, and the arrow keys reach its row as any other.
    @Test(arguments: DraftPart.allCases, [600.0, 1_100])
    func theDraftRowSaysWhatItHoldsAndTakesTheArrowKeys(part: DraftPart, width: Double) async throws {
        let rows = [Self.conversation(1, "Seminar group 3", last: 4, lastRead: 4), Self.conversation(2, "Lab partners", last: 5, lastRead: 5)]
        try await withTestModel(transport: transport(threads: rows)) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            switch part {
            case .person: model.drafts.newMessage.add(Recipient(recipientId: 3, label: "Ida Berg"))
            case .lostFile:
                // As after a relaunch: only the names of its files are left.
                let account = try #require(model.account)
                await model.startIsolatedSession(person: Person(personId: account.person.personId + 1))
                try FileManager.default.createDirectory(at: account.folder, withIntermediateDirectories: true)
                try JSONEncoder().encode(NewMessageDraft.Saved(recipients: [], text: "", files: ["Figures.pdf"]))
                    .write(to: account.folder.appending(path: "new-message.json"))
                await model.startIsolatedSession(person: account.person)
                model.navigation.show(.messages)
            }
            let page = Hosted(messages(model), width: width)
            defer { page.close() }
            try await page.wait("the list") { page.button("Lab partners") != nil }
            let label = AccessibilityTree.label(of: try #require(page.button("Draft"))) ?? ""
            let said = label.components(separatedBy: "Draft:").last?.trimmingCharacters(in: .whitespaces) ?? ""
            #expect(!said.isEmpty, "\(label)")
            if part == .lostFile { #expect(said.contains("Figures.pdf"), "\(label)") }

            @MainActor func press(_ selector: Selector) async throws {
                _ = page.window.firstResponder?.tryToPerform(selector, with: nil)
                for _ in 0..<3 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
            }
            if width > 700 { model.navigation.selectThread(1) }
            for _ in 0..<12 where !model.navigation.isWritingNewMessage {
                page.element("Conversations")?.setAccessibilityFocused?(true)
                try await Task.sleep(for: .milliseconds(30))
                try await press(#selector(NSResponder.moveUp(_:)))
                if width < 700, page.button("Draft")?.isAccessibilitySelected?() == true {
                    page.window.sendEvent(try #require(NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: page.window.windowNumber,
                        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)))
                    try await Task.sleep(for: .milliseconds(30))
                }
            }
            #expect(model.navigation.isWritingNewMessage, "the arrow keys pass the draft by")
        }
    }

    /// "Unavailable" is said only once a read of the list has come back without the conversation.
    @Test func aConversationIsNotCalledUnavailableBeforeTheListIsRead() async throws {
        let isOnline = OSAllocatedUnfairLock(initialState: false)
        let answers = specTransport { request in
            guard request.routeTemplate == "instantmessages/messagethreads/v4" else { return nil }
            return isOnline.withLock { $0 } ? .json(#"{"Threads": \#(FixtureResponses.page("", count: 0)), "HasMore": false}"#)
                : .json("{}", status: 500)
        }
        let transport = GatedTransport(route: "instantmessages/messagethreads/v4", fallback: answers)
        try await withTestModel(transport: transport) { model in
            model.navigation.show(.messages)
            model.navigation.selectThread(77)
            transport.arm()
            let page = Hosted(messages(model), width: 600)
            defer { page.close() }
            await transport.gate.waitUntilStarted()
            page.host.layoutSubtreeIfNeeded()
            #expect(page.element("unavailable") == nil, "it is said while the list is being read")
            transport.gate.resume()
            try await page.wait("a failed read offers no Retry") { page.button("Retry") != nil }
            #expect(page.element("unavailable") == nil, "it is said after a read that failed")
            isOnline.withLock { $0 = true }
            #expect(page.button("Retry")?.accessibilityPerformPress?() == true)
            try await page.wait("a list without it") { page.element("This conversation is unavailable") != nil }
        }
    }
}
