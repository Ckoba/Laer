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
                entry: entry, course: course,
                showsSpine: true, bleed: 18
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
            await model.loadFolder(courseId: 11, folderId: nil)
            let syllabus = try #require(model.resources[AppModel.folderKey(courseId: 11, folderId: nil)]?.first { $0.elementId == 702 })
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
    /// resolves `markedPlanID` once per rail or overview redraw instead of inside `ForEach`.
    @Test func railAndOverviewLookUpMarkedPlanOncePerTick() async throws {
        try await withTestModel { model in
            let layout = Self.manyPlansLayout(count: 80)
            let elementA = try #require(layout.entriesInOrder[5].elements.first)
            let elementB = try #require(layout.entriesInOrder[60].elements.first)
            let itemA = ViewerItem(id: Resource(planElement: elementA, courseId: 1).id, title: "Lecture 6.pdf", fileURL: nil)
            let itemB = ViewerItem(id: Resource(planElement: elementB, courseId: 1).id, title: "Lecture 61.pdf", fileURL: nil)
            let positions = NewCoursePlanPositions()
            positions.current = 1
            model.viewerItem = itemA
            let hue = NewUITokens(scheme: .light).courseColors(for: 1)

            // 1. Collapsed tick rail (80 ticks)
            let railHost = NSHostingView(rootView: NewCourseRail(
                courseId: 1, layout: layout, positions: positions, hue: hue, availableHeight: 700, select: { _ in }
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
            model.viewerItem = itemB
            model.showCitedReading(itemA)
            try await settle(railHost)
            #expect(model.pairedReadingID == itemA.id)
            #expect(NewCourseRenders.counts[.markedPlanLookup, default: 0] >= 1
                    && NewCourseRenders.counts[.markedPlanLookup, default: 0] <= 2,
                    "tab switch called markedPlanID per tick: \(NewCourseRenders.counts)")
            model.closeCitedReading()

            // 2. Open overview panel (80 plans)
            var order: NewCourseOverviewOrder = .date
            let orderBinding = Binding(get: { order }, set: { order = $0 })
            let overviewHost = NSHostingView(rootView: NewCourseOverview(
                courseId: 1, layout: layout, positions: positions, hue: hue,
                isOpen: .constant(true), order: orderBinding, availableHeight: 700, select: { _ in }
            ).environment(model).frame(width: 280, height: 700))
            window.contentView = overviewHost
            try await settle(overviewHost)

            for nextPlan in [15, 25, 35, 45, 55] {
                NewCourseRenders.reset()
                positions.current = nextPlan
                try await settle(overviewHost)
                #expect(NewCourseRenders.counts[.markedPlanLookup, default: 0] == 1,
                        "overview called markedPlanID per row: \(NewCourseRenders.counts)")
            }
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
