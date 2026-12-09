import Testing
@testable import Laer

@MainActor
struct CourseMediaLoadTests {
    @Test func cancelledLoadNeverPublishesAFailure() {
        #expect(!CourseMediaView.canPublish(cancelled: true, current: true))
        #expect(!CourseMediaView.canPublish(cancelled: false, current: false))
        #expect(CourseMediaView.canPublish(cancelled: false, current: true))
    }
}
