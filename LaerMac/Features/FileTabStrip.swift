import SwiftUI

#if DEBUG
/// Counted per model: tests in other suites draw tabs of their own in the same process.
@MainActor enum FileTabStripMetrics {
    private static var evaluations: [ObjectIdentifier: Int] = [:]
    static func tabEvaluations(in model: AppModel) -> Int { evaluations[ObjectIdentifier(model), default: 0] }
    static func note(_ model: AppModel) { evaluations[ObjectIdentifier(model), default: 0] += 1 }
    static func reset(_ model: AppModel) { evaluations[ObjectIdentifier(model)] = nil }
}
#endif

struct FileTabStrip: View {
    @Environment(AppModel.self) private var model
    @AppStorage(LaerScenePreferences.showsReaderControlsKey) private var showsReaderControls = true
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = HomeInterface.newIsDefault
    var inTitleBar = false

    var body: some View {
        if inTitleBar {
            TitleBarTabStrip(
                tabs: model.viewerTabs,
                selectedID: model.viewerItem?.id,
                canCloseLast: !showsReaderControls,
                usesNewUI: usesNewUI
            )
            .equatable()
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s4) {
                    FileTabRow(
                        tabs: model.viewerTabs,
                        selectedID: model.viewerItem?.id,
                        canCloseLast: false,
                        usesNewUI: usesNewUI,
                        narrowTabCap: nil
                    )
                    .equatable()
                    NewTabButton()
                }
            }
        }
    }
}

/// Single-pass title-bar tab strip: places the add button immediately after the last tab when all tabs fit,
/// and pins it at the trailing edge of a horizontal scroll view when tabs overflow, without double-evaluating
/// every `FileTab` via `ViewThatFits`.
private struct TitleBarTabStrip: View, Equatable {
    let tabs: [ViewerItem]
    let selectedID: String?
    let canCloseLast: Bool
    let usesNewUI: Bool
    @State private var narrowTabCap: CGFloat?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tabs == rhs.tabs
            && lhs.selectedID == rhs.selectedID
            && lhs.canCloseLast == rhs.canCloseLast
            && lhs.usesNewUI == rhs.usesNewUI
    }

    var body: some View {
        TitleBarTabStripLayout(spacing: Space.s4) {
            TitleBarScrollingTabs(row: FileTabRow(
                tabs: tabs, selectedID: selectedID, canCloseLast: canCloseLast,
                usesNewUI: usesNewUI, narrowTabCap: narrowTabCap
            ))
            .equatable()
            NewTabButton()
            // The room the tabs have, whatever they fill: a cap taken from their own width would keep itself in place.
            Color.clear
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    // A single tab caps its label at 150 pt (~206 pt total), so widths >= 220 pt never constrain a tab.
                    let cap: CGFloat? = width > 0 && width < 220 ? width : nil
                    if narrowTabCap != cap { narrowTabCap = cap }
                }
        }
        .frame(height: Size.control)
    }
}

/// A SwiftUI scrollTo in response to a width change is one layout late. Resize the native
/// viewport and reveal its selection together, leaving manual scrolling alone between resizes.
struct TitleBarScrollingTabs: NSViewRepresentable, Equatable {
    fileprivate let row: FileTabRow

    /// The strip's own surroundings, but for one thing: SwiftUI builds what VoiceOver reads once something asks for it,
    /// which each hosting view hears for itself.
    private struct Hosted: View {
        let row: FileTabRow
        let environment: EnvironmentValues
        @Environment(\.accessibilityEnabled) private var isAccessible

        var body: some View {
            row
                .fixedSize()
                .environment(\.accessibilityEnabled, isAccessible)
                .environment(\.self, environment)
        }
    }

    func makeNSView(context: Context) -> TabScrollView { TabScrollView() }

    func updateNSView(_ view: TabScrollView, context: Context) { view.show(row, in: context.environment) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TabScrollView, context: Context) -> CGSize? {
        let size = nsView.host.frame.size
        return CGSize(width: min(proposal.width ?? size.width, size.width), height: Size.control)
    }

    /// What the tabs' drawing depends on. SwiftUI prepares a view's `==` in the background, and until that is ready, in
    /// some launches never, it compares the bytes: a strip with the same tabs then counts as changed at every step of a
    /// divider drag. So the row is compared here before it is made anew.
    private struct Key: Equatable {
        var row: FileTabRow
        var model: ObjectIdentifier?
        var scheme: ColorScheme
        var contrast: ColorSchemeContrast
        var typeSize: DynamicTypeSize
        var weight: LegibilityWeight?
        var locale: Locale
        var direction: LayoutDirection
        var displayScale: CGFloat
        var reduceMotion: Bool
        var voiceOver: Bool
        var windowState: ControlActiveState
        var isEnabled: Bool
        var usesRedesignedFocus: Bool

        init(_ row: FileTabRow, _ environment: EnvironmentValues) {
            self.row = row
            model = environment[AppModel.self].map(ObjectIdentifier.init)
            scheme = environment.colorScheme
            contrast = environment.colorSchemeContrast
            typeSize = environment.dynamicTypeSize
            weight = environment.legibilityWeight
            locale = environment.locale
            direction = environment.layoutDirection
            displayScale = environment.displayScale
            reduceMotion = environment.accessibilityReduceMotion
            voiceOver = environment.accessibilityVoiceOverEnabled
            windowState = environment.controlActiveState
            isEnabled = environment.isEnabled
            usesRedesignedFocus = environment.usesRedesignedFocus
        }
    }

    /// The tabs are for clicking: a press that moves a little must not move the window.
    final class TabRowView: NSHostingView<AnyView> {
        override var mouseDownCanMoveWindow: Bool { false }
    }

    final class TabScrollView: NSScrollView {
        let host = TabRowView(rootView: AnyView(EmptyView()))
        private var key: Key?
        private let leadingFade = CAGradientLayer()
        var selection: CGRect? {
            didSet { revealSelection() }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            drawsBackground = false
            automaticallyAdjustsContentInsets = false
            host.safeAreaRegions = []
            contentView.wantsLayer = true
            leadingFade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
            documentView = host
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }

        /// In the title bar macOS starts moving the window before any view hears of the press, whatever
        /// `mouseDownCanMoveWindow` says (seen live, 27 Dec 2026). So the window stands still while the pointer is on the tabs.
        private var holdsWindow = false {
            didSet { if holdsWindow != oldValue { window?.isMovable = !holdsWindow } }
        }

        override func mouseEntered(with event: NSEvent) { holdsWindow = true }
        override func mouseExited(with event: NSEvent) { holdsWindow = false }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { holdsWindow = false }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidHide() {
            super.viewDidHide()
            holdsWindow = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        fileprivate func show(_ row: FileTabRow, in environment: EnvironmentValues) {
            let key = Key(row, environment)
            guard key != self.key else { return }
            self.key = key
            #if DEBUG
            rowsMade += 1
            #endif
            var document = row
            document.selectionChanged = { [weak self] frame in self?.selection = frame }
            host.rootView = AnyView(Hosted(row: document, environment: environment))
            host.setFrameSize(host.fittingSize)
            revealSelection()
        }

        #if DEBUG
        private(set) var rowsMade = 0

        /// As SwiftUI hands the strip on, whether or not anything in it changed.
        func show(_ tabs: [ViewerItem], selectedID: String?, in environment: EnvironmentValues) {
            show(FileTabRow(tabs: tabs, selectedID: selectedID, canCloseLast: false, usesNewUI: true, narrowTabCap: nil), in: environment)
        }
        #endif

        override func setFrameSize(_ newSize: NSSize) {
            let changed = newSize.width != frame.width
            super.setFrameSize(newSize)
            if changed { revealSelection() }
        }

        func revealSelection() {
            guard let selection, contentSize.width > 0 else { return }
            host.scrollToVisible(selection)
            updateFade()
        }

        override func reflectScrolledClipView(_ clipView: NSClipView) {
            super.reflectScrolledClipView(clipView)
            if clipView.documentView === host { updateFade() }
        }

        /// Soften only the cut side of the row. The fade retreats with the first tab
        /// and never covers a selected tab resting at the leading edge.
        private func updateFade() {
            let viewport = contentView.bounds
            let room = selection.map { $0.minX - viewport.minX } ?? viewport.width
            let width = min(Space.s32, viewport.minX, room < 0 ? viewport.width : room)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            guard width > 0, viewport.width > 0 else {
                contentView.layer?.mask = nil
                return
            }
            leadingFade.frame = viewport
            leadingFade.startPoint = .zero
            leadingFade.endPoint = CGPoint(x: width / viewport.width, y: 0)
            contentView.layer?.mask = leadingFade
        }
    }
}

private struct TitleBarTabStripLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count >= 3 else { return .zero }
        let addSize = subviews[1].sizeThatFits(.unspecified)
        let height = max(Size.control, addSize.height)
        if let proposedWidth = proposal.width, proposedWidth.isFinite {
            return CGSize(width: proposedWidth, height: height)
        }
        let measured = subviews[0].sizeThatFits(.unspecified).width
        return CGSize(width: measured > 0 ? measured + spacing + addSize.width : addSize.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count >= 3 else { return }
        let addSize = subviews[1].sizeThatFits(.unspecified)
        let maxScrollWidth = max(0, bounds.width - spacing - addSize.width)
        let scrollWidth = min(maxScrollWidth, subviews[0].sizeThatFits(.unspecified).width)
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: scrollWidth, height: bounds.height)
        )
        let addX = bounds.minX + (scrollWidth > 0 ? scrollWidth + spacing : 0)
        subviews[1].place(
            at: CGPoint(x: addX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(addSize)
        )
        subviews[2].place(
            at: CGPoint(x: bounds.minX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: maxScrollWidth, height: bounds.height)
        )
    }
}

private struct FileTabRow: View, Equatable {
    let tabs: [ViewerItem]
    let selectedID: String?
    let canCloseLast: Bool
    let usesNewUI: Bool
    let narrowTabCap: CGFloat?
    var selectionChanged: ((CGRect) -> Void)?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tabs == rhs.tabs
            && lhs.selectedID == rhs.selectedID
            && lhs.canCloseLast == rhs.canCloseLast
            && lhs.usesNewUI == rhs.usesNewUI
            && lhs.narrowTabCap == rhs.narrowTabCap
    }

    var body: some View {
        let compact = (narrowTabCap ?? .infinity) < 110
        let canClose = canCloseLast || tabs.count > 1
        HStack(spacing: Space.s4) {
            ForEach(tabs) { item in
                FileTab(
                    item: item,
                    isCurrent: item.id == selectedID,
                    canClose: canClose,
                    compact: compact,
                    usesNewUI: usesNewUI
                )
                .equatable()
                .frame(maxWidth: narrowTabCap)
                .background {
                    if item.id == selectedID, let selectionChanged {
                        Color.clear.onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named("fileTabRow"))
                        } action: { selectionChanged($0) }
                    }
                }
                .id(item.id)
            }
        }
        .coordinateSpace(name: "fileTabRow")
    }
}

private struct NewTabButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        IconButton(Symbol.newTab, label: "New tab", help: "Open a new tab to find another file") { model.openNewTab() }
            .accessibilityIdentifier("viewer.newTab")
    }
}

private struct FileTab: View, Equatable {
    @Environment(AppModel.self) private var model
    let item: ViewerItem
    let isCurrent: Bool
    let canClose: Bool
    let compact: Bool
    let usesNewUI: Bool
    @State private var isHovering = false
    @State private var showsInfo = false
    @State private var hoverTask: Task<Void, Never>?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item
            && lhs.isCurrent == rhs.isCurrent
            && lhs.canClose == rhs.canClose
            && lhs.compact == rhs.compact
            && lhs.usesNewUI == rhs.usesNewUI
    }

    /// The new interface names a file without its extension, as every file row does; the glyph says
    /// its kind and the hover info keeps the full name.
    private var label: String {
        guard usesNewUI, !item.isNewTab, item.websiteURL == nil else { return item.title }
        return NewMaterialFileRow.displayName(item.title)
    }

    var body: some View {
        #if DEBUG
        let _ = FileTabStripMetrics.note(model)
        #endif
        Button {
            hideInfo()
            model.viewerItem = item
        } label: {
            HStack(spacing: compact ? Space.s4 : Space.s6) {
                if !compact {
                    Image(systemName: item.isNewTab ? Symbol.newTab
                          : item.websiteURL != nil ? Symbol.open : Symbol.file(extension: (item.title as NSString).pathExtension))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.textMuted)
                }
                Text(label)
                    .font(Type.t12)
                    .foregroundStyle(isCurrent ? Color.text : Color.textMuted)
                    .lineLimit(1)
                    .truncationMode(compact ? .tail : .middle)
                    .frame(maxWidth: 150, alignment: .leading)
                if canClose {
                    Color.clear.frame(width: Size.icon, height: Size.icon)
                }
            }
            .padding(.leading, compact ? Space.s4 : Space.s8)
            .padding(.trailing, trailingPadding)
            .frame(height: Size.control)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle(isSelected: isCurrent))
        .focusEffectDisabled()
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .overlay(alignment: .trailing) {
            Button {
                model.closeTab(item)
            } label: {
                Image(systemName: Symbol.close)
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: canClose ? Size.controlSmall : 0, height: Size.controlSmall)
            }
            // A round 16 pt hover and press fill inside a 24 pt target, and the glyph turns from muted
            // to text on hover.
            .buttonStyle(QuietButtonStyle(fillInset: Self.closeTargetInset, cornerRadius: Size.icon / 2))
            .focusEffectDisabled()
            .padding(.trailing, trailingPadding - Self.closeTargetInset)
            .opacity(canClose && (isCurrent || isHovering) ? 1 : 0)
            .allowsHitTesting(canClose)
            .help("Close tab")
            .accessibilityLabel("Close \(item.title)")
        }
        .accessibilityElement(children: .contain)
        .onHover { inside in
            isHovering = inside
            hoverTask?.cancel()
            if inside, !item.isNewTab {
                hoverTask = Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    if !Task.isCancelled { showsInfo = true }
                }
            } else {
                showsInfo = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in hideInfo() }
        .modifier(FileTabInfoBubble(isPresented: $showsInfo, title: item.title, detail: item.typeAndSize))
    }

    private func hideInfo() {
        hoverTask?.cancel()
        showsInfo = false
    }

    /// How far the 24 pt close target reaches past the 16 pt glyph box on each side.
    private static let closeTargetInset = (Size.controlSmall - Size.icon) / 2

    private var trailingPadding: CGFloat {
        if compact { return Space.s2 }
        return canClose ? Space.s4 : Space.s8
    }
}

/// The file's full name, type and size, under its tab while the pointer rests there.
struct FileTabInfoBubble: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let detail: String

    func body(content: Content) -> some View {
        content.popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: Space.s4) {
                Text(title)
                    .font(Type.t13)
                    .foregroundStyle(Color.text)
                Text(detail)
                    .font(Type.t12)
                    .foregroundStyle(Color.textMuted)
            }
            .padding(Space.s12)
            .frame(maxWidth: 320, alignment: .leading)
            // A popover that closes itself on a click outside takes that click, so the tab under the pointer missed it.
            // The tab closes this one when the pointer leaves, the tab is clicked or Laer goes to the background.
            .interactiveDismissDisabled()
        }
    }
}
