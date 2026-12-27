import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

/// Headless: what a file row in Course offers. A click opens the file; the rest is in the context menu.
@MainActor
struct NewCourseFileMenuTests {
    @Test(arguments: [false, true])
    func rightClickOnAFileRowOffersItsFileActions(beforeHover: Bool) async throws {
        let element = try JSONDecoder().decode(PlanPreview.Element.self, from: Data(
            #"{"id":8,"title":"Handout.pdf","isResource":true}"#.utf8
        ))
        try await withTestModel { model in
            let row = FileRowHost(element: element, beforeHover: beforeHover)
                .environment(model)
                .environment(model.navigation)
            let size = CGSize(width: 520, height: 80)
            let host = NSHostingView(rootView: row.frame(width: size.width, height: size.height))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            // The shared walk lists the views themselves, so the list is never empty: wait for the row's name.
            @MainActor func isName(_ element: AnyObject) -> Bool {
                AccessibilityTree.label(of: element) == "Handout" || AccessibilityTree.title(of: element) == "Handout"
            }
            for _ in 0..<40 where AccessibilityTree.first(in: host, where: isName) == nil {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
            }
            let elements = AccessibilityTree.elements(in: host)
            let name = try #require(
                elements.first(where: isName),
                "\(elements.map { "\(String(describing: $0.accessibilityRole?())) \(AccessibilityTree.label(of: $0) ?? "-") \(AccessibilityTree.title(of: $0) ?? "-")" })"
            )

            let frame = window.convertFromScreen(try #require(name.accessibilityFrame?()))
            let event = try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: CGPoint(x: frame.midX, y: frame.midY), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            let menu = try #require(Self.menu(in: host, for: event))
            let titles = menu.items.map(\.title)
            #expect(titles.contains("Copy Title"), "\(titles)")
            #expect(titles.contains("Save"), "\(titles)")
            #expect(titles.contains { $0.hasPrefix("Open") }, "\(titles)")
        }
    }

    /// "Week 3.1" and "Week 3.2" are two files, wherever a file is named.
    @Test(arguments: ["Week 3.1", "Notes v2.10"])
    func aNumberAfterADotStaysInAFilesName(title: String) async throws {
        let plan = try JSONDecoder().decode(PlanPreview.self, from: Data(
            #"{"id":7,"title":"Tidal pools","elements":[{"id":8,"title":"\#(title)","type":"LearningToolElement","isResource":true}]}"#.utf8
        ))
        let element = try #require(plan.elements?.first)
        let lecture = NewHomeLecture(courseTitle: "Ecology", courseId: 12, plan: plan, event: nil, room: nil)
        try await withTestModel { model in
            let row = FileRowHost(element: element).frame(width: 520, height: 80)
            let card = NewHomeLectureCard(lecture: lecture, now: Date(), empty: (.init(), "")).frame(width: 520, height: 420)
            for (place, view) in [("a course", AnyView(row)), ("Home", AnyView(card))] {
                let host = NSHostingView(rootView: view.environment(model).environment(model.navigation))
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 420), styleMask: .titled, backing: .buffered, defer: false)
                window.contentView = host
                defer { window.contentView = nil }
                @MainActor func names() -> [String] {
                    AccessibilityTree.texts(in: host).filter { $0.hasPrefix(title.prefix(5)) }
                }
                for _ in 0..<40 where names().isEmpty {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(25))
                }
                #expect(!names().isEmpty && names().allSatisfy { $0.hasPrefix(title) }, "\(names()) in \(place)")
            }
        }
    }

    /// The copy handed to another app is named after the title, with the file's own extension once.
    @Test(arguments: [
        ("Chapter 1.2", "pdf", "Chapter 1.2.pdf"), ("Notes.pdf", "pdf", "Notes.pdf"), ("Slides.pptx", "pdf", "Slides.pdf"),
        ("Budget.numbers", "numbers", "Budget.numbers"),
    ])
    func aCopyKeepsTheWholeTitle(title: String, ext: String, name: String) throws {
        let source = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(ext)")
        try Data("x".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let copy = try #require(ViewerFiles.namedCopy(of: source, title: title))
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        #expect(copy.lastPathComponent == name)
    }

    @Test(.serializedCourseRenders) func firstHoverShowsSaveWithoutMovingTheFile() async throws {
        try await withTestModel { model in
            var flags: [NewHoverFlag] = []
            NewHoverFlag.made = { flags.append($0) }
            defer { NewHoverFlag.made = nil }
            let resource = Resource(elementId: 701, elementType: "LearningToolElement",
                                    title: "Handout for the seminar with a long title.pdf", courseId: 11)
            let row = NewCourseFileRow(file: NewCourseFile(resource: resource), courseId: 11, deferControls: true)
            let host = NSHostingView(rootView: row.environment(model).environment(model.navigation).frame(width: 260, height: 80))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 260, height: 80),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            @MainActor func fileFrame() throws -> CGRect {
                host.layoutSubtreeIfNeeded()
                let button = AccessibilityTree.first(in: host) { AccessibilityTree.label(of: $0)?.contains("Handout") == true }
                return try #require(button?.accessibilityFrame?())
            }
            let before = try fileFrame()
            let hover = try #require(flags.first)
            NewCourseRenders.reset()
            hover.isOn = true
            #expect(try fileFrame() == before)
            #expect(NewCourseRenders.counts[.saveControl, default: 0] > 0)
            #expect(NewCourseRenders.counts[.file, default: 0] == 0)
        }
    }

    /// A saved file's row looks for the file on disk once each time it is drawn, not once per use.
    @Test(.serializedCourseRenders) func aSavedFileRowChecksTheDiskOncePerDrawing() async throws {
        try await withTestModel { model in
            await model.loadFolder(courseId: 11, folderId: nil)
            let syllabus = try #require(model.resources[AppModel.folderKey(courseId: 11, folderId: nil)]?.first { $0.elementId == 702 })
            await model.download(syllabus)
            try #require(await model.savedFileURL(for: syllabus) != nil)
            NewCourseRenders.reset()
            let host = NSHostingView(rootView: NewCourseFileRow(file: NewCourseFile(resource: syllabus), courseId: 11)
                .environment(model).environment(model.navigation).frame(width: 520, height: 80))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 80), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            for _ in 0..<10 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            let draws = NewCourseRenders.counts[.file, default: 0]
            let checks = NewCourseRenders.counts[.fileCheck, default: 0]
            #expect(draws > 0)
            #expect(checks > 0)
            #expect(checks <= draws, "\(checks) disk checks in \(draws) drawings")
        }
    }

    /// With Saved first chosen, the saved files are looked for on disk when the saved set changes, not each
    /// time the list is drawn.
    @Test(.serializedCourseRenders) func savedFirstScansTheDiskOnlyWhenTheSavedFilesChange() async throws {
        try await withTestModel { model in
            await model.loadFolder(courseId: 11, folderId: nil)
            let syllabus = try #require(model.resources[AppModel.folderKey(courseId: 11, folderId: nil)]?.first { $0.elementId == 702 })
            await model.download(syllabus)
            try #require(await model.savedFileURL(for: syllabus) != nil)
            let course = Course(courseId: 11, title: "Example course", url: nil)
            NewCourseRenders.reset()
            let navigation = model.navigation
            @MainActor func view(_ query: String) -> some View {
                NewCourseResourcesView(course: course, account: model.accountKey, query: query, width: 700, sort: .savedFirst)
                    .environment(model).environment(navigation).frame(width: 700, height: 500)
            }
            let host = NSHostingView(rootView: view(""))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            for query in ["", "a", "ab", "abc", ""] {
                host.rootView = view(query)
                for _ in 0..<5 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            let scans = NewCourseRenders.counts[.savedScan, default: 0]
            #expect(scans >= 1 && scans <= 2, "\(scans) scans of the saved files")

            await model.removeSavedFile(syllabus)
            try #require(model.savedAssets[syllabus.id] == nil)
            for _ in 0..<40 where NewCourseRenders.counts[.savedScan, default: 0] == scans {
                try await Task.sleep(for: .milliseconds(20))
                host.layoutSubtreeIfNeeded()
            }
            #expect(NewCourseRenders.counts[.savedScan, default: 0] == scans + 1)
        }
    }

    /// A file opened by keyboard gives the list the keyboard back when it closes; one opened by click does not,
    /// whatever Return did before (a web link opens no file to close).
    @Test func clickingAFileForgetsAnEarlierReturn() async throws {
        try await withTestModel { model in
            await model.loadFolder(courseId: 11, folderId: nil)
            let syllabus = try #require(model.resources[AppModel.folderKey(courseId: 11, folderId: nil)]?.first { $0.elementId == 702 })
            let cursor = NewCourseListCursor(topInset: 0)
            cursor.returnsFocus = true
            let row = NewCourseFileRow(file: NewCourseFile(resource: syllabus), courseId: 11, keys: (cursor, "file"), deferControls: true)
            let host = NSHostingView(rootView: row.environment(model).environment(model.navigation).frame(width: 520, height: 80))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 80), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            @MainActor func button() -> AnyObject? {
                host.layoutSubtreeIfNeeded()
                return AccessibilityTree.first(in: host) { $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0)?.contains("Syllabus") == true }
            }
            for _ in 0..<40 where button() == nil { try await Task.sleep(for: .milliseconds(25)) }
            #expect(try #require(button()).accessibilityPerformPress?() == true)
            #expect(cursor.opened == "file")
            #expect(!cursor.returnsFocus)
        }
    }

    /// Changing the format in the save panel changes the extension of the name as it is typed now.
    @Test(arguments: [
        ("My notes.pdf", "My notes.pptx"), ("My notes", "My notes.pptx"), ("Week 3.1", "Week 3.1.pptx"), ("Slides.PDF", "Slides.pptx"),
    ])
    func changingTheExportFormatKeepsTheTypedName(typed: String, expected: String) {
        let panel = NSSavePanel()
        let choices = ["pdf", "pptx"].map { URL(filePath: "/tmp/example.\($0)") }
        let picker = ExportFormatPicker(panel: panel, choices: choices)
        panel.nameFieldStringValue = typed
        picker.popup.selectItem(at: 1)
        picker.popup.sendAction(picker.popup.action, to: picker.popup.target)
        #expect(panel.nameFieldStringValue == expected)
        picker.popup.selectItem(at: 0)
        picker.popup.sendAction(picker.popup.action, to: picker.popup.target)
        #expect(panel.nameFieldStringValue == expected.replacing(".pptx", with: ".pdf"))
    }

    private struct FileRowHost: View {
        let element: PlanPreview.Element
        var beforeHover = false

        var body: some View {
            NewCourseFileRow(
                file: NewCourseFile(resource: Resource(planElement: element, courseId: 12), element: beforeHover ? nil : element),
                courseId: 12, deferControls: beforeHover
            )
        }
    }

    private static func menu(in view: NSView, for event: NSEvent) -> NSMenu? {
        if let menu = view.menu(for: event), !menu.items.isEmpty { return menu }
        return view.subviews.reversed().lazy.compactMap { menu(in: $0, for: event) }.first
    }
}
