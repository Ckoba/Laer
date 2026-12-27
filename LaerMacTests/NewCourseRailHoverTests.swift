import CoreGraphics
import Foundation
import LaerCore
import Testing
@testable import Laer

/// Headless: the collapsed Plans rail's hover. Which plan the pointer is on, how far ticks grow and what the
/// preview says. Synthetic plans on example.itslearning.com.
@Suite struct NewCourseRailHoverTests {
    typealias F = CoursePlanFixture
    typealias G = NewCourseRailGeometry

    private func ticks(_ count: Int, gapAfter: Int? = nil) -> [NewCourseRailMark] {
        var marks: [NewCourseRailMark] = []
        for id in 1...count {
            marks.append(.tick(planID: id, isPast: false))
            if id == gapAfter { marks.append(.gap) }
        }
        return marks
    }

    // MARK: Fitting

    @Test func aManyPlanColumnFitsTheRoomItHas() throws {
        let marks = ticks(180, gapAfter: 90)
        let room: CGFloat = 640
        #expect(G.contentHeight(of: marks) > room, "the fixture must overflow at the normal spacing")
        let spacing = G.spacing(for: marks, fitting: room)
        #expect(spacing < G.spacing)
        #expect(abs(G.contentHeight(of: marks, spacing: spacing) - room) <= 0.5)
        // Every plan can still be reached, the last one at the bottom of the room.
        #expect(G.planID(atY: room - 1, marks: marks, spacing: spacing) == 180)
        #expect(G.planID(atY: 1, marks: marks, spacing: spacing) == 1)
    }

    @Test func aColumnThatFitsKeepsItsLook() throws {
        let marks = ticks(30, gapAfter: 10)
        #expect(G.spacing(for: marks, fitting: 640) == G.spacing)
        #expect(G.spacing(for: marks, fitting: G.contentHeight(of: marks)) == G.spacing)
    }

    // MARK: Pointer to plan

    @Test func everyPointOfTheColumnBelongsToATick() throws {
        let marks = ticks(6, gapAfter: 3)
        var last = 0
        // Walking down the column the plan only ever steps forward, and no point falls between two ticks.
        for step in 0...Int(G.contentHeight(of: marks) * 4) {
            let id = G.planID(atY: CGFloat(step) / 4, marks: marks)
            let found = try #require(id)
            #expect(found >= last && found - last <= 1, "y \(Double(step) / 4): \(last) then \(found)")
            last = found
        }
        #expect(last == 6)
    }

    @Test func aTickIsTheOneNearestThePointer() throws {
        let marks = ticks(4)
        let centres = G.centers(of: marks)
        for (index, centre) in centres.enumerated() {
            #expect(G.planID(atY: centre, marks: marks) == index + 1)
            #expect(G.planID(atY: centre + 1.9, marks: marks) == index + 1)
        }
        // Midway between two ticks it goes to one of them, never none.
        let between = (centres[0] + centres[1]) / 2 + 0.5
        #expect(G.planID(atY: between, marks: marks) == 2)
    }

    @Test func aGapBelongsToTheTickNextToIt() throws {
        let marks = ticks(4, gapAfter: 2)
        let centres = G.centers(of: marks)
        let gapCentre = centres[2]
        // The gap sits between plan 2 and plan 3; its two halves go to each.
        #expect(G.planID(atY: gapCentre - 1, marks: marks) == 2)
        #expect(G.planID(atY: gapCentre + 1, marks: marks) == 3)
    }

    @Test func theRedMarkIsNotAPlan() {
        let marks: [NewCourseRailMark] = [.tick(planID: 1, isPast: true), .now, .tick(planID: 2, isPast: false)]
        let centre = G.centers(of: marks)[1]
        #expect(G.planID(atY: centre - 0.5, marks: marks) == 1)
        #expect(G.planID(atY: centre + 0.5, marks: marks) == 2)
    }

    /// Owner, 8 Dec 2026: the red mark read as the next plan's tick, so the tick below it seemed to name the
    /// plan before it. Every mark drawn with a tick's thickness in a tick's slot is a plan; the red mark is a
    /// thinner line with a topic gap's room around it, as the panel's now line is.
    @Test func theRedMarkNeverReadsAsATick() {
        let marks: [NewCourseRailMark] = [
            .tick(planID: 1, isPast: true), .tick(planID: 2, isPast: true), .now,
            .tick(planID: 3, isPast: false), .tick(planID: 4, isPast: false),
        ]
        #expect(G.drawnThickness(of: .now) < G.tickHeight)
        #expect(G.height(of: .now) >= G.gapHeight)
        let centres = G.centers(of: marks)
        let pitch = centres[1] - centres[0]
        #expect(centres[3] - centres[1] > 2 * pitch, "the red mark takes more room than a tick's slot")
        // Counting the marks drawn as ticks from the top gives each plan's own place.
        let tickLike = marks.filter { G.drawnThickness(of: $0) == G.tickHeight && G.height(of: $0) == G.tickHeight }
        #expect(tickLike == marks.filter { if case .tick = $0 { true } else { false } })
    }

    @Test func outsideTheColumnIsNoPlan() {
        let marks = ticks(5)
        #expect(G.planID(atY: -1, marks: marks) == nil)
        #expect(G.planID(atY: G.contentHeight(of: marks) + 1, marks: marks) == nil)
        #expect(G.planID(atY: 3, marks: []) == nil)
    }

    @Test func marksStackAsTheyAreDrawn() {
        let marks: [NewCourseRailMark] = [.tick(planID: 1, isPast: false), .gap, .tick(planID: 2, isPast: false)]
        #expect(G.centers(of: marks) == [
            G.inset + G.tickHeight / 2,
            G.inset + G.tickHeight + G.spacing + G.gapHeight / 2,
            G.inset + G.tickHeight + G.spacing + G.gapHeight + G.spacing + G.tickHeight / 2,
        ])
        #expect(G.contentHeight(of: marks) == G.inset * 2 + G.tickHeight * 2 + G.gapHeight + G.spacing * 2)
        #expect(G.center(of: 2, marks: marks) == G.centers(of: marks)[2])
        #expect(G.center(of: 9, marks: marks) == nil)
    }

    // MARK: Growth

    @Test func theHoveredTickGrowsMostAndNeighboursLess() {
        let marks = ticks(9)
        let falloffs = G.falloffs(of: marks, hovered: 5)
        #expect(falloffs[4] == 1)
        // Away from the hovered tick the growth only ever shrinks, on both sides, and ends at nothing.
        for index in 1..<4 { #expect(falloffs[index] < falloffs[index + 1]) }
        for index in 5..<7 { #expect(falloffs[index] > falloffs[index + 1]) }
        #expect(falloffs[3] == falloffs[5])
        #expect(falloffs[3] > 0.4 && falloffs[3] < 0.8)
        #expect(falloffs[0] == 0 && falloffs[8] == 0)
    }

    @Test func nothingGrowsWithoutAPointerOrForAPlanNotOnTheRail() {
        let marks = ticks(5)
        #expect(G.falloffs(of: marks, hovered: nil) == Array(repeating: 0, count: 5))
        #expect(G.falloffs(of: marks, hovered: 99) == Array(repeating: 0, count: 5))
    }

    @Test func widthsKeepTheCurrentPlanLongerAtEveryStep() {
        for falloff in stride(from: CGFloat(0), through: 1, by: 0.25) {
            #expect(G.width(isCurrent: true, falloff: falloff) > G.width(isCurrent: false, falloff: falloff))
        }
        #expect(G.thickness(falloff: 1) > G.thickness(falloff: 0))
    }

    @Test func falloffIsSmoothAndMonotonic() {
        var last: CGFloat = 1
        for distance in stride(from: CGFloat(0), through: 40, by: 1) {
            let value = G.falloff(distance: distance)
            #expect(value <= last && value >= 0 && value <= 1)
            last = value
        }
        #expect(G.falloff(distance: 0) == 1)
        #expect(G.falloff(distance: 40) == 0)
    }

    // MARK: Preview position

    @Test func thePreviewSitsLevelWithItsTickAndStaysInsideTheRoom() {
        // Level with the tick: the rail's header above the ticks column is added.
        #expect(G.previewTop(tickCenter: 100, previewHeight: 80, available: 600) == G.headerHeight + 100 - 40)
        // Kept below the top.
        #expect(G.previewTop(tickCenter: 2, previewHeight: 80, available: 600) == 0)
        // Kept above the bottom.
        #expect(G.previewTop(tickCenter: 590, previewHeight: 80, available: 600) == 520)
        // Taller than the room: the top wins.
        #expect(G.previewTop(tickCenter: 20, previewHeight: 700, available: 600) == 0)
        // A rail centred lower in its room carries its previews down with it.
        #expect(G.previewTop(tickCenter: 100, previewHeight: 80, available: 600, railTop: 150) == 150 + G.headerHeight + 100 - 40)
    }

    /// The ticks sit at the middle of the room, and under the overview button's room when they fill it.
    @Test func theRailSitsAtTheMiddleOfItsRoom() {
        let ticks: CGFloat = 200
        let top = G.railTop(ticksHeight: ticks, room: 600)
        let drawnTop = top + G.headerHeight
        let drawnBottom = top + G.headerHeight + ticks
        #expect(abs((drawnTop + drawnBottom) / 2 - 300) <= 0.5)
        #expect(G.railTop(ticksHeight: 600, room: 600) == 0)
    }

    // MARK: Preview text

    private func entry(_ plan: PlanPreview) throws -> NewCoursePlanEntry {
        let layout = F.layout([plan])
        return try #require(layout.entriesInOrder.first)
    }

    private func preview(_ plan: PlanPreview) throws -> NewCourseRailPreview {
        NewCourseRailPreview(entry: try entry(plan))
    }

    @Test func aDatedPlanShowsItsTitleTimeAndFirstNoteLines() throws {
        let plan = F.plan(20, "Session 7 (Politics):\n  The state as an economic actor", start: "2026-10-27T10:15:00Z",
                          stop: "2026-10-27T12:00:00Z", topic: (3, "States"),
                          note: "Pick one case.\n\nRead both texts first.\nBring a question.\nA fourth line.", files: ["S7.pptx"])
        let preview = try preview(plan)
        #expect(preview.title == "Session 7 (Politics): The state as an economic actor")
        #expect(preview.when?.hasPrefix("10:15") == true)
        #expect(preview.when?.hasSuffix("· Oct 27") == true)
        #expect(preview.isNote)
        #expect(preview.lines == ["Pick one case.", "Read both texts first.", "Bring a question."])
    }

    @Test func withoutANoteItListsTheFileNames() throws {
        let plan = F.plan(21, "Lecture 8: Interest groups", start: "2026-11-03T10:15:00Z", stop: "2026-11-03T12:00:00Z",
                          files: ["L8 slides.pptx", "Olson 1965 excerpt.pdf"])
        let preview = try preview(plan)
        #expect(!preview.isNote)
        #expect(preview.lines == ["L8 slides", "Olson 1965 excerpt"])
    }

    @Test func manyFilesEndOnHowManyAreLeft() {
        let names = ["A.pdf", "B.pdf", "C.pdf", "D.pdf", "E.pdf"]
        #expect(NewCourseRailPreview.lines(note: "", files: names) == ["A", "B", "+ 3 more"])
        #expect(NewCourseRailPreview.lines(note: "", files: Array(names.prefix(3))) == ["A", "B", "C"])
        #expect(NewCourseRailPreview.lines(note: "  \n ", files: []).isEmpty)
    }

    @Test func fileNamesLoseOnlyAShortExtension() {
        #expect(NewCourseRailPreview.fileName("Slides week 2.pptx") == "Slides week 2")
        #expect(NewCourseRailPreview.fileName("Chapter 3. Trade and growth") == "Chapter 3. Trade and growth")
        #expect(NewCourseRailPreview.fileName("Notes") == "Notes")
        #expect(NewCourseRailPreview.fileName(".hidden") == ".hidden")
        #expect(NewCourseRailPreview.fileName("  Two   spaces.pdf ") == "Two spaces")
        // A purely numeric suffix is part of the name, as in the file rows.
        #expect(NewCourseRailPreview.fileName("Week 3.1") == "Week 3.1")
        #expect(NewCourseRailPreview.fileName("Notes v2.10") == "Notes v2.10")
    }

    @Test func undatedUntitledAndAddressOnlyPlansStillPreview() throws {
        let untitled = try preview(F.plan(30, "", files: ["Exam 2024.pdf"]))
        #expect(untitled.title == "Untitled plan")
        #expect(untitled.when == nil)
        #expect(untitled.lines == ["Exam 2024"])

        // A note that is only a web address is a link row on the list, so it adds no preview line.
        let link = try preview(F.plan(31, "Video lectures", note: "https://example.itslearning.com/videos/one"))
        #expect(link.title == "Video lectures")
        #expect(link.lines.isEmpty)
    }

    @Test func anAllDayPlanShowsItsDateOnly() throws {
        let plan = F.plan(13, "Reading day", start: "2026-09-22T00:01:00Z", stop: "2026-09-22T23:59:00Z", topic: (1, "Markets"))
        #expect(try preview(plan).when == "Sep 22")
    }
}
