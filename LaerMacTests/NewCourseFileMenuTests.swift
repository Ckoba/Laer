import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

/// Headless: what a file row in Course offers. A click opens the file; the rest is in the context menu.
@MainActor
struct NewCourseFileMenuTests {
    @Test func fileRowHasNoMenuButtonAndItsContextMenuKeepsOnlyFileActions() async throws {
        let element = try JSONDecoder().decode(PlanPreview.Element.self, from: Data(
            #"{"id":8,"title":"Handout.pdf","isResource":true}"#.utf8
        ))
        try await withTestModel { model in
            let row = FileRowHost(element: element)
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
            let labels = elements.flatMap { [AccessibilityTree.label(of: $0), AccessibilityTree.title(of: $0)] }.compactMap { $0 }
            let name = try #require(
                elements.first(where: isName),
                "\(elements.map { "\(String(describing: $0.accessibilityRole?())) \(AccessibilityTree.label(of: $0) ?? "-") \(AccessibilityTree.title(of: $0) ?? "-")" })"
            )
            #expect(!labels.contains { $0.hasPrefix("Actions for") }, "\(labels)")
            #expect(!elements.contains { $0.accessibilityRole?() == .menuButton || $0.accessibilityRole?() == .popUpButton })

            let frame = window.convertFromScreen(try #require(name.accessibilityFrame?()))
            let event = try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: CGPoint(x: frame.midX, y: frame.midY), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            let menu = try #require(Self.menu(in: host, for: event))
            let titles = menu.items.map(\.title)
            #expect(titles.contains("Copy Title"), "\(titles)")
            #expect(titles.contains("Save"), "\(titles)")
            #expect(!titles.contains("Copy Citation"), "\(titles)")
            #expect(!titles.contains("Search Library"), "\(titles)")
            #expect(titles.contains { $0.hasPrefix("Open") }, "\(titles)")
        }
    }

    /// A saved file's row looks for the file on disk once each time it is drawn, not once per use.
    @Test func aSavedFileRowChecksTheDiskOncePerDrawing() async throws {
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
            #expect(checks <= draws, "\(checks) disk checks in \(draws) drawings")
        }
    }

    /// With Saved first chosen, the saved files are looked for on disk when the saved set changes, not each
    /// time the list is drawn.
    @Test func savedFirstScansTheDiskOnlyWhenTheSavedFilesChange() async throws {
        try await withTestModel { model in
            await model.loadFolder(courseId: 11, folderId: nil)
            let syllabus = try #require(model.resources[AppModel.folderKey(courseId: 11, folderId: nil)]?.first { $0.elementId == 702 })
            await model.download(syllabus)
            try #require(await model.savedFileURL(for: syllabus) != nil)
            let course = try #require(model.courses.first { $0.courseId == 11 } ?? Course(courseId: 11, title: "Example course", url: nil))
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
        }
    }

    private struct FileRowHost: View {
        let element: PlanPreview.Element

        var body: some View {
            NewCourseFileRow(
                file: NewCourseFile(resource: Resource(planElement: element, courseId: 12), element: element),
                courseId: 12
            )
        }
    }

    private static func menu(in view: NSView, for event: NSEvent) -> NSMenu? {
        if let menu = view.menu(for: event), !menu.items.isEmpty { return menu }
        return view.subviews.reversed().lazy.compactMap { menu(in: $0, for: event) }.first
    }
}
