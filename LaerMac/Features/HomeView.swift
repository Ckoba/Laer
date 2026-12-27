import AppKit
import LaerCore
import os
import SwiftUI
import UniformTypeIdentifiers

/// Everything at a glance on a customizable grid: each section scales across grid footprints to
/// reveal progressively richer content and actions, and rearranges smoothly in edit mode.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scheduleWeek = WeekSchedule.defaultWeek()
    /// Home's first load has run, so a collection still unknown is unavailable rather than loading.
    @State private var hasLoaded = false
    @State private var content = HomeContent()
    /// The pane's exact width, for placing a held tile. Not observed: it changes on every frame of
    /// the sidebar animation, and only the column count changes what Home shows.
    @State private var paneWidth = HomePaneWidth()
    /// Columns for the pane's width, stored only when the count changes; nil until measured.
    @State private var measuredColumns: Int?
    @State private var isEditingLinks = false
    @State private var isComposingMessage = false
    @State private var isShowingGallery = false
    @State private var layout: HomeLayout
    @State private var isEditing: Bool
    @State private var lift: HomeLift?
    /// Where the drag started whose lift the pane's resizing ended; the rest of it does nothing.
    @State private var abandonedDrag: CGPoint?
    /// Each tile's frame in the grid, for picking the slot a dragged tile lands in.
    @State private var tileFrames = HomeTileFrames()
    /// The grid's rows as last laid out, read when a tile is picked up.
    @State private var gridRows = HomeGridRowsBox()
    @State private var threads = HomeContent.messageThreads()

    /// The height of a row a tile can be dropped into that no tile sizes yet.
    private let dropRowHeight: CGFloat = 152

    /// The time now; a spec sets its own.
    private let clock: () -> Date
    /// Counts the midnights Home stayed open through. Reading it draws Home again at each one.
    @State private var midnights = 0

    init(layout: HomeLayout = HomeLayout.load(), isEditing: Bool = false, clock: @escaping () -> Date = { Date() }) {
        _layout = State(initialValue: layout)
        _isEditing = State(initialValue: isEditing)
        self.clock = clock
    }

    private var innerWidth: CGFloat { Self.innerWidth(paneWidth.value) }

    private var gridColumns: Int { measuredColumns ?? 1 }

    private static func innerWidth(_ paneWidth: CGFloat) -> CGFloat { max(paneWidth - 2 * Size.contentInset, 1) }

    /// 4 columns on a wide pane, 2 on medium, 1 on narrow.
    private static func columns(forPaneWidth paneWidth: CGFloat) -> Int {
        let inner = innerWidth(paneWidth)
        if inner >= 760 { return 4 }
        if inner >= 460 { return 2 }
        return 1
    }

    /// The same in edit mode, so arranging tiles never moves them.
    private let columnSpacing: CGFloat = Space.s32
    private let rowSpacing: CGFloat = Space.s32

    private var scheduleRequest: ScheduleWeeks.Request {
        ScheduleWeeks.Request(weekContaining: scheduleWeek, model: model)
    }

    var body: some View {
        let _ = midnights
        let now = clock()
        let request = scheduleRequest
        let week = model.scheduleWeeks.week(request, on: .home)
        let tiles = content.tiles(in: model, days: week.days, threads: threads, now: now, hasLoaded: hasLoaded)
        GeometryReader { proxy in
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header(now: now)
                        homeGrid(now: now, week: week, tiles: tiles)
                    }
                    .padding(Size.contentInset)
                    .padding(.bottom, Space.s32)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Color.stage
                            .contentShape(Rectangle())
                            .onLongPressGesture(minimumDuration: 0.45) {
                                guard !isEditing else { return }
                                withMotion(Motion.base, reduceMotion: reduceMotion) { isEditing = true }
                            }
                    )
                }
                .onChange(of: navigation.requestsHomeUpdates && measuredColumns != nil && tileFrames[.updates] != nil, initial: true) { _, requested in
                    if requested {
                        scroll.scrollTo(HomeBlock.updates, anchor: .top)
                        navigation.requestsHomeUpdates = false
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            // A held tile's size and the rows it snaps to were taken at the old width.
            if let lift, abs(width - paneWidth.value) > 0.5 {
                abandonedDrag = lift.startLocation
                self.lift = nil
            }
            paneWidth.value = width
            let columns = Self.columns(forPaneWidth: width)
            if measuredColumns != columns { measuredColumns = columns }
        }
        .background(Color.stage)
        .undividedRows()
        .environment(\.homeEditing, isEditing)
        .onChange(of: layout) { _, new in new.save() }
        .onDisappear { navigation.requestsHomeUpdates = false }
        .onChange(of: isEditing) { _, editing in
            if !editing {
                lift = nil
                isShowingGallery = false
            }
        }
        .onExitCommand {
            if isShowingGallery {
                isShowingGallery = false
            } else if isEditing {
                withMotion(Motion.fast, reduceMotion: reduceMotion) { isEditing = false }
            }
        }
        .sheet(isPresented: $isComposingMessage) {
            NewMessageView(onClose: { isComposingMessage = false }) { threadId in
                isComposingMessage = false
                await threads.refresh(using: model)
                await model.refreshUnreadThreadCount()
                navigation.openThread(threadId)
            }
            .environment(model)
            .environment(navigation)
            .frame(minWidth: 520, minHeight: 380)
        }
        .navigationTitle("Home")
        .task { await load() }
        .onChange(of: model.activeCourses.map(\.courseId)) { Task { await model.loadExamPlan() } }
        .task(id: request) { await loadSchedule(request) }
        .onDefaultScheduleWeekChange { scheduleWeek = $0 }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            midnights += 1
        }
        .refreshAction {
            let week = WeekSchedule.defaultWeek()
            if week != scheduleWeek {
                scheduleWeek = week
                await load(force: true)
            } else {
                async let schedule: Void = loadSchedule(scheduleRequest)
                await load(force: true)
                await schedule
            }
        }
    }

    private func loadSchedule(_ request: ScheduleWeeks.Request) async {
        guard ParityGate.personalCalendar else { return }
        await model.scheduleWeeks.load(request, on: .home, using: model)
    }

    private func load(force: Bool = false) async {
        async let exams: Void = model.loadExamPlan(force: force)
        await model.loadTasks()
        if ParityGate.messages {
            async let unread: Void = model.refreshUnreadThreadCount()
            if force { await threads.refresh(using: model) } else { await threads.load(using: model) }
            await unread
        }
        await model.loadActivePlans()
        await model.loadActiveUpdates()
        hasLoaded = true
        await exams
    }

    // MARK: Grid

    @ViewBuilder
    private func homeGrid(now: Date, week: ScheduleWeek, tiles: HomeContent.Tiles) -> some View {
        let visibleItems = layout.items.filter { tiles.shows($0.block) }
        let placements = HomeLayout.arrange(lift?.preview ?? visibleItems, columns: gridColumns)
        let hidden = layout.hidden(among: tiles.availableBlocks)

        VStack(alignment: .leading, spacing: Space.s24) {
            HomeGridLayout(
                columns: gridColumns,
                columnSpacing: columnSpacing,
                rowSpacing: rowSpacing,
                heldRows: lift?.rows,
                dropRowHeight: dropRowHeight,
                placedRows: gridRows
            ) {
                ForEach(placements) { placement in
                    let block = placement.item.block
                    HomeTileChrome(
                        placement: placement,
                        isEditing: isEditing,
                        isLifted: lift?.block == block,
                        isResizing: lift?.block == block && lift?.kind == .resize,
                        gridColumns: gridColumns,
                        onRemove: {
                            withMotion(Motion.base, reduceMotion: reduceMotion) {
                                layout.update(with: HomeLayout.pinned(visibleItems, columns: gridColumns))
                                layout.remove(block)
                            }
                        },
                        onSetSize: { size in setSize(size, of: block, visible: visibleItems) },
                        onMoveChanged: { value in moveChanged(block, value, visible: visibleItems) },
                        onResizeChanged: { value in resizeChanged(block, value, visible: visibleItems) },
                        onEnded: { value in liftEnded(value, visible: visibleItems) },
                        onReset: { liftReset(block) }
                    ) {
                        sectionContent(for: placement, now: now, week: week, tiles: tiles)
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("homeGrid")) } action: {
                        tileFrames[block] = $0
                    }
                    .modifier(HomeTileFrameProbe(block: block))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("home.tile.\(block.rawValue)")
                    .id(block)
                    .layoutValue(key: HomePlacementKey.self, value: placement)
                }
            }
            .coordinateSpace(name: "homeGrid")
            .background(alignment: .topLeading) {
                if let lift {
                    HomeDropSpots(cells: dropCells(lift, placements: placements))
                }
            }
            .overlay(alignment: .topLeading) {
                if let lift, let placement = placements.first(where: { $0.item.block == lift.block }) {
                    // The held tile itself, drawn live above the grid rather than as a snapshot.
                    let frame = liftFrame(lift)
                    HomeTileFace(isLifted: !lift.isSettling) {
                        sectionContent(for: placement, now: now, week: week, tiles: tiles)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if lift.kind == .resize {
                            CornerArcShape(radius: Radius.m)
                                .stroke(Color.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .frame(width: 14, height: 14)
                                .padding(Space.s6)
                                .offset(x: HomeTileOutline.outset, y: HomeTileOutline.outset)
                        }
                    }
                    .scaleEffect(lift.kind == .move && !lift.isSettling ? 1.03 : 1)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                    .allowsHitTesting(false)
                    .transaction { if !lift.isSettling { $0.animation = nil } }
                }
            }
            // Only edits animate; arriving, resizing the window and data loading place tiles at once.
            .motion(Motion.base, value: isEditing ? placements : nil)

            if isEditing, !hidden.isEmpty {
                addSectionBar(hidden: hidden, available: tiles.availableBlocks)
            }
        }
    }

    // MARK: Moving and resizing

    private var columnWidth: CGFloat {
        let cols = CGFloat(max(1, gridColumns))
        return max((innerWidth - (cols - 1) * columnSpacing) / cols, 1)
    }

    /// Starts a lift on the first movement, from where the tile is shown now. The rows keep the
    /// heights they have now, plus a row below the last to drop into, until the tile settles.
    private func beginLift(_ kind: HomeLift.Kind, _ block: HomeBlock, _ value: DragGesture.Value, visible: [HomeLayout.Item]) -> HomeLift? {
        if value.startLocation == abandonedDrag { return nil }
        if let lift {
            if lift.isSettling { return nil }
            // The same drag continues; anything else means the last drag never reported its end.
            if lift.block == block, lift.kind == kind, lift.startLocation == value.startLocation { return lift }
        }
        guard let frame = tileFrames[block] else { return nil }
        let (start, rows) = HomeGridRows.lifting(
            visible, columns: gridColumns, placed: gridRows.value, dropRowHeight: dropRowHeight, gap: rowSpacing
        )
        let session = HomeLift(
            kind: kind, block: block, start: start, startFrame: frame, rows: rows,
            grab: CGSize(width: value.startLocation.x - frame.minX, height: value.startLocation.y - frame.minY),
            startLocation: value.startLocation, pointer: value.location, translation: value.translation,
            preview: start
        )
        lift = session
        return session
    }

    /// Where the held tile is drawn: under the pointer when moving, its corner on the pointer when
    /// resizing, always within the grid's width so the pane's edges never cut it off.
    private func liftFrame(_ lift: HomeLift) -> CGRect {
        if let settle = lift.settleFrame { return settle }
        let start = lift.startFrame
        switch lift.kind {
        case .move:
            let x = lift.pointer.x - lift.grab.width
            let y = lift.pointer.y - lift.grab.height
            return CGRect(
                x: min(max(x, 0), max(innerWidth - start.width, 0)), y: max(y, -Space.s16),
                width: start.width, height: start.height
            )
        case .resize:
            let width = min(max(start.width + lift.translation.width, columnWidth * 0.75), innerWidth)
            let height = max(start.height + lift.translation.height, dropRowHeight * 0.6)
            return CGRect(x: min(start.minX, innerWidth - width), y: start.minY, width: width, height: height)
        }
    }

    private func moveChanged(_ block: HomeBlock, _ value: DragGesture.Value, visible: [HomeLayout.Item]) {
        let cols = max(1, gridColumns)
        guard var session = beginLift(.move, block, value, visible: visible) else { return }
        let startPlacements = HomeLayout.arrange(session.start, columns: cols)
        guard let startPlacement = startPlacements.first(where: { $0.item.block == block }) else { return }
        session.pointer = value.location
        let frame = liftFrame(session)
        let column = min(max(Int((frame.minX / (columnWidth + columnSpacing)).rounded()), 0), cols - startPlacement.columnSpan)
        let row = session.rows.nearestOpenRow(to: frame.minY)
        let preview = HomeLayout.placing(
            block, at: HomeGridCell(column: column, row: row), size: nil, in: session.start, columns: cols
        )
        update(session, preview: preview)
    }

    private func resizeChanged(_ block: HomeBlock, _ value: DragGesture.Value, visible: [HomeLayout.Item]) {
        guard var session = beginLift(.resize, block, value, visible: visible) else { return }
        session.translation = value.translation
        let frame = liftFrame(session)
        let startRow = HomeLayout.arrange(session.start, columns: gridColumns).first { $0.item.block == block }?.row ?? 0
        let size = block.snapSize(
            targetColumns: Double((frame.width + columnSpacing) / (columnWidth + columnSpacing)),
            targetRows: session.rows.rowsReached(from: startRow, height: frame.height, fallback: dropRowHeight),
            maxColumns: gridColumns
        )
        let preview = HomeLayout.placing(block, at: nil, size: size, in: session.start, columns: gridColumns)
        update(session, preview: preview)
    }

    /// The empty cells a held tile can be dropped into, drawn only while one is held.
    private func dropCells(_ lift: HomeLift, placements: [HomeGridPlacement]) -> [HomeDropSpots.Cell] {
        let cols = max(1, gridColumns)
        let rows = lift.rows.holding(placements, gap: rowSpacing, dropRowHeight: dropRowHeight)
        var taken = Set<HomeGridCell>()
        for p in placements {
            for r in p.row..<(p.row + p.rowSpan) {
                for c in p.column..<(p.column + p.columnSpan) { taken.insert(HomeGridCell(column: c, row: r)) }
            }
        }
        var cells: [HomeDropSpots.Cell] = []
        for r in 0..<rows.count where rows.heights[r] > 0 {
            for c in 0..<cols where !taken.contains(HomeGridCell(column: c, row: r)) {
                let rect = CGRect(
                    x: CGFloat(c) * (columnWidth + columnSpacing), y: rows.top(of: r),
                    width: columnWidth, height: rows.heights[r]
                )
                cells.append(HomeDropSpots.Cell(cell: HomeGridCell(column: c, row: r), frame: rect))
            }
        }
        return cells
    }

    /// The held tile follows at once; the others glide when the spot it would land in changes.
    private func update(_ session: HomeLift, preview: [HomeLayout.Item]) {
        var session = session
        if preview == session.preview {
            lift = session
        } else {
            session.preview = preview
            withMotion(Motion.base, reduceMotion: reduceMotion) { lift = session }
        }
    }

    /// Saves where the tile landed and lets it settle into its slot, then the rows go back to
    /// their content's height. A click on the corner steps to the next size.
    private func liftEnded(_ value: DragGesture.Value, visible: [HomeLayout.Item]) {
        abandonedDrag = nil
        guard var session = lift, !session.isSettling else { return }
        if session.kind == .resize, hypot(value.translation.width, value.translation.height) < 4 {
            lift = nil
            if let item = visible.first(where: { $0.block == session.block }) {
                setSize(session.block.nextSize(after: item.size, maxColumns: gridColumns), of: session.block, visible: visible)
            }
            return
        }
        let edited = session.preview
        guard !reduceMotion, let slot = tileFrames[session.block] else {
            layout.update(with: edited)
            lift = nil
            return
        }
        session.settleFrame = slot
        withAnimation(Motion.base) {
            lift = session
            layout.update(with: edited)
        } completion: {
            guard lift?.isSettling == true else { return }
            withAnimation(Motion.base) { lift = nil }
        }
    }

    /// A drag SwiftUI cancelled without reporting its end puts the tile back where it was.
    private func liftReset(_ block: HomeBlock) {
        if let lift, lift.block == block, !lift.isSettling {
            withMotion(Motion.base, reduceMotion: reduceMotion) { self.lift = nil }
        }
    }

    private func setSize(_ size: HomeTileSize, of block: HomeBlock, visible: [HomeLayout.Item]) {
        withMotion(Motion.base, reduceMotion: reduceMotion) {
            layout.update(with: HomeLayout.placing(block, at: nil, size: size, in: visible, columns: gridColumns))
        }
    }

    @ViewBuilder
    private func sectionContent(for placement: HomeGridPlacement, now: Date, week: ScheduleWeek, tiles: HomeContent.Tiles) -> some View {
        let size = placement.item.size
        let spanW = placement.columnSpan
        switch placement.item.block {
        case .due:
            due(now: now, tiles: tiles, size: size, effectiveColumns: spanW)
        case .schedule:
            schedule(now: now, week: week, tiles: tiles, size: size, effectiveColumns: spanW)
        case .updates:
            courseNews(tiles, size: size, effectiveColumns: spanW)
        case .messages:
            inbox(tiles, size: size, effectiveColumns: spanW)
        case .plans:
            upNext(tiles, now: now, size: size, effectiveColumns: spanW)
        case .exams:
            examRows(tiles, size: size, effectiveColumns: spanW)
        }
    }

    private func addSectionBar(hidden: [HomeBlock], available: [HomeBlock]) -> some View {
        HStack {
            Spacer(minLength: 0)
            AddSectionButton(isPresented: $isShowingGallery, hidden: hidden) { block in
                withMotion(Motion.base, reduceMotion: reduceMotion) { layout.add(block) }
                if layout.hidden(among: available).isEmpty { isShowingGallery = false }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, Space.s8)
    }

    private func header(now: Date) -> some View {
        PageHeader(title: now.formatted(.dateTime.weekday(.wide).day().month(.wide))) {
            HStack(spacing: Space.s16) {
                editButton
                // Hidden rather than removed while editing, so Edit/Done never moves when clicked.
                linkStrip
                    .opacity(isEditing ? 0 : 1)
                    .allowsHitTesting(!isEditing)
                    .accessibilityHidden(isEditing)
            }
        }
    }

    private var editButton: some View {
        Button {
            // The edit controls fade in at the base pace and out a little faster.
            withMotion(isEditing ? Motion.fast : Motion.base, reduceMotion: reduceMotion) { isEditing.toggle() }
        } label: {
            // Both words share one width, so the button keeps its size when its title changes.
            ZStack {
                Text("Edit").font(Type.t13).opacity(isEditing ? 0 : 1)
                Text("Done").font(Type.t13.weight(.semibold)).opacity(isEditing ? 1 : 0)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isEditing ? "Done" : "Edit")
        }
        // The hover pill leaves the Add links chip's room around the word; it reaches past the
        // button's edges, so nothing in the header moves.
        .buttonStyle(QuietButtonStyle(foreground: isEditing ? Color.accent : nil, outset: Space.s8))
        // The title swaps at once rather than cross-fading the two words.
        .transaction { $0.animation = nil }
        .focusEffectDisabled()
        .keyboardShortcut(isEditing ? .defaultAction : nil)
        .accessibilityIdentifier("home.edit")
    }

    /// The person's own links, such as exam, mail and sign-in sites, in one labelled menu.
    private var linkStrip: some View {
        Group {
            if model.studyLinks.isEmpty {
                LinkChip(title: "Add links", symbol: Symbol.add) { isEditingLinks = true }
            } else {
                Menu {
                    ForEach(model.studyLinks) { link in
                        Button { model.open(link) } label: { Label(link.title, systemImage: link.icon) }
                    }
                    Divider()
                    Button { isEditingLinks = true } label: { Label("Edit links…", systemImage: Symbol.edit) }
                } label: {
                    HStack(spacing: Space.s4) {
                        Image(systemName: Symbol.website)
                            .font(.system(size: 11, weight: .semibold))
                            .accessibilityHidden(true)
                        Text("School links")
                            .font(Type.t13)
                            .lineLimit(1)
                    }
                    .foregroundStyle(Color.textMuted)
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .tint(Color.textMuted)
                .fixedSize()
                .padding(.trailing, -4)
                .help("Your school's links")
                .accessibilityLabel("School links")
            }
        }
        .popover(isPresented: $isEditingLinks, arrowEdge: .bottom) {
            LinksEditor().environment(model)
        }
    }

    // MARK: - Schedule

    @ViewBuilder
    private func schedule(
        now: Date, week: ScheduleWeek, tiles: HomeContent.Tiles, size: HomeTileSize, effectiveColumns: Int
    ) -> some View {
        let state = HomeContent.displayState(week.state, hasLoaded: hasLoaded)
        if tiles.shows(.schedule) {
            HomeSection(
                title: "Schedule",
                action: size == .s1x1 ? nil : ("Open calendar", { navigation.show(.calendar) })
            ) {
                switch size {
                case .s1x1:
                    schedulePreview(now: now, upcoming: tiles.schedule, state: state, limit: 1)
                case .s2x1:
                    schedulePreview(now: now, upcoming: tiles.schedule, state: state, limit: 3)
                case .s2x2:
                    schedulePreview(now: now, upcoming: tiles.schedule, state: state, limit: 5)
                default:
                    if effectiveColumns >= 3 {
                        scheduleWeekStrip(now: now, week: week, state: state)
                    } else if effectiveColumns == 2 {
                        scheduleTwoDayStrip(now: now, days: week.days, upcoming: tiles.schedule, state: state)
                    } else {
                        schedulePreview(now: now, upcoming: tiles.schedule, state: state, limit: 5)
                    }
                }
            }
        }
    }

    /// 4×2: working-week strip with one column per day and course-coloured schedule blocks.
    @ViewBuilder
    private func scheduleWeekStrip(now: Date, week: ScheduleWeek, state: CollectionState) -> some View {
        let visible = week.visibleDays(on: .home)
        if visible.isEmpty || (state.lastSuccess == nil && visible.allSatisfy { $0.blocks.isEmpty }) {
            unknownOrEmpty(state, "No classes this week")
        } else {
            HStack(alignment: .top, spacing: Space.s12) {
                ForEach(visible) { day in
                    scheduleDayColumn(day: day, now: now)
                }
            }
        }
    }

    /// Medium-pane fallback for 4×2 Schedule: Today + Tomorrow side-by-side columns.
    @ViewBuilder
    private func scheduleTwoDayStrip(
        now: Date, days: [ScheduleDay], upcoming: [ScheduleBlock], state: CollectionState
    ) -> some View {
        let pair = ScheduleWeek.todayAndTomorrow(in: days)
        if pair.isEmpty || (state.lastSuccess == nil && pair.allSatisfy { $0.blocks.isEmpty }) {
            schedulePreview(now: now, upcoming: upcoming, state: state, limit: 5)
        } else {
            HStack(alignment: .top, spacing: Space.s16) {
                ForEach(pair) { day in
                    scheduleDayColumn(day: day, now: now)
                }
            }
        }
    }

    private func scheduleDayColumn(day: ScheduleDay, now: Date) -> some View {
        let calendar = Calendar.current
        let isToday = calendar.isDateInToday(day.date)
        let labels = ScheduleWeek.dayLabels(day)
        let blocks = ScheduleWeek.stripBlocks(in: day)
        return VStack(alignment: .leading, spacing: Space.s6) {
            HStack(spacing: Space.s4) {
                Text(labels.weekday)
                    .font(Type.t12)
                    .foregroundStyle(isToday ? Color.text : Color.textMuted)
                    .lineLimit(1)
                Text(labels.number)
                    .font(isToday ? Type.t12.weight(.semibold) : Type.t12)
                    .foregroundStyle(isToday ? Color.onAccent : Color.textMuted)
                    .monospacedDigit()
                    .frame(minWidth: 20, minHeight: 20)
                    .background(Circle().fill(isToday ? Color.accentFill : Color.clear))
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            Rectangle().fill(Color.border).frame(height: 1).accessibilityHidden(true)

            if blocks.isEmpty {
                Spacer(minLength: Space.s12)
            } else {
                VStack(alignment: .leading, spacing: Space.s6) {
                    ForEach(blocks) { block in
                        ScheduleStripBlock(block: block, now: now, time: ScheduleWeek.timeLabel(for: block, as: .strip(now: now)))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func schedulePreview(now: Date, upcoming: [ScheduleBlock], state: CollectionState, limit: Int) -> some View {
        let preview = ScheduleWeek.preview(from: upcoming, now: now)
        if preview.isEmpty {
            unknownOrEmpty(state, "No more classes this week")
        } else {
            VStack(alignment: .leading, spacing: Space.s4) {
                ForEach(Array(preview.prefix(limit))) { block in
                    EventBlock(
                        block: block, timeLabel: ScheduleWeek.timeLabel(for: block, as: .preview(now: now)),
                        showsPlan: limit == 5
                    )
                }
            }
        }
    }

    /// The empty line once a read says there is nothing, else the spinner, the error or unavailable.
    private func unknownOrEmpty(_ state: CollectionState, _ empty: String) -> some View {
        EmptyState(state: state, empty: empty)
            .padding(.vertical, Space.s6)
    }

    // MARK: - Next lectures

    @ViewBuilder
    private func upNext(_ tiles: HomeContent.Tiles, now: Date, size: HomeTileSize, effectiveColumns: Int) -> some View {
        if tiles.shows(.plans) {
            HomeSection(title: "Next lectures", headingIdentifier: "home.heading.plans") {
                if let first = tiles.lectures.first {
                    switch size {
                    case .s1x1:
                        upNextCompact(first, now: now)
                    case .s2x1:
                        upNextCard(first, now: now, readingLimit: 2, showsNote: false)
                    case .s2x2:
                        VStack(alignment: .leading, spacing: 0) {
                            upNextCard(first, now: now, readingLimit: 3)
                            if !tiles.lecturesThisWeek.isEmpty {
                                HomeList {
                                    ForEach(tiles.lecturesThisWeek) { entry in
                                        lectureRow(entry, label: StudyDates.lecture(entry.plan, now: now))
                                    }
                                }
                                .padding(.top, Space.s8)
                            }
                        }
                    default:
                        let secondary = tiles.secondaryLectures
                        if effectiveColumns >= 2, !secondary.isEmpty {
                            HStack(alignment: .top, spacing: Space.s24) {
                                upNextCard(first, now: now, readingLimit: 5)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)

                                VStack(alignment: .leading, spacing: Space.s12) {
                                    ForEach(secondary) { entry in
                                        upNextCard(entry, now: now, readingLimit: 2)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                        } else {
                            upNextCard(first, now: now, readingLimit: 5)
                        }
                    }
                } else if let empty = tiles.emptyLectures {
                    unknownOrEmpty(empty.state, empty.message)
                }
            }
        }
    }

    private func upNextCard(_ lecture: UpcomingLecture, now: Date, readingLimit: Int, showsNote: Bool = true) -> UpNextCard {
        let courseId = lecture.course.courseId
        return UpNextCard(
            lecture: lecture,
            topic: PlanTopics.displayName(of: lecture.plan, topics: model.topics[courseId] ?? []),
            note: showsNote ? model.lectureNote(for: lecture.plan, course: lecture.course) : nil,
            readingLimit: readingLimit,
            now: now,
            openLecture: { openPlan(lecture) },
            openReading: { openReading($0, courseId: courseId) }
        )
    }

    /// 1×1: title, course, and when only.
    private func upNextCompact(_ lecture: UpcomingLecture, now: Date) -> some View {
        RowButton(action: { openPlan(lecture) }) {
            VStack(alignment: .leading, spacing: Space.s4) {
                Text(lecture.plan.name ?? "Untitled plan")
                    .font(Type.t13.weight(.semibold))
                    .foregroundStyle(Color.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: Space.s6) {
                    CourseDot(courseId: lecture.course.courseId)
                    Text(lecture.course.shortTitle)
                        .font(Type.t12)
                        .foregroundStyle(Color.textMuted)
                        .lineLimit(1)
                }
                if let when = StudyDates.lecture(lecture.plan, now: now) {
                    Text(when)
                        .font(Type.t12)
                        .foregroundStyle(Color.textMuted)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, -Space.s8)
        .accessibilityElement(children: .combine)
    }

    private func lectureRow(_ entry: UpcomingLecture, label: String?) -> some View {
        ListRow(
            title: entry.plan.name ?? "Untitled plan",
            subtitle: entry.course.shortTitle,
            subtitleDot: Color.course(entry.course.courseId),
            action: { openPlan(entry) },
            meta: { RowTrailing(date: label) }
        )
    }

    private func openPlan(_ lecture: UpcomingLecture) {
        navigation.open(lecture.plan, courseId: lecture.course.courseId)
    }

    // MARK: - Messages

    @ViewBuilder
    private func inbox(_ tiles: HomeContent.Tiles, size: HomeTileSize, effectiveColumns: Int) -> some View {
        let items = tiles.messages
        if tiles.shows(.messages) {
            let showsCompose = (size == .s2x2 || size == .s4x2) && ParityGate.writes
            let showsOpenLink = size != .s1x1 && ParityGate.messages
            HomeSection(
                title: "Messages",
                count: items.isEmpty ? nil : tiles.unreadCount,
                trailing: {
                    HStack(spacing: Space.s12) {
                        if showsCompose {
                            Button {
                                isComposingMessage = true
                            } label: {
                                HStack(spacing: Space.s4) {
                                    Image(systemName: Symbol.compose)
                                        .font(.system(size: 11, weight: .regular))
                                        .accessibilityHidden(true)
                                    Text("New message")
                                        .font(Type.t12)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(QuietButtonStyle(foreground: Color.accent, outset: Space.s4))
                            .focusEffectDisabled()
                            .help("New message")
                            .accessibilityLabel("New message")
                        }
                        if showsOpenLink {
                            SectionLink("Open messages") { navigation.show(.messages) }
                        }
                    }
                }
            ) {
                if items.isEmpty {
                    unknownOrEmpty(tiles.messagesState, "No recent messages")
                } else {
                    switch size {
                    case .s1x1:
                        inboxSummary(unread: tiles.unreadCount, latest: tiles.latestMessage)
                    case .s2x1:
                        HomeList {
                            ForEach(items.prefix(3)) { item in messageRow(item, previewLines: 1) }
                        }
                    case .s2x2:
                        HomeList {
                            ForEach(items.prefix(5)) { item in messageRow(item, previewLines: 1) }
                        }
                    default:
                        if effectiveColumns >= 2, items.count >= 2 {
                            let columns = tiles.messageColumns
                            HStack(alignment: .top, spacing: Space.s24) {
                                HomeList {
                                    ForEach(columns.left) { item in messageRow(item, previewLines: 2) }
                                }
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                HomeList {
                                    ForEach(columns.right) { item in messageRow(item, previewLines: 2) }
                                }
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                        } else {
                            HomeList {
                                ForEach(items.prefix(6)) { item in messageRow(item, previewLines: 2) }
                            }
                        }
                    }
                }
            }
        }
    }


    /// 1×1: unread count and latest thread sender.
    private func inboxSummary(unread: Int, latest: InboxItem?) -> some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            RowButton(action: { navigation.show(.messages) }) {
                HStack(spacing: Space.s6) {
                    Circle()
                        .fill(unread > 0 ? Color.accent : Color.borderStrong)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(unread > 0 ? "\(unread) unread" : "All read")
                        .font(Type.t13)
                        .foregroundStyle(Color.text)
                        .monospacedDigit()
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            if let latest {
                RowButton(action: { navigation.openThread(latest.threadId) }) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text(latest.place)
                            .font(latest.isUnread ? Type.t13.weight(.semibold) : Type.t13)
                            .foregroundStyle(Color.text)
                            .lineLimit(1)
                        if let date = latest.date {
                            Text(StudyDates.relative(date))
                                .font(Type.t12)
                                .foregroundStyle(Color.textMuted)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .environment(\.rowsCompact, true)
        .padding(.horizontal, -Space.s8)
    }

    private func messageRow(_ item: InboxItem, previewLines: Int) -> some View {
        RowButton(action: { navigation.openThread(item.threadId) }) {
            HStack(alignment: .center, spacing: Space.s8) {
                Avatar(name: item.senderName, imageURL: item.imageURL, size: 28)
                    .overlay(alignment: .leading) {
                        if item.isUnread {
                            Circle().fill(Color.accent).frame(width: 6, height: 6)
                                .offset(x: -Space.s8 + 1)
                                .accessibilityHidden(true)
                        }
                    }
                HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text(item.place)
                            .font(item.isUnread ? Type.t13.weight(.semibold) : Type.t13)
                            .foregroundStyle(Color.text)
                            .lineLimit(1)
                        Text(item.title)
                            .font(Type.t12)
                            .foregroundStyle(Color.textMuted)
                            .lineLimit(previewLines)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    RowTrailing(date: item.date.map { StudyDates.relative($0) })
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.isUnread ? "Unread" : "")
    }

    // MARK: - Updates

    @ViewBuilder
    private func courseNews(_ tiles: HomeContent.Tiles, size: HomeTileSize, effectiveColumns: Int) -> some View {
        let items = tiles.updates.prefix(size.updateLimit)
        if tiles.shows(.updates) {
            HomeSection(title: "Updates") {
                if items.isEmpty {
                    EmptyState(state: tiles.updatesState, empty: "No recent updates")
                } else {
                    switch size {
                    case .s1x1:
                        if let entry = items.first {
                            RowButton(action: { openUpdate(entry) }) {
                                VStack(alignment: .leading, spacing: Space.s4) {
                                    Text(updateText(entry))
                                        .font(Type.body)
                                        .foregroundStyle(Color.text)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    HStack(spacing: Space.s6) {
                                        CourseDot(courseId: entry.course.courseId)
                                        Text(entry.course.shortTitle)
                                            .font(Type.t12)
                                            .foregroundStyle(Color.textMuted)
                                            .lineLimit(1)
                                    }
                                    if let published = entry.update.published {
                                        Text(StudyDates.relative(published))
                                            .font(Type.t12)
                                            .foregroundStyle(Color.textMuted)
                                            .monospacedDigit()
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, -Space.s8)
                            .accessibilityElement(children: .combine)
                        }
                    case .s2x1:
                        // One-line compact headlines.
                        HomeList {
                            ForEach(items, id: \.update.notificationId) { entry in
                                RowButton(action: { openUpdate(entry) }) {
                                    HStack(alignment: .firstTextBaseline, spacing: Space.s6) {
                                        CourseDot(courseId: entry.course.courseId)
                                        // Only a dot marks the course here, so the sentence keeps its name.
                                        Text(entry.update.displayText.nonEmpty ?? String(localized: "Update"))
                                            .font(Type.body)
                                            .foregroundStyle(Color.text)
                                            .lineLimit(1)
                                        Spacer(minLength: Space.s8)
                                        RowTrailing(date: entry.update.published.map { StudyDates.relative($0) })
                                    }
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                        .environment(\.rowsCompact, true)
                    case .s2x2:
                        HomeList {
                            ForEach(items, id: \.update.notificationId) { entry in
                                updateRichRow(entry, bodyLines: 2)
                            }
                        }
                    default:
                        if effectiveColumns >= 2, items.count >= 2 {
                            let mid = (items.count + 1) / 2
                            HStack(alignment: .top, spacing: Space.s24) {
                                HomeList {
                                    ForEach(Array(items.prefix(mid)), id: \.update.notificationId) { entry in
                                        updateRichRow(entry, bodyLines: 3)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                HomeList {
                                    ForEach(Array(items.dropFirst(mid)), id: \.update.notificationId) { entry in
                                        updateRichRow(entry, bodyLines: 3)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                        } else {
                            HomeList {
                                ForEach(items, id: \.update.notificationId) { entry in
                                    updateRichRow(entry, bodyLines: 3)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// The update's sentence without the course its row already shows.
    private func updateText(_ entry: (course: Course, update: CourseUpdate)) -> String {
        let names = [entry.update.locationTitle, entry.course.title, entry.course.displayTitle].compactMap { $0 }
        return entry.update.text(withoutCourse: names).nonEmpty ?? String(localized: "Update")
    }

    private func updateRichRow(_ entry: (course: Course, update: CourseUpdate), bodyLines: Int) -> some View {
        let author = entry.update.textNamesAuthor ? nil : entry.update.publishedBy?.fullName?.nonEmpty
        let subtitle = [entry.course.shortTitle.nonEmpty, author]
            .compactMap { $0 }
            .joined(separator: " · ")
        return RowButton(action: { openUpdate(entry) }) {
            HStack(alignment: .top, spacing: Space.s8) {
                Avatar(
                    name: entry.update.publishedBy?.fullName,
                    imageURL: entry.update.publishedBy?.imageURLString,
                    size: 28
                )
                .padding(.top, Space.s2)
                HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text(updateText(entry))
                            .font(Type.body)
                            .foregroundStyle(Color.text)
                            .lineLimit(bodyLines)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: Space.s6) {
                            CourseDot(courseId: entry.course.courseId)
                            Text(subtitle)
                                .font(Type.t12)
                                .foregroundStyle(Color.textMuted)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    RowTrailing(date: entry.update.published.map { StudyDates.relative($0) })
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Due

    @ViewBuilder
    private func due(now: Date, tiles: HomeContent.Tiles, size: HomeTileSize, effectiveColumns: Int) -> some View {
        let sections = tiles.due
        let items = tiles.dueItems
        if tiles.shows(.due) {
            HomeSection(
                title: "Due",
                count: items.count,
                action: size != .s1x1 ? ("All assignments", { navigation.show(.upcoming) }) : nil
            ) {
                if items.isEmpty {
                    EmptyState(state: tiles.dueState, empty: "Nothing due in the next 7 days")
                        .padding(.vertical, Space.s6)
                } else {
                    switch size {
                    case .s1x1:
                        dueCounts(sections)
                    case .s2x1:
                        HomeList {
                            ForEach(items.prefix(3)) { task in dueCompactRow(task, now: now) }
                        }
                        .environment(\.rowsCompact, true)
                    case .s2x2:
                        HomeList {
                            ForEach(items.prefix(6)) { task in dueRow(task, now: now) }
                        }
                    default:
                        dueGrouped(now: now, sections: sections, effectiveColumns: effectiveColumns)
                    }
                }
            }
        }
    }

    /// 1×1: calm count breakdown (Overdue, Today, This week).
    private func dueCounts(_ sections: UpcomingSections) -> some View {
        let rows: [(String, Int, Bool)] = [
            (String(localized: "Overdue"), sections.overdue.count, true),
            (String(localized: "Today"), sections.today.count, false),
            (String(localized: "This week"), sections.thisWeek.count, false),
        ].filter { $0.1 > 0 }

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.0) { label, count, critical in
                RowButton(action: { navigation.show(.upcoming) }) {
                    HStack(spacing: Space.s8) {
                        Text(label)
                            .font(Type.t13)
                            .foregroundStyle(critical ? Color.danger : Color.text)
                            .lineLimit(1)
                        Spacer(minLength: Space.s8)
                        Text(count.formatted())
                            .font(Type.t13.weight(.semibold))
                            .foregroundStyle(critical ? Color.danger : Color.textMuted)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .environment(\.rowsCompact, true)
        .padding(.horizontal, -Space.s8)
    }

    private func dueCompactRow(_ task: StudyTask, now: Date) -> some View {
        let deadline = StudyDates.usable(task.deadline)
        let isOverdue = (deadline ?? .distantFuture) < now
        return RowButton(action: { navigation.openTask(task, fromHome: true) }) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s6) {
                if let courseId = task.courseId { CourseDot(courseId: courseId) }
                Text(task.title)
                    .font(Type.body)
                    .foregroundStyle(Color.text)
                    .lineLimit(1)
                Spacer(minLength: Space.s8)
                RowTrailing(date: deadline.map { StudyDates.relative($0, now: now) }, isOverdue: isOverdue)
            }
        }
        .help(StudyDates.deadline(task.deadline))
        .accessibilityElement(children: .combine)
    }

    /// 4×2: grouped into side-by-side columns with explicit submission states.
    @ViewBuilder
    private func dueGrouped(now: Date, sections: UpcomingSections, effectiveColumns: Int) -> some View {
        let rawGroups: [DueGroup] = [
            DueGroup(id: "overdue", title: String(localized: "Overdue"), tasks: sections.overdue, isCritical: true),
            DueGroup(id: "today", title: String(localized: "Today"), tasks: sections.today, isCritical: false),
            DueGroup(id: "week", title: String(localized: "This week"), tasks: sections.thisWeek, isCritical: false),
        ].filter { !$0.tasks.isEmpty }

        if effectiveColumns >= 2, rawGroups.count >= 2 {
            // With two columns a third group goes under the second.
            let columns = effectiveColumns >= 3 ? rawGroups.map { [$0] } : [[rawGroups[0]], Array(rawGroups.dropFirst())]
            HStack(alignment: .top, spacing: Space.s24) {
                ForEach(columns, id: \.first?.id) { groups in
                    VStack(alignment: .leading, spacing: Space.s12) {
                        ForEach(groups) { group in
                            dueGroupColumn(group, now: now, limit: 5)
                        }
                    }
                }
            }
        } else if effectiveColumns >= 2, let single = rawGroups.first, single.tasks.count >= 4 {
            let shown = Array(single.tasks.prefix(8))
            let mid = (shown.count + 1) / 2
            VStack(alignment: .leading, spacing: Space.s6) {
                dueGroupHeader(title: single.title, count: single.tasks.count, isCritical: single.isCritical)
                HStack(alignment: .top, spacing: Space.s24) {
                    HomeList {
                        ForEach(Array(shown.prefix(mid))) { task in dueStateRow(task, now: now) }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    HomeList {
                        ForEach(Array(shown.dropFirst(mid))) { task in dueStateRow(task, now: now) }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: Space.s12) {
                ForEach(rawGroups) { group in
                    dueGroupColumn(group, now: now, limit: 5)
                }
            }
        }
    }

    private func dueGroupColumn(_ group: DueGroup, now: Date, limit: Int) -> some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            dueGroupHeader(title: group.title, count: group.tasks.count, isCritical: group.isCritical)
            HomeList {
                ForEach(group.tasks.prefix(limit)) { task in dueStateRow(task, now: now) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func dueGroupHeader(title: String, count: Int, isCritical: Bool) -> some View {
        HStack(spacing: Space.s4) {
            Text(title)
                .font(Type.t12.weight(.semibold))
                .foregroundStyle(isCritical ? Color.danger : Color.textMuted)
            Text(count.formatted())
                .font(Type.t12)
                .foregroundStyle(isCritical ? Color.danger : Color.textFaint)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func dueRow(_ task: StudyTask, now: Date) -> some View {
        let deadline = StudyDates.usable(task.deadline)
        let isOverdue = (deadline ?? .distantFuture) < now
        let course = model.courses.first(where: { $0.courseId == task.courseId })?.shortTitle ?? task.courseTitle
        return ListRow(
            title: task.title,
            subtitle: StudyDates.taskSubtitle(course: course, status: task.status),
            subtitleDot: task.courseId.map { Color.course($0) },
            action: { navigation.openTask(task, fromHome: true) },
            meta: { RowTrailing(date: deadline.map { StudyDates.relative($0, now: now) }, isOverdue: isOverdue) }
        )
        .help(StudyDates.deadline(task.deadline))
    }

    /// Due row for the grouped 4×2 view: course on the subtitle line, submission state in `RowTrailing`.
    private func dueStateRow(_ task: StudyTask, now: Date) -> some View {
        let deadline = StudyDates.usable(task.deadline)
        let isOverdue = (deadline ?? .distantFuture) < now
        let course = model.courses.first(where: { $0.courseId == task.courseId })?.shortTitle ?? task.courseTitle
        let statusText = StudyDates.statusText(task.status)
        let statusLabel: StatusLabel? = statusText.map { text in
            StatusLabel(text, tone: text == "Done" || text == "Submitted" ? .positive : .neutral)
        }
        return ListRow(
            title: task.title,
            subtitle: course,
            subtitleDot: task.courseId.map { Color.course($0) },
            action: { navigation.openTask(task, fromHome: true) },
            meta: {
                RowTrailing(
                    date: deadline.map { StudyDates.relative($0, now: now) },
                    status: statusLabel,
                    isOverdue: isOverdue
                )
            }
        )
        .help(StudyDates.deadline(task.deadline))
    }

    // MARK: - Exams

    @ViewBuilder
    private func examRows(_ tiles: HomeContent.Tiles, size: HomeTileSize, effectiveColumns: Int) -> some View {
        let plan = tiles.exams
        let isLoading = tiles.isLoadingExam
        let failure = tiles.examFailure
        if tiles.shows(.exams) {
            HomeSection(
                title: "Exams",
                count: size == .s1x1 ? nil : plan.matches.count,
                action: size != .s1x1 && plan.fileURL != nil ? ("Open exam plan", { model.openExamPlan() }) : nil
            ) {
                if isLoading { Spinner() }
                if let failure { ErrorLine(failure) }
                if plan.matches.isEmpty && !isLoading && failure == nil {
                    HomeEmpty("No courses matched in exam plan")
                } else if !plan.matches.isEmpty {
                    switch size {
                    case .s1x1:
                        examCompactSummary(plan.matches)
                    case .s2x1:
                        HomeList {
                            ForEach(plan.matches.prefix(3)) { match in
                                ListRow(
                                    title: match.courseTitle,
                                    subtitleDot: Color.course(match.courseId),
                                    action: { model.openExamPlan(page: match.pages.first) },
                                    meta: { RowTrailing(date: Self.pagesLabel(match.pages)) }
                                )
                            }
                        }
                    case .s2x2:
                        HomeList {
                            ForEach(plan.matches) { match in examDetailedRow(match) }
                        }
                    default:
                        if effectiveColumns >= 2 {
                            let shown = Array(plan.matches.prefix(effectiveColumns >= 3 ? 4 : 2))
                            HStack(alignment: .top, spacing: Space.s24) {
                                ForEach(shown) { match in
                                    RowButton(action: { model.openExamPlan(page: match.pages.first) }) {
                                        VStack(alignment: .leading, spacing: Space.s4) {
                                            HStack(spacing: Space.s6) {
                                                CourseDot(courseId: match.courseId)
                                                Text(match.courseTitle)
                                                    .font(Type.t13)
                                                    .foregroundStyle(Color.text)
                                                    .lineLimit(2)
                                            }
                                            Text(Self.allPagesLabel(match.pages))
                                                .font(Type.t12)
                                                .foregroundStyle(Color.textMuted)
                                                .monospacedDigit()
                                                .lineLimit(1)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.horizontal, -Space.s8)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                                }
                            }
                        } else {
                            HomeList {
                                ForEach(plan.matches) { match in examDetailedRow(match) }
                            }
                        }
                    }
                }
            }
            .help(plan.fetchedAt.map { "Updated \($0.formatted(.relative(presentation: .named)))" } ?? "")
        }
    }

    private func examCompactSummary(_ matches: [ExamPlanMatch]) -> some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            RowButton(action: { model.openExamPlan(page: matches.first?.pages.first) }) {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text("\(matches.count) \(matches.count == 1 ? "course" : "courses")")
                        .font(Type.t13)
                        .foregroundStyle(Color.text)
                        .monospacedDigit()
                        .lineLimit(1)
                    if let first = matches.first {
                        HStack(spacing: Space.s6) {
                            CourseDot(courseId: first.courseId)
                            Text(first.courseTitle)
                                .font(Type.t12)
                                .foregroundStyle(Color.textMuted)
                                .lineLimit(1)
                        }
                        Text(Self.pagesLabel(first.pages))
                            .font(Type.t12)
                            .foregroundStyle(Color.textMuted)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, -Space.s8)
        .accessibilityElement(children: .combine)
    }

    private func examDetailedRow(_ match: ExamPlanMatch) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
            Button { model.openExamPlan(page: match.pages.first) } label: {
                HStack(spacing: Space.s6) {
                    CourseDot(courseId: match.courseId)
                    Text(match.courseTitle)
                        .font(Type.body)
                        .foregroundStyle(Color.text)
                        .lineLimit(1)
                }
            }
            .buttonStyle(QuietButtonStyle(outset: Space.s4))
            .focusEffectDisabled()

            Spacer(minLength: Space.s8)

            HStack(spacing: Space.s6) {
                ForEach(match.pages.prefix(4), id: \.self) { page in
                    Button { model.openExamPlan(page: page) } label: {
                        Text("p. \((page + 1).formatted())")
                            .font(Type.t12)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .buttonStyle(QuietButtonStyle(outset: Space.s4))
                    .focusEffectDisabled()
                    .accessibilityLabel("Open \(match.courseTitle), page \(page + 1)")
                }
                if match.pages.count > 4 {
                    Text("+\(match.pages.count - 4)")
                        .font(Type.t12)
                        .foregroundStyle(Color.textFaint)
                        .monospacedDigit()
                }
            }
        }
        .plainRow()
    }

    private static func pagesLabel(_ pages: [Int]) -> String {
        let shown = pages.map { ($0 + 1).formatted() }
        if shown.count <= 2 { return "p. \(shown.joined(separator: ", "))" }
        return "p. \(shown[0]) +\(shown.count - 1)"
    }

    private static func allPagesLabel(_ pages: [Int]) -> String {
        let shown = pages.prefix(4).map { ($0 + 1).formatted() }
        let suffix = pages.count > 4 ? " +\(pages.count - 4)" : ""
        return "p. \(shown.joined(separator: ", "))\(suffix)"
    }

    // MARK: Actions

    private func openUpdate(_ entry: (course: Course, update: CourseUpdate)) {
        navigation.openUpdate(entry.update, courseId: entry.course.courseId)
    }

    private func openReading(_ element: PlanPreview.Element, courseId: Int) {
        navigation.openPlanElement(element, courseId: courseId)
    }
}

// MARK: - Grid Layout Engine

private struct HomePlacementKey: LayoutValueKey {
    static let defaultValue = HomeGridPlacement(
        item: HomeLayout.Item(block: .due), column: 0, row: 0, columnSpan: 1, rowSpan: 1
    )
}

/// The heights of Home's grid rows and the gap below each. A row no tile reaches has neither,
/// so a gap in the arrangement never leaves a band of blank page.
struct HomeGridRows: Equatable {
    var heights: [CGFloat] = []
    var gaps: [CGFloat] = []

    var count: Int { heights.count }

    mutating func append(height: CGFloat, gap: CGFloat) {
        heights.append(height)
        gaps.append(gap)
    }

    /// The row shows on the page, rather than being closed up.
    func isOpen(_ row: Int) -> Bool {
        row < count && (heights[row] > 0 || gaps[row] > 0)
    }

    func top(of row: Int) -> CGFloat {
        (0..<min(row, count)).reduce(CGFloat(0)) { $0 + heights[$1] + gaps[$1] }
    }

    /// The height of `span` rows from `row`, with the gaps between them.
    func height(from row: Int, span: Int) -> CGFloat {
        let end = min(row + span, count)
        guard row < end else { return 0 }
        return (row..<end).reduce(CGFloat(0)) { $0 + heights[$1] } + (row..<(end - 1)).reduce(CGFloat(0)) { $0 + gaps[$1] }
    }

    var totalHeight: CGFloat { count == 0 ? 0 : top(of: count - 1) + heights[count - 1] }

    /// The row a held tile at `y` lands in. Rows Home closes up stay closed, so the tile only
    /// lands where a row shows.
    func nearestOpenRow(to y: CGFloat) -> Int {
        (0..<count).filter(isOpen).min { abs(top(of: $0) - y) < abs(top(of: $1) - y) } ?? 0
    }

    /// The tiles pinned to the cells they show in and the rows a held tile moves over, from the
    /// rows as `placed` last, with one more below the last to drop into. Rows Home closes up are
    /// left out, which changes nothing on screen, so no held tile can open one and move the rows
    /// below away from where the pointer finds them.
    static func lifting(
        _ visible: [HomeLayout.Item], columns: Int, placed: HomeGridRows, dropRowHeight: CGFloat, gap: CGFloat
    ) -> (items: [HomeLayout.Item], rows: HomeGridRows) {
        let cols = max(1, columns)
        let pinned = HomeLayout.pinned(visible, columns: cols)
        let placements = HomeLayout.arrange(pinned, columns: cols)
        let end = placements.map { $0.row + $0.rowSpan }.max() ?? 0
        var covered = Array(repeating: false, count: end)
        for p in placements {
            for r in p.row..<(p.row + p.rowSpan) { covered[r] = true }
        }
        var shownRow = Array(repeating: 0, count: end)
        var rows = HomeGridRows()
        for r in 0..<end {
            shownRow[r] = rows.count
            if covered[r] { rows.append(height: r < placed.count ? placed.heights[r] : dropRowHeight, gap: gap) }
        }
        rows.append(height: dropRowHeight, gap: gap)
        let items = pinned.map { item in
            guard let cell = item.cell(columns: cols), cell.row < end else { return item }
            var item = item
            item.positions[String(cols)] = HomeGridCell(column: cell.column, row: shownRow[cell.row])
            return item
        }
        return (items, rows)
    }

    /// These rows while a tile is held: each keeps its height so the drop targets stay put under
    /// the pointer, and a closed row a tile is pushed into opens at `dropRowHeight`.
    func holding(_ placements: [HomeGridPlacement], gap: CGFloat, dropRowHeight: CGFloat) -> HomeGridRows {
        let end = max(count, placements.map { $0.row + $0.rowSpan }.max() ?? 0)
        var covered = Array(repeating: false, count: end)
        for p in placements {
            for r in p.row..<min(p.row + p.rowSpan, end) { covered[r] = true }
        }
        var rows = HomeGridRows()
        for r in 0..<end {
            if isOpen(r) {
                rows.append(height: heights[r], gap: gaps[r])
            } else if covered[r] {
                rows.append(height: dropRowHeight, gap: gap)
            } else {
                rows.append(height: 0, gap: 0)
            }
        }
        return rows
    }

    /// How many rows, in fractions, a tile starting at `row` and `height` tall reaches. Closed
    /// rows don't count, a row measured zero tall is reached once its gap is, and rows past the
    /// end count as `fallback` tall.
    func rowsReached(from row: Int, height: CGFloat, fallback: CGFloat) -> Double {
        var remaining = height
        var reached = 0.0
        var r = row
        while reached < 8 {
            defer { r += 1 }
            if r < count, !isOpen(r) { continue }
            let unit = r < count ? heights[r] : fallback
            let gap = r < count ? gaps[r] : (gaps.last ?? 0)
            if unit > 0, remaining <= unit { return reached + Double(remaining / unit) }
            remaining -= unit
            if remaining <= gap { return reached + 1 }
            remaining -= gap
            reached += 1
        }
        return reached
    }
}

/// Where Home's grid last put its rows. Not observed: it is read only when a tile is picked up.
private final class HomeGridRowsBox: Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: HomeGridRows())

    var value: HomeGridRows {
        get { storage.withLock { $0 } }
        set { storage.withLock { $0 = newValue } }
    }
}

/// Deterministic 2D grid layout for Home tiles. Rows hug their content, in and out of edit mode,
/// so arranging tiles never moves them; while a tile is held the rows keep `heldRows`.
private struct HomeGridLayout: Layout {
    var columns: Int
    var columnSpacing: CGFloat
    var rowSpacing: CGFloat
    var heldRows: HomeGridRows?
    var dropRowHeight: CGFloat
    var placedRows: HomeGridRowsBox

    struct Cache {
        var placements: [HomeGridPlacement] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(placements: subviews.map { $0[HomePlacementKey.self] })
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.placements = subviews.map { $0[HomePlacementKey.self] }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let metrics = computeMetrics(width: proposal.width ?? 800, subviews: subviews, placements: cache.placements)
        return CGSize(width: metrics.totalWidth, height: metrics.rows.totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let metrics = computeMetrics(width: bounds.width, subviews: subviews, placements: cache.placements)
        if heldRows == nil { placedRows.value = metrics.rows }
        for (index, subview) in subviews.enumerated() {
            let frame = metrics.frames[index]
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private struct Metrics {
        var totalWidth: CGFloat
        var rows: HomeGridRows
        var frames: [CGRect]
    }

    private func computeMetrics(width: CGFloat, subviews: Subviews, placements: [HomeGridPlacement]) -> Metrics {
        let cols = max(1, columns)
        let totalWidth = max(width, 1)
        let colWidth = max((totalWidth - CGFloat(cols - 1) * columnSpacing) / CGFloat(cols), 1)
        let rows = heldRows.map { $0.holding(placements, gap: rowSpacing, dropRowHeight: dropRowHeight) }
            ?? measuredRows(colWidth: colWidth, subviews: subviews, placements: placements)
        let frames = placements.map { p in
            CGRect(
                x: CGFloat(p.column) * (colWidth + columnSpacing),
                y: rows.top(of: p.row),
                width: CGFloat(p.columnSpan) * colWidth + CGFloat(max(p.columnSpan - 1, 0)) * columnSpacing,
                height: rows.height(from: p.row, span: p.rowSpan)
            )
        }
        return Metrics(totalWidth: totalWidth, rows: rows, frames: frames)
    }

    /// Each row as tall as the tallest tile in it.
    private func measuredRows(colWidth: CGFloat, subviews: Subviews, placements: [HomeGridPlacement]) -> HomeGridRows {
        let totalRows = placements.map { $0.row + $0.rowSpan }.max() ?? 0
        guard totalRows > 0 else { return HomeGridRows() }

        var rowHeights = Array(repeating: CGFloat(0), count: totalRows)
        var measuredHeights: [CGFloat] = []
        measuredHeights.reserveCapacity(subviews.count)

        for (index, subview) in subviews.enumerated() {
            let p = placements[index]
            let tileW = CGFloat(p.columnSpan) * colWidth + CGFloat(max(p.columnSpan - 1, 0)) * columnSpacing
            let h = subview.sizeThatFits(ProposedViewSize(width: tileW, height: nil)).height
            measuredHeights.append(h)
            if p.rowSpan == 1, p.row < totalRows {
                rowHeights[p.row] = max(rowHeights[p.row], h)
            }
        }

        // Expand multi-row spans evenly across their rows when content exceeds current span height.
        let multiRowIndices = placements.indices
            .filter { placements[$0].rowSpan > 1 }
            .sorted { (placements[$0].row + placements[$0].rowSpan) < (placements[$1].row + placements[$1].rowSpan) }

        for index in multiRowIndices {
            let p = placements[index]
            let endRow = min(p.row + p.rowSpan, totalRows)
            guard p.row < endRow else { continue }
            let spanCount = endRow - p.row
            let currentSpan = (p.row..<endRow).reduce(CGFloat(0)) { $0 + rowHeights[$1] }
                + CGFloat(max(spanCount - 1, 0)) * rowSpacing
            let needed = measuredHeights[index]
            if needed > currentSpan {
                let extra = (needed - currentSpan) / CGFloat(spanCount)
                for r in p.row..<endRow { rowHeights[r] += extra }
            }
        }

        // A row no tile reaches closes up, so a gap never leaves a band of blank page.
        var isCovered = Array(repeating: false, count: totalRows)
        for p in placements {
            for r in p.row..<min(p.row + p.rowSpan, totalRows) { isCovered[r] = true }
        }
        var rows = HomeGridRows()
        for r in 0..<totalRows {
            rows.append(height: isCovered[r] ? rowHeights[r] : 0, gap: isCovered[r] ? rowSpacing : 0)
        }
        return rows
    }
}

// MARK: - Edit Mode Chrome, Resize Handle & Drag Reorder

/// Wraps one section tile. Out of edit mode it adds no border or fill; in edit mode it draws a
/// concentric tile frame with a top-leading remove control, a body that moves the tile, and a
/// curved bottom-trailing Control Center resize handle, all in the gap around the tile so the
/// tile keeps the frame it has out of edit mode.
struct HomeTileChrome<Content: View>: View {
    let placement: HomeGridPlacement
    let isEditing: Bool
    /// Held under the pointer; its slot shows where it will land.
    let isLifted: Bool
    let isResizing: Bool
    let gridColumns: Int
    let onRemove: () -> Void
    let onSetSize: (HomeTileSize) -> Void
    let onMoveChanged: (DragGesture.Value) -> Void
    let onResizeChanged: (DragGesture.Value) -> Void
    let onEnded: (DragGesture.Value) -> Void
    let onReset: () -> Void
    @ViewBuilder let content: () -> Content

    @GestureState private var isMoving = false

    private var item: HomeLayout.Item { placement.item }

    var body: some View {
        // One content view in and out of edit mode, so the content never fades or reloads; the
        // edit layer fades in around it.
        content()
            .allowsHitTesting(!isEditing)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // While a tile is held the rows keep their height, so taller content stops at the outline.
            .clipShape(HomeTileClip(isClipping: isEditing))
            .opacity(isLifted ? 0 : 1)
            .overlay {
                if isEditing {
                    editLayer.transition(.opacity)
                }
            }
    }

    /// The outline, the body that moves the tile, and the remove and resize controls, all in the
    /// gap around the tile.
    private var editLayer: some View {
        let shape = HomeTileOutline.shape
        let outset = HomeTileOutline.outset
        return ZStack {
            if isLifted {
                shape.fill(isResizing ? Color.accentTint : Color.clear)
                    .overlay(shape.strokeBorder(
                        isResizing ? Color.accent : Color.borderStrong,
                        style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                    ))
            } else {
                shape.strokeBorder(Color.borderStrong, lineWidth: 1)
            }
        }
        .padding(-outset)
        .contentShape(shape.inset(by: -outset))
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .named("homeGrid"))
                .updating($isMoving) { _, state, _ in state = true }
                .onChanged(onMoveChanged)
                .onEnded(onEnded)
        )
        .onChange(of: isMoving) { _, moving in
            // After `onEnded` has had its turn, so only a cancelled drag is reset.
            if !moving { DispatchQueue.main.async { onReset() } }
        }
        // Overlaid outside the drag so removing and corner resizing never move the tile.
        .overlay(alignment: .topLeading) {
            RemoveTileButton(title: item.block.title, action: onRemove)
                .offset(x: -outset - 7, y: -outset - 7)
                .opacity(isLifted ? 0 : 1)
        }
        .overlay(alignment: .bottomTrailing) {
            CornerResizeHandle(
                block: item.block,
                size: item.size,
                gridColumns: gridColumns,
                isResizing: isResizing,
                onDragChanged: onResizeChanged,
                onDragEnded: onEnded,
                onReset: onReset,
                onStepSize: onSetSize
            )
            .offset(x: outset, y: outset)
            .opacity(isLifted ? 0 : 1)
        }
    }
}

/// Clips a tile to its outline in edit mode, and not at all otherwise.
private struct HomeTileClip: Shape {
    var isClipping: Bool

    func path(in rect: CGRect) -> Path {
        guard isClipping else { return Path(rect.insetBy(dx: -10_000, dy: -10_000)) }
        let outset = HomeTileOutline.outset
        return HomeTileOutline.shape.path(in: rect.insetBy(dx: -outset, dy: -outset))
    }
}

/// Top-leading minus badge in edit mode, drawn from design tokens without filled symbol variants.
private struct RemoveTileButton: View {
    let title: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color.raised)
                    .overlay(Circle().fill(isHovering ? Color.hover : Color.clear))
                    .overlay(Circle().strokeBorder(Color.borderStrong, lineWidth: 1))
                    .frame(width: 20, height: 20)
                Capsule()
                    .fill(Color.text)
                    .frame(width: 8, height: 1.5)
            }
            .frame(width: Size.controlSmall, height: Size.controlSmall)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .help("Remove \(title)")
        .accessibilityLabel("Remove \(title)")
    }
}

/// Bottom-trailing concentric curved grip modeled on iOS 18 Control Center's corner handle.
private struct CornerResizeHandle: View {
    let block: HomeBlock
    let size: HomeTileSize
    let gridColumns: Int
    let isResizing: Bool
    let onDragChanged: (DragGesture.Value) -> Void
    let onDragEnded: (DragGesture.Value) -> Void
    let onReset: () -> Void
    let onStepSize: (HomeTileSize) -> Void
    @GestureState private var isDragging = false
    @State private var isHovering = false

    var body: some View {
        CornerArcShape(radius: Radius.m)
            .stroke(
                isResizing ? Color.accent : (isHovering ? Color.text : Color.textMuted),
                style: StrokeStyle(lineWidth: isResizing || isHovering ? 3 : 2.5, lineCap: .round)
            )
            .frame(width: 14, height: 14)
            .padding(Space.s6)
            .frame(width: Size.control, height: Size.control, alignment: .bottomTrailing)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("homeGrid"))
                    .updating($isDragging) { _, state, _ in state = true }
                    .onChanged(onDragChanged)
                    .onEnded(onDragEnded)
            )
            .onChange(of: isDragging) { _, dragging in
                if !dragging { DispatchQueue.main.async { onReset() } }
            }
            .help("Resize \(block.title)")
            .accessibilityElement()
            .accessibilityLabel("Resize \(block.title)")
            .accessibilityValue(size.accessibilityDescription)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    onStepSize(block.nextSize(after: size, maxColumns: gridColumns))
                case .decrement:
                    onStepSize(block.previousSize(before: size, maxColumns: gridColumns))
                @unknown default:
                    break
                }
            }
    }
}

/// Quarter-circle arc sitting concentrically inside a bottom-trailing rounded corner.
private struct CornerArcShape: Shape {
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = min(radius, min(rect.width, rect.height))
        let center = CGPoint(x: rect.maxX - r, y: rect.maxY - r)
        path.addArc(
            center: center,
            radius: r,
            startAngle: .degrees(8),
            endAngle: .degrees(82),
            clockwise: false
        )
        return path
    }
}

/// A tile held under the pointer, being moved or resized, and the arrangement it would land in.
private struct HomeLift: Equatable {
    enum Kind: Equatable { case move, resize }
    var kind: Kind
    var block: HomeBlock
    /// The shown tiles, each pinned to its cell, as they stood when the lift began.
    var start: [HomeLayout.Item]
    var startFrame: CGRect
    /// The rows as they stood when the lift began, with one more below to drop into.
    var rows: HomeGridRows
    /// The pointer's offset from the tile's top-leading corner when it was picked up.
    var grab: CGSize
    var startLocation: CGPoint
    var pointer: CGPoint
    var translation: CGSize
    var preview: [HomeLayout.Item]
    /// Released and gliding into this frame.
    var settleFrame: CGRect?

    var isSettling: Bool { settleFrame != nil }
}

/// The outline around a tile in edit mode.
private enum HomeTileOutline {
    static let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
    /// How far the outline sits outside the tile, inside the gap between tiles.
    static let outset = Space.s12
}

/// A tile as it looks in edit mode, in its slot or lifted under the pointer. The outline and fill
/// reach out into the gap, so the content keeps exactly the frame it has out of edit mode.
private struct HomeTileFace<Content: View>: View {
    var isLifted = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = HomeTileOutline.shape
        content()
            .allowsHitTesting(false)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(HomeTileOutline.outset)
            .background(shape.fill(Color.stage))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.borderStrong, lineWidth: 1))
            .shadow(color: isLifted ? Color.shadowPopup : .clear, radius: 12, x: 0, y: 8)
            .padding(-HomeTileOutline.outset)
    }
}

/// Empty cells a held tile can be dropped into, outlined like a tile.
private struct HomeDropSpots: View {
    struct Cell: Identifiable {
        var cell: HomeGridCell
        var frame: CGRect
        var id: HomeGridCell { cell }
    }

    let cells: [Cell]

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(cells) { cell in
                HomeTileOutline.shape
                    .strokeBorder(Color.border, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .padding(-HomeTileOutline.outset)
                    .frame(width: cell.frame.width, height: cell.frame.height)
                    .offset(x: cell.frame.minX, y: cell.frame.minY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Reports a tile's frame in the window to `homeTileFrameProbe`, when a test sets one.
private struct HomeTileFrameProbe: ViewModifier {
    @Environment(\.homeTileFrameProbe) private var probe
    let block: HomeBlock

    func body(content: Content) -> some View {
        if let probe {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { probe(block, $0) }
        } else {
            content
        }
    }
}

/// Control Center-style "Add section" button opening a gallery popover of hidden sections.
private struct AddSectionButton: View {
    @Binding var isPresented: Bool
    let hidden: [HomeBlock]
    let onAdd: (HomeBlock) -> Void
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: Space.s6) {
                Image(systemName: Symbol.newTab)
                    .font(.system(size: 11, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Add section")
                    .font(Type.t13)
                    .lineLimit(1)
            }
            .foregroundStyle(isHovering ? Color.text : Color.textMuted)
            .padding(.horizontal, Space.s12)
            .frame(height: Size.control)
            .background(ZStack { shape.fill(Color.raised); shape.fill(isHovering ? Color.hover : Color.clear) })
            .overlay(shape.strokeBorder(Color.border, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .accessibilityLabel("Add section")
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: Space.s2) {
                ForEach(hidden) { block in
                    RowButton(action: { onAdd(block) }) {
                        HStack(spacing: Space.s8) {
                            Image(systemName: block.symbol)
                                .font(.system(size: 13, weight: .regular))
                                .foregroundStyle(Color.textMuted)
                                .frame(width: Size.icon)
                                .accessibilityHidden(true)
                            Text(block.title)
                                .font(Type.t13)
                                .foregroundStyle(Color.text)
                                .lineLimit(1)
                            Spacer(minLength: Space.s8)
                            Image(systemName: Symbol.newTab)
                                .font(.system(size: 11, weight: .regular))
                                .foregroundStyle(Color.textMuted)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel("Add \(block.title)")
                }
            }
            .environment(\.rowsCompact, true)
            .padding(Space.s8)
            .frame(width: 240)
            .background(Color.raised)
        }
    }
}

// MARK: - Supporting Types

private struct DueGroup: Identifiable {
    var id: String
    var title: String
    var tasks: [StudyTask]
    var isCritical: Bool
}

private final class HomePaneWidth {
    var value: CGFloat = 0
}

private final class HomeTileFrames {
    private var frames: [HomeBlock: CGRect] = [:]

    subscript(block: HomeBlock) -> CGRect? {
        get { frames[block] }
        set { frames[block] = newValue }
    }
}

/// One compact block in Home's expanded week strip: time range above course name, with a left
/// course bar and wash, and the event kind and room below. Clicks behave as in Calendar: a course
/// event opens its matching plan through `Navigation`, any other event shows its details.
private struct ScheduleStripBlock: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @State private var isShowingDetails = false
    let block: ScheduleBlock
    let now: Date
    let time: String

    var body: some View {
        let event = block.event
        let text = ScheduledEventText(event: event, courses: model.courses)
        let tint = text.courseId.map(Color.course)
        let isPast = block.end < now
        // "Lecture · U48A": the event's own title when it differs from the course, then the room.
        let detail = [text.title, text.room].compactMap { $0 }.joined(separator: " · ").nonEmpty

        Button {
            navigation.selectScheduledEvent(event) { isShowingDetails = true }
        } label: {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(time)
                    .font(Type.t11)
                    .foregroundStyle(Color.textMuted)
                    .monospacedDigit()
                    .lineLimit(1)
                Text(text.heading)
                    .font(Type.t12.weight(.semibold))
                    .foregroundStyle(isPast ? Color.textMuted : Color.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let detail {
                    Text(detail)
                        .font(Type.t11)
                        .foregroundStyle(Color.textMuted)
                        .lineLimit(1)
                }
            }
        }
        .buttonStyle(ScheduleStripBlockStyle(tint: tint, isPast: isPast))
        .focusEffectDisabled()
        .help([text.heading, text.title, text.room].compactMap { $0 }.joined(separator: "\n"))
        .contextMenu {
            Button("Show details") { isShowingDetails = true }
        }
        .popover(isPresented: $isShowingDetails, arrowEdge: .bottom) {
            EventDetails(event: event)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            [text.heading, block.start.formatted(.dateTime.weekday(.wide).day().month()), time, detail]
                .compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityHint(text.courseId == nil ? "Shows details" : "Opens plan")
        .accessibilityIdentifier("calendar.event.\(block.event.eventId)")
    }
}

private struct ScheduleStripBlockStyle: ButtonStyle {
    let tint: Color?
    let isPast: Bool

    func makeBody(configuration: Configuration) -> some View {
        ScheduleStripBlockChrome(tint: tint, isPast: isPast, configuration: configuration)
    }
}

private struct ScheduleStripBlockChrome: View {
    @Environment(\.isFocused) private var isFocused
    @State private var isHovering = false
    let tint: Color?
    let isPast: Bool
    let configuration: ButtonStyleConfiguration

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
        configuration.label
            .padding(.leading, Space.s6 + (tint == nil ? 0 : 4))
            .padding(.trailing, Space.s6)
            .padding(.vertical, Space.s4)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(alignment: .leading) {
                if let tint {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(tint.opacity(isPast ? 0.45 : 1))
                        .frame(width: 3)
                        .padding(.vertical, Space.s4)
                        .padding(.leading, Space.s2)
                }
            }
            .background(shape.fill(tint.map { $0.opacity(isPast ? 0.06 : 0.12) } ?? Color.accentTint))
            .background(shape.fill(configuration.isPressed ? Color.pressed : isHovering ? Color.hover : Color.clear))
            .overlay { if isFocused { shape.strokeBorder(Color.accent, lineWidth: 2).allowsHitTesting(false) } }
            .contentShape(shape)
            .highlightOnHover { isHovering = $0 }
    }
}

/// An icon and text a few points apart, for meta lines.
struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Space.s4) {
            configuration.icon
            configuration.title.monospacedDigit()
        }
    }
}

/// A titled group on Home: 15pt semibold heading, optional muted count, and optional trailing
/// controls, then the group's content on the same leading edge.
private struct HomeSection<Trailing: View, Content: View>: View {
    @Environment(\.homeEditing) private var isEditing
    let title: String
    var count: Int?
    var headingIdentifier: String?
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    init(
        title: String,
        count: Int? = nil,
        headingIdentifier: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.count = count
        self.headingIdentifier = headingIdentifier
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                titleText
                    .lineLimit(1)
                    .offset(x: -1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(shownCount.map { "\(title), \($0)" } ?? title)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(headingIdentifier ?? "")
                Spacer(minLength: Space.s8)
                // Hidden rather than removed in edit mode, so the heading keeps its height.
                trailing()
                    .opacity(isEditing ? 0 : 1)
                    .allowsHitTesting(!isEditing)
                    .accessibilityHidden(isEditing)
            }
            .padding(.bottom, Space.s8)
            content()
        }
    }

    private var shownCount: Int? { (count ?? 0) > 0 ? count : nil }

    private var titleText: Text {
        let head = Text(title).font(Type.group).foregroundStyle(Color.text)
        guard let shownCount else { return head }
        return head + Text(" \(shownCount)").font(Type.groupCount).foregroundStyle(Color.textMuted)
    }
}

extension HomeSection where Trailing == AnyView {
    init(
        title: String,
        count: Int? = nil,
        headingIdentifier: String? = nil,
        action: (String, () -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            title: title,
            count: count,
            headingIdentifier: headingIdentifier,
            trailing: {
                action.map { AnyView(SectionLink($0.0, action: $0.1)) } ?? AnyView(EmptyView())
            },
            content: content
        )
    }
}

/// An empty or loading line, on the same left edge as the group's header.
private struct HomeEmpty: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Type.t13)
            .foregroundStyle(Color.textMuted)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, Space.s6)
    }
}

/// A course's own hue as a small dot, before its name or a class named after it.
struct CourseDot: View {
    let courseId: Int

    var body: some View {
        Circle()
            .fill(Color.course(courseId))
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }
}

/// One of the person's links, or the edit button at the end of the strip.
private struct LinkChip: View {
    let title: String
    var symbol: String = Symbol.open
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
        Button(action: action) {
            HStack(spacing: Space.s4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .regular))
                    .accessibilityHidden(true)
                Text(title).lineLimit(1)
            }
            .font(Type.t12)
            .foregroundStyle(isHovering ? Color.text : Color.textMuted)
            .padding(.horizontal, Space.s8)
            .frame(height: Size.controlSmall)
            .background(ZStack { shape.fill(Color.raised); shape.fill(isHovering ? Color.hover : Color.clear) })
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
    }
}

/// A link as an icon, its name on hover.
struct LinkIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(isHovering ? Color.text : Color.textMuted)
                .frame(width: Size.control, height: Size.control)
                .background(ZStack {
                    shape.fill(Color.raised)
                    shape.fill(isHovering ? Color.hover : Color.clear)
                })
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Adds, removes and orders the person's links, and holds the exam plan's address.
struct LinksEditor: View {
    @Environment(AppModel.self) private var model
    @State private var title = ""
    @State private var address = ""
    @State private var examAddress = ""

    private var draft: StudyLink { StudyLink(title: title.trimmingCharacters(in: .whitespaces), address: address) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s12) {
            Text("Links")
                .font(Type.t13.weight(.semibold))
                .foregroundStyle(Color.text)
                .accessibilityAddTraits(.isHeader)
            if model.studyLinks.isEmpty {
                Text("Sites you use beside Laer, such as digital exams, mail or your student portal.")
                    .font(Type.t12)
                    .foregroundStyle(Color.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: Space.s2) {
                ForEach(model.studyLinks) { link in
                    HStack(spacing: Space.s8) {
                        Menu {
                            ForEach(Symbol.linkChoices, id: \.self) { choice in
                                Button { setIcon(choice, for: link) } label: { Label(Symbol.linkChoiceName(choice), systemImage: choice) }
                            }
                        } label: {
                            Image(systemName: link.icon)
                                .font(.system(size: 13))
                                .frame(width: Size.control, height: Size.control)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Choose an icon")
                        .accessibilityLabel("Icon for \(link.title)")
                        VStack(alignment: .leading, spacing: 0) {
                            Text(link.title).font(Type.t13).foregroundStyle(Color.text).lineLimit(1)
                            Text(link.url?.host() ?? link.address).font(Type.t11).foregroundStyle(Color.textMuted).lineLimit(1)
                        }
                        Spacer(minLength: Space.s8)
                        IconButton(Symbol.moveUp, label: "Move \(link.title) up") { move(link, by: -1) }
                            .disabled(model.studyLinks.first == link)
                        IconButton(Symbol.close, label: "Remove \(link.title)") {
                            model.setStudyLinks(model.studyLinks.filter { $0 != link })
                        }
                    }
                }
            }
            HStack(spacing: Space.s6) {
                FieldBox(label: "Name", text: $title, onSubmit: add).frame(width: 110)
                FieldBox(label: "Address", text: $address, onSubmit: add)
                TextButton("Add", action: add).disabled(draft.title.isEmpty || draft.url == nil)
            }
            Rectangle().fill(Color.border).frame(height: 1)
            Text("Exam plan")
                .font(Type.t13.weight(.semibold))
                .foregroundStyle(Color.text)
            Text("The address of your programme's exam plan PDF. Laer saves it and finds your courses in it.")
                .font(Type.t12)
                .foregroundStyle(Color.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s6) {
                FieldBox(label: "PDF address", text: $examAddress, onSubmit: saveExam)
                TextButton("Save", action: saveExam)
                    .disabled(!canSaveExam || examAddress.trimmingCharacters(in: .whitespaces) == (model.examPlanAddress ?? ""))
            }
        }
        .padding(Space.s16)
        .frame(width: 420)
        .background(Color.raised)
        .onAppear { examAddress = model.examPlanAddress ?? "" }
    }

    private func add() {
        guard !draft.title.isEmpty, draft.url != nil else { return }
        model.setStudyLinks(model.studyLinks + [draft])
        title = ""
        address = ""
    }

    private func move(_ link: StudyLink, by offset: Int) {
        var links = model.studyLinks
        guard let index = links.firstIndex(of: link), links.indices.contains(index + offset) else { return }
        links.swapAt(index, index + offset)
        model.setStudyLinks(links)
    }

    private func setIcon(_ symbol: String, for link: StudyLink) {
        model.setStudyLinks(model.studyLinks.map { $0.id == link.id ? StudyLink(id: $0.id, title: $0.title, address: $0.address, symbol: symbol) : $0 })
    }

    /// An empty address removes the exam plan.
    private var canSaveExam: Bool { examAddress.isBlank || StudyLink(title: "", address: examAddress).url != nil }

    private func saveExam() {
        guard canSaveExam else { return }
        model.examPlanAddress = examAddress
    }
}

/// One lecture plan: course, when, topic, optional brief and readings to open.
private struct UpNextCard: View {
    let lecture: UpcomingLecture
    let topic: String?
    let note: LectureNote?
    var readingLimit: Int = 3
    let now: Date
    let openLecture: () -> Void
    let openReading: (PlanPreview.Element) -> Void
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
        VStack(alignment: .leading, spacing: Space.s8) {
            Button(action: openLecture) {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text(lecture.plan.name ?? "Untitled plan")
                        .font(Type.t13.weight(.semibold))
                        .foregroundStyle(Color.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: Space.s6) {
                        CourseDot(courseId: lecture.course.courseId)
                        Text(lecture.course.shortTitle).lineLimit(1)
                        if let topic {
                            Text("·")
                            Text(topic).lineLimit(1).layoutPriority(-1)
                        }
                        if let start = lecture.start, let when = StudyDates.lecture(lecture.plan, now: now) {
                            Text("·")
                            Text(when)
                                .monospacedDigit()
                                .lineLimit(1)
                                .help(start.formatted(date: .complete, time: .shortened))
                        }
                    }
                    .font(Type.t12)
                    .foregroundStyle(Color.textMuted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .onHover { isHovering = $0 }
            if let note { BriefSummary(note: note) }
            if !lecture.readings.isEmpty, readingLimit > 0 {
                VStack(spacing: Space.s2) {
                    ForEach(lecture.readings.prefix(readingLimit)) { element in
                        LectureReadingRow(element: element, courseId: lecture.course.courseId) { openReading(element) }
                    }
                }
                .padding(.horizontal, -Space.s8)
                .undividedRows()
            }
        }
        .padding(.horizontal, Space.s8)
        .padding(.vertical, Space.s6)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(shape.fill(isHovering ? Color.hover : Color.clear))
        .padding(.horizontal, -Space.s8)
    }
}

/// Rows in a Home section, apart with no lines between them; hover reaches 8pt into the gutter.
private struct HomeList<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(.horizontal, -Space.s8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A section's link to its full screen: quiet beside the header, never above the content.
private struct SectionLink: View {
    private let title: String
    private let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Type.t12)
                .lineLimit(1)
        }
        .buttonStyle(QuietButtonStyle(outset: Space.s4))
        .focusEffectDisabled()
    }
}

/// Test hook that receives each Home tile's frame in the window.
final class HomeTileFrameObserver: Equatable, Sendable {
    private let record: @MainActor @Sendable (HomeBlock, CGRect) -> Void

    init(_ record: @escaping @MainActor @Sendable (HomeBlock, CGRect) -> Void) {
        self.record = record
    }

    static func == (lhs: HomeTileFrameObserver, rhs: HomeTileFrameObserver) -> Bool { lhs === rhs }

    @MainActor func callAsFunction(_ block: HomeBlock, _ frame: CGRect) { record(block, frame) }
}

extension EnvironmentValues {
    /// True while Home's sections are being arranged.
    @Entry var homeEditing = false
    /// Called with each Home tile's frame in the window; set only by tests.
    @Entry var homeTileFrameProbe: HomeTileFrameObserver?
}
