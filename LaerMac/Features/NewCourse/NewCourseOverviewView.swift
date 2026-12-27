import SwiftUI

/// The semester index shares the course canvas. Closing it restores the existing tick rail. One button opens and
/// closes it from one place, under the course's name (owner, 22 Dec 2026: "the button should never change place
/// once clicked").
struct NewCourseOverview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.courseTabActive) private var courseTabActive

    @State private var dateMeasure = Memo<[String], CGFloat>()
    @State private var measure = NewCourseOverviewMeasure()
    /// The row the last automatic landing put at the top, and the room it needed below the list.
    @State private var landing: NewCourseOverviewLanding?
    @State private var endRoom: CGFloat = 0
    nonisolated private static let viewportSpace = "course.overview.viewport"
    let courseId: Int
    let layout: NewCoursePlansLayout
    /// Read here, not passed in, so the plan in view changing redraws the overview alone.
    let positions: NewCoursePlanPositions
    let hue: NewUITokens.CourseColors
    /// Nil where the pane has no room for the panel: the ticks stand alone, with no button.
    let isOpen: Binding<Bool>?
    @Binding var order: NewCourseOverviewOrder
    let availableHeight: CGFloat
    let select: (Int) -> Void

    static let panelWidth: CGFloat = 264
    /// Where the panel's text starts, on the course name's edge in the head.
    static let textGuide = NewCourseMetrics.edge(for: 0)
    /// The Date/Topic switch and the space under it. It starts right under the head, so the button beside it sits on
    /// the line of a topic pinned there while the panel is closed.
    static let toolbarHeight = Size.control + Space.s4
    private var showsPanel: Bool { isOpen?.wrappedValue ?? false }

    /// The scroll id of a plan's line in the panel. The panel sits inside the list's scroll reader, so its ids
    /// are kept apart from the list's markers and rows: a jump in the list never has two targets.
    static func lineID(forPlan id: Int) -> String { "overview-plan-\(id)" }
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var current: Int? {
        layout.markedPlanID(openFile: model.viewerItem?.id, inView: positions.current)
    }

    var body: some View {
        let _ = NewCourseRenders.note(.overview)
        ZStack(alignment: .topLeading) {
            if showsPanel {
                panel
                    .transition(.opacity)
            } else {
                // Its room starts 12 pt lower than the panel's, so it has as much room under the head as above
                // the window's foot and its middle is the content's.
                rail.padding(.top, Space.s12).padding(.leading, NewCourseMetrics.railInset)
            }
            if let isOpen { toggle(isOpen) }
        }
        // Esc closes the open panel wherever the keyboard focus is: a click on its plain buttons gives it none.
        // Plans stays alive behind the course's other tabs and a reader that fills the window, where Esc is not its to take.
        .background {
            if let isOpen, isOpen.wrappedValue, courseTabActive, !model.viewerIsFull {
                NewCourseOverviewEscape { isOpen.wrappedValue = false }
            }
        }
    }

    // MARK: Button

    private static let toggleWidth = Size.control
    /// Its icon starts on the text guide; the hover fill hangs left of it.
    private static let toggleLeading = textGuide - Space.s6

    private func toggle(_ isOpen: Binding<Bool>) -> some View {
        // Reserving a column changes every wrapping width. Reflow once, without interpolating widths.
        NewHomeButton(radius: Radius.small, action: { isOpen.wrappedValue.toggle() }) {
            Image(systemName: Symbol.overview)
                .font(.system(size: GlyphSize.control))
                .foregroundStyle(tokens.muted)
                .padding(.leading, Space.s6)
                .frame(width: Self.toggleWidth, height: Size.controlSmall, alignment: .leading)
        }
        .accessibilityLabel(isOpen.wrappedValue ? "Close overview" : "Plan overview")
        .help(isOpen.wrappedValue ? "Close overview" : "Plan overview")
        .accessibilityIdentifier("course.overview.toggle")
        .padding(.leading, Self.toggleLeading)
        // Centred on the panel's Date/Topic switch, which is 2 pt taller on each side.
        .padding(.top, Space.s2)
    }

    // MARK: Rail

    private var rail: some View {
        NewCourseRail(
            courseId: courseId, layout: layout, positions: positions, hue: hue, availableHeight: availableHeight,
            select: select
        )
    }

    // MARK: Panel

    private var rows: [NewCourseOverviewRow] { layout.overviewRows(order: order) }

    /// The person scrolls the list, or it glides to a place.
    private var listMoves: Bool {
        positions.isScrolling || (positions.scrollView as? NewCoursePlansScrollView)?.isGliding == true
    }

    /// Brings the marked row into view, once the list has come to rest: following every plan that passed, the panel flew
    /// up and down beside a scroll (owner, 27 Dec 2026). A panel that has just opened, where `old` is the mark itself,
    /// does not wait.
    private func follow(_ id: Int, from old: Int?, in lines: [NewCourseOverviewRow], using proxy: ScrollViewProxy) {
        // From the last mark the panel was brought to, not one that only passed.
        let from = measure.waiting.map(\.from) ?? old
        measure.stopWaiting()
        guard listMoves, old != id else { return reveal(id, from: from, in: lines, using: proxy) }
        measure.waiting = (from, Task {
            while listMoves {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
            }
            measure.waiting = nil
            reveal(id, from: from, in: lines, using: proxy)
        })
    }

    /// On opening or a jump across the panel, put a whole row at the top. Estimate only how
    /// many rows fit above the mark. SwiftUI anchors the actual row, including wrapped titles.
    private func reveal(_ id: Int, from old: Int? = nil, in lines: [NewCourseOverviewRow], using proxy: ScrollViewProxy) {
        let target = Self.lineID(forPlan: id)
        guard let index = lines.firstIndex(where: { $0.planID == id }) else {
            proxy.scrollTo(target, anchor: .center)
            return
        }
        let height = max(0, availableHeight - Self.toolbarHeight)
        if let old, let previous = lines.firstIndex(where: { $0.planID == old }),
           CGFloat(abs(index - previous)) * Size.listRowCompact < height {
            // Keep the person's own scroll position while the next mark is still visible. Asking for a row that is in
            // view moves nothing, but lays the whole panel out.
            if measure.shows(lines[index].id) { return }
            NewCourseRenders.note(.overviewScroll)
            proxy.scrollTo(target)
            return
        }
        let preceding = Int(height / (Size.listRowCompact + Space.s8)) / 2
        let top = lines[max(0, index - preceding)].id
        proxy.scrollTo("overview-" + top, anchor: .top)
        landing = NewCourseOverviewLanding(row: top)
    }

    /// Near the list's end the scroll stops before the chosen row reaches the top and cuts the row there. Give
    /// the list just enough room below (less than a row) for the next whole row to sit at the top instead.
    private func holdWholeRow(_ target: String, using proxy: ScrollViewProxy) async {
        // The lazy rows report where they sit once the scroll has drawn them.
        for _ in 0..<3 {
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled, let wanted = measure.frames[target]?.minY else { return }
            // Stopped short: the target sits below the top although the list's end is already in view.
            guard wanted > 0.5, measure.contentEnd <= measure.viewport + 0.5,
                  let next = measure.frames.filter({ $0.value.minY >= -0.5 }).min(by: { $0.value.minY < $1.value.minY })
            else { continue }
            endRoom = max(0, next.value.minY)
            await Task.yield()
            proxy.scrollTo("overview-" + next.key, anchor: .top)
            return
        }
    }

    /// Full while the row is whole; gone once the top edge hides more than half of it.
    nonisolated private static func opacity(minY: CGFloat, height: CGFloat) -> CGFloat {
        guard minY < -1, height > 0 else { return 1 }
        return max(0, 1 + minY / (height * 0.6))
    }

    private var panel: some View {
        let lines = rows
        let marked = current
        // Every dated row uses the same trailing edge, even when some dates also need a year.
        let dates = lines.compactMap(\.date)
        let dateWidth = dateMeasure.value(for: dates) {
            let font = NSFont.monospacedDigitSystemFont(ofSize: TypeScale.caption, weight: .regular)
            return dates.reduce(Space.s48) { width, date in
                max(width, ceil((date as NSString).size(withAttributes: [.font: font]).width))
            }
        }
        return VStack(spacing: 0) {
            HStack(spacing: Space.s6) {
                orderToggle
                Spacer(minLength: 0)
            }
            // After the button that opened the panel, which stays where it was.
            .padding(.leading, Self.toggleLeading + Self.toggleWidth + Space.s4)
            .padding(.trailing, Space.s12)
            .padding(.bottom, Space.s4)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(lines) { row in
                            overviewRow(row, dateWidth: dateWidth, current: marked, isFirst: row.id == lines.first?.id)
                                .background {
                                    Color.clear
                                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.viewportSpace)) } action: {
                                            measure.frames[row.id] = $0
                                        }
                                        .onDisappear { measure.frames[row.id] = nil }
                                }
                                // A row the top edge cuts fades as a whole, so no half line of text stands there.
                                .visualEffect { row, geometry in
                                    row.opacity(Self.opacity(
                                        minY: geometry.frame(in: .named(Self.viewportSpace)).minY, height: geometry.size.height))
                                }
                                .id("overview-" + row.id)
                        }
                    }
                    // Rows' text (group headings, undated titles, dates' column) starts on the text guide.
                    .padding(.horizontal, Self.textGuide - Space.rowInset)
                    .padding(.vertical, Space.s4)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.viewportSpace)).maxY } action: {
                        measure.contentEnd = $0
                    }
                    .padding(.bottom, endRoom)
                }
                .coordinateSpace(name: Self.viewportSpace)
                .frame(maxHeight: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measure.viewport = $0 }
                .task(id: landing) {
                    if let landing { await holdWholeRow(landing.row, using: proxy) }
                }
                .onChange(of: marked, initial: true) { old, new in
                    guard let new else { return }
                    NewCourseRenders.note(.currentMark)
                    follow(new, from: old, in: lines, using: proxy)
                }
                .onDisappear { measure.stopWaiting() }
                .onChange(of: order) {
                    measure.stopWaiting()
                    measure.frames = [:]
                    endRoom = 0
                    // Date and Topic share plan IDs. Wait for the new row positions before aiming.
                    DispatchQueue.main.async {
                        if let current { reveal(current, in: lines, using: proxy) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: availableHeight)
        .background(tokens.canvas)
        .overlay(alignment: .trailing) {
            Rectangle().fill(tokens.hairline)
                .frame(width: 0.5)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Plan overview")
        .accessibilityIdentifier("course.overview.panel")
    }

    private var orderToggle: some View {
        NewSegmentSwitch(tokens: tokens, selection: $order, items: NewCourseOverviewOrder.allCases.map {
            ($0, $0 == .date ? String(localized: "Date") : String(localized: "Topic"))
        })
        .accessibilityLabel("Order")
    }

    @ViewBuilder private func overviewRow(_ row: NewCourseOverviewRow, dateWidth: CGFloat, current: Int?, isFirst: Bool) -> some View {
        switch row.kind {
        case .heading(let isPast):
            Text(verbatim: row.title)
                .font(NewUITokens.font(.caption, .semibold))
                .foregroundStyle(isPast ? tokens.coursePastTopic : tokens.muted)
                .lineLimit(1)
                .padding(.horizontal, Space.rowInset)
                .padding(.bottom, Space.s4)
                .frame(maxWidth: .infinity, alignment: .bottomLeading)
                // A topic after another topic's lectures starts a new group: air above it, not a row's spacing.
                .frame(height: Size.listRowCompact + (isFirst ? 0 : Space.s8))
                .accessibilityAddTraits(.isHeader)
        case .plan(let isPast, let isDim):
            let isCurrent = row.planID == current
            NewHomeButton(radius: Radius.m, action: { if let id = row.planID { select(id) } }) {
                let title = Text(verbatim: row.title)
                    .font(NewUITokens.font(.control, isCurrent ? .medium : .regular))
                    .foregroundStyle(isCurrent ? tokens.text : isDim || isPast ? tokens.coursePastMuted : tokens.text)
                    .lineLimit(2)
                    .truncationMode(.tail)
                HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                    if let date = row.date {
                        Text(verbatim: date)
                            .font(NewUITokens.font(.caption))
                            .monospacedDigit()
                            .foregroundStyle(isCurrent ? tokens.text : isDim || isPast ? tokens.coursePastMuted : tokens.muted)
                            .lineLimit(1)
                            .fixedSize()
                            .frame(width: dateWidth, alignment: .trailing)
                    }
                    title
                        .padding(.vertical, Space.s4)
                        .layoutPriority(1)
                }
                .padding(.horizontal, Space.rowInset)
                .frame(maxWidth: .infinity, minHeight: Size.listRowCompact, alignment: .leading)
                .background {
                    if isCurrent { RoundedRectangle(cornerRadius: Radius.m, style: .continuous).fill(hue.tint) }
                }
            }
            .accessibilityIdentifier("course.overview.plan.\(row.planID ?? 0)")
            .help(row.title)
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
        case .now:
            Rectangle().fill(tokens.now).frame(height: 1)
                .padding(.horizontal, Space.rowInset)
                .frame(height: Space.s12)
                .accessibilityLabel("Now")
        case .separator:
            Rectangle().fill(tokens.hairline).frame(height: 0.5)
                .padding(.horizontal, Space.rowInset)
                .frame(height: Space.s12)
        }
    }
}

/// Where the index's drawn rows sit; written while drawing and read only by a landing, so it redraws nothing.
private final class NewCourseOverviewMeasure {
    var frames: [String: CGRect] = [:]
    var contentEnd: CGFloat = 0
    var viewport: CGFloat = 0
    /// The wait for the list to come to rest, and the mark the panel was last brought to.
    var waiting: (from: Int?, task: Task<Void, Never>)?

    func stopWaiting() {
        waiting?.task.cancel()
        waiting = nil
    }

    /// Whether the whole row is in view.
    func shows(_ row: String) -> Bool {
        frames[row].map { $0.minY >= 0 && $0.maxY <= viewport } ?? false
    }
}

/// One landing; its own identity, so landing on the same row again is settled again.
private struct NewCourseOverviewLanding: Equatable {
    let id = UUID()
    let row: String
}

/// Calls `action` when Esc is pressed in this view's window while no text is being edited (a text field's own
/// Esc, such as clearing the head's search, stays its own). It has no size and never takes a click.
private struct NewCourseOverviewEscape: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) { view.action = action }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }

    final class KeyView: NSView {
        var action: () -> Void = {}
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.windowNumber == window.windowNumber, event.keyCode == 53,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                      !self.isEditingText(in: window) else { return event }
                self.action()
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func isEditingText(in window: NSWindow) -> Bool {
            switch window.firstResponder {
            case let editor as NSText: editor.isEditable
            case let field as NSTextField: field.isEditable
            default: false
            }
        }
    }
}
