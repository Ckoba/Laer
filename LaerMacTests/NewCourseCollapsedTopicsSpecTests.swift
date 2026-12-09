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
        #expect(!NewCourseCollapsedTopics.key(courseId: 5).contains("."))
    }

    @Test func aLayoutFindsTheSectionOfAPlanAndTheTopicsThatCanFold() {
        let layout = F.layout()
        #expect(layout.section(containing: 20)?.topicKey == "t3")
        #expect(layout.section(containing: 1) == nil)
        #expect(layout.foldableKeys() == ["t1", "t2", "t3"])
    }
}
