import LaerCore
import SwiftUI

struct NewArchivePopover: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @State private var query = ""
    @State private var action = WriteAction()
    @State private var keyboardCourse: Course.ID?
    @State private var hoveredStar: Course.ID?
    @State private var starring: Course.ID?
    /// The list's own height, so the popover fits a short list and scrolls a long one.
    @State private var listHeight: CGFloat?
    private static let maxListHeight: CGFloat = 374

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        let groups = NewArchiveGroup.matching(model.account?.courses.archived ?? [], query: query)
        VStack(alignment: .leading, spacing: Space.s8) {
            Text("Archived courses")
                .font(Type.subheading)
                .accessibilityAddTraits(.isHeader)
            search(groups.flatMap(\.courses))
            if case .failed(let message) = action.phase { ErrorLine(message) }
            results(groups)
        }
        .padding(Space.s16)
        .frame(width: 374)
        .foregroundStyle(tokens.text)
    }

    private func results(_ groups: [NewArchiveGroup]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                // The same initials as the sidebar, worked out over all courses so collisions resolve alike.
                let badges = SidebarCourseInitials.make(for: model.account?.courses.all ?? [], locale: locale)
                // Not lazy: the popover's height follows the whole list.
                VStack(alignment: .leading, spacing: Space.s12) {
                    if groups.isEmpty {
                        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
                        Text(text.isEmpty ? "No archived courses or projects" : "No results for “\(text)”")
                            .font(Type.t13)
                            .foregroundStyle(tokens.muted)
                            .padding(.vertical, Space.s8)
                    }
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text(group.title)
                                .font(Type.caption.weight(.semibold))
                                .foregroundStyle(tokens.muted)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(group.courses) { course in
                                row(course, badge: badges[course.id])
                                    .id(course.id)
                                    .transition(.opacity)
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(listHeight ?? Self.maxListHeight, Self.maxListHeight))
            .onChange(of: keyboardCourse) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func search(_ courses: [Course]) -> some View {
        HStack(spacing: Space.s8) {
            Image(systemName: Symbol.search)
                .foregroundStyle(tokens.muted)
                .accessibilityHidden(true)
            NewHomeSearchField(
                text: $query, placeholder: String(localized: "Search courses and projects"),
                move: { step in
                    guard !courses.isEmpty else { return false }
                    let index = courses.firstIndex { $0.id == keyboardCourse } ?? (step > 0 ? -1 : courses.count)
                    keyboardCourse = courses[min(max(0, index + step), courses.count - 1)].id
                    return true
                },
                submit: {
                    if let course = courses.first(where: { $0.id == keyboardCourse }) { open(course) }
                },
                cancel: { navigation.isArchiveOpen = false }
            )
            .onChange(of: query) { keyboardCourse = nil }
            .frame(height: Size.control)
            if !query.isEmpty {
                NewHomeButton(action: { query = "" }) {
                    Image(systemName: Symbol.clearField)
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: GlyphSize.control))
                        .foregroundStyle(tokens.muted)
                        .frame(width: Size.controlSmall, height: Size.controlSmall)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .font(Type.t13)
        .padding(.horizontal, Space.s8)
        .background(tokens.tint, in: RoundedRectangle(cornerRadius: NewUITokens.controlRadius))
    }

    /// A row like the sidebar's, the one-line pitch of the source list.
    private static let rowHeight: CGFloat = 32

    private func open(_ course: Course) {
        navigation.isArchiveOpen = false
        navigation.show(.course(course.courseId))
    }

    private func row(_ course: Course, badge: SidebarCourseInitials?) -> some View {
        let isSelected = model.selection == .course(course.courseId)
        return HStack(spacing: Space.s4) {
            NewHomeButton(selected: isSelected, keyboardFocused: keyboardCourse == course.id, action: { open(course) }) {
                HStack(spacing: Space.s8) {
                    if let badge {
                        SidebarCourseBadgeView(badge: badge, courseID: course.id)
                    }
                    Text(course.shortTitle)
                        .font(Type.control)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .padding(.horizontal, Space.s6)
                .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
            }
            .help(course.displayTitle)
            .accessibilityLabel(course.displayTitle)
            .accessibilityIdentifier("archive.course.\(course.courseId)")
            let filled = starring == course.id
            let amber = filled || hoveredStar == course.id
            NewHomeButton(action: {
                if NewHomeInput.isPointer { starring = course.id }
                activate(course)
            }) {
                Image(systemName: filled ? Symbol.starFilled : Symbol.star)
                    .foregroundStyle(amber ? tokens.courseKindColor(.slides) : tokens.muted)
                    // One bounce marks the change; a replace transition on top would play twice.
                    .contentTransition(.identity)
                    .symbolEffect(.bounce, value: filled)
                    .symbolEffectsRemoved(reduceMotion)
                    .frame(width: Size.control, height: Size.control)
            }
            .highlightOnHover { over in
                if over { hoveredStar = course.id }
                else if hoveredStar == course.id { hoveredStar = nil }
            }
            .help("Make active")
            .accessibilityLabel("Make \(course.shortTitle) active")
            .disabled(action.isRunning)
        }
        // The hover fill reaches past the text, so badges line up with the title, field and group names.
        .padding(.horizontal, -Space.s6)
        .contextMenu {
            ActiveMenuItem(courseId: course.courseId, action: action) {
                await makeActive(course)
            }
        }
    }

    private func activate(_ course: Course) {
        let animation = NewHomeInput.pointerAnimation(
            Motion.base, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
        )
        Task { await makeActive(course, animation: animation) }
    }

    private func makeActive(_ course: Course, animation: Animation? = nil) async {
        await action.run { try await model.account?.courses.toggleActive(course, animation: animation) }
        if starring == course.id { starring = nil }
    }
}
