import AppKit
import LaerCore
import LaerFixtures
import os
import SwiftUI
import Testing
@testable import Laer

/// Hosts a classic screen without showing it, so a spec can read and press what it draws.
@MainActor
private struct ClassicHost {
    let view: NSHostingView<AnyView>
    let window: NSWindow

    init(_ content: some View, model: AppModel, size: CGSize) {
        view = NSHostingView(rootView: AnyView(
            content.environment(model).environment(model.navigation).frame(width: size.width, height: size.height)
                .transaction { $0.disablesAnimations = true }
        ))
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = view
    }

    var texts: [String] {
        view.layoutSubtreeIfNeeded()
        return AccessibilityTree.texts(in: view)
    }

    func shows(_ text: String) -> Bool { texts.contains { $0.contains(text) } }

    func wait(_ what: Comment, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            view.layoutSubtreeIfNeeded()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), what)
    }

    /// Lets the work already queued run, for a check that something did not appear.
    func settle() async throws {
        for _ in 0..<10 {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func button(_ label: String) -> AnyObject? {
        view.layoutSubtreeIfNeeded()
        return AccessibilityTree.first(in: view) {
            $0.accessibilityRole?() == .button
                && (AccessibilityTree.label(of: $0)?.contains(label) == true || AccessibilityTree.title(of: $0)?.contains(label) == true)
        }
    }

    func press(_ label: String) async throws {
        try await wait("No button says \(label): \(texts)") { button(label) != nil }
        #expect(button(label)?.accessibilityPerformPress?() == true)
    }

    /// Picks an item of the context menu of what says `text`.
    func choose(_ item: String, inMenuOf text: String) async throws {
        // A row's text can be there a moment before the row carries it as its label.
        func row() -> AnyObject? { AccessibilityTree.first(in: view) { AccessibilityTree.label(of: $0)?.hasSuffix(text) == true } }
        try await wait("Nothing is labelled \(text): \(texts)") { row() != nil }
        let element = try #require(row())
        let frame = window.convertFromScreen(try #require(element.accessibilityFrame?()))
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: CGPoint(x: frame.midX, y: frame.midY), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        func menu(in view: NSView) -> NSMenu? {
            if let menu = view.menu(for: event), menu.items.contains(where: { $0.title == item }) { return menu }
            return view.subviews.reversed().lazy.compactMap { menu(in: $0) }.first
        }
        let found = try #require(menu(in: view), "Nothing at \(text) offers \(item)")
        found.performActionForItem(at: found.indexOfItem(withTitle: item))
    }

    func field(_ label: String) -> NSTextField? {
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.placeholderString == label || field.accessibilityLabel() == label { return field }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        return find(view)
    }

    func type(_ text: String, into label: String) async throws {
        try await wait("No field says \(label): \(texts)") { field(label) != nil }
        let field = try #require(field(label))
        try #require(window.makeFirstResponder(field))
        let editor = try #require(window.fieldEditor(false, for: field) as? NSTextView)
        editor.insertText(text, replacementRange: editor.selectedRange())
        try await settle()
    }
}

/// A made-up inbox of two conversations. The first one's page also holds a message the list does not carry.
private final class MessagesSite: WriteTransport, @unchecked Sendable {
    struct State {
        var historyFails = false
        var historyReads = 0
        var hasNewMessage = false
        var holdsList = false
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    let gate = SuspendedOperation()
    private let site = FixtureTransport()

    private static func thread(_ id: Int, _ name: String, last: String) -> String {
        """
        {"InstantMessageThreadId": \(id), "Name": "\(name)", "SortIndex": \(id * 10),
         "Participants": [{"PersonId": 1001, "FullName": "Alex Example"}, {"PersonId": 2, "FullName": "Maja Holm"}],
         "LastMessage": \(last)}
        """
    }

    private static func message(_ id: Int, _ text: String) -> String {
        #"{"MessageId": \#(id), "Text": "\#(text)", "CreatedBy": 1001, "CreatedByName": "Alex Example", "Created": "2026-12-03T09:0\#(id % 10):00Z"}"#
    }

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        switch request.routeTemplate {
        case "instantmessages/messagethreads/v4":
            let (isNew, isHeld) = state.withLock { state in
                defer { state.holdsList = false }
                return (state.hasNewMessage, state.holdsList)
            }
            let threads = [
                Self.thread(2, "Reading group", last: Self.message(8, "Chapter four next.")),
                Self.thread(1, "Lab partners", last: isNew ? Self.message(6, "Bring the samples.") : Self.message(5, "See you at nine.")),
            ]
            if isHeld { await gate.pause() }
            return .json(#"{"Threads": \#(FixtureResponses.page(threads.joined(separator: ","), count: 2)), "HasMore": false}"#)
        case "instantmessages/messagethreads/{id}/messages/v3":
            let fails = state.withLock { state in
                state.historyReads += 1
                return state.historyFails
            }
            if fails { return .json("{}", status: 500) }
            let messages = request.path.contains("/1/") ? [Self.message(3, "An early note."), Self.message(5, "See you at nine.")] : []
            return .json(#"{"HasMore": false, "Messages": \#(FixtureResponses.page(messages.joined(separator: ","), count: messages.count))}"#)
        default:
            return try await site.send(request)
        }
    }

    func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
        if request.routeTemplate == "instantmessages/v2" { state.withLock { $0.hasNewMessage = true } }
        return try await site.sendWrite(request)
    }
}

@Suite(.serialized)
@MainActor
struct ClassicMessagesSpecTests {
    private func withMessages(
        _ site: MessagesSite = MessagesSite(), _ body: (AppModel, ClassicHost) async throws -> Void
    ) async throws {
        try await withTestModel(transport: site) { model in
            model.navigation.show(.messages)
            let host = ClassicHost(MessagesView(), model: model, size: CGSize(width: 1_000, height: 700))
            defer { host.window.contentView = nil }
            try await body(model, host)
            #expect(!host.window.isVisible)
        }
    }

    /// The list carries only the newest message, so nothing read again after the delete says an older one is gone.
    @Test func aDeletedOlderMessageLosesItsText() async throws {
        try await withMessages { model, host in
            model.navigation.selectThread(1)
            try await host.wait("The older message never showed: \(host.texts)") { host.shows("An early note.") }
            try await host.choose("Delete…", inMenuOf: "An early note.")
            try await host.wait("Nothing asked first") { host.shows("Delete this message for everyone") }
            let confirm = try #require(AccessibilityTree.elements(in: host.view).first {
                $0.accessibilityRole?() == .button
                    && (AccessibilityTree.label(of: $0) == "Delete" || AccessibilityTree.title(of: $0) == "Delete")
            })
            #expect(confirm.accessibilityPerformPress?() == true)
            try await host.wait("The question stayed") { !host.shows("Delete this message for everyone") }
            #expect(!host.shows("An early note."), "\(host.texts)")
            #expect(host.shows("Deleted"))
            #expect(host.shows("See you at nine."))
        }
    }

    @Test func backFromANewMessageShowsTheConversationAgain() async throws {
        try await withMessages { model, host in
            model.navigation.selectThread(1)
            try await host.wait("The conversation never opened") { host.shows("An early note.") }
            try await host.press("New message")
            try await host.wait("New message never opened") { host.field("To") != nil }
            model.navigation.goBack()
            #expect(model.navigation.selectedThread == 1)
            try await host.wait("The new message stayed in the conversation's place") { host.field("To") == nil && host.shows("An early note.") }
        }
    }

    @Test func aNewMessageWaitsWhileAConversationIsOpened() async throws {
        try await withMessages { model, host in
            try await host.press("New message")
            try await host.type("Shall we meet on Friday?", into: "Message")
            try await host.press("Lab partners")
            try await host.wait("The conversation never opened") { host.shows("An early note.") }
            try await host.press("New message")
            try await host.wait("The draft was lost: \(host.texts)") { host.field("Message")?.stringValue == "Shall we meet on Friday?" }
            // Close is the person's own way to drop it.
            try await host.press("Close")
            try await host.press("New message")
            try await host.wait("New message never opened again") { host.field("Message") != nil }
            #expect(host.field("Message")?.stringValue == "")
        }
    }

    @Test func aReplysFilesWaitWithItsText() async throws {
        try await withMessages { model, host in
            let file = PickedFile(name: "Samples.pdf", contentType: "application/pdf", data: Data("x".utf8))
            model.navigation.classicReplyCompose(for: 1).attachments = AttachmentDraft(files: [file])
            for (thread, isAttached) in [(1, true), (2, false), (1, true)] {
                try await host.press(thread == 1 ? "Lab partners" : "Reading group")
                try await host.wait("No reply field") { host.field("Reply") != nil }
                try await host.settle()
                #expect(host.shows("Samples.pdf") == isAttached, "\(host.texts)")
            }
        }
    }

    @Test func closingTheWindowDropsAReplysFilesWithItsText() async throws {
        try await withMessages { model, host in
            let navigation = model.navigation
            let file = PickedFile(name: "Samples.pdf", contentType: "application/pdf", data: Data("x".utf8))
            navigation.replyCompose(for: 1).attachments = AttachmentDraft(files: [file])
            try await host.press("Lab partners")
            try await host.wait("No reply field") { host.field("Reply") != nil }
            navigation.classicReplyCompose(for: 1).attachments = AttachmentDraft(files: [file])
            try await host.type("Bring the samples.", into: "Reply")
            try await host.wait("The file never showed: \(host.texts)") { host.shows("Samples.pdf") }
            navigation.resetWindow()
            try await host.press("Reading group")
            try await host.press("Lab partners")
            try await host.wait("No reply field") { host.field("Reply")?.stringValue == "" }
            try await host.settle()
            #expect(!host.shows("Samples.pdf"), "\(host.texts)")
            #expect(navigation.replyCompose(for: 1).attachments.files.count == 1, "the redesigned reply keeps its files")
        }
    }

    /// ⌘N with the new message already open too.
    @Test func newMessagePutsTheCursorInToEachTime() async throws {
        try await withMessages { _, host in
            for time in 1...3 {
                try await host.press("New message")
                try await host.wait("Time \(time): the cursor is not in To") {
                    (host.window.firstResponder as? NSTextView)?.delegate.map { $0 === host.field("To") } == true
                }
                try #require(host.window.makeFirstResponder(host.field("Message")))
                try await host.settle()
            }
        }
    }

    /// The list being read when a reply goes was asked for before it, so it does not have the reply.
    @Test func aSentReplyShowsThoughAnOlderListReadIsUnderWay() async throws {
        let site = MessagesSite()
        try await withTestModel(transport: site) { model in
            await ConversationLoader().load(using: model)
            site.state.withLock { $0.holdsList = true }
            model.navigation.show(.messages)
            model.navigation.selectThread(1)
            model.navigation.replyDrafts[1] = "Bring the samples."
            let host = ClassicHost(MessagesView(), model: model, size: CGSize(width: 1_000, height: 700))
            defer { host.window.contentView = nil }
            await site.gate.waitUntilStarted()
            defer { site.gate.resume() }
            try await host.wait("The saved conversation never opened") { host.shows("An early note.") }
            try await host.press("Send")
            try await host.wait("The reply was not sent") { model.navigation.replyDrafts[1] == nil }
            try await host.wait("The reply never showed: \(host.texts)") { host.shows("Bring the samples.") }
        }
    }

    @Test func aConversationThatCouldNotBeReadCanBeReadAgain() async throws {
        let site = MessagesSite()
        site.state.withLock { $0.historyFails = true }
        try await withMessages(site) { model, host in
            model.navigation.selectThread(1)
            try await host.wait("The failure never showed: \(host.texts)") { host.shows("The service had a problem.") }
            site.state.withLock { $0.historyFails = false }
            try await host.press("Retry")
            try await host.wait("It was not read again: \(host.texts)") { host.shows("An early note.") }
            #expect(!host.shows("The service had a problem."))
            #expect(host.button("Retry") == nil)
        }
    }
}

@Suite(.serialized)
@MainActor
struct ClassicHomeSpecTests {
    /// Noon on a Wednesday, so one day can hold what is late, due today and due this week.
    private static let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 12))!

    @Test func updatesNotYetReadAreNeverCalledNone() async throws {
        let base = specTransport { $0.routeTemplate == "courses/{id}/stream/v1" ? .json("{}", status: 500) : nil }
        let transport = GatedTransport(route: "courses/{id}/stream/v1", fallback: base)
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            await model.refreshStarred()
            transport.arm()
            let home = HomeView(layout: HomeLayout(items: [.init(block: .updates)]))
            let host = ClassicHost(home, model: model, size: CGSize(width: 900, height: 700))
            defer { host.window.contentView = nil }
            await transport.gate.waitUntilStarted()
            try await host.settle()
            #expect(!host.shows("No recent updates"), "Still being read: \(host.texts)")
            transport.gate.resume()
            try await host.wait("The failure never ended the read") {
                if case .failed = model.updatesState[12]?.phase { true } else { false }
            }
            try await host.settle()
            #expect(!host.shows("No recent updates"), "The read failed: \(host.texts)")
            #expect(host.shows("The service had a problem."))
        }
    }

    @Test func theLargestDueTileShowsEveryGroupOnAMediumWidth() async throws {
        func task(_ id: Int, _ title: String, hours: Double) -> String {
            #"{"TaskId": \#(id), "Title": "\#(title)", "LocationId": 12, "Deadline": "\#(Self.noon.addingTimeInterval(hours * 3600).ISO8601Format())"}"#
        }
        let tasks = [task(1, "Late essay", hours: -24), task(2, "Lab notes", hours: 5), task(3, "Field report", hours: 30)]
        let transport = specTransport {
            $0.routeTemplate == "tasks/v1" ? .json(FixtureResponses.page(tasks.joined(separator: ","), count: 3)) : nil
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            await model.refreshStarred()
            let home = HomeView(layout: HomeLayout(items: [.init(block: .due, size: .s4x2)]), clock: { Self.noon })
            for width in [700.0, 1_000.0] {
                let host = ClassicHost(home, model: model, size: CGSize(width: width, height: 900))
                defer { host.window.contentView = nil }
                try await host.wait("Due never loaded: \(host.texts)") { host.shows("Late essay") }
                #expect(host.shows("Lab notes"))
                #expect(host.shows("Field report"), "at \(width): \(host.texts)")
            }
        }
    }

    @Test func homeLeftOpenPastMidnightShowsTheNewDay() async throws {
        try await withTestModel { model in
            var now = Self.noon
            let host = ClassicHost(HomeView(layout: HomeLayout(items: []), clock: { now }), model: model, size: CGSize(width: 900, height: 700))
            defer { host.window.contentView = nil }
            func title() -> String { now.formatted(.dateTime.weekday(.wide).day().month(.wide)) }
            try await host.wait("The date never showed: \(host.texts)") { host.shows(title()) }
            // Home's own loads redraw it; the new day must do so by itself.
            try await host.settle()
            now = now.addingTimeInterval(24 * 3600)
            NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
            try await host.wait("It still says yesterday: \(host.texts)") { host.shows(title()) }
        }
    }
}

@Suite(.serialized)
@MainActor
struct ClassicMenuBarSpecTests {
    private func plans(readings: Int) -> RecordingTransport {
        let start = Date().addingTimeInterval(1800)
        let plan = FixturePlans.plan(
            id: 601, title: "Map reading", start: start, stop: start.addingTimeInterval(3600),
            resources: (0..<readings).map { (41 + $0, "Map \($0 + 1).pdf") }
        )
        return specTransport { request in
            guard request.routeTemplate == "course/{id}/plans/all/v1" else { return nil }
            return .json(FixtureResponses.plansPage(request.path.contains("/12/") ? [plan] : []))
        }
    }

    private func withPanel(readings: Int, _ body: (NSHostingView<MenuBarView>, NSWindow) async throws -> Void) async throws {
        try await withTestModel(transport: plans(readings: readings)) { model in
            await model.refreshCourses()
            await model.refreshStarred()
            await model.loadActivePlans()
            let host = NSHostingView(rootView: MenuBarView(model: model))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 340, height: 500), styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }
            try await settle(host)
            try await body(host, window)
        }
    }

    private func settle(_ host: NSView) async throws {
        for _ in 0..<10 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func aCollapsedLectureStaysCollapsedWhenThePanelOpensAgain() async throws {
        try await withPanel(readings: 2) { host, window in
            @MainActor func showsReadings() -> Bool { AccessibilityTree.texts(in: host).contains { $0.contains("Map 1") } }
            try #require(showsReadings(), "The first lecture opens to its readings: \(AccessibilityTree.texts(in: host))")
            let disclosure = try #require(AccessibilityTree.first(in: host) {
                $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0) == "Hide readings"
            }, "\(AccessibilityTree.texts(in: host))")
            #expect(disclosure.accessibilityPerformPress?() == true)
            try await settle(host)
            try #require(!showsReadings())
            window.contentView = nil
            try await settle(host)
            window.contentView = host
            try await settle(host)
            #expect(!showsReadings())
        }
    }

    /// Open Laer and Quit are at the panel's foot, so the panel never outgrows the screen.
    @Test func manyReadingsLeaveThePanelOnTheScreen() async throws {
        try await withPanel(readings: 60) { host, _ in
            let screen = try #require(NSScreen.main).visibleFrame.height
            #expect(host.fittingSize.height <= screen)
            #expect(host.fittingSize.height > 300, "The readings show")
        }
        try await withPanel(readings: 2) { host, _ in
            #expect(host.fittingSize.height < 300, "A short list keeps its own height")
        }
    }
}
