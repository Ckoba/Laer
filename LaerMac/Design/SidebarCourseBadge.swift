import LaerCore
import SwiftUI

struct SidebarCourseBadge: View {
    let course: Course
    let isSelected: Bool

    private var monogram: String {
        guard let word = course.shortTitle.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first else { return "" }
        return word.prefix(1).uppercased() + word.dropFirst().prefix(1)
    }

    var body: some View {
        let colour = Color.course(course.courseId)
        Text(monogram)
            .font(Type.courseMonogram)
            .foregroundStyle(colour)
            .lineLimit(1)
            .frame(width: Size.courseMonogram, height: Size.courseMonogram)
            .background(Circle().fill(colour.opacity(isSelected ? 0.34 : 0.16)))
    }
}

struct SidebarCourseBadgeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    let badge: SidebarCourseInitials
    let courseID: Course.ID

    var body: some View {
        let tokens = model.newUITokens(scheme: colorScheme)
        Text(badge.text)
            .font(.system(size: badge.isCollision ? 9.5 : 11, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(tokens.sidebarCourseBadgeInk(for: courseID))
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .padding(.horizontal, Space.s2)
            .frame(width: Size.sidebarIconSlot, height: Size.sidebarIconSlot)
            .background(tokens.sidebarCourseBadgeFill(for: courseID),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}
