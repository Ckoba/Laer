import Foundation
import Testing
@testable import Laer

@Suite struct NewCourseCollapsedTopicsSpecTests {
    typealias F = CoursePlanFixture

    @Test func foldedTopicsRoundTripThroughTheirStoredText() {
        var stored = ""
        stored = NewCourseCollapsedTopics.toggling("t3", in: stored)
        stored = NewCourseCollapsedTopics.toggling("nthe markets", in: stored)
        #expect(NewCourseCollapsedTopics.decode(stored) == ["t3", "nthe markets"])
        stored = NewCourseCollapsedTopics.toggling("t3", in: stored)
        #expect(NewCourseCollapsedTopics.decode(stored) == ["nthe markets"])
        #expect(NewCourseCollapsedTopics.decode(NewCourseCollapsedTopics.expanding("nthe markets", in: stored)).isEmpty)
    }

    @Test func aLayoutFindsTheSectionOfAPlan() {
        let layout = F.layout()
        #expect(layout.section(containing: 20)?.topicKey == "t3")
        #expect(layout.section(containing: 1) == nil)
    }
}

extension NewCoursePlansLayout {
    /// The fold keys of sections a person can fold: only those under a header.
    func foldableKeys() -> Set<String> {
        Set(sections.filter { $0.name != nil }.map(\.foldKey))
    }
}
