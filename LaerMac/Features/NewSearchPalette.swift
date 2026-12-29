import LaerCore
import SwiftUI

/// The search palette's pieces: a floating panel, results as rows on it and a
/// field that never moves. `CommandPalette` owns the query, focus and selection and draws these.
enum NewSearchPalette {
    static let width: CGFloat = 660
    /// The field's fixed distance from the window's top edge, so it never jumps while results grow.
    static let topOffset: CGFloat = 78
    static let maxResultsHeight: CGFloat = 520
    static let cornerRadius: CGFloat = 22
    /// Rows sit this far inside the panel; their icons then start 20 pt in, under the field's icon.
    static let inset: CGFloat = 10
    static let iconColumn: CGFloat = 30
    static let iconGap: CGFloat = 12

    // MARK: What a result is

    /// What a result's glyph says. Each has a hue, so a student scans by colour and shape.
    enum Hue: Equatable {
        case folder, pdf, slides, sheet, video, image, text, link, file
        case plan, message, update, task, event
        case course(Int)

        static let allCases: [Hue] = [
            .folder, .pdf, .slides, .sheet, .video, .image, .text, .link, .file,
            .plan, .message, .update, .task, .event, .course(0), .course(1), .course(2), .course(3),
        ]
    }

    static func isLink(_ hit: SearchHit) -> Bool {
        guard hit.kind == .material, let resource = hit.resource else { return false }
        return FileOpen.Classification(resource).isSearchLink(fileExtension: hit.fileExtension)
    }

    /// Folders, links (no file behind them) and files each get their own icon, as in Files.
    static func symbol(for hit: SearchHit) -> String {
        if hit.document != nil { return Symbol.file(extension: hit.fileExtension ?? "") }
        guard hit.kind == .material, let resource = hit.resource else { return symbol(for: hit.kind) }
        if resource.isFolder { return Symbol.folder }
        if isLink(hit) { return Symbol.link }
        let ext = hit.fileExtension ?? (hit.title as NSString).pathExtension
        return Symbol.file(extension: ext)
    }

    static func symbol(for kind: SearchKind) -> String {
        switch kind {
        case .course: Symbol.course
        case .plan: Symbol.plan
        case .material: Symbol.material
        case .task: Symbol.task
        case .message: Symbol.message
        case .event: Symbol.lecture
        case .announcement: Symbol.update
        }
    }

    static func hue(for hit: SearchHit) -> Hue {
        switch hit.kind {
        case .plan: return .plan
        case .message: return .message
        case .announcement: return .update
        case .task: return .task
        case .event: return .event
        case .course: return .course(hit.courseId ?? 0)
        case .material:
            if hit.document == nil, let resource = hit.resource {
                if resource.isFolder { return .folder }
                if isLink(hit) { return .link }
            }
            let ext = hit.fileExtension ?? (hit.title as NSString).pathExtension
            switch ext.lowercased() {
            case "pdf": return .pdf
            case "ppt", "pptx", "key", "odp": return .slides
            case "xls", "xlsx", "csv", "numbers", "ods": return .sheet
            case "mp4", "mov", "m4v", "mkv", "webm", "avi": return .video
            case "png", "jpg", "jpeg", "gif", "heic", "tif", "tiff", "webp", "svg": return .image
            case "doc", "docx", "txt", "rtf", "pages", "odt": return .text
            default: return .file
            }
        }
    }

    /// The glyph colour: the calibrated course hues, which keep 4:1 on the stage in both
    /// appearances, so Finder-blue folders and a restrained hue per file kind stay readable.
    static func glyphColor(_ hue: Hue) -> Color {
        // A file's kind takes the colour it has everywhere else in the app.
        if let kind = fileKind(for: hue) {
            return Color(nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                let shared = NSColor(NewUITokens(scheme: isDark ? .dark : .light).courseKindColor(kind))
                // In Light the highlighted row's darker fill needs a touch more depth to keep 3:1,
                // too little to read as another colour.
                guard !isDark, let resolved = shared.usingColorSpace(.sRGB) else { return shared }
                return resolved.blended(withFraction: 0.04, of: .black) ?? resolved
            })
        }
        let base = baseGlyphColor(hue)
        // A glyph stands on the bare row with no tile, so in Light the hue is a little deeper to
        // keep 3:1 on the highlighted row's darker fill.
        return Color(nsColor: NSColor(name: nil) { appearance in
            var result = NSColor.labelColor
            appearance.performAsCurrentDrawingAppearance {
                guard let resolved = NSColor(base).usingColorSpace(.sRGB) else { return }
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                result = isDark ? resolved : (resolved.blended(withFraction: 0.22, of: .black) ?? resolved)
            }
            return result
        })
    }

    /// The shared file kind behind a file hue; nil for hits that are not files.
    private static func fileKind(for hue: Hue) -> NewCourseFileKind? {
        switch hue {
        case .folder: .folder
        case .link: .link
        case .pdf: .pdf
        case .slides: .slides
        case .sheet: .sheet
        case .video: .video
        case .text: .document
        case .image, .file: .other
        case .plan, .message, .update, .task, .event, .course: nil
        }
    }

    private static func baseGlyphColor(_ hue: Hue) -> Color {
        switch hue {
        case .event: Color.course(4) // blue
        case .update: Color.course(0) // orange
        case .message: Color.course(6) // green
        case .plan: Color.course(7) // indigo
        case .task: Color.course(3) // olive
        case .course(let id): Color.course(id)
        case .folder, .pdf, .slides, .sheet, .video, .image, .text, .link, .file: Color.text
        }
    }

    /// A result's name as the row shows it. A file's name has no extension, because its glyph
    /// already says what kind it is; folders, links and every other kind keep their title.
    static func displayTitle(for hit: SearchHit) -> String {
        guard hit.kind == .material, SearchHit.fileExtension(of: hit.title) != nil else { return hit.title }
        if let resource = hit.resource, resource.isFolder { return hit.title }
        if isLink(hit) { return hit.title }
        let name = (hit.title as NSString).deletingPathExtension
        return name.isEmpty ? hit.title : name
    }

    struct FileMarkers {
        var saved = false
        var recognizedText = false
        var location: String?
    }

    @MainActor static func fileMarkers(for hit: SearchHit, in model: AppModel) -> FileMarkers {
        guard hit.kind == .material else { return FileMarkers() }
        let position = hit.document
        let key = position?.resourceKey ?? hit.resource?.id
        let saved: Bool
        if let key, let asset = model.account?.files.saved[key], position == nil || position?.version == asset.relativePath {
            saved = model.account?.files.store.fileURLIfPresent(for: asset) != nil
        } else {
            saved = false
        }
        let location = position?.page.map { number in
            hue(for: hit) == .slides ? String(localized: "Slide \(number + 1)") : String(localized: "Page \(number + 1)")
        }
        return FileMarkers(saved: saved, recognizedText: position?.recognizedText == true, location: location)
    }

    /// A result's date in the user's locale, with the year only when it is not this year.
    static func dateText(_ date: Date, now: Date = .now, locale: Locale = .current, calendar: Calendar = .current) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .month(.abbreviated).day().namingYear(of: date, now: now, calendar: calendar))
    }

    /// Tab glyphs; the All tab is a grid, the rest are the app's own symbols for the kind.
    static func tabSymbol(_ kind: SearchKind?) -> String {
        guard let kind else { return "square.grid.2x2" }
        return symbol(for: kind)
    }
}

// MARK: - Surface

/// The floating panel, with its content cut to the panel's corners.
struct NewPaletteSurface: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: NewSearchPalette.cornerRadius, style: .continuous)
        content
            .clipShape(shape)
            .floatingSurface(in: shape, depth: .panel)
    }
}

// MARK: - Field

/// The search field: a fixed 56 pt row with the course token, the text and a clear button.
struct NewPaletteField: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Binding var text: String
    let placeholder: String
    let scope: (id: Int, name: String)?
    let isBusy: Bool
    var focus: FocusState<Bool>.Binding
    let onSubmit: () -> Void
    let onMove: (Int) -> Void
    let onEscape: () -> Void
    let onClearScope: () -> Void

    var body: some View {
        let tokens = model.newUITokens(scheme: scheme)
        HStack(spacing: NewSearchPalette.iconGap) {
            Image(systemName: Symbol.search)
                .font(.system(size: GlyphSize.hero, weight: .regular))
                .foregroundStyle(tokens.muted)
                .frame(width: NewSearchPalette.iconColumn, height: 30)
                .accessibilityHidden(true)
            if let scope { token(scope, tokens: tokens) }
            TextField(placeholder, text: $text, prompt: Text(placeholder).foregroundStyle(tokens.muted))
                .textFieldStyle(.plain)
                .font(.system(size: TypeScale.subheading))
                .foregroundStyle(tokens.text)
                .focused(focus)
                .onSubmit(onSubmit)
                .onKeyPress(.downArrow) { onMove(1); return .handled }
                .onKeyPress(.upArrow) { onMove(-1); return .handled }
                .onKeyPress(.escape) { onEscape(); return .handled }
                // Backspace in an empty field removes the course token, as in Mail and Finder.
                .onKeyPress(keys: [.deleteKey], phases: .down) { _ in
                    guard text.isEmpty, scope != nil else { return .ignored }
                    onClearScope()
                    return .handled
                }
                .accessibilityLabel("Search")
            if isBusy { Spinner() }
            if !text.isEmpty { clearButton(tokens) }
        }
        .padding(.horizontal, NewSearchPalette.inset * 2)
        .frame(height: 56)
    }

    private func token(_ scope: (id: Int, name: String), tokens: NewUITokens) -> some View {
        let colors = tokens.courseColors(for: scope.id)
        return HStack(spacing: 6) {
            Text(NewHomeNames.initials(scope.name, locale: locale))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tokens.courseInk)
                .frame(width: 19, height: 19)
                .background(colors.tint, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                .accessibilityHidden(true)
            Text(scope.name)
                .font(Type.captionEmphasis)
                .foregroundStyle(tokens.text)
                .lineLimit(1)
            NewHomeButton(radius: Radius.small, action: onClearScope) {
                Image(systemName: Symbol.close)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(tokens.muted)
                    .frame(width: 24, height: 24)
            }
            .accessibilityLabel("Search all courses")
            .accessibilityIdentifier("search.scope.clear")
        }
        .padding(.leading, 5)
        .padding(.trailing, 2)
        .frame(height: 28)
        .frame(maxWidth: 218, alignment: .leading)
        .fixedSize()
        .background(tokens.tint, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Searching in \(scope.name)")
        .accessibilityIdentifier("search.scope")
    }

    private func clearButton(_ tokens: NewUITokens) -> some View {
        NewHomeButton(radius: 12, action: { text = ""; focus.wrappedValue = true }) {
            Image(systemName: Symbol.clearField)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 14))
                .foregroundStyle(tokens.muted)
                .frame(width: 24, height: 24)
        }
        .accessibilityLabel("Clear search")
        .accessibilityIdentifier("search.clear")
    }
}

// MARK: - Filters

/// Icon-only kind filters in a track, the chosen kind named beside it; ⌘1 to ⌘6 pick one.
struct NewPaletteTabs<Trailing: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tabs: [SearchKind?]
    let selected: SearchKind?
    let select: (SearchKind?) -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        HStack(spacing: Space.s12) {
            HStack(spacing: Space.s2) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { index, item in
                    tab(item, number: index + 1, tokens: tokens)
                }
            }
            .segmentPill(selection: selected) {
                Capsule()
                    .fill(scheme == .dark ? tokens.text.opacity(0.16) : Color.white)
                    .overlay { Capsule().strokeBorder(tokens.hairline, lineWidth: 0.5) }
                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.08), radius: 1, y: 1)
            }
            .padding(2)
            .background(tokens.tint, in: Capsule())
            Text(title(selected))
                .font(Type.captionEmphasis)
                .foregroundStyle(tokens.muted)
                .accessibilityHidden(true)
            Spacer(minLength: Space.s8)
            trailing()
        }
        .padding(.horizontal, NewSearchPalette.inset + 6)
        .frame(height: 42)
    }

    private func title(_ kind: SearchKind?) -> String {
        kind.map(SearchSession.title(for:)) ?? String(localized: "All")
    }

    private func tab(_ item: SearchKind?, number: Int, tokens: NewUITokens) -> some View {
        let isSelected = selected == item
        let name = title(item)
        // ⌘1 to ⌘6 run the same action from the keyboard, so the pill snaps for them.
        return NewHomeButton(selected: isSelected, selectionIsPill: true, radius: 13, action: {
            SegmentSlide.change(reduceMotion: reduceMotion) { select(item) }
        }) {
            Image(systemName: NewSearchPalette.tabSymbol(item))
                .font(.system(size: GlyphSize.control, weight: .medium))
                .foregroundStyle(isSelected ? tokens.text : tokens.muted)
                .frame(width: 34, height: 26)
        }
        .segmentPillAnchor(isSelected)
        .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
        .help("\(name) (⌘\(number))")
        .accessibilityLabel(name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("search.tab.\(item?.rawValue ?? "all")")
    }
}

// MARK: - Results

/// Reveal a clipped edge only while there are more rows beyond it.
struct NewPaletteScrollEdges: ViewModifier {
    let edges: Visibility

    struct Visibility: Equatable, Sendable {
        var top = false
        var bottom = false
    }

    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                if edges.top {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: 16)
                }
                Rectangle()
                if edges.bottom {
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: Space.s24)
                }
            }
        }
    }
}

struct NewPaletteSectionHeader: View {
    @Environment(\.colorScheme) private var scheme
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: TypeScale.caption, weight: .semibold))
            .foregroundStyle(NewUITokens(scheme: scheme).muted)
            .padding(.horizontal, NewSearchPalette.inset)
            .padding(.top, Space.s12)
            .padding(.bottom, Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One result: a hued glyph, the title with its date at the end, where it is, and the
/// matching text. No card around it; the highlighted row is a flat fill.
struct NewPaletteRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    let hit: SearchHit
    let subtitle: String?
    let showsCourseDot: Bool
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) { content }
            .buttonStyle(Style(tokens: NewUITokens(scheme: scheme), selected: selected))
            .focusEffectDisabled()
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var content: some View {
        let tokens = model.newUITokens(scheme: scheme)
        let hue = NewSearchPalette.hue(for: hit)
        let markers = NewSearchPalette.fileMarkers(for: hit, in: model)
        return HStack(alignment: .top, spacing: NewSearchPalette.iconGap) {
            Image(systemName: NewSearchPalette.symbol(for: hit))
                .font(.system(size: TypeScale.subheading, weight: .regular))
                .foregroundStyle(glyphColor(hue, tokens: tokens))
                // The glyph stands alone, centred on the title's line in the field icon's column.
                .frame(width: NewSearchPalette.iconColumn, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: Space.s12) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s4) {
                        Text(NewSearchPalette.displayTitle(for: hit))
                            .font(.system(size: TypeScale.body, weight: .medium))
                            .foregroundStyle(tokens.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if markers.saved {
                            fileMarker(Symbol.saved, label: "Saved on this Mac")
                        }
                        if markers.recognizedText {
                            fileMarker(Symbol.recognizedText, label: "Recognised text")
                        }
                    }
                    Spacer(minLength: 0)
                    if let date = hit.date {
                        Text(NewSearchPalette.dateText(date, locale: locale, calendar: calendar))
                            .font(Type.caption.monospacedDigit())
                            .foregroundStyle(tokens.muted)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                if subtitle != nil || markers.location != nil {
                    HStack(spacing: Space.s4) {
                        if subtitle != nil, showsCourseDot, let course = hit.courseId {
                            Circle()
                                .fill(tokens.courseColors(for: course).hue)
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                        }
                        if let subtitle { Text(subtitle).lineLimit(1) }
                        if let location = markers.location {
                            if subtitle != nil { Text("·").accessibilityHidden(true) }
                            Text(location)
                                .monospacedDigit()
                                .fixedSize()
                        }
                    }
                    .font(Type.caption)
                    .foregroundStyle(tokens.muted)
                }
                if let excerpt = hit.excerpt {
                    excerptText(excerpt, tokens: tokens)
                        .font(Type.caption)
                        .foregroundStyle(tokens.muted)
                        .lineLimit(2)
                        .padding(.top, Space.s2)
                }
            }
        }
        .padding(.horizontal, NewSearchPalette.inset)
        .padding(.vertical, Space.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// A course hit takes the course's own colour, the one its badge and dots carry everywhere else.
    private func glyphColor(_ hue: NewSearchPalette.Hue, tokens: NewUITokens) -> Color {
        if case .course(let id) = hue { return tokens.courseColors(for: id).hue }
        return NewSearchPalette.glyphColor(hue)
    }

    private func fileMarker(_ symbol: String, label: LocalizedStringKey) -> some View {
        Image(systemName: symbol)
            .font(.system(size: GlyphSize.micro, weight: .medium))
            .foregroundStyle(NewUITokens(scheme: scheme).muted)
            .accessibilityLabel(label)
    }

    /// The matched word is heavier and sits on a faint mark, never a colour.
    private func excerptText(_ excerpt: String, tokens: NewUITokens) -> Text {
        guard let match = hit.matchedText, let range = excerpt.range(of: match) else { return Text(verbatim: excerpt) }
        var attributed = AttributedString(excerpt)
        if let span = Range(range, in: attributed) {
            attributed[span].font = .system(size: TypeScale.caption, weight: .semibold)
            attributed[span].foregroundColor = tokens.text
            attributed[span].backgroundColor = tokens.paletteMark
        }
        return Text(attributed)
    }

    private struct Style: ButtonStyle {
        let tokens: NewUITokens
        let selected: Bool

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: Radius.popover, style: .continuous)
            configuration.label
                .background(fill(pressed: configuration.isPressed), in: shape)
                .contentShape(shape)
        }

        private func fill(pressed: Bool) -> Color {
            if pressed { return tokens.press }
            return selected ? tokens.paletteSelection : .clear
        }
    }
}

/// "All files (12)" and "Show 3 matches in this document", aligned under a row's text.
struct NewPaletteLink: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        NewHomeButton(radius: Radius.small, action: action) {
            HStack(spacing: Space.s4) {
                Text(title)
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(Type.captionEmphasis)
            .foregroundStyle(tokens.muted)
            .padding(.horizontal, Space.s6)
            .frame(height: 24)
        }
        .padding(.leading, NewSearchPalette.inset + NewSearchPalette.iconColumn + NewSearchPalette.iconGap - Space.s6)
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "184 files not searched inside", and the way to save them: the course's own preview, which asks first.
struct NewPaletteUnsearched: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var savingCourse: Int?
    let count: Int
    /// The course searched, or nil when the student picks one of `courses`.
    let course: Int?
    let courses: [(course: Course, count: Int)]
    /// The preview is gone, so the field can take the keyboard back.
    let closed: () -> Void

    var body: some View {
        HStack(spacing: Space.s4) {
            Text("\(fileCountLabel(count)) not searched inside")
                .accessibilityIdentifier("search.unsearched")
            control
                .disabled(model.account?.files.offline.progress != nil)
                .help("Search looks inside files saved on this Mac")
                .accessibilityHint("Shows the size and asks before downloading")
                .accessibilityIdentifier("search.unsearched.download")
                .popover(isPresented: Binding(get: { savingCourse != nil }, set: { if !$0 { savingCourse = nil } }),
                         arrowEdge: .bottom) {
                    if let savingCourse {
                        OfflineFilesPreview(scope: .init(courseId: savingCourse)) { self.savingCourse = nil }
                    }
                }
        }
        .onChange(of: savingCourse) { _, saving in
            if saving == nil { closed() }
        }
    }

    @ViewBuilder private var control: some View {
        if let course {
            NewHomeButton(radius: Radius.small, action: { savingCourse = course }) { label }
        } else {
            Menu {
                ForEach(courses, id: \.course.courseId) { item in
                    Button("\(item.course.displayTitle) (\(item.count.formatted()))") { savingCourse = item.course.courseId }
                }
            } label: {
                label
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private var label: some View {
        Text("Download…")
            .font(Type.captionEmphasis)
            .foregroundStyle(NewUITokens(scheme: scheme).text)
            .padding(.horizontal, Space.s6)
            .frame(height: 24)
            .contentShape(Rectangle())
    }
}

/// One line saying what was found and an action, centred; no essays.
struct NewPaletteEmpty: View {
    @Environment(\.colorScheme) private var scheme
    let line: String
    let showsSpinner: Bool
    var action: (title: String, run: () -> Void)?
    var tryOnline: (() -> Void)?

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        VStack(spacing: Space.s12) {
            if showsSpinner {
                Spinner()
            } else {
                Text(line)
                    .font(.system(size: TypeScale.body, weight: .medium))
                    .foregroundStyle(tokens.muted)
                    .multilineTextAlignment(.center)
            }
            if !showsSpinner {
                HStack(spacing: Space.s8) {
                    if let action { primary(action.title, action.run) }
                    if let tryOnline {
                        NewHomeButton(shaped: true, radius: 15, action: tryOnline) {
                            Label("Try online", systemImage: Symbol.searchOnline)
                                .font(.system(size: TypeScale.control, weight: .semibold))
                                .foregroundStyle(tokens.text)
                                .padding(.horizontal, Space.s12)
                                .frame(height: 30)
                        }
                        .background(tokens.tint, in: Capsule())
                        .help("Search your institution’s itslearning site")
                        .accessibilityHint("Searches your institution’s itslearning site")
                        .accessibilityIdentifier("search.online.try")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .padding(.horizontal, NewSearchPalette.inset * 2)
    }

    private func primary(_ title: String, _ run: @escaping () -> Void) -> some View {
        let tokens = NewUITokens(scheme: scheme)
        return NewHomeButton(shaped: true, radius: 15, focusAppearance: .init(onSolid: tokens.primaryInk), action: run) {
            Text(title)
                .font(.system(size: TypeScale.control, weight: .semibold))
                .padding(.horizontal, Space.s16)
                .frame(height: 30)
        }
        .foregroundStyle(tokens.primaryInk)
        .background(tokens.primaryFill, in: Capsule())
    }
}
