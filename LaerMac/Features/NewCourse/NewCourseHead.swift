import LaerCore
import SwiftUI

extension CourseTab {
    /// The tabs the redesigned course head offers. Participants and Grades get no tab for now.
    static let redesigned: [CourseTab] = [.plans, .materials, .updates, .calendar]

    /// The redesigned name: Files is Resources there.
    var redesignedTitle: String {
        switch self {
        case .materials: String(localized: "Resources")
        default: title
        }
    }
}

/// The one head every course tab shares: the course's name, its tabs, Today (Plans only), one search
/// field that filters the current tab, and a ⋯ menu. The website is a fallback, so Open on the website sits in
/// that menu, never as a button of its own; in Plans the menu also holds Search Plans, whose field shows only
/// once opened (owner, 8 Dec 2026). The controls are flat, the tabs and the
/// field on a faint tint, Today and ⋯ plain until pointed at (owner, 21 Dec 2026, replacing glass). Nothing solid
/// sits behind the row: content scrolls under it, and in Plans the topic pinned beside the name is the list's own
/// heading. It is one 28 pt row with 6 pt clearance.
struct NewCourseHead: View {
    nonisolated static let controlHeight: CGFloat = Size.control
    /// Head band: the 28 pt controls plus 6 pt above and below (owner, 10 Dec 2026: denser chrome).
    nonisolated static let band: CGFloat = controlHeight + Space.s12
    /// The course's name: legible, and quieter than the topic that pins beside it in Plans (20 pt semibold).
    nonisolated static let titleSize: CGFloat = TypeScale.subheading
    /// The soft edge below the band where content fades in from under the head. A plan the list scrolls
    /// to sits just below it, so its first line is never dimmed.
    nonisolated static let fade: CGFloat = 12
    static let searchWidth: CGFloat = 220

    @Environment(\.colorScheme) private var scheme
    @State private var searchOpen = false
    @State private var todayWidth: CGFloat = 0
    /// Also measured on the other tabs, where there is no layout to tell: Plans takes it from here when it is shown.
    /// One width for each way the tabs are shown. A row that comes back as it was does not tell its width again.
    @State private var controlsWidths: [TabStyle: CGFloat] = [:]
    @State private var shownTabs: TabStyle?
    private var controlsWidth: CGFloat? { shownTabs.flatMap { controlsWidths[$0] } }
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedTab: CourseTab?
    /// The field lost the keyboard to global Search: it takes it back when Search is dismissed.
    @State private var searchYieldedToPalette = false
    /// The hand-back is waiting for the pass after the palette leaves; Search opening again cancels it.
    @State private var searchReturning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let title: String
    let tabs: [CourseTab]
    let selection: CourseTab
    let select: (CourseTab) -> Void
    @Binding var query: String
    /// Counts the searches ended from the list, which take the field with them.
    var searchEndings = 0
    /// Nil when the current tab has nothing to search.
    let searchLabel: String?
    let showsToday: Bool
    let today: () -> Void
    /// The course has a plan ahead, so Today has somewhere to go. Its room is then kept on every tab; a finished
    /// course has no Today at all.
    var hasToday = true
    let hasWebsite: Bool
    let openWebsite: () -> Void
    /// ⌘F focuses the search field (Plans, owner 8 Dec 2026).
    var findsOnCommandF = false
    /// The search field stays hidden until opened from the ⋯ menu or ⌘F (Plans, owner 8 Dec 2026). Its room
    /// is kept either way, so opening it moves nothing.
    var searchInMenu = false
    var showDescriptions: Binding<Bool>?
    /// Global Search is open over the course, and how often it was dismissed without opening a result.
    var paletteIsOpen = false
    var paletteDismissals = 0
    /// Plans: where the list's topic pins beside the name; the head reports where its controls start.
    var layout: NewCourseHeadLayout?
    var margins = NewCourseMetrics.Margins(leading: Space.pageEdge, trailing: Space.pageEdge)

    /// What the course's name keeps before the tabs fall back to the menu. The name truncates; a tab never does.
    nonisolated static let titleFloor: CGFloat = 96
    /// The least of the name the narrowest head shows, a few letters and an ellipsis; with less room it hides.
    static let compactTitleFloor: CGFloat = 64
    /// The narrowest an open search field gets beside the name in the narrowest head.
    static let compactSearchFloor: CGFloat = 110

    /// What the course's whole name takes, which a topic pins beside only where it fits.
    static func nameWidth(_ title: String) -> CGFloat {
        WholeWordText.whole(title, font: titleFont)
    }
    private static var titleFont: NSFont { .systemFont(ofSize: titleSize, weight: .semibold) }

    private enum TabStyle { case segmented, menu }
    /// Told by the row that is shown, of those that `ViewThatFits` chooses from.
    private struct ShownTabs: PreferenceKey {
        static var defaultValue: TabStyle? { nil }
        static func reduce(value: inout TabStyle?, nextValue: () -> TabStyle?) { value = value ?? nextValue() }
    }
    private enum SearchStyle { case field, collapsed }
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(.segmented, .field, today: true)
            row(.menu, .field, today: true)
            row(.menu, .collapsed, today: true)
            row(.menu, .collapsed, today: false)
            compactRow
        }
        .onPreferenceChange(ShownTabs.self) { shown in
            if let shown { shownTabs = shown }
        }
        .onChange(of: layout == nil ? nil : controlsWidth.map { $0 + margins.trailing }, initial: true) { _, room in
            if let layout, let room, layout.controlsRoom != room { layout.controlsRoom = room }
        }
        .padding(.leading, margins.leading)
        .padding(.trailing, margins.trailing)
        .frame(height: Self.band)
        .background {
            if findsOnCommandF, searchLabel != nil {
                NewCourseFindShortcut {
                    searchOpen = true
                    // The field is built once open; it takes focus on the next pass.
                    DispatchQueue.main.async { searchFocused = true }
                }
            }
        }
        .onChange(of: searchEndings) { searchOpen = false; searchFocused = false }
        .onChange(of: selection) { searchOpen = false; searchYieldedToPalette = false; searchReturning = false }
        // A field opened from the menu goes away again once it is left empty, unless global Search took the
        // keyboard from it: that one hands it back.
        .onChange(of: searchFocused) { _, focused in
            if focused {
                searchYieldedToPalette = false
            } else if query.isEmpty, !paletteIsOpen, !searchYieldedToPalette {
                searchOpen = false
            }
        }
        // Esc or a click outside Search returns the keyboard to the field it came from. Opening a result
        // moves on instead and leaves focus where the result puts it.
        .onChange(of: paletteDismissals) {
            guard searchYieldedToPalette else { return }
            searchReturning = true
            // The palette's field is still leaving: the field takes the keyboard on the next pass, unless Search
            // opened again by then.
            DispatchQueue.main.async {
                guard searchReturning else { return }
                searchReturning = false
                searchFocused = true
            }
        }
        // Declared after the dismissal's, which runs first in the same update: a field that is neither getting the
        // keyboard back nor holding it means a result was opened, so it is let go as it would have been without Search.
        .onChange(of: paletteIsOpen) { _, open in
            if open {
                // The field holds the keyboard as Search opens, and Search's own field takes it a moment later.
                searchReturning = false
                searchYieldedToPalette = searchYieldedToPalette || (searchFocused && (searchOpen || !query.isEmpty))
                return
            }
            guard searchYieldedToPalette, !searchReturning else { return }
            searchYieldedToPalette = false
            if query.isEmpty { searchOpen = false }
        }
    }

    /// Whether the search field is out of sight: a tab with nothing to search, or one whose field waits in the menu.
    private var searchHidden: Bool {
        searchLabel == nil || (searchInMenu && !searchOpen && query.isEmpty)
    }

    /// The course's name, always: it never changes while the list scrolls (owner, 9 Dec 2026). It takes the
    /// room the controls on the right leave it and ends on a whole word where it is cut.
    /// Its ideal width is its floor, so the head's fallbacks go by the room the name needs at least, as the
    /// tabs, search and Today then take theirs first.
    /// `hugs`: it takes only the room its text needs, leaving the rest to the topic beside it.
    /// `room`: the most it shows in Plans, where it keeps left of the topic pinned beside it; the whole name stays in its tooltip and for VoiceOver.
    private func titleView(minWidth: CGFloat, hugs: Bool = false, room: CGFloat? = nil) -> some View {
        WholeWordName(name: title, native: Self.titleFont) { shown in
            Text(verbatim: shown)
                .foregroundStyle(tokens.text)
                // On the text alone: the room around it belongs to the list scrolling under the head.
                .help(title)
                .accessibilityLabel(title)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("course.title")
                // Keep the decorative fade outside the title's accessibility frame.
                .background { NewCourseHalo(tokens: tokens) }
        }
            .font(.system(size: Self.titleSize, weight: .semibold))
            .frame(minWidth: room.map { min(minWidth, $0) } ?? minWidth, idealWidth: minWidth,
                   maxWidth: hugs ? room : .infinity, alignment: .leading)
            .frame(height: Self.controlHeight)
            .padding(.trailing, Space.s6)
    }

    /// The narrowest head, as beside a reader at half screen: Today drops, and search on any tab moves into the
    /// ⋯ menu, so the menu always stays whole on screen. The name keeps at least a few letters, or hides when
    /// even that leaves no room: never a stub of a letter or two. Whether it shows goes by the widest tab's
    /// label, so it never comes and goes as the tab changes. An opened field takes the tabs' place, beside the
    /// name while both fit.
    private var compactRow: some View {
        ViewThatFits(in: .horizontal) {
            compactRow(showsName: true)
            compactRow(showsName: false)
        }
    }

    private func compactRow(showsName: Bool) -> some View {
        HStack(spacing: 8) {
            if searchLabel != nil, searchOpen || !query.isEmpty {
                // The name stays beside an open field wherever there is room for both (owner, 9 Dec 2026: the
                // name "never changes"); the field takes what the name's few letters leave.
                if showsName { titleView(minWidth: Self.compactTitleFloor) }
                field(label: searchLabel ?? "", width: nil)
                    .frame(minWidth: Self.compactSearchFloor)
                    .layoutPriority(1)
            } else if showsName {
                titleView(minWidth: Self.compactTitleFloor)
                ZStack(alignment: .trailing) {
                    ForEach(tabs, id: \.self) { tabLabel($0).hidden() }
                    tabMenu(compressible: false)
                }
                .layoutPriority(1)
            } else {
                Spacer(minLength: 0)
                // Below its own width the tab's name truncates here rather than push ⋯ off screen.
                tabMenu(compressible: true).layoutPriority(1)
            }
            // The open field took the tab menu's place, so the tabs move into ⋯ rather than leave no way to switch.
            if hasWebsite || searchLabel != nil || showDescriptions != nil {
                moreMenu(searchInMenu: true, tabsInMenu: searchLabel != nil && (searchOpen || !query.isEmpty), pinsInMenu: true).layoutPriority(2)
            }
        }
    }

    private func row(_ tabStyle: TabStyle, _ searchStyle: SearchStyle, today showsTodayHere: Bool) -> some View {
        HStack(spacing: 8) {
            // The name, then open canvas: in Plans the list's topic pins there, on the name's baseline, and
            // content scrolls through it. A hidden search field's room is asked for either way, so opening it moves
            // no control; until then a long name shows in it.
            HStack(spacing: 0) {
                titleView(minWidth: Self.titleFloor, hugs: true, room: layout?.titleRoom).layoutPriority(1)
                Color.clear
                    .frame(minWidth: 0,
                           idealWidth: searchHidden ? searchRoom(searchStyle) + Space.s8 : 0,
                           maxWidth: .infinity, maxHeight: 0)
            }
            // Today, the search field, then the tabs and ⋯ on the right (owner, 9 Dec 2026: "move the course
            // tab switch to the right"), so the name alone holds the left. Today and the field take their room on
            // every tab, shown or not, so the tabs never move as you switch between them, and they fall back to
            // the menu at the same width wherever you are. Today sits left of the tabs, so its empty room on the
            // other tabs never leaves a hole between them and ⋯ (audit, 22 Dec 2026).
            if showsTodayHere, let pins { pinsMenu(pins) }
            if showsTodayHere, hasToday {
                todayControl
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { todayWidth = $0 }
            }
            if !searchHidden { search(label: searchLabel ?? "", style: searchStyle) }
            // The room the controls take at the trailing edge, which a topic pinned in the row stays clear of: an open
            // search field's included. The topic never moves sideways; an opened field shortens its line. A wider or
            // narrower window changes nothing here.
            HStack(spacing: 8) {
                switch tabStyle {
                case .segmented: tabBar
                case .menu: tabMenu(compressible: false)
                }
                if hasWebsite || (searchInMenu && searchLabel != nil) { moreMenu(searchInMenu: searchInMenu, pinsInMenu: !showsTodayHere) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { controlsWidths[tabStyle] = $0 }
            .preference(key: ShownTabs.self, value: tabStyle)
            .onChange(of: controlsBeforeTabs(searchStyle, today: showsTodayHere), initial: true) { _, room in
                if let layout, layout.searchRoom != room { layout.searchRoom = room }
            }
        }
    }

    /// What the search field and Today take before the tabs, which a topic pinned in the row stays clear of.
    private func controlsBeforeTabs(_ style: SearchStyle, today: Bool) -> CGFloat {
        (searchHidden ? 0 : visibleSearchWidth(style) + Space.s8) + (today && hasToday ? todayWidth + Space.s8 : 0)
            + (today && pins != nil ? Self.controlHeight + Space.s8 : 0)
    }

    /// The course's pinned plans, while there are any and the list they lead to is shown.
    private var pins: [NewCourseHeadLayout.Pin]? {
        guard let pins = layout?.pins, !pins.isEmpty, query.isEmpty else { return nil }
        return pins
    }

    private func pinItems(_ pins: [NewCourseHeadLayout.Pin]) -> some View {
        ForEach(pins) { pin in
            Button { layout?.go(to: pin) } label: {
                Text(verbatim: [pin.title, pin.date].compactMap { $0 }.joined(separator: "  ·  "))
            }
        }
    }

    private func pinsMenu(_ pins: [NewCourseHeadLayout.Pin]) -> some View {
        Menu { pinItems(pins) } label: {
            Label("Pinned", systemImage: Symbol.planPinned)
                .labelStyle(.iconOnly)
                .font(.system(size: GlyphSize.row))
                .frame(width: Self.controlHeight, height: Self.controlHeight)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(CourseHeadButtonStyle(tokens: tokens))
        .menuIndicator(.hidden)
        .fixedSize()
        .focusEffectDisabled()
        .accessibilityLabel("Pinned")
        .help("Pinned")
        .accessibilityIdentifier("course.pins")
    }

    private var todayControl: some View {
        todayButton.opacity(showsToday ? 1 : 0).allowsHitTesting(showsToday).accessibilityHidden(!showsToday)
    }

    // MARK: Tabs

    /// The tabs (owner, 21 Dec 2026, replacing the notification filter bar's glass look): one capsule on a faint tint, the chosen tab on a slightly stronger fill that slides to a clicked tab
    /// and snaps for the keyboard and Reduce Motion. No highlight, shadow or outline.
    private var tabBar: some View {
        HStack(spacing: Space.s2) {
            ForEach(tabs, id: \.self) { tab in
                let selected = tab == selection
                Button {
                    SegmentSlide.change(reduceMotion: reduceMotion) { select(tab) }
                } label: {
                    SegmentTitle(tab.redesignedTitle, selected: selected)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, Space.s12)
                        .frame(height: Size.controlSmall)
                }
                .buttonStyle(CourseSegmentStyle(tokens: tokens, selected: selected, focused: focusedTab == tab))
                .segmentPillAnchor(selected)
                .focused($focusedTab, equals: tab)
                .focusEffectDisabled()
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(tab.identifier)
            }
        }
        .segmentPill(selection: selection) { Capsule().fill(tokens.switchChosen) }
        .padding(Space.s2)
        .frame(height: Self.controlHeight)
        .fixedSize(horizontal: true, vertical: false)
        .background(CourseHeadMatte(tokens: tokens))
        .accessibilityElement(children: .contain)
    }

    private func tabMenu(compressible: Bool) -> some View {
        Menu {
            ForEach(tabs, id: \.self) { tab in
                Button(tab.redesignedTitle) { select(tab) }
            }
        } label: {
            tabLabel(selection)
                .foregroundStyle(tokens.text)
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: !compressible, vertical: true)
        .background(CourseHeadMatte(tokens: tokens))
        .accessibilityLabel("Course tab")
        .accessibilityValue(selection.redesignedTitle)
    }

    private func tabLabel(_ tab: CourseTab) -> some View {
        HStack(spacing: Space.s4) {
            Text(tab.redesignedTitle).font(NewUITokens.font(.control, .medium))
                .lineLimit(1)
                .truncationMode(.tail)
            Image(systemName: Symbol.expand).font(.system(size: GlyphSize.micro, weight: .semibold))
        }
        .padding(.horizontal, Space.s12)
        .frame(height: Self.controlHeight)
    }

    // MARK: Today, search, more

    private var todayButton: some View {
        Button(action: today) {
            Text("Today")
                .font(NewUITokens.font(.control))
                .padding(.horizontal, Space.s12)
                .frame(height: Self.controlHeight)
                .contentShape(Capsule())
        }
        .buttonStyle(CourseHeadButtonStyle(tokens: tokens))
        .focusEffectDisabled()
        .accessibilityIdentifier("course.today")
    }

    /// The search field itself: a fixed width, so typing and the clear button never move it, or nil to fill
    /// what the compact head leaves it.
    private func field(label: String, width: CGFloat?) -> some View {
        NewCourseRenders.note(.searchField)
        return HStack(spacing: Space.s6) {
            Image(systemName: Symbol.search)
                .font(.system(size: GlyphSize.control, weight: .medium))
                .foregroundStyle(tokens.muted)
                .accessibilityHidden(true)
            RememberingTextField(label: label, text: $query, focus: $searchFocused,
                                 paletteIsOpen: paletteIsOpen, paletteDismissals: paletteDismissals)
                .textFieldStyle(.plain)
                .font(NewUITokens.font(.control))
                .foregroundStyle(tokens.text)
                .onExitCommand { query = ""; searchOpen = false; searchFocused = false }
                .accessibilityLabel(label)
                .accessibilityIdentifier("course.search")
            Button { query = ""; searchFocused = true } label: {
                Image(systemName: Symbol.clearField)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: GlyphSize.control))
                    .foregroundStyle(tokens.muted)
                    .frame(width: Size.controlSmall, height: Size.controlSmall)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(query.isEmpty ? 0 : 1)
            .allowsHitTesting(!query.isEmpty)
            .accessibilityLabel("Clear search")
        }
        .padding(.leading, Space.s12)
        .padding(.trailing, Space.s2)
        .frame(minWidth: width ?? 80, maxWidth: width ?? Self.searchWidth, minHeight: Self.controlHeight, maxHeight: Self.controlHeight)
        .background(CourseHeadMatte(tokens: tokens))
    }

    /// The room the search field takes in a row, shown or not.
    private func searchRoom(_ style: SearchStyle) -> CGFloat {
        style == .field ? Self.searchWidth : Self.controlHeight
    }

    private func visibleSearchWidth(_ style: SearchStyle) -> CGFloat {
        if style == .collapsed, searchOpen || !query.isEmpty { return 180 }
        return searchRoom(style)
    }

    /// A field that is not there takes no focus and is no tab stop: the row keeps only its room.
    @ViewBuilder private func search(label: String, style: SearchStyle) -> some View {
        if style == .field || searchOpen || !query.isEmpty {
            field(label: label, width: visibleSearchWidth(style))
        } else {
            Button {
                searchOpen = true
                searchFocused = true
            } label: {
                Image(systemName: Symbol.search)
                    .font(.system(size: GlyphSize.control, weight: .medium))
                    .frame(width: Self.controlHeight, height: Self.controlHeight)
                    .contentShape(Circle())
            }
            .buttonStyle(CourseHeadButtonStyle(tokens: tokens))
            .focusEffectDisabled()
            .accessibilityLabel(label)
            .help(label)
        }
    }

    /// The head's ⋯ menu: Search Plans (Plans) and Open on the website, the fallback for anything Laer lacks.
    private func moreMenu(searchInMenu: Bool, tabsInMenu: Bool = false, pinsInMenu: Bool = false) -> some View {
        Menu {
            if tabsInMenu {
                Picker("Course tab", selection: Binding(get: { selection }, set: { select($0) })) {
                    ForEach(tabs, id: \.self) { Text($0.redesignedTitle).tag($0) }
                }
                .pickerStyle(.inline)
                .accessibilityIdentifier("course.tabMenu")
                Divider()
            }
            if searchInMenu, let searchLabel {
                Button {
                    searchOpen = true
                    // The menu gives focus back as it closes; the field takes it after that.
                    DispatchQueue.main.async { searchFocused = true }
                } label: {
                    Label(searchLabel, systemImage: Symbol.search)
                }
            }
            if pinsInMenu, let pins {
                Menu { pinItems(pins) } label: { Label("Pinned", systemImage: Symbol.planPinned) }
            }
            if let showDescriptions {
                Toggle("Show all descriptions", isOn: showDescriptions)
            }
            if hasWebsite {
                Button(action: openWebsite) {
                    Label("Open on the website", systemImage: Symbol.website)
                }
                .accessibilityIdentifier("course.website")
            }
        } label: {
            // The name lives in the label itself as well: macOS 27 drops a Menu's accessibilityLabel, and
            // VoiceOver must still read "More".
            Label("More", systemImage: Symbol.actions)
                .labelStyle(.iconOnly)
                .font(.system(size: GlyphSize.control, weight: .medium))
                .frame(width: Self.controlHeight, height: Self.controlHeight)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(CourseHeadButtonStyle(tokens: tokens))
        .menuIndicator(.hidden)
        .fixedSize()
        .focusEffectDisabled()
        .accessibilityLabel("More")
        .help("More")
        .accessibilityIdentifier("course.more")
    }
}

/// A plain head control (Today, ⋯, the search icon): nothing behind it at rest, a faint fill under the pointer
/// that comes at once and goes quickly, and a little more while pressed. At rest it has the ink of the tabs not chosen, so
/// the chosen tab is the row's one strong word.
private struct CourseHeadButtonStyle: ButtonStyle {
    let tokens: NewUITokens
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed || hovered ? tokens.text : tokens.muted)
            .background {
                Capsule().fill(configuration.isPressed ? tokens.press : hovered ? tokens.hover : .clear)
            }
            // Its own soft canvas backing, so it stays readable over plans scrolling under the head.
            .background { NewCourseHalo(tokens: tokens, horizontal: Space.s2) }
            .highlightOnHover { hovered = $0 }
    }
}

/// One segment of the head's tab switch: the chosen one in the text ink on the
/// sliding fill (drawn once by `segmentPill`, deepened here while focused or pressed), the others muted, with a
/// fill lighter than the chosen one's under the keyboard, so nothing reads as a second choice. The switch has a
/// shape of its own, so the pointer adds none.
private struct CourseSegmentStyle: ButtonStyle {
    let tokens: NewUITokens
    let selected: Bool
    let focused: Bool

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = selected ? (focused || configuration.isPressed ? tokens.selectionOnPill : .clear)
            : configuration.isPressed ? tokens.press : focused ? tokens.hover : .clear
        configuration.label
            .foregroundStyle(selected ? tokens.text : tokens.muted)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
    }
}

/// The head's flat control surface: a faint tint, laid over the canvas so content
/// scrolling under the head on Resources, Updates and Calendar never shows through a control.
private struct CourseHeadMatte: View {
    let tokens: NewUITokens

    var body: some View {
        Capsule().fill(tokens.canvas).overlay(Capsule().fill(tokens.switchTrack))
    }
}

/// The search field's text field. Where `TextField(selection:)` exists (macOS 15), it keeps the caret across
/// global Search; before that the field comes back with its text selected.
private struct RememberingTextField: View {
    @Environment(\.colorScheme) private var scheme
    let label: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    let paletteIsOpen: Bool
    let paletteDismissals: Int

    var body: some View {
        if #available(macOS 15, *) {
            Remembering(label: label, text: $text, focus: focus, paletteIsOpen: paletteIsOpen, paletteDismissals: paletteDismissals)
        } else {
            TextField(label, text: $text, prompt: Text(label).foregroundStyle(NewUITokens(scheme: scheme).muted)).focused(focus)
        }
    }

    /// Keeps the caret or selection of a field that gives up the keyboard to global Search and takes it back:
    /// without it the field comes back with all its text selected, and the next key replaces it. SwiftUI resets
    /// the selection as the field loses focus, so it is taken as Search opens and put back once the field has
    /// focus again.
    @available(macOS 15, *)
    private struct Remembering: View {
        @Environment(\.colorScheme) private var scheme
        let label: String
        @Binding var text: String
        var focus: FocusState<Bool>.Binding
        let paletteIsOpen: Bool
        let paletteDismissals: Int
        @State private var selection: TextSelection?
        @State private var held: TextSelection?
        @State private var returning = false

        var body: some View {
            TextField(label, text: $text, selection: $selection, prompt: Text(label).foregroundStyle(NewUITokens(scheme: scheme).muted))
                .focused(focus)
                .onChange(of: paletteIsOpen) { _, open in
                    // Only as it opens: it closes with the dismissal that is about to hand the selection back.
                    guard open else { return }
                    held = focus.wrappedValue ? selection : nil
                    returning = false
                }
                .onChange(of: paletteDismissals) { returning = held != nil }
                .onChange(of: focus.wrappedValue) { _, focused in
                    guard focused, returning else { return }
                    returning = false
                    selection = held
                }
        }
    }
}

/// ⌘F to the course's search field, except while a file is open beside the content: its reader's Find takes
/// ⌘F then. It alone reads which file is open, so opening one does not redraw the head.
private struct NewCourseFindShortcut: View {
    @Environment(AppModel.self) private var model
    let focus: () -> Void

    var body: some View {
        if model.reader.item == nil {
            Button("Find", action: focus)
                .shortcut(.find)
                .focusable(false)
                .opacity(0)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
