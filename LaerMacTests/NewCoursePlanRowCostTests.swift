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
                entry: entry, course: course, textWidth: 700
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

    /// A reading's web address and its file's save control both follow its words, each with a place of its own.
    @Test func aReadingsLinkAndItsSaveControlDoNotOverlap() async throws {
        try await withTestModel { model in
            var plan = CoursePlanFixture.plan(20, "Example session", files: ["Alder 2014.pdf"])
            plan.columns = [try JSONDecoder().decode(PlanPreview.Column.self, from: JSONSerialization.data(withJSONObject: [
                "headingText": "Readings", "text": "Alder, A. (2014), Hedges https://example.itslearning.com/hedges",
                "isPlainText": true, "type": 0,
            ] as [String: Any]))]
            let entry = try #require(CoursePlanFixture.layout([plan]).undated.first)
            let reading = try #require(entry.materials.readings.first)
            try #require(reading.link != nil && reading.files.count == 1)
            var flags: [NewHoverFlag] = []
            NewHoverFlag.made = { flags.append($0) }
            defer { NewHoverFlag.made = nil }
            let host = NSHostingView(rootView: NewCoursePlanBlock(
                entry: entry, course: Course(courseId: 1, title: "Example course"), textWidth: 700
            ).environment(model).environment(model.navigation).frame(width: 700, height: 300))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 300), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            try await settle(host)
            for flag in flags { flag.isOn = true }
            try await settle(host)
            @MainActor func frame(_ label: String) throws -> CGRect {
                let control = AccessibilityTree.first(in: host) {
                    $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0)?.hasPrefix(label) == true
                }
                return try #require(control?.accessibilityFrame?(), "\(label) is not there")
            }
            let link = try frame("Open link"), save = try frame("Save")
            #expect(!link.insetBy(dx: 0.5, dy: 0.5).intersects(save), "link \(link), save \(save)")
        }
    }

    /// Hover over a saved file's row shows its save control without looking for the file on disk again.
    @Test func hoverOverASavedFileRowLooksForNothingOnDisk() async throws {
        try await withTestModel { model in
            await model.content.loadFolder(courseId: 11, folderId: nil)
            let syllabus = try #require(model.content.resources[AppModel.folderKey(courseId: 11, folderId: nil)]?.first { $0.elementId == 702 })
            await model.files.download(syllabus)
            try #require(await model.files.savedFileURL(for: syllabus) != nil)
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
            for over in [true, false] {
                for flag in flags { flag.isOn = over }
                try await settle(host)
            }
            #expect(NewCourseRenders.counts[.saveControl, default: 0] >= 1, "the save control did not show: \(NewCourseRenders.counts)")
            #expect(NewCourseRenders.counts[.file, default: 0] == 0, "\(NewCourseRenders.counts)")
            #expect(NewCourseRenders.counts[.fileCheck, default: 0] == 0, "\(NewCourseRenders.counts)")
        }
    }

    /// The save control is drawn only under the pointer, or while the bare stop the row keeps for Tab holds the keyboard.
    @Test func aFileRowShowsItsSaveControlWhileItHoldsTheKeyboard() async throws {
        try await withTestModel { model in
            await model.content.loadFolder(courseId: 11, folderId: nil)
            let syllabus = try #require(model.content.resources[AppModel.folderKey(courseId: 11, folderId: nil)]?.first { $0.elementId == 702 })
            let window = KeyboardStops.Window(contentRect: CGRect(x: 0, y: 0, width: 520, height: 80), styleMask: .titled, backing: .buffered, defer: false)
            NewCourseRenders.reset()
            let host = NSHostingView(rootView: NewCourseFileRow(file: NewCourseFile(resource: syllabus), courseId: 11)
                .environment(model).environment(model.navigation).frame(width: 520, height: 80))
            window.contentView = host
            window.alphaValue = 0.02
            window.orderFrontRegardless()
            defer { window.orderOut(nil); window.contentView = nil }
            try await settle(host)
            try #require(NewCourseRenders.counts[.saveControl, default: 0] == 0)
            #expect(try await KeyboardStops.reach(in: window) { NewCourseRenders.counts[.saveControl, default: 0] > 0 })
        }
    }

    /// Resolving `markedPlanID` uses the precomputed file index and never linearly scans plans.
    @Test func markedPlanLookupDoesNotScanPlans() throws {
        let layout = Self.manyPlansLayout(count: 80)
        let firstElement = try #require(layout.entriesInOrder.first?.elements.first)
        let lastElement = try #require(layout.entriesInOrder.last?.elements.first)
        let firstFile = Resource(planElement: firstElement, courseId: nil).id
        let lastFile = Resource(planElement: lastElement, courseId: nil).id

        NewCourseRenders.reset()
        #expect(layout.markedPlanID(openFile: firstFile, inView: 40) == 1)
        #expect(layout.markedPlanID(openFile: lastFile, inView: 1) == 80)
        #expect(layout.markedPlanID(openFile: "LearningToolElement-999999", inView: 40) == 40)
        #expect(layout.markedPlanID(openFile: nil, inView: 40) == 40)
    }

    /// Advancing the current plan in view with a PDF open (or switching open PDF tabs / paired split-view PDFs)
    /// resolves `markedPlanID` once per rail redraw instead of inside `ForEach`.
    @Test func theRailLooksUpTheMarkedPlanOnce() async throws {
        try await withTestModel { model in
            let layout = Self.manyPlansLayout(count: 80)
            let elementA = try #require(layout.entriesInOrder[5].elements.first)
            let elementB = try #require(layout.entriesInOrder[60].elements.first)
            let itemA = ViewerItem(id: Resource(planElement: elementA, courseId: 1).id, title: "Lecture 6.pdf", fileURL: nil)
            let itemB = ViewerItem(id: Resource(planElement: elementB, courseId: 1).id, title: "Lecture 61.pdf", fileURL: nil)
            let positions = NewCoursePlanPositions()
            positions.current = 1
            model.reader.item = itemA
            let hue = NewUITokens(scheme: .light).courseColors(for: 1)

            let railHost = NSHostingView(rootView: NewCourseRail(
                layout: layout, marks: layout.railMarks(), positions: positions, hue: hue, availableHeight: 700, select: { _ in }
            ).environment(model).frame(width: 80, height: 700))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 700), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = railHost
            defer { window.contentView = nil }
            try await settle(railHost)

            for nextPlan in [10, 20, 30, 40, 50] {
                NewCourseRenders.reset()
                positions.current = nextPlan
                try await settle(railHost)
                #expect(NewCourseRenders.counts[.markedPlanLookup, default: 0] == 1,
                        "rail called markedPlanID per tick: \(NewCourseRenders.counts)")
            }

            // Switch open PDF tab and open a second paired split-view PDF
            NewCourseRenders.reset()
            model.reader.item = itemB
            model.reader.showCitedReading(itemA)
            try await settle(railHost)
            #expect(model.reader.pairedReadingID == itemA.id)
            #expect(NewCourseRenders.counts[.markedPlanLookup, default: 0] >= 1
                    && NewCourseRenders.counts[.markedPlanLookup, default: 0] <= 2,
                    "tab switch called markedPlanID per tick: \(NewCourseRenders.counts)")
            model.reader.closeCitedReading()
        }
    }

    /// VoiceOver's step goes on from the plan it went to last, also while a file of another plan is open.
    @Test func theRailStepsOnFromThePlanInViewWithAFileOpen() async throws {
        try await withTestModel { model in
            let layout = Self.manyPlansLayout(count: 20)
            let plans = layout.entriesInOrder
            let element = try #require(plans[5].elements.first)
            model.reader.item = ViewerItem(id: Resource(planElement: element, courseId: 1).id, title: "Lecture 6.pdf", fileURL: nil)
            let positions = NewCoursePlanPositions()
            positions.current = plans[5].id
            var stops: [Int] = []
            let host = NSHostingView(rootView: NewCourseRail(
                layout: layout, marks: layout.railMarks(), positions: positions, hue: NewUITokens(scheme: .light).courseColors(for: 1),
                availableHeight: 700, select: { stops.append($0); positions.current = $0 }
            ).environment(model).frame(width: 80, height: 700))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 700), styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            for step in 0..<3 {
                try await settle(host)
                let rail = try #require(AccessibilityTree.first(in: host) { AccessibilityTree.label(of: $0) == "Jump to plan" })
                #expect(rail.accessibilityValueDescription?() == plans[5 + step].displayTitle, "VoiceOver reads the plan it went to")
                _ = rail.accessibilityPerformIncrement?()
            }
            #expect(stops == plans[6...8].map(\.id))
        }
    }

    private static func manyPlansLayout(count: Int) -> NewCoursePlansLayout {
        let base = CoursePlanFixture.date("2026-09-01T08:00:00Z")
        let fmt = ISO8601DateFormatter()
        let plans = (1...count).map { index in
            let start = base.addingTimeInterval(Double(index) * 86_400)
            let stop = start.addingTimeInterval(7_200)
            return CoursePlanFixture.plan(
                index, "Session \(index)", start: fmt.string(from: start), stop: fmt.string(from: stop),
                topic: ((index - 1) / 10 + 1, "Topic \((index - 1) / 10 + 1)"),
                files: (1...5).map { "Lecture \(index) File \($0).pdf" }
            )
        }
        return CoursePlanFixture.layout(plans)
    }

    private func settle(_ host: NSView) async throws {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
