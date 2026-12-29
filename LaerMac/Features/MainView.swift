import LaerCore
import SwiftUI

/// Main window: the collapsible sidebar, the selected screen in a rounded panel and,
/// when a file is open, the file in a second panel on the right.
struct MainView: View {
    @Environment(AppModel.self) private var model
    private var navigation: Navigation { model.navigation }

    #if DEBUG
    var onWindowLayout: (() -> Void)?
    /// Told each time the open page is made, so a spec can count it.
    var onPageBuild: (() -> Void)?
    #endif

    /// The person's own choice, kept between launches.
    @AppStorage("showsSidebar") private var savedSidebarPreference = true
    /// The screens whose sidebar the person opened in a narrow window. Each has a choice of its own, and starts without each
    /// time the window becomes narrow: kept from last time, the sidebar left the course beside a file some 100 pt.
    @State private var narrowSidebars: Set<SidebarScreen> = []
    @State private var homeActivity: NewHomeActivity
    @State private var updatesLoader: UpdatesFeedLoader
    /// Fixtures start expanded and keep changes local to the window.
    @State private var testSidebarPreference: Bool? =
        UserDefaults.standard.bool(forKey: "LaerUITestReset") ? true : nil
    @Environment(\.colorScheme) private var scheme
    @State private var readerDrag = ReaderDrag()
    @State private var unfocused = UnfocusedPlaces()

    /// The person's dragged sidebar width, kept between launches.
    @AppStorage("sidebarWidth") private var sidebarWidth = Double(Size.sidebar)

    /// Home's clock in tests; nil follows the real one.
    private let fixedNow: Date?

    init(homeActivity: NewHomeActivity = NewHomeActivity(), updatesLoader: UpdatesFeedLoader = UpdatesFeedLoader(),
         fixedNow: Date? = nil) {
        _homeActivity = State(initialValue: homeActivity)
        _updatesLoader = State(initialValue: updatesLoader)
        self.fixedNow = fixedNow
    }

    private var prefersSidebar: Bool {
        get { testSidebarPreference ?? savedSidebarPreference }
        nonmutating set {
            if testSidebarPreference != nil {
                testSidebarPreference = newValue
            } else {
                savedSidebarPreference = newValue
            }
        }
    }

    private var clampedSidebarWidth: CGFloat {
        CGFloat(SidebarResizeHandle.clamped(sidebarWidth))
    }

    var body: some View {
        windowContent
        .ignoresSafeArea(.container, edges: .top)
        .environment(navigation)
        .overlay {
            ZStack {
                if navigation.isPaletteOpen {
                    CommandPalette(restoring: navigation.paletteRestore)
                        .id(navigation.paletteID)
                        .environment(navigation)
                        .transition(.opacity)
                }
            }
            .motion(nil, value: navigation.isPaletteOpen)
        }
        .motion(Motion.base, value: model.reader.paneSlideCount)
        .onChange(of: model.authGeneration) { _, _ in
            navigation.calendarPosition = NewCalendarPosition()
            updatesLoader = UpdatesFeedLoader()
        }
        .onChange(of: readerFocusPage, initial: true) { _, page in
            model.reader.setKeyFocusOnOpen(page != nil)
        }
        .onChange(of: model.reader.item?.id) { navigation.viewerDidChange() }
        .onChange(of: model.reader.item?.startPage) { navigation.viewerDidChange() }
        .onPreferenceChange(UnsentDraftKey.self) { @Sendable [navigation] hasDraft in
            if Thread.isMainThread {
                MainActor.assumeIsolated { navigation.hasDraft = hasDraft }
            } else {
                DispatchQueue.main.async { navigation.hasDraft = hasDraft }
            }
        }
        .alert(
            "Discard your draft?",
            isPresented: Binding(get: { navigation.pendingMove != nil }, set: { if !$0 { navigation.pendingMove = nil } }),
            presenting: navigation.pendingMove
        ) { move in
            Button(move == .back ? "Discard and Go Back" : "Discard and Go Forward", role: .destructive) {
                navigation.move(move, confirmed: true)
            }
            Button("Keep Editing", role: .cancel) {}
        } message: { _ in
            if navigation.isSubmittingOpenAssignment {
                Text("This discards the local draft. The submission in progress may still finish.")
            } else {
                Text("This discards the local draft.")
            }
        }
        .background(HistoryEventMonitor(
            canGoBack: navigation.canGoBack,
            canGoForward: navigation.canGoForward,
            isSuspended: navigation.isPaletteOpen || navigation.pendingMove != nil,
            onBack: { navigation.goBack() },
            onForward: { navigation.goForward() },
            onSwipeProgress: { navigation.swipeFeedback = $0 }
        ))
        .historyActions(
            canGoBack: navigation.canGoBack, canGoForward: navigation.canGoForward,
            back: { navigation.goBack() }, forward: { navigation.goForward() }
        )
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            model.account?.search.updateOCR()
        }
        .paletteAction { navigation.openPalette() }
    }

    @ViewBuilder private var windowContent: some View {
        // Made outside the changing layout. They hold closures, so made at every step of a resize they never equal the
        // last ones, and the whole page would be built again.
        let page = coursePane
        let bell = NewHomeBell(activity: homeActivity, hidesForWideHome: isHome, showUpdates: showUpdates)
        GeometryReader { geometry in
            #if DEBUG
            let _ = onWindowLayout?()
            #endif
            // An open file keeps the sidebar, even maximised, so a student never loses their place;
            // only the person's own toggle hides it.
            let isNarrow = geometry.size.width < 820
            let expanded = isNarrow ? narrowSidebars.contains(sidebarScreen) : prefersSidebar
            let sidebarWidth = expanded ? clampedSidebarWidth : Sidebar.compactWidth
            // Focus mode lifts the reader over the top bar and the sidebar slides out, so it fills the window. The
            // layout is focus mode's own from the first frame; only the drawing travels.
            // The sidebar needs the last split only when it toggles. Observing the divider here would rebuild
            // the entire window on every drag, including the course and the reader controls.
            let resting = sweep(windowWidth: geometry.size.width - Size.frameEdge, sidebarWidth: sidebarWidth,
                                progress: model.reader.isFull ? 1 : 0, preferredShare: unfocused.split?.preferredReaderShare)
            let focus = focusSlide(readerEdge: resting.readerEdge, sidebarWidth: sidebarWidth)
            let widths = Sidebar.compactWidth...clampedSidebarWidth
            let change = SidebarChange.following(unfocused.sidebarChange, isExpanded: expanded, resting: resting, widths: widths)
            let slide = change.slide(widths: widths).during(focus)
            VStack(spacing: 0) {
                topBar(showsSidebar: expanded, bell: bell)
                    .focusFade(focus)
                    .allowsHitTesting(!model.reader.isFocused)
                    .accessibilityHidden(model.reader.isFocused)
                readerShell(windowWidth: geometry.size.width, sidebarWidth: sidebarWidth, slide: slide, focus: focus, page: page)
                    .padding(.top, model.reader.isFocused ? -Size.topBar : 0)
                    .focusSlide(focus, from: Size.topBar, axis: .vertical)
            }
            .overlayPreferenceValue(ReaderTitleBarBounds.self) { bounds in
                titleBarTabs(bounds, slide: slide)
                    .focusFade(focus)
                    .allowsHitTesting(!model.reader.isFocused)
            }
            .background(Color.rail)
            .background(WindowButtonWatch(
                firstButtonCenterX: Size.firstWindowButtonCenter, centerY: Size.topBar / 2,
                aligns: !model.reader.isFocused
            ))
            .onChange(of: expanded, initial: true) { unfocused.sidebarChange = change }
            .onChange(of: isNarrow, initial: true) {
                unfocused.isNarrow = isNarrow
                if !isNarrow, !narrowSidebars.isEmpty { narrowSidebars = [] }
            }
        }
        .task(id: CollectionSession(model)) {
            await homeActivity.load(using: model)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await homeActivity.refreshOnActivation(using: model) }
        }
        .onChange(of: model.refreshAllCount) {
            guard !isHome else { return }
            Task { await homeActivity.load(using: model, refreshing: true) }
        }
        .onChange(of: (model.account?.courses.active ?? []).map(\.courseId)) {
            Task { await homeActivity.coursesChanged(using: model) }
        }
        .onChange(of: model.selection) { homeActivity.popoverIsOpen = false }
    }

    private func focusSlide(readerEdge: CGFloat, sidebarWidth: CGFloat) -> ReaderFocusSlide {
        let current = ReaderFocusSlide(readerEdge: readerEdge, sidebarWidth: sidebarWidth)
        guard model.reader.isFocused else { return current }
        var slide = unfocused.split.map { ReaderFocusSlide(readerEdge: $0.readerEdge, sidebarWidth: $0.sidebarWidth) } ?? current
        slide.isFocused = true
        slide.slides = model.reader.focusSlides
        return slide
    }

    /// The open file tabs in the title bar, above the reader only.
    @ViewBuilder private func titleBarTabs(
        _ bounds: [ReaderTitleBarBounds.Region: Anchor<CGRect>], slide: SidebarSlide
    ) -> some View {
        if let reader = bounds[.reader], let space = bounds[.available] {
            GeometryReader { proxy in
                let available = proxy[space]
                let panel = proxy[reader]
                // Keep the title-bar controls clear where the reader extends underneath them.
                let placed = available.intersection(
                    CGRect(x: panel.minX, y: available.minY, width: panel.width, height: available.height)
                )
                // Focus mode hides the tabs where they are; following the reader would lay them out again.
                let tabs = model.reader.isFocused ? unfocused.tabs ?? placed : placed
                let edge = model.reader.isFocused ? tabs.minX : panel.minX
                if !tabs.isEmpty {
                    // The strip's trailing edge is the window's, so only its leading edge follows the sidebar, where the
                    // reader's own edge is drawn. The row of tabs is not laid out again, only the width it shows through,
                    // as when the divider is dragged.
                    SlideSample(progress: slide.readerProgress, isFraction: false) { place in
                        let start = max(available.minX, edge + slide.panelTravel * (place - slide.readerPlace))
                        let width = max(0, tabs.maxX - start)
                        FileTabStrip()
                            .frame(width: width, height: tabs.height, alignment: .leading)
                            .position(x: tabs.maxX - width / 2, y: tabs.midY)
                    }
                        .motion(slide.animation, value: slide.isExpanded)
                        .onChange(of: tabs, initial: true) { _, tabs in
                            if !model.reader.isFocused { unfocused.tabs = tabs }
                        }
                }
            }
        }
    }

    private func sweep(
        windowWidth: CGFloat, sidebarWidth: CGFloat, progress: CGFloat, preferredShare: CGFloat? = nil
    ) -> ReaderSweepLayout {
        ReaderSweepLayout(
            windowWidth: max(0, windowWidth), sidebarWidth: sidebarWidth,
            preferredReaderShare: preferredShare, progress: progress,
            detailIsEmpty: model.homeColumnIsEmpty && model.selection == .home
        )
    }

    private func readerShell(
        windowWidth: CGFloat, sidebarWidth: CGFloat, slide: SidebarSlide, focus: ReaderFocusSlide, page: some View
    ) -> some View {
        let target: CGFloat = model.reader.isFull ? 1 : 0
        return ReaderExpansion(progress: target) { sample in
            let progress = readerDrag.startWidth == nil ? sample : target
            shell(
                sidebarWidth: sidebarWidth,
                sweep: sweep(windowWidth: windowWidth - (focus.isFocused ? 0 : Size.frameEdge),
                             sidebarWidth: sidebarWidth, progress: focus.isFocused ? 1 : progress),
                slide: slide, focus: focus, page: page
            )
            .transaction(value: progress) { transaction in
                // Each sample already places the moving edge.
                if model.reader.item != nil { transaction.animation = nil }
            }
        }
        .motion(Motion.readerExpansion, value: model.reader.fullSlideCount)
    }

    /// A button's shortcut keeps the action the button was first drawn with, so everything is looked up when it runs: what
    /// shows now, how wide the window is and which screen is open.
    private func toggleSidebar() {
        if unfocused.isNarrow {
            narrowSidebars.formSymmetricDifference([sidebarScreen])
        } else {
            prefersSidebar.toggle()
        }
    }

    /// The wider top edge of the frame: room for the window buttons, then the sidebar toggle.
    private func topBar(showsSidebar: Bool, bell: some View) -> some View {
        HStack(spacing: Space.s4) {
            IconButton(Symbol.sidebar, label: showsSidebar ? "Hide sidebar" : "Show sidebar", symbolSize: 16) {
                toggleSidebar()
            }
            .shortcut(.toggleSidebar)
            // The View menu's item does the same. The window answers the keys first, so they never work twice.
            .sidebarAction(isShown: showsSidebar) { toggleSidebar() }
            .accessibilityIdentifier("topbar.sidebar")
            // ⌘[ and ⌘] live on the Go menu's Back and Forward, which call the same moves.
            IconButton(Symbol.back, label: "Back", help: model.shortcuts.hint("Back", .back), symbolSize: 15) { navigation.goBack() }
                .disabled(!navigation.canGoBack)
                .accessibilityIdentifier("topbar.back")
            IconButton(Symbol.forward, label: "Forward", help: model.shortcuts.hint("Forward", .forward), symbolSize: 15) { navigation.goForward() }
                .disabled(!navigation.canGoForward)
                .accessibilityIdentifier("topbar.forward")
            Spacer(minLength: 0)
                .frame(maxHeight: .infinity)
                .anchorPreference(key: ReaderTitleBarBounds.self, value: .bounds) { [.available: $0] }
            RefreshButton()
            bell
        }
        // Clears the window's close, minimise and zoom buttons.
        .padding(.leading, 84)
        .padding(.trailing, Space.s16)
        .frame(height: Size.topBar)
        .background(TitleBarArea())
    }

    /// The sidebar and the rounded container holding the screen and the file.
    private func shell(
        sidebarWidth: CGFloat, sweep: ReaderSweepLayout, slide: SidebarSlide, focus: ReaderFocusSlide, page: some View
    ) -> some View {
        SidebarSplit(width: sidebarWidth, expandedWidth: clampedSidebarWidth, sweep: sweep, slide: slide, focus: focus,
                     fill: model.reader.item == nil ? courseFill : .readerStage) {
            Sidebar(showsLabels: slide.isExpanded, expandedWidth: clampedSidebarWidth)
                .overlay(alignment: .trailing) {
                    if slide.isExpanded {
                        SidebarResizeHandle(width: $sidebarWidth)
                            .transition(.identity)
                    }
                }
        } panel: { layout in
            ViewerSplit(
                focusesDocument: readerFocusPage != nil, sweep: layout, slide: slide, focus: focus,
                courseFill: courseFill,
                drag: readerDrag, onRestingSplit: { unfocused.split = $0 }
            ) { page }
            .overlay { HistorySwipeOverlay() }
        }
    }

    /// The colour behind the open screen, for the strips a slide leaves uncovered.
    private var courseFill: Color { NewUITokens(scheme: scheme).canvas }

    @ViewBuilder private var coursePane: some View {
        #if DEBUG
        let _ = onPageBuild?()
        #endif
        VStack(spacing: 0) {
            if let notice = model.sessionNotice {
                SessionBanner(message: notice)
                    .transition(.offset(y: -Space.s8).combined(with: .opacity))
            }
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .id(model.selection)
                .transition(.identity)
        }
        .motion(Motion.base, value: model.sessionNotice != nil)
        .background(Color.stage)
        .modifier(HistorySwipeShift())
    }

    @ViewBuilder private var detail: some View {
        switch model.selection {
        case .home:
            NewHomeView(activity: homeActivity, showUpdates: showUpdates, fixedNow: fixedNow)
        case .upcoming:
            UpcomingView().accessibilityIdentifier("screen.assignments")
        case .messages:
            NewMessagesView().accessibilityIdentifier("screen.messages")
        case .calendar:
            NewCalendarView(position: Bindable(navigation).calendarPosition)
        case .updates:
            NewUpdatesView(loader: updatesLoader)
        case .course(let id):
            if let course = model.account?.courses.all.first(where: { $0.courseId == id }) {
                CourseDetailView(course: course)
            } else {
                // The one empty state, centred in the page like every other.
                NewUIEmptyState(icon: Symbol.course, title: "This course is no longer in your list") {
                    NewUIEmptyAction(title: "Home") { navigation.show(.home) }
                        .padding(.top, Space.s4)
                        .accessibilityIdentifier("missing-course.home")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var isHome: Bool { model.selection == .home }

    /// The screens whose files take keyboard focus when they open.
    private var readerFocusPage: AppModel.Selection? {
        switch model.selection {
        case .home: .home
        case .updates: .updates
        case .calendar: .calendar
        case .messages, .upcoming, .course: nil
        }
    }

    /// A screen as the narrow window's sidebar tells them apart: the courses share one choice.
    private enum SidebarScreen { case home, updates, calendar, messages, assignments, course }

    private var sidebarScreen: SidebarScreen {
        switch model.selection {
        case .home: .home
        case .updates: .updates
        case .calendar: .calendar
        case .messages: .messages
        case .upcoming: .assignments
        case .course: .course
        }
    }

    private func showUpdates() {
        homeActivity.popoverIsOpen = false
        navigation.show(.updates)
    }
}

/// Where things last were outside focus mode and when the sidebar changed. An object, because the layout closures that read it can hold an older
/// copy of a `@State` value, and recording a place must not draw the window again.
@MainActor private final class UnfocusedPlaces {
    /// The title bar tabs keep this place while focus mode hides them.
    var tabs: CGRect?
    /// Focus mode's slide keeps the start it had at entry, even if the sidebar changes on the way.
    var split: ReaderSweepLayout?
    var sidebarChange: SidebarChange?
    /// Whether the window is too narrow for the person's own sidebar choice, so each screen has one of its own.
    var isNarrow = false
}

struct ReaderTitleBarBounds: PreferenceKey {
    enum Region { case reader, available }

    static var defaultValue: [Region: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [Region: Anchor<CGRect>], nextValue: () -> [Region: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

/// Only the sidebar follows the changing width. The panel lays out at its destination and slides there.
struct SidebarSplit<SidebarContent: View, Panel: View>: View {
    let width: CGFloat
    let expandedWidth: CGFloat
    let sweep: ReaderSweepLayout
    let slide: SidebarSlide
    let focus: ReaderFocusSlide
    let fill: Color
    @ViewBuilder var sidebar: () -> SidebarContent
    @ViewBuilder var panel: (ReaderSweepLayout) -> Panel

    var body: some View {
        let focused = focus.isFocused
        GeometryReader { geometry in
            // In focus mode the sidebar rests just outside the window's leading edge, where its slide ends.
            let slot = focused ? 0 : width
            let panelWidth = max(0, sweep.windowWidth - slot)
            let panelHeight = max(0, geometry.size.height - (focused ? 0 : Size.frameEdge))
            HStack(alignment: .top, spacing: 0) {
                sidebarColumn(height: geometry.size.height)
                    .frame(width: slot, alignment: focused ? .topTrailing : .topLeading)
                    .focusSlide(focus, from: focus.sidebarWidth)
                    // The course slides out behind the sidebar in focus mode; otherwise the panel slides over it.
                    .zIndex(focused ? 1 : 0)
                    .allowsHitTesting(!focused)
                    .accessibilityHidden(focused)
                panel(sweep.matchingSidebar(slot))
                    .frame(width: panelWidth, height: panelHeight)
                    .sidebarSlide(slide, travel: slide.panelTravel)
                    // The content slides inside a window-sized mask. Moving the mask with the
                    // content would carry the right corners away, cutting into the PDF controls
                    // on reversal. Only the leading edge follows the sidebar.
                    .frame(width: sweep.windowWidth, alignment: .trailing)
                    .background { fill.allowsHitTesting(false) }
                    // Apply the antialiased edge once where the panel and its fill overlap.
                    .compositingGroup()
                    .mask {
                        SlideSample(progress: slide.progress) { sample in
                            // Keep the focus mask rounded: a square mask can leave Plans blank on return.
                            RoundedRectangle(cornerRadius: focused ? ReaderFocusChrome.leastPanelRadius : Radius.panel,
                                             style: .continuous)
                                .padding(.leading, focused ? 0 : Sidebar.compactWidth + slide.panelTravel * sample)
                        }
                        .motion(slide.animation, value: slide.isExpanded)
                    }
                    .frame(width: panelWidth, alignment: .trailing)
                    .contentShape(Rectangle())
            }
        }
    }

    /// Each row clips its full-width label inside its own trailing inset as the sidebar narrows.
    private func sidebarColumn(height: CGFloat) -> some View {
        let content = sidebar().transaction(value: slide.isExpanded) { $0.animation = nil }
        return SlideSample(progress: slide.progress) { expansion in
            content
                .environment(\.sidebarHasDetailsRoom,
                             expansion * (expandedWidth - Sidebar.compactWidth) >= Size.sidebarIconSlot)
                .environment(\.sidebarIsInTransition, expansion > 0 && expansion < 1)
                .environment(\.sidebarExpansion, expansion)
                .frame(width: Sidebar.compactWidth + slide.panelTravel * expansion, height: height, alignment: .topLeading)
                .clipped()
                .contentShape(Rectangle())
        }
        .motion(slide.animation, value: slide.isExpanded)
    }
}

/// A thin strip on the sidebar's right edge: drag to resize between `Size.sidebarMin` and
/// `Size.sidebarMax`, double-click to go back to `Size.sidebar`.
private struct SidebarResizeHandle: View {
    @Binding var width: Double
    @State private var startWidth: Double?
    @State private var isInside = false

    var body: some View {
        Color.clear
            .frame(width: Space.s8)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering, !isInside {
                    isInside = true
                    NSCursor.resizeLeftRight.push()
                } else if !hovering, isInside {
                    isInside = false
                    NSCursor.pop()
                }
            }
            .onDisappear {
                if isInside {
                    isInside = false
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = startWidth ?? width
                        startWidth = start
                        width = Self.clamped(start + Double(value.translation.width))
                    }
                    .onEnded { _ in startWidth = nil }
            )
            .onTapGesture(count: 2) { reset() }
            .help("Drag to resize the sidebar; double-click to reset")
            .accessibilityElement()
            .accessibilityLabel("Resize sidebar")
            .accessibilityValue("\(Int(Self.clamped(width).rounded())) points")
            .accessibilityHint("Swipe up or down to widen or narrow the sidebar")
            // VoiceOver and keyboard users step the width without a mouse, as with Home's tiles.
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: width = Self.clamped(width + Self.step)
                case .decrement: width = Self.clamped(width - Self.step)
                @unknown default: break
                }
            }
            .accessibilityAction(named: "Reset sidebar width") { reset() }
            .accessibilityIdentifier("sidebar.resize")
    }

    /// How far one accessibility increment moves the edge.
    private static let step: Double = 24

    /// A damaged preference must not reach layout or the `Int` in the handle's value.
    static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return Double(Size.sidebar) }
        return min(max(value, Double(Size.sidebarMin)), Double(Size.sidebarMax))
    }

    private func reset() { width = Double(Size.sidebar) }
}

private struct Sidebar: View {
    /// Space between the sidebar's edges and its row fills.
    private static let inset = Space.s8
    // The same gutters and leading icon column fit in the compact sidebar.
    static let compactWidth = 2 * (inset + Space.s8) + Size.sidebarIconSlot
    /// The redesigned source list is one pitch (owner, 10 Dec 2026: "zoomed out a little"): every row's
    /// fill is `Size.sidebarRow` tall and rows sit `Space.s4` apart, destinations and courses alike.
    static let newRowPadding = (Size.sidebarRow - Size.sidebarIconSlot) / 2
    static let newRowGap = Space.s4
    /// Regular at rest and medium for where you are, so only one row speaks up.
    static func labelFont(selected: Bool) -> Font { .system(size: TypeScale.control, weight: selected ? .medium : .regular) }

    let showsLabels: Bool
    let expandedWidth: CGFloat

    @Environment(AppModel.self) private var model
    @Environment(Updater.self) private var updater
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @State private var activeAction = WriteAction()
    /// The course whose menu asked to save it.
    @State private var savingCourse: Int?

    var body: some View {
        let activeCourses = model.account?.courses.active ?? []
        let badges = SidebarCourseInitials.make(for: model.account?.courses.all ?? [], locale: locale)
        VStack(alignment: .leading, spacing: 0) {
            // The app's own places stay put; only the courses scroll.
            VStack(alignment: .leading, spacing: Self.newRowGap) { destinations }
                .padding(.horizontal, Self.inset)
                // The first row starts where the content's top corner stops curving, as the last row
                // ends where the bottom corner starts to.
                .padding(.top, Radius.panel)
            if !activeCourses.isEmpty {
                Rectangle()
                    .fill(NewUITokens(scheme: scheme).scheduleLine)
                    .frame(height: 0.5)
                    .padding(.horizontal, Self.inset)
                    .padding(.top, Space.s8)
                    .accessibilityHidden(true)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Self.newRowGap) {
                        if (model.account?.courses.all ?? []).isEmpty {
                            courseListState
                                // Status text wraps on the label line rather than truncating at the icon column.
                                .padding(.horizontal, Space.s16)
                                .sidebarDetails(showsLabels)
                        }
                        ForEach(activeCourses) { course in
                            courseRow(course, badge: badges[course.id])
                        }
                        if case .failed(let message) = activeAction.phase {
                            ErrorLine(message)
                                .padding(.horizontal, Space.s16)
                                .sidebarDetails(showsLabels)
                        }
                    }
                    // The tab reveal already follows the animated width.
                    .animation(nil, value: showsLabels)
                    .padding(.horizontal, Self.inset)
                    .padding(.top, Space.s8)
                    // The last row keeps clear of the bottom edge and the freshness line.
                    .padding(.bottom, Space.s8)
                }
                .scrollIndicators(showsLabels ? .automatic : .hidden)
                .scrollBounceBehavior(.basedOnSize)
                // Keyboard moves (Go menu) keep the chosen row in view.
                .onChange(of: model.selection) { _, selection in
                    proxy.scrollTo(selection)
                }
            }
            footer
        }
        // The icon slot sets the height, even when the text is hidden.
        .environment(\.rowVerticalPadding, Self.newRowPadding)
        // Rows sit on the frame colour, so their fills are the stronger sidebar pair over it.
        .environment(\.rowSurface, Color.rail)
        .environment(\.rowSelectedFill, Color.sidebarSelected)
        .environment(\.rowHoverFill, Color.sidebarHover)
        .environment(\.rowFillFitsIcon, true)
        .environment(\.sidebarMovingLabelWidth, expandedWidth - Self.compactWidth)
        .background(Color.rail)
        .updateCheckAction { updater.checkAndAnswer() }
    }

    /// App-wide controls above the courses.
    @ViewBuilder private var destinations: some View {
        // Same row as the destinations below, so the label lines up with theirs.
        RowButton(selected: false, action: { navigation.openPalette() }) {
            SidebarRowLabel(showsLabel: showsLabels) {
                SidebarSymbol(name: Symbol.search, color: Color.textMuted)
            } label: {
                Text("Search")
                    .font(Self.labelFont(selected: false))
                    .foregroundStyle(Color.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .help(model.shortcuts.hint("Search", .search))
        .accessibilityLabel("Search")
        .accessibilityIdentifier("rail.search")
        DestinationRow(
            symbol: Symbol.home, destinationColor: .home,
            title: "Home", identifier: "rail.home", selection: .home, showsLabel: showsLabels
        )
        DestinationRow(
            symbol: Symbol.plan, destinationColor: .calendar,
            title: "Calendar", identifier: "rail.calendar", selection: .calendar,
            showsLabel: showsLabels
        )
        MessagesDestinationRow(showsLabel: showsLabels)
    }

    private var updateLabel: LocalizedStringKey {
        if case .available = updater.phase { return "Update available" }
        return "App update"
    }

    /// With the file filling the window the course pane, and the banner it carries, is out of sight; the
    /// sidebar says the session has ended and offers the same Sign in, so recovery is never hidden.
    @ViewBuilder private var sessionRecovery: some View {
        if SessionCue.place(
            full: model.reader.isFull, focused: model.reader.isFocused,
            detailClosed: model.homeColumnIsEmpty && model.selection == .home && model.reader.share == nil
        ) == .sidebar,
           let notice = model.sessionNotice {
            Group {
                if showsLabels {
                    VStack(alignment: .leading, spacing: Space.s6) {
                        Text(notice)
                            .font(Type.t13)
                            .foregroundStyle(Color.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Sign in") { model.beginSignIn() }
                            .buttonStyle(.bordered)
                            .accessibilityHint("Opens your browser to sign in again")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.s16)
                    .padding(.vertical, Space.s8)
                } else {
                    IconButton(Symbol.account, label: "\(notice) Sign in", help: notice, symbolSize: Size.icon) {
                        model.beginSignIn()
                    }
                    .overlay(alignment: .topTrailing) {
                        // The slim sidebar has no room for the notice, so the account icon carries an alert badge.
                        Image(systemName: Symbol.error)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.white, Color.danger)
                            .font(.system(size: Size.icon * 0.55, weight: .bold))
                            .padding(Space.s2)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("rail.session")
            .transition(.opacity)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            sessionRecovery
            if updater.isVisible || updater.isAnswerOpen {
                HStack(spacing: 0) {
                    UpdateRailButton(isOpen: Bindable(updater).isAnswerOpen)
                    Text(updateLabel)
                        .font(Type.t12)
                        .foregroundStyle(Color.textMuted)
                        .lineLimit(1)
                        .fixedSize(horizontal: !showsLabels, vertical: false)
                        .padding(.leading, Space.s4)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .clipped()
                        .sidebarDetails(showsLabels)
                }
                .padding(.horizontal, Self.inset + Space.s4)
            }
            if !(model.account?.courses.archived ?? []).isEmpty {
                // An open archived course has no row of its own here.
                let archiveSelected = navigation.isArchiveOpen
                    || (model.account?.courses.archived ?? []).contains { model.selection == .course($0.courseId) }
                let archiveColor = archiveSelected ? Color.text : Color.textMuted
                RowButton(selected: archiveSelected, action: { navigation.isArchiveOpen.toggle() }) {
                    SidebarRowLabel(showsLabel: showsLabels) {
                        SidebarSymbol(
                            name: Symbol.archive,
                            color: archiveColor
                        )
                    } label: {
                        Text("Archived courses")
                            .font(Self.labelFont(selected: archiveSelected))
                            .foregroundStyle(archiveColor)
                        Spacer(minLength: 0)
                        // Beside Messages' unread count, a number here reads as something waiting.
                    }
                }
                .help("Archived courses")
                .accessibilityLabel("Archived courses")
                .accessibilityIdentifier("rail.archive")
                .popover(isPresented: Bindable(navigation).isArchiveOpen, arrowEdge: .trailing) {
                    NewArchivePopover().environment(navigation)
                }
                .padding(.horizontal, Self.inset)
            }
            FreshnessLine(state: model.account?.courses.state ?? CollectionState())
                .frame(width: expandedWidth - Space.s32, alignment: .leading)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Space.s16)
                .padding(.vertical, Space.s4)
                .sidebarDetails(showsLabels)
        }
        // The last row ends level with the content's bottom edge, where its bottom corner stops curving.
        .padding(.bottom, Size.frameEdge)
    }

    private func courseRow(_ course: Course, badge: SidebarCourseInitials?) -> some View {
        CourseSidebarRow(
            course: course, badge: badge, showsLabels: showsLabels,
            expandedRowWidth: expandedWidth - 2 * Self.inset
        )
            .contextMenu {
                // A child view reads the active list itself, because macOS keeps a context menu
                // built for a row's first state.
                ActiveMenuItem(courseId: course.courseId, action: activeAction) {
                    await toggleActive(course)
                }
                // Its progress and Stop are in the redesigned Resources.
                SaveCourseMenuItem { savingCourse = course.courseId }
                if let url = model.absoluteURL(course.url) {
                    Button("Open on the website") { NSWorkspace.shared.open(url) }
                }
            }
            .popover(isPresented: Binding(
                get: { savingCourse == course.courseId }, set: { if !$0, savingCourse == course.courseId { savingCourse = nil } }
            ), arrowEdge: .trailing) {
                OfflineFilesPreview(scope: .init(courseId: course.courseId)) { savingCourse = nil }
            }
            .id(AppModel.Selection.course(course.courseId))
            .transition(.offset(y: -Space.s4).combined(with: .opacity))
    }

    private func toggleActive(_ course: Course) async {
        _ = await activeAction.run { try await model.account?.courses.toggleActive(course) }
    }

    private var courseListState: some View {
        EmptyState(state: model.account?.courses.state ?? CollectionState(), empty: "This account has no courses", wraps: true,
                   quietUnderSessionBanner: true)
    }
}

/// A course: the name opens it; the chevron on the right shows its sections.
private struct CourseSidebarRow: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let course: Course
    let badge: SidebarCourseInitials?
    let showsLabels: Bool
    let expandedRowWidth: CGFloat
    @State private var isHovering = false
    @FocusState private var chevronFocused: Bool

    private var isExpanded: Bool { navigation.expandedCourses.contains(course.courseId) }

    var body: some View {
        let isSelected = model.selection == .course(course.courseId)
        VStack(alignment: .leading, spacing: 0) {
            RowButton(selected: isSelected && !isExpanded, action: { open(nil) }) {
                SidebarRowLabel(showsLabel: showsLabels, clearsChevron: isHovering || isExpanded || chevronFocused) {
                    if let badge {
                        SidebarCourseBadgeView(badge: badge, courseID: course.id)
                    }
                } label: {
                    WholeWordName(name: course.shortTitle, native: .systemFont(ofSize: TypeScale.control, weight: isSelected ? .medium : .regular)) {
                        Text(verbatim: $0).foregroundStyle(Color.text)
                    }
                    .font(Sidebar.labelFont(selected: isSelected))
                    Spacer(minLength: 0)
                }
            }
            .help(course.displayTitle)
            .accessibilityLabel(course.displayTitle)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("\(showsLabels ? "sidebar" : "rail").course.\(course.courseId)")
            .overlay(alignment: .trailing) {
                chevron
                    .modifier(SidebarSettledFade())
                    .sidebarDetails(showsLabels)
            }
            // The icon rail shows courses only: tab icons without their names would read as more courses.
            if isExpanded {
                let available = navigation.availableCourseTabs(for: course.courseId)
                let tabs = CourseTab.redesigned.filter(available.contains)
                let metrics = SidebarTabMetrics()
                SidebarTabReveal(
                    fullHeight: metrics.fullHeight(tabCount: tabs.count), showsLabels: showsLabels,
                    expandedRowWidth: expandedRowWidth
                ) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(tabs, id: \.self) { tab in
                            let title = tab.redesignedTitle
                            let tabSelected = isSelected && navigation.tab(for: course.courseId) == tab
                            RowButton(selected: tabSelected, action: { open(tab) }) {
                                SidebarRowLabel(showsLabel: true, iconSlot: metrics.iconSlot) {
                                    Image(systemName: tab.symbol(selected: tabSelected))
                                        .symbolRenderingMode(.hierarchical)
                                        .font(.system(size: GlyphSize.control))
                                } label: {
                                    Text(title)
                                        .font(Sidebar.labelFont(selected: tabSelected))
                                        .lineLimit(1)
                                }
                                .padding(.leading, metrics.indent)
                                .foregroundStyle(tabSelected ? Color.text : Color.textMuted)
                            }
                            .environment(\.rowVerticalPadding, metrics.rowPadding)
                            .help(title)
                            .accessibilityLabel(title)
                            .accessibilityIdentifier("sidebar.course.\(course.courseId).\(tab.title)")
                        }
                    }
                    .padding(.top, metrics.top)
                    .overlay(alignment: .topLeading) {
                        SidebarTreeGuide()
                    }
                }
            }
        }
        .highlightOnHover { isHovering = $0 }
    }

    private var chevron: some View {
        NewHomeButton(radius: Radius.small, action: toggleDisclosure) { chevronLabel }
        .focused($chevronFocused)
        .padding(.trailing, Space.s4)
        .opacity(isHovering || isExpanded || chevronFocused ? 1 : 0)
        .accessibilityLabel(isExpanded ? "Hide sections of \(course.shortTitle)" : "Show sections of \(course.shortTitle)")
        .accessibilityIdentifier("sidebar.expand.\(course.courseId)")
    }

    private var chevronLabel: some View {
        Image(systemName: Symbol.disclosure)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color.textMuted)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .frame(width: Size.controlSmall, height: Size.controlSmall)
            .contentShape(Rectangle())
    }

    private func toggleDisclosure() {
        let animation = NewHomeInput.pointerAnimation(Motion.base, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
        NewHomeInput.animate(animation) {
            if isExpanded {
                navigation.expandedCourses.remove(course.courseId)
            } else {
                navigation.expandedCourses.insert(course.courseId)
            }
        }
    }

    private func open(_ tab: CourseTab?) {
        navigation.show(.course(course.courseId), tab: tab)
    }
}

/// The geometry of an open course's tab rows, shared by the rows and their reveal's height.
private struct SidebarTabMetrics {

    /// A smaller icon slot, rows that touch, and the whole row one native step (16 pt) in from
    /// the course's row, under a tree guide (owner, 10 Dec 2026).
    var iconSlot: CGFloat { Size.sidebarChildIconSlot }
    var rowPadding: CGFloat { (Size.sidebarChildRow - Size.sidebarChildIconSlot) / 2 }
    var top: CGFloat { Space.s2 }
    var indent: CGFloat { Size.sidebarChildIndent }

    func fullHeight(tabCount: Int) -> CGFloat {
        guard tabCount > 0 else { return 0 }
        return top + CGFloat(tabCount) * (iconSlot + 2 * rowPadding)
    }
}

/// A quiet vertical line under the course's badge, down the open course's tab rows: the trunk of a
/// directory tree, as in Finder's or Xcode's navigator (owner, 10 Dec 2026). The selected tab keeps the
/// grey fill; the guide adds no ring or dot.
private struct SidebarTreeGuide: View {
    var body: some View {
        Rectangle()
            .fill(Color.sidebarGuide)
            .frame(width: 0.5)
            .frame(maxHeight: .infinity)
            // Centred under the badge: the row's own inset, then half the badge's slot.
            .padding(.leading, Space.s8 + Size.sidebarIconSlot / 2 - 0.25)
            .padding(.vertical, Space.s4)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

/// Reveal the tab rows at their settled width without remeasuring them as the sidebar moves.
private struct SidebarTabReveal<Content: View>: View {
    let fullHeight: CGFloat
    let showsLabels: Bool
    let expandedRowWidth: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .environment(\.sidebarMovingLabelWidth, nil)
            .frame(width: expandedRowWidth)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(SidebarRevealEffect(fullHeight: fullHeight))
            .contentShape(Rectangle())
            .allowsHitTesting(showsLabels)
            .accessibilityHidden(!showsLabels)
    }
}

/// The only part of a reveal that reads the sidebar's per-frame expansion, so the tab rows
/// themselves are not rebuilt on every frame of the sidebar animation.
private struct SidebarRevealEffect: ViewModifier {
    @Environment(\.sidebarExpansion) private var expansion
    let fullHeight: CGFloat

    func body(content: Content) -> some View {
        Color.clear
            .frame(height: fullHeight * expansion)
            .overlay(alignment: .topLeading) {
                content.opacity(expansion)
            }
            .clipped()
    }
}

/// Shows a trailing control only near the settled width: it leaves in the first quarter of a
/// collapse and lands in the last quarter of an expand, so it never rides the moving edge.
/// Like `SidebarRevealEffect`, only this modifier reads the per-frame expansion.
private struct SidebarSettledFade: ViewModifier {
    @Environment(\.sidebarExpansion) private var expansion

    func body(content: Content) -> some View {
        content.opacity(min(max((expansion - 0.75) / 0.25, 0), 1))
    }
}

struct ActiveMenuItem: View {
    @Environment(AppModel.self) private var model
    let courseId: Int
    let action: WriteAction
    let toggle: () async -> Void

    var body: some View {
        // The star itself: with nothing starred every course counts as active, but none has been made active.
        let isActive = model.account?.courses.starred.contains(courseId) == true
        Button(isActive ? "Remove from active" : "Make active") { Task { await toggle() } }
            .disabled(action.isRunning)
    }
}

/// Reads whether a save is running itself, as `ActiveMenuItem` reads the active list.
private struct SaveCourseMenuItem: View {
    @Environment(AppModel.self) private var model
    let ask: () -> Void

    var body: some View {
        Button("Save course", action: ask).disabled(model.account?.files.offline.progress != nil)
    }
}

/// At rest the label fits the row. While the sidebar moves, or sits closed, it keeps its
/// expanded layout and the edge clips it, so it never re-truncates frame by frame.
struct SidebarRowLabel<Icon: View, Label: View>: View {
    @Environment(\.sidebarMovingLabelWidth) private var movingLabelWidth
    @Environment(\.sidebarIsInTransition) private var isInTransition
    let showsLabel: Bool
    var clearsChevron = false
    var iconSlot = Size.sidebarIconSlot
    @ViewBuilder var icon: () -> Icon
    @ViewBuilder var label: () -> Label

    var body: some View {
        HStack(spacing: 0) {
            icon()
                .frame(width: iconSlot, height: iconSlot)
                .accessibilityHidden(true)
            Color.clear
                .frame(height: iconSlot)
                .overlay(alignment: .leading) {
                    HStack(spacing: Space.s8, content: label)
                        .padding(.leading, Space.s8)
                        .frame(width: !showsLabel || isInTransition ? movingLabelWidth : nil, alignment: .leading)
                        .allowsHitTesting(showsLabel)
                        .accessibilityHidden(!showsLabel)
                }
                .clipped()
                // The chevron overlays the row: a cut title ends before it, with room between them.
                .padding(.trailing, clearsChevron ? Space.s16 : 0)
        }
    }
}

private struct SidebarSymbol: View {
    let name: String
    let color: Color

    var body: some View {
        Image(systemName: name)
            .symbolRenderingMode(.hierarchical)
            .font(.system(size: name == Symbol.home ? GlyphSize.sidebarHome : GlyphSize.sidebar))
            .foregroundStyle(color)
    }
}

private extension EnvironmentValues {
    @Entry var sidebarHasDetailsRoom = true
    @Entry var sidebarIsInTransition = false
    @Entry var sidebarExpansion: CGFloat = 1
    @Entry var sidebarMovingLabelWidth: CGFloat? = nil
}

private struct SidebarDetails: ViewModifier {
    @Environment(\.sidebarHasDetailsRoom) private var hasDetailsRoom
    let visible: Bool

    func body(content: Content) -> some View {
        content
            .opacity(hasDetailsRoom ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
    }
}

private extension View {
    func sidebarDetails(_ visible: Bool) -> some View {
        modifier(SidebarDetails(visible: visible))
    }
}

/// One of the app's own places in the source list: icon, label and an optional count.
private struct DestinationRow: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    let symbol: String
    let destinationColor: NewUITokens.SidebarDestination
    let title: String
    let identifier: String
    let selection: AppModel.Selection
    let showsLabel: Bool
    var count: Int = 0

    var body: some View {
        let isSelected = model.selection == selection
        let iconColor = NewUITokens(scheme: scheme).sidebarDestinationColor(destinationColor)
        RowButton(selected: isSelected, action: { navigation.show(selection) }) {
            SidebarRowLabel(showsLabel: showsLabel) {
                SidebarSymbol(name: symbol, color: iconColor)
            } label: {
                Text(title)
                    .font(Sidebar.labelFont(selected: isSelected))
                    .foregroundStyle(Color.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if count > 0 {
                    CountLabel(count: count)
                }
            }
        }
        .help(title)
        .accessibilityLabel(count > 0 ? "\(title), \(count)" : title)
        .accessibilityIdentifier(identifier)
    }
}

private struct MessagesDestinationRow: View {
    @Environment(AppModel.self) private var model
    let showsLabel: Bool

    var body: some View {
        DestinationRow(
            symbol: Symbol.message, destinationColor: .messages,
            title: "Messages", identifier: "rail.messages", selection: .messages,
            showsLabel: showsLabel, count: model.unreadThreadCount ?? 0
        )
        .task(id: model.selection) { await model.refreshUnreadThreadCount() }
    }
}

/// Refresh everything, then the screen in front. Lives in the top bar beside Search.
private struct RefreshButton: View {
    @Environment(AppModel.self) private var model
    @FocusedValue(\.refreshCurrent) private var refreshCurrent
    @State private var spins = 0

    /// What to say when the plans or resources on screen are a saved copy because reading them again failed: the list
    /// looks the same either way.
    private var staleNote: String? {
        guard case .course(let id) = model.navigation.selection else { return nil }
        switch model.navigation.tab(for: id) {
        case .plans:
            guard let plans = model.account?.content.plans[id], let state = model.account?.content.plansState[id],
                  case .failed = state.phase, !plans.isEmpty || state.lastSuccess != nil else { return nil }
            guard let read = state.lastSuccess else { return String(localized: "Plans couldn’t be refreshed. These are an earlier copy.") }
            return String(localized: "Plans couldn’t be refreshed. These are from \(read.formatted(.relative(presentation: .named))).")
        case .materials:
            guard let read = model.account?.content.oldestStaleListing(courseId: id) else { return nil }
            return String(localized: "Resources couldn’t be refreshed. These are from \(read.formatted(.relative(presentation: .named))).")
        default: return nil
        }
    }

    var body: some View {
        let stale = staleNote
        IconButton(
            stale == nil ? Symbol.refresh : Symbol.refreshFailed, label: "Refresh",
            help: stale ?? String(localized: "Refresh"), symbolSize: 14, rotateValue: spins
        ) {
            if NewHomeInput.isPointer { spins += 1 }
            let current = refreshCurrent
            Task {
                await model.refreshAll()
                await current?.actions()
            }
        }
        .accessibilityIdentifier("topbar.refresh")
    }
}
