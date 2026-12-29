import LaerCore
import SwiftUI

/// Home while no teaching is ahead, as in the exams: one course at a time, chosen for the student and changed with
/// one click. The card holds what they were reading at the page they stopped on, then come the few things they most
/// likely want next, the course's earlier exams and every lecture in the order taught. It stands where the lecture
/// and the empty week would.
struct NewHomeDesk: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale

    let content: Content
    let now: Date
    let width: CGFloat
    /// Home's narrow column beside the reader.
    let compact: Bool
    /// Off where the notification column already lists the posts.
    let showsPosts: Bool

    /// What Home worked out for this visit.
    struct Content {
        var courses: [Course]
        var course: Course
        var desk: StudyDesk
        /// The start of each exam's day, by course ID.
        var exams: [Int: Date]
        var positions: [String: StudyLog.Position]
        var opens: [RecentFile]
    }

    /// Home holds it, so Back finds the list as it was left.
    @Binding var showsAllSets: Bool

    /// Old exams come first in the last week, and whenever the student works through them.
    private var examsComeFirst: Bool {
        let week = calendar.date(byAdding: .day, value: 7, to: calendar.startOfDay(for: now)) ?? now
        return content.desk.isPractising
            || content.exams[content.course.courseId].map { $0 >= calendar.startOfDay(for: now) && $0 <= week } == true
    }
    /// Two columns of rows once each keeps room for a whole file name.
    private var columns: Int { width >= 720 ? 2 : 1 }
    /// Rows' text starts on the card's text, their fill a row's inset before it.
    private var inset: CGFloat { (compact ? Space.s16 : Space.pageEdge) - Space.rowInset }
    /// Beside an open reader the page would repeat it, and the files need the width.
    private var showsPage: Bool { model.reader.item == nil && width >= 520 }
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        let desk = content.desk
        VStack(alignment: .leading, spacing: compact ? Space.s16 : Space.s24) {
            VStack(alignment: .leading, spacing: Space.s24) {
                // The tabs' fill lies where the rows' fill does, so badges, title and lists share one edge.
                NewHomeDeskCourses(content: content, now: now, width: width - 2 * inset).padding(.horizontal, inset)
                NewHomeDeskHeader(content: content, now: now).padding(.horizontal, inset)
                card
            }
            if showsPosts, !posts.isEmpty {
                section(String(localized: "Updates"), posts, action: (String(localized: "Show all"), "home.desk.updates.all", {
                    model.navigation.show(.course(content.course.courseId), tab: .updates)
                })) { NewHomeDeskPost(post: $0, courseId: content.course.courseId, now: now) }
            }
            if examsComeFirst { examSets }
            if !desk.next.isEmpty {
                section(String(localized: "Continue with"), desk.next) {
                    NewHomeDeskSuggestion(suggestion: $0, content: content, now: now)
                }
            }
            if !examsComeFirst { examSets }
            if !desk.lectures.isEmpty {
                let days = heldDays(desk.lectures)
                let dayWidth = Self.dayWidth(Array(days.values))
                section(String(localized: "Lectures"), desk.lectures, readsDown: true) {
                    NewHomeDeskLecture(plan: $0, courseId: content.course.courseId, held: days[$0.planId], dayWidth: dayWidth)
                }
            } else if !desk.shelf.isEmpty {
                section(String(localized: "Resources"), desk.shelf, readsDown: true) {
                    NewHomeDeskShelfRow(resource: $0, courseId: content.course.courseId)
                }
            }
        }
        .frame(width: width, alignment: .leading)
        .environment(\.deskIsNarrow, compact)
        .onChange(of: content.course.courseId) { showsAllSets = false }
    }

    // MARK: Card

    @ViewBuilder private var card: some View {
        let desk = content.desk
        if let lecture {
            NewHomeLectureCard(
                lecture: lecture.shown, now: now, empty: (CollectionState(), ""), height: NewHomeColumnHeights.cardMinimum, compact: compact,
                resumed: content.opens.last { $0.id == lecture.file.id }, position: content.positions[lecture.file.id],
                pageWidth: min(240, (width * 0.28).rounded()), showsPage: showsPage
            )
        } else if desk.lectures.isEmpty, desk.shelf.isEmpty, desk.examSets.isEmpty {
            Text("No plans or files yet")
                .font(NewUITokens.font(.content))
                .foregroundStyle(tokens.muted)
                .padding(.horizontal, inset + Space.rowInset)
        }
    }

    /// The course is named above the card, so the card never says it.
    private var lecture: (shown: NewHomeLecture, file: StudyDesk.File)? {
        let id = content.course.courseId
        switch content.desk.lead {
        case .lecture(let plan, let file):
            return (NewHomeLecture(courseTitle: plan.topic?.name?.nonEmpty ?? "", courseId: id, plan: plan,
                                   event: nil, room: nil, isOver: true), file)
        case .files(let files, let current):
            var shown = NewHomeLecture(courseTitle: "", courseId: id, plan: nil, event: nil, room: nil, isOver: true)
            shown.loose = (NewMaterialFileRow.displayName(current.resource.title), files.map(\.resource))
            return (shown, current)
        case nil: return nil
        }
    }

    // MARK: Lists

    private func heldDays(_ plans: [PlanPreview]) -> [Int: String] {
        Dictionary(plans.compactMap { plan in
            plan.heldAt.map {
                (plan.planId, NewCoursePlanTime.day($0, month: .abbreviated, now: now, calendar: calendar, locale: locale))
            }
        }) { first, _ in first }
    }

    /// The widest day of the list as drawn, so every name starts on one line in any language; 0 with no dates.
    private static func dayWidth(_ days: [String]) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: TypeScale.caption, weight: .regular)
        return (days.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0).rounded(.up)
    }

    private typealias HeaderAction = (title: String, identifier: String, run: () -> Void)

    private func section<Item: Identifiable>(
        _ title: String, _ items: [Item], readsDown: Bool = false, action: HeaderAction? = nil,
        @ViewBuilder row: @escaping (Item) -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            header(title, action: action)
            grid(items, readsDown: readsDown, row: row)
        }
        .padding(.horizontal, inset)
        .accessibilityElement(children: .contain)
    }

    /// A heading, with any quiet action at the end of its line, where it stays put as the list under it changes.
    private func header(_ title: String, action: HeaderAction?) -> some View {
        HStack(spacing: 0) {
            Text(title)
                .font(NewUITokens.font(.body, .semibold))
                .foregroundStyle(tokens.text)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, Space.rowInset)
                .frame(height: Size.listRowCompact)
            if let action {
                Spacer(minLength: Space.s8)
                NewHomeButton(radius: Radius.m, action: action.run) {
                    Text(action.title)
                        .font(NewUITokens.font(.control))
                        .foregroundStyle(tokens.muted)
                        .padding(.horizontal, Space.rowInset)
                        .frame(height: Size.controlSmall)
                }
                .accessibilityIdentifier(action.identifier)
            }
        }
    }

    /// Rows read across, best first; a list in order, such as the lectures, reads down each column.
    private func grid<Item: Identifiable>(
        _ items: [Item], readsDown: Bool = false, @ViewBuilder row: @escaping (Item) -> some View
    ) -> some View {
        let rows = max((items.count + columns - 1) / columns, 1)
        let lines = readsDown ? columns : rows, length = readsDown ? rows : columns
        // The outer stack holds whole columns or whole rows, so Tab and VoiceOver go the way the eye does.
        let outer = readsDown ? AnyLayout(HStackLayout(alignment: .top, spacing: Space.s12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
        let inner = readsDown ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Space.s12))
        return outer {
            ForEach(0..<lines, id: \.self) { line in
                inner {
                    ForEach(Array(items.dropFirst(line * length).prefix(length))) { row($0).frame(maxWidth: .infinity) }
                    if !readsDown, items.count - line * length < length { Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        // Between one column and two the rows change places at once; sliding, they would cross each other.
        .animation(nil, value: columns)
    }

    @ViewBuilder private var examSets: some View {
        let sets = content.desk.examSets, few = columns == 2 ? 6 : 4
        if !sets.isEmpty {
            let toggle: HeaderAction = (
                showsAllSets ? String(localized: "Show fewer") : String(localized: "Show all \(sets.count)"),
                "home.desk.exams.all", { showsAllSets.toggle() }
            )
            section(String(localized: "Earlier exams"), showsAllSets ? sets : Array(sets.prefix(few)),
                    action: sets.count > few ? toggle : nil) {
                NewHomeDeskExamSet(set: $0, courseId: content.course.courseId)
            }
        }
    }

    /// What teachers wrote in this course over the last week: rare in the exams, and worth reading first.
    private var posts: [CourseUpdate] {
        let since = calendar.date(byAdding: .weekOfYear, value: -1, to: now) ?? now
        return (model.account?.content.updates[content.course.courseId] ?? [])
            .filter { ($0.published ?? .distantPast) > since && $0.lightBulletin?.text?.nonEmpty != nil }
            .sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
            .prefix(2).map { $0 }
    }
}

private extension EnvironmentValues {
    /// The desk stands in the narrow column beside the reader, where a file's name takes a second line.
    @Entry var deskIsNarrow = false
}

/// The courses, the chosen one filled. Exams are soonest first.
private struct NewHomeDeskCourses: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let content: NewHomeDesk.Content
    let now: Date
    let width: CGFloat

    private static let height: CGFloat = 36
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    /// The names show where all of them fit whole. Cut short they would say no more than the initials do, and the
    /// chosen course's full name stands right under the tabs.
    private var showsNames: Bool {
        func measure(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)]).width.rounded(.up)
        }
        let tabs = content.courses.map { course in
            let day = content.exams[course.courseId].map { measure(dayAndCountdown($0), TypeScale.caption, .regular) } ?? 0
            return max(measure(course.shortTitle, TypeScale.control, .medium), day) + Size.controlSmall + Space.s8 + 2 * Space.rowInset + 1
        }
        return tabs.reduce(0, +) + Space.s4 * CGFloat(max(tabs.count - 1, 0)) <= width
    }

    var body: some View {
        let named = showsNames
        let badges = SidebarCourseInitials.make(for: model.account?.courses.active ?? [], locale: locale)
        let chosen = content.course.courseId
        ScrollView(named ? [] : .horizontal) {
            HStack(spacing: Space.s4) {
                ForEach(content.courses) { course in
                    let selected = course.courseId == chosen
                    NewHomeButton(selected: selected, selectionIsPill: true, radius: Radius.m, action: { choose(course) }) {
                        tab(course, badge: badges[course.id], named: named, selected: selected)
                    }
                    .segmentPillAnchor(selected)
                    .help(help(course))
                    .accessibilityLabel(help(course))
                    .accessibilityIdentifier("home.desk.course.\(course.courseId)")
                }
            }
            .segmentPill(selection: chosen) {
                RoundedRectangle(cornerRadius: Radius.m, style: .continuous).fill(tokens.selection)
            }
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.height)
        .accessibilityElement(children: .contain)
    }

    private func choose(_ course: Course) {
        SegmentSlide.change(reduceMotion: reduceMotion) { model.account?.study.coursePick = (course.courseId, Date()) }
    }

    private func tab(_ course: Course, badge: SidebarCourseInitials?, named: Bool, selected: Bool) -> some View {
        HStack(spacing: Space.s8) {
            if let badge { SidebarCourseBadgeView(badge: badge, courseID: course.id) }
            if named {
                VStack(alignment: .leading, spacing: 0) {
                    Text(course.shortTitle)
                        .font(NewUITokens.font(.control, .medium))
                        .foregroundStyle(selected ? tokens.text : tokens.muted)
                    if let exam = content.exams[course.courseId] { examDay(dayAndCountdown(exam), selected: selected) }
                }
            } else if let exam = content.exams[course.courseId] {
                // The narrow column beside the reader has room for the countdown only.
                examDay(width < 520 ? left(until: exam) ?? date(exam) : dayAndCountdown(exam), selected: selected)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, Space.rowInset)
        .frame(height: Self.height)
    }

    private func examDay(_ text: String, selected: Bool) -> some View {
        Text(text)
            .font(NewUITokens.font(.caption))
            .monospacedDigit()
            .foregroundStyle(selected ? tokens.text : tokens.muted)
    }

    /// "31 Dec · in 9 days", or the day alone once it is over.
    private func dayAndCountdown(_ exam: Date) -> String {
        [date(exam), left(until: exam)].compactMap { $0 }.joined(separator: " · ")
    }

    private func date(_ exam: Date) -> String {
        exam.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .day().month(.abbreviated).namingYear(of: exam, now: now, calendar: calendar))
    }

    /// "today", "tomorrow", "in 21 days"; nil once it is over.
    private func left(until exam: Date) -> String? {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: exam).day ?? 0
        return days < 0 ? nil : NewHomeDateStamp.relative(days: days, context: .middleOfSentence, locale: locale)
    }

    private func help(_ course: Course) -> String {
        guard let exam = content.exams[course.courseId] else { return course.displayTitle }
        return String(localized: "\(course.displayTitle), exam \(date(exam))")
    }
}

/// The chosen course by its full name, and the ways into all of it. The one that not every course has comes last,
/// so the others keep their place from course to course.
private struct NewHomeDeskHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.calendar) private var calendar

    let content: NewHomeDesk.Content
    let now: Date
    @State private var setsDate = false

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        let id = content.course.courseId
        VStack(alignment: .leading, spacing: Space.s4) {
            Text(content.course.shortTitle)
                .font(NewUITokens.font(.title, .semibold))
                .foregroundStyle(tokens.text)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .help(content.course.displayTitle)
                .accessibilityLabel(content.course.displayTitle)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, Space.rowInset)
            // The column beside a file can be narrower than the row: what does not fit goes on a second line.
            FlowTokens(spacing: 0) {
                link(String(localized: "Plans"), Symbol.plans, id: "plans") { model.navigation.openPlans(courseId: id) }
                link(String(localized: "Resources"), Symbol.folder, id: "resources") {
                    model.navigation.openResources(courseId: id)
                }
                link(String(localized: "Exam date"), Symbol.plan, id: "examDate", selected: setsDate) {
                    // Working on a course's date is choosing it: a new date must not move the page to another course.
                    model.account?.study.coursePick = (id, Date())
                    setsDate.toggle()
                }
                    .popover(isPresented: $setsDate, arrowEdge: .bottom) { datePopover }
                if let guide = content.desk.guide {
                    link(String(localized: "Syllabus"), Symbol.file(fileName: guide.resource.title), id: "guide",
                         selected: model.reader.item?.id == guide.id) {
                        model.navigation.openStudyFile(guide.resource, courseId: id)
                    }
                    .help(guide.resource.title)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func link(_ title: String, _ symbol: String, id: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        NewHomeButton(selected: selected, radius: Radius.m, action: action) {
            HStack(spacing: Space.s6) {
                Image(systemName: symbol).font(.system(size: GlyphSize.control, weight: .medium))
                Text(title).font(NewUITokens.font(.control)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(tokens.muted)
            .padding(.horizontal, Space.rowInset)
            .frame(height: Size.control)
        }
        .accessibilityIdentifier("home.desk.\(id)")
    }

    private var datePopover: some View {
        NewHomeDeskDatePopover(
            course: content.course, exam: content.exams[content.course.courseId], now: now, isUnsaved: model.account?.study.saveFailed == true,
            openPlan: model.account?.school.examPlan.fileURL == nil ? nil : {
                setsDate = false
                model.openExamPlan(page: model.account?.school.examPlan.matches.first { $0.courseId == content.course.courseId }?.pages.first)
            }
        ) { date in
            model.account?.study.setExamDay(date, courseId: content.course.courseId, calendar: calendar)
            // Written at once, so a date that could not be removed keeps the popover open to say so.
            model.account?.study.flush()
            if date == nil, model.account?.study.saveFailed != true { setsDate = false }
        }
        .task { await model.account?.school.loadExamPlan(using: model) }
    }
}

struct NewHomeDeskDatePopover: View {
    @Environment(\.colorScheme) private var scheme
    let course: Course
    let exam: Date?
    let now: Date
    var isUnsaved = false
    /// Opens the saved exam plan where it names this course, to read the date from; nil when none is saved.
    var openPlan: (() -> Void)?
    let set: (Date?) -> Void

    /// The date was asked to go. If that could not be saved, it can be asked again.
    @State private var isRemoving = false

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        let canRemove = exam != nil || (isRemoving && isUnsaved)
        VStack(alignment: .leading, spacing: Space.s12) {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("Exam date")
                    .font(NewUITokens.font(.body, .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(course.shortTitle)
                    .font(NewUITokens.font(.caption))
                    .foregroundStyle(tokens.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("itslearning doesn’t give this date, so you add it yourself.")
                .font(NewUITokens.font(.caption))
                .foregroundStyle(tokens.muted)
                .fixedSize(horizontal: false, vertical: true)
            MonthDayPicker(title: String(localized: "Exam date"), day: exam, now: now, set: set)
            if isUnsaved {
                Text("The date couldn’t be saved on this Mac.")
                    .font(NewUITokens.font(.caption))
                    .foregroundStyle(tokens.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("home.desk.examDate.unsaved")
            }
            if openPlan != nil || canRemove {
                VStack(alignment: .leading, spacing: 0) {
                    if let openPlan { action("Open exam plan", identifier: "plan", perform: openPlan) }
                    if canRemove {
                        action("Remove date", identifier: "remove") {
                            isRemoving = true
                            set(nil)
                        }
                    }
                }
            }
        }
        .frame(width: MonthDayPicker.width, alignment: .leading)
        .padding(Space.s16)
    }

    private func action(_ title: LocalizedStringKey, identifier: String, perform: @escaping () -> Void) -> some View {
        NewHomeButton(radius: Radius.m, action: perform) {
            Text(title)
                .font(NewUITokens.font(.control))
                .foregroundStyle(NewUITokens(scheme: scheme).muted)
                .padding(.horizontal, Space.rowInset)
                .frame(height: Size.control)
        }
        .padding(.leading, -Space.rowInset)
        .accessibilityIdentifier("home.desk.examDate.\(identifier)")
    }
}

/// One thing the student may want next: what it is, and in a few words why it is here.
private struct NewHomeDeskSuggestion: View {
    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    let suggestion: StudyDesk.Suggestion
    let content: NewHomeDesk.Content
    let now: Date

    var body: some View {
        switch suggestion.target {
        case .file(let file):
            NewHomeDeskRow(title: NewMaterialFileRow.displayName(file.resource.title), detail: reason, fileName: file.resource.title,
                           selected: model.reader.item?.id == file.id, identifier: "home.desk.next.\(file.id)") {
                if let plan = file.plan, let element = file.planElement {
                    model.navigation.openPlanElement(element, courseId: suggestion.courseId, plan: plan)
                } else {
                    model.navigation.openStudyFile(file.resource, courseId: suggestion.courseId)
                }
            }
        case .plan(let plan):
            NewHomeDeskRow(title: plan.rowTitle, detail: reason, symbol: Symbol.plans,
                           identifier: "home.desk.next.plan.\(plan.planId)") {
                model.navigation.open(plan, courseId: suggestion.courseId)
            }
        }
    }

    private var plan: PlanPreview? {
        switch suggestion.target {
        case .file(let file): file.plan
        case .plan(let plan): plan
        }
    }

    private var held: String? {
        (plan?.heldAt).map { NewCoursePlanTime.day($0, month: .wide, now: now, calendar: calendar, locale: locale) }
    }

    private var reason: String {
        switch suggestion.reason {
        case .ahead(let date):
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            let when = date.formatted(style.weekday(.wide).day().month(.wide).hour().minute().namingYear(of: date, now: now, calendar: calendar))
            guard suggestion.courseId != content.course.courseId,
                  let course = model.account?.courses.all.first(where: { $0.courseId == suggestion.courseId }) else { return when }
            return "\(course.shortTitle) · \(when)"
        case .unfinished(let page, let count):
            return place([String(localized: "Page \(page + 1) of \(count)"), subject])
        case .nextLecture: return place([NewCourseText.oneLine(plan?.topic?.name).nonEmpty, held])
        case .following, .often, .wholeCourse: return place([subject, held])
        }
    }

    private func place(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.joined(separator: " · ").nonEmpty ?? String(localized: "In Resources")
    }

    /// The lecture the file belongs to, without the words the file's own name already says: "Tides" for
    /// "Lecture 13.pdf" in "Lecture 13 - Tides".
    private var subject: String? {
        guard case .file(let file) = suggestion.target, let name = NewCourseText.oneLine(file.plan?.name).nonEmpty else { return nil }
        let said = file.title.words
        guard FileTitle.words(in: name).starts(with: said) else { return name }
        return FileTitle.rest(of: name, after: said.count) ?? name
    }
}

/// The row all of the desk's lists share: the card's own icon and name columns, with one quiet line under the name.
private struct NewHomeDeskRow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.deskIsNarrow) private var isNarrow

    let title: String
    let detail: String
    var fileName: String?
    var symbol: String?
    var selected = false
    /// A sentence rather than a name: it ends in the ellipsis.
    var isProse = false
    let identifier: String
    let open: () -> Void

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        NewHomeButton(selected: selected, radius: Radius.m, action: open) {
            HStack(alignment: .top, spacing: Space.s12) {
                Image(systemName: symbol ?? Symbol.file(fileName: fileName ?? ""))
                    .font(.system(size: GlyphSize.row))
                    .foregroundStyle(fileName.map { tokens.fileKindColor(fileName: $0) } ?? tokens.muted)
                    .frame(width: 20, height: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(NewUITokens.font(.body))
                        .foregroundStyle(tokens.text)
                        .truncationMode(isProse ? .tail : .middle)
                        .lineLimit(isNarrow && fileName != nil ? 2 : 1)
                    Text(detail)
                        .font(NewUITokens.font(.caption))
                        .monospacedDigit()
                        .foregroundStyle(tokens.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, Space.rowInset)
            .padding(.vertical, Space.s6)
            .frame(minHeight: Size.listRow)
        }
        .help(title)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityIdentifier(identifier)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An earlier exam, and its answers one click further along the same line.
private struct NewHomeDeskExamSet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    let set: StudyDesk.ExamSet
    let courseId: Int

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        HStack(spacing: Space.s4) {
            NewHomeDeskLine(title: NewMaterialFileRow.displayName(set.file.resource.title), detail: set.isAnswers ? String(localized: "Answers") : nil,
                            file: set.file.resource, hasNeighbour: set.answers != nil,
                            selected: model.reader.item?.id == set.file.id, identifier: "home.desk.exam.\(set.file.id)") {
                open(set.file)
            }
            if let answers = set.answers {
                NewHomeButton(selected: model.reader.item?.id == answers.id, radius: Radius.m, action: { open(answers) }) {
                    Text("Answers")
                        .font(NewUITokens.font(.control))
                        .foregroundStyle(tokens.muted)
                        .padding(.horizontal, Space.rowInset)
                        .frame(height: Size.listRowCompact + Space.s4)
                }
                .help(answers.resource.title)
                .accessibilityLabel("Answers to \(NewMaterialFileRow.displayName(set.file.resource.title))")
                .accessibilityIdentifier("home.desk.exam.\(answers.id)")
                .layoutPriority(1)
                Spacer(minLength: 0)
            }
        }
    }

    private func open(_ file: StudyDesk.File) { model.navigation.openStudyFile(file.resource, courseId: courseId) }
}

/// A lecture already held: the day it was given in a column of its own, as in Plans, and its name beside it.
private struct NewHomeDeskLecture: View {
    @Environment(AppModel.self) private var model

    let plan: PlanPreview
    let courseId: Int
    let held: String?
    let dayWidth: CGFloat

    var body: some View {
        NewHomeDeskLine(title: plan.rowTitle, day: (held, dayWidth), identifier: "home.desk.lecture.\(plan.planId)") {
            model.navigation.open(plan, courseId: courseId)
        }
    }
}

/// A folder or file at the top of the course's Resources, for a course that keeps nothing in its plans.
private struct NewHomeDeskShelfRow: View {
    @Environment(AppModel.self) private var model

    let resource: Resource
    let courseId: Int

    var body: some View {
        NewHomeDeskLine(title: resource.isFolder ? resource.title : NewMaterialFileRow.displayName(resource.title),
                        file: resource, selected: model.reader.item?.id == resource.id,
                        identifier: "home.desk.shelf.\(resource.id)") {
            model.navigation.openStudyFile(resource, courseId: courseId)
        }
    }
}

/// One line that opens something, with an icon where the kind of file matters.
private struct NewHomeDeskLine: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.deskIsNarrow) private var isNarrow

    let title: String
    /// The day before the name and the width of the list's day column.
    var day: (text: String?, width: CGFloat)?
    var detail: String?
    var file: Resource?
    /// Something of its own stands right beside it.
    var hasNeighbour = false
    var selected = false
    let identifier: String
    let open: () -> Void

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        let wraps = isNarrow && file != nil
        NewHomeButton(selected: selected, radius: Radius.m, action: open) {
            HStack(spacing: Space.s12) {
                if let file {
                    Image(systemName: Symbol.file(fileName: file.title, isFolder: file.isFolder))
                        .font(.system(size: GlyphSize.row))
                        .foregroundStyle(tokens.fileKindColor(fileName: file.title, isFolder: file.isFolder))
                        .frame(width: 20)
                        .accessibilityHidden(true)
                }
                if let day, day.width > 0 {
                    Text(day.text ?? "")
                        .font(NewUITokens.font(.caption))
                        .monospacedDigit()
                        .foregroundStyle(tokens.muted)
                        .fixedSize()
                        .frame(width: day.width, alignment: .leading)
                        .padding(.trailing, Space.s8)
                }
                Text(title)
                    .font(NewUITokens.font(.body))
                    .foregroundStyle(tokens.text)
                    .lineLimit(wraps ? 2 : 1)
                    .truncationMode(.middle)
                if let detail {
                    Text(detail)
                        .font(NewUITokens.font(.caption))
                        .monospacedDigit()
                        .foregroundStyle(tokens.muted)
                        .fixedSize()
                }
            }
            .padding(.horizontal, Space.rowInset)
            .padding(.vertical, wraps ? Space.s6 : 0)
            .frame(minHeight: Size.listRowCompact + Space.s4)
        }
        .help(title)
        .accessibilityLabel([title, day?.text, detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier(identifier)
        .frame(maxWidth: hasNeighbour ? nil : .infinity, alignment: .leading)
    }
}

private struct NewHomeDeskPost: View {
    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    let post: CourseUpdate
    let courseId: Int
    let now: Date

    var body: some View {
        let words = NewCourseText.oneLine(PlainText.from(post.lightBulletin?.text ?? ""))
        let when = post.published.map { NewHomeDateStamp.label($0, now: now, calendar: calendar, locale: locale) }
        NewHomeDeskRow(title: words, detail: [post.publishedBy?.fullName, when].compactMap { $0 }.joined(separator: " · "),
                       symbol: Symbol.announcements, isProse: true, identifier: "home.desk.post.\(post.id)") {
            model.navigation.openUpdate(post, courseId: courseId)
        }
    }
}

private extension PlanPreview {
    /// Teachers break long names over lines; a row has one.
    var rowTitle: String { NewCourseText.oneLine(name).nonEmpty ?? String(localized: "Untitled plan") }
}
