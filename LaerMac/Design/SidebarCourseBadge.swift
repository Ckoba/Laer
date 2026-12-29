import LaerCore
import SwiftUI

struct SidebarCourseBadgeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    let badge: SidebarCourseInitials
    let courseID: Course.ID

    var body: some View {
        let tokens = model.newUITokens(scheme: colorScheme)
        Text(badge.text)
            .font(.system(size: badge.isCollision ? TypeScale.badgeCollision : TypeScale.micro, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(tokens.sidebarCourseBadgeInk(for: courseID))
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .padding(.horizontal, Space.s2)
            .frame(width: Size.sidebarIconSlot, height: Size.sidebarIconSlot)
            .background(tokens.sidebarCourseBadgeFill(for: courseID),
                        in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
            .accessibilityHidden(true)
    }
}
