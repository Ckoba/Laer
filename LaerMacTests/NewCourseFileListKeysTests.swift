import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// The arrow keys and Return in a course's file lists.
@Suite(.serialized)
@MainActor
struct NewCourseFileListKeysTests {
    private static let outline: [NewCourseListItem] = [
        .init(id: "closed", kind: .folder(isOpen: false)),
        .init(id: "open", kind: .folder(isOpen: true)),
        .init(id: "inner", depth: 1, kind: .folder(isOpen: true)),
        .init(id: "deep", depth: 2),
        .init(id: "child", depth: 1),
        .init(id: "last"),
    ]

    @Test(arguments: [
        ("closed", .up, nil), ("closed", .down, .select("open")), ("last", .down, nil),
        ("closed", .right, .toggle("closed")), ("open", .right, .select("inner")), ("deep", .right, nil),
        ("open", .left, .toggle("open")), ("deep", .left, .select("inner")), ("child", .left, .select("open")),
        ("last", .left, nil), ("closed", .left, nil),
        // Nothing selected, or a row since filtered away: up and down begin at the start, the others wait.
        (nil, .down, .select("child")), ("gone", .up, .select("child")), (nil, .right, nil),
    ] as [(String?, MoveCommandDirection, NewCourseListStep?)])
    func arrowsMoveAsInAFinderList(current: String?, direction: MoveCommandDirection, expected: NewCourseListStep?) {
        #expect(NewCourseListStep.step(direction, from: current, in: Self.outline, start: "child") == expected)
    }

    /// The lines that say a folder is empty or still loading are not stops.
    @Test func resourcesStopOnlyAtFoldersAndFiles() async throws {
        try await withTestModel { model in
            await model.loadFolder(courseId: 11, folderId: nil)
            let root = try #require(model.resources[AppModel.folderKey(courseId: 11, folderId: nil)])
            let folders = root.filter(\.isFolder)
            try #require(!folders.isEmpty && folders.count < root.count, "the fixture needs a folder and a file at the top")
            for children in [[:], Dictionary(uniqueKeysWithValues: folders.map { ($0.id, [Resource]()) })] {
                let rows = NewCourseOutline.rows(root: root, children: children, open: Set(folders.map(\.id)), query: "")
                let items = NewCourseResourcesView.items(rows)
                #expect(rows.count == root.count + folders.count)
                #expect(items.count == root.count)
                let folderRows = rows.filter(\.isFolder)
                try #require(folderRows.count == folders.count)
                let expected = folderRows.map { NewCourseListItem(id: $0.id, kind: .folder(isOpen: true)) }
                #expect(items.filter(\.isFolder) == expected)
            }
        }
    }

    /// The keyboard's fill is on one row at a time, and on none while the list lacks the keyboard.
    @Test func onlyTheReachedRowIsMarkedAndOnlyWithTheKeyboard() {
        let cursor = NewCourseListCursor(topInset: 0)
        func marked() -> [String] { ["a", "b"].filter { cursor.mark(for: $0).isOn } }
        cursor.move(to: "a", reveals: false)
        #expect(marked().isEmpty, "a click filled a row as the keyboard does")
        cursor.isFocused = true
        #expect(marked() == ["a"])
        cursor.move(to: "b", reveals: true)
        #expect(marked() == ["b"])
        cursor.isFocused = false
        #expect(marked().isEmpty)
        #expect(cursor.current == "b")
    }

    private struct KeyboardListOfButtons: View {
        let seen: KeyboardFocusWatchTests.Seen
        @FocusState private var focused: Bool

        var body: some View {
            @Bindable var seen = seen
            VStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { index in
                    NewHomeButton(keyboardFocused: index == 1, action: {}) {
                        Color.clear.frame(height: 28).background { KeyboardFocusWatch(isFocused: $seen.button) }
                    }
                }
            }
            .padding(.horizontal, 12)
            .keyboardList()
            .focused($focused)
            .onAppear { focused = true }
            .onChange(of: focused) { seen.stop = focused }
        }
    }

    /// The list is the keyboard's one stop, so what is in it has the keyboard only where the list says so.
    @Test func aListWithTheKeyboardFillsOnlyTheRowItIsOn() async throws {
        let seen = KeyboardFocusWatchTests.Seen()
        let (window, host) = try open(KeyboardListOfButtons(seen: seen), size: CGSize(width: 200, height: 84))
        defer { window.orderOut(nil); window.contentView = nil }
        try #require(await KeyboardStops.reach(in: window) { seen.stop })
        try await settle(host)
        let rows = (0..<3).map { ("\($0)", CGRect(x: 12, y: CGFloat($0) * 28, width: 176, height: 28)) }
        #expect(try filled(rows, in: host) == ["1"])
        #expect(!seen.button, "a control in a row took the list's keyboard for its own")
    }

    /// A click gives the list the keyboard. The pointer never moves here, so no fill comes from hovering.
    @Test func aClickInResourcesFillsOnlyTheRowItIsOn() async throws {
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport()) { model in
            await model.refreshCourses()
            let course = try #require(model.courses.first { $0.courseId == NewCourseSnapshotFixtures.courseId })
            await model.loadFolder(courseId: course.courseId, folderId: nil)
            let view = NewCourseResourcesView(course: course, account: model.accountKey, query: "", width: 700)
            let (window, host) = try open(view.environment(model).environment(model.navigation), size: CGSize(width: 700, height: 700))
            defer { window.orderOut(nil); window.contentView = nil }
            @MainActor func rows() -> [(String, CGRect)] {
                AccessibilityTree.elements(in: host).compactMap { element in
                    guard let id = element.accessibilityIdentifier?(), id.hasPrefix("course.file.") || id.hasPrefix("course.folder."),
                          let frame = element.accessibilityFrame?(), frame.height > 0 else { return nil }
                    return (id, host.convert(window.convertFromScreen(frame), from: nil))
                }
            }
            for _ in 0..<100 where rows().count < 3 { try await settle(host, 1) }
            let folder = try #require(rows().first { $0.0.hasPrefix("course.folder.") }, "no folder in the list")
            try #require(rows().count >= 3)
            let place = host.convert(CGPoint(x: folder.1.minX + 60, y: folder.1.midY), to: nil)
            try await click(place, in: window)
            try await settle(host)
            #expect(try filled(rows(), in: host) == [folder.0])
        }
    }

    /// The same button in Messages' list, which takes the keyboard as a course's files do.
    @Test func aClickInMessagesFillsOnlyTheRowItIsOn() async throws {
        try await withMessages(width: 1100) { model, window, host, rows in
            let row = rows()[1].1
            try await click(host.convert(CGPoint(x: row.midX, y: row.midY), to: nil), in: window)
            try await settle(host)
            #expect(model.navigation.selectedThread == 2)
            #expect(try filled(rows(), in: host) == ["Bo"])
        }
    }

    /// In a narrow window nothing is chosen until a conversation opens, so the list says itself where the keyboard is.
    @Test func tabbingIntoTheNarrowMessagesListShowsARow() async throws {
        try await withMessages(width: 500) { model, window, host, rows in
            // The last event of an earlier test may be a click, which chooses no row.
            NSApp.postEvent(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
                isARepeat: false, keyCode: 48)), atStart: false)
            _ = NSApp.nextEvent(matching: .keyDown, until: .distantPast, inMode: .default, dequeue: true)
            _ = try await KeyboardStops.reach(in: window) {
                host.layoutSubtreeIfNeeded()
                return (try? filled(rows(), in: host)) == ["Alma"]
            }
            #expect(try filled(rows(), in: host) == ["Alma"])
            #expect(model.navigation.selectedThread == nil, "reaching the list opened a conversation")
        }
    }

    private func withMessages(
        width: CGFloat, _ body: (AppModel, NSWindow, NSView, @MainActor () -> [(String, CGRect)]) async throws -> Void
    ) async throws {
        let names = ["Alma", "Bo", "Cara"]
        let threads = names.enumerated().map { index, name in
            #"{"InstantMessageThreadId": \#(index + 1), "Name": "\#(name)", "SortIndex": \#(900 - index), "Participants": [{"PersonId": 1001, "FullName": "Alex Example"}, {"PersonId": 2, "FullName": "Maja Holm"}], "LastMessage": {"MessageId": \#(index + 1), "Created": "2026-12-03T09:00:00Z", "CreatedBy": 2, "CreatedByName": "Maja Holm", "Text": "See you."}}"#
        }
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "instantmessages/messagethreads/v4":
                .json(#"{"Threads": \#(FixtureResponses.page(threads.joined(separator: ","), count: threads.count)), "HasMore": false}"#)
            case "instantmessages/messagethreads/{id}/messages/v3":
                .json(#"{"HasMore": false, "Messages": \#(FixtureResponses.page("", count: 0))}"#)
            default: nil
            }
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            let (window, host) = try open(NewMessagesView().environment(model).environment(model.navigation), size: CGSize(width: width, height: 700))
            defer { window.orderOut(nil); window.contentView = nil }
            @MainActor func rows() -> [(String, CGRect)] {
                AccessibilityTree.elements(in: host).compactMap { element in
                    guard element.accessibilityRole?() == .button, let label = AccessibilityTree.label(of: element),
                          let name = names.first(where: { label.contains("\($0),") || label.contains("\($0).") }),
                          let frame = element.accessibilityFrame?(), frame.height > 0 else { return nil }
                    return (name, host.convert(window.convertFromScreen(frame), from: nil))
                }
            }
            for _ in 0..<100 where rows().count < 3 { try await settle(host, 1) }
            try #require(rows().map(\.0) == names, "\(AccessibilityTree.texts(in: host))")
            try await body(model, window, host, rows)
        }
    }

    private func click(_ place: CGPoint, in window: NSWindow) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(try #require(NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0)), atStart: false)
            if let next = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: .distantPast, inMode: .default, dequeue: true) {
                NSApp.sendEvent(next)
            }
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    private func open(_ view: some View, size: CGSize) throws -> (NSWindow, NSView) {
        let window = KeyboardStops.Window(contentRect: CGRect(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.setFrameOrigin(try #require(NSScreen.main).visibleFrame.origin)
        window.alphaValue = 0.02
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    private func settle(_ host: NSView, _ passes: Int = 30) async throws {
        for _ in 0..<passes {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The rows whose fill differs from the canvas just before their leading edge, each once: the accessibility tree
    /// may name a row twice. `frame` is in the flipped host.
    private func filled(_ rows: [(id: String, frame: CGRect)], in host: NSView) throws -> [String] {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        var found: [String] = []
        for row in rows where host.bounds.contains(row.frame) && !found.contains(row.id) {
            func colour(_ x: CGFloat) throws -> NSColor {
                try #require(bitmap.colorAt(x: Int((row.frame.minX + x) * scale), y: Int(row.frame.midY * scale)))
            }
            let inside = try colour(4), canvas = try colour(-4)
            if abs(inside.redComponent - canvas.redComponent) + abs(inside.alphaComponent - canvas.alphaComponent) > 0.01 { found.append(row.id) }
        }
        return found
    }
}
