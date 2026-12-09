import SwiftUI

/// The Plans overview. Collapsed it is a thin rail of tick marks, one per plan (`NewCourseRail`), the current one
/// longer and bright and the now mark red; hovering a tick grows it and previews the plan. Open it is a floating glass panel with one line per plan, the
/// current one on a fill and a Date / Topic toggle. It floats: nothing docks and nothing reflows.
struct NewCourseOverview: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let layout: NewCoursePlansLayout
    /// Read here, not passed in, so the plan in view changing redraws the overview alone.
    let positions: NewCoursePlanPositions
    let hue: NewUITokens.CourseColors
    @Binding var isOpen: Bool
    @Binding var order: NewCourseOverviewOrder
    let availableHeight: CGFloat
    let select: (Int) -> Void

    static let panelWidth: CGFloat = 264

    /// The scroll id of a plan's line in the panel. The panel sits inside the list's scroll reader, so its ids
    /// are kept apart from the list's markers and rows: a jump in the list never has two targets.
    static func lineID(forPlan id: Int) -> String { "overview-plan-\(id)" }
    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    private var current: Int? { positions.current }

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
            layout: layout, positions: positions, hue: hue, availableHeight: availableHeight,
            open: { setOpen(true) }, select: select
        )
    }

    // MARK: Panel

    private var rows: [NewCourseOverviewRow] { layout.overviewRows(order: order) }

    private func rowHeight(_ row: NewCourseOverviewRow) -> CGFloat {
        switch row.kind {
        case .heading: 32
        case .plan: 28
        case .now: 12
        case .separator: 13
        }
    }

    private var panel: some View {
        let listHeight = min(rows.reduce(0) { $0 + rowHeight($1) } + 8, availableHeight - 44)
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                orderToggle
                Spacer(minLength: 0)
                NewHomeButton(radius: 12, action: { setOpen(false) }) {
                    Image(systemName: Symbol.close)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.muted)
                        .frame(width: 24, height: 24)
                }
                .accessibilityLabel("Close overview")
                .help("Close overview")
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in overviewRow(row) }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                }
                .frame(height: max(listHeight, 0))
                .onAppear { if let current { proxy.scrollTo(Self.lineID(forPlan: current), anchor: .center) } }
                // The list knows the plan in view only once it has built the plans where it lands.
                .onChange(of: current) { old, new in
                    if old == nil, let new { proxy.scrollTo(Self.lineID(forPlan: new), anchor: .center) }
                }
            }
        }
        .frame(width: Self.panelWidth)
        // A light tint under the glass keeps the lines legible over the cards beneath.
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tokens.glassPanelTint))
        .courseGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(tokens.glassHairline, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 14, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Plan overview")
        .accessibilityIdentifier("course.overview.panel")
    }

    private var orderToggle: some View {
        HStack(spacing: 2) {
            ForEach(NewCourseOverviewOrder.allCases) { choice in
                let selected = order == choice
                // The selected fill is the toggle's one pill, which slides to a clicked choice.
                NewHomeButton(selected: selected, selectionIsPill: true, radius: 12, action: {
                    SegmentSlide.change(reduceMotion: reduceMotion) { order = choice }
                }) {
                    Text(choice == .date ? "Date" : "Topic")
                        .font(NewUITokens.font(.secondary, .medium))
                        .foregroundStyle(selected ? tokens.text : tokens.muted)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                }
                .segmentPillAnchor(selected)
            }
        }
        .segmentPill(selection: order) { Capsule().fill(tokens.selection) }
        .padding(2)
        .background(Capsule().fill(tokens.tint))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Order")
    }

    @ViewBuilder private func overviewRow(_ row: NewCourseOverviewRow) -> some View {
        switch row.kind {
        case .heading(let isPast):
            Text(verbatim: row.title)
                .font(NewUITokens.font(.secondary, .semibold))
                .foregroundStyle(isPast ? tokens.coursePastTopic : tokens.text)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity, alignment: .bottomLeading)
                .frame(height: 32)
                .accessibilityAddTraits(.isHeader)
        case .plan(let isPast, let isDim):
            let isCurrent = row.planID == current
            NewHomeButton(radius: Radius.m, action: { if let id = row.planID { select(id) } }) {
                Text(verbatim: row.title)
                    .font(NewUITokens.font(.menu))
                    .foregroundStyle(isCurrent ? tokens.text : isDim || isPast ? tokens.coursePastMuted : tokens.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .background {
                        if isCurrent { RoundedRectangle(cornerRadius: Radius.m, style: .continuous).fill(hue.tint) }
                    }
            }
            .id(row.planID.map(Self.lineID(forPlan:)) ?? "overview-" + row.id)
            .help(row.title)
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
        case .now:
            Rectangle().fill(tokens.now).frame(height: 1)
                .padding(.horizontal, 10)
                .frame(height: 12)
                .accessibilityLabel("Now")
        case .separator:
            Rectangle().fill(tokens.hairline).frame(height: 0.5)
                .padding(.horizontal, 10)
                .frame(height: 13)
        }
    }

    private func setOpen(_ open: Bool) {
        let animation = NewHomeInput.pointerAnimation(Motion.crossfade, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
        NewHomeInput.animate(animation) { isOpen = open }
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
