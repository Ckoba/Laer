import AppKit
import Foundation
import LaerCore
import SwiftUI
import UniformTypeIdentifiers

struct NewHomeLecture {
    let courseTitle: String
    let courseId: Int?
    let plan: PlanPreview?
    let event: CalendarEvent?
    let room: String?
    /// Teaching has ended and Home shows this lecture again to be read: its date matters, its hour does not.
    var isOver = false
    /// Files outside every plan, shown in place of a lecture's: the one read last, named in the title, and its
    /// neighbours.
    var loose: (title: String, files: [Resource])?

    var title: String { loose?.title ?? plan?.name ?? event?.title ?? courseTitle }
    var files: [PlanPreview.Element] { loose?.files.map(PlanPreview.Element.init(file:)) ?? plan?.elements ?? [] }
    /// The teacher's description. Text columns such as a reading list are `readings`, shown as rows
    /// beside the files the way Plans shows them.
    var description: String? { plan?.planDescription.map(PlainText.tidied)?.nonEmpty }
    func readings(site: URL?) -> [NewCourseReading] {
        (plan?.columns ?? []).flatMap { NewCourseReading.rows(in: $0, site: site) }
    }
    var showsEmptyPlan: Bool { plan?.columns != nil && files.isEmpty && description == nil && readings(site: nil).isEmpty }

    var planKey: String? {
        guard let courseId else { return nil }
        if let file = loose?.title { return "\(courseId)/file/\(file)" }
        return plan.map { "\(courseId)/\($0.id)" }
    }

    /// The plan's files as they open.
    @MainActor
    func fileRows(in navigation: Navigation) -> [(element: PlanPreview.Element, resource: Resource)] {
        files.indices.compactMap { fileRow($0, in: navigation) }
    }

    /// One of `files` by its place among them, as `NewCoursePlanMaterials` names it.
    @MainActor
    func fileRow(_ index: Int, in navigation: Navigation) -> (element: PlanPreview.Element, resource: Resource)? {
        let files = files
        guard files.indices.contains(index) else { return nil }
        if let loose { return (files[index], loose.files[index]) }
        var resource = navigation.resource(for: files[index], courseId: courseId)
        resource.title = files[index].title ?? "Material"
        return (files[index], resource)
    }

    /// What to read and open, matched and ordered as Plans has it: a reading and its attached file are one row.
    func materials(site: URL?) -> NewCoursePlanMaterials {
        .make(readings: readings(site: site), files: files.map { NewCourseText.oneLine($0.title) },
              title: NewCourseText.oneLine(plan?.name), note: description ?? "")
    }

    var start: Date? { realDate(event?.fromDate) ?? realDate(plan?.start) ?? realDate(plan?.stop) }
    var end: Date? { event == nil ? realDate(plan?.stop) : realDate(event?.toDate) }

    struct Metadata: Equatable {
        let course: String
        let time: String?
        let room: String?
    }

    func metadata(now: Date, calendar: Calendar, locale: Locale) -> Metadata {
        Metadata(course: courseTitle, time: time(now: now, calendar: calendar, locale: locale), room: room)
    }

    func time(now: Date, calendar: Calendar, locale: Locale) -> String? {
        guard let start else { return nil }
        if isOver {
            return NewCoursePlanTime.day(start, month: .wide, now: now, calendar: calendar, locale: locale)
        }
        let end = end.flatMap { $0 > start ? $0 : nil }
        if let end, start <= now, now < end { return nil }

        if now < start, calendar.isDate(now, inSameDayAs: start) {
            let minutes = (start.timeIntervalSince(now) / 60).rounded(.up)
            let style = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes], width: .condensedAbbreviated)
            return Duration.seconds(minutes * 60).formatted(style.locale(locale))
        }

        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        // The weekday alone means the coming one, so further ahead, and for a day that is over, the date stands with it.
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: start)).day ?? 0
        func name(_ date: Date) -> String {
            (0..<7).contains(days) ? date.formatted(style.weekday(.wide)) : NewCalendarMonth.day(date, now: now, style: style, calendar: calendar)
        }
        let day = name(start)
        if isWholeDay(calendar) {
            // An all-day event ends at the midnight after its last day.
            guard event != nil, let last = end?.addingTimeInterval(-1), !calendar.isDate(last, inSameDayAs: start) else { return day }
            return "\(day)–\(name(last))"
        }
        let clock = style.hour().minute()
        let from = start.formatted(clock)
        guard let end else { return "\(day) \(from)" }
        let to = end.formatted(calendar.isDate(start, inSameDayAs: end) ? clock : clock.weekday(.wide))
        return "\(day) \(from)–\(to)"
    }

    /// It fills its day, so it has no hours to name.
    func isWholeDay(_ calendar: Calendar) -> Bool {
        if let event { return WeekSchedule.isAllDay(event, calendar: calendar) }
        return plan.map { NewCoursePlanZones.isWholeDay($0, in: calendar.timeZone) } ?? false
    }

    enum Brief: Equatable {
        case writing
        case ready(GeneratedBrief)
    }

    func brief(enabled: Bool, workingPlanId: Int?, generated: [Int: GeneratedBrief]) -> Brief? {
        guard enabled, let plan else { return nil }
        if let brief = generated[plan.id] { return .ready(brief) }
        return workingPlanId == plan.id ? .writing : nil
    }
}

struct NewHomeLectureCard: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @FocusState private var focusedFile: String?
    @State private var lastOpenedFile: NewHomeLectureMaterials.Opened?
    @State private var slideDirection = PeriodSlideDirection()
    @State private var scrollEdges = NewPaletteScrollEdges.Visibility()
    /// Set when the person opens the Brief; the next layout of the open Brief decides whether the card scrolls.
    @State private var pendingReveal: RevealRequest?

    private struct RevealRequest {
        let animation: Animation?
    }

    let lecture: NewHomeLecture?
    let now: Date
    let empty: (state: CollectionState, message: String)
    var briefInitiallyExpanded = false
    /// Set by the window's height only; the card's content never changes it.
    var height = NewUITokens.lectureHeight
    /// In Home's narrow column beside the reader: a smaller title and a tighter inset, so the title and
    /// the file names get the card's width rather than three lines of display type.
    var compact = false
    /// The file last read in this lecture, whose page stands at the card's trailing edge.
    var resumed: RecentFile?
    /// Where the student stopped in it.
    var position: StudyLog.Position?
    /// The most the page takes of the card's width, so file names keep theirs in a narrow window.
    var pageWidth: CGFloat = 240
    var showsPage = false
    @State private var cover: (url: URL, index: Int, page: CGImage)?
    @Environment(\.displayScale) private var displayScale

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var contentInset: CGFloat { compact ? Space.s16 : Self.contentInset }
    private static let contentInset = Space.pageEdge
    /// The page's room.
    private var coverSize: CGSize { CGSize(width: pageWidth, height: height - 2 * contentInset) }
    private var resumedFileURL: URL? {
        showsPage ? resumed.flatMap { model.account?.files.localFileURL(for: $0.id) } : nil
    }
    private var resumedPage: Int { position?.page ?? 0 }
    private struct CoverRequest: Equatable {
        let url: URL?
        let index: Int
    }
    private static let scrollSpace = "home.lecture.scroll"
    private static let briefTop = "home.lecture.brief.top"
    private static let cardEnd = "home.lecture.end"

    /// How far the opened Brief reaches past the card's edge, so it can be scrolled into view and no further.
    enum BriefReveal: Equatable {
        /// Its last line goes to the bottom edge, its heading is still in view.
        case bottom
        /// It is taller than the card: its heading goes to the top, the rest scrolls under the finger.
        case top
    }

    /// `top` and `bottom` are the Brief's edges in the card's viewport. Nothing moves when its end is already in view.
    static func briefReveal(top: CGFloat, bottom: CGFloat, viewport: CGFloat, inset: CGFloat) -> BriefReveal? {
        guard bottom > viewport - inset + 1 else { return nil }
        return bottom - top <= viewport - 2 * inset ? .bottom : .top
    }

    var body: some View {
        if let lecture {
            // Kept from the start when the file is on this Mac, so the words never rewrap as its page arrives.
            let coverRoom = resumedFileURL == nil ? 0 : coverSize.width + Space.s24
            // A newly chosen plan slides in from the side of time it lies on; the card stays.
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        card(lecture, proxy: proxy)
                        // The card's bottom inset, as a place to scroll the end of the Brief to.
                        Color.clear.frame(height: contentInset).id(Self.cardEnd)
                    }
                    .padding([.top, .horizontal], contentInset)
                    .padding(.trailing, coverRoom)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // What does not fit the fixed card scrolls inside it; its cut edge fades, as the search
                    // palette's does, so a line sliced by the card's edge reads as "more below".
                    .onGeometryChange(for: NewPaletteScrollEdges.Visibility.self) { [height] proxy in
                        let bounds = proxy.frame(in: .named(Self.scrollSpace))
                        return .init(top: bounds.minY < -3, bottom: bounds.maxY - contentInset > height + 2)
                    } action: { scrollEdges = $0 }
                }
                .coordinateSpace(name: Self.scrollSpace)
                .scrollIndicators(.automatic)
                .modifier(NewPaletteScrollEdges(edges: scrollEdges))
                .overlay(alignment: .topTrailing) {
                    if let resumed, let url = resumedFileURL,
                       let page = cover.flatMap({ $0.url == url && $0.index == resumedPage ? $0.page : nil })
                        ?? NewHomeResumeCover.ready(url, index: resumedPage) {
                        NewHomeResumeCover(file: resumed, page: page, size: coverSize)
                            .padding(contentInset)
                    }
                }
                .task(id: CoverRequest(url: resumedFileURL, index: resumedPage)) {
                    let index = resumedPage
                    guard let url = resumedFileURL,
                          let page = await NewHomeResumeCover.page(index, of: url, fitting: coverSize, scale: displayScale)
                    else { return }
                    cover = (url, index, page)
                }
                .pageSlide(.lecture, page: lecture.planKey ?? lecture.event.map { "event/\($0.eventId)" },
                           at: lecture.start, direction: slideDirection)
                .frame(height: height)
                .clipShape(RoundedRectangle(cornerRadius: NewUITokens.lectureRadius))
                .background(tokens.cardBackground(radius: NewUITokens.lectureRadius))
                .accessibilityIdentifier("home.redesigned.lecture")
                .onChange(of: model.reader.item?.id) { previous, current in
                    guard current == nil else { return }
                    let rows = Set(lecture.fileRows(in: navigation).map(\.resource.id))
                    if let target = NewHomeLectureMaterials.focus(afterClosing: previous, opened: lastOpenedFile, rows: rows) {
                        focusedFile = target
                    }
                    self.lastOpenedFile = nil
                }
            }
        } else if empty.state.phase != .idle || empty.state.lastSuccess == nil {
            EmptyState(state: empty.state, empty: empty.message, quietUnderSessionBanner: true)
        }
    }

    private func card(_ lecture: NewHomeLecture, proxy: ScrollViewProxy) -> some View {
        let brief = lecture.brief(
            enabled: model.briefs.isEnabled, workingPlanId: model.briefs.workingPlanId,
            generated: model.briefs.generated
        )
        let readings = lecture.readings(site: model.site?.baseURL)
        return VStack(alignment: .leading, spacing: 0) {
            // The course line belongs to the title: closer to it than to the description below.
            titleView(lecture)
                .padding(.bottom, Space.s4)
            metadataRow(lecture)
            if let description = lecture.description {
                Text(description)
                    .font(NewUITokens.font(.content))
                    .foregroundStyle(tokens.cardMuted)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: NewUITokens.proseMeasure, alignment: .leading)
                    .padding(.top, Space.s16)
            }
            if lecture.showsEmptyPlan {
                Text("No materials posted.")
                    .font(NewUITokens.font(.content))
                    .foregroundStyle(tokens.cardMuted)
                    .padding(.top, Space.s16)
            } else if let courseId = lecture.courseId, !lecture.files.isEmpty || !readings.isEmpty {
                NewHomeLectureMaterials(
                    lecture: lecture, courseId: courseId, focusedFile: $focusedFile,
                    note: { resource in resumed.flatMap { $0.id == resource.id ? resumedNote($0) : nil } },
                    opened: { lastOpenedFile = $0 }
                )
                    .padding(.top, Space.s12)
            }
            if let brief {
                NewHomeLectureBrief(brief: brief, isExpanded: briefInitiallyExpanded, scrollSpace: Self.scrollSpace) { animation in
                    pendingReveal = RevealRequest(animation: animation)
                } openLaidOut: { edges in
                    // With the space above it, which its scroll anchor holds too.
                    revealBrief(edges.lowerBound - Space.s12...edges.upperBound, proxy: proxy)
                }
                    // The inner id resets the Brief per lecture; the outer one is the scroll anchor for its top.
                    .id(lecture.planKey)
                    .padding(.top, Space.s12)
                    .id(Self.briefTop)
            }
        }
        .foregroundStyle(tokens.text)
    }

    /// Consume the request before scrolling. A tall Brief still extends beyond the viewport after the
    /// reveal, and subsequent manual scrolling must never move it back to the heading.
    private func revealBrief(_ edges: ClosedRange<CGFloat>, proxy: ScrollViewProxy) {
        guard let request = pendingReveal else { return }
        pendingReveal = nil
        guard let reveal = Self.briefReveal(
            top: edges.lowerBound, bottom: edges.upperBound, viewport: height, inset: contentInset
        ) else { return }
        NewHomeInput.animate(request.animation) {
            switch reveal {
            case .bottom: proxy.scrollTo(Self.cardEnd, anchor: .bottom)
            case .top: proxy.scrollTo(Self.briefTop, anchor: .top)
            }
        }
    }

    private func metadataRow(_ lecture: NewHomeLecture) -> some View {
        metadata(lecture)
            .font(NewUITokens.font(.content))
            .foregroundStyle(tokens.cardMuted)
            .lineLimit(1)
            .help(timeHelp(lecture))
            // The course link's 24 pt target, and no taller.
            .frame(minHeight: Size.controlSmall, alignment: .leading)
    }

    /// The title opens the lecture's plan, or its calendar event when there is no plan.
    @ViewBuilder private func titleView(_ lecture: NewHomeLecture) -> some View {
        // Material read again is there for its files: one smaller size, whether or not a page stands beside it.
        let title = EvenLines {
            Text(lecture.title)
                .font(NewUITokens.font(compact || lecture.isOver ? .heading : .title, .semibold))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let plan = lecture.plan, let courseId = lecture.courseId {
            NewHomeTextLink(
                label: String(localized: "Open plan: \(lecture.title)"),
                help: lecture.isOver ? lecture.title : String(localized: "Open the plan"), isHeader: true
            ) {
                navigation.open(plan, courseId: courseId)
            } content: { title }
        } else if lecture.loose != nil, let courseId = lecture.courseId {
            NewHomeTextLink(
                label: String(localized: "Show in Resources: \(lecture.title)"),
                help: String(localized: "Show in Resources"), isHeader: true
            ) {
                navigation.openResources(courseId: courseId)
            } content: { title }
        } else if let event = lecture.event {
            // With no plan, the title opens the event's plan if one matches, else the calendar, as the old Open event pill did.
            NewHomeTextLink(
                label: String(localized: "Open lecture: \(lecture.title)"),
                help: String(localized: "Open the lecture"), isHeader: true
            ) {
                Task { await navigation.openScheduledEvent(event, courseId: lecture.courseId) }
            } content: { title }
        } else {
            title
                .accessibilityAddTraits(.isHeader)
                .help(lecture.title)
        }
    }

    /// One line under the title. In a narrow column, a course that would be cut for the time and room gets a line of its own.
    @ViewBuilder private func metadata(_ lecture: NewHomeLecture) -> some View {
        let metadata = lecture.metadata(now: now, calendar: calendar, locale: locale)
        let newFiles = lecture.isOver ? 0 : model.newHomeMaterialCount(in: lecture.plan, courseId: lecture.courseId)
        let line = HStack(spacing: 4) {
            // No course: it is named by the chosen tab above the card.
            if !metadata.course.isEmpty { metadataCourse(lecture, name: metadata.course) }
            // Measured first: left to share the line evenly, the room is cut while the line has space.
            metadataWhen(metadata, newFiles: newFiles, separated: !metadata.course.isEmpty).layoutPriority(1)
        }
        if compact || newFiles > 0 || resumedFileURL != nil, !metadata.course.isEmpty, metadata.time != nil || metadata.room != nil {
            ViewThatFits(in: .horizontal) {
                line
                VStack(alignment: .leading, spacing: 0) {
                    metadataCourse(lecture, name: metadata.course)
                        .frame(minHeight: Size.controlSmall, alignment: .leading)
                    metadataWhen(metadata, newFiles: newFiles, separated: false)
                }
            }
        } else {
            line
        }
    }

    private func metadataCourse(_ lecture: NewHomeLecture, name: String) -> some View {
        let course = Text(name)
        return HStack(spacing: 4) {
            // The course name opens that course's Plans tab. Time and room stay plain text.
            // Only a course still in the list has a Plans tab to open.
            if let courseId = lecture.courseId, let listed = model.account?.courses.all.first(where: { $0.courseId == courseId }) {
                NewHomeTextLink(
                    label: String(localized: "Open plans for \(name)"),
                    // The full title, term included, since the card shows a short name that may be cut too.
                    help: String(localized: "Open plans for \(listed.displayTitle)")
                ) {
                    navigation.openPlans(courseId: courseId)
                } content: { course }
            } else {
                course
            }
        }
    }

    private func metadataWhen(_ metadata: NewHomeLecture.Metadata, newFiles: Int, separated: Bool) -> some View {
        HStack(spacing: 4) {
            if let time = metadata.time {
                if separated { metaSeparator }
                Text(time).fixedSize()
            }
            if let room = metadata.room {
                if separated || metadata.time != nil { metaSeparator }
                Image(systemName: Symbol.room)
                    .font(.system(size: GlyphSize.control, weight: .medium))
                    .accessibilityHidden(true)
                Text(room).truncationMode(.middle)
            }
            if newFiles > 0 {
                if separated || metadata.time != nil || metadata.room != nil { metaSeparator }
                Text(newFiles == 1 ? "1 new file" : "\(newFiles) new files").fixedSize()
                    .help("Not opened on this Mac yet")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var metaSeparator: some View {
        Circle()
            .fill(tokens.cardMuted.opacity(0.65))
            .frame(width: 3, height: 3)
            .accessibilityHidden(true)
    }

    /// "Page 3 of 4 · yesterday"
    private func resumedNote(_ file: RecentFile) -> String {
        let when = NewHomeDateStamp.inSentence(file.openedAt, now: now, calendar: calendar, locale: locale)
        guard let position, position.page > 0 else { return String(localized: "Opened \(when)") }
        return String(localized: "Page \(position.page + 1) of \(position.pageCount) · \(when)")
    }

    private func timeHelp(_ lecture: NewHomeLecture) -> String {
        guard let start = lecture.start, !(lecture.end.map { start <= now && now < $0 } ?? false) else {
            return [lecture.courseTitle, lecture.room].compactMap { $0 }.joined(separator: " · ")
        }
        let time = lecture.isWholeDay(calendar)
            ? lecture.time(now: now, calendar: calendar, locale: locale)
            : lecture.end.flatMap { $0 > start ? StudyDates.timeRange(start, $0) : nil } ?? StudyDates.time(start)
        return [lecture.courseTitle, time, lecture.room].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Text that opens something. It keeps the surrounding font and colour, underlines while hovered, and
/// shows Home's grey focus fill (no blue ring) when reached by keyboard.
struct NewHomeTextLink<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @State private var hovered = false

    let label: String
    let help: String
    var isHeader = false
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    static func fill(_ tokens: NewUITokens, focused: Bool) -> Color {
        focused ? tokens.focus : .clear
    }

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        Button(action: action) {
            content()
                .underline(hovered)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(Self.fill(tokens, focused: focused), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(.horizontal, -4)
                .padding(.vertical, -2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focused($focused)
        .onHover { hovered = $0 }
        .accessibilityLabel(label)
        .accessibilityAddTraits(isHeader ? .isHeader : [])
        .help(help)
    }
}

struct NewHomeLectureFile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL

    let element: PlanPreview.Element
    let resource: Resource
    let focusedFile: FocusState<String?>.Binding
    /// A quiet line under the name, such as the page reading stopped on.
    var note: String?
    /// The reading this file holds, in whose words the row speaks.
    var line: NewCoursePlanLine?
    /// What sets the file apart from the others of its reading.
    var label: String?
    /// The row's own name for the keyboard, where another row opens the same file.
    var rowID: String?
    /// Which of several files is open shows on that file's own row.
    var showsSelection = true
    /// As wide as its name, beside its fellows.
    var isPiece = false
    /// Kept free at the row's end, for the reading's address.
    var reserve: CGFloat = 0
    let open: () -> Void

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var selected: Bool { showsSelection && model.reader.item?.id == resource.id }
    private var focusID: String { rowID ?? resource.id }
    private var focused: Bool { focusedFile.wrappedValue == focusID }
    private var classification: FileOpen.Classification { FileOpen.Classification(resource) }
    private var canFetchFile: Bool {
        classification.opensAsFile && element.isResource != false && model.account?.files.states[resource.id] != .websiteOnly
    }
    private var localFile: URL? { model.account?.files.localFileURL(for: resource.id) }
    private var failure: String? {
        if case .failed(let message) = model.account?.files.states[resource.id] { message } else { nil }
    }
    private var hasLink: Bool { !resource.isFolder && !classification.showsFileActions && localFile == nil }
    private var title: String {
        classification.showsFileActions || localFile != nil ? NewMaterialFileRow.displayName(resource.title) : resource.title
    }
    private var name: Text {
        Text(line?.styled(ink: tokens.text, quiet: tokens.cardMuted, tokens: tokens) ?? AttributedString(label ?? title))
    }
    private var spoken: String { line?.spoken ?? label ?? title }
    private var symbol: String {
        Symbol.file(fileName: resource.title, isFolder: resource.isFolder, isLink: hasLink)
    }

    private var symbolColor: Color {
        tokens.fileKindColor(fileName: resource.title, isFolder: resource.isFolder, isLink: hasLink)
    }

    var body: some View {
        let markers = fileMarkers
        return NewHomeButton(
            selected: selected, keyboardFocused: focused, radius: 8,
            itemFocus: (focusedFile, focusID), action: open
        ) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: GlyphSize.row))
                    .foregroundStyle(symbolColor)
                    .frame(width: 20, height: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .lastTextBaseline, spacing: 6) {
                        markers.reduce(name) { name, marker in
                            let glyph = Text(Image(systemName: marker.symbol))
                                .font(.system(size: 11))
                                .foregroundColor(tokens.cardMuted)
                            // No break before the mark: it wraps with the last word, never alone.
                            return Text("\(name)\u{00A0}\u{00A0}\(glyph)")
                        }
                            // A citation keeps every word.
                            .lineLimit(line == nil ? 2 : nil)
                            .truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(([spoken] + (hasLink ? [String(localized: "Link")] : []) + markers.map(\.label)).joined(separator: ", "))
                        if model.account?.files.states[resource.id] == .downloading {
                            ProgressView().controlSize(.mini).accessibilityLabel("Downloading")
                        }
                    }
                    if let line, let total = line.total { NewHomeLectureTotal(text: total, ofSeveral: line.totalsSeveral) }
                    if let message = failure ?? note {
                        Text(message)
                            .monospacedDigit()
                            .font(NewUITokens.font(.secondary))
                            .foregroundStyle(tokens.cardMuted)
                    }
                }
            }
            .font(NewUITokens.font(.content))
            .frame(minHeight: 18, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, Space.s6)
        }
        .help(line?.spoken ?? resource.title)
        .contextMenu { actions }
        .onHover { model.account?.files.links.pointer(resource, isOver: $0) }
        // The fill and the click end with the name, short of the address and the card's edge.
        .padding(.trailing, reserve)
        .frame(maxWidth: isPiece ? nil : .infinity, alignment: .leading)
    }

    /// A link says so by the icon before its name.
    private var fileMarkers: [(symbol: String, label: String)] {
        var markers: [(String, String)] = []
        if element.isHomework == true { markers.append((Symbol.homework, String(localized: "Homework"))) }
        if localFile != nil { markers.append((Symbol.saved, String(localized: "Saved"))) }
        return markers
    }

    @ViewBuilder private var actions: some View {
        let file = localFile
        let ext = file?.pathExtension ?? (canFetchFile ? (resource.title as NSString).pathExtension : "")
        Button(action: openExternally) {
            Label(NewHomeLectureFileOpen.menuTitle(pathExtension: ext, localFile: file), systemImage: Symbol.open)
        }
        .disabled(file == nil && !canFetchFile && model.absoluteURL(resource.url) == nil)
        Divider()
        if let line { CopyReferenceButton(reference: line.spoken) }
        Button { copy(title) } label: { Label("Copy Title", systemImage: Symbol.copy) }
        if let file {
            Divider()
            Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: {
                Label("Show in Finder", systemImage: Symbol.showInFinder)
            }
        }
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    private func openExternally() {
        let session = CollectionSession(model)
        Task {
            if localFile == nil, canFetchFile {
                await model.account?.files.download(resource)
            }
            guard session.isCurrent(model) else { return }
            if let file = localFile {
                guard DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: file.pathExtension) else {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                    return
                }
                if let named = ViewerFiles.namedCopy(of: file, title: resource.title) {
                    if NSWorkspace.shared.open(named) { model.account?.study.recordOpenedMaterial(resource) }
                }
            } else if !canFetchFile, let url = model.absoluteURL(resource.url) {
                openURL(url)
            }
        }
    }
}

enum NewHomeLectureFileOpen {
    static func menuTitle(
        pathExtension: String, localFile: URL? = nil,
        applicationName: (String, URL?) -> String? = defaultApplicationName
    ) -> String {
        let ext = pathExtension.lowercased()
        guard DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: ext),
              let name = applicationName(ext, localFile)?.nonEmpty else { return String(localized: "Open") }
        return String(localized: "Open in \(name)")
    }

    private static func defaultApplicationName(pathExtension: String, localFile: URL?) -> String? {
        let workspace = NSWorkspace.shared
        let application = localFile.flatMap { workspace.urlForApplication(toOpen: $0) }
            ?? UTType(filenameExtension: pathExtension).flatMap { workspace.urlForApplication(toOpen: $0) }
        guard let application else { return nil }
        let name = FileManager.default.displayName(atPath: application.path)
        let isBundleName = (name as NSString).pathExtension.lowercased() == "app"
        return isBundleName ? (name as NSString).deletingPathExtension : name
    }
}

struct NewHomeLectureBrief: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let brief: NewHomeLecture.Brief
    @State var isExpanded: Bool
    var scrollSpace = ""
    /// Told, with the animation the disclosure uses, when the person opens it and there is more to show.
    var willOpen: ((Animation?) -> Void)?
    /// Told its top and bottom edge in `scrollSpace` whenever it is laid out open. On a busy Mac the closed layout can
    /// still be reported after the click, and that says nothing about where the open one ends.
    var openLaidOut: ((ClosedRange<CGFloat>) -> Void)?
    /// The motion it was last opened with: nil from the keyboard.
    @State private var opening: Animation?

    private struct Edges: Equatable {
        let isOpen: Bool
        let top: CGFloat, bottom: CGFloat
    }

    private var hasMore: Bool {
        guard case .ready(let content) = brief else { return false }
        return !content.concepts.isEmpty || !content.keyQuestions.isEmpty
    }

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    private var isWriting: Bool { brief == .writing }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                switch brief {
                case .writing:
                    heading
                        .padding(.horizontal, -10)
                    summary(" \n \n ")
                        .hidden()
                        .accessibilityHidden(true)
                case .ready(let content):
                    disclosure
                        .padding(.horizontal, -10)
                    summary(content.summary)
                    if isExpanded {
                        if !content.concepts.isEmpty {
                            section("Key concepts") {
                                ForEach(Array(content.concepts.enumerated()), id: \.offset) { _, concept in
                                    bullet(Text("\(Text(concept.term).fontWeight(.medium)) – \(concept.definition)"))
                                }
                            }
                            .transition(appearing)
                        }
                        if !content.keyQuestions.isEmpty {
                            section("Questions for class") {
                                ForEach(Array(content.keyQuestions.enumerated()), id: \.offset) { _, question in
                                    bullet(Text(question))
                                }
                            }
                            .transition(appearing)
                        }
                    }
                }
            }
            .transition(.opacity)
        }
        .motion(Motion.crossfade, value: isWriting)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Edges.self) { [isExpanded, scrollSpace] proxy in
            let frame = proxy.frame(in: .named(scrollSpace))
            return Edges(isOpen: isExpanded, top: frame.minY, bottom: frame.maxY)
        } action: { edges in
            if edges.isOpen { openLaidOut?(edges.top...edges.bottom) }
        }
    }

    /// Leaves with the motion it is closed with.
    private var appearing: AnyTransition {
        let motion = AnyTransition.opacity.combined(with: .offset(y: -4))
        return .asymmetric(insertion: motion.animation(opening), removal: motion)
    }

    private var disclosure: some View {
        NewHomeButton(radius: 8) {
            let animation = NewHomeInput.pointerAnimation(
                Motion.disclosure, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
            )
            if !isExpanded, hasMore { willOpen?(animation) }
            if isExpanded {
                NewHomeInput.animate(animation) { isExpanded = false }
            } else {
                opening = animation
                // The room at once, and only what appears in it with motion: while the card's height grew with the motion,
                // the scroll to the Brief's end went by the closed height and got nowhere.
                withTransaction(Transaction(animation: nil)) { isExpanded = true }
            }
        } label: {
            heading
        }
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
    }

    private var heading: some View {
        HStack(spacing: 12) {
            Image(systemName: Symbol.disclosure)
                .font(.system(size: 11, weight: .semibold))
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .transaction(value: isExpanded) { if isExpanded { $0.animation = opening } }
                .frame(width: 20)
                .opacity(isWriting ? 0 : 1)
                .accessibilityHidden(true)
            HStack(spacing: 6) {
                Text("Brief")
                    .font(NewUITokens.font(.content, .medium))
                Image(systemName: Symbol.sparkles)
                    .symbolRenderingMode(.hierarchical)
                    .symbolEffect(.pulse, isActive: isWriting && !reduceMotion)
                    .font(.system(size: 13))
                    .accessibilityHidden(true)
            }
            .fixedSize()
            if isWriting {
                Text("Writing it on this Mac…")
                    .font(NewUITokens.font(.secondary))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .foregroundStyle(tokens.cardMuted)
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
    }

    private func summary(_ text: String) -> some View {
        Text(text)
            .font(NewUITokens.font(.content))
            .foregroundStyle(tokens.cardMuted)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: NewUITokens.proseMeasure, alignment: .leading)
            .padding(.leading, 32)
            .textSelection(.enabled)
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(NewUITokens.font(.secondary, .semibold))
                .foregroundStyle(tokens.cardMuted)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, 12)
            rows()
        }
        .padding(.leading, 20)
        .padding(.top, 10)
    }

    private func bullet(_ text: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(tokens.cardMuted)
                .frame(width: 4, height: 4)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.bottom] + 4 }
                .accessibilityHidden(true)
            text.font(NewUITokens.font(.content))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

/// A reading the teacher wrote in the plan: a citation to fetch elsewhere, or a link. It lines up with
/// the file rows under it, as in Plans, and keeps every word of the citation.
struct NewHomeLectureReading: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL
    let reading: NewCoursePlanMaterials.Reading

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        if let link = reading.link {
            NewHomeButton(radius: 8, action: { openURL(link) }) {
                row(.init(symbol: Symbol.link, tint: tokens.courseKindColor(.link)), tokens: tokens)
            }
            .help(link.absoluteString)
            .contextMenu { CopyReferenceButton(reference: reading.text) }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if reading.isLabel {
            Text(verbatim: reading.text)
                .font(NewUITokens.font(.content))
                .foregroundStyle(tokens.cardMuted)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, Space.s2)
        } else {
            row(reading.mark == .book ? .init(symbol: Symbol.course, tint: tokens.cardMuted) : nil, tokens: tokens)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(reading.text)
                .overlay { RightClickPastText() }
                .contextMenu { ReadingActions(reference: reading.text) }
        }
    }

    private func row(_ icon: NewCoursePlanLine.Icon?, tokens: NewUITokens) -> some View {
        let line = NewCoursePlanLine(reading, icon: icon)
        return HStack(alignment: .top, spacing: 12) {
            if !line.isOnTitleEdge {
                Group {
                    if let icon {
                        Image(systemName: icon.symbol).font(.system(size: GlyphSize.row)).foregroundStyle(icon.tint)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 20, height: 18)
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(line.styled(ink: tokens.text, quiet: tokens.cardMuted, tokens: tokens))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityLabel(line.spoken)
                if let total = line.total { NewHomeLectureTotal(text: total, ofSeveral: line.totalsSeveral && !line.isOnTitleEdge) }
            }
        }
        .font(NewUITokens.font(.content))
        .frame(minHeight: 18, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, Space.s6)
    }
}

/// What the readings come to together, under the last of them. The reading's own words already say it to VoiceOver.
private struct NewHomeLectureTotal: View {
    @Environment(\.colorScheme) private var scheme
    let text: String
    /// Then it starts under their icons, clear of the last one's words, as in Plans.
    let ofSeveral: Bool

    var body: some View {
        Text(text)
            .font(NewUITokens.font(.content))
            .monospacedDigit()
            .padding(.top, ofSeveral ? Space.s6 : 0)
            // The icon's 20 and the 12 after it.
            .padding(.leading, ofSeveral ? -32 : 0)
            .foregroundStyle(NewUITokens(scheme: scheme).cardMuted)
            .accessibilityHidden(true)
    }
}

/// A lecture's readings and files on Home's card and in the Calendar's details: one row for a reading and the file that
/// holds it, then the other files.
struct NewHomeLectureMaterials: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme

    /// The row a file was opened from, and the file.
    struct Opened: Equatable {
        var row: String
        var resource: String
    }

    let lecture: NewHomeLecture
    let courseId: Int
    let focusedFile: FocusState<String?>.Binding
    /// A thin line between the rows.
    var isRuled = false
    var note: (Resource) -> String? = { _ in nil }
    let opened: (Opened) -> Void

    /// Where the keyboard goes when the reader closes: the row that opened the file, else the row of the file shown last,
    /// else the row that opened another. `rows` are the lecture's files.
    static func focus(afterClosing current: String?, opened: Opened?, rows: Set<String>) -> String? {
        if let opened, opened.resource == current { return opened.row }
        if let current, rows.contains(current) { return current }
        return opened.flatMap { rows.contains($0.resource) ? $0.row : nil }
    }

    private enum Row {
        case reading(NewCoursePlanMaterials.Reading)
        case file(Int)
    }

    var body: some View {
        let materials = lecture.materials(site: model.site?.baseURL)
        let files = lecture.loose == nil ? materials.files.flatMap { [$0.element] + $0.others.map(\.element) } : Array(lecture.files.indices)
        let rows = materials.readings.map(Row.reading) + files.map(Row.file)
        VStack(alignment: .leading, spacing: isRuled ? 0 : 2) {
            ForEach(Array(rows.enumerated()), id: \.offset) { place, row in
                if isRuled, place > 0 {
                    Rectangle().fill(NewUITokens(scheme: scheme).hairline).frame(height: 0.5).padding(.horizontal, 10)
                }
                switch row {
                case .reading(let reading): self.reading(reading)
                case .file(let index): file(index)
                }
            }
        }
        .padding(.horizontal, -10)
    }

    @ViewBuilder private func reading(_ reading: NewCoursePlanMaterials.Reading) -> some View {
        if let first = reading.files.first {
            VStack(alignment: .leading, spacing: 0) {
                file(first, reading: reading)
                    .overlay(alignment: .topTrailing) {
                        if let link = reading.link {
                            NewCoursePlanLinkButton(link: link, tokens: NewUITokens(scheme: scheme)).padding(.top, Space.s4)
                        }
                    }
                if !reading.parts.isEmpty {
                    Group {
                        if reading.partsShareLine {
                            FlowTokens(spacing: 0) { ForEach(reading.parts) { file($0.element, label: $0.label, isPiece: true) } }
                        } else {
                            ForEach(reading.parts) { file($0.element, label: $0.label) }
                        }
                    }
                    // Under the reading's words.
                    .padding(.leading, 32)
                }
            }
        } else {
            NewHomeLectureReading(reading: reading)
        }
    }

    @ViewBuilder private func file(
        _ index: Int, reading: NewCoursePlanMaterials.Reading? = nil, label: String? = nil, isPiece: Bool = false
    ) -> some View {
        if let (element, resource) = lecture.fileRow(index, in: navigation) {
            let hasParts = reading?.parts.isEmpty == false
            // The first of a reading's files has a row of its own under it.
            let rowID = hasParts ? "reading/\(resource.id)" : resource.id
            NewHomeLectureFile(
                element: element, resource: resource, focusedFile: focusedFile, note: hasParts ? nil : note(resource),
                line: reading.map { NewCoursePlanLine($0, icon: nil) }, label: label, rowID: rowID,
                showsSelection: !hasParts, isPiece: isPiece, reserve: reading?.link == nil ? 0 : Size.controlSmall
            ) {
                let opening = lecture.loose == nil
                    ? navigation.openPlanElement(element, courseId: courseId, plan: lecture.plan)
                    : navigation.openStudyFile(resource, courseId: courseId)
                if opening != nil { opened(Opened(row: rowID, resource: resource.id)) }
            }
        }
    }
}
