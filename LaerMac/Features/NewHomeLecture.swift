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

    var title: String { plan?.name ?? event?.title ?? courseTitle }
    var files: [PlanPreview.Element] { plan?.elements ?? [] }
    var description: String? { plan?.planDescription.map(PlainText.tidied)?.nonEmpty }
    var showsEmptyPlan: Bool { plan != nil && files.isEmpty && description == nil }

    var planKey: String? {
        guard let courseId, let plan else { return nil }
        return "\(courseId)/\(plan.id)"
    }

    @MainActor
    func fileRows(in navigation: Navigation) -> [(element: PlanPreview.Element, resource: Resource)] {
        files.map { element in
            var resource = navigation.resource(for: element, courseId: courseId)
            resource.title = element.title ?? "Material"
            return (element, resource)
        }
    }

    static func focusAfterClosingReader(current: String?, opener: String?, rows: Set<String>) -> String? {
        [current, opener].compactMap { $0 }.first(where: rows.contains)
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
        let end = end.flatMap { $0 > start ? $0 : nil }
        if let end, start <= now, now < end { return nil }

        if now < start, calendar.isDate(now, inSameDayAs: start) {
            let minutes = (start.timeIntervalSince(now) / 60).rounded(.up)
            let style = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes], width: .condensedAbbreviated)
            return Duration.seconds(minutes * 60).formatted(style.locale(locale))
        }

        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let day = start.formatted(style.weekday(.wide))
        let clock = style.hour().minute()
        let from = start.formatted(clock)
        guard let end else { return "\(day) \(from)" }
        let to = end.formatted(calendar.isDate(start, inSameDayAs: end) ? clock : clock.weekday(.wide))
        return "\(day) \(from)–\(to)"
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
    @State private var lastOpenedFile: String?
    @State private var slideDirection = PeriodSlideDirection()

    let lecture: NewHomeLecture?
    let now: Date
    let empty: (state: CollectionState, message: String)
    var briefInitiallyExpanded = false
    /// Set by the window's height only; the card's content never changes it.
    var height = NewUITokens.lectureHeight

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        if let lecture {
            // A newly chosen plan slides in from the side of time it lies on; the card stays.
            ScrollView {
                card(lecture)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            .pageSlide(.lecture, page: lecture.planKey ?? lecture.event.map { "event/\($0.eventId)" },
                       at: lecture.start, direction: slideDirection)
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: NewUITokens.lectureRadius))
            .background(tokens.cardBackground(radius: NewUITokens.lectureRadius))
            .accessibilityIdentifier("home.redesigned.lecture")
            .onChange(of: model.viewerItem?.id) { previous, current in
                guard current == nil else { return }
                let rows = Set(lecture.fileRows(in: navigation).map(\.resource.id))
                if let target = NewHomeLecture.focusAfterClosingReader(current: previous, opener: lastOpenedFile, rows: rows) {
                    focusedFile = target
                }
                self.lastOpenedFile = nil
            }
        } else if empty.state.phase != .idle || empty.state.lastSuccess == nil {
            EmptyState(state: empty.state, empty: empty.message)
        }
    }

    private func card(_ lecture: NewHomeLecture) -> some View {
        let brief = lecture.brief(
            enabled: model.briefs.isEnabled, workingPlanId: model.briefs.workingPlanId,
            generated: model.briefs.generated
        )
        return VStack(alignment: .leading, spacing: 0) {
            titleView(lecture)
                .padding(.bottom, 12)
            metadataRow(lecture)
            if let description = lecture.description {
                Text(description)
                    .font(NewUITokens.font(.content))
                    .foregroundStyle(tokens.cardMuted)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: NewUITokens.proseMeasure, alignment: .leading)
                    .padding(.top, 12)
            }
            if lecture.showsEmptyPlan {
                Text("No materials posted.")
                    .font(NewUITokens.font(.content))
                    .foregroundStyle(tokens.cardMuted)
                    .padding(.top, 14)
            } else if let courseId = lecture.courseId, !lecture.files.isEmpty {
                files(lecture, courseId: courseId)
                    .padding(.top, lecture.description == nil ? 12 : 10)
            }
            if let brief {
                NewHomeLectureBrief(brief: brief, isExpanded: briefInitiallyExpanded)
                    .id(lecture.planKey)
                    .padding(.top, 12)
            }
        }
        .foregroundStyle(tokens.text)
    }

    private func metadataRow(_ lecture: NewHomeLecture) -> some View {
        metadata(lecture)
            .font(NewUITokens.font(.content))
            .foregroundStyle(tokens.cardMuted)
            .lineLimit(1)
            .help(timeHelp(lecture))
            .frame(minHeight: 28, alignment: .leading)
    }

    /// The title opens the lecture's plan, or its calendar event when there is no plan.
    @ViewBuilder private func titleView(_ lecture: NewHomeLecture) -> some View {
        let title = Text(lecture.title)
            .font(NewUITokens.font(.title, .semibold))
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
        if let plan = lecture.plan, let courseId = lecture.courseId {
            NewHomeTextLink(
                label: String(localized: "Open plan: \(lecture.title)"),
                help: String(localized: "Open the plan"), isHeader: true
            ) {
                navigation.open(plan, courseId: courseId)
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

    private func metadata(_ lecture: NewHomeLecture) -> some View {
        let metadata = lecture.metadata(now: now, calendar: calendar, locale: locale)
        let course = Text(metadata.course)
        return HStack(spacing: 4) {
            // The course name opens that course's Plans tab. Time and room stay plain text.
            // Only a course still in the list has a Plans tab to open.
            if let courseId = lecture.courseId, model.courses.contains(where: { $0.courseId == courseId }) {
                NewHomeTextLink(
                    label: String(localized: "Open plans for \(metadata.course)"),
                    help: String(localized: "Open the course’s plans")
                ) {
                    navigation.openPlans(courseId: courseId)
                } content: { course }
            } else {
                course
            }
            if model.hasNewHomeMaterial(in: lecture.plan, courseId: lecture.courseId) {
                Image(systemName: Symbol.material)
                    .font(.system(size: 10))
                    .accessibilityLabel("New material")
                    .help("New material")
            }
            Group {
                if let time = metadata.time {
                    metaSeparator
                    Text(time).fixedSize()
                }
                if let room = metadata.room {
                    metaSeparator
                    Image(systemName: Symbol.room)
                        .font(.system(size: 13, weight: .medium))
                        .accessibilityHidden(true)
                    Text(room).truncationMode(.middle)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var metaSeparator: some View {
        Circle()
            .fill(tokens.cardMuted.opacity(0.65))
            .frame(width: 3, height: 3)
            .accessibilityHidden(true)
    }

    private func files(_ lecture: NewHomeLecture, courseId: Int) -> some View {
        VStack(spacing: 2) {
            ForEach(Array(lecture.fileRows(in: navigation).enumerated()), id: \.offset) { _, row in
                let (element, resource) = row
                NewHomeLectureFile(
                    element: element, resource: resource, focusedFile: $focusedFile
                ) {
                    if navigation.openPlanElement(element, courseId: courseId, plan: lecture.plan) != nil {
                        lastOpenedFile = resource.id
                    }
                }
            }
        }
        .padding(.horizontal, -10)
    }

    private func timeHelp(_ lecture: NewHomeLecture) -> String {
        guard let start = lecture.start, !(lecture.end.map { start <= now && now < $0 } ?? false) else {
            return [lecture.courseTitle, lecture.room].compactMap { $0 }.joined(separator: " · ")
        }
        let time = lecture.end.flatMap { $0 > start ? StudyDates.timeRange(start, $0) : nil } ?? StudyDates.time(start)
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
    let open: () -> Void

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var selected: Bool { model.viewerItem?.id == resource.id }
    private var focused: Bool { focusedFile.wrappedValue == resource.id }
    private var classification: FileOpen.Classification { FileOpen.Classification(resource) }
    private var canFetchFile: Bool {
        classification.opensAsFile && element.isResource != false && model.downloadStates[resource.id] != .websiteOnly
    }
    private var localFile: URL? {
        guard let asset = model.savedAssets[resource.id] else { return nil }
        return model.downloads?.fileURLIfPresent(for: asset)
    }
    private var hasLink: Bool { !resource.isFolder && !classification.showsFileActions && localFile == nil }
    private var title: String {
        let base = (resource.title as NSString).deletingPathExtension
        return classification.showsFileActions || localFile != nil ? (base.nonEmpty ?? resource.title) : resource.title
    }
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
            itemFocus: (focusedFile, resource.id), action: open
        ) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 16))
                    .foregroundStyle(symbolColor)
                    .frame(width: 20, height: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .lastTextBaseline, spacing: 6) {
                        markers.reduce(Text(title)) { name, marker in
                            let glyph = Text(Image(systemName: marker.symbol))
                                .font(.system(size: 11))
                                .foregroundColor(tokens.cardMuted)
                            return Text("\(name)  \(glyph)")
                        }
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(([title] + markers.map(\.label)).joined(separator: ", "))
                        if model.downloadStates[resource.id] == .downloading {
                            ProgressView().controlSize(.mini).accessibilityLabel("Downloading")
                        }
                    }
                    if case .failed(let message) = model.downloadStates[resource.id] {
                        Text(message)
                            .font(NewUITokens.font(.secondary))
                            .foregroundStyle(tokens.cardMuted)
                    }
                }
            }
            .font(NewUITokens.font(.content, .medium))
            .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
            .padding(.leading, 10)
            .padding(.trailing, 10)
            .padding(.vertical, 7)
        }
        .help(resource.title)
        .contextMenu { actions }
        .onHover { model.pointer(resource, isOver: $0) }
    }

    private var fileMarkers: [(symbol: String, label: String)] {
        var markers: [(String, String)] = []
        if element.isHomework == true { markers.append((Symbol.homework, String(localized: "Homework"))) }
        if hasLink { markers.append((Symbol.link, String(localized: "Link"))) }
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
                await model.download(resource)
            }
            guard session.isCurrent(model) else { return }
            if let file = localFile {
                guard DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: file.pathExtension) else {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                    return
                }
                if let named = ViewerFiles.namedCopy(of: file, title: resource.title) {
                    if NSWorkspace.shared.open(named) { model.recordOpenedHomeMaterial(resource) }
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

enum NewHomeLectureFileQuery {
    static func scholarURL(title: String) -> URL? {
        var address = URLComponents()
        address.scheme = "https"
        address.host = "scholar.google.com"
        address.path = "/scholar"
        address.queryItems = [URLQueryItem(name: "q", value: title)]
        address.percentEncodedQuery = address.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return address.url
    }
}

struct NewHomeLectureBrief: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let brief: NewHomeLecture.Brief
    @State var isExpanded: Bool

    init(brief: NewHomeLecture.Brief, isExpanded: Bool) {
        self.brief = brief
        _isExpanded = State(initialValue: isExpanded)
    }

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    private var isWriting: Bool {
        if case .writing = brief { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                switch brief {
                case .writing:
                    heading(note: Text("Writing it on this Mac…"), writing: true)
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
                            .transition(.opacity.combined(with: .offset(y: -4)))
                        }
                        if !content.keyQuestions.isEmpty {
                            section("Questions for class") {
                                ForEach(Array(content.keyQuestions.enumerated()), id: \.offset) { _, question in
                                    bullet(Text(question))
                                }
                            }
                            .transition(.opacity.combined(with: .offset(y: -4)))
                        }
                    }
                }
            }
            .transition(.opacity)
        }
        .motion(.easeOut(duration: 0.2), value: isWriting)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var disclosure: some View {
        NewHomeButton(radius: 8) {
            let animation = NewHomeInput.pointerAnimation(
                Motion.disclosure, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
            )
            NewHomeInput.animate(animation) { isExpanded.toggle() }
        } label: {
            heading(note: nil)
        }
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
    }

    private func heading(note: Text?, writing: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: Symbol.disclosure)
                .font(.system(size: 11, weight: .semibold))
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 20)
                .opacity(writing ? 0 : 1)
                .accessibilityHidden(true)
            HStack(spacing: 6) {
                Text("Brief")
                    .font(NewUITokens.font(.content, .medium))
                Image(systemName: Symbol.sparkles)
                    .symbolRenderingMode(.hierarchical)
                    .symbolEffect(.pulse, isActive: writing && !reduceMotion)
                    .font(.system(size: 13))
                    .accessibilityHidden(true)
            }
            .fixedSize()
            if let note {
                note.font(NewUITokens.font(.secondary))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                Spacer(minLength: 0)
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
