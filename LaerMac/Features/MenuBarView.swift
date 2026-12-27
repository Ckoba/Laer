import AppKit
import LaerCore
import SwiftUI

/// The menu bar panel: the next two lectures, each opening to its readings. Everything it shows
/// is already in memory, so it draws complete at once; a stale refresh runs behind it.
struct MenuBarView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    #if DEBUG
    @Environment(\.menuBarBodyEvaluated) private var bodyEvaluated
    #endif
    @State private var expanded: Set<Int> = []
    @State private var hasShownLectures = false

    var body: some View {
        #if DEBUG
        let _ = bodyEvaluated?()
        #endif
        let lectures = model.upcomingLectures()
        VStack(alignment: .leading, spacing: 0) {
            header
            HeightLimit(height: Self.contentLimit) {
                ScrollView { content(lectures).padding(.horizontal, Space.s8) }
                    .scrollBounceBehavior(.basedOnSize)
            }
            footer
        }
        .frame(width: 340)
        .background(Color.chrome)
        .environment(model)
        .tint(Color.accent)
        .onAppear {
            model.menuBarOpened()
            // The soonest lecture opens to its readings the first time.
            if !hasShownLectures, let first = lectures.first {
                expanded = [first.id]
                hasShownLectures = true
            }
        }
    }

    /// What the smallest screen has room for beside the panel's header and footer.
    private static var contentLimit: CGFloat { (NSScreen.screens.map(\.visibleFrame.height).min() ?? 640) - 160 }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Next lectures")
                .font(Type.t13)
                .foregroundStyle(Color.text)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Space.s8)
            Text(Date().formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                .font(Type.t12)
                .foregroundStyle(Color.textMuted)
        }
        .padding(.horizontal, Space.s16)
        .padding(.top, Space.s12)
        .padding(.bottom, Space.s8)
    }

    @ViewBuilder private func content(_ lectures: [UpcomingLecture]) -> some View {
        switch model.authState {
        case .ready:
            if lectures.isEmpty {
                // Unknown is not zero: "none" only once the plans have been read.
                Group {
                    if model.activeCourses.isEmpty {
                        EmptyState(state: model.coursesState, empty: "No active courses")
                    } else {
                        EmptyState(state: model.upcomingPlansState, empty: "No upcoming lectures")
                    }
                }
                .padding(.horizontal, Space.s8)
            } else {
                VStack(spacing: Space.s8) {
                    ForEach(lectures) { lecture in
                        MenuLectureCard(
                            lecture: lecture,
                            isExpanded: expanded.contains(lecture.id),
                            toggle: { toggle(lecture.id) },
                            openLecture: { show { model.navigation.openMenuBarLecture(lecture) } },
                            openReading: { element in show { model.navigation.openMenuBarLecture(lecture, reading: element) } }
                        )
                    }
                }
            }
        default:
            EmptyLine("Sign in to Laer to see your lectures")
                .padding(Space.s8)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if !model.studyLinks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s4) {
                        ForEach(model.studyLinks) { link in
                            LinkIconButton(symbol: link.icon, label: link.title) { model.open(link) }
                                .help(link.title)
                        }
                    }
                }
                .padding(.horizontal, Space.s8)
                .padding(.top, Space.s8)
            }
            actions
        }
    }

    private var actions: some View {
        HStack(spacing: Space.s8) {
            TextButton("Open Laer") { show {} }
            Spacer(minLength: 0)
            TextButton("Quit") { NSApp.terminate(nil) }
        }
        .padding(.horizontal, Space.s12)
        .padding(.vertical, Space.s8)
        .padding(.top, Space.s4)
    }

    private func toggle(_ id: Int) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    /// Applies the change before the main window comes forward, so its first frame already shows it.
    private func show(_ change: () -> Void) {
        change()
        NSApp.windows.first { $0.className.contains("MenuBarExtra") && $0.isVisible }?.orderOut(nil)
        openWindow(id: "main")
        NSApp.activate()
    }
}

#if DEBUG
final class MenuBarBodyObserver: Equatable, Sendable {
    private let record: @MainActor @Sendable () -> Void

    init(_ record: @escaping @MainActor @Sendable () -> Void) {
        self.record = record
    }

    static func == (lhs: MenuBarBodyObserver, rhs: MenuBarBodyObserver) -> Bool { lhs === rhs }

    @MainActor func callAsFunction() { record() }
}

extension EnvironmentValues {
    @Entry var menuBarBodyEvaluated: MenuBarBodyObserver?
}
#endif

/// Its content's own height, up to a limit past which the content scrolls. Settled in one layout pass, so the
/// panel's first frame already has its size.
private struct HeightLimit: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: min(size.height, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct MenuLectureCard: View {
    @Environment(AppModel.self) private var model
    let lecture: UpcomingLecture
    let isExpanded: Bool
    let toggle: () -> Void
    let openLecture: () -> Void
    let openReading: (PlanPreview.Element) -> Void
    @State private var isHovering = false

    /// Concentric with the panel: its corner radius less the cards' inset from the panel's edge.
    private static let radius = Radius.panel - Space.s8

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: openLecture) { summary }
                .buttonStyle(FocusRingButtonStyle(cornerRadius: Self.radius))
                .focusEffectDisabled()
                .onHover { isHovering = $0 }
            if !lecture.readings.isEmpty {
                disclosure
                if isExpanded {
                    VStack(spacing: Space.s2) {
                        ForEach(lecture.readings) { element in
                            LectureReadingRow(element: element, courseId: lecture.course.courseId) { openReading(element) }
                        }
                    }
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s6)
                    .environment(\.rowSurface, .raised)
                }
            }
        }
        .background(ZStack { shape.fill(Color.raised); shape.fill(isHovering ? Color.hover : Color.clear) })
        .clipShape(shape)
        .motion(Motion.fast, value: isExpanded)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                Text(lecture.plan.name ?? "Untitled plan")
                    .font(Type.t15)
                    .foregroundStyle(Color.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let when = StudyDates.lecture(lecture.plan) {
                    Text(when)
                        .font(Type.t12.weight(.regular))
                        .foregroundStyle(Color.textMuted)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            HStack(spacing: Space.s6) {
                Circle()
                    .fill(Color.course(lecture.course.courseId))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(lecture.course.shortTitle).lineLimit(1)
            }
            .font(Type.t12.weight(.regular))
            .foregroundStyle(Color.textMuted)
        }
        .padding(.horizontal, Space.s12)
        .padding(.top, Space.s12)
        .padding(.bottom, lecture.readings.isEmpty ? Space.s12 : Space.s6)
        .contentShape(Rectangle())
    }

    private var disclosure: some View {
        Button(action: toggle) {
            HStack(spacing: Space.s4) {
                Image(systemName: Symbol.disclosure)
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: Size.iconSmall)
                Text(lecture.readings.count == 1 ? "1 reading" : "\(lecture.readings.count) readings")
                Spacer(minLength: 0)
            }
            .font(Type.t11)
            .foregroundStyle(Color.textMuted)
            .padding(.horizontal, Space.s12)
            .padding(.vertical, Space.s6)
            .contentShape(Rectangle())
        }
        .buttonStyle(FocusRingButtonStyle())
        .focusEffectDisabled()
        .accessibilityLabel(isExpanded ? "Hide readings" : "Show readings")
    }
}

/// A plan file with its saved or website-only state. Shared by the menu bar and Home.
struct LectureReadingRow: View {
    @Environment(AppModel.self) private var model
    let element: PlanPreview.Element
    let courseId: Int
    let action: () -> Void

    private var resource: Resource { Resource(planElement: element, courseId: courseId) }
    private var opensInApp: Bool { element.isResource != false }

    var body: some View {
        RowButton(action: action) {
            HStack(spacing: Space.s6) {
                Image(systemName: opensInApp ? Symbol.file(extension: (element.title.map { ($0 as NSString).pathExtension }).flatMap { $0.isEmpty ? nil : $0 }) : Symbol.link)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Color.textMuted)
                    .frame(width: Size.icon)
                    .accessibilityHidden(true)
                Text(element.title ?? "Material")
                    .font(Type.t13)
                    .foregroundStyle(Color.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: Space.s8)
                status
            }
        }
        .accessibilityElement(children: .combine)
        .contextMenu {
            MaterialActions(
                resource: resource, allowsSaving: opensInApp && model.downloadStates[resource.id] != .websiteOnly,
                openSaved: action, openUnsaved: action
            )
        }
    }

    @ViewBuilder private var status: some View {
        if model.downloadStates[resource.id] == .downloading {
            Spinner()
        } else if model.savedAssets[resource.id] != nil {
            SavedMark()
        } else if !opensInApp {
            WebsiteMark()
        }
    }
}
