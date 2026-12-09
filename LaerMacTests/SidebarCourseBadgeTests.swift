import Foundation
import LaerCore
import Testing
@testable import Laer

struct SidebarCourseBadgeTests {
    private let locale = Locale(identifier: "en")

    @Test(arguments: [
        ("Marine Biology II", "MB"),
        ("2026 History of Art", "HA"),
        ("Botany", "B"),
        ("日本 文学", "日文"),
        ("地理学", "地"),
        ("e\u{301}cologie marine", "ÉM"),
        ("", "–"),
        ("  ", "–")
    ])
    func initialsUseSignificantWordsAndGraphemes(title: String, expected: String) {
        let badges = SidebarCourseInitials.make(for: [Course(courseId: 1, title: title)], locale: locale)
        #expect(badges[1]?.text == expected)
        #expect(badges[1]?.isCollision == false)
    }

    @Test func collisionsUseTheFirstDistinguishingLetter() {
        let courses = [
            Course(courseId: 1, title: "Marine Biology"),
            Course(courseId: 2, title: "Marine Botany"),
            Course(courseId: 3, title: "River Ecology")
        ]

        let badges = SidebarCourseInitials.make(for: courses, locale: locale)
        #expect(badges[1] == SidebarCourseInitials(text: "MBI", isCollision: true))
        #expect(badges[2] == SidebarCourseInitials(text: "MBO", isCollision: true))
        #expect(badges[3] == SidebarCourseInitials(text: "RE", isCollision: false))
    }

    @Test func identicalInitialsAndSuffixesUseNumbersInTitleAndIDOrder() {
        let courses = [
            Course(courseId: 1, title: "Modern Biology, spring 26. Campus West"),
            Course(courseId: 3, title: "Marine Biology, spring 26. Campus East"),
            Course(courseId: 2, title: "Marine Biology, spring 26. Campus East")
        ]

        let badges = SidebarCourseInitials.make(for: courses, locale: locale)
        #expect(badges[2]?.text == "MB1")
        #expect(badges[3]?.text == "MB2")
        #expect(badges[1]?.text == "MB3")
        #expect(SidebarCourseInitials.make(for: courses.reversed(), locale: locale) == badges)
    }

    @Test func extendedBadgesKeepUnrelatedCourseInitialsDistinct() {
        let courses = [
            Course(courseId: 1, title: "Biology"),
            Course(courseId: 2, title: "Botany"),
            Course(courseId: 3, title: "Boreal Islands")
        ]

        let badges = SidebarCourseInitials.make(for: courses, locale: locale)
        #expect(badges[1]?.text == "BO")
        #expect(badges[2]?.text == "BT")
        #expect(badges[3]?.text == "BI")
    }
}
