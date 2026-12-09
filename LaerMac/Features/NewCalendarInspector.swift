import AppKit
import LaerCore
import SwiftUI

struct NewCalendarInspector: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focusedFile: String?
    @State private var openedFileID: String?
    @State private var contentHeight: CGFloat?
    @State private var eventMenuHovered = false

    let event: ScheduleBlock?
    let task: StudyTask?
    let now: Date
    let findTask: (StudyTask) -> Void
    var showsEventActions = false
    var usesEventCard = false

    private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }
    private var format: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    var body: some View {
        let presentation = event.map { NewCalendarEventPresentation($0, model: model) }
        let courseID = presentation?.course.courseId
        let isCard = usesEventCard && presentation != nil
        VStack(spacing: 0) {
            ScrollView {
                // Overlaid, so the outgoing and incoming details crossfade in place instead of stacking.
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 14) {
                        if let presentation {
                            eventDetails(presentation)
                        } else if let task {
                            taskDetails(task)
                        } else {
                            agenda
                        }
                    }
                    .padding(.horizontal, isCard ? NewUITokens.spacing : 4)
                    .padding(.vertical, isCard ? NewUITokens.spacing : 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(event?.id ?? task.map { "task/\($0.id)" })
                    .transition(.opacity.combined(with: .offset(y: 4)))
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    if isCard { contentHeight = $0 }
                }
            }
            .frame(maxHeight: isCard ? contentHeight : nil)
            if showsEventActions, let presentation {
                Rectangle().fill(tokens.hairline).frame(height: 0.5)
                eventActions(presentation)
                    .padding(.top, 8)
            }
        }
        .background {
            if isCard { tokens.cardBackground(radius: NewUITokens.lectureRadius) }
        }
        .foregroundStyle(tokens.text)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Calendar details")
        .task(id: courseID) {
            if let courseID { await model.loadPlans(courseId: courseID) }
        }
        .onChange(of: model.viewerItem?.id) { previous, current in
            guard current == nil, openedFileID == previous else { return }
            focusedFile = previous
            openedFileID = nil
        }
    }

    @ViewBuilder private func eventDetails(_ presentation: NewCalendarEventPresentation) -> some View {
        let block = presentation.block
        let lecture = NewHomeLecture(
            courseTitle: presentation.course.heading, courseId: presentation.course.courseId,
            plan: presentation.plan, event: block.event, room: presentation.course.room
        )
        let course = presentation.course.courseId.flatMap { id in model.courses.first { $0.id == id } }
        let exactTime = presentation.exactTime(calendar: calendar, locale: locale)
        let timing = eventTime(lecture, isAllDay: block.isAllDay) ?? exactTime
        HStack(alignment: .center, spacing: 8) {
            Label(timing, systemImage: presentation.symbol ?? Symbol.lecture)
                .font(NewUITokens.font(.secondary, .medium))
                .foregroundStyle(tokens.muted)
                .help(exactTime)
            Spacer(minLength: 0)
            // Personal events have no plan or course to open; the website is their one fallback.
            if !showsEventActions, presentation.symbol == Symbol.person, let url = model.site?.baseURL {
                moreMenu { OpenOnWebsiteItem(url: url) }
            }
        }
        if showsEventActions {
            heading(presentation.title)
        } else {
            eventTitle(presentation)
        }
        if let room = lecture.room {
            Label(room, systemImage: Symbol.room)
                .font(NewUITokens.font(.content))
                .foregroundStyle(tokens.muted)
        }
        let offersPlans = !showsEventActions && lecture.plan == nil && presentation.canOpenPlan
            && course.map { model.plansState[$0.id]?.phase != .loading } == true
        if let course, course.shortTitle != presentation.title || offersPlans {
            HStack(spacing: 6) {
                Circle().fill(tokens.courseColors(for: course.id).hue).frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                if offersPlans {
                    NewHomeTextLink(
                        label: String(localized: "Open plans for \(course.shortTitle)"),
                        help: String(localized: "Open the course’s plans")
                    ) {
                        navigation.openPlans(courseId: course.id)
                    } content: {
                        Text(course.shortTitle).font(NewUITokens.font(.content))
                    }
                } else {
                    Text(course.shortTitle).font(NewUITokens.font(.content))
                }
            }
        }
        if let description = lecture.description ?? block.event.eventDescription.map(PlainText.from)?.nonEmpty {
            Text(description)
                .font(NewUITokens.font(.content))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        if lecture.plan != nil, let courseID = lecture.courseId {
            planMaterials(lecture, courseID: courseID)
        } else if let course, presentation.canOpenPlan {
            switch model.plansState[course.id]?.phase {
            case .loading:
                Spinner()
            case .failed(let reason):
                Text(reason).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
            case .idle, nil:
                Text("No matching plan.").font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
            }
        }
    }

    private func eventActions(_ presentation: NewCalendarEventPresentation) -> some View {
        let course = model.courses.first { $0.id == presentation.course.courseId }
        // Calendar records have no website URL, so open the related page that itslearning supplied.
        let website = model.absoluteURL(presentation.plan?.url) ?? model.absoluteURL(course?.url) ?? model.site?.baseURL
        let copyTitle = presentation.course.room == nil
            ? String(localized: "Copy time") : String(localized: "Copy time and room")
        let copyTime = {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(presentation.timeAndRoom(calendar: calendar, locale: locale), forType: .string)
        }
        return HStack(spacing: 8) {
            if course == nil, website == nil {
                NewHomeIcon(symbol: Symbol.copy, title: copyTitle, action: copyTime)
            } else {
                moreMenu {
                    if let course {
                        Button { navigation.show(.course(course.id)) } label: {
                            Label("Open course", systemImage: Symbol.forward)
                        }
                    }
                    Button(action: copyTime) {
                        Label(copyTitle, systemImage: Symbol.copy)
                    }
                    if let website { OpenOnWebsiteItem(url: website) }
                }
            }
            Spacer(minLength: 0)
            if let course, presentation.canOpenPlan {
                let title: LocalizedStringKey = presentation.plan == nil ? "Course plans" : "Open plan"
                NewHomeButton(action: {
                    if let plan = presentation.plan {
                        navigation.open(plan, courseId: course.id)
                    } else {
                        navigation.openPlans(courseId: course.id)
                    }
                }) {
                    Label(title, systemImage: Symbol.arrowForward)
                        .font(NewUITokens.font(.menu, .semibold))
                        .padding(.horizontal, 6)
                        .frame(minHeight: 28)
                }
            }
        }
    }

    /// The ⋯ button of the event details, with the menu's items.
    private func moreMenu<Items: View>(@ViewBuilder _ items: () -> Items) -> some View {
        Menu {
            items()
        } label: {
            Image(systemName: Symbol.actions)
                .font(.system(size: 14, weight: .medium))
                .frame(width: Size.control, height: Size.control)
                .background(eventMenuHovered ? tokens.hover : .clear, in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .highlightOnHover { eventMenuHovered = $0 }
        .fixedSize()
        .accessibilityLabel("More event actions")
        .help("More event actions")
    }

    private func eventTitle(_ presentation: NewCalendarEventPresentation) -> some View {
        let title = presentation.title
        let courseID = presentation.course.courseId
        let plan = presentation.plan
        let label = plan == nil ? String(localized: "Open event: \(title)") : String(localized: "Open plan: \(title)")
        let help = plan == nil ? String(localized: "Open the calendar event") : String(localized: "Open the plan")
        return NewHomeTextLink(label: label, help: help, isHeader: true) {
            if let plan, let courseID {
                navigation.open(plan, courseId: courseID)
            } else {
                navigation.openCalendarEvent(presentation.block.event, courseId: courseID)
            }
        } content: {
            headingText(title)
        }
    }

    @ViewBuilder private func planMaterials(_ lecture: NewHomeLecture, courseID: Int) -> some View {
        let files = lecture.fileRows(in: navigation)
        if !files.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(files.enumerated()), id: \.offset) { index, row in
                    if index != 0 {
                        Rectangle().fill(tokens.hairline).frame(height: 0.5)
                            .padding(.horizontal, 10)
                    }
                    NewHomeLectureFile(
                        element: row.element, resource: row.resource, focusedFile: $focusedFile
                    ) {
                        if navigation.openPlanElement(row.element, courseId: courseID, plan: lecture.plan) != nil {
                            openedFileID = row.resource.id
                        }
                    }
                }
            }
            .padding(.horizontal, -10)
        } else if lecture.showsEmptyPlan {
            Text("No materials posted.").font(NewUITokens.font(.content)).foregroundStyle(tokens.muted)
        }
        if let brief = lecture.brief(
            enabled: model.briefs.isEnabled, workingPlanId: model.briefs.workingPlanId,
            generated: model.briefs.generated
        ) {
            NewHomeLectureBrief(brief: brief, isExpanded: false)
                .id(lecture.planKey)
        }
    }

    @ViewBuilder private func taskDetails(_ task: StudyTask) -> some View {
        if let date = realDate(task.deadline) {
            let completed = StudyDates.isCompleted(task)
            let overdue = !completed && date < now
            HStack(spacing: 5) {
                Image(systemName: completed ? Symbol.saved : Symbol.task)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(completed ? Color.success : overdue ? tokens.courseOverdue : tokens.muted)
                    .accessibilityHidden(true)
                Text(date.formatted(format.weekday(.wide).day().month(.abbreviated).hour().minute()))
                    .foregroundStyle(overdue ? tokens.courseOverdue : tokens.muted)
            }
            .font(NewUITokens.font(.secondary, overdue ? .semibold : .medium))
        }
        heading(task.title)
        if let subtitle = StudyDates.taskSubtitle(course: task.courseTitle, status: task.status) {
            Text(subtitle).font(NewUITokens.font(.content)).foregroundStyle(tokens.muted)
        }
        if case .unavailable = navigation.taskDestination(for: task) {
            Text("Task unavailable").font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
        } else {
            primary("Open task") { navigation.openTask(task, fromHome: true) }
        }
    }

    private var agenda: some View {
        let end = calendar.date(byAdding: .day, value: 14, to: now) ?? now
        let items = model.tasks.compactMap { task -> (task: StudyTask, date: Date)? in
            guard let date = realDate(task.deadline), date < end, !StudyDates.isCompleted(task) else { return nil }
            return (task, date)
        }
        let overdue = items.filter { $0.date < now }.sorted { ($0.date, $0.task.id) > ($1.date, $1.task.id) }
        let upcoming = items.filter { $0.date >= now }.sorted { ($0.date, $0.task.id) < ($1.date, $1.task.id) }
        return VStack(alignment: .leading, spacing: 10) {
            heading(String(localized: "What’s due"))
            if items.isEmpty {
                EmptyState(state: model.tasksState, empty: "Nothing due in the next two weeks.")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array((overdue + upcoming).enumerated()), id: \.element.task.id) { index, item in
                        if index != 0 {
                            Rectangle().fill(tokens.hairline).frame(height: 0.5)
                                .padding(.horizontal, 8)
                        }
                        agendaRow(item.task, date: item.date, overdue: item.date < now)
                    }
                }
                .padding(.horizontal, -8)
            }
        }
    }

    private func agendaRow(_ task: StudyTask, date: Date, overdue: Bool) -> some View {
        NewHomeButton(radius: 6, action: { findTask(task) }) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: Symbol.task)
                    .foregroundStyle(overdue ? tokens.courseOverdue : (task.courseId.map { tokens.courseColors(for: $0).hue } ?? tokens.muted))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title).font(NewUITokens.font(.content, .medium)).lineLimit(2)
                    Text(date.formatted(format.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                        .font(NewUITokens.font(.secondary, overdue ? .semibold : .regular))
                        .foregroundStyle(overdue ? tokens.courseOverdue : tokens.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
        }
        .help(task.title)
    }

    private func heading(_ title: String) -> some View {
        headingText(title)
            .accessibilityAddTraits(.isHeader)
            .help(title)
    }

    private func headingText(_ title: String) -> some View {
        Text(title)
            .font(NewUITokens.font(.title, .semibold))
            .lineLimit(4)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func primary(_ title: LocalizedStringKey, perform: @escaping () -> Void) -> some View {
        let focus = NewUITokens.FocusAppearance(
            ink: tokens.canvas, fill: tokens.canvas.opacity(0.18), pressedFill: tokens.canvas.opacity(0.26)
        )
        return NewHomeButton(radius: 8, focusAppearance: focus, action: perform) {
            Text(title)
                .font(NewUITokens.font(.menu, .semibold))
                .padding(.horizontal, 12)
                .frame(minHeight: 28)
        }
        .foregroundStyle(tokens.canvas)
        .background(tokens.text, in: .rect(cornerRadius: 8))
    }

    private func eventTime(_ lecture: NewHomeLecture, isAllDay: Bool) -> String? {
        if !isAllDay, let start = lecture.start, calendar.isDate(start, inSameDayAs: now),
           let time = lecture.time(now: now, calendar: calendar, locale: locale) {
            return time
        }
        return nil
    }
}
