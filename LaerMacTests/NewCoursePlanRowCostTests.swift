import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

/// Headless: what the pointer passing over a plan costs. Hover redraws the small control that shows on it
/// (the pin, a file's save control), not the plan or the file row, and looks for no file on disk.
@MainActor
@Suite(.serialized, .serializedCourseRenders)
struct NewCoursePlanRowCostTests {
    @Test func hoverOverAPlanRedrawsOnlyItsPin() async throws {
        try await withTestModel { model in
            let plan = CoursePlanFixture.plan(
                20, "Example session", start: "2026-10-27T10:15:00Z", stop: "2026-10-27T12:00:00Z", topic: (3, "Example topic"),
                note: "Read the example chapter.", files: ["Example slides.pptx", "Example reading.pdf"]
            )
            let layout = CoursePlanFixture.layout([plan])
            let entry = try #require(layout.sections.first?.entries.first)
            let course = Course(courseId: 1, title: "Example course")
            var flags: [NewHoverFlag] = []
            NewHoverFlag.made = { flags.append($0) }
            defer { NewHoverFlag.made = nil }
            let host = NSHostingView(rootView: NewCoursePlanBlock(
                entry: entry, course: course, thisYear: CoursePlanFixture.now, timeZone: .gmt, locale: Locale(identifier: "en_US"),
                showsSpine: true, bleed: 18, isPinned: false
            ).environment(model).environment(model.navigation).frame(width: 700, height: 300))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 300), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            try await settle(host)
            try #require(!flags.isEmpty)
            for over in [true, false, true] {
                NewCourseRenders.reset()
                for flag in flags { flag.isOn = over }
                try await settle(host)
                #expect(NewCourseRenders.counts[.plan, default: 0] == 0, "\(NewCourseRenders.counts)")
                #expect(NewCourseRenders.counts[.file, default: 0] == 0, "\(NewCourseRenders.counts)")
                #expect(NewCourseRenders.counts[.fileCheck, default: 0] == 0, "\(NewCourseRenders.counts)")
                #expect(NewCourseRenders.counts[.pin, default: 0] >= 1, "the pin did not show: \(NewCourseRenders.counts)")
            }
        }
    }

    /// Hover over a saved file's row shows its save control without looking for the file on disk again.
    @Test func hoverOverASavedFileRowLooksForNothingOnDisk() async throws {
        try await withTestModel { model in
            await model.loadFolder(courseId: 11, folderId: nil)
            let syllabus = try #require(model.resources[AppModel.folderKey(courseId: 11, folderId: nil)]?.first { $0.elementId == 702 })
            await model.download(syllabus)
            try #require(await model.savedFileURL(for: syllabus) != nil)
            var flags: [NewHoverFlag] = []
            NewHoverFlag.made = { flags.append($0) }
            defer { NewHoverFlag.made = nil }
            let host = NSHostingView(rootView: NewCourseFileRow(file: NewCourseFile(resource: syllabus), courseId: 11)
                .environment(model).environment(model.navigation).frame(width: 520, height: 80))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 80), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            try await settle(host)
            try #require(!flags.isEmpty)
            NewCourseRenders.reset()
            for over in [true, false, true, false] {
                for flag in flags { flag.isOn = over }
                try await settle(host)
            }
            #expect(NewCourseRenders.counts[.file, default: 0] == 0, "\(NewCourseRenders.counts)")
            #expect(NewCourseRenders.counts[.fileCheck, default: 0] == 0, "\(NewCourseRenders.counts)")
        }
    }

    private func settle(_ host: NSView) async throws {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
