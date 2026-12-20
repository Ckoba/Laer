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
/// once opened (owner, 8 Dec 2026). Only the tabs, Today, the field and the ⋯ button are glass; the name sits on the canvas. Nothing
/// solid sits behind the row: content scrolls under it and shows through the glass. It is one 30 pt row with
/// 8 pt clearance.
struct NewCourseHead: View {
    nonisolated static let controlHeight: CGFloat = Size.control
    /// Head band: the 28 pt controls plus 6 pt above and below (owner, 10 Dec 2026: denser chrome).
    nonisolated static let band: CGFloat = controlHeight + Space.s12
    /// The soft edge below the band where content fades in from under the head. A plan the list scrolls
    /// to sits just below it, so its first line is never dimmed.
    nonisolated static let fade: CGFloat = 12
    static let searchWidth: CGFloat = 220

    @Environment(\.colorScheme) private var scheme
    @State private var searchOpen = false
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
    /// Nil when the current tab has nothing to search.
    let searchLabel: String?
    let showsToday: Bool
    let today: () -> Void
    let hasWebsite: Bool
    let openWebsite: () -> Void
    /// The leading edge shared with the content under it.
    let edge: CGFloat
    /// ⌘F focuses the search field (Plans, owner 8 Dec 2026).
    var findsOnCommandF = false
    /// The search field stays hidden until opened from the ⋯ menu or ⌘F (Plans, owner 8 Dec 2026). Its room
    /// is kept either way, so opening it moves nothing.
    var searchInMenu = false
    var showDescriptions: Binding<Bool>?
    /// Global Search is open over the course, and how often it was dismissed without opening a result.
    var paletteIsOpen = false
    var paletteDismissals = 0

    /// What the course's name keeps before the tabs fall back to the menu. The name truncates; a tab never does.
    static let titleFloor: CGFloat = 96
    /// The least of the name the narrowest head shows, a few letters and an ellipsis; with less room it hides.
    static let compactTitleFloor: CGFloat = 64
    /// The narrowest an open search field gets beside the name in the narrowest head.
    static let compactSearchFloor: CGFloat = 110

    private enum TabStyle { case segmented, menu }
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
        .padding(.horizontal, edge)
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
    /// room the controls on the right leave it and truncates at its end.
    /// Its ideal width is its floor, so the head's fallbacks go by the room the name needs at least, as the
    /// tabs, search and Today then take theirs first.
    private func titleView(minWidth: CGFloat) -> some View {
        Text(verbatim: title)
            .font(NewUITokens.font(.subheading, .semibold))
            .foregroundStyle(tokens.text)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(minWidth: minWidth, idealWidth: minWidth, maxWidth: .infinity, alignment: .leading)
            .frame(height: Self.controlHeight)
            .help(title)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("course.title")
            // The name sits on the canvas, with no band behind the head: a soft canvas halo keeps it
            // readable while plans scroll under it.
            .background {
                Capsule().fill(tokens.canvas).padding(.horizontal, -Space.s8).padding(.vertical, 1).blur(radius: 7)
            }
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
            moreMenu(searchInMenu: true, tabsInMenu: searchLabel != nil && (searchOpen || !query.isEmpty)).layoutPriority(2)
        }
    }

    private func row(_ tabStyle: TabStyle, _ searchStyle: SearchStyle, today showsTodayHere: Bool) -> some View {
        HStack(spacing: 8) {
            titleView(minWidth: Self.titleFloor)
            // The search field's room, then the tabs, Today and ⋯ on the right (owner, 9 Dec 2026: "move the course
            // tab switch to the right"), so the name alone holds the left. Today and the field take their room on
            // every tab, shown or not, so the tabs never move as you switch between them, and they fall back to
            // the menu at the same width wherever you are. Today sits right beside the ⋯ menu (owner, 8 Dec 2026).
            search(label: searchLabel ?? "", style: searchStyle)
                .opacity(searchHidden ? 0 : 1)
                .allowsHitTesting(!searchHidden)
                .accessibilityHidden(searchHidden)
            switch tabStyle {
            case .segmented: tabBar
            case .menu: tabMenu(compressible: false)
            }
            if showsTodayHere { todayControl }
            if hasWebsite || (searchInMenu && searchLabel != nil) { moreMenu(searchInMenu: searchInMenu) }
        }
    }

    private var todayControl: some View {
        todayButton.opacity(showsToday ? 1 : 0).allowsHitTesting(showsToday).accessibilityHidden(!showsToday)
    }

    // MARK: Tabs

    /// The notification filter bar's look (owner, 8 Dec 2026): one glass capsule, the chosen tab on a raised
    /// pill that slides to a clicked tab and snaps for the keyboard and Reduce Motion.
    private var tabBar: some View {
        HStack(spacing: Space.s2) {
            ForEach(tabs, id: \.self) { tab in
                let selected = tab == selection
                Button {
                    SegmentSlide.change(reduceMotion: reduceMotion) { select(tab) }
                } label: {
                    Text(tab.redesignedTitle)
                        .font(NewUITokens.font(.control, .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, Space.s12)
                        .frame(height: Size.controlSmall)
                }
                .buttonStyle(FilterSegmentStyle(tokens: tokens, selected: selected, focused: focusedTab == tab))
                .segmentPillAnchor(selected)
                .focused($focusedTab, equals: tab)
                .focusEffectDisabled()
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(tab.identifier)
            }
        }
        .segmentPill(selection: selection) {
            FilterSegmentPill(tokens: tokens, focused: focusedTab == selection)
        }
        .padding(Space.s2)
        .frame(height: Self.controlHeight)
        .fixedSize(horizontal: true, vertical: false)
        .newUIGlass(in: Capsule())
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
        .newUIGlass(in: Capsule())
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
                .font(NewUITokens.font(.control, .medium))
                .foregroundStyle(tokens.text)
                .padding(.horizontal, Space.s12)
                .frame(height: Self.controlHeight)
                .contentShape(Capsule())
        }
        .buttonStyle(CourseGlassButtonStyle(tokens: tokens))
        .focusEffectDisabled()
        .newUIGlass(in: Capsule())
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
        .newUIGlass(in: Capsule())
    }

    @ViewBuilder private func search(label: String, style: SearchStyle) -> some View {
        if searchHidden {
            // Only its room: a field that is not there takes no focus and is no tab stop.
            Color.clear.frame(width: style == .field ? Self.searchWidth : Self.controlHeight, height: Self.controlHeight)
        } else if style == .field || searchOpen || !query.isEmpty {
            field(label: label, width: style == .field ? Self.searchWidth : 180)
        } else {
            Button {
                searchOpen = true
                searchFocused = true
            } label: {
                Image(systemName: Symbol.search)
                    .font(.system(size: GlyphSize.control, weight: .medium))
                    .foregroundStyle(tokens.text)
                    .frame(width: Self.controlHeight, height: Self.controlHeight)
                    .contentShape(Circle())
            }
            .buttonStyle(CourseGlassButtonStyle(tokens: tokens))
            .focusEffectDisabled()
            .newUIGlass(in: Circle())
            .accessibilityLabel(label)
            .help(label)
        }
    }

    /// The head's ⋯ menu: Search Plans (Plans) and Open on the website, the fallback for anything Laer lacks.
    private func moreMenu(searchInMenu: Bool, tabsInMenu: Bool = false) -> some View {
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
                .foregroundStyle(tokens.text)
                .frame(width: Self.controlHeight, height: Self.controlHeight)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(CourseGlassButtonStyle(tokens: tokens))
        .menuIndicator(.hidden)
        .fixedSize()
        .focusEffectDisabled()
        .newUIGlass(in: Circle())
        .accessibilityLabel("More")
        .help("More")
        .accessibilityIdentifier("course.more")
    }
}

/// A round or capsule glass control that darkens a little under the pointer and when pressed.
private struct CourseGlassButtonStyle: ButtonStyle {
    let tokens: NewUITokens
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Capsule().fill(configuration.isPressed ? tokens.press : hovered ? tokens.hover : .clear)
            }
            .onHover { hovered = $0 }
    }
}

/// The search field's text field. Where `TextField(selection:)` exists (macOS 15), it keeps the caret across
/// global Search; before that the field comes back with its text selected.
private struct RememberingTextField: View {
    let label: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    let paletteIsOpen: Bool
    let paletteDismissals: Int

    var body: some View {
        if #available(macOS 15, *) {
            Remembering(label: label, text: $text, focus: focus, paletteIsOpen: paletteIsOpen, paletteDismissals: paletteDismissals)
        } else {
            TextField(label, text: $text).focused(focus)
        }
    }

    /// Keeps the caret or selection of a field that gives up the keyboard to global Search and takes it back:
    /// without it the field comes back with all its text selected, and the next key replaces it. SwiftUI resets
    /// the selection as the field loses focus, so it is taken as Search opens and put back once the field has
    /// focus again.
    @available(macOS 15, *)
    private struct Remembering: View {
        let label: String
        @Binding var text: String
        var focus: FocusState<Bool>.Binding
        let paletteIsOpen: Bool
        let paletteDismissals: Int
        @State private var selection: TextSelection?
        @State private var held: TextSelection?
        @State private var returning = false

        var body: some View {
            TextField(label, text: $text, selection: $selection)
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
        if model.viewerItem == nil {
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
