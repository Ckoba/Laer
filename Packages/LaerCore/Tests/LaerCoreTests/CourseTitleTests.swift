import Foundation
import Testing
@testable import LaerCore

@Suite struct ShortTitleTests {
    @Test(arguments: [
        ("Public Policy, spring 26.  City.", "Public Policy"),
        ("Survey of Students, autumn 2025", "Survey of Students"),
        ("Introduction (E24)", "Introduction (E24)"),
        ("Politics, Power and People", "Politics, Power and People"),
    ])
    func stripsOnlyTermSuffix(input: String, expected: String) {
        #expect(Course(courseId: 1, title: input).shortTitle == expected)
    }
}
