import LaerCore
import SwiftUI

/// The student's courses where the lecture card sits, once no lecture is ahead. In the exams a student goes
/// straight to one course and stays there (`docs/users.md`), so Home leads there instead of standing empty.
struct NewHomeCourses: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale

    let courses: [Course]

    /// Only when every plan has been read and none is coming, and the week has been read too: while either is
    /// loading or failed, Home says that instead, so the courses never flash by before the next lecture.
    static func replacesLecture(plans: CollectionState, weekIsRead: Bool) -> Bool {
        plans.phase == .idle && plans.lastSuccess != nil && weekIsRead
    }

    var body: some View {
        let tokens = model.newUITokens(scheme: scheme)
        // The sidebar's initials, made from the same list so a course reads the same in both places.
        let badges = SidebarCourseInitials.make(for: model.courses, locale: locale)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(courses) { course in
                NewHomeButton(radius: Radius.m, action: { navigation.openPlans(courseId: course.courseId) }) {
                    HStack(spacing: Space.s12) {
                        if let badge = badges[course.id] { SidebarCourseBadgeView(badge: badge, courseID: course.id) }
                        Text(course.shortTitle)
                            .font(NewUITokens.font(.subheading, .medium))
                            .foregroundStyle(tokens.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, Space.s12)
                    .padding(.vertical, Space.s8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .help(course.displayTitle)
                .accessibilityLabel(String(localized: "Open plans for \(course.displayTitle)"))
                .accessibilityIdentifier("home.redesigned.course.\(course.courseId)")
            }
        }
        // The badges, not the rows' hover fill, start on the column's edge.
        .padding(.horizontal, -Space.s12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Courses")
    }
}
