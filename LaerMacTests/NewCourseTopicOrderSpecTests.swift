import Foundation
import LaerCore
import Testing
@testable import Laer

/// Real courses file plans under topics that overlap in time (a recurring "Exercise classes" topic beside
/// lecture topics) and often hold one plan that spans the whole term. Synthetic names and dates in that shape.
@Suite struct NewCourseTopicOrderSpecTests {
    typealias F = CoursePlanFixture

    /// "Now" is 24 Oct 2026. Topic 2 recurs through the term between the lecture topics 1 and 3, and plan
    /// 90 is a term-long plan that starts in August and ends in December.
    private static var overlapping: [PlanPreview] {
        [
            F.plan(90, "Term plan", start: "2026-08-24T22:01:00Z", stop: "2026-12-31T22:59:00Z", topic: (4, "Course-wide")),
            F.plan(10, "Lecture 1", start: "2026-09-01T08:00:00Z", stop: "2026-09-01T10:00:00Z", topic: (1, "Introduction")),
            F.plan(20, "Exercise 1", start: "2026-09-08T08:00:00Z", stop: "2026-09-08T10:00:00Z", topic: (2, "Exercise classes")),
            F.plan(11, "Lecture 2", start: "2026-09-15T08:00:00Z", stop: "2026-09-15T10:00:00Z", topic: (1, "Introduction")),
            F.plan(30, "Lecture 3", start: "2026-10-06T08:00:00Z", stop: "2026-10-06T10:00:00Z", topic: (3, "Methods")),
            F.plan(21, "Exercise 2", start: "2026-10-13T08:00:00Z", stop: "2026-10-13T10:00:00Z", topic: (2, "Exercise classes")),
            F.plan(31, "Lecture 4", start: "2026-10-27T08:00:00Z", stop: "2026-10-27T10:00:00Z", topic: (3, "Methods")),
            F.plan(22, "Exercise 3", start: "2026-11-03T08:00:00Z", stop: "2026-11-03T10:00:00Z", topic: (2, "Exercise classes")),
            F.plan(32, "Lecture 5", start: "2026-11-10T08:00:00Z", stop: "2026-11-10T10:00:00Z", topic: (3, "Methods")),
        ]
    }

    @Test func overlappingTopicsNeverRunBackwardsAcrossTheList() {
        let layout = F.layout(Self.overlapping)
        let starts = layout.sections.flatMap(\.entries).compactMap(\.plan.start)
        #expect(starts == starts.sorted(), "\(layout.sections.map { "\($0.name ?? "-") \($0.range ?? "")" })")
        for section in layout.sections {
            let own = section.entries.compactMap(\.plan.start)
            #expect(own == own.sorted())
        }
        // Each header's span ends before the next header's begins.
        let spans = layout.sections.map { $0.entries.compactMap(\.plan.start) }
        for (before, after) in zip(spans, spans.dropFirst()) {
            #expect(before.max()! <= after.min()!)
        }
    }

    @Test func aTopicThatComesBackAfterAnotherGetsAnotherSectionNamedTheSame() {
        let layout = F.layout(Self.overlapping)
        #expect(layout.sections.map(\.name) == [
            "Course-wide", "Introduction", "Exercise classes", "Introduction", "Methods", "Exercise classes", "Methods",
            "Exercise classes", "Methods",
        ])
        // Every section of one topic shares its topic key, and folds under its own id.
        #expect(Set(layout.sections.map(\.id)).count == layout.sections.count)
        #expect(layout.sections.filter { $0.name == "Methods" }.map(\.topicKey) == ["t3", "t3", "t3"])
    }

    @Test func aTermLongPlanHoldsNeitherTheNextPlanNorTheNowLine() {
        let layout = F.layout(Self.overlapping)
        #expect(layout.nextPlanID == 31)
        #expect(layout.entriesInOrder.first { $0.id == 90 }?.phase == .future)
        // The line sits above the first plan that is still to come, below the last one that is over.
        let methods = layout.sections.filter { $0.name == "Methods" }
        #expect(layout.now == .beforeSection(methods[1].id))
        #expect(layout.landingPlanID == 21)
    }

    @Test func theNowLineStillShowsWhenOnlyATermLongPlanComesFirst() {
        let plans = [
            F.plan(1, "Term plan", start: "2026-08-24T22:01:00Z", stop: "2026-12-31T22:59:00Z"),
            F.plan(2, "Done", start: "2026-09-01T08:00:00Z", stop: "2026-09-01T10:00:00Z"),
            F.plan(3, "Coming", start: "2026-10-27T08:00:00Z", stop: "2026-10-27T10:00:00Z"),
        ]
        let layout = F.layout(plans)
        #expect(layout.now == .beforeEntry(sectionID: layout.sections[0].id, index: 2))
        #expect(layout.nextPlanID == 3)
    }

    @Test func aTermLongPlanThatEndedIsPast() {
        let plans = [
            F.plan(1, "Block", start: "2026-08-24T22:01:00Z", stop: "2026-09-11T22:59:00Z"),
            F.plan(2, "Coming", start: "2026-10-27T08:00:00Z", stop: "2026-10-27T10:00:00Z"),
        ]
        let layout = F.layout(plans)
        #expect(layout.entriesInOrder.first { $0.id == 1 }?.phase == .past)
        #expect(layout.now == .beforeEntry(sectionID: layout.sections[0].id, index: 1))
    }

    @Test func plansOnTheSameStartInstantKeepTheOrderTheSiteGave() {
        let plans = [
            F.plan(2, "B", start: "2026-10-27T08:00:00Z", stop: "2026-10-27T10:00:00Z", topic: (1, "One")),
            F.plan(1, "A", start: "2026-10-27T08:00:00Z", stop: "2026-10-27T10:00:00Z", topic: (2, "Two")),
        ]
        #expect(F.layout(plans).entriesInOrder.map(\.id) == [2, 1])
    }
}
