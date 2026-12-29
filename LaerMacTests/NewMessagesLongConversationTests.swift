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
        /// The one message of many lines, and how many sentences it has.
        private let long: (id: Int, sentences: Int)?
        /// In every text, so none has been read by an earlier test.
        private let mark = UUID().uuidString

        /// The newest page brings `firstPage` messages and each earlier one 30.
        init(messages: Int, firstPage: Int, long: (id: Int, sentences: Int)? = nil) {
            state = OSAllocatedUnfairLock(initialState: State(newest: messages))
            self.firstPage = firstPage
            self.long = long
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
                let text = "Message \(id). \(mark)" + String(repeating: " A few more words about the example.", count: id == long?.id ? long?.sentences ?? 0 : id * 7 % 11)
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
        var drawn = 0
        /// The different messages drawn.
        var ids: Set<Int64> = []
        init() {
            NewMessageBubble.worked = { [weak self] id in
                self?.drawn += 1
                self?.ids.insert(id)
            }
        }
        func reset() { (drawn, ids) = (0, []) }
    }

    private func conversation(_ model: AppModel, width: CGFloat = 900) -> NewMessagesLayoutTests.Hosted {
        let thread = MessageFixture.thread(1, name: "Seminar group 3", with: ["Maja Holm", "Jonas Lind"])
        return NewMessagesLayoutTests.Hosted(NewConversationView(drafts: model.drafts, thread: thread, me: 1, back: nil, onChange: { _ in })
            .environment(model).environment(model.navigation), width: width, height: 700)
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
        model.drafts.setRedesignedReplyDraft("One\nTwo\nThree\nFour", threadId: 1)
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

    /// Built are the newest messages and those near the screen, not all 510, and a key in the reply makes none again.
    /// Beside a scroll bar that always shows, opening built 386.
    @Test(arguments: [NSScroller.Style.overlay, .legacy])
    func typingMakesNoMessageAgain(scrollBar: NSScroller.Style) async throws {
        let size = 510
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
                model.drafts.setRedesignedReplyDraft(text, threadId: 1)
                try await page.wait("the reply field does not say \(text)") { AccessibilityTree.texts(in: page.host).contains(text) }
            }
            try await page.wait("Discard draft") { page.element("Discard draft") != nil }
            #expect(counter.drawn == 0, "typing drew \(counter.drawn) messages")
        }
    }

    /// From the end, where a click moves the message in: it stays above the reply field while it grows into its place.
    @Test(arguments: [3, 30]) func aMessageSentWithAClickEndsAboveTheReply(size: Int) async throws {
        let site = Site(messages: size, firstPage: size)
        try await withTestModel(transport: site) { model in
            let page = size > 3 ? try await opened(model, newest: size) : conversation(model)
            defer { page.close() }
            model.drafts.setRedesignedReplyDraft("On my way", threadId: 1)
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
            model.drafts.setRedesignedReplyDraft("On my way", threadId: 1)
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
    @Test(arguments: [(30, .overlay), (450, .legacy)] as [(Int, NSScroller.Style)])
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
                // How many are built near the one being read is SwiftUI's, and more on a busy Mac. Built anew, the
                // conversation makes its newest messages too, far below it.
                if #available(macOS 15, *), size > NewMessagesTranscript.builtAtOnce {
                    let newest = counter.ids.filter { $0 > Int64(size + 60 - NewMessagesTranscript.builtAtOnce) }.count
                    #expect(newest == 0, "\(newest) of the newest messages were built again")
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

    /// The end of the person's scroll cancels the way back to the message they were reading, so it is taken again, once.
    /// Whoever scrolls on through the earlier messages, or takes hold again, stays where they are.
    @Test(arguments: ["rests", "glides", "scrolls on", "touched again", "is there already"])
    func theWayToTheMessageBeingReadOutlivesThePersonsScroll(hand: String) {
        let fit = NewMessagesTranscriptFit()
        _ = fit.contentChanged(to: .init(height: 1_200, room: 500, beyond: 0))
        fit.personScrolls()
        _ = fit.contentChanged(to: .init(height: 1_200, room: 500, beyond: 700))
        if hand == "glides" || hand == "touched again" { fit.glides() }
        fit.goesToRow("31")
        // The earlier messages make it 1000 taller, below where the list stands.
        #expect(fit.contentChanged(to: .init(height: 2_200, room: 500, beyond: 1_700)) == nil)
        if hand == "touched again" { fit.personScrolls() }
        if hand == "scrolls on" { #expect(fit.contentChanged(to: .init(height: 2_200, room: 500, beyond: 1_600)) == nil) }
        if hand == "is there already" { #expect(fit.contentChanged(to: .init(height: 2_200, room: 500, beyond: 700)) == nil) }
        #expect(fit.scrollEnded() == (hand == "rests" || hand == "glides" ? .row("31") : nil))
        #expect(fit.scrollEnded() == nil)
    }

    /// The rows not built yet were guessed too tall, so the scroll to a message stops at the end. However long the
    /// heights then take to be known, that is no decision to go to the end.
    @Test func aScrollStoppedByAGuessGoesOnToItsMessage() async {
        let fit = NewMessagesTranscriptFit()
        _ = fit.contentChanged(to: .init(height: 6_300, room: 600, beyond: 5_700))
        fit.goesToRow("newest")
        #expect(fit.contentChanged(to: .init(height: 17_800, room: 600, beyond: 17_200)) == nil)
        // A turn of the main queue may pass between any two of these.
        #expect(fit.contentChanged(to: .init(height: 17_800, room: 600, beyond: 0)) == nil)
        for _ in 0..<4 { await withCheckedContinuation { turn in DispatchQueue.main.async { turn.resume() } } }
        #expect(fit.contentChanged(to: .init(height: 23_200, room: 600, beyond: 5_400)) == .row("newest"))
        // There now. What changes height later moves nothing.
        #expect(fit.contentChanged(to: .init(height: 23_200, room: 600, beyond: 5_600)) == nil)
        #expect(fit.contentChanged(to: .init(height: 23_300, room: 600, beyond: 5_700)) == nil)
    }

    /// Where the message being read is among the last few, the list stands at the end. It stays there when the reply grows,
    /// and the next message is gone to.
    @Test func aScrollToAMessageNearTheEndLeavesTheListAtTheEnd() {
        let fit = NewMessagesTranscriptFit()
        _ = fit.contentChanged(to: .init(height: 520, room: 500, beyond: 20))
        fit.goesToRow("31")
        #expect(fit.contentChanged(to: .init(height: 900, room: 500, beyond: 400)) == nil)
        #expect(fit.contentChanged(to: .init(height: 900, room: 500, beyond: 0)) == nil)
        let follows = fit.contentChanged(to: .init(height: 900, room: 450, beyond: 50))
        if #available(macOS 15, *) { #expect(follows == .end) }
        #expect(fit.goesToEnd(with: nil) == .end)
    }

    /// Earlier rows are measured as they come into view. What is on screen moves with the scroll and by nothing else,
    /// from the rows built at once into the others. Also when the shared cache has let go of the messages' texts, as it
    /// does when the Mac is short of memory.
    @Test(arguments: [false, true]) func scrollingUpNeverJumps(cacheIsEmptied: Bool) async throws {
        try await withTestModel(transport: Site(messages: 300, firstPage: 300)) { model in
            let page = try await opened(model, newest: 300)
            defer { page.close() }
            if cacheIsEmptied { try await emptyTextCache() }
            let scrolled = try transcript(page).contentView
            try await scroll(page, by: -350)
            var seen = 300, left: CGFloat?
            while seen > 150 {
                // Nothing has moved it since the scroll before this one.
                try await Task.sleep(for: .milliseconds(20))
                if let left { #expect(frame(of: seen, in: page).map { abs($0.minY - left) <= 1 } == true, "message \(seen) moved by itself") }
                seen = try #require((1...seen).reversed().first { frame(of: $0, in: page).map { $0.minY < 300 } == true })
                let before = try #require(frame(of: seen, in: page)).minY, start = scrolled.bounds.minY
                try await scroll(page, by: -350)
                let after = try #require(frame(of: seen, in: page), "message \(seen) is gone").minY
                // A busy Mac may take the scroll twice.
                let distance = start - scrolled.bounds.minY
                #expect(abs(after - before - distance) <= 2, "message \(seen) went from \(before) to \(after) in a scroll of \(distance)")
                left = after
            }
        }
    }

    /// A message of many lines that would fit the view is drawn for as long as lines of it are in view, also when its
    /// top is above it. It was gone as soon as its top was, and the conversation seemed to start after an empty space.
    @Test(arguments: [(900, 24), (420, 16)] as [(CGFloat, Int)])
    func aLongMessageIsDrawnWhileItsTopIsAboveTheView(width: CGFloat, sentences: Int) async throws {
        // Sent by the person, with enough after it to scroll it out of view.
        let long = 25, newest = 40
        try await withTestModel(transport: Site(messages: newest, firstPage: newest, long: (long, sentences))) { model in
            let page = conversation(model, width: width)
            defer { page.close() }
            try await waitForTheEnd(newest, page, "the conversation did not open at its newest message")
            let list = try transcript(page)
            let top = fromTop(page.window.convertToScreen(list.convert(list.bounds, to: nil)), in: page).minY
                + NewMessagesTranscript.headerFadeHeight + NewMessagesTranscript.rowFadeDistance
            let bottom = try #require(replyTop(page))
            let height = try #require(frame(of: long, in: page)).height
            try #require(height > 150 && height < bottom - top - 40, "the message is \(height) high, the view \(bottom - top)")

            // Its top goes from just above the view to far above it, a few lines at a time.
            for above in stride(from: 12, to: height - 80, by: 40) {
                let now = try #require(frame(of: long, in: page)).minY
                try await scroll(page, by: now - (top - above))
                try await page.wait("the scroll") { frame(of: long, in: page).map { abs($0.minY - (top - above)) <= 2 } == true }
                try await page.host.layOut(3)
                let message = try #require(frame(of: long, in: page))
                let seen = CGRect(x: message.minX, y: top, width: message.width, height: min(message.maxY, bottom) - top)
                let drawn = try contrast(in: seen, of: page)
                #expect(drawn > 0.4, "with \(above) of it above the view, \(seen.height) of its lines are not drawn (\(drawn))")
            }
        }
    }

    /// How much the drawing there differs in its red, 0 to 1. The empty canvas has none; white on the blue bubble has much.
    private func contrast(in area: CGRect, of page: NewMessagesLayoutTests.Hosted) throws -> CGFloat {
        let bitmap = try #require(page.host.bitmapImageRepForCachingDisplay(in: area))
        page.host.cacheDisplay(in: area, to: bitmap)
        var most: CGFloat = 0, least: CGFloat = 1
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                most = max(most, color.redComponent)
                least = min(least, color.redComponent)
            }
        }
        return most - least
    }

    /// Other texts push the messages' own out of the cache the rows draw from.
    private func emptyTextCache() async throws {
        let mark = "Pushed out \(UUID().uuidString)", key = RichTextCache.key(for: mark)
        _ = await RichTextCache.loadBlocks(mark, key: key)
        for index in 0..<1_200 {
            let text = "\(mark) \(index)"
            _ = await RichTextCache.loadBlocks(text, key: RichTextCache.key(for: text))
        }
        try #require(RichTextCache.cachedBlocks(key: key) == nil, "the cache kept everything")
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

    /// The question under the newest message is whole above the reply field, in a short conversation and a long one,
    /// asked for with a click, which moves it in, with a key, or from a little above the end.
    @Test(arguments: [3, 30, 300], ["key", "click", "scrolled up"]) func theDeleteQuestionIsWholeInView(size: Int, by hand: String) async throws {
        try await withTestModel(transport: Site(messages: size, firstPage: size)) { model in
            let page = try await opened(model, newest: size)
            defer { page.close() }
            if hand == "scrolled up", size > 3 {
                let before = try #require(frame(of: size, in: page)).minY
                try await scroll(page, by: -30)
                try await page.wait("the scroll", tries: 200) { (frame(of: size, in: page)?.minY ?? before) > before + 20 }
            }
            if hand == "key" { try NSEvent.makeKeyCurrent(in: page.window) } else { try NSEvent.makeClickCurrent(in: page.window) }
            try choose("Delete…", for: size, in: page)
            try await page.wait("the question") { page.element("Delete for everyone?") != nil }
            try await page.host.layOut(40)
            let question = fromTop(try #require(page.element("Delete for everyone?")?.accessibilityFrame?()), in: page)
            let top = try #require(replyTop(page))
            #expect(question.maxY <= top, "the question ends at \(question.maxY), the reply field starts at \(top)")
        }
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
