import SwiftUI

/// The semester index shares the course canvas. Closing it restores the existing tick rail.
struct NewCourseOverview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var dateMeasure = Memo<[String], CGFloat>()
    let courseId: Int
    let layout: NewCoursePlansLayout
    /// Read here, not passed in, so the plan in view changing redraws the overview alone.
    let positions: NewCoursePlanPositions
    let hue: NewUITokens.CourseColors
    @Binding var isOpen: Bool
    @Binding var order: NewCourseOverviewOrder
    let availableHeight: CGFloat
    let stacked: Bool
    let select: (Int) -> Void

    static let panelWidth: CGFloat = 264
    static let toolbarHeight = Size.controlSmall + Space.s16
    /// A stacked Topic row: the title on one line and the date and topic on the one under it.
    static let stackedTopicRowHeight = Size.listRowCompact + Space.s12

    /// The height of one index row beside the reader, where the index sits above the lectures.
    static func stackedRowHeight(order: NewCourseOverviewOrder) -> CGFloat {
        order == .topic ? stackedTopicRowHeight : Size.listRowCompact
    }
    private var stackedTopic: Bool { stacked && order == .topic }

    /// The scroll id of a plan's line in the panel. The panel sits inside the list's scroll reader, so its ids
    /// are kept apart from the list's markers and rows: a jump in the list never has two targets.
    static func lineID(forPlan id: Int) -> String { "overview-plan-\(id)" }
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var current: Int? {
        layout.markedPlanID(openFile: model.viewerItem?.id, courseId: courseId, inView: positions.current)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if isOpen {
                panel
                    .transition(.opacity)
            } else {
                // Its room starts 6 pt lower than the panel's, so it has as much room under the head as above
                // the window's foot and its middle is the content's.
                rail.padding(.top, 6)
            }
        }
        // Esc closes the open panel wherever the keyboard focus is: a click on its plain buttons gives it none.
        .background { if isOpen { NewCourseOverviewEscape { setOpen(false) } } }
    }

    // MARK: Rail

    private var rail: some View {
        NewCourseRail(
            courseId: courseId, layout: layout, positions: positions, hue: hue, availableHeight: availableHeight,
            open: { setOpen(true) }, select: select
        )
    }

    // MARK: Panel

    private var rows: [NewCourseOverviewRow] { layout.overviewRows(order: order, compact: stacked) }

    private var panel: some View {
        let lines = rows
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
                NewHomeButton(radius: Radius.popover, action: { setOpen(false) }) {
                    Image(systemName: Symbol.close)
                        .font(.system(size: GlyphSize.micro, weight: .semibold))
                        .foregroundStyle(tokens.muted)
                        .frame(width: Size.controlSmall, height: Size.controlSmall)
                }
                .accessibilityLabel("Close overview")
                .help("Close overview")
            }
            .padding(.horizontal, Space.s8)
            .padding(.top, Space.s8)
            .padding(.bottom, Space.s4)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(lines) { row in overviewRow(row, dateWidth: dateWidth, isFirst: row.id == lines.first?.id) }
                    }
                    .padding(.horizontal, Space.s6)
                    .padding(.vertical, Space.s4)
                }
                .frame(maxHeight: .infinity)
                .onChange(of: current, initial: true) { old, new in
                    guard let new else { return }
                    // Let the person browse the index. Only move it when the next mark would leave it.
                    NewCourseRenders.note(.currentMark)
                    proxy.scrollTo(Self.lineID(forPlan: new), anchor: stacked || old == nil ? .center : nil)
                }
                .onChange(of: order) {
                    if let current { proxy.scrollTo(Self.lineID(forPlan: current), anchor: .center) }
                }
                // Beside the reader, topic headings become inline labels and only three rows fit.
                // The selected plan may not change, but its position in the index does.
                .onChange(of: stacked) {
                    if let current { proxy.scrollTo(Self.lineID(forPlan: current), anchor: .center) }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: availableHeight)
        .background(tokens.canvas)
        .overlay(alignment: stacked ? .bottom : .trailing) {
            Rectangle().fill(tokens.hairline)
                .frame(width: stacked ? nil : 0.5, height: stacked ? 0.5 : nil)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Plan overview")
        .accessibilityIdentifier("course.overview.panel")
    }

    private var orderToggle: some View {
        HStack(spacing: Space.s2) {
            ForEach(NewCourseOverviewOrder.allCases) { choice in
                let selected = order == choice
                // The selected fill is the toggle's one pill, which slides to a clicked choice.
                NewHomeButton(selected: selected, selectionIsPill: true, radius: Radius.popover, action: {
                    SegmentSlide.change(reduceMotion: reduceMotion) { order = choice }
                }) {
                    Text(choice == .date ? "Date" : "Topic")
                        .font(NewUITokens.font(.caption, .medium))
                        .foregroundStyle(selected ? tokens.text : tokens.muted)
                        .padding(.horizontal, Space.s8)
                        .frame(height: Size.controlSmall)
                }
                .segmentPillAnchor(selected)
            }
        }
        .segmentPill(selection: order) { Capsule().fill(tokens.selection) }
        .padding(Space.s2)
        .background(Capsule().fill(tokens.tint))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Order")
    }

    @ViewBuilder private func overviewRow(_ row: NewCourseOverviewRow, dateWidth: CGFloat, isFirst: Bool = false) -> some View {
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
                Group {
                    let title = Text(verbatim: row.title)
                        .font(NewUITokens.font(.control, isCurrent ? .medium : .regular))
                        .foregroundStyle(isCurrent ? tokens.text : isDim || isPast ? tokens.coursePastMuted : tokens.text)
                        .lineLimit(stacked ? 1 : 2)
                        .truncationMode(.tail)
                    if stackedTopic {
                        // The title keeps its own line; the date and topic share the one under it. Every row is
                        // the same height, so choosing a lecture or scrolling never reflows the index.
                        VStack(alignment: .leading, spacing: 0) {
                            title
                            if row.date != nil || row.topic != nil {
                                HStack(spacing: Space.s4) {
                                    if let date = row.date {
                                        Text(verbatim: date)
                                            .monospacedDigit()
                                            .lineLimit(1)
                                            .fixedSize()
                                    }
                                    if row.date != nil, row.topic != nil { Text(verbatim: "·").accessibilityHidden(true) }
                                    if let topic = row.topic {
                                        Text(verbatim: topic).lineLimit(1).truncationMode(.tail)
                                    }
                                }
                                .font(NewUITokens.font(.caption))
                                .foregroundStyle(tokens.muted)
                            }
                        }
                        .padding(.horizontal, Space.rowInset)
                        .frame(maxWidth: .infinity, minHeight: Self.stackedTopicRowHeight, maxHeight: Self.stackedTopicRowHeight,
                               alignment: .leading)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                            if let date = row.date {
                                Text(verbatim: date)
                                    .font(NewUITokens.font(.caption))
                                    .monospacedDigit()
                                    .foregroundStyle(isCurrent ? tokens.text : tokens.muted)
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
                    }
                }
                .background {
                    if isCurrent { RoundedRectangle(cornerRadius: Radius.m, style: .continuous).fill(hue.tint) }
                }
            }
            .id(row.planID.map(Self.lineID(forPlan:)) ?? "overview-" + row.id)
            .accessibilityIdentifier("course.overview.plan.\(row.planID ?? 0)")
            .help([row.title, row.topic].compactMap { $0 }.joined(separator: " · "))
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

    private func setOpen(_ open: Bool) {
        // Reserving a column changes every wrapping width. Reflow once, without interpolating widths.
        isOpen = open
    }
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
