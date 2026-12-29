import AppKit
import LaerCore
import SwiftUI

struct NewHomeNotifications: View {
    private enum Focus: Hashable {
        case list, undo, searchClear, filter(NewHomeNotification.Kind?)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: Focus?
    /// The row that holds the keyboard focus itself, or has a control that does. None while the list has it.
    @FocusState private var focusedRow: String?
    @State private var cursor: String?
    @State private var pointerListFocus = false
    /// The one row under the pointer. One value, so a row can never keep a hover fill once another has it, and a key press clears it.
    @State private var hoveredID: String?
    /// An arrow or return key drove the list since the pointer last acted on it: the pointer's hover shows no fill then,
    /// even for a row it rests on, so the keyboard row is the only one filled.
    @State private var keyboardDriven = false
    @State private var undoHovered = false
    @State private var rowEnds: [CGFloat] = []
    /// Where the opened row ends.
    @State private var openEnd: CGFloat?
    @State private var moreBelow = false
    /// Whether the cursor's row is at least partly in view. A change to the rows brings the focused row back
    /// only while it is, so a person who scrolled away is not pulled back to it.
    @State private var cursorOnScreen = true
    /// How many rows are built. More are built as the end of them comes near, so a long list opens as fast as a short one.
    @State private var builtRows = Self.rowBatch
    @State private var clearedBounce = 0
    /// Set by a pointer action that clears the last notification; the empty glyph consumes it.
    @State private var clearedPending = false
    /// `focus` says list, but only because the search field took the keyboard: no list focus, so no row fill and no arrow keys.
    @State private var focusIsFromSearchField = false
    /// Search just closed: focus goes back to the filters once the field has let go of the keyboard.
    @State private var restoringFilterFocus = false

    @Bindable var activity: NewHomeActivity
    let now: Date
    let inPopover: Bool
    var focusFilterOnAppear = false
    var popoverHeightLimit: CGFloat = 480
    let showUpdates: () -> Void
    var closePopover: () -> Void = {}
    var items: [NewHomeNotification]? = nil

    /// Search opened from the list leaves `focus` on the list, so what is typed there must be ruled out by the field itself.
    private var listFocused: Bool { focus == .list && !focusIsFromSearchField && !activity.searchFieldIsEditing }
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var rowInset: CGFloat { inPopover ? 4 : 10 }
    private var headerHeight: CGFloat { inPopover ? 52 : 46 }
    private static let barHeight: CGFloat = 34
    private var barTop: CGFloat { inPopover ? 10 : 0 }

    var body: some View {
        let all = items ?? activity.items(in: model)
        let stacks = NewHomeNotification.displayedStacks(all, filter: activity.filter, query: activity.query)
        let entries = activity.visibleItems(in: stacks)
        let visibleIDs = entries.map(\.id)
        let limit = Self.rowLimit(builtRows, cursor: cursor.flatMap(visibleIDs.firstIndex(of:)))
        let built = Self.built(stacks, open: activity.openStacks, limit: limit)
        let initials = SidebarCourseInitials.make(for: model.account?.courses.all ?? [], locale: locale)
        ScrollViewReader { scroll in
            ScrollView {
                // Overlaid, so the outgoing and incoming lists crossfade in place instead of stacking.
                ZStack(alignment: .top) {
                    VStack(spacing: 0) {
                        if let problem = activity.loadProblem(in: model) {
                            VStack(spacing: Space.s6) {
                                Text(problem).font(NewUITokens.font(.secondary)).foregroundStyle(tokens.muted)
                                if problem != AppModel.signedOutMessage {
                                    NewUIEmptyAction(title: "Retry", small: true) {
                                        Task { await activity.load(using: model, refreshing: true) }
                                    }
                                    .accessibilityIdentifier("home.redesigned.notifications.retry")
                                }
                            }
                            .padding(10)
                            .measureNotificationEnd(inPopover)
                        }
                        if entries.isEmpty { empty(all: all).measureNotificationEnd(inPopover) }
                        ForEach(built) { part in
                            group(part.stack, rows: part.rows, initials: initials, lastID: visibleIDs.last) { id in
                                cursor = id
                                NewHomeInput.animate(nil) { scroll.scrollTo(id) }
                            }
                        }
                    }
                    .id(activity.filter)
                    .transition(.opacity)
                }
                .coordinateSpace(name: "home-notification-rows")
                .padding(.horizontal, inPopover ? 6 : 0)
                .onGeometryChange(for: Bool.self) { geometry in
                    guard let viewport = geometry.bounds(of: .scrollView) else { return false }
                    return geometry.frame(in: .scrollView).maxY > viewport.height + 1
                } action: { moreBelow = $0 }
                .onGeometryChange(for: Int?.self) { [limit, hasMore = limit < entries.count] geometry in
                    // The count is the value, so rows that did not reach far enough ask again.
                    guard hasMore, let viewport = geometry.bounds(of: .scrollView) else { return nil }
                    return geometry.frame(in: .scrollView).maxY - viewport.height < Self.buildAhead ? limit : nil
                } action: { ending in
                    if let ending { builtRows = max(builtRows, ending + Self.rowBatch) }
                }
            }
            .contentMargins(.top, headerHeight, for: .scrollContent)
            .contentMargins(.bottom, inPopover ? 8 : 20, for: .scrollContent)
            .defaultScrollAnchor(.top)
            .scrollIndicators(inPopover ? .automatic : .never)
            .scrollTargetBehavior(NotificationRowEndScroll(rowEnds: inPopover ? rowEnds.map { $0 + headerHeight } : [], openEnd: openEnd.map { $0 + headerHeight }, topInset: headerHeight, bottomInset: 8))
            .mask {
                VStack(spacing: 0) {
                    Rectangle()
                    if !inPopover, moreBelow {
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 12)
                    }
                }
            }
            // The bar floats over the list: rows scroll under it, and the margin above reserves its height.
            .overlay(alignment: .top) {
                toolbar(all).padding(.horizontal, inPopover ? 10 : 0)
                    .padding(.top, barTop)
                    .frame(height: headerHeight, alignment: .top)
            }
            .keyboardList()
            .focused($focus, equals: .list)
            .accessibilityLabel("Notifications")
            .onChange(of: activity.focusList) { focusList(fromPointer: false) }
            .onChange(of: activity.searchIsOpen) { _, open in
                // The field still holds the keyboard until it is gone; focus goes back to the filters then (see below).
                restoringFilterFocus = !open
            }
            .onChange(of: focus) { _, target in
                // SwiftUI names the list focused when the search field takes the keyboard; it is not.
                focusIsFromSearchField = target == .list && activity.searchFieldIsEditing
                if restoringFilterFocus, !activity.searchIsOpen {
                    restoringFilterFocus = false
                    if target != .filter(activity.filter) { focus = .filter(activity.filter) }
                    activity.searchFocusReturned()
                    return
                }
                if target == .list, !activity.searchFieldIsEditing, let cursor { NewHomeInput.animate(nil) { scroll.scrollTo(cursor) } }
                if target != .list { pointerListFocus = false; keyboardDriven = false }
            }
            .onChange(of: cursor) { _, id in
                // A new cursor is scrolled to below, or is the row just clicked: either way it is in view.
                cursorOnScreen = true
                if !pointerListFocus { hoveredID = nil }
                if listFocused, let id { NewHomeInput.animate(nil) { scroll.scrollTo(id) } }
            }
            .onChange(of: activity.selectedID) { _, id in
                // Opened by key at the end of the list, the row grows below it. A click leaves the list where it is.
                if listFocused, !pointerListFocus, let id, id == cursor { NewHomeInput.animate(nil) { scroll.scrollTo(id) } }
            }
            .onKeyPress(.upArrow) { withListFocus { step(entries, by: -1) } }
            .onKeyPress(.downArrow) { withListFocus { step(entries, by: 1) } }
            .onMoveCommand { direction in
                // The popover can deliver arrows as AppKit movement commands.
                switch direction {
                case .up: _ = withListFocus { step(entries, by: -1) }
                case .down: _ = withListFocus { step(entries, by: 1) }
                default: break
                }
            }
            .onKeyPress(.rightArrow) { withListFocus { keyboardStack(stacks, expand: true) } }
            .onKeyPress(.leftArrow) { withListFocus { keyboardStack(stacks, expand: false) } }
            .onKeyPress(.return) { withListFocus { activate(stacks) } }
            .onKeyPress(.space) { withListFocus { activate(stacks) } }
            .onKeyPress(keys: [.deleteKey]) { press in
                guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
                return withListFocus { keyboardSettle(stacks) }
            }
            .onKeyPress(.deleteForward) { withListFocus { keyboardSettle(stacks) } }
            .onKeyPress(characters: CharacterSet(charactersIn: "z")) { press in
                guard NewHomeInput.handlesNotificationUndo(
                    listFocused: listFocused, hasUndo: !activity.undoIDs.isEmpty, modifiers: press.modifiers
                ) else { return .ignored }
                undo(animate: false)
                return .handled
            }
            .onChange(of: limit) { _, limit in builtRows = max(builtRows, limit) }
            .onChange(of: visibleIDs, initial: true) { previous, ids in
                let next = NewHomeActivity.cursor(cursor, afterChangingVisibleIDsFrom: previous, to: ids)
                if NewHomeNotifications.revealsCursorAfterRowsChange(
                    listFocused: listFocused, cursor: cursor, next: next, cursorOnScreen: cursorOnScreen
                ), let next {
                    NewHomeInput.animate(nil) { scroll.scrollTo(next) }
                }
                cursor = next
                // A row that goes while it holds the focus drops it without a word, and no key reaches the list any more.
                if !pointerListFocus, let focusedRow, !ids.contains(focusedRow) {
                    if let next { self.focusedRow = next } else { focus = .list }
                }
            }
        }
        .onKeyPress(.escape) {
            if activity.searchIsOpen {
                setSearch(false, animate: false)
            } else if inPopover {
                closePopover()
            } else if activity.selectedID != nil {
                activity.selectedID = nil
                focusList(fromPointer: false)
            } else {
                return .ignored
            }
            return .handled
        }
        .task(id: UndoTimer(ids: activity.undoIDs, paused: undoHovered || focus == .undo)) {
            guard !activity.undoIDs.isEmpty else { return }
            guard !undoHovered, focus != .undo else {
                activity.pauseUndoCountdown()
                return
            }
            let deadline = activity.startUndoCountdown(at: .now, duration: Self.undoSeconds)
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
            activity.expireUndo()
        }
        .onChange(of: activity.undoIDs) {
            if activity.undoIDs.isEmpty { undoHovered = false }
        }
        .onChange(of: model.reader.item?.id) { _, id in
            if inPopover, id != nil { activity.popoverIsOpen = false }
        }
        .onAppear {
            activity.expireUndoIfDue(at: .now)
            if inPopover, focusFilterOnAppear, !activity.searchIsOpen {
                Task { @MainActor in focus = .filter(activity.filter) }
            }
        }
        .onPreferenceChange(NotificationRowEnds.self) { rows in
            rowEnds = rows.map(\.end).sorted()
            openEnd = rows.first(where: \.isOpen)?.end
        }
        .frame(height: inPopover ? Self.popoverHeight(rowEnds: rowEnds, openEnd: openEnd, limit: popoverHeightLimit) : nil)
        .environment(\.newHomeKeyboardFillSuppressed, activity.searchFieldIsEditing)
        .accessibilityIdentifier("home.redesigned.notifications")
    }

    /// After the rows change under a focused list, the unchanged cursor's row is scrolled back into view only
    /// while it was on screen: a person who scrolled away from it stays where they are.
    static func revealsCursorAfterRowsChange(listFocused: Bool, cursor: String?, next: String?, cursorOnScreen: Bool) -> Bool {
        listFocused && next != nil && cursor == next && cursorOnScreen
    }

    /// The panel ends on a whole row. An opened message that does not fit gets all the room there is instead, and the
    /// rest of it scrolls: ending on the row above it would hide it.
    static func popoverHeight(rowEnds: [CGFloat], openEnd: CGFloat? = nil, limit: CGFloat) -> CGFloat {
        let chrome: CGFloat = 52 + 8
        if let openEnd, openEnd + chrome > limit { return limit }
        return rowEnds.last(where: { $0 + chrome <= limit }).map { ceil($0 + chrome) } ?? limit
    }

    /// More rows than the tallest list shows at once: a row is at least 56 points.
    static let rowBatch = 30
    /// How near the end of the built rows may come before more are built, in points.
    private static let buildAhead: CGFloat = 800

    struct BuiltStack: Identifiable {
        let stack: NewHomeNotification.Stack
        let rows: [NewHomeNotification]
        var id: String { stack.id }
    }

    /// The stacks from the top with the rows each shows, `limit` rows in all.
    static func built(_ stacks: [NewHomeNotification.Stack], open: Set<String>, limit: Int) -> [BuiltStack] {
        var left = limit
        var built: [BuiltStack] = []
        for stack in stacks {
            guard left > 0 else { break }
            let rows = Array(stack.items.prefix(open.contains(stack.id) ? left : 1))
            left -= rows.count
            built.append(BuiltStack(stack: stack, rows: rows))
        }
        return built
    }

    /// The rows to build so the cursor's row is one of them, with rows to move on to. Worked out as the list is drawn:
    /// a row asked for later is not there yet when the list scrolls to it, and one left out meanwhile loses its focus.
    static func rowLimit(_ built: Int, cursor: Int?) -> Int {
        guard let cursor, cursor + rowBatch / 2 > built else { return built }
        return cursor + rowBatch
    }

    static let undoSeconds: TimeInterval = 4

    private struct UndoTimer: Equatable {
        let ids: Set<String>
        let paused: Bool
    }

    private func withListFocus(_ action: () -> KeyPress.Result) -> KeyPress.Result {
        guard listFocused else { return .ignored }
        pointerListFocus = false
        keyboardDriven = true
        hoveredID = nil
        return action()
    }

    private func focusList(fromPointer: Bool) {
        pointerListFocus = fromPointer
        if fromPointer { keyboardDriven = false }
        // Asked for focus it already has, the list gives it to its first row, which takes the cursor and the scroll there.
        if !listFocused { focus = .list }
        focusIsFromSearchField = false
    }

    private func toolbar(_ all: [NewHomeNotification]) -> some View {
        HStack(spacing: 8) {
            filterBar(all)
            if activity.saveFailed {
                Image(systemName: Symbol.warning)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tokens.courseOverdue)
                    .accessibilityLabel("Couldn’t save notification changes")
                    .help("Couldn’t save notification changes")
            } else if !activity.undoIDs.isEmpty {
                NewHomeButton(keyboardFocused: focus == .undo, shaped: true, radius: 8, action: { undo(animate: NewHomeInput.isPointer) }) {
                    Text("Undo")
                        .font(NewUITokens.font(.menu, .medium))
                        .padding(.horizontal, 10)
                        .frame(minHeight: 28)
                        .background(tokens.tint, in: RoundedRectangle(cornerRadius: 8))
                }
                .highlightOnHover { undoHovered = $0 }
                .focused($focus, equals: .undo)
                .transition(.opacity.combined(with: .scale(0.94)))
            }
        }
        .foregroundStyle(tokens.text)
    }

    /// Width of the magnifier's box, also the space the open field leaves for it.
    private static let searchGlyphWidth: CGFloat = 28

    @ViewBuilder
    private func filterBar(_ all: [NewHomeNotification]) -> some View {
        let controls = GeometryReader { proxy in
            let segment = (proxy.size.width - 6) / 5
            let searchOpen = activity.searchIsOpen
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach([nil] + NewHomeNotification.Kind.allCases.map(Optional.some), id: \.self) { kind in
                        filterButton(kind, all: all)
                            .frame(width: segment)
                            .opacity(searchOpen ? 0 : 1)
                            .disabled(searchOpen)
                            .accessibilityHidden(searchOpen)
                    }

                    // The button owns the click, hover and press at the last segment. Its glyph is the one
                    // magnifier drawn below, which travels, so the label here is empty.
                    NewHomeButton(radius: 14, action: {
                        setSearch(true, animate: NewHomeInput.isPointer)
                    }) {
                        Color.clear.frame(width: segment, height: 28)
                    }
                    .background(alignment: .leading) {
                        Rectangle().fill(tokens.notificationSearchSeparator).frame(width: 0.5, height: 16)
                    }
                    .opacity(searchOpen ? 0 : 1)
                    .accessibilityLabel("Search notifications")
                    .help("Search notifications")
                    .disabled(searchOpen)
                    .accessibilityHidden(searchOpen)
                    .modifier(NotificationFindShortcut(enabled: !searchOpen && model.reader.item == nil))
                }
                .segmentPill(selection: activity.filter) {
                    FilterSegmentPill(tokens: tokens, focused: focus == .filter(activity.filter))
                        .opacity(searchOpen ? 0 : 1)
                }
                .offset(x: searchOpen ? -4 * segment : 0)
                // One magnifier, the same size and weight in both states. It slides from the search
                // button to the field's leading edge and back; it is never swapped for a second glyph.
                Image(systemName: Symbol.search)
                    .font(.system(size: 15))
                    .foregroundStyle(tokens.notificationBarIcon(inPopover: inPopover))
                    .frame(width: Self.searchGlyphWidth, height: 28)
                    .offset(x: searchOpen ? 0 : 4 * segment + (segment - Self.searchGlyphWidth) / 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                if searchOpen {
                    HStack(spacing: 6) {
                        NewHomeSearchField(text: $activity.query, inPopover: inPopover, editingChanged: activity.searchFieldEditingChanged) {
                            setSearch(false, animate: false)
                        }
                        .frame(height: 24)
                        NewHomeButton(keyboardFocused: focus == .searchClear, radius: 12, action: {
                            setSearch(false, animate: NewHomeInput.isPointer)
                        }) {
                            Image(systemName: Symbol.clearField)
                                .symbolRenderingMode(.hierarchical)
                                .font(.system(size: 14))
                                .foregroundStyle(tokens.notificationSearchClearFill(focused: focus == .searchClear, inPopover: inPopover))
                                .frame(width: 24, height: 24)
                        }
                        .focused($focus, equals: .searchClear)
                        .accessibilityLabel("Close search")
                    }
                    .padding(.leading, Self.searchGlyphWidth + 4)
                    .padding(.trailing, 4)
                    // Opening: the icons and the magnifier slide, then the field eases in after the magnifier
                    // has mostly arrived. Closing: the field goes at once while they slide back.
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(x: -8)).animation(Motion.searchReveal),
                        removal: .opacity.animation(Motion.fast)
                    ))
                }
            }
            .padding(3)
            .frame(width: proxy.size.width, height: Self.barHeight, alignment: .leading)
        }
        .frame(height: Self.barHeight)
        .clipShape(Capsule())

        controls.floatingSurface(in: Capsule(), inPopover: inPopover)
    }

    /// One change: the list crossfades and the shared pill slides, both only for a click.
    private func selectFilter(_ kind: NewHomeNotification.Kind?) {
        let pointer = NewHomeInput.isPointer
        var transaction = SegmentSlide.transaction(pointer: pointer, reduceMotion: reduceMotion)
        transaction.animation = NewHomeInput.pointerAnimation(Motion.crossfade, pointer: pointer, reduceMotion: reduceMotion)
        transaction.disablesAnimations = transaction.animation == nil
        withTransaction(transaction) { activity.filter = kind }
    }

    private func filterButton(_ kind: NewHomeNotification.Kind?, all: [NewHomeNotification]) -> some View {
        let name = kind?.label ?? String(localized: "All notifications")
        let count = kind.map { kind in all.count { $0.kind == kind } } ?? all.count
        let selected = activity.filter == kind
        let focused = focus == .filter(kind)
        return Button {
            selectFilter(kind)
        } label: {
            Image(systemName: kind?.filterSymbol(selected: selected) ?? (selected ? Symbol.trayFilled : Symbol.tray))
                .font(.system(size: 15))
                .frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(FilterSegmentStyle(tokens: tokens, selected: selected, focused: focused,
                                        restingInk: tokens.notificationBarIcon(inPopover: inPopover)))
        .segmentPillAnchor(selected)
        // A keyboard stop whatever the Full Keyboard Access setting is, as the rows are, so focus can return here.
        .focusable()
        .focused($focus, equals: .filter(kind))
        .focusEffectDisabled()
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(name)
        .accessibilityValue(count.formatted())
        .help(String(localized: "\(name) (\(count))"))
        .accessibilityIdentifier("home.notifications.filter.\(kind?.rawValue ?? "all")")
    }

    @ViewBuilder private func empty(all: [NewHomeNotification]) -> some View {
        let query = activity.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !activity.hasLoaded {
            ProgressView().controlSize(.small).padding(.top, 8)
        } else if activity.loadProblem(in: model) == nil || !all.isEmpty {
            let icon = all.isEmpty ? Symbol.savedOutline : query.isEmpty ? activity.filter?.symbol ?? Symbol.tray : Symbol.search
            let title: LocalizedStringKey = if all.isEmpty {
                "All cleared"
            } else if !query.isEmpty {
                "No results for “\(query)”"
            } else {
                LocalizedStringKey(activity.filter?.emptyLabel ?? String(localized: "No matching notifications"))
            }
            NewUIEmptyState(
                icon: icon, title: title, titleSize: .content,
                iconTint: all.isEmpty ? Color.success : nil, bounce: clearedBounce
            ) {
                if all.isEmpty {
                    HStack(spacing: Space.s6) {
                        NewUIEmptyAction(title: "Updates", action: showUpdates)
                        NewUIEmptyAction(title: "Messages") {
                            activity.popoverIsOpen = false
                            model.navigation.show(.messages)
                        }
                    }
                } else if query.isEmpty {
                    // Under an empty filter "Show all" read as all tasks.
                    NewUIEmptyAction(title: "All notifications") { selectFilter(nil) }
                }
            }
            // The bounce is counted once the glyph is on screen: the same update that
            // inserts it cannot also change the value the effect watches.
            .onAppear(perform: playClearedBounce)
            .onChange(of: clearedPending) { _, pending in if pending { playClearedBounce() } }
            .padding(.vertical, 56)
        }
    }

    @ViewBuilder private func group(
        _ stack: NewHomeNotification.Stack, rows: [NewHomeNotification], initials: [Course.ID: SidebarCourseInitials], lastID: String?,
        revealFocusedRow: @escaping (String) -> Void
    ) -> some View {
        let open = activity.openStacks.contains(stack.id)
        let multiple = stack.items.count > 1
        let folded = multiple && !open
        if open, multiple {
            HStack {
                Text(stack.items[0].courseTitle ?? stack.items[0].kind.label)
                    .font(NewUITokens.font(.content, .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                NewHomeButton(shaped: true, radius: 12, action: { settle(stack.items, animate: NewHomeInput.isPointer) }) {
                    Text("Clear \(stack.items.count)")
                        .font(NewUITokens.font(.secondary, .medium))
                        .padding(.horizontal, 8)
                        .frame(minHeight: 24)
                        .background(tokens.tint, in: Capsule())
                }
                .accessibilityLabel("Clear stack")
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
        }
        ForEach(rows) { item in
            let first = item.id == stack.items[0].id
            let selected = activity.selectedID == item.id
            NewHomeNotificationRow(
                item: item, courseInitials: item.courseId.flatMap { initials[$0]?.text }, now: now, selected: selected, focused: listFocused && !pointerListFocus && cursor == item.id,
                isCursor: cursor == item.id,
                hovered: NewHomeInput.rowShowsHover(hoveredID: hoveredID, id: item.id, keyboardDriven: keyboardDriven),
                hover: { if $0 { hoveredID = item.id } else if hoveredID == item.id { hoveredID = nil } },
                rowInset: rowInset, inPopover: inPopover, separator: item.id != lastID,
                stack: first && stack.items.count > 1 ? stack : nil, stackIsOpen: open,
                open: {
                    if folded { setStack(stack, expanded: true, animate: NewHomeInput.isPointer) }
                    else { select(item, animate: NewHomeInput.isPointer) }
                },
                toggleStack: { setStack(stack, expanded: folded, animate: NewHomeInput.isPointer) },
                settle: { settle(folded ? stack.items : [item], animate: $0) },
                canSwipe: { !activity.settled.contains(item.id) },
                openDestination: { openDestination(item) },
                revealOnFocus: { revealFocusedRow(item.id) }
            )
            .measureNotificationEnd(inPopover, isOpen: selected)
            .focused($focusedRow, equals: item.id)
            .notificationFocusTarget(item.id)
            .modifier(NotificationCursorVisibility(isCursor: cursor == item.id) { cursorOnScreen = $0 })
        }
    }

    private func setSearch(_ open: Bool, animate: Bool) {
        NewHomeInput.animate(animate && !reduceMotion ? Motion.searchSlide : nil) {
            activity.searchIsOpen = open
            if !open { activity.query = "" }
        }
    }

    private func select(_ item: NewHomeNotification, animate: Bool) {
        cursor = item.id
        NewHomeInput.animate(animate && !reduceMotion ? Motion.base : nil) {
            activity.select(item, using: model)
        }
        focusList(fromPointer: animate)
    }

    private func openDestination(_ item: NewHomeNotification) {
        activity.popoverIsOpen = false
        switch item.destination {
        case .update(let update, let courseId): model.navigation.openUpdate(update, courseId: courseId)
        case .site(let item):
            if let url = model.navigation.openNotification(item) { NSWorkspace.shared.open(url) }
        case .message(let threadId): model.navigation.openThread(threadId)
        case .task(let task): model.navigation.openTask(task, fromHome: true)
        case nil: break
        }
    }

    private func setStack(_ stack: NewHomeNotification.Stack, expanded: Bool, animate: Bool) {
        cursor = stack.items[0].id
        NewHomeInput.animate(animate && !reduceMotion ? Motion.base : nil) {
            if expanded { activity.openStacks.insert(stack.id) } else { activity.openStacks.remove(stack.id) }
            if !expanded, stack.items.dropFirst().contains(where: { $0.id == activity.selectedID }) {
                activity.selectedID = nil
            }
        }
        focusList(fromPointer: animate)
    }

    private func settle(_ items: [NewHomeNotification], animate: Bool) {
        let hadItems = !activity.items(in: model).isEmpty
        NewHomeInput.animate(animate && !reduceMotion ? Motion.base : nil) {
            activity.settle(Set(items.map(\.id)), using: model)
        }
        if hadItems, animate, !reduceMotion, activity.items(in: model).isEmpty {
            clearedPending = true
        }
        focusList(fromPointer: animate)
    }

    private func playClearedBounce() {
        guard clearedPending else { return }
        clearedPending = false
        clearedBounce += 1
    }

    private func undo(animate: Bool) {
        let animation = NewHomeInput.pointerAnimation(Motion.base, pointer: animate, reduceMotion: reduceMotion)
        NewHomeInput.animate(animation) {
            activity.undo(using: model)
        }
        focusList(fromPointer: animate)
    }

    private func step(_ entries: [NewHomeNotification], by offset: Int) -> KeyPress.Result {
        guard !entries.isEmpty else { return .ignored }
        let index = entries.firstIndex { $0.id == cursor } ?? (offset > 0 ? -1 : entries.count)
        cursor = entries[min(max(index + offset, 0), entries.count - 1)].id
        return .handled
    }

    private func selectedStack(_ stacks: [NewHomeNotification.Stack]) -> NewHomeNotification.Stack? {
        stacks.first { $0.items.contains { $0.id == cursor } }
    }

    private func keyboardStack(_ stacks: [NewHomeNotification.Stack], expand: Bool) -> KeyPress.Result {
        guard let stack = selectedStack(stacks), stack.items.count > 1 else { return .ignored }
        setStack(stack, expanded: expand, animate: false)
        return .handled
    }

    private func activate(_ stacks: [NewHomeNotification.Stack]) -> KeyPress.Result {
        guard let stack = selectedStack(stacks) else { return .ignored }
        if stack.items.count > 1, !activity.openStacks.contains(stack.id) {
            setStack(stack, expanded: true, animate: false)
        } else if let item = stack.items.first(where: { $0.id == cursor }) {
            select(item, animate: false)
        }
        return .handled
    }

    private func keyboardSettle(_ stacks: [NewHomeNotification.Stack]) -> KeyPress.Result {
        guard let stack = selectedStack(stacks) else { return .ignored }
        let items = activity.openStacks.contains(stack.id) ? stack.items.filter { $0.id == cursor } : stack.items
        settle(items, animate: false)
        return .handled
    }
}

/// Reports whether the cursor's row is at least partly inside the list's viewport. Other rows report nothing,
/// so scrolling changes the state only when the cursor's row crosses an edge.
private struct NotificationCursorVisibility: ViewModifier {
    let isCursor: Bool
    let report: (Bool) -> Void

    func body(content: Content) -> some View {
        content.onGeometryChange(for: Bool?.self) { [isCursor] geometry in
            guard isCursor, let viewport = geometry.bounds(of: .scrollView) else { return nil }
            let frame = geometry.frame(in: .scrollView)
            return frame.maxY > 0 && frame.minY < viewport.height
        } action: { visible in
            if let visible { report(visible) }
        }
    }
}

extension View {
    func notificationFocusTarget(_ id: String) -> some View {
        // Give the scroll target extra room below the row without changing row spacing.
        overlay {
            GeometryReader { row in
                Color.clear
                    .frame(height: row.size.height + 12)
                    .id(id)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct NotificationFindShortcut: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled { content.shortcut(.find) }
        else { content }
    }
}

private struct NotificationRowEnds: PreferenceKey {
    struct Row: Equatable {
        let end: CGFloat
        let isOpen: Bool
    }

    static let defaultValue: [Row] = []

    static func reduce(value: inout [Row], nextValue: () -> [Row]) {
        value.append(contentsOf: nextValue())
    }
}

private extension View {
    @ViewBuilder func measureNotificationEnd(_ enabled: Bool, isOpen: Bool = false) -> some View {
        if enabled {
            background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: NotificationRowEnds.self,
                        value: [.init(end: geometry.frame(in: .named("home-notification-rows")).maxY, isOpen: isOpen)]
                    )
                }
            }
        } else {
            self
        }
    }
}

struct NotificationRowEndScroll: ScrollTargetBehavior {
    let rowEnds: [CGFloat]
    let openEnd: CGFloat?
    let topInset: CGFloat
    let bottomInset: CGFloat

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        // A person's scroll asks for a place the size of the view. Scrolling to a row asks for the row itself, and moving
        // that would hold the list back from the last rows.
        guard target.rect.size == context.containerSize else { return }
        // Rows just built are not measured yet. Held to the ends known so far, the list would stop short of them.
        guard let last = rowEnds.last, last >= context.contentSize.height + topInset - 1 else { return }
        let bottom = target.rect.minY + context.containerSize.height - bottomInset
        let viewport = context.containerSize.height - bottomInset
        guard let end = Self.end(near: bottom, rowEnds: rowEnds, openEnd: openEnd, visible: viewport - topInset) else { return }
        target.rect.origin.y = min(max(end - viewport, 0), max(last - viewport, 0))
    }

    /// The row end to rest on, or nil inside an opened message taller than the `visible` part of the list: every place
    /// in it is one to stop at, or its middle could not be read.
    static func end(near bottom: CGFloat, rowEnds: [CGFloat], openEnd: CGFloat?, visible: CGFloat) -> CGFloat? {
        if let openEnd, bottom < openEnd {
            let start = rowEnds.last { $0 < openEnd } ?? 0
            if bottom > start, openEnd - start > visible { return nil }
        }
        return rowEnds.min { abs($0 - bottom) < abs($1 - bottom) }
    }
}

private struct NewHomeNotificationRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.newHomeKeyboardFillSuppressed) private var searchEditing
    @State private var clearHovered = false
    @FocusState private var rowFocused: Bool
    @FocusState private var clearFocused: Bool
    @State private var width: CGFloat = 300
    @GestureState private var drag: CGFloat = 0
    @State private var trackpadDrag: CGFloat = 0

    let item: NewHomeNotification
    /// The sidebar's letters for the item's course, so it reads the same in both places.
    let courseInitials: String?
    let now: Date
    let selected: Bool
    let focused: Bool
    /// The list's keyboard cursor is on this row. Real focus can stay on a row the arrow keys have left; it shows no fill then.
    let isCursor: Bool
    let hovered: Bool
    let hover: (Bool) -> Void
    let rowInset: CGFloat
    let inPopover: Bool
    let separator: Bool
    let stack: NewHomeNotification.Stack?
    let stackIsOpen: Bool
    let open: () -> Void
    let toggleStack: () -> Void
    let settle: (Bool) -> Void
    let canSwipe: () -> Bool
    let openDestination: () -> Void
    let revealOnFocus: () -> Void

    private var tokens: NewUITokens { model.newUITokens(scheme: scheme) }
    private var muted: Color { tokens.notificationRowSecondary(inPopover: inPopover) }
    /// The preview and the time stand a step behind the title. An open row's fill is darker, so its text keeps the full ink.
    private var quiet: Color {
        inPopover || selected || tokens.increaseContrast ? muted : tokens.color(scheme == .dark ? 0xA2A2A8 : 0x606065)
    }
    private var active: Bool {
        NewHomeInput.rowShowsKeyboardFill(
            listCursor: focused, rowOrClearFocused: rowFocused || clearFocused, isCursor: isCursor, searchEditing: searchEditing)
    }
    private var actionFocus: NewUITokens.FocusAppearance { tokens.notificationActionFocus(inPopover: inPopover) }
    private var textInset: CGFloat { rowInset + 46 }
    private var radius: CGFloat { inPopover ? 15 : 10 }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            header
            if selected { expanded.padding(.leading, textInset).padding(.trailing, 10) }
            if let stack { stackActions(stack).padding(.leading, textInset - 10).padding(.trailing, 10) }
        }
        .padding(.bottom, 12)
        .frame(minHeight: 56, alignment: .topLeading)
        .foregroundStyle(tokens.text)
        .background(fill, in: RoundedRectangle(cornerRadius: radius))
        .overlay(alignment: .topLeading) {
            badge.padding(.leading, rowInset).padding(.top, 12).allowsHitTesting(false)
        }
        .overlay(alignment: .bottomLeading) {
            if separator, !selected, !hovered, !active {
                Rectangle().fill(tokens.hairline).frame(height: 0.5)
                    .padding(.leading, textInset).padding(.trailing, 10)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            if !selected, (hovered || active), drag == 0, trackpadDrag == 0 {
                clear.transition(.opacity.combined(with: .scale(0.85)))
            }
        }
        .highlightOnHover(hover)
        .onChange(of: rowFocused || clearFocused) { _, isFocused in
            if isFocused { revealOnFocus() }
        }
        .offset(x: drag + trackpadDrag)
        .background(alignment: .leading) {
            Image(systemName: Symbol.checkmark)
                .foregroundStyle(muted)
                .padding(.leading, 14)
                .opacity(min(max((drag + trackpadDrag) / 38, 0), 1))
                .accessibilityHidden(true)
        }
        .background {
            NewHomeNotificationSwipe(isEnabled: canSwipe, move: { dx in
                trackpadDrag = Self.pulled(dx)
            }, finish: { dx, velocity in
                if dx > width * 0.4 || (dx > 12 && velocity > 540) {
                    settle(true)
                    trackpadDrag = 0
                } else {
                    NewHomeInput.animate(reduceMotion ? nil : Motion.pop) {
                        trackpadDrag = 0
                    }
                }
            })
            .accessibilityHidden(true)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .transition(reduceMotion ? .identity : .offset(x: 32).combined(with: .opacity))
    }

    /// The row follows the pointer to the right, where it clears, and gives only a little to the left.
    private static func pulled(_ dx: CGFloat) -> CGFloat { dx >= 0 ? dx : dx * 0.2 }

    private var fill: Color {
        tokens.notificationRowFill(expanded: selected, focused: active, hovered: hovered, inPopover: inPopover)
    }

    private var header: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // Opened, a post names its course on the button that leads there, so its text stays where it was.
                    Text(item.closedTitle ?? item.title)
                        .font(NewUITokens.font(.content, item.isUnread ? .semibold : .regular))
                        .foregroundStyle(tokens.text)
                        .lineLimit(selected ? nil : item.closedTitle == nil ? 3 : 1)
                        .accessibilityLabel(item.title)
                        .lineSpacing(1)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let arrival = item.arrival(now: now, calendar: calendar, locale: locale) {
                        Text(arrival).font(NewUITokens.font(.micro)).monospacedDigit().foregroundStyle(quiet).fixedSize()
                            .help(item.date.map { UpdatesFeedTime.exact($0, calendar: calendar, locale: locale) } ?? "")
                    }
                }
                if !selected, let preview {
                    Group {
                        if due == nil { WholeWordText(text: previewBody, native: NewUITokens.nativeFont(.menu), lines: 2).foregroundStyle(quiet) } else { preview.lineLimit(2) }
                    }
                    .lineSpacing(1)
                    .font(NewUITokens.font(.menu))
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.leading, textInset)
            .padding(.trailing, 10)
            .padding(.top, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotificationPressStyle(
            fill: tokens.notificationRowPress(expanded: selected, focused: active, hovered: hovered, inPopover: inPopover),
            radius: radius
        ))
        .help(item.closedTitle == nil ? "" : item.title)
        // Rows are keyboard stops whatever the Full Keyboard Access setting is, as Home schedule events are.
        .focusable()
        .focusEffectDisabled()
        .focused($rowFocused)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(item.isUnread ? "Unread" : "")
        .accessibilityAction(named: Text("Clear")) { settle(false) }
        .highPriorityGesture(
            DragGesture(minimumDistance: 12)
                .updating($drag) { value, offset, _ in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    offset = Self.pulled(value.translation.width)
                }
                .onEnded { value in
                    let dx = value.translation.width
                    guard dx > abs(value.translation.height), dx > width * 0.4 ||
                        (dx > 12 && value.predictedEndTranslation.width > width * 0.4) else { return }
                    settle(true)
                }
        )
    }

    private var clear: some View {
        NewHomeButton(keyboardFocused: clearFocused, shaped: true, radius: 12, chromeInset: 3, action: { settle(NewHomeInput.isPointer) }) {
            Image(systemName: Symbol.close)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(clearHovered || clearFocused ? tokens.text : tokens.muted)
                .frame(width: Size.controlSmall, height: Size.controlSmall)
        }
        .background {
            Circle().fill(tokens.card)
                .overlay { Circle().strokeBorder(tokens.glassHairline, lineWidth: 0.5) }
                .frame(width: 18, height: 18)
                .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
        }
        .highlightOnHover { clearHovered = $0 }
        // The × can hide under the pointer (a click or a swipe), which never reports the exit.
        .onDisappear { clearHovered = false }
        .focused($clearFocused)
        .accessibilityLabel("Clear")
        .help("Clear")
        .offset(x: rowInset - 10)
    }

    private func stackActions(_ stack: NewHomeNotification.Stack) -> some View {
        NewHomeButton(shaped: true, radius: 12, focusAppearance: actionFocus, action: toggleStack) {
            Label(stack.label, systemImage: Symbol.expand)
                .labelStyle(NotificationStackLabelStyle(flipped: stackIsOpen))
                .padding(.horizontal, 9)
                .frame(minHeight: 24)
                .background(tokens.tint, in: Capsule())
        }
        .accessibilityValue(stackIsOpen ? "Expanded" : "Collapsed")
        .font(NewUITokens.font(.secondary, .medium))
        // Quieter than the names over it, and clear of the badge.
        .foregroundStyle(muted)
        .padding(.top, 5)
    }

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The deadline is the second kind of text, as a message's body is (owner's two kinds of text).
            if let due { Text(due).foregroundStyle(dueColor) }
            if !item.body.isEmpty { NewHomeSelectableText(text: item.body) }
            if case .task(let task) = item.destination, task.opensAssignment,
               let elementId = task.elementId, elementId > 0 {
                NewHomeAssignmentContent(task: task, elementId: elementId)
            }
            messageAttachment
            HStack(spacing: 4) {
                if let title = destinationLabel {
                    NewHomeButton(radius: 12, focusAppearance: actionFocus, action: openDestination) {
                        Label(title, systemImage: Symbol.disclosure)
                            .labelStyle(NotificationStackLabelStyle())
                            .lineLimit(1)
                            .padding(.horizontal, Space.s8)
                            .frame(minHeight: 24)
                    }
                    // The words keep the text's edge; the fill reaches past them.
                    .padding(.leading, -Space.s8)
                }
                Spacer(minLength: 0)
                NewHomeButton(shaped: true, radius: 12, focusAppearance: actionFocus, action: { settle(NewHomeInput.isPointer) }) {
                    Text("Clear")
                        .padding(.horizontal, 8)
                        .frame(minHeight: 24)
                        .background(tokens.tint, in: Capsule())
                }
                .foregroundStyle(tokens.text)
            }
            .font(NewUITokens.font(.secondary, .medium))
            .padding(.top, 2)
        }
        .font(NewUITokens.font(.content))
        .foregroundStyle(muted)
        .accessibilityIdentifier("home.redesigned.notification-expanded")
    }

    @ViewBuilder private var messageAttachment: some View {
        if case .message(let threadId) = item.destination, let message = item.attachment {
            let state = model.account?.files.states[AccountFiles.messageAttachmentKey(message.messageId)]
            let url = model.account?.files.messageAttachmentWebsiteURL(message)
            let websiteOnly = state == .websiteOnly || url.map { address in
                model.site.map { !ItslearningHosts.isHostedFile(address, site: $0.baseURL) } ?? true
            } == true
            let title = message.attachmentName?.nonEmpty ?? String(localized: "Attachment")
            VStack(alignment: .leading, spacing: 4) {
                Rectangle().fill(tokens.hairline).frame(height: 0.5)
                HStack(spacing: 4) {
                    NewHomeButton(action: {
                        Task {
                            if let address = await model.account?.files.openMessageAttachment(message, threadId: threadId, fromNotification: true) {
                                NSWorkspace.shared.open(address)
                            }
                        }
                    }) {
                        NotificationFileLabel(title: title, websiteOnly: websiteOnly && url != nil)
                    }
                    .padding(.leading, -Space.s8)
                    .disabled(state == .downloading)
                    .help(websiteOnly && url != nil ? "Open attachment on the website" : "Open file")
                    if state == .downloading { ProgressView().controlSize(.small) }
                }
                if case .failed(let reason) = state {
                    ErrorLine(reason)
                } else if websiteOnly, url == nil {
                    ErrorLine(String(localized: "The file couldn’t be opened."))
                }
                Rectangle().fill(tokens.hairline).frame(height: 0.5)
            }
            .foregroundStyle(tokens.text)
        }
    }

    private var destinationLabel: String? {
        switch item.destination {
        case .update: item.closedTitle == nil ? String(localized: "Updates") : item.courseTitle ?? String(localized: "Updates")
        case .site: String(localized: "Open")
        case .message: String(localized: "Messages")
        case .task: String(localized: "Assignment")
        case nil: nil
        }
    }

    private var due: String? {
        item.due(now: now, calendar: calendar, locale: locale)
    }

    /// Red while the work is overdue, in the preview and expanded alike.
    private var dueColor: Color {
        item.isOverdue(now: now) ? tokens.courseOverdue : muted
    }

    private var previewBody: String { item.body.split(whereSeparator: \.isNewline).joined(separator: " ") }

    private var preview: Text? {
        // Two lines of preview read on past a greeting on its own line ("Dear all,").
        let body = item.body.isEmpty ? nil : Text(previewBody).foregroundColor(quiet)
        guard let due else { return body }
        let deadline = Text(due).foregroundColor(dueColor)
        guard let body else { return deadline }
        return Text("\(deadline) · \(body)").foregroundColor(quiet)
    }

    private var badge: some View {
        let course = item.courseTitle
        let name = course ?? item.person
        let courseTint = item.courseId.map { tokens.courseColors(for: $0).tint }
        let courseInk = item.courseId.map { tokens.sidebarCourseBadgeInk(for: $0) }
        let personAvatar = course == nil ? item.person.map { tokens.messageAvatar(for: model.personColor($0)) } : nil
        return Group {
            if let name {
                Text((course == nil ? nil : courseInitials) ?? NewHomeNames.initials(name, locale: locale))
                    .font(NewUITokens.font(.secondary, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .foregroundStyle(courseInk ?? personAvatar?.ink ?? tokens.notificationPersonInitialsInk)
            } else {
                Image(systemName: Symbol.personFilled).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(muted)
            }
        }
        .frame(width: 32, height: 32)
        .background(courseTint ?? personAvatar?.fill ?? tokens.notificationNeutralAvatar,
                    in: RoundedRectangle(cornerRadius: course == nil ? 16 : 9, style: .continuous))
        // The kind sits in a bite cut out of the badge, so what is under the row shows round it on every fill.
        .mask { NotificationBadgeBite().fill(style: FillStyle(eoFill: true)) }
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: item.kind.symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(muted)
                .frame(width: NotificationBadgeBite.size, height: NotificationBadgeBite.size)
                .offset(x: NotificationBadgeBite.offset, y: NotificationBadgeBite.offset)
        }
        .help(course ?? item.person ?? item.kind.label)
        .accessibilityHidden(true)
    }
}

/// The badge's square with a round bite at its lower trailing corner, where the kind's symbol sits.
private struct NotificationBadgeBite: Shape {
    static let size: CGFloat = 18
    static let offset: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addEllipse(in: CGRect(x: rect.maxX + Self.offset - Self.size, y: rect.maxY + Self.offset - Self.size,
                                   width: Self.size, height: Self.size))
        return path
    }
}

private struct NewHomeAssignmentContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var loader: CollectionLoader<Assignment>

    let task: StudyTask
    let elementId: Int

    init(task: StudyTask, elementId: Int) {
        self.task = task
        self.elementId = elementId
        _loader = State(initialValue: CollectionLoader(.assignment(elementId: elementId)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let assignment = loader.records.first(where: { $0.elementId == elementId }) {
                if let text = assignment.text.map(PlainText.from)?.nonEmpty {
                    NewHomeSelectableText(text: text)
                }
                if let files = assignment.files, !files.isEmpty {
                    let website = model.absoluteURL(task.url) ?? model.absoluteURL(task.contentUrl)
                    VStack(spacing: 0) {
                        ForEach(files) { file in
                            let title = file.name?.nonEmpty ?? String(localized: "Attachment")
                            let state = model.account?.files.states[AccountFiles.assignmentAttachmentKey(file, elementId: elementId)]
                            HStack(spacing: 4) {
                                NewHomeButton {
                                    Task {
                                        if let address = await model.account?.files.openHomeAssignmentAttachment(file, task: task) {
                                            NSWorkspace.shared.open(address)
                                        }
                                    }
                                } label: {
                                    NotificationFileLabel(
                                        title: title, websiteOnly: website != nil && (state == .websiteOnly || file.id <= 0)
                                    )
                                }
                                .disabled(state == .downloading || (file.id <= 0 && website == nil))
                                .help(state == .websiteOnly || file.id <= 0 ? "Open assignment on the website" : "Open file")
                                if state == .downloading { ProgressView().controlSize(.small) }
                            }
                            if case .failed(let reason) = state {
                                ErrorLine(reason)
                            } else if state == .websiteOnly, website == nil {
                                ErrorLine(String(localized: "The file couldn’t be opened."))
                            }
                        }
                    }
                    .foregroundStyle(NewUITokens(scheme: scheme).text)
                }
            }
        }
        .task { await loader.load(using: model) }
    }
}

private struct NotificationFileLabel: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let websiteOnly: Bool

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        Label {
            HStack(spacing: 4) {
                // The name as uploaded, without its file extension; the icon names the kind.
                Text(NewMaterialFileRow.displayName(title)).lineLimit(2).truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                if websiteOnly {
                    Image(systemName: Symbol.website).accessibilityHidden(true)
                }
            }
        } icon: {
            Image(systemName: Symbol.file(fileName: title))
                .foregroundStyle(tokens.fileKindColor(fileName: title))
                .frame(width: 18)
        }
        .padding(.horizontal, Space.s8)
        .frame(minHeight: 30, alignment: .leading)
    }
}

private struct NotificationPressStyle: ButtonStyle {
    let fill: Color
    let radius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? fill : .clear, in: RoundedRectangle(cornerRadius: radius))
    }
}

private struct NotificationStackLabelStyle: LabelStyle {
    /// Turns the icon half a turn, so a chevron pointing down points up while the stack is open.
    var flipped = false

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon
                .font(.system(size: 9, weight: .semibold))
                .rotationEffect(.degrees(flipped ? 180 : 0))
        }
    }
}

extension KeyEquivalent {
    /// What the keyboard's Delete key sends to `onKeyPress`. SwiftUI's own `.delete` is U+0008 and never matches it there.
    static let deleteKey = KeyEquivalent("\u{7F}")
}

enum NewHomeInput {
    @MainActor static var isPointer: Bool {
        guard let event = NSApp.currentEvent else { return false }
        return event.type == .leftMouseUp || event.type == .leftMouseDown
    }

    /// The second click of a double-click. The first may have moved the page, and what is under the pointer now is not what
    /// the person clicked.
    @MainActor static var isRepeatedClick: Bool { isPointer && (NSApp.currentEvent?.clickCount ?? 0) > 1 }

    /// A key is being handled. Not the opposite of `isPointer`: work that began with a click may run on after it.
    /// Return presses a button on its way down, Space on its way up.
    @MainActor static var isKeyPress: Bool { [.keyDown, .keyUp].contains(NSApp.currentEvent?.type) }

    /// A row is keyboard-filled when the list's cursor is on it. Real focus left on a row the arrow keys have moved off fills nothing.
    /// While the search field holds the keyboard no row is filled, whatever SwiftUI's focus state says.
    static func rowShowsKeyboardFill(listCursor: Bool, rowOrClearFocused: Bool, isCursor: Bool, searchEditing: Bool = false) -> Bool {
        !searchEditing && (listCursor || (rowOrClearFocused && isCursor))
    }

    /// Only the row under the pointer shows hover, and none while the keyboard drives the list.
    static func rowShowsHover(hoveredID: String?, id: String, keyboardDriven: Bool) -> Bool {
        hoveredID == id && !keyboardDriven
    }

    static func handlesNotificationUndo(listFocused: Bool, hasUndo: Bool, modifiers: EventModifiers) -> Bool {
        listFocused && hasUndo && modifiers == .command
    }

    static func pointerAnimation(_ animation: Animation, pointer: Bool, reduceMotion: Bool) -> Animation? {
        pointer && !reduceMotion ? animation : nil
    }

    static func animate(_ animation: Animation?, _ change: () -> Void) {
        var transaction = Transaction(animation: animation)
        transaction.disablesAnimations = animation == nil
        withTransaction(transaction, change)
    }
}

struct NewHomeBell: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @State private var openedByKeyboard = false
    @State private var popoverHeightLimit: CGFloat = 480
    @Bindable var activity: NewHomeActivity
    let hidesForWideHome: Bool
    let showUpdates: () -> Void

    var body: some View {
        if !hidesForWideHome || !activity.isWide {
            let tokens = NewUITokens(scheme: scheme)
            let items = activity.items(in: model)
            let unread = items.count(where: \.isUnread)
            let count = unread.formatted()
            let badgeWidth: CGFloat = switch count.count {
            case 1: Self.badgeHeight
            case 2: 17
            default: max(23, 6 * CGFloat(count.count) + 5)
            }
            let title = unread == 0 ? String(localized: "Notifications") : String(localized: "Notifications, \(unread) unread")
            NewHomeButton(selected: activity.popoverIsOpen, keyboardFocused: focused, radius: 7, action: togglePopover) {
                Image(systemName: Symbol.update)
                    .symbolRenderingMode(.hierarchical)
                    .symbolEffect(.bounce, value: activity.bellBounceCount)
                    .symbolEffectsRemoved(reduceMotion)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.textMuted)
                    .frame(width: 28, height: 28)
                    .overlay(alignment: .topLeading) {
                        // Cut out of the bell itself, so the gap round the count is right on every fill behind it.
                        if unread > 0 {
                            Capsule().frame(width: badgeWidth + 3, height: Self.badgeHeight + 3)
                                .offset(x: Self.badgeOrigin.x - 1.5, y: Self.badgeOrigin.y - 1.5)
                                .blendMode(.destinationOut)
                        }
                    }
                    .compositingGroup()
                    .frame(width: unread > 0 ? max(Self.badgeOrigin.x + badgeWidth, 28) : 28, alignment: .leading)
                    .overlay(alignment: .topLeading) {
                        if unread > 0 {
                            Text(count)
                                .contentTransition(.numericText(value: Double(unread)))
                                .transition(.opacity.combined(with: .scale(0.85)))
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(tokens.bellBadgeInk)
                                .frame(width: badgeWidth, height: Self.badgeHeight)
                                .background(tokens.text, in: Capsule())
                                .offset(x: Self.badgeOrigin.x, y: Self.badgeOrigin.y)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .focused($focused)
            .accessibilityLabel(title)
            .help(title)
            .accessibilityIdentifier("topbar.notifications")
            .popover(isPresented: $activity.popoverIsOpen, arrowEdge: .bottom) {
                TimelineView(.everyMinute) { context in
                    NewHomeNotifications(activity: activity, now: context.date, inPopover: true,
                                         focusFilterOnAppear: openedByKeyboard, popoverHeightLimit: popoverHeightLimit,
                                         showUpdates: showUpdates, closePopover: closeFromKeyboard, items: items)
                        .frame(width: 340)
                        .background(Self.popoverSurface(scheme))
                }
            }
            // Reserve the same trailing space when the count changes.
            .frame(width: Self.badgeOrigin.x + max(23, badgeWidth), alignment: .leading)
            .motion(Motion.base, value: unread)
        }
    }

    /// The count sits on the bell's shoulder, smaller than the bell, so the two read as one.
    private static let badgeHeight: CGFloat = 12
    private static let badgeOrigin = CGPoint(x: 16, y: 3)

    static func popoverSurface(_ scheme: ColorScheme) -> Color {
        NewUITokens(scheme: scheme).notificationPopoverSurface
    }

    private func togglePopover() {
        let pointer = NewHomeInput.isPointer
        openedByKeyboard = !pointer
        if let window = NSApp.keyWindow, let screen = window.screen {
            popoverHeightLimit = min(480, max(180, window.frame.maxY - screen.visibleFrame.minY - 72))
        }
        NewHomeInput.animate(nil) { activity.popoverIsOpen.toggle() }
    }

    private func closeFromKeyboard() {
        NewHomeInput.animate(nil) { activity.popoverIsOpen = false }
        focused = true
    }
}
