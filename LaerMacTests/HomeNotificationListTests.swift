import AppKit
import LaerCore
import LaerFixtures
import os
import SwiftUI
import Testing
@testable import Laer

/// An invented account whose Home list is as long as a real one: 240 notifications in 8 courses.
private struct NotificationFixture: Sendable {
    let courses = 8, posts = 20, tasks = 30, threads = 20, notices = 40

    /// New notices, newer than everything else, that the site has from now on.
    let arrived = OSAllocatedUnfairLock(initialState: 0)

    var courseIDs: [Int] { Array(41..<(41 + courses)) }

    func transport(_ override: @escaping RecordingTransport.ReadAnswer = { _ in nil }) -> RecordingTransport {
        let day = Date(timeIntervalSince1970: 1_796_083_200)
        @Sendable func stamp(_ hours: Int) -> String { day.addingTimeInterval(-Double(hours) * 3_600).ISO8601Format() }
        @Sendable func page(_ items: [[String: Any]], _ request: ReadRequest) -> ReadResponse {
            func query(_ name: String) -> Int? {
                request.query.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value.flatMap { Int($0) }
            }
            let index = query("PageIndex") ?? 0, size = max(1, query("PageSize") ?? 100)
            return json(["EntityArray": Array(items.dropFirst(index * size).prefix(size)), "Total": items.count,
                         "CurrentPageIndex": index, "PageSize": size])
        }
        @Sendable func json(_ value: [String: Any]) -> ReadResponse {
            .json(String(decoding: (try? JSONSerialization.data(withJSONObject: value)) ?? Data(), as: UTF8.self))
        }
        @Sendable func text(_ index: Int) -> String {
            "<p>Dear all,</p><p>Example post \(index): please read the <b>second chapter</b> before class and bring two questions about it.</p><ul><li>Room A1</li><li>Bring a laptop</li></ul>"
        }
        return specTransport { [self] request in
            if let answer = try override(request) { return answer }
            let course = request.path.split(separator: "/").compactMap { Int($0) }.first ?? 0
            switch request.routeTemplate {
            case "courses/v4":
                return page(courseIDs.map { ["CourseId": $0, "Title": "Example course \($0)"] }, request)
            case "courses/cards/starred/v1":
                return page(courseIDs.map { ["CourseId": $0, "IsFavouriteCourse": true] }, request)
            case "courses/{id}/stream/v1":
                return page((0..<posts).map { index in
                    ["NotificationId": course * 1_000 + index, "ElementType": "Unknown", "Text": "Sam Teacher posted an update",
                     "LightBulletin": ["Text": text(course * 1_000 + index)], "PublishedBy": ["FullName": "Sam Teacher"],
                     "PublishedDate": stamp(index * 16 + course - 40)]
                }, request)
            case "notifications/v2":
                let new = (0..<arrived.withLock { $0 }).map {
                    ["NotificationId": 950_000 + $0, "Text": "New notice \($0)", "IsRead": true,
                     "PublishedDate": Date().addingTimeInterval(86_400).ISO8601Format()] as [String: Any]
                }
                return page(new + (0..<notices).map {
                    ["NotificationId": 900_000 + $0, "Text": "Assessment is available for example \($0)", "IsRead": $0 > 5,
                     "PublishedDate": stamp($0 * 11), "PublishedBy": ["FullName": "Sam Teacher"]]
                }, request)
            case "tasks/v1":
                return page((0..<tasks).map { index in
                    ["TaskId": 70_000 + index, "Title": "Example assignment \(index)", "LocationId": courseIDs[index % courses],
                     "Deadline": stamp(-24 * (index % 40) - 12), "Status": "NotStarted"]
                }, request)
            case "instantmessages/messagethreads/v4":
                func query(_ name: String) -> Int? { request.query.first { $0.name == name }?.value.flatMap { Int($0) } }
                let left = (0..<threads).filter { 9_000 - $0 < query("fromSortIndex") ?? .max }
                let shown = left.prefix(query("pageSize") ?? 10)
                return json(["Threads": ["EntityArray": shown.map { index -> [String: Any] in
                    ["InstantMessageThreadId": 300 + index, "Name": "Example group \(index)", "SortIndex": 9_000 - index,
                     "LastReadInstantMessageId": 1,
                     "LastMessage": ["MessageId": 5_000 + index, "Text": "Example message \(index): who takes the figures?",
                                     "CreatedBy": 3, "CreatedByName": "Robin Example", "Created": stamp(index * 9)]]
                }, "Total": threads], "HasMore": left.count > shown.count])
            default: return nil
            }
        }
    }
}

@MainActor
@Suite struct HomeNotificationListTests {
    /// Drawing the list again, or the bell on another screen, does not read every update's text again. Each change to
    /// what the list is made from does, once.
    @Test func theListIsMadeAgainOnlyWhenSomethingInItChanges() async throws {
        let answers = OSAllocatedUnfairLock(initialState: [String: String]())
        let transport = NotificationFixture().transport { request in
            answers.withLock { $0[request.routeTemplate] }.map { .json(FixtureResponses.page($0, count: 1)) }
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            let activity = NewHomeActivity()
            await activity.load(using: model)
            @MainActor func items() -> [NewHomeNotification] { activity.items(in: model) }
            // A message's text is read in the background and has to reach a list already made.
            _ = items()
            await waitUntil { items().filter { $0.kind == .message }.allSatisfy { !$0.body.isEmpty } }
            #expect(items().first { $0.id == "message/300/5000" }?.body == "Example message 0: who takes the figures?")

            @MainActor func renewals(_ change: @MainActor () async throws -> Void) async rethrows -> Int {
                let before = activity.listRenewals
                try await change()
                for _ in 0..<5 { _ = items() }
                return activity.listRenewals - before
            }
            #expect(await renewals {} == 0)
            #expect(items().count(where: \.appearsOnHome) == 240)

            let post = try #require(items().first { $0.id == "update/41/41000" })
            #expect(await renewals { activity.select(post, using: model) } == 1)
            #expect(await renewals { activity.settle([post.id], using: model) } == 1)
            #expect(!items().contains { $0.id == post.id })
            #expect(await renewals { activity.undo(using: model) } == 1)
            #expect(items().contains { $0.id == post.id })

            answers.withLock { $0["courses/{id}/stream/v1"] = #"{"NotificationId": 1, "Text": "New post"}"# }
            #expect(await renewals { await model.refreshUpdates(courseId: 41) } == 1)
            #expect(items().contains { $0.title == "New post" })
            // The same answer again changes nothing.
            #expect(await renewals { await model.refreshUpdates(courseId: 41) } == 0)

            answers.withLock { $0["tasks/v1"] = #"{"TaskId": 1, "Title": "New task", "LocationId": 42, "Deadline": "2026-12-28T22:59:00Z"}"# }
            #expect(await renewals { await model.refreshTasks() } == 1)
            #expect(items().filter { $0.kind == .task }.map(\.title) == ["New task"])

            answers.withLock { $0["notifications/v2"] = #"{"NotificationId": 2, "Text": "New notice", "IsRead": false}"# }
            await activity.load(using: model, refreshing: true)
            #expect(items().contains { $0.title == "New notice" })

            #expect(await renewals { model.starredIds = [42] } == 1)
            #expect(Set(items().compactMap(\.courseId)) == [42])
        }
    }

    @Test func oneAccountsNotificationsNeverShowForAnother() async throws {
        let first = NotificationFixture().transport()
        let second = specTransport { request in
            request.routeTemplate == "notifications/v2"
                ? .json(FixtureResponses.page(#"{"NotificationId": 9, "Text": "Second account"}"#, count: 1)) : nil
        }
        let activity = NewHomeActivity()
        try await withTestModel(transport: first) { model in
            await model.refreshAll()
            await activity.load(using: model)
            let old = Set(activity.items(in: model).map(\.id))
            #expect(old.count == 240)
            try await withTestModel(transport: second) { other in
                #expect(activity.items(in: other).isEmpty)
                await other.refreshAll()
                await activity.load(using: other)
                let ids = Set(activity.items(in: other).map(\.id))
                #expect(ids.contains("notification/9"))
                #expect(ids.isDisjoint(with: old))
                #expect(activity.items(in: model).isEmpty)
            }
            await activity.load(using: model)
            #expect(Set(activity.items(in: model).map(\.id)) == old)
            await model.signOut()
            #expect(activity.items(in: model).isEmpty)
        }
    }

    /// A long list opens with the rows near the top, in the column and in the bell, and the rest follow as it scrolls.
    @Test(arguments: [false, true])
    func rowsAreBuiltAsTheListScrolls(inPopover: Bool) async throws {
        try await withList(inPopover: inPopover) { _, _, _, host, entries in
            #expect(entries.count > 200)
            let atFirst = rows(in: host)
            #expect(atFirst >= NewHomeNotifications.rowBatch && atFirst <= 2 * NewHomeNotifications.rowBatch, "\(atFirst) rows")
            let scroll = try #require(scrollView(in: host))
            // The popover ends with a whole row, below the most it may take.
            if inPopover {
                await waitUntil { host.layoutSubtreeIfNeeded(); return (380..<450).contains(scroll.frame.height) }
                #expect((380..<450).contains(scroll.frame.height), "\(scroll.frame.height)")
            }
            await waitUntil(timeout: .seconds(30)) {
                let end = scroll.documentView.map { $0.frame.height - scroll.contentView.bounds.height } ?? 0
                scroll.contentView.scroll(to: CGPoint(x: 0, y: end))
                scroll.reflectScrolledClipView(scroll.contentView)
                host.layoutSubtreeIfNeeded()
                return rows(in: host) == entries.count
            }
            #expect(rows(in: host) == entries.count)
        }
    }

    /// In a window so tall that the first rows nearly fill it, an empty list that fills later still builds on.
    @Test func aListThatFillsLaterInATallWindowBuildsOn() async throws {
        try await withTestModel(transport: NotificationFixture().transport()) { model in
            await model.refreshAll()
            let activity = NewHomeActivity()
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 340, height: 1_400), styleMask: .borderless, backing: .buffered, defer: false)
            let host = NSHostingView(rootView: NewHomeNotifications(activity: activity, now: Date(), inPopover: false, showUpdates: {})
                .environment(model).frame(width: 340))
            host.sizingOptions = []
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try #require(rows(in: host) == 0)
            await activity.load(using: model)
            await waitUntil { host.layoutSubtreeIfNeeded(); return rows(in: host) > NewHomeNotifications.rowBatch }
            #expect(rows(in: host) > NewHomeNotifications.rowBatch)
        }
    }

    /// The arrow keys go past the rows built at first, one row a press.
    @Test(arguments: [false, true])
    func theArrowKeysReachRowsNotBuiltYet(inPopover: Bool) async throws {
        try await withList(inPopover: inPopover) { _, activity, window, host, entries in
            try await focusList(activity, in: window, host, entries)
            let steps = NewHomeNotifications.rowBatch + 5
            for _ in 0..<steps { try moveDown(in: window, host) }
            await waitUntil { host.layoutSubtreeIfNeeded(); return rowIsInView(steps, in: host) }
            #expect(rowIsInView(steps, in: host))
            #expect(rows(in: host) < entries.count)
            window.sendEvent(try returnKey(in: window))
            await waitUntil { host.layoutSubtreeIfNeeded(); return activity.selectedID != nil }
            #expect(activity.selectedID == entries[steps].id)
        }
    }

    /// Return opens the row the arrow keys reached. The list stays there with the cursor on that row, also once new rows
    /// have moved it, so Return again closes it.
    @Test(arguments: [false, true])
    func returnKeepsTheCursorOnTheRowItOpened(inPopover: Bool) async throws {
        try await withList(inPopover: inPopover) { fixture, activity, window, host, entries in
            try await focusList(activity, in: window, host, entries)
            // Far enough down to have scrolled, and unread, so opening it also marks it as read.
            let steps = try #require(entries.indices.first { $0 >= 35 && entries[$0].isUnread })
            for _ in 0..<steps { try moveDown(in: window, host) }
            await waitUntil { host.layoutSubtreeIfNeeded(); return rowIsInView(steps, in: host) }
            try #require(rowIsInView(steps, in: host))
            let opened = entries[steps]

            window.sendEvent(try returnKey(in: window))
            await waitUntil { host.layoutSubtreeIfNeeded(); return activity.selectedID != nil }
            try #require(activity.selectedID == opened.id)
            #expect(rowIsInView(steps, at: \.minY, in: host))

            fixture.account.arrived.withLock { $0 = 5 }
            await activity.load(using: fixture.model, refreshing: true)
            let now = activity.items(in: fixture.model).filter(\.appearsOnHome)
            try #require(now.firstIndex { $0.id == opened.id } == steps + 5)
            #expect(now[steps + 5].isUnread == false)
            await waitUntil { host.layoutSubtreeIfNeeded(); return rowIsInView(steps + 5, at: \.minY, in: host) }
            #expect(rowIsInView(steps + 5, at: \.minY, in: host))

            window.sendEvent(try returnKey(in: window))
            await waitUntil { host.layoutSubtreeIfNeeded(); return activity.selectedID != opened.id }
            #expect(activity.selectedID == nil)
        }
    }

    /// In a list only a little longer than the view, of rows of different heights, the cursor's row stays in view all
    /// the way down and back up.
    @Test(arguments: [false, true])
    func theArrowKeysKeepTheCursorInViewToBothEnds(inPopover: Bool) async throws {
        try await withList(inPopover: inPopover) { fixture, activity, window, host, all in
            let kept = Set(stride(from: 0, to: all.count, by: 20).map { all[$0].id })
            activity.settle(Set(all.map(\.id)).subtracting(kept), using: fixture.model)
            let entries = activity.visibleItems(in: NewHomeNotification.displayedStacks(activity.items(in: fixture.model), filter: nil, query: ""))
            await waitUntil { host.layoutSubtreeIfNeeded(); return rows(in: host) == entries.count }
            try #require(rows(in: host) == entries.count && entries.count > 8)
            try await focusList(activity, in: window, host, entries)

            let last = entries.count - 1
            let down = Array(1...last).map { ($0, "\u{F701}", UInt16(125)) }
            for (row, character, code) in down + (0..<last).reversed().map({ ($0, "\u{F700}", UInt16(126)) }) {
                window.sendEvent(try key(character, code: code, in: window))
                await waitUntil { host.layoutSubtreeIfNeeded(); return rowIsInView(row, in: host) }
                try #require(rowIsInView(row, in: host), "row \(row) of \(last)")
            }
        }
    }

    /// A click opens a row where it is, also after the arrow keys have scrolled the list and given it the keyboard.
    @Test(arguments: [false, true])
    func aClickAfterTheArrowKeysLeavesTheListInPlace(inPopover: Bool) async throws {
        try await withList(inPopover: inPopover) { _, activity, window, host, entries in
            try await focusList(activity, in: window, host, entries)
            let steps = 35
            for _ in 0..<steps { try moveDown(in: window, host) }
            await waitUntil { host.layoutSubtreeIfNeeded(); return rowIsInView(steps, in: host) }
            let clicked = steps - 2
            try #require(rowIsInView(steps, in: host) && rowIsInView(clicked, in: host))
            let place = try #require(scrollView(in: host)).contentView.bounds.minY

            // A click is known by the app's current event.
            let up = try #require(NSEvent.mouseEvent(
                with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
            NSApp.postEvent(up, atStart: true)
            _ = try #require(NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true))
            try #require(NewHomeInput.isPointer)
            let area = try #require(areas(in: host).sorted {
                $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY
            }.dropFirst(clicked).first)
            let frame = window.convertToScreen(area.convert(area.bounds, to: nil))
            let row = try #require(AccessibilityTree.elements(in: host).last {
                guard $0.accessibilityRole?() == .button, let button = $0.accessibilityFrame?() else { return false }
                return button.width > frame.width / 2 && button.contains(CGPoint(x: frame.midX, y: frame.midY))
            })
            #expect(row.accessibilityPerformPress?() == true)
            await waitUntil { host.layoutSubtreeIfNeeded(); return activity.selectedID != nil }
            try #require(activity.selectedID == entries[clicked].id)

            // The arrow keys go on from the clicked row, in a list that has not moved.
            try moveDown(in: window, host)
            window.sendEvent(try returnKey(in: window))
            await waitUntil { host.layoutSubtreeIfNeeded(); return activity.selectedID != entries[clicked].id }
            #expect(activity.selectedID == entries[clicked + 1].id)
            #expect(rowIsInView(clicked + 1, at: \.minY, in: host))
            #expect(abs(try #require(scrollView(in: host)).contentView.bounds.minY - place) < 200)
        }
    }

    /// The last row grows below the list as Return opens it: the list follows, so its actions are not cut off.
    @Test(arguments: [false, true])
    func returnShowsTheWholeOfTheLastRow(inPopover: Bool) async throws {
        try await withList(inPopover: inPopover) { fixture, activity, window, host, all in
            let kept = Set(stride(from: 0, to: all.count, by: 20).map { all[$0].id })
            activity.settle(Set(all.map(\.id)).subtracting(kept), using: fixture.model)
            let entries = activity.visibleItems(in: NewHomeNotification.displayedStacks(activity.items(in: fixture.model), filter: nil, query: ""))
            await waitUntil { host.layoutSubtreeIfNeeded(); return rows(in: host) == entries.count }
            try await focusList(activity, in: window, host, entries)
            let last = entries.count - 1
            for _ in 0..<last { try moveDown(in: window, host) }
            await waitUntil { host.layoutSubtreeIfNeeded(); return rowIsInView(last, at: \.maxY, in: host) }
            try #require(rowIsInView(last, at: \.maxY, in: host))
            let closed = try #require(rowHeight(last, in: host))

            window.sendEvent(try returnKey(in: window))
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return (rowHeight(last, in: host) ?? 0) > closed + 20 && rowIsInView(last, at: \.maxY, in: host)
            }
            try #require(activity.selectedID == entries[last].id)
            #expect((rowHeight(last, in: host) ?? 0) > closed + 20)
            #expect(rowIsInView(last, at: \.maxY, in: host))
        }
    }

    /// Only the plain Delete key clears a notification, and not while it edits the search.
    @Test func deleteWithAModifierOrInTheSearchFieldClearsNothing() async throws {
        try await withList(inPopover: false) { _, activity, window, host, entries in
            try await focusList(activity, in: window, host, entries)
            for modifier in [NSEvent.ModifierFlags.command, .option] {
                window.sendEvent(try deleteKey(modifier, in: window))
                host.layoutSubtreeIfNeeded()
            }
            #expect(activity.settled.isEmpty)

            activity.searchIsOpen = true
            await waitUntil { host.layoutSubtreeIfNeeded(); return activity.searchFieldIsEditing && window.firstResponder is NSTextView }
            let editor = try #require(window.firstResponder as? NSTextView)
            editor.insertText("Exa", replacementRange: NSRange(location: NSNotFound, length: 0))
            await waitUntil { activity.query == "Exa" }
            window.sendEvent(try deleteKey(in: window))
            await waitUntil { host.layoutSubtreeIfNeeded(); return activity.query == "Ex" }
            #expect(activity.query == "Ex")
            #expect(activity.settled.isEmpty)

            activity.query = ""
            window.sendEvent(try deleteKey(in: window))
            host.layoutSubtreeIfNeeded()
            #expect(activity.settled.isEmpty)
        }
    }

    /// Delete clears the row the arrow keys reached. The list stays there, with the cursor on the next row.
    @Test(arguments: [false, true])
    func deleteKeepsTheListInPlace(inPopover: Bool) async throws {
        try await withList(inPopover: inPopover) { _, activity, window, host, entries in
            try await focusList(activity, in: window, host, entries)
            let steps = 35
            for _ in 0..<steps { try moveDown(in: window, host) }
            await waitUntil { host.layoutSubtreeIfNeeded(); return rowIsInView(steps, in: host) }
            try #require(rowIsInView(steps, in: host))

            window.sendEvent(try deleteKey(in: window))
            await waitUntil { host.layoutSubtreeIfNeeded(); return activity.settled.contains(entries[steps].id) }
            try #require(activity.settled.contains(entries[steps].id))
            #expect(rowIsInView(steps, at: \.minY, in: host))
            window.sendEvent(try returnKey(in: window))
            await waitUntil { host.layoutSubtreeIfNeeded(); return activity.selectedID != nil }
            #expect(activity.selectedID == entries[steps + 1].id)
        }
    }

    /// Clearing the row that has the keyboard focus itself, the last of the list or the only one, leaves the keyboard
    /// in the list: ⌘Z brings the row back and the arrow keys reach it.
    @Test(arguments: [false, true], ["Example assignment", "Example assignment 29"])
    func clearingTheFocusedRowKeepsTheKeyboardInTheList(inPopover: Bool, query: String) async throws {
        try await withList(inPopover: inPopover) { fixture, activity, window, host, _ in
            @MainActor func shown() -> [NewHomeNotification] {
                activity.visibleItems(in: NewHomeNotification.displayedStacks(activity.items(in: fixture.model), filter: nil, query: query))
            }
            activity.query = query
            let entries = shown()
            let last = try #require(entries.last)
            await waitUntil { host.layoutSubtreeIfNeeded(); return rows(in: host) == entries.count }
            try #require(rows(in: host) == entries.count)
            try #require((entries.count == 1) == (query == "Example assignment 29"))
            try await focusList(activity, in: window, host, entries)
            try await focusRow(last, in: host)

            window.sendEvent(try deleteKey(in: window))
            await waitUntil { host.layoutSubtreeIfNeeded(); return rows(in: host) == entries.count - 1 }
            try #require(shown().map(\.id) == entries.dropLast().map(\.id))
            try #require(rows(in: host) == entries.count - 1)

            window.sendEvent(try key("z", code: 6, modifiers: .command, in: window))
            await waitUntil { host.layoutSubtreeIfNeeded(); return rows(in: host) == entries.count }
            #expect(shown().map(\.id) == entries.map(\.id))
            try moveDown(in: window, host)
            window.sendEvent(try returnKey(in: window))
            await waitUntil { host.layoutSubtreeIfNeeded(); return activity.selectedID != nil }
            #expect(activity.selectedID == last.id)
        }
    }

    /// Folding a stack takes the focused row away with the keyboard focus on it. The keyboard stays in the list.
    @Test func foldingAStackFromItsLastRowKeepsTheKeyboardInTheList() async throws {
        try await withList(inPopover: false) { fixture, activity, window, host, _ in
            fixture.model.starredIds = [41]
            activity.filter = .announcement
            // Without the site's notices between them, one course's updates are one stack.
            activity.settle(Set(activity.items(in: fixture.model).filter { $0.courseId == nil }.map(\.id)), using: fixture.model)
            let stacks = NewHomeNotification.displayedStacks(activity.items(in: fixture.model), filter: .announcement, query: "")
            let stack = try #require(stacks.first)
            try #require(stacks.count == 1 && stack.items.count > 1)
            await waitUntil { host.layoutSubtreeIfNeeded(); return rows(in: host) == 1 }
            activity.focusList += 1
            // The right arrow opens the stack only once the list has the focus.
            let right = try key("\u{F703}", code: 124, in: window)
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                if activity.openStacks.isEmpty { window.sendEvent(right) }
                return rows(in: host) == stack.items.count
            }
            try #require(rows(in: host) == stack.items.count)
            try await focusRow(try #require(stack.items.last), in: host)

            window.sendEvent(try key("\u{F702}", code: 123, in: window))
            await waitUntil { host.layoutSubtreeIfNeeded(); return rows(in: host) == 1 }
            try #require(rows(in: host) == 1)
            window.sendEvent(right)
            await waitUntil { host.layoutSubtreeIfNeeded(); return rows(in: host) == stack.items.count }
            #expect(rows(in: host) == stack.items.count)
        }
    }

    /// A refresh puts more rows above the cursor's than were built. The cursor stays on its row, and the row in view.
    @Test(arguments: [false, true])
    func manyNewRowsAboveKeepTheCursorsRowInView(inPopover: Bool) async throws {
        try await withList(inPopover: inPopover) { fixture, activity, window, host, entries in
            let model = fixture.model
            try await focusList(activity, in: window, host, entries)
            for _ in 0..<10 { try moveDown(in: window, host) }
            await waitUntil { host.layoutSubtreeIfNeeded(); return rowIsInView(10, in: host) }
            try #require(rowIsInView(10, in: host))

            fixture.account.arrived.withLock { $0 = 50 }
            await activity.load(using: model, refreshing: true)
            let now = activity.items(in: model).filter(\.appearsOnHome)
            try #require(now.firstIndex { $0.id == entries[10].id } == 60)
            await waitUntil { host.layoutSubtreeIfNeeded(); return rowIsInView(60, in: host) }
            #expect(rowIsInView(60, in: host))
            window.sendEvent(try returnKey(in: window))
            await waitUntil { host.layoutSubtreeIfNeeded(); return activity.selectedID != nil }
            #expect(activity.selectedID == entries[10].id)
        }
    }

    /// A long message opened under another row: ending the panel on that row above left a strip of it.
    @Test(arguments: [0, 1]) func openingALongMessageKeepsThePanelTall(opened: Int) async throws {
        let long = (1...40).map { "Example sentence \($0) is something a student has to read." }.joined(separator: " ")
        let items = (0..<6).map { (index: Int) in NewHomeNotification(id: String(index), kind: .announcement, title: "Post \(index)", body: long, courseId: index) }
        try await withTestModel { model in
            let activity = NewHomeActivity()
            let page = NewMessagesLayoutTests.Hosted(
                NewHomeNotifications(activity: activity, now: Date(), inPopover: true, popoverHeightLimit: 480, showUpdates: {}, items: items)
                    .environment(model).environment(model.navigation).frame(width: 340).frame(maxHeight: .infinity, alignment: .top), width: 340)
            defer { page.close() }
            @MainActor func panel() -> CGFloat { page.scrollViews.map(\.frame.height).max() ?? 0 }
            try await page.wait("the rows") { panel() > 300 && page.element("Post 5") != nil }
            let before = panel()
            #expect(before < 480, "closed rows end on a whole row")
            activity.selectedID = items[opened].id
            try await page.wait("the open message") { (page.scrollViews.first?.documentView?.frame.height ?? 0) > 700 }
            try? await page.wait("the panel's height", tries: 50) { panel() == 480 }
            #expect(panel() == 480, "the panel went from \(before) to \(panel())")
        }
    }

    /// The list rests on whole rows, but stops anywhere inside a message too tall to show at once.
    @Test func aTallOpenMessageCanBeReadToItsEnd() {
        let ends: [CGFloat] = [100, 900, 960]
        func rest(_ bottom: CGFloat, open: CGFloat?) -> CGFloat? {
            NotificationRowEndScroll.end(near: bottom, rowEnds: ends, openEnd: open, visible: 400)
        }
        #expect(rest(480, open: 900) == nil)
        #expect(rest(920, open: 900) == 900)
        #expect(rest(120, open: 100) == 100, "a short opened row keeps the whole-row rest")
        #expect(rest(480, open: nil) == 100)
    }

    @Test func anOpenStackIsBuiltInPartsToo() {
        let items = (0..<100).map { NewHomeNotification(id: "\($0)", kind: .announcement, title: "", body: "", courseId: $0 < 80 ? 1 : $0) }
        let stacks = NewHomeNotification.stacks(items)
        @MainActor func shown(_ open: Set<String>, _ limit: Int) -> [Int] {
            NewHomeNotifications.built(stacks, open: open, limit: limit).map(\.rows.count)
        }
        #expect(shown([], 3) == [1, 1, 1])
        #expect(shown(["79"], 30) == [30])
        #expect(shown(["79"], 82) == [80, 1, 1])
        #expect(shown(["79"], 500) == [80] + Array(repeating: 1, count: 20))
    }

    private func withList(
        inPopover: Bool,
        _ body: ((account: NotificationFixture, model: AppModel), NewHomeActivity, NSWindow, NSView, [NewHomeNotification]) async throws -> Void
    ) async throws {
        let account = NotificationFixture()
        try await withTestModel(transport: account.transport()) { model in
            await model.refreshAll()
            let activity = NewHomeActivity()
            await activity.load(using: model)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 340, height: 700), styleMask: .titled, backing: .buffered, defer: false)
            let host = NSHostingView(rootView: NewHomeNotifications(activity: activity, now: Date(), inPopover: inPopover, popoverHeightLimit: 450, showUpdates: {})
                .environment(model).frame(maxHeight: .infinity, alignment: .top))
            host.sizingOptions = []
            window.contentView = host
            defer { window.contentView = nil }
            await waitUntil { host.layoutSubtreeIfNeeded(); return rows(in: host) >= NewHomeNotifications.rowBatch }
            let entries = activity.visibleItems(in: NewHomeNotification.displayedStacks(activity.items(in: model), filter: nil, query: ""))
            try await body((account, model), activity, window, host, entries)
            #expect(!window.isVisible)
        }
    }

    /// Focuses the list, with the cursor on the first row. Return opens that row only once the list has the focus.
    private func focusList(
        _ activity: NewHomeActivity, in window: NSWindow, _ host: NSView, _ entries: [NewHomeNotification]
    ) async throws {
        let key = try returnKey(in: window)
        activity.focusList += 1
        await waitUntil {
            host.layoutSubtreeIfNeeded()
            if activity.selectedID == nil { window.sendEvent(key) }
            return activity.selectedID != nil
        }
        try #require(activity.selectedID == entries[0].id)
        window.sendEvent(key)
        await waitUntil { host.layoutSubtreeIfNeeded(); return activity.selectedID == nil }
        try #require(activity.selectedID == nil)
    }

    /// Gives the keyboard focus to the item's row itself, as Tab does. The list's own focus is what the arrow keys use.
    private func focusRow(_ item: NewHomeNotification, in host: NSView) async throws {
        let row = try #require(AccessibilityTree.elements(in: host).last {
            $0.accessibilityRole?() == .button && [AccessibilityTree.title(of: $0), AccessibilityTree.label(of: $0)]
                .contains { $0?.contains(item.title) == true }
        })
        row.setAccessibilityFocused?(true)
        await waitUntil { host.layoutSubtreeIfNeeded(); return row.isAccessibilityFocused?() == true }
        try #require(row.isAccessibilityFocused?() == true)
    }

    private func moveDown(in window: NSWindow, _ host: NSView) throws {
        try #require(window.firstResponder?.tryToPerform(#selector(NSResponder.moveDown(_:)), with: nil) == true)
        host.layoutSubtreeIfNeeded()
    }

    private func returnKey(in window: NSWindow) throws -> NSEvent { try key("\r", code: 36, in: window) }

    /// What the keyboard's Delete key sends. SwiftUI's `KeyEquivalent.delete` is another character (U+0008).
    private func deleteKey(_ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try key("\u{7F}", code: 51, modifiers: modifiers, in: window)
    }

    private func key(
        _ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// Whether the row at `index` is built and its middle is between the filter bar and the bottom of the list.
    /// An open row can be taller than what is left below it, so its top is the part to ask for.
    private func rowIsInView(_ index: Int, at edge: KeyPath<CGRect, CGFloat> = \.midY, in host: NSView) -> Bool {
        guard let scroll = scrollView(in: host), let content = scroll.documentView else { return false }
        let frames = areas(in: host).map { $0.convert($0.bounds, to: content) }.sorted { $0.minY < $1.minY }
        let view = scroll.contentView.bounds
        return frames.indices.contains(index) && (view.minY + 52...view.maxY).contains(frames[index][keyPath: edge])
    }

    private func rowHeight(_ index: Int, in host: NSView) -> CGFloat? {
        guard let content = scrollView(in: host)?.documentView else { return nil }
        let frames = areas(in: host).map { $0.convert($0.bounds, to: content) }.sorted { $0.minY < $1.minY }
        return frames.indices.contains(index) ? frames[index].height : nil
    }

    /// Each built row has one swipe area, so the areas count the rows.
    private func rows(in view: NSView) -> Int { areas(in: view).count }

    private func areas(in view: NSView) -> [NSView] {
        (view is NewHomeNotificationSwipe.Area ? [view] : []) + view.subviews.flatMap(areas(in:))
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}
