import AppKit
import LaerCore
import LaerFixtures
import os
import SwiftUI
import Testing
@testable import Laer

/// A conversation of hundreds of messages: what is drawn for each thing the person does in it, and where it is
/// scrolled to. Made-up messages of uneven length, example host.
@Suite(.serialized)
@MainActor
struct NewMessagesLongConversationTests {
    /// One conversation on the site, with messages 1 to `newest`. A send adds the next one, by the person, a delete
    /// takes one away, and any other write is refused.
    private final class Site: WriteTransport, Sendable {
        private struct State { var newest: Int; var sent: Set<Int> = []; var deleted: Set<Int> = []; var writes: [String] = []; var pages = 0; var held = false }
        private let state: OSAllocatedUnfairLock<State>
        private let firstPage: Int
        /// In every text, so none has been read by an earlier test.
        private let mark = UUID().uuidString

        /// The newest page brings `firstPage` messages and each earlier one 30.
        init(messages: Int, firstPage: Int) {
            state = OSAllocatedUnfairLock(initialState: State(newest: messages))
            self.firstPage = firstPage
        }

        func send(_ request: ReadRequest) async throws -> ReadResponse {
            guard request.routeTemplate == "instantmessages/messagethreads/{id}/messages/v3" else {
                return try await FixtureTransport().send(request)
            }
            let from = request.query.first { $0.name == "fromId" }?.value.flatMap { Int($0) }
            state.withLock { $0.pages += 1 }
            while state.withLock({ $0.held }) { try await Task.sleep(for: .milliseconds(1)) }
            let now = state.withLock { $0 }
            let last = from.map { $0 - 1 } ?? now.newest
            let first = max(1, last - (from == nil ? firstPage : 30) + 1)
            let items = (first...last).reversed().map { id in
                let date = Date(timeIntervalSince1970: 1_796_000_000 + Double(id) * 700).formatted(.iso8601)
                let text = "Message \(id). \(mark)" + String(repeating: " A few more words about the example.", count: id * 7 % 11)
                return #"{"MessageId": \#(id), "Created": "\#(date)", "CreatedBy": \#(now.sent.contains(id) || id % 5 == 0 ? 1 : 2 + id / 3 % 2), "CreatedByName": "Maja Holm", "IsDeleted": \#(now.deleted.contains(id)), "Text": "\#(text)"}"#
            }
            return .json(#"{"HasMore": \#(first > 1), "Messages": \#(FixtureResponses.page(items.joined(separator: ","), count: items.count))}"#)
        }

        /// The pages of messages asked for.
        var pages: Int { state.withLock { $0.pages } }
        /// Keeps back the pages asked for, until told otherwise.
        func holdPages(_ held: Bool) { state.withLock { $0.held = held } }
        /// Each write that went out, as its method and address.
        var writes: [String] { state.withLock { $0.writes } }

        func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
            state.withLock { $0.writes.append("\(request.method.rawValue) \(request.path)") }
            switch request.routeTemplate {
            case "instantmessages/v2":
                state.withLock { $0.newest += 1; $0.sent.insert($0.newest) }
                return .json(#"{"InstantMessageThreadId": 1}"#)
            case "instantmessages/{id}/v1" where request.method == .delete:
                let id = try #require(request.path.split(separator: "/").dropLast().last.flatMap { Int($0) })
                state.withLock { _ = $0.deleted.insert(id) }
                return .json(#"{"MessageId": \#(id), "IsDeleted": true}"#)
            default:
                return .json("{}", status: 403)
            }
        }
    }

    @MainActor private final class Counter {
        var made = 0, drawn = 0
        /// The different messages drawn.
        var ids: Set<Int64> = []
        init() {
            NewMessageBubble.worked = { [weak self] work in
                switch work {
                case .made: self?.made += 1
                case .drawn(let id):
                    self?.drawn += 1
                    self?.ids.insert(id)
                }
            }
        }
        func reset() { (made, drawn, ids) = (0, 0, []) }
    }

    private func conversation(_ model: AppModel) -> NewMessagesLayoutTests.Hosted {
        let thread = MessageFixture.thread(1, name: "Seminar group 3", with: ["Maja Holm", "Jonas Lind"])
        return NewMessagesLayoutTests.Hosted(NewConversationView(thread: thread, me: 1, back: nil, onChange: { _ in })
            .environment(model).environment(model.navigation), width: 900, height: 700)
    }

    private func transcript(_ page: NewMessagesLayoutTests.Hosted) throws -> NSScrollView {
        try #require(page.scrollViews.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
    }

    /// Where a message is, in points down from the top of the page. Nil when it is not built.
    private func frame(of id: Int, in page: NewMessagesLayoutTests.Hosted) -> CGRect? {
        guard let frame = page.element("Message \(id).")?.accessibilityFrame?() else { return nil }
        return fromTop(frame, in: page)
    }

    private func fromTop(_ frame: CGRect, in page: NewMessagesLayoutTests.Hosted) -> CGRect {
        let view = page.window.convertToScreen(page.host.convert(page.host.bounds, to: nil))
        return CGRect(x: frame.minX - view.minX, y: view.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    private func replyTop(_ page: NewMessagesLayoutTests.Hosted) -> CGFloat? {
        (page.element("Message Seminar group 3")?.accessibilityFrame?()).map { fromTop($0, in: page).minY }
    }

    /// The message is whole, under the header and just above the reply field.
    private func isAtTheEnd(_ id: Int, _ page: NewMessagesLayoutTests.Hosted) -> Bool {
        guard let message = frame(of: id, in: page), let top = replyTop(page) else { return false }
        return message.maxY <= top + 1 && message.maxY > top - 60
    }

    private func waitForTheEnd(_ id: Int, _ page: NewMessagesLayoutTests.Hosted, _ what: String) async throws {
        try await page.wait("\(what): message \(id) is at \(String(describing: frame(of: id, in: page)))") { isAtTheEnd(id, page) }
    }

    /// Makes the reply field taller and waits until it is, which also changes the transcript's height.
    private func typeLongReply(_ model: AppModel, _ page: NewMessagesLayoutTests.Hosted) async throws {
        let before = try #require(replyTop(page))
        model.navigation.setRedesignedReplyDraft("One\nTwo\nThree\nFour", threadId: 1)
        try await page.wait("the taller reply field") { (replyTop(page) ?? before) < before - 30 }
    }

    /// Scrolls with wheel events, as far as `distance` or the top. Moving the clip view itself goes past SwiftUI,
    /// which may then put it back.
    private func scroll(_ page: NewMessagesLayoutTests.Hosted, by distance: CGFloat) async throws {
        try await page.scroll(try transcript(page), by: distance)
    }

    private func opened(_ model: AppModel, newest: Int) async throws -> NewMessagesLayoutTests.Hosted {
        let page = conversation(model)
        try await waitForTheEnd(newest, page, "the conversation did not open at its newest message")
        return page
    }

    /// The scroll bars this Mac would have with a trackpad (overlay) or a mouse (legacy), until the closure returned is
    /// called. SwiftUI gives a legacy bar its room after the first layout, so the style must be there before the page is.
    private func preferScrollBars(_ style: NSScroller.Style) throws -> () -> Void {
        let method = try #require(class_getClassMethod(NSScroller.self, #selector(getter: NSScroller.preferredScrollerStyle)))
        let answer: @convention(block) (AnyObject) -> Int = { _ in style.rawValue }
        let block = imp_implementationWithBlock(answer), original = method_setImplementation(method, block)
        return {
            method_setImplementation(method, original)
            imp_removeBlock(block)
        }
    }

    /// Built are the newest messages and those near the screen, not all 510, and a key in the reply makes none again.
    /// Beside a scroll bar that always shows, opening built 386.
    @Test(arguments: [30, 510], [NSScroller.Style.overlay, .legacy])
    func typingMakesNoMessageAgain(size: Int, scrollBar: NSScroller.Style) async throws {
        let restore = try preferScrollBars(scrollBar)
        defer { restore() }
        try await withTestModel(transport: Site(messages: size, firstPage: size)) { model in
            let counter = Counter()
            defer { NewMessageBubble.worked = nil }
            let page = try await opened(model, newest: size)
            defer { page.close() }
            #expect(try transcript(page).scrollerStyle == scrollBar)
            // On macOS 14 all are built.
            if #available(macOS 15, *) {
                #expect(counter.ids.count <= NewMessagesTranscript.builtAtOnce + 40, "opening built \(counter.ids.count) messages")
            }
            counter.reset()
            for text in ["O", "On", "On my way"] {
                model.navigation.setRedesignedReplyDraft(text, threadId: 1)
                try await page.wait("the reply field does not say \(text)") { AccessibilityTree.texts(in: page.host).contains(text) }
            }
            try await page.wait("Discard draft") { page.element("Discard draft") != nil }
            #expect(counter.made == 0, "typing made \(counter.made) messages again")
            #expect(counter.drawn == 0, "typing drew \(counter.drawn) messages")
        }
    }

    /// Also from far up in the conversation, where the newest messages are out of sight.
    @Test(arguments: [30, 510], [true, false]) func sendingGoesToTheEnd(size: Int, clicked: Bool) async throws {
        let site = Site(messages: size, firstPage: size)
        try await withTestModel(transport: site) { model in
            let page = try await opened(model, newest: size)
            defer { page.close() }
            try await scroll(page, by: -1_500)
            try #require(!isAtTheEnd(size, page), "the test did not scroll away from the end")
            model.navigation.setRedesignedReplyDraft("On my way", threadId: 1)
            try await page.wait("Send") { page.button("Send to") != nil }
            if clicked { try click(in: page) }
            #expect(page.button("Send to")?.accessibilityPerformPress?() == true)
            try await waitForTheEnd(size + 1, page, "the sent message is not above the reply field")
            #expect(site.writes == ["POST /restapi/personal/instantmessages/v2"])
        }
    }

    /// From the end, where a click moves the message in: it stays above the reply field while it grows into its place.
    @Test(arguments: [3, 30]) func aMessageSentWithAClickEndsAboveTheReply(size: Int) async throws {
        let site = Site(messages: size, firstPage: size)
        try await withTestModel(transport: site) { model in
            let page = size > 3 ? try await opened(model, newest: size) : conversation(model)
            defer { page.close() }
            model.navigation.setRedesignedReplyDraft("On my way", threadId: 1)
            try await page.wait("Send") { page.button("Send to") != nil && frame(of: size, in: page) != nil }
            try click(in: page)
            #expect(page.button("Send to")?.accessibilityPerformPress?() == true)
            try await waitForTheEnd(size + 1, page, "the sent message is not above the reply field")
            // And it is still there when all motion is over.
            for _ in 0..<30 { page.host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
            #expect(isAtTheEnd(size + 1, page), "the sent message left its place")
        }
    }

    /// Makes a click the app's current event: only a click moves the message in.
    private func click(in page: NewMessagesLayoutTests.Hosted) throws {
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: page.window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        NSApp.postEvent(event, atStart: true)
        _ = try #require(NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true))
        try #require(NewHomeInput.isPointer)
    }

    /// The sent message arrives within the tenth of a second before the person's last scroll counts as ended. After a
    /// click on Send, SwiftUI then stopped one message short of the end.
    @Test(arguments: [true, false]) func aMessageSentGoesToTheEndRightAfterAScroll(clicked: Bool) async throws {
        let site = Site(messages: 30, firstPage: 30)
        try await withTestModel(transport: site) { model in
            let page = try await opened(model, newest: 30)
            defer { page.close() }
            model.navigation.setRedesignedReplyDraft("On my way", threadId: 1)
            try await page.wait("Send") { page.button("Send to") != nil }
            site.holdPages(true)
            let pages = site.pages
            if clicked { try click(in: page) }
            #expect(page.button("Send to")?.accessibilityPerformPress?() == true)
            try await page.wait("the sent message is not asked for") { site.pages == pages + 1 }
            try await scroll(page, by: -1_500)
            try #require(!isAtTheEnd(30, page), "the test did not scroll away from the end")
            site.holdPages(false)
            try await waitForTheEnd(31, page, "the sent message is not above the reply field")
        }
    }

    /// The way to the end waits for the person's own scroll to end, and is then taken once.
    @Test func theWayToTheEndWaitsForThePersonsScroll() {
        let fit = NewMessagesTranscriptFit()
        _ = fit.contentChanged(to: .init(height: 1_000, room: 500, beyond: 0))
        fit.personScrolls()
        _ = fit.contentChanged(to: .init(height: 1_000, room: 500, beyond: 300))
        #expect(fit.goesToEnd(with: nil) == nil)
        #expect(fit.contentChanged(to: .init(height: 1_100, room: 500, beyond: 400)) == nil)
        #expect(fit.scrollEnded() == .end)
        #expect(fit.scrollEnded() == nil)
        // Without a new message, they stay where they scrolled to.
        fit.personScrolls()
        fit.glides()
        _ = fit.contentChanged(to: .init(height: 1_100, room: 500, beyond: 450))
        #expect(fit.scrollEnded() == nil)
    }

    /// However small its steps, a scroll up without a new message is left where it stops, and still is when a row
    /// changes height. The next message is gone to.
    @Test func aSlowScrollUpIsLeftWhereItStops() {
        let fit = NewMessagesTranscriptFit()
        _ = fit.contentChanged(to: .init(height: 1_000, room: 500, beyond: 0))
        fit.personScrolls()
        for up in 1...40 { #expect(fit.contentChanged(to: .init(height: 1_000, room: 500, beyond: CGFloat(up))) == nil) }
        #expect(fit.scrollEnded() == nil)
        #expect(fit.contentChanged(to: .init(height: 1_030, room: 500, beyond: 70)) == nil)
        #expect(fit.goesToEnd(with: nil) == .end)
    }

    /// Touching the list at the end is no scroll away from it, also when the end of that touch is never reported.
    @Test func theEndIsFollowedDuringATouch() {
        let fit = NewMessagesTranscriptFit()
        _ = fit.contentChanged(to: .init(height: 1_000, room: 500, beyond: 0))
        fit.personScrolls()
        let follows = fit.contentChanged(to: .init(height: 1_050, room: 500, beyond: 50))
        if #available(macOS 15, *) { #expect(follows == .end) }
    }

    /// A message comes while the person's scroll is under way, and the list then moves further up. Gliding on from
    /// before it is no decision to leave; a new touch, or turning the wheel further, is.
    @Test(arguments: ["glides on", "touched again", "wheel turned on", "wheel turned slowly", "wheel turned as it came"])
    func aGlideDoesNotLeaveTheNewMessage(then hand: String) {
        let fit = NewMessagesTranscriptFit()
        _ = fit.contentChanged(to: .init(height: 1_000, room: 500, beyond: 0))
        fit.personScrolls()
        _ = fit.contentChanged(to: .init(height: 1_000, room: 500, beyond: 300))
        if !hand.hasPrefix("wheel") { fit.glides() }
        // From someone else or their own: only the motion differs.
        #expect(fit.goesToEnd(with: nil) == nil)
        // The message makes it 100 taller.
        var beyond: CGFloat = hand == "wheel turned as it came" ? 440 : 400
        #expect(fit.contentChanged(to: .init(height: 1_100, room: 500, beyond: beyond)) == nil)
        if hand == "touched again" { fit.personScrolls() }
        if hand != "wheel turned as it came" {
            let step: CGFloat = hand == "wheel turned slowly" ? 1 : 20
            for _ in 0..<Int(40 / step) {
                beyond += step
                #expect(fit.contentChanged(to: .init(height: 1_100, room: 500, beyond: beyond)) == nil)
            }
        }
        #expect(fit.scrollEnded() == (hand == "glides on" ? .end : nil))
        // The next message is gone to at once.
        #expect(fit.goesToEnd(with: nil) == .end)
    }

    /// Fingers resting on the trackpad as the message comes, and then moving down, are one hold: they still go to it.
    @Test func fingersRestingAsAMessageComesDoNotLeaveIt() {
        let fit = NewMessagesTranscriptFit()
        _ = fit.contentChanged(to: .init(height: 1_000, room: 500, beyond: 0))
        fit.personScrolls()
        _ = fit.contentChanged(to: .init(height: 1_000, room: 500, beyond: 300))
        #expect(fit.goesToEnd(with: nil) == nil)
        _ = fit.contentChanged(to: .init(height: 1_100, room: 500, beyond: 400))
        fit.personScrolls()
        _ = fit.contentChanged(to: .init(height: 1_100, room: 500, beyond: 390))
        #expect(fit.scrollEnded() == .end)
    }

    /// The message that was first stays where the person was reading, page after page, also when something else then
    /// changes height.
    @Test(arguments: [(30, .overlay), (450, .overlay), (450, .legacy)] as [(Int, NSScroller.Style)])
    func earlierMessagesLoadAboveTheOneBeingRead(size: Int, scrollBar: NSScroller.Style) async throws {
        let restore = try preferScrollBars(scrollBar)
        defer { restore() }
        let site = Site(messages: size + 60, firstPage: size)
        try await withTestModel(transport: site) { model in
            let counter = Counter()
            defer { NewMessageBubble.worked = nil }
            let page = try await opened(model, newest: size + 60)
            defer { page.close() }
            for first in [61, 31] {
                try await scroll(page, by: -.infinity)
                try await page.wait("the first message") { frame(of: first, in: page) != nil }
                // The rows passed on the way up are still being built, and belong to the scroll.
                var drawn = -1, quiet = 0
                try await page.wait("the scroll to the top did not come to rest") {
                    quiet = counter.drawn == drawn ? quiet + 1 : 0
                    drawn = counter.drawn
                    return quiet == 5
                }
                counter.reset()
                let pages = site.pages
                #expect(page.button("Load earlier messages")?.accessibilityPerformPress?() == true)
                try await page.wait("message \(first) did not stay under the header") {
                    site.pages == pages + 1 && page.element("Loading earlier messages") == nil
                        && frame(of: first, in: page).map { $0.minY > 40 && $0.minY < 140 } == true
                }
                if #available(macOS 15, *) {
                    #expect(counter.ids.count <= NewMessagesTranscript.builtAtOnce + 40, "\(counter.ids.count) messages were built")
                }
                try await scroll(page, by: -200)
                try await page.wait("message \(first - 1) is not above it") { frame(of: first - 1, in: page).map { $0.minY > 0 } == true }
            }
            let before = try #require(frame(of: 31, in: page)).minY
            try await typeLongReply(model, page)
            let after = try #require(frame(of: 31, in: page), "message 31 is gone").minY
            #expect(abs(after - before) <= 1, "message 31 went from \(before) to \(after) when the reply field grew")
        }
    }

    /// Earlier rows are measured as they come into view. What is on screen moves with the scroll and by nothing else,
    /// from the rows built at once into the others.
    @Test func scrollingUpNeverJumps() async throws {
        try await withTestModel(transport: Site(messages: 300, firstPage: 300)) { model in
            let page = try await opened(model, newest: 300)
            defer { page.close() }
            try await scroll(page, by: -350)
            var seen = 300, left: CGFloat?
            while seen > 150 {
                // Nothing has moved it since the scroll before this one.
                if let left { #expect(frame(of: seen, in: page).map { abs($0.minY - left) <= 1 } == true, "message \(seen) moved by itself") }
                seen = try #require((1...seen).reversed().first { frame(of: $0, in: page).map { $0.minY < 300 } == true })
                let before = try #require(frame(of: seen, in: page)).minY
                try await scroll(page, by: -350)
                let after = try #require(frame(of: seen, in: page), "message \(seen) is gone").minY
                #expect(abs(after - before - 350) <= 2, "message \(seen) went from \(before) to \(after)")
                left = after
            }
        }
    }

    /// The person is at the end, so a smaller window and then a longer reply leave the newest message in view.
    @Test(arguments: [30, 510]) func theNewestMessageStaysInViewWhenItsRoomShrinks(size: Int) async throws {
        try await withTestModel(transport: Site(messages: size, firstPage: size)) { model in
            let page = try await opened(model, newest: size)
            defer { page.close() }
            page.window.setContentSize(CGSize(width: 900, height: 580))
            try await waitForTheEnd(size, page, "a smaller window hid the newest message")
            try await typeLongReply(model, page)
            try await waitForTheEnd(size, page, "a longer reply hid the newest message")
        }
    }

    /// Scrolling up during the scroll to a sent message, or only stopping it, ends it: a height that changes later
    /// does not take the person back to the end. Left alone it does get there.
    @Test(arguments: ["left alone", "stopped", "scrolled up"]) func theScrollToASentMessageEndsWhenInterrupted(by hand: String) {
        let fit = NewMessagesTranscriptFit()
        _ = fit.contentChanged(to: .init(height: 1_000, room: 500, beyond: 0))
        #expect(fit.goesToEnd(with: .default) == .end)
        _ = fit.contentChanged(to: .init(height: 1_300, room: 500, beyond: 300))
        _ = fit.contentChanged(to: .init(height: 1_300, room: 500, beyond: 200))
        var beyond: CGFloat = 200
        if hand == "stopped" { fit.personScrolls() }
        if hand == "scrolled up" {
            beyond = 260
            _ = fit.contentChanged(to: .init(height: 1_300, room: 500, beyond: beyond))
        }
        let returns = fit.contentChanged(to: .init(height: 1_350, room: 500, beyond: beyond + 50))
        if #available(macOS 15, *) { #expect(returns == (hand == "left alone" ? .end : nil)) }
        #expect((fit.arrival != nil) == (hand == "left alone"))
    }

    /// Picks an item of a message's context menu.
    private func choose(_ item: String, for id: Int, in page: NewMessagesLayoutTests.Hosted) throws {
        let frame = page.window.convertFromScreen(try #require(page.element("Message \(id).")?.accessibilityFrame?()))
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: CGPoint(x: frame.midX, y: frame.midY), modifierFlags: [], timestamp: 0,
            windowNumber: page.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        func menu(in view: NSView) -> NSMenu? {
            if let menu = view.menu(for: event), menu.items.contains(where: { $0.title == item }) { return menu }
            return view.subviews.reversed().lazy.compactMap { menu(in: $0) }.first
        }
        let found = try #require(menu(in: page.host), "message \(id) does not offer \(item)")
        found.performActionForItem(at: found.indexOfItem(withTitle: item))
    }

    /// A row far off screen is let go. The question about deleting it, and why its star failed, are there when the
    /// person comes back, and nothing is deleted without an answer.
    @Test(arguments: ["Delete…", "Star"]) func whatAMessageSaysSurvivesScrollingAway(item: String) async throws {
        let said = item == "Star" ? ItslearningWriter.failureMessage(for: APIError.forbidden) : "Delete for everyone?"
        let site = Site(messages: 300, firstPage: 300)
        try await withTestModel(transport: site) { model in
            let page = try await opened(model, newest: 300)
            defer { page.close() }
            try await scroll(page, by: -.infinity)
            try await page.wait("the first message") { frame(of: 3, in: page) != nil }
            try choose(item, for: 3, in: page)
            try await page.wait("the message does not say it") { page.element(said) != nil }
            try await scroll(page, by: 12_000)
            if #available(macOS 15, *) { try await page.wait("the row was not let go") { page.element("Message 3.") == nil } }
            try await scroll(page, by: -.infinity)
            try await page.wait("it went with the row") { page.element(said) != nil }
            let messages = "/restapi/personal/instantmessages"
            guard item != "Star" else {
                #expect(site.writes == ["PUT \(messages)/togglemessagestar/3/v1"])
                return
            }
            #expect(site.writes.isEmpty, "sent without an answer: \(site.writes)")
            let answer = try #require(AccessibilityTree.first(in: page.host) {
                $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0) == "Delete"
            }, "the question has no Delete button")
            #expect(answer.accessibilityPerformPress?() == true)
            try await page.wait("message 3 is not deleted") { page.element("Message 3.") == nil && page.element(said) == nil }
            #expect(site.writes == ["DELETE \(messages)/3/v1"])
        }
    }
}
