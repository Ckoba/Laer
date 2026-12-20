import AppKit
import CryptoKit
import LaerCore
import PDFKit
import Quartz
import SwiftUI

/// The screen beside the file panel. Both share the rounded container in the window.
struct ViewerSplit<Detail: View>: View {
    @Environment(AppModel.self) private var model
    var focusesDocument = false
    let sweep: ReaderSweepLayout
    @Binding var dragStartWidth: CGFloat?
    var onToggleFull: () -> Void
    @ViewBuilder var detail: () -> Detail
    /// The course's layout width when the reader last rested, held for the length of a slide.
    @State private var restingDetailWidth: CGFloat?
    /// The course's layout size outside focus mode, held while focus mode hides it so it never reflows: a list
    /// that lays out again at another size loses its scroll place (Plans came back blank).
    @State private var unfocusedDetail: CGSize?
    @Environment(\.readerFocusProgress) private var focus

    var body: some View {
        let hasFile = model.viewerItem != nil
        // Toggling the sidebar mid-slide must not reflow the course frame by frame.
        let detailLayoutWidth = sweep.isSliding ? restingDetailWidth ?? sweep.hiddenDetailLayoutWidth : sweep.hiddenDetailLayoutWidth
        let held = focus > 0 ? unfocusedDetail : nil
        GeometryReader { proxy in
            let total = proxy.size.width
            let readerWidth = hasFile ? min(total, sweep.readerWidth) : 0
            let visibleDetailWidth = max(0, total - readerWidth)
            let preservesDetailLayout = hasFile && (sweep.progress > 0 || sweep.closesDetail)
            let laidDetailWidth = preservesDetailLayout ? detailLayoutWidth : visibleDetailWidth
            // While the reader grows, the course keeps its split layout and slides out to the left
            // with the reader's edge, behind the sidebar, rather than being covered or reflowed.
            HStack(spacing: 0) {
                detail()
                    .transaction(value: hasFile) { transaction in
                        // Reflow the page together when the reader opens or closes.
                        transaction.animation = nil
                    }
                    .frame(width: held?.width ?? laidDetailWidth, height: held?.height, alignment: .topLeading)
                    .frame(width: visibleDetailWidth, height: proxy.size.height, alignment: .topTrailing)
                    .clipped()
                    .contentShape(Rectangle())
                    .allowsHitTesting(visibleDetailWidth >= 1)
                    // Hiding alone left a clipped column's controls in the tree (a second Sign in at its position).
                    .accessibilityElement(children: visibleDetailWidth < 1 ? .ignore : .contain)
                    .accessibilityHidden(visibleDetailWidth < 1)
                if hasFile {
                    VStack(spacing: 0) {
                        if SessionCue.place(full: model.viewerIsFull, focused: model.readerIsFocused || focus > 0,
                                            detailClosed: sweep.closesDetail) == .readerPanel,
                           let notice = model.sessionNotice {
                            SessionBanner(message: notice, usesNewUI: true)
                        }
                        FileViewerHost(focusesDocument: focusesDocument, onToggleFull: onToggleFull)
                    }
                        .frame(width: readerWidth)
                        .background(Color.stage)
                        .overlay(alignment: .leading) {
                            if !model.readerIsFocused {
                                ReaderResizeHandle(total: total, panel: readerWidth, dragStartWidth: $dragStartWidth)
                            }
                        }
                        .clipped()
                        .anchorPreference(key: ReaderTitleBarBounds.self, value: .bounds) { [.reader: $0] }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .onChange(of: CGSize(width: laidDetailWidth, height: proxy.size.height), initial: true) { _, size in
                if focus == 0 { unfocusedDetail = size }
            }
        }
        .onChange(of: sweep.hiddenDetailLayoutWidth, initial: true, holdDetailWidth)
        .onChange(of: sweep.isSliding, holdDetailWidth)
    }

    private func holdDetailWidth() {
        if !sweep.isSliding { restingDetailWidth = sweep.hiddenDetailLayoutWidth }
    }
}

/// Where the session notice's Sign in is offered, so a student always sees one and never two. The course pane
/// carries it unless something hides that pane: the reader filling the window (the sidebar takes over), or an
/// empty course column closed beside the reader (the reader's top edge takes over). Focus mode shows none.
enum SessionCue {
    case coursePane, readerPanel, sidebar

    static func place(full: Bool, focused: Bool, detailClosed: Bool) -> SessionCue? {
        if focused { return nil }
        // With the column already closed, expanding changes nothing beside the reader, so the cue stays put
        // rather than moving to the sidebar and shifting the page.
        if detailClosed { return .readerPanel }
        return full ? .sidebar : .coursePane
    }
}

/// Lays out the course at split size while the reader's leading edge pushes it out to the left.
/// The sidebar keeps its width throughout.
struct ReaderSweepLayout {
    /// Dragging within this distance of the far edge fills the available space.
    static let snapToFull: CGFloat = 200
    private static let minimumReaderWidth: CGFloat = 320

    let windowWidth: CGFloat
    private(set) var sidebarWidth: CGFloat
    let preferredReaderWidth: CGFloat?
    let progress: CGFloat
    /// The course column has nothing to show, so with no width chosen by dragging it closes and the reader takes
    /// the whole content area. The session cue then sits across the top of the reader (`SessionCue`).
    var detailIsEmpty = false
    /// The reader's usual share of the split, and so the course's usual width beside it.
    private static let usualReaderShare: CGFloat = 0.62

    var isSliding: Bool { progress > 0 && progress < 1 }
    private var splitWidth: CGFloat { max(0, windowWidth - sidebarWidth) }
    private var splitReaderWidth: CGFloat { Self.splitReaderWidth(in: splitWidth, preferred: preferredReaderWidth, detailIsEmpty: detailIsEmpty) }
    var detailWidth: CGFloat { splitWidth - splitReaderWidth }
    /// An empty course column, with no width dragged, is closed: the reader fills the split.
    var closesDetail: Bool { detailIsEmpty && preferredReaderWidth == nil }
    /// The width the course is laid out at while it is hidden, so closing it never reflows it.
    var hiddenDetailLayoutWidth: CGFloat { closesDetail ? splitWidth * (1 - Self.usualReaderShare) : detailWidth }
    var readerWidth: CGFloat {
        splitReaderWidth + (splitWidth - splitReaderWidth) * progress
    }

    /// The sidebar can animate independently of the reader.
    func matchingSidebar(_ width: CGFloat) -> Self {
        var layout = self
        layout.sidebarWidth = width
        return layout
    }

    private static func splitReaderWidth(in total: CGFloat, preferred: CGFloat?, detailIsEmpty: Bool) -> CGFloat {
        let minimum = min(minimumReaderWidth, total)
        let maximum = max(minimum, total - (detailIsEmpty ? 0 : snapToFull))
        // An empty column closes, so the reader fills the split; a dragged width still wins.
        let resting = detailIsEmpty ? total : total * usualReaderShare
        return min(max(preferred ?? resting, minimum), maximum)
    }
}

/// The divider on the reader's leading edge. It owns its hover state, so hovering it redraws only the handle.
struct ReaderResizeHandle: View {
    /// The drag strip's width; the Pages hover targets keep clear of it on the leading side.
    nonisolated static let width: CGFloat = 10

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let total: CGFloat
    let panel: CGFloat
    @Binding var dragStartWidth: CGFloat?
    @State private var isOverHandle = false

    var body: some View {
        // The line sits on the panel's own leading edge, so the strip and the page share it. No line when
        // the file fills the window; the drag still works over the same 10pt.
        Color.clear
            .frame(width: Self.width)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(total - panel < 1 ? Color.clear : (isOverHandle ? Color.borderStrong : Color.border))
                    .frame(width: 1)
            }
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color.textFaint)
                    .frame(width: 3, height: 36)
                    .padding(.leading, Space.s2)
                    .opacity(isOverHandle ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    NSCursor.resizeLeftRight.set()
                    isOverHandle = true
                case .ended:
                    NSCursor.arrow.set()
                    withMotion(Motion.fast, reduceMotion: reduceMotion) { isOverHandle = false }
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartWidth ?? panel
                        dragStartWidth = start
                        let width = start - value.translation.width
                        let isFull = total - width < ReaderSweepLayout.snapToFull
                        if !isFull { model.viewerWidth = width }
                        model.viewerIsFull = isFull
                    }
                    .onEnded { _ in dragStartWidth = nil }
            )
            .help("Drag the divider to resize the reader")
            .accessibilityLabel("Resize file panel")
    }
}

/// Samples the reader edge in window coordinates so the sidebar and course share its motion.
struct ReaderExpansion<Content: View>: View, Animatable {
    @Environment(\.readerExpansionSample) private var sample
    nonisolated var progress: CGFloat
    @ViewBuilder var content: (CGFloat) -> Content

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        content(min(max(sample ?? progress, 0), 1))
    }
}

extension EnvironmentValues {
    /// Lets an offscreen render hold a particular frame of the reader sweep.
    @Entry var readerExpansionSample: CGFloat?
}

/// Keeps typing out of the course page while the maximised reader hides it. Maximising moves focus from a text
/// field outside the reader (the Plans search, say) to the document; restoring returns it, if nothing else took it
/// meanwhile. The reader's own Find field keeps focus.
@MainActor
final class ReaderFocusHandoff {
    fileprivate weak var pane: NSView?
    private weak var returnTarget: NSResponder?
    private weak var handedTo: NSResponder?

    func maximise(document: NSView?) {
        guard let window = pane?.window, let editor = window.firstResponder as? NSTextView,
              let field = editor.delegate as? NSTextField, !(field is ReaderFindField.Field) else { return }
        returnTarget = field
        if let document, document.acceptsFirstResponder, window.makeFirstResponder(document) {
            handedTo = document
        } else if window.makeFirstResponder(nil) {
            handedTo = window
        }
    }

    func restore() {
        defer { returnTarget = nil; handedTo = nil }
        guard let window = pane?.window, let returnTarget, let handedTo, window.firstResponder === handedTo else { return }
        window.makeFirstResponder(returnTarget)
    }
}

/// An invisible view that gives a `ReaderFocusHandoff` the reader's window.
private struct ReaderPaneProbe: NSViewRepresentable {
    let handoff: ReaderFocusHandoff

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { handoff.pane = view }
}

private extension ReaderChrome {
    /// Shared by the Pages button and the drawer's pin, so both read one setting.
    static let pagesPinnedKey = "redesignedReaderPagesPinned"
}

/// The documents for open tabs, with reader actions and Find.
struct FileViewerHost: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = false
    @AppStorage(LaerScenePreferences.showsReaderControlsKey) private var showsReaderControls = true
    var focusesDocument = false
    let onToggleFull: () -> Void
    @State private var find: ReaderFind
    @State private var findTarget: ReaderFindTarget?
    @State private var findFocusRequest = 0
    @AppStorage(ReaderChrome.pagesPinnedKey) private var pagesPinned = false
    @State private var showsDrawer: Bool
    @State private var drawerSection: ReaderDrawerSection
    private let initialMarkup: Bool
    @State private var citationTask: Task<Void, Never>?
    @State private var citationFailed = false
    @State private var focusHandoff = ReaderFocusHandoff()
    @State private var isFullScreen = false

    init(focusesDocument: Bool = false, onToggleFull: @escaping () -> Void, find: ReaderFind = ReaderFind(),
         initialDrawer: ReaderDrawerSection? = nil, initialMarkup: Bool = false) {
        self.focusesDocument = focusesDocument
        self.onToggleFull = onToggleFull
        self.initialMarkup = initialMarkup
        _find = State(initialValue: find)
        _showsDrawer = State(initialValue: initialDrawer != nil)
        _drawerSection = State(initialValue: initialDrawer ?? .pages)
    }

    private var activeFindTarget: ReaderFindTarget? {
        guard findTarget?.fileID == model.viewerItem?.id else { return nil }
        return findTarget
    }

    private var activeMarkup: ReaderPDFMarkup? { activeFindTarget?.controller.markup }

    var body: some View {
        readerWithFind
            .findPane(.reader)
            .background { tabKeyAlternates }
            // For Close Tab, Show Previous or Next Tab and the numbered tabs, in this window only.
            .fileTabActions(
                isActive: model.viewerItem != nil,
                hasOthers: model.viewerTabs.count > 1,
                close: { if let item = model.viewerItem { model.closeTab(item) } },
                previous: { model.showTab(offset: -1) },
                next: { model.showTab(offset: 1) },
                show: { model.showTab(number: $0) }
            )
    }

    /// ⌃Tab and ⌃⇧Tab, the second pair of keys browsers use to move along the tabs. The Window menu's items hold ⇧⌘]
    /// and ⇧⌘[, so these two are buttons of their own, hidden, and wrap round as the menu's do.
    private var tabKeyAlternates: some View {
        Group {
            Button("Show Previous Tab") { model.showTab(offset: -1) }
                .shortcut(.previousTabAlternate)
            Button("Show Next Tab") { model.showTab(offset: 1) }
                .shortcut(.nextTabAlternate)
        }
        .disabled(model.viewerTabs.count < 2)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var readerWithFind: some View {
        readerLayout
            .background { ReaderPaneProbe(handoff: focusHandoff) }
            .onChange(of: model.viewerIsFull) { _, full in
                if full { focusHandoff.maximise(document: activeFindTarget?.view) } else { focusHandoff.restore() }
            }
            .modifier(ReaderFocusLayer(find: find, isFullScreen: $isFullScreen, handoff: focusHandoff,
                                       markup: activeMarkup, controller: activeFindTarget?.controller))
            .overlay(alignment: .topTrailing) { if !usesNewUI { findBar } }
            .onChange(of: model.viewerItem?.id) {
                find.close()
                cancelCitationOpen()
            }
            .onChange(of: model.viewerItem?.pagesRequest, initial: true) { _, request in
                if usesNewUI, request != nil {
                    drawerSection = .pages
                    showsDrawer = true
                }
            }
            .onChange(of: usesNewUI) {
                if !usesNewUI {
                    cancelCitationOpen()
                    model.closeCitedReading()
                }
            }
            .onChange(of: activeFindTarget, updateFindTarget)
            .onChange(of: activeMarkup?.isAvailable, initial: true) {
                if initialMarkup, activeMarkup?.isOpen == false { activeMarkup?.toggle() }
            }
            .onChange(of: showsReaderControls) {
                if !showsReaderControls { activeMarkup?.close() }
            }
            .onChange(of: find.highlighted) {
                activeFindTarget?.showMatches(find.highlighted, current: find.currentMatch)
            }
            .onChange(of: find.currentIndex) {
                activeFindTarget?.view.showCurrentFindMatch(find.currentMatch)
            }
            .onDisappear {
                activeFindTarget?.showMatches([], current: nil)
                find.close()
                cancelCitationOpen()
            }
            .readerFindActions(
                available: activeFindTarget != nil || find.isOpen, canStep: find.currentMatch != nil,
                open: openFind, step: { find.step($0) }
            )
            .onExitCommand(perform: findExitAction)
    }

    private var findExitAction: (() -> Void)? {
        guard find.isOpen else { return nil }
        return { closeFind() }
    }

    private func updateFindTarget(_ previous: ReaderFindTarget?, _ current: ReaderFindTarget?) {
        if previous?.view !== current?.view { previous?.showMatches([], current: nil) }
        if find.isOpen { find.search(find.query, in: current?.document) }
    }

    @ViewBuilder private var readerLayout: some View {
        if usesNewUI {
            readerDocuments
        } else {
            VStack(spacing: 0) {
                HStack(spacing: Space.s4) {
                    FileTabStrip()
                    readerActionItems
                }
                .padding(.horizontal, Space.s8)
                .frame(height: 44)
                readerDocuments
            }
        }
    }

    private var readerDocuments: some View {
        GeometryReader { proxy in
            let readingID = usesNewUI ? model.pairedReadingID : nil
            let layout = ReaderPairLayout(size: proxy.size, paired: readingID != nil)
            ZStack {
                // Inactive tabs stay alive so they keep their page and zoom.
                ForEach(model.viewerTabs) { item in
                    let current = item.id == model.viewerItem?.id
                    let reading = item.id == readingID
                    let pane = reading ? layout.reading ?? layout.slides : current ? layout.slides : CGRect(origin: .zero, size: proxy.size)
                    document(item, current: current, reading: reading)
                        .frame(width: pane.width, height: pane.height)
                        .position(x: pane.midX, y: pane.midY)
                        .opacity(current || reading ? 1 : 0)
                        .allowsHitTesting(current || reading)
                        .accessibilityHidden(!current && !reading)
                }
                if let divider = layout.divider {
                    Rectangle().fill(Color.border)
                        .frame(width: divider.width, height: divider.height)
                        .position(x: divider.midX, y: divider.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func document(_ item: ViewerItem, current: Bool, reading: Bool) -> some View {
        let focused = model.readerIsFocused
        let showsActions = usesNewUI && showsReaderControls && current && !focused
        let topInset = focused ? ReaderFocusChrome.topInset(isFullScreen: isFullScreen)
            : showsActions || reading ? ReaderChrome.chromeHeight : 0
        return FileContent(item: item, isCurrent: current, usesNewUI: usesNewUI,
                           showsDrawer: current && showsDrawer, drawerSection: $drawerSection,
                           topInset: topInset,
                           matchingPages: usesNewUI && current ? find.matchingPages : [],
                           focusRequest: focusesDocument && current && !find.isOpen ? model.readerFocusRequest : nil,
                           openCitation: { openCitation($0, from: item) },
                           setFindTarget: { target, previousView in
                               if let target, item.id == model.viewerItem?.id {
                                   findTarget = target
                               } else if let previousView, findTarget?.view === previousView {
                                   findTarget = nil
                               }
                           })
            .overlay(alignment: .topTrailing) {
                if showsActions { readerActions.padding(.trailing, ReaderChrome.trailingInset).frame(height: ReaderChrome.chromeHeight) }
                if reading && !focused {
                    ReaderActionButton(Symbol.close, label: "Close paired reading", help: "Close paired reading") {
                        let animation = NewHomeInput.pointerAnimation(
                            .spring(duration: 0.28, bounce: 0), pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
                        )
                        NewHomeInput.animate(animation) { model.closeCitedReading() }
                    }
                    .frame(width: ReaderChrome.actionHeight, height: ReaderChrome.actionHeight)
                    .readerGlass()
                    .padding(.trailing, ReaderChrome.trailingInset)
                    .frame(height: ReaderChrome.chromeHeight)
                }
            }
            .overlay(alignment: .topLeading) {
                // The reading pane has no tab of its own, so its row names the file, clear of the close button.
                if usesNewUI && reading && !focused {
                    Text(NewMaterialFileRow.displayName(item.title))
                        .font(Type.t12.weight(.medium))
                        .foregroundStyle(Color.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.leading, ReaderChrome.trailingInset)
                        .padding(.trailing, ReaderChrome.trailingInset * 2 + ReaderChrome.actionHeight)
                        .frame(height: ReaderChrome.chromeHeight)
                        .help(item.title)
                        .accessibilityIdentifier("viewer.pairedReading.title")
                }
            }
            .overlay(alignment: .topTrailing) {
                if usesNewUI, current, focused || !showsReaderControls {
                    ReaderCornerRevealButton(focused: focused, controlsShown: showsReaderControls) {
                        if focused { model.setReaderFocused(false) } else { showsReaderControls = true }
                    }
                }
            }
            .overlay(alignment: .topTrailing) { if usesNewUI, current { findBar } }
            .overlay(alignment: .bottom) {
                if showsActions, let controller = activeFindTarget?.controller, controller.markup.isOpen {
                    ReaderMarkupToolbar(controller: controller, title: item.title)
                        .padding(.bottom, Space.s12)
                        .transition(.offset(y: Space.s8).combined(with: .opacity).combined(with: .scale(0.96)))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if current { citationStatus }
            }
    }

    @ViewBuilder private var citationStatus: some View {
        if citationTask != nil {
            ReaderLoadingStatus(label: "Opening cited reading…")
                .padding(Space.s12)
                .transition(.offset(y: Space.s6).combined(with: .opacity))
        } else if citationFailed {
            HStack(spacing: Space.s4) {
                Text("Couldn’t open the cited page.")
                    .font(Type.t12)
                    .foregroundStyle(Color.text)
                ReaderActionButton(Symbol.close, label: "Dismiss", help: "Dismiss") { citationFailed = false }
            }
            .padding(.horizontal, Space.s8)
            .readerGlass()
            .padding(Space.s12)
            .transition(.offset(y: Space.s6).combined(with: .opacity))
        }
    }

    private func openCitation(_ citation: ReaderCitation, from source: ViewerItem) {
        guard model.viewerItem == source else { return }
        cancelCitationOpen()
        let pointer = NewHomeInput.isPointer
        let statusAnimation = NewHomeInput.pointerAnimation(Motion.base, pointer: pointer, reduceMotion: reduceMotion)
        let layoutAnimation = NewHomeInput.pointerAnimation(
            .spring(duration: 0.28, bounce: 0), pointer: pointer, reduceMotion: reduceMotion
        )
        NewHomeInput.animate(statusAnimation) {
            activeMarkup?.close()
            citationTask = Task {
                let opened = await model.openCitedReading(citation, from: source) { change in
                    NewHomeInput.animate(layoutAnimation, change)
                }
                guard !Task.isCancelled else { return }
                NewHomeInput.animate(statusAnimation) {
                    citationFailed = !opened
                    citationTask = nil
                }
            }
        }
    }

    private func cancelCitationOpen() {
        citationTask?.cancel()
        citationTask = nil
        citationFailed = false
    }

    @ViewBuilder private var findBar: some View {
        if find.isOpen {
            ReaderFindBar(query: find.query, countText: find.countText, canStep: find.currentMatch != nil,
                          focusRequest: findFocusRequest, search: { find.search($0, in: activeFindTarget?.document) },
                          step: { find.step($0) }, close: closeFind)
                .padding(.horizontal, usesNewUI ? ReaderChrome.trailingInset : Space.s8)
                .padding(.top, model.readerIsFocused ? ReaderFocusChrome.topInset(isFullScreen: isFullScreen) + Space.s4
                         : usesNewUI && !showsReaderControls ? Space.s4 : ReaderChrome.findTop)
        }
    }

    private var readerActions: some View {
        HStack(spacing: Space.s4) { readerActionItems }
            .padding(.horizontal, Space.s4)
            .frame(height: ReaderChrome.actionHeight)
            .readerGlass()
    }

    @ViewBuilder private var readerActionItems: some View {
        if usesNewUI, let markup = activeMarkup, markup.isAvailable {
            readerAction(Symbol.markup, label: "Annotate PDF", help: "Show or hide annotation tools", selected: markup.isOpen) {
                let animation = NewHomeInput.pointerAnimation(
                    .spring(duration: 0.24, bounce: 0.1), pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
                )
                NewHomeInput.animate(animation) { markup.toggle() }
            }
            .accessibilityIdentifier("viewer.markup")
        }
        if usesNewUI, let item = model.viewerItem, let controller = activeFindTarget?.controller {
            let courseId = item.courseId ?? model.recentFiles.first { $0.id == item.id }?.resource.courseId
            let course = model.courses.first { $0.courseId == courseId }?.title
            ReaderCopyButton(controller: controller, title: item.title, course: course)
                .id(item.id)
        }
        if usesNewUI, activeFindTarget != nil {
            readerAction("sidebar.right", label: "Pages and Outline", help: "Show or hide Pages and Outline",
                         selected: showsDrawer || pagesPinned) {
                if pagesPinned {
                    pagesPinned = false
                    showsDrawer = false
                } else {
                    showsDrawer.toggle()
                }
            }
            .accessibilityIdentifier("viewer.pages")
        }
        if activeFindTarget != nil || find.isOpen {
            readerAction(Symbol.search, label: "Find in document", help: model.shortcuts.hint("Find in document", .find), selected: find.isOpen) {
                if find.isOpen { closeFind() } else { openFind() }
            }
            .accessibilityIdentifier("viewer.find")
        }
        readerAction(
            model.viewerIsFull ? Symbol.readerContract : Symbol.readerExpand,
            label: model.viewerIsFull ? "Restore split view" : "Expand reader",
            help: model.viewerIsFull ? "Restore side-by-side view" : "Expand reader. You can also drag the divider left.",
            action: onToggleFull
        )
        .accessibilityIdentifier("viewer.toggleFull")
        if usesNewUI {
            readerAction(Symbol.readerFocus, label: "Enter Focus Mode", help: model.shortcuts.hint("Enter Focus Mode", .focusMode)) {
                model.focusReaderFromControl()
            }
            .disabled(!model.canFocusReader)
            .accessibilityIdentifier("viewer.focusMode")
        }
        if let item = model.viewerItem, item.fileURL != nil {
            FileMenu(item: item, onToggleFull: onToggleFull, usesNewUI: usesNewUI, controller: activeFindTarget?.controller)
        } else if usesNewUI {
            readerAction(Symbol.hide, label: "Hide Reader Controls", help: "Hide Reader Controls") {
                showsReaderControls = false
            }
        }
        readerAction(Symbol.close, label: "Close file", help: "Close reader") { model.closeViewer() }
    }

    @ViewBuilder private func readerAction(
        _ symbol: String, label: String, help: String, selected: Bool = false, action: @escaping () -> Void
    ) -> some View {
        if usesNewUI {
            ReaderActionButton(symbol, label: LocalizedStringKey(label), help: LocalizedStringKey(help),
                               selected: selected, action: action)
        } else {
            IconButton(symbol, label: label, help: help, action: action)
        }
    }

    private func openFind() {
        guard activeFindTarget != nil || find.isOpen else { return }
        find.open(in: activeFindTarget?.document)
        findFocusRequest += 1
    }

    private func closeFind() {
        find.close()
        guard let target = activeFindTarget else { return }
        target.showMatches([], current: nil)
        target.view.window?.makeFirstResponder(target.view)
    }
}

private struct ReaderCopyButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var controller: PDFController
    let title: String
    let course: String?
    @State private var confirmation: UUID?
    @State private var pointerCopy = false

    private var copiesQuote: Bool {
        controller.hasSelection && controller.view.document?.allowsCopying == true
    }

    var body: some View {
        let slides = OfficeConversions.isSlides(extension: (title as NSString).pathExtension)
        if copiesQuote || slides {
            let label: LocalizedStringKey = copiesQuote ? "Copy quote" : "Copy slide"
            let confirmed = confirmation != nil
            ReaderActionButton(
                confirmed ? Symbol.checkmark : Symbol.copy, label: label, help: label,
                tint: confirmed ? Color.success : nil, animatesSymbolReplace: pointerCopy && !reduceMotion
            ) {
                let pointer = NewHomeInput.isPointer
                let copied = copiesQuote
                    ? controller.copyQuote(title: title, course: course, to: .general)
                    : controller.copySlide(to: .general)
                if copied {
                    pointerCopy = pointer
                    let animation = NewHomeInput.pointerAnimation(Motion.fast, pointer: pointer, reduceMotion: reduceMotion)
                    NewHomeInput.animate(animation) { confirmation = UUID() }
                }
            }
            .task(id: confirmation) {
                guard confirmation != nil else { return }
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled {
                    let animation = NewHomeInput.pointerAnimation(.default, pointer: pointerCopy, reduceMotion: reduceMotion)
                    NewHomeInput.animate(animation) { confirmation = nil }
                }
            }
            .onChange(of: copiesQuote) { confirmation = nil }
            .accessibilityValue(confirmed ? "Copied" : "")
            .accessibilityIdentifier(copiesQuote ? "viewer.copyQuote" : "viewer.copySlide")
        }
    }
}

/// What the reader needs from an Office conversion to show its pages as they arrive.
@MainActor
protocol OfficePreviewSource: AnyObject {
    var coverPDF: Data? { get }
    var capturedPages: [Data] { get }
    var isFinished: Bool { get }
}

extension OfficePDFConverter: OfficePreviewSource {}

private struct ReaderFindTarget: Equatable {
    let fileID: String
    let controller: PDFController
    var view: LaerPDFView { controller.view }
    let document: PDFDocument
    let revision: Int

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.view === rhs.view && lhs.fileID == rhs.fileID && lhs.revision == rhs.revision
    }

    @MainActor
    func showMatches(_ matches: [PDFSelection], current: PDFSelection?) {
        view.showFindMatches(matches)
        view.showCurrentFindMatch(current)
    }
}

struct FileTabStrip: View {
    @Environment(AppModel.self) private var model
    @AppStorage(LaerScenePreferences.showsReaderControlsKey) private var showsReaderControls = true
    var inTitleBar = false

    var body: some View {
        if inTitleBar {
            ViewThatFits(in: .horizontal) {
                tabsWithAddButton.fixedSize(horizontal: true, vertical: false)
                HStack(spacing: Space.s4) {
                    // Keep the add button visible when the tabs need to scroll.
                    scrollingTitleBarTabs
                    addButton
                }
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) { tabsWithAddButton }
        }
    }

    private var tabsWithAddButton: some View {
        HStack(spacing: Space.s4) {
            tabs()
            addButton
        }
    }

    private var scrollingTitleBarTabs: some View {
        GeometryReader { geometry in
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s4) { tabs(maxWidth: geometry.size.width) }
                }
                .onChange(of: model.viewerItem?.id, initial: true) { _, selected in
                    if let selected { reader.scrollTo(selected) }
                }
                .onChange(of: geometry.size.width) {
                    if let selected = model.viewerItem?.id { reader.scrollTo(selected) }
                }
            }
        }
        .frame(height: Size.control)
    }

    private func tabs(maxWidth: CGFloat? = nil) -> some View {
        ForEach(model.viewerTabs) { item in
            FileTab(item: item, compact: (maxWidth ?? .infinity) < 110, canCloseLast: inTitleBar && !showsReaderControls)
                .frame(maxWidth: maxWidth)
                .id(item.id)
        }
    }

    private var addButton: some View {
        IconButton(Symbol.newTab, label: "New tab", help: "Open a new tab to find another file") { model.openNewTab() }
            .accessibilityIdentifier("viewer.newTab")
    }
}

private struct FileTab: View {
    @Environment(AppModel.self) private var model
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = false
    let item: ViewerItem
    let compact: Bool
    let canCloseLast: Bool
    @State private var isHovering = false
    @State private var showsInfo = false
    @State private var hoverTask: Task<Void, Never>?

    private var isCurrent: Bool { item.id == model.viewerItem?.id }
    private var canClose: Bool { canCloseLast || model.viewerTabs.count > 1 }
    /// The new interface names a file without its extension, as every file row does; the glyph says
    /// its kind and the hover info keeps the full name.
    private var label: String {
        guard usesNewUI, !item.isNewTab, item.websiteURL == nil else { return item.title }
        return NewMaterialFileRow.displayName(item.title)
    }

    var body: some View {
        Button { model.viewerItem = item } label: {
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
        .popover(isPresented: $showsInfo, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: Space.s4) {
                Text(item.title)
                    .font(Type.t13)
                    .foregroundStyle(Color.text)
                Text(item.typeAndSize)
                    .font(Type.t12)
                    .foregroundStyle(Color.textMuted)
            }
            .padding(Space.s12)
            .frame(maxWidth: 320, alignment: .leading)
        }
    }

    /// How far the 24 pt close target reaches past the 16 pt glyph box on each side.
    private static let closeTargetInset = (Size.controlSmall - Size.icon) / 2

    private var trailingPadding: CGFloat {
        if compact { return Space.s2 }
        return canClose ? Space.s4 : Space.s8
    }
}

extension ReaderPageAppearance {
    var symbol: String {
        switch self {
        case .matchAppearance: Symbol.appearanceMatch
        case .dark: Symbol.appearanceDark
        case .light: Symbol.appearanceLight
        }
    }
}

/// When the small corner button stands in for the hidden reader controls: only while the controls are
/// hidden (View ▸ Show Reader Controls off) or focus mode is on, and only while the pointer is in the corner.
enum ReaderCornerReveal {
    static let width: CGFloat = 240

    static func isVisible(controlsShown: Bool, focused: Bool, hovering: Bool) -> Bool {
        (focused || !controlsShown) && hovering
    }
}

/// The glass icon in the reader's top-right corner that brings the controls back. The corner's region
/// takes the pointer; the rest of the page keeps its clicks.
private struct ReaderCornerRevealButton: View {
    let focused: Bool
    let controlsShown: Bool
    let reveal: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let visible = ReaderCornerReveal.isVisible(controlsShown: controlsShown, focused: focused, hovering: hovering)
        let label: LocalizedStringKey = focused ? "Exit Focus Mode and show reader controls" : "Show Reader Controls"
        ZStack(alignment: .trailing) {
            Color.clear
            if visible {
                ReaderActionButton(Symbol.unhide, label: label, help: label, action: reveal)
                    .frame(width: ReaderChrome.actionHeight, height: ReaderChrome.actionHeight)
                    .readerGlass()
                    .padding(.trailing, ReaderChrome.trailingInset)
                    .transition(.opacity)
                    .accessibilityIdentifier("viewer.cornerReveal")
            }
        }
        .frame(width: ReaderCornerReveal.width, height: ReaderChrome.chromeHeight)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : Motion.fast, value: visible)
    }
}

/// Everything except Close lives here.
struct FileMenu: View {
    @Environment(AppModel.self) private var model
    @AppStorage(LaerScenePreferences.showsReaderControlsKey) private var showsReaderControls = true
    let item: ViewerItem
    let onToggleFull: () -> Void
    let usesNewUI: Bool
    let controller: PDFController?
    @Environment(\.openURL) private var openURL
    @AppStorage(ReaderPageAppearance.key) private var pageAppearance = ReaderPageAppearance.matchAppearance
    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    private var source: URL { model.shownURL(for: item) ?? URL(fileURLWithPath: "/") }
    private var converted: URL? { model.office.pdf(for: item.id, source: item.fileURL) }
    private var showsOriginal: Bool { model.office.showsOriginal(item.id) }

    private var targetSize: CGFloat { usesNewUI ? ReaderChrome.actionTarget : Size.controlSmall }
    private var idleColor: Color { usesNewUI ? .readerChromeSecondary : .textMuted }

    var body: some View {
        Menu {
            if usesNewUI { redesignedItems } else { classicItems }
        } label: {
            Image(systemName: Symbol.actions)
                .symbolRenderingMode(.hierarchical)
                .font(usesNewUI ? Type.t13 : .system(size: 13))
                .foregroundStyle(isHovering || (usesNewUI && isFocused) ? Color.text : idleColor)
                .frame(width: targetSize, height: targetSize)
                .background {
                    if usesNewUI {
                        Capsule().fill(isHovering || isFocused ? Color.hover : Color.clear)
                    } else {
                        RoundedRectangle(cornerRadius: Radius.m, style: .continuous).fill(isHovering ? Color.hover : Color.clear)
                    }
                }
                .contentShape(Rectangle())
        }
        // A plain button menu keeps the label's own colour, so the dots match the icon buttons beside them.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .foregroundStyle(Color.textMuted)
        .menuIndicator(.hidden)
        .fixedSize()
        .focusEffectDisabled()
        .focused($isFocused)
        .overlay {
            if isFocused && !usesNewUI {
                RoundedRectangle(cornerRadius: Radius.m + 2, style: .continuous)
                    .strokeBorder(Color.accent, lineWidth: 2)
                    .padding(-4)
                    .allowsHitTesting(false)
            }
        }
        .highlightOnHover { isHovering = $0 }
        .accessibilityLabel("File actions")
        .help("File actions")
    }

    @ViewBuilder private var classicItems: some View {
        Button(model.viewerIsFull ? "Exit full size" : "Full size", action: onToggleFull)
        if item.supportsPDFConversion, converted != nil {
            Button(showsOriginal ? "View as PDF" : (item.isWord ? "View as Word" : "View as PowerPoint")) {
                model.office.setShowsOriginal(!showsOriginal, for: item.id)
            }
        }
        Divider()
        Button("Copy file", action: copyFile)
        Button("Show in Finder") {
            guard let named = ViewerFiles.namedCopy(of: source, title: item.title) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([named])
        }
        // Only known document and media formats open directly; anything else is shown in Finder.
        if let original = item.fileURL, DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: original.pathExtension) {
            Button("Open in default app") { openInDefaultApp(original) }
        }
        Button("Export…") { export() }
    }

    private var originalModeTitle: String {
        if showsOriginal { return String(localized: "View as PDF") }
        if item.isWord { return String(localized: "View as Word") }
        if item.fileURL?.pathExtension.lowercased() == "key" { return String(localized: "View as Keynote") }
        return String(localized: "View as PowerPoint")
    }

    private var resource: Resource? { model.recentFiles.first { $0.id == item.id }?.resource }
    private var websiteURL: URL? { model.absoluteURL(resource?.url) ?? model.absoluteURL(resource?.contentUrl) }

    private var cleanTitle: String { (item.title as NSString).deletingPathExtension.nonEmpty ?? item.title }

    @ViewBuilder private var redesignedItems: some View {
        Text(item.typeAndSize)
        Divider()
        if item.supportsPDFConversion, converted != nil {
            Button {
                model.office.setShowsOriginal(!showsOriginal, for: item.id)
            } label: {
                Label(originalModeTitle, systemImage: Symbol.swap)
            }
            Divider()
        }
        if let controller, controller.allowsRotation {
            Button {
                if let page = controller.view.currentPage { controller.rotate(pages: [page], by: 90) }
            } label: { Label("Rotate", systemImage: Symbol.rotate) }
            Button { controller.rotate(pages: nil, by: 90) } label: { Label("Rotate All", systemImage: Symbol.rotate) }
            Button(action: controller.resetRotation) { Label("Reset Rotation", systemImage: Symbol.resetRotation) }
                .disabled(!controller.hasRotation)
            Divider()
        }
        if let original = item.fileURL, DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: original.pathExtension) {
            Button { openInDefaultApp(original) } label: {
                Label(NewHomeLectureFileOpen.menuTitle(pathExtension: original.pathExtension, localFile: original),
                      systemImage: Symbol.open)
            }
        }
        Button { copyText(cleanTitle) } label: { Label("Copy Title", systemImage: Symbol.copy) }
        Divider()
        if let original = item.fileURL {
            Button { NSWorkspace.shared.activateFileViewerSelecting([original]) } label: {
                Label("Show in Finder", systemImage: Symbol.showInFinder)
            }
        }
        Button { export() } label: { Label("Export…", systemImage: Symbol.export) }
        Button(action: copyFile) { Label("Copy File", systemImage: Symbol.copy) }
        if controller != nil {
            Divider()
            // The View menu's setting; the checkmark shows the current choice.
            Picker("PDF Page Appearance", selection: $pageAppearance) {
                ForEach(ReaderPageAppearance.allCases, id: \.self) { choice in
                    Label(choice.title, systemImage: choice.symbol).tag(choice)
                }
            }
            .pickerStyle(.inline)
        }
        if let websiteURL {
            Divider()
            Button { openURL(websiteURL) } label: { Label("Open on the website", systemImage: Symbol.open) }
        }
        Divider()
        Button { showsReaderControls = false } label: { Label("Hide Reader Controls", systemImage: Symbol.hide) }
    }

    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func copyFile() {
        guard let named = ViewerFiles.namedCopy(of: source, title: item.title) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([named as NSURL])
    }

    private func openInDefaultApp(_ original: URL) {
        guard let named = ViewerFiles.namedCopy(of: original, title: item.title) else { return }
        NSWorkspace.shared.open(named)
    }

    /// Office files with a PDF copy ask which to save, starting from the one on screen.
    private func export() {
        let panel = NSSavePanel()
        let name = cleanTitle
        var choices = [source]
        if item.supportsPDFConversion, let converted, let original = item.fileURL {
            choices = showsOriginal ? [original, converted] : [converted, original]
        }
        let picker = ExportFormatPicker(panel: panel, name: name, choices: choices)
        panel.nameFieldStringValue = "\(name).\(choices[0].pathExtension)"
        if choices.count > 1 { panel.accessoryView = picker.view }
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        // Turned pages leave the app as they look on screen.
        let selected = picker.selected
        if selected.pathExtension.lowercased() == "pdf", let rotated = PDFControllers.rotatedDocument(selected) {
            Task { await FileExport.write(rotated, from: selected, to: destination) }
        } else {
            Task { await FileExport.copy(selected, to: destination) }
        }
    }
}

extension AppModel {
    /// The converted PDF unless the person chose to view the original.
    func shownURL(for item: ViewerItem) -> URL? {
        office.shownURL(id: item.id, source: item.fileURL)
    }

    /// The PDF page in view for a file the reader has loaded, zero-based, so history can return to it.
    func viewerPage(for item: ViewerItem) -> Int? {
        guard let url = shownURL(for: item), let controller = PDFControllers.controller(for: url),
              controller.pageCount > 0 else { return nil }
        return controller.pageIndex
    }
}

/// The format menu under the save panel's name field. Picking one swaps the name's extension.
@MainActor
private final class ExportFormatPicker: NSObject {
    let view: NSView
    private let popup: NSPopUpButton
    private let choices: [URL]
    private weak var panel: NSSavePanel?
    private let name: String

    var selected: URL { choices[max(popup.indexOfSelectedItem, 0)] }

    init(panel: NSSavePanel, name: String, choices: [URL]) {
        self.panel = panel
        self.name = name
        self.choices = choices
        popup = NSPopUpButton(frame: .zero, pullsDown: false)
        let label = NSTextField(labelWithString: "Format:")
        let stack = NSStackView(views: [label, popup])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        view = stack
        super.init()
        for url in choices {
            let ext = url.pathExtension.lowercased()
            let label = if ext == "pdf" {
                "PDF"
            } else if OfficeConversions.isWord(extension: ext) {
                "Word (.\(ext))"
            } else {
                "PowerPoint (.\(ext))"
            }
            popup.addItem(withTitle: label)
        }
        popup.target = self
        popup.action = #selector(changed)
    }

    @objc private func changed() {
        panel?.nameFieldStringValue = "\(name).\(selected.pathExtension)"
    }
}

enum ViewerFiles {
    /// Named copies hold course files, so they don't outlive the account's session.
    @MainActor
    static func removeDerivedFiles() {
        guard let caches = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false) else { return }
        for name in ["NamedFiles", "ConvertedSlides"] {
            try? FileManager.default.removeItem(at: caches.appending(path: name, directoryHint: .isDirectory))
        }
    }

    /// Saved files have opaque names on disk. Anything leaving the app gets its real name. The copy is the app's
    /// to hand out (Open, Share, Show in Finder), so it stays until the session ends.
    static func namedCopy(of source: URL, title: String) -> URL? {
        copy(of: source, title: title, in: "NamedFiles")
    }

    /// The copy a focus-mode title's proxy icon drags. It is the title's alone, kept apart from the copies handed
    /// out, so `removeFocusCopy` can never take one of those away. One that was handed out through the title
    /// (dragged to another app, opened from its path) is left where it is, and this makes another beside it.
    static func focusCopy(of source: URL, title: String) -> URL? {
        purgeHandedOutFocusCopies()
        let key = key(for: source)
        let folder = focusRoot()?.appending(path: key, directoryHint: .isDirectory)
        let handedOut = folder.map(wasHandedOut) ?? false
        return copy(of: source, title: title, in: focusSubpath, folderName: handedOut ? "\(key)-\(UUID().uuidString.prefix(8))" : key)
    }

    /// Notes that a focus copy went to another app, so leaving focus mode keeps it.
    static func markHandedOut(_ copy: URL?) {
        guard let folder = focusFolder(of: copy) else { return }
        FileManager.default.createFile(atPath: handedOutMarker(in: folder).path, contents: nil)
    }

    /// Deletes a copy `focusCopy` made, with its folder, unless it was handed out. Anything else is left alone.
    static func removeFocusCopy(_ copy: URL?) {
        guard let folder = focusFolder(of: copy), !wasHandedOut(folder) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// A copy handed out stays while another app may hold it; a week on, with the caches it lives in, it goes.
    private static func purgeHandedOutFocusCopies(olderThan age: TimeInterval = 7 * 24 * 3600) {
        guard let root = focusRoot(),
              let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for folder in folders where wasHandedOut(folder) {
            let marked = (try? handedOutMarker(in: folder).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let marked, Date().timeIntervalSince(marked) > age { try? FileManager.default.removeItem(at: folder) }
        }
    }

    private static let focusSubpath = "NamedFiles/Focus"

    private static func handedOutMarker(in folder: URL) -> URL { folder.appending(path: ".handed-out") }

    private static func wasHandedOut(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: handedOutMarker(in: folder).path)
    }

    private static func focusRoot() -> URL? {
        (try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false))?
            .appending(path: focusSubpath, directoryHint: .isDirectory)
    }

    /// The folder holding a focus copy, or nil for anything that is not one.
    private static func focusFolder(of copy: URL?) -> URL? {
        guard let copy, let root = focusRoot()?.standardizedFileURL.path else { return nil }
        let folder = copy.deletingLastPathComponent().standardizedFileURL
        guard folder.path.hasPrefix(root + "/"), folder.path.dropFirst(root.count + 1).split(separator: "/").count == 1 else { return nil }
        return folder
    }

    private static func key(for source: URL) -> String {
        SHA256.hash(data: Data(source.standardizedFileURL.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Each document gets its own folder, named for a hash of where it is saved (not for the account, course or
    /// file), so two files with one name never replace each other's copy.
    private static func copy(of source: URL, title: String, in root: String, folderName: String? = nil) -> URL? {
        guard let caches = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return nil }
        let folder = caches.appending(path: root, directoryHint: .isDirectory).appending(path: folderName ?? key(for: source), directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = (title as NSString).deletingPathExtension
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        // File systems cap names at 255 bytes, and course titles can run long.
        let short = String(base.prefix(120))
        let named = folder.appending(path: "\(short.isEmpty ? "File" : short).\(source.pathExtension)")
        try? FileManager.default.removeItem(at: named)
        do {
            try FileManager.default.copyItem(at: source, to: named)
            return named
        } catch {
            return nil
        }
    }
}

/// One open file. Office files use Quick Look if a PDF preview is unavailable.
private struct FileContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let item: ViewerItem
    let isCurrent: Bool
    let usesNewUI: Bool
    let showsDrawer: Bool
    @Binding var drawerSection: ReaderDrawerSection
    /// The height of floating controls over the top of the document; zero when nothing floats there. A PDF
    /// scrolls under it and keeps it clear at rest. Other content starts below it.
    var topInset: CGFloat = 0
    let matchingPages: Set<Int>
    let focusRequest: UUID?
    let openCitation: (ReaderCitation) -> Void
    let setFindTarget: (ReaderFindTarget?, LaerPDFView?) -> Void
    /// This view's own attempt failed, so it shows the original. A new attempt starts each time
    /// the view opens, even if look-ahead failed on the file earlier.
    @State private var conversionFailed = false
    @State private var mediaFailed = false

    private var displayURL: URL? { model.shownURL(for: item) }

    private var officePreview: OfficePDFConverter? {
        guard let job = model.office.job(for: item.id, source: item.fileURL), job.hasPreview,
              !model.office.showsOriginal(item.id) else { return nil }
        return job
    }

    var body: some View {
        Group {
            if item.isNewTab {
                NewTabPage().padding(.top, topInset)
            } else if let url = item.websiteURL {
                VStack(spacing: Space.s12) {
                    Text(item.title)
                        .font(NewUITokens.font(.title, .semibold))
                        .multilineTextAlignment(.center)
                    websiteButton(url)
                }
                .frame(maxWidth: 360)
                .padding(Space.s24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, topInset)
            } else if displayURL?.pathExtension.lowercased() == "pdf" || officePreview != nil || item.firstPDFPage != nil {
                PDFPanel(url: displayURL, fileId: item.id, startPage: item.startPage, pageRequest: item.pageRequest,
                         searchMatch: item.searchMatch, isCurrent: isCurrent, office: officePreview,
                         firstPDFPage: item.firstPDFPage, matchingPages: matchingPages, focusRequest: focusRequest,
                         topInset: topInset, usesNewUI: usesNewUI, showsDrawer: showsDrawer, drawerSection: $drawerSection,
                         citationReadings: item.planReadings,
                         isSlideDeck: OfficeConversions.isSlides(extension: item.fileURL?.pathExtension
                                                                 ?? (item.title as NSString).pathExtension),
                         openCitation: openCitation, setFindTarget: setFindTarget)
                    .id(item.openingID.map(AnyHashable.init) ?? AnyHashable(item.fileURL))
            } else if item.supportsPDFConversion,
                      !model.office.showsOriginal(item.id), !conversionFailed {
                loading("Preparing preview…")
                    .padding(.top, topInset)
            } else if let displayURL {
                // Images, media and Quick Look previews can't scroll under the controls, so they start below.
                if !mediaFailed, CourseMedia.fileKind(extension: displayURL.pathExtension) != nil {
                    LocalMediaPlayer(url: displayURL, active: isCurrent) { mediaFailed = true }
                        .padding(.top, topInset)
                } else {
                    QuickLookContent(url: model.office.quickLookURL(id: item.id, source: displayURL), focusRequest: focusRequest)
                        .padding(.top, topInset)
                }
            } else {
                loading("Downloading file…")
                    .padding(.top, topInset)
            }
        }
        .task(id: item.fileURL) { await convertIfNeeded() }
        .onChange(of: displayURL) { mediaFailed = false }
    }

    private func websiteButton(_ url: URL) -> some View {
        let ink = Color.stage
        let focus = NewUITokens.FocusAppearance(onSolid: ink)
        return NewHomeButton(radius: 16, focusAppearance: focus, action: { openURL(url) }) {
            Label(usesNewUI ? "Open on the website" : "Open on Website", systemImage: Symbol.open)
                .font(Type.t13)
                .padding(.horizontal, Space.s12)
                .frame(minHeight: 32)
        }
        .foregroundStyle(ink)
        .background(Color.text, in: Capsule())
    }

    private func loading(_ label: LocalizedStringKey) -> some View {
        Group {
            if usesNewUI { ReaderLoadingStatus(label: label) } else { Spinner() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func convertIfNeeded() async {
        conversionFailed = false
        guard item.supportsPDFConversion, let source = item.fileURL else { return }
        let office = model.office
        let converted = try? await office.convert(source, id: item.id)
        guard !Task.isCancelled, converted == nil, office.failed.contains(item.id),
              model.viewerTabs.contains(where: { $0.id == item.id && $0.fileURL == source }) else { return }
        conversionFailed = true
    }
}

private struct ReaderLoadingStatus: View {
    let label: LocalizedStringKey

    var body: some View {
        HStack(spacing: Space.s6) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(label)
                .font(Type.t12)
                .foregroundStyle(Color.readerChromeSecondary)
        }
        .padding(.horizontal, Space.s12)
        .padding(.vertical, Space.s6)
        .readerGlass()
        .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct DocumentBox: @unchecked Sendable {
    let document: PDFDocument?
    init(_ document: PDFDocument?) { self.document = document }
}

/// Open PDF panels by the file they show, so the file menu can act on the visible document.
@MainActor
private enum PDFControllers {
    private final class Weak { weak var value: PDFController?; init(_ value: PDFController) { self.value = value } }
    private static var table: [URL: Weak] = [:]

    fileprivate static func register(_ controller: PDFController, for url: URL) {
        table = table.filter { $0.value.value != nil }
        table[url] = Weak(controller)
    }

    fileprivate static func controller(for url: URL) -> PDFController? { table[url]?.value }

    /// The document as rotated on screen, for exporting. Nil when nothing is rotated.
    static func rotatedDocument(_ url: URL) -> PDFDocument? {
        guard let controller = controller(for: url), controller.hasRotation else { return nil }
        return controller.view.document
    }
}

/// A PDF view whose right-click menu also rotates the page under the pointer or the whole file.
final class LaerPDFView: PDFView {
    private var pageAppearance = ReaderPageAppearance.matchAppearance
    /// The delegate whenever no other reader feature (citation links) has taken it.
    let linkPolicy: ReaderPDFLinkPolicy

    override init(frame: NSRect) {
        linkPolicy = ReaderPDFLinkPolicy()
        super.init(frame: frame)
        delegate = linkPolicy
    }

    required init?(coder: NSCoder) {
        linkPolicy = ReaderPDFLinkPolicy()
        super.init(coder: coder)
        delegate = linkPolicy
    }

    /// Whether the pages draw dark. PDFKit still renders and tiles them; each tile is remapped as it is drawn.
    private(set) var usesDarkPages = false

    /// Shows a document with the current page appearance. (`document` itself is not overridden:
    /// PDFKit reads it from its page analysis threads.)
    func show(_ document: PDFDocument) {
        if self.document !== document {
            ReaderPDFDarkRenderer.shared?.discardTiles()
            ReaderPDFDarkRenderer.shared?.setVisible([:])
        }
        (document as? LaerPDFDocument)?.pageStyle.isDark = usesDarkPages
        self.document = document
        observeDarkPages()
        prepareNearbyPages()
        setPaperAtSource()
        if usesDarkPages { watchPaper() }
    }

    func setPageAppearance(_ appearance: ReaderPageAppearance) {
        pageAppearance = appearance
        updatePageAppearance()
    }

    func updatePageAppearance() {
        let scheme: ColorScheme = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        let dark = pageAppearance.usesDarkPages(in: scheme)
        guard dark != usesDarkPages else { return }
        usesDarkPages = dark
        (document as? LaerPDFDocument)?.pageStyle.isDark = dark
        ReaderPDFDarkRenderer.prepare()
        prepareNearbyPages()
        setPaperAtSource()
        redrawPages()
        if !dark { stopWatchingPaper() }
        blendSelections(clearPaperContents: true)
        if dark { watchPaper() }
        layoutOverlays()
        onPageAppearanceChange?()
    }

    override func layoutDocumentView() {
        super.layoutDocumentView()
        if usesDarkPages { watchPaper() }
    }

    /// PDFKit multiplies its pale blue selection into the page, which barely shows on dark paper.
    /// On dark pages the selection's layers take the difference instead: the dark paper under a
    /// selection turns close to a light page's selection blue and light text turns dark on it, as
    /// on a light page. PDFKit's selection layers are found by class name; if a macOS update
    /// renames them, selections keep PDFKit's own look.
    func blendSelections(clearPaperContents: Bool = false) {
        let blends = ["multiplyBlendMode", "differenceBlendMode"]
        let wanted = blends[usesDarkPages ? 1 : 0]
        let paper = usesDarkPages ? LaerPDFPage.darkPaper : Self.lightPaper
        var visited: Set<ObjectIdentifier> = []
        func visit(_ layer: CALayer, inSelection: Bool) {
            guard visited.insert(ObjectIdentifier(layer)).inserted else { return }
            let selection = inSelection || String(describing: type(of: layer)).contains(Self.selectionLayerName)
            if selection, let filter = layer.compositingFilter as? String, blends.contains(filter), filter != wanted {
                layer.compositingFilter = wanted
            }
            if Self.isPageLayer(layer) {
                if usesDarkPages { observePageLayer(layer) }
                var ignored: Set<ObjectIdentifier> = []
                paintPaper(under: layer, as: paper, clearContents: clearPaperContents, livePapers: &ignored)
            }
            layer.sublayers?.forEach { visit($0, inSelection: selection) }
        }
        for page in documentView?.subviews ?? [] {
            if let layer = page.layer { visit(layer, inSelection: false) }
        }
        if let root = documentView?.layer { visit(root, inSelection: false) }
    }

    /// KVO observations keeping PDFKit's white page-paper layers dark at the moment PDFKit adds a
    /// page layer or resets its `backgroundColor` in `-[PDFPageView _updateBackgroundColor]`.
    /// Repainting synchronously inside KVO (instead of waiting for a `beforeWaiting` run-loop
    /// observer) ensures a white paper layer never survives into a DisplayLink / `CATransaction.flush()`
    /// commit.
    private var documentLayerObservation: NSKeyValueObservation?
    private var observedDocumentLayer: ObjectIdentifier?
    private var pageLayerObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var paperLayerObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]

    private func stopWatchingPaper() {
        documentLayerObservation = nil
        observedDocumentLayer = nil
        pageLayerObservations.removeAll()
        paperLayerObservations.removeAll()
    }

    /// PDFKit's own page colour: the private `pageColor` / `setPageColor:` pair on PDFView (seen on
    /// macOS 27.3), which `-[PDFPageView _updateBackgroundColor]` gives the white paper layer under each
    /// page's tiles. Setting it makes the paper dark at its source, so PDFKit never puts white back while
    /// zooming. Used only when both methods take and return an object; otherwise, or if a macOS update
    /// removes them, the KVO watchers below keep the paper dark instead.
    static let setsPaperAtSource: Bool = {
        let setter = NSSelectorFromString("setPageColor:"), getter = NSSelectorFromString("pageColor")
        guard let set = class_getInstanceMethod(PDFView.self, setter),
              let get = class_getInstanceMethod(PDFView.self, getter),
              method_getNumberOfArguments(set) == 3, method_getNumberOfArguments(get) == 2 else { return false }
        func type(_ copy: UnsafeMutablePointer<CChar>) -> String {
            defer { free(copy) }
            return String(cString: copy)
        }
        return type(method_copyReturnType(set)) == "v" && method_copyArgumentType(set, 2).map(type) == "@"
            && type(method_copyReturnType(get)) == "@"
    }()

    /// Whether the KVO watchers keep the paper dark: when PDFKit lacks its page colour, and in the spec
    /// that checks this fallback.
    var usesPaperWatchers = !LaerPDFView.setsPaperAtSource

    /// The colour PDFKit drew paper in before dark pages changed it, put back for light pages.
    private var pdfKitPageColor: NSColor?

    private func setPaperAtSource() {
        guard !usesPaperWatchers else { return }
        if pdfKitPageColor == nil {
            pdfKitPageColor = perform(NSSelectorFromString("pageColor"))?.takeUnretainedValue() as? NSColor ?? .white
        }
        let color = usesDarkPages ? NSColor(cgColor: LaerPDFPage.darkPaper) : pdfKitPageColor
        perform(NSSelectorFromString("setPageColor:"), with: color)
    }

    private func watchPaper() {
        guard usesDarkPages, usesPaperWatchers else {
            stopWatchingPaper()
            return
        }
        if let root = documentView?.layer {
            let rootID = ObjectIdentifier(root)
            if observedDocumentLayer != rootID {
                observedDocumentLayer = rootID
                documentLayerObservation = root.observe(\.sublayers, options: [.new]) { [weak self] _, _ in
                    if Thread.isMainThread {
                        MainActor.assumeIsolated { self?.paintPapers() }
                    } else {
                        DispatchQueue.main.async { [weak self] in self?.paintPapers() }
                    }
                }
            }
        }
        paintPapers()
    }

    /// Paints and observes the paper of every page layer, pruning observations for removed layers.
    private func paintPapers() {
        guard usesDarkPages else { return }
        let paper = LaerPDFPage.darkPaper
        var visited: Set<ObjectIdentifier> = []
        var livePages: Set<ObjectIdentifier> = []
        var livePapers: Set<ObjectIdentifier> = []
        func visit(_ layer: CALayer) {
            let id = ObjectIdentifier(layer)
            guard visited.insert(id).inserted else { return }
            if Self.isPageLayer(layer) {
                livePages.insert(id)
                observePageLayer(layer)
                paintPaper(under: layer, as: paper, clearContents: false, livePapers: &livePapers)
                return
            }
            layer.sublayers?.forEach(visit)
        }
        for page in documentView?.subviews ?? [] { page.layer.map(visit) }
        if let root = documentView?.layer { visit(root) }
        pageLayerObservations = pageLayerObservations.filter { livePages.contains($0.key) }
        paperLayerObservations = paperLayerObservations.filter { livePapers.contains($0.key) }
    }

    private func observePageLayer(_ pageLayer: CALayer) {
        let id = ObjectIdentifier(pageLayer)
        guard pageLayerObservations[id] == nil else { return }
        pageLayerObservations[id] = pageLayer.observe(\.sublayers, options: [.new]) { [weak self] layer, _ in
            if Thread.isMainThread {
                nonisolated(unsafe) let layer = layer
                MainActor.assumeIsolated {
                    guard let self, self.usesDarkPages else { return }
                    var ignored: Set<ObjectIdentifier> = []
                    self.paintPaper(under: layer, as: LaerPDFPage.darkPaper, clearContents: false, livePapers: &ignored)
                }
            } else {
                DispatchQueue.main.async { [weak self] in self?.paintPapers() }
            }
        }
    }

    private func observePaperLayer(_ paperLayer: CALayer) {
        let id = ObjectIdentifier(paperLayer)
        guard paperLayerObservations[id] == nil else { return }
        paperLayerObservations[id] = paperLayer.observe(\.backgroundColor, options: [.new]) { [weak self] layer, _ in
            if Thread.isMainThread {
                nonisolated(unsafe) let layer = layer
                MainActor.assumeIsolated {
                    guard let self, self.usesDarkPages else { return }
                    self.enforceDarkPaper(on: layer)
                }
            } else {
                DispatchQueue.main.async { [weak self] in self?.paintPapers() }
            }
        }
    }

    private static func isWhitePaperColor(_ color: CGColor) -> Bool {
        color.alpha == 1 && (color.components?.dropLast().allSatisfy { $0 > 0.99 } ?? false)
    }

    private func enforceDarkPaper(on layer: CALayer) {
        guard let color = layer.backgroundColor, Self.isWhitePaperColor(color) else { return }
        // Core Animation fires KVO before `action(forKey:)`, so disabling the `backgroundColor`
        // action on the layer itself prevents PDFKit's `setBackgroundColor:white` from attaching a
        // 0.25 s fade animation after this callback repaints it dark.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !(layer.actions?["backgroundColor"] is NSNull) {
            var actions = layer.actions ?? [:]
            actions["backgroundColor"] = NSNull()
            layer.actions = actions
        }
        layer.backgroundColor = LaerPDFPage.darkPaper
        if layer.animation(forKey: "backgroundColor") != nil {
            layer.removeAnimation(forKey: "backgroundColor")
        }
        CATransaction.commit()
    }

    /// Part of the class name of PDFKit's page layers (`PDFPageLayer` in macOS 26): the page's
    /// tiles, selection and annotation layers sit in one.
    static let pageLayerName = "PDFPageLayer"
    private static let lightPaper = CGColor(gray: 1, alpha: 1)

    private static func isPageLayer(_ layer: CALayer) -> Bool {
        let name = String(describing: type(of: layer))
        return name.hasPrefix(pageLayerName) && !name.contains("Tile") && !name.contains(selectionLayerName)
    }

    /// PDFKit puts a plain white layer under a page's tiles, and a tile has no picture until it
    /// has been drawn. When a zoom or scroll brings in tiles or whole pages, that white paper shows
    /// through for a few frames before the dark tiles land (a white tear in dark mode). On dark
    /// pages the paper layer is the dark paper, so a tile still to come is the colour its pixels
    /// will be near. It is found by shape (an opaque white or dark paper layer the size of the page,
    /// with nothing in it); if a macOS update changes the layers, the paper stays PDFKit's white.
    private func paintPaper(under pageLayer: CALayer, as paper: CGColor, clearContents: Bool,
                            livePapers: inout Set<ObjectIdentifier>) {
        let dark = usesDarkPages
        // Only the page-sized paper layer is watched; tiles and annotation layers keep their own colours.
        for layer in pageLayer.sublayers ?? []
        where layer.sublayers?.isEmpty ?? true && layer.bounds.size == pageLayer.bounds.size {
            if dark {
                livePapers.insert(ObjectIdentifier(layer))
                observePaperLayer(layer)
            }
            guard let color = layer.backgroundColor, color.alpha == 1,
                  Self.isWhitePaperColor(color) || color == LaerPDFPage.darkPaper else { continue }
            let hasNullAction = layer.actions?["backgroundColor"] is NSNull
            let needsActionChange = dark ? !hasNullAction : hasNullAction
            let needsColor = color != paper
            let needsStop = layer.animation(forKey: "backgroundColor") != nil
            let needsClear = clearContents && layer.contents != nil
            guard needsColor || needsStop || needsClear || needsActionChange else { continue }
            // Non-view-backed sublayers implicitly animate `backgroundColor` over 0.25 s; disable
            // actions so a newly created or reset paper layer never fades from white on screen.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if needsActionChange {
                if dark {
                    var actions = layer.actions ?? [:]
                    actions["backgroundColor"] = NSNull()
                    layer.actions = actions
                } else if var actions = layer.actions {
                    actions.removeValue(forKey: "backgroundColor")
                    layer.actions = actions.isEmpty ? nil : actions
                }
            }
            if needsColor { layer.backgroundColor = paper }
            if needsStop { layer.removeAnimation(forKey: "backgroundColor") }
            if needsClear { layer.contents = nil }
            CATransaction.commit()
        }
    }

    /// Part of the class name of PDFKit's selection layers (`PDFPageLayerSelectionEffect` in macOS 26).
    static let selectionLayerName = "SelectionEffect"

    var onPageAppearanceChange: (() -> Void)?

    private var darkPageObservers: [NSObjectProtocol] = []

    private func observeDarkPages() {
        guard darkPageObservers.isEmpty else { return }
        let center = NotificationCenter.default
        darkPageObservers = [
            center.addObserver(forName: LaerPDFPage.mapReady, object: nil, queue: .main) { [weak self] note in
                let page = note.object as? LaerPDFPage
                MainActor.assumeIsolated {
                    guard let self, let page, let current = self.document, page.document === current else { return }
                    self.redrawAnnotations(afterMapOf: page)
                    self.titleFade?.refresh()
                }
            },
            center.addObserver(forName: .PDFViewPageChanged, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.prepareNearbyPages() }
            },
            center.addObserver(forName: .PDFViewSelectionChanged, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.usesDarkPages else { return }
                    self.blendSelections()
                }
            },
            center.addObserver(forName: .PDFViewScaleChanged, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.publishVisibleRects() }
            },
        ]
        if let scroll = documentScrollView {
            darkPageObservers.append(center.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification, object: scroll,
                                                        queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.publishVisibleRects() }
            })
        }
        if let clip = documentScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            darkPageObservers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip,
                                                        queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.publishVisibleRects() }
            })
        }
    }

    /// Tells the dark renderer what is on screen, so it can render a zoom's or scroll's tiles
    /// together rather than one at a time.
    private func publishVisibleRects() {
        guard usesDarkPages, let renderer = ReaderPDFDarkRenderer.shared else {
            ReaderPDFDarkRenderer.shared?.setVisible([:])
            return
        }
        // Page views that scroll in have PDFKit's own selection blend.
        blendSelections()
        var rects: [UInt64: CGRect] = [:]
        for page in visiblePages {
            guard let darkPage = page as? LaerPDFPage else { continue }
            rects[darkPage.tileToken] = convert(bounds, to: page).applying(page.transform(for: displayBox))
        }
        renderer.setVisible(rects)
    }

    /// Builds dark page maps for the pages around the current one before they scroll into view.
    private func prepareNearbyPages() {
        publishVisibleRects()
        guard usesDarkPages, let document, let current = currentPage else { return }
        if let darkDocument = document as? LaerPDFDocument {
            let style = darkDocument.pageStyle
            darkDocument.scanDecision.prepare { [weak style] in style?.isDark == true }
        }
        let index = document.index(for: current)
        for offset in [0, 1, -1, 2, 3] {
            let target = index + offset
            guard target >= 0, target < document.pageCount else { continue }
            (document.page(at: target) as? LaerPDFPage)?.prepareMap(for: displayBox)
        }
    }

    /// Annotation layers that drew nothing while `page`'s map was building. PDFKit's annotation
    /// layers are found by class name; if a macOS update renames them, annotations draw
    /// undarkened from then on, and the page's are drawn again through PDFKit's public API.
    func redrawAnnotations(afterMapOf page: LaerPDFPage) {
        let found = redrawAnnotationLayers()
        guard page.takeSkippedAnnotation(), !found else { return }
        // Only treat a missing annotation layer as a broken PDFKit hook while the page is visible;
        // an off-screen/recycled page has no layer to find.
        guard visiblePages.contains(where: { $0 === page }) else { return }
        LaerPDFAnnotation.waitsForPageMap = false
        annotationsChanged(on: page)
    }

    /// Part of the class name of PDFKit's annotation layers (`PDFPageLayerAnnotationEffect` in
    /// macOS 26).
    static var annotationLayerName = "Annotation"

    @discardableResult
    private func redrawAnnotationLayers() -> Bool {
        var found = false
        func redraw(_ layer: CALayer) {
            if String(describing: type(of: layer)).contains(Self.annotationLayerName) {
                layer.setNeedsDisplay()
                found = true
            }
            layer.sublayers?.forEach(redraw)
        }
        for page in documentView?.subviews ?? [] {
            if let layer = page.layer { redraw(layer) }
        }
        return found
    }

    /// PDFKit keeps rendered tiles only for pages with a view. Each page view renders its tiles
    /// again through PDFKit's own tiling, which keeps the old tiles up until the new ones land (no
    /// blank frame) and keeps their 1-pixel overlaps. Asking the layers to display again instead
    /// leaves a light seam at every tile edge, so that is only the fallback if PDFKit changes.
    private func redrawPages() {
        ReaderPDFDarkRenderer.shared?.discardTiles()
        let retile = NSSelectorFromString("forceTileUpdate")
        for page in documentView?.subviews ?? [] {
            if page.responds(to: retile) {
                page.perform(retile)
            } else if let layer = page.layer {
                func redraw(_ layer: CALayer) {
                    layer.setNeedsDisplay()
                    layer.sublayers?.forEach(redraw)
                }
                redraw(layer)
            }
        }
        redrawAnnotationLayers()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePageAppearance()
    }

    /// Printing draws the file as its author made it, whatever the reader shows.
    override func printView(_ sender: Any?) {
        print(with: .shared, autoRotate: true, pageScaling: .pageScaleToFit)
    }

    override func print(with printInfo: NSPrintInfo, autoRotate doRotate: Bool) {
        print(with: printInfo, autoRotate: doRotate, pageScaling: .pageScaleToFit)
    }

    override func print(with printInfo: NSPrintInfo, autoRotate doRotate: Bool, pageScaling scale: PDFPrintScalingMode) {
        guard usesDarkPages else {
            return super.print(with: printInfo, autoRotate: doRotate, pageScaling: scale)
        }
        if let data = document?.dataRepresentation(), let copy = PDFDocument(data: data),
           let operation = copy.printOperation(for: printInfo, scalingMode: scale, autoRotate: doRotate) {
            if let window {
                operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
            } else {
                operation.run()
            }
            return
        }
        // Fallback when `dataRepresentation()` is nil: temporarily switch the document to light
        // for the print operation so dark pages are never printed.
        let darkDocument = document as? LaerPDFDocument
        darkDocument?.pageStyle.isDark = false
        guard let operation = document?.printOperation(for: printInfo, scalingMode: scale, autoRotate: doRotate) else {
            darkDocument?.pageStyle.isDark = usesDarkPages
            return
        }
        if let window {
            let restore = PrintRestoreDelegate { [weak self, weak darkDocument] in
                darkDocument?.pageStyle.isDark = self?.usesDarkPages ?? false
            }
            operation.runModal(for: window, delegate: restore,
                               didRun: #selector(PrintRestoreDelegate.printOperationDidRun(_:success:contextInfo:)),
                               contextInfo: Unmanaged.passRetained(restore).toOpaque())
        } else {
            defer { darkDocument?.pageStyle.isDark = usesDarkPages }
            operation.run()
        }
    }

    @MainActor
    private final class PrintRestoreDelegate: NSObject {
        private let onDone: @MainActor () -> Void
        init(_ onDone: @escaping @MainActor () -> Void) { self.onDone = onDone }

        @objc func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
            onDone()
            if let contextInfo {
                Unmanaged<PrintRestoreDelegate>.fromOpaque(contextInfo).release()
            }
        }
    }

    weak var readerMarkup: ReaderPDFMarkup?
    weak var readerCitationLinks: ReaderCitationLinks?
    var onRotate: ((PDFPage?, Bool, Bool) -> Void)?
    var onReset: (() -> Void)?
    var onAttach: (() -> Void)?
    var allowsRotation = true
    var usesRedesignedRotationMenu = false
    var hasCustomRotation: (() -> Bool)?
    private var currentFindMatch: PDFSelection?
    private var findMatchesByPage: [PDFPage: [PDFSelection]] = [:]
    private var visibleFindRects: [PDFPage: [(match: PDFSelection, rect: CGRect)]] = [:]
    let findMarks = PDFFindMarkOverlay(color: NSColor(NewUITokens(scheme: .light).findMatch))
    let currentFindMark = PDFFindMarkOverlay(color: NSColor(NewUITokens(scheme: .light).findCurrentMatch))
    /// Lays out the find, markup and citation overlays again while the pages scroll.
    private var overlayScrollObserver: NSObjectProtocol?

    /// Room kept clear above the first page at rest while pages scroll under floating controls.
    var topContentInset: CGFloat = 0 {
        didSet { if topContentInset != oldValue { applyContentInsets() } }
    }

    var bottomContentInset: CGFloat = 0 {
        didSet { if bottomContentInset != oldValue { applyContentInsets() } }
    }

    /// The strip along the top where focus mode's title fades the pages (`PDFTitleFadeView`); 0 shows none.
    var titleFadeHeight: CGFloat = 0 {
        didSet { if titleFadeHeight != oldValue { updateTitleFade() } }
    }
    private(set) var titleFade: PDFTitleFadeView?
    private var titleFadeObservers: [NSObjectProtocol] = []

    private func updateTitleFade() {
        titleFadeObservers.forEach(NotificationCenter.default.removeObserver)
        titleFadeObservers = []
        guard titleFadeHeight > 0, let scroll = documentScrollView else {
            titleFade?.removeFromSuperview()
            titleFade = nil
            documentScrollView?.layer?.mask = nil
            return
        }
        let fade = titleFade ?? PDFTitleFadeView(pdfView: self)
        if fade.superview !== self { addSubview(fade, positioned: .above, relativeTo: nil) }
        titleFade = fade
        // PDFKit's own drawing leaves the strip, where the fade draws the pages again.
        scroll.wantsLayer = true
        if scroll.layer?.mask == nil {
            let mask = CALayer()
            mask.backgroundColor = .black
            mask.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
            scroll.layer?.mask = mask
        }
        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        for (name, object) in [(NSView.boundsDidChangeNotification, clip as Any), (.PDFViewScaleChanged, self), (.PDFViewDocumentChanged, self),
                               (.PDFViewDisplayBoxChanged, self)] {
            titleFadeObservers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { @Sendable [weak self] _ in
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated { self?.layoutTitleFade() }
            })
        }
        layoutTitleFade()
    }

    /// How far the fade has come in: none with the document at its top, all of it once the pages have scrolled the
    /// title bar's height past their rest, so the fade shows only while a page is under the title.
    private var titleFadeStrength: CGFloat {
        guard let distance = firstPageDistanceFromTop else { return 0 }
        // A point of slack for a first page PDFKit rests a fraction short of the inset.
        let scrolled = restDistance(inset: topContentInset) - distance - 1
        return min(max(scrolled / ReaderFocusChrome.titleBarHeight, 0), 1)
    }

    private func layoutTitleFade() {
        guard let fade = titleFade else { return }
        let height = min(titleFadeHeight, bounds.height)
        fade.frame = NSRect(x: 0, y: isFlipped ? 0 : bounds.height - height, width: bounds.width, height: height)
        fade.strength = titleFadeStrength
        // With nothing to fade PDFKit draws the strip itself.
        fade.isHidden = fade.strength == 0
        if let scroll = documentScrollView, let mask = scroll.layer?.mask {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let local = scroll.convert(fade.frame, from: self)
            let visible = scroll.bounds
            // Everything of the scroll view but the strip; the layer's own coordinates run as the view's do.
            let strip = fade.isHidden ? 0 : scroll.isFlipped ? local.maxY - visible.minY : visible.maxY - local.minY
            let hidden = max(0, min(strip, visible.height))
            mask.frame = scroll.isFlipped
                ? CGRect(x: 0, y: hidden, width: visible.width, height: visible.height - hidden)
                : CGRect(x: 0, y: 0, width: visible.width, height: visible.height - hidden)
            CATransaction.commit()
        }
        fade.refresh()
    }

    /// The fade stays above the find, markup and citation overlays added after it, so nothing sharp draws over the
    /// title; it draws find's marks blurred itself.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if let titleFade, subview !== titleFade, titleFade.superview === self, subviews.last !== titleFade {
            addSubview(titleFade, positioned: .above, relativeTo: nil)
        }
    }

    /// PDFView's own scroll view; the pages and the scroller live in it.
    var documentScrollView: NSScrollView? { subviews.lazy.compactMap { $0 as? NSScrollView }.first }

    func applyContentInsets() {
        guard let scroll = documentScrollView else { return }
        scroll.automaticallyAdjustsContentInsets = false
        let insets = NSEdgeInsets(top: topContentInset, left: 0, bottom: bottomContentInset, right: 0)
        let current = scroll.contentInsets
        if current.top != insets.top || current.left != 0 || current.bottom != insets.bottom || current.right != 0 {
            // A first page resting under the old inset follows the new one, instead of staying where it was.
            let wasResting = abs((firstPageDistanceFromTop ?? .infinity) - restDistance(inset: current.top)) <= 12
            scroll.contentInsets = insets
            if wasResting, let distance = firstPageDistanceFromTop, topContentInset > 0 {
                scrollPages(down: restDistance(inset: topContentInset) - distance)
            }
        }
    }

    /// PDFKit puts a page at its inset measured in unscaled points, so at another zoom the first page rests short of
    /// it. A first page near its rest goes the rest of the way.
    func restFirstPage() {
        guard topContentInset > 0, let distance = firstPageDistanceFromTop else { return }
        let rest = restDistance(inset: topContentInset)
        if abs(distance - rest) <= 12 { scrollPages(down: rest - distance) }
    }

    /// How far the first page's top edge is below the view's top, in the view's points.
    private var firstPageDistanceFromTop: CGFloat? {
        guard let page = document?.page(at: 0) else { return nil }
        let rect = convert(page.bounds(for: .cropBox), from: page)
        return isFlipped ? rect.minY : bounds.height - rect.maxY
    }

    private func restDistance(inset: CGFloat) -> CGFloat { inset + pageBreakMargins.top * scaleFactor }

    /// Moves the pages down the view by `distance` points (up when negative).
    private func scrollPages(down distance: CGFloat) {
        guard abs(distance) > 0.5, let clip = documentScrollView?.contentView, let documentView else { return }
        // The clip view's bounds are scaled by the zoom, so measure the distance in them.
        let delta = abs(clip.convert(CGSize(width: 0, height: 1), from: self).height) * distance
        var origin = clip.bounds.origin
        origin.y += documentView.isFlipped ? -delta : delta
        clip.scroll(to: origin)
        documentScrollView?.reflectScrolledClipView(clip)
    }

    /// PDFKit measures the top inset in unscaled points when it scrolls a page to the top, so a zoomed page
    /// can land short of it, under the floating controls. Scroll the rest of the way.
    override func go(to page: PDFPage) {
        super.go(to: page)
        guard topContentInset > 0 else { return }
        let rect = convert(page.bounds(for: .cropBox), from: page)
        let shortfall = topContentInset - (isFlipped ? rect.minY : bounds.height - rect.maxY)
        if shortfall > 0.5 { scrollPages(down: shortfall) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if readerMarkup?.interceptsPageClicks == true, let hit,
           let clip = documentScrollView?.contentView, hit.isDescendant(of: clip),
           page(for: convert(point, from: superview), nearest: false) != nil { return self }
        guard topContentInset > 0, let hit, let scroll = documentScrollView,
              hit.isDescendant(of: scroll), !hit.isDescendant(of: scroll.contentView) else { return hit }

        let local = convert(point, from: superview)
        let distanceFromTop = isFlipped ? local.y - bounds.minY : bounds.maxY - local.y
        guard bounds.contains(local), distanceFromTop < topContentInset,
              let documentView, let container = documentView.superview else { return hit }

        // AppKit draws the page through the inset, but its hit test stops at the clip view's edge.
        return documentView.hitTest(container.convert(local, from: self)) ?? hit
    }

    func showFindMatches(_ matches: [PDFSelection]) {
        findMatchesByPage = [:]
        visibleFindRects = [:]
        for match in matches {
            for page in match.pages { findMatchesByPage[page, default: []].append(match) }
        }
        updatePageOverlays()
    }

    func showCurrentFindMatch(_ match: PDFSelection?) {
        guard currentFindMatch !== match else { return }
        currentFindMatch = match
        if let match { go(to: match) }
        layoutFindMarks()
    }

    override func layout() {
        super.layout()
        layoutTitleFade()
        readerMarkup?.layoutMarks()
        readerCitationLinks?.layoutUnderlines()
        if !findMatchesByPage.isEmpty { layoutFindMarks() }
    }

    func updatePageOverlays() {
        if findMatchesByPage.isEmpty, readerMarkup?.hasMarks != true, readerCitationLinks?.hasLinks != true {
            stopTrackingOverlayScroll()
        }
        else { trackOverlayScroll() }
        layoutOverlays()
    }

    private func layoutOverlays() {
        layoutFindMarks()
        readerMarkup?.layoutMarks()
        readerCitationLinks?.layoutUnderlines()
    }

    private func layoutFindMarks() {
        // The title fade draws the marks under it again.
        defer { titleFade?.refresh() }
        guard !findMatchesByPage.isEmpty else {
            findMarks.removeFromSuperview()
            currentFindMark.removeFromSuperview()
            return
        }
        if findMarks.superview == nil {
            addSubview(findMarks, positioned: .above, relativeTo: nil)
            addSubview(currentFindMark, positioned: .above, relativeTo: findMarks)
        }
        findMarks.frame = bounds
        currentFindMark.frame = bounds

        let pages = visiblePages
        visibleFindRects = visibleFindRects.filter { pages.contains($0.key) }
        var passive: [CGRect] = []
        var current: [CGRect] = []
        for page in pages {
            let rects = visibleFindRects[page] ?? findRects(on: page)
            visibleFindRects[page] = rects
            for (match, rect) in rects {
                let viewport = convert(rect, from: page)
                if match === currentFindMatch { current.append(currentFindMark.convert(viewport, from: self)) }
                else { passive.append(findMarks.convert(viewport, from: self)) }
            }
        }
        let blend: PDFFindMarkOverlay.Blend = usesDarkPages ? .markOnDarkPage : .multiply
        findMarks.show(passive, blend: blend)
        currentFindMark.show(current, blend: blend)
    }

    private func findRects(on page: PDFPage) -> [(PDFSelection, CGRect)] {
        // PDFKit can find hundreds of pages. Only lay out the selection geometry of visible pages.
        (findMatchesByPage[page] ?? []).flatMap { match in
            match.selectionsByLine().compactMap { line in
                guard line.pages.contains(page) else { return nil }
                return (match, line.bounds(for: page))
            }
        }
    }

    private func trackOverlayScroll() {
        guard overlayScrollObserver == nil, let clip = documentView?.enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        overlayScrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layoutOverlays() }
        }
    }

    private func stopTrackingOverlayScroll() {
        if let overlayScrollObserver { NotificationCenter.default.removeObserver(overlayScrollObserver) }
        overlayScrollObserver = nil
    }

    isolated deinit {
        stopWatchingPaper()
        stopTrackingOverlayScroll()
        darkPageObservers.forEach(NotificationCenter.default.removeObserver)
        ReaderPDFDarkRenderer.shared?.discardTiles()
        ReaderPDFDarkRenderer.shared?.setVisible([:])
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            watchPaper()
            onAttach?()
        } else {
            stopWatchingPaper()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if readerMarkup?.handleClick(at: convert(event.locationInWindow, from: nil)) == true { return }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        if let note = readerMarkup?.noteAction(at: convert(event.locationInWindow, from: nil)) {
            menu.addItem(.separator())
            menu.addItem(MenuAction(note).menuItem(String(localized: "Add or Edit Note")))
        }
        guard allowsRotation else { return menu }
        let page = self.page(for: convert(event.locationInWindow, from: nil), nearest: true)
        menu.addItem(.separator())
        let rotations = usesRedesignedRotationMenu
            ? [(String(localized: "Rotate"), false, true), (String(localized: "Rotate All"), true, true)]
            : [("Rotate Page Left", false, false), ("Rotate Page Right", false, true),
               ("Rotate All Pages Left", true, false), ("Rotate All Pages Right", true, true)]
        for (title, all, clockwise) in rotations {
            let item = MenuAction { [weak self] in self?.onRotate?(all ? nil : page, all, clockwise) }
            menu.addItem(item.menuItem(title))
        }
        let reset = MenuAction(isEnabled: { [weak self] in
            guard let self else { return false }
            return !usesRedesignedRotationMenu || hasCustomRotation?() == true
        }) { [weak self] in self?.onReset?() }
        menu.addItem(reset.menuItem(String(localized: "Reset Rotation")))
        return menu
    }

    private final class MenuAction: NSObject, NSMenuItemValidation {
        let isEnabled: () -> Bool
        let run: () -> Void

        init(isEnabled: @escaping () -> Bool = { true }, _ run: @escaping () -> Void) {
            self.isEnabled = isEnabled
            self.run = run
        }

        func menuItem(_ title: String) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(invoke(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = self
            return item
        }

        @objc private func invoke(_ sender: NSMenuItem) { run() }

        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { isEnabled() }
    }
}

private final class OfficePreviewDocument: LaerPDFDocument {
    // An imported page loses its backing Core Graphics document when the source is released.
    // PDFKit's accessibility queries need that backing document for as long as the preview lives.
    private var pageSources: [CGPDFDocument] = []

    func page(from bytes: Data) -> PDFPage? {
        guard let source = LaerPDFDocument(data: bytes), let backing = source.documentRef,
              let page = source.page(at: 0) else { return nil }
        pageSources.append(backing)
        return page
    }
}

/// Holds the PDF view, so the page and its thumbnails share one document.
@MainActor
final class PDFController: ObservableObject {
    let view: LaerPDFView
    let markup: ReaderPDFMarkup
    let citationLinks: ReaderCitationLinks
    @Published private(set) var hasSelection = false
    private var selectionObserver: NSObjectProtocol?
    @Published private(set) var pageCount = 0
    @Published private(set) var pageIndex = 0
    /// Bumps when pages change so the thumbnails redraw.
    @Published private(set) var revision = 0
    /// What Find watches. While an Office preview is still gaining pages it holds still, so each new page
    /// does not restart the search. It catches up with `revision` once the conversion is finished.
    @Published private(set) var findRevision = 0
    @Published private(set) var allowsRotation = true {
        didSet { view.allowsRotation = allowsRotation }
    }
    private var observer: NSObjectProtocol?
    /// Quarter turns the person added, by page index, on top of the file's own rotation.
    private var added: [Int: Int] = [:]
    private let fileId: String
    private var hasCover = false
    private var showsDownloadPreview = false

    private static let rotationsKey = "viewerPageRotations"

    var hasRotation: Bool { added.values.contains { $0 % 360 != 0 } }

    init(fileId: String) {
        self.fileId = fileId
        let pdfView = LaerPDFView()
        view = pdfView
        markup = ReaderPDFMarkup(view: pdfView)
        citationLinks = ReaderCitationLinks(view: pdfView)
        pdfView.readerCitationLinks = citationLinks
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        // A soft shadow and a 12pt gap separate the pages from the reading surface.
        view.pageShadowsEnabled = true
        view.pageBreakMargins = NSEdgeInsets(top: ReaderFocusChrome.pageBreakMargin, left: 0, bottom: ReaderFocusChrome.pageBreakMargin, right: 0)
        view.minScaleFactor = 0.25
        view.maxScaleFactor = 6
        view.backgroundColor = .clear
        observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePage() }
        }
        pdfView.onRotate = { [weak self] page, all, clockwise in
            guard let self else { return }
            self.rotate(pages: all ? nil : page.map { [$0] }, by: clockwise ? 90 : -90)
        }
        pdfView.onReset = { [weak self] in self?.resetRotation() }
        // Thumbnails draw through the same pages, so they follow the reader once redrawn.
        pdfView.onPageAppearanceChange = { [weak self] in self?.revision += 1 }
        pdfView.hasCustomRotation = { [weak self] in self?.hasRotation == true }
        selectionObserver = NotificationCenter.default.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let selected = self.view.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                if selected != self.hasSelection { self.hasSelection = selected }
            }
        }
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
    }

    /// Opening a large document can take a moment, so it happens away from the main thread.
    func load(_ url: URL) async {
        guard view.document == nil || showsDownloadPreview else { return }
        let box = await Task.detached(priority: .userInitiated) { DocumentBox(LaerPDFDocument(url: url)) }.value
        guard !Task.isCancelled, let document = box.document else { return }
        if showsDownloadPreview, let preview = view.document?.page(at: 0), let first = document.page(at: 0) {
            let scale = view.scaleFactor
            let autoScales = view.autoScales
            keepingPlace(from: preview, to: first, in: document) {
                install(document)
                if !autoScales {
                    view.autoScales = false
                    view.scaleFactor = scale
                }
            }
            showsDownloadPreview = false
            allowsRotation = true
            revision += 1
        } else {
            install(document)
        }
        if pageCount > 0 { Perf.mark("PDF document loaded") }
    }

    func showDownloadPreview(_ data: Data) {
        guard view.document == nil, let document = LaerPDFDocument(data: data), !document.isLocked,
              document.pageCount == 1, document.page(at: 0) != nil else { return }
        showsDownloadPreview = true
        allowsRotation = false
        install(document)
        Perf.mark("PDF first page usable")
    }

    func showPages(from office: some OfficePreviewSource) {
        let installed = view.document as? OfficePreviewDocument
        guard view.document == nil || installed != nil else { return }
        let document = installed ?? OfficePreviewDocument()
        if allowsRotation != office.isFinished { allowsRotation = office.isFinished }

        if installed == nil, office.capturedPages.isEmpty,
           let bytes = office.coverPDF, let page = document.page(from: bytes) {
            document.insert(page, at: 0)
            hasCover = true
        }

        let replacedCover: Bool
        if hasCover, let bytes = office.capturedPages.first, let page = document.page(from: bytes) {
            replaceCover(with: page, in: document)
            hasCover = false
            replacedCover = true
        } else {
            replacedCover = false
        }

        for bytes in office.capturedPages.dropFirst(document.pageCount) {
            guard let page = document.page(from: bytes) else { break }
            if installed != nil { applyRotation(to: page, at: document.pageCount) }
            document.insert(page, at: document.pageCount)
        }

        guard document.pageCount > 0 else { return }
        if installed == nil {
            install(document)
            Perf.mark("office first PDF page usable")
        } else if pageCount != document.pageCount || replacedCover {
            if pageCount != document.pageCount { view.layoutDocumentView() }
            pageCount = document.pageCount
            revision += 1
            if replacedCover { findRevision = revision }
        }
        if office.isFinished, findRevision != revision { findRevision = revision }
    }

    private func replaceCover(with page: PDFPage, in document: PDFDocument) {
        guard let cover = document.page(at: 0) else { return }
        keepingPlace(from: cover, to: page, in: document) {
            document.removePage(at: 0)
            applyRotation(to: page, at: 0)
            document.insert(page, at: 0)
            view.layoutDocumentView()
        }
    }

    /// A stand-in first page gives way to the real one where the reader was, with their selection.
    private func keepingPlace(from old: PDFPage, to new: PDFPage, in document: PDFDocument, _ swap: () -> Void) {
        let viewport = view.currentDestination?.point
        let selected = selection(on: old)
        swap()
        if let viewport { view.go(to: PDFDestination(page: new, at: viewport)) }
        restoreSelection(selected, on: new, in: document)
    }

    private func selection(on page: PDFPage) -> (text: String, ranges: [NSRange])? {
        guard let selection = view.currentSelection, let text = selection.string else { return nil }
        let ranges = (0..<selection.numberOfTextRanges(on: page)).map { selection.range(at: $0, on: page) }
        return (text, ranges)
    }

    private func restoreSelection(_ selected: (text: String, ranges: [NSRange])?, on page: PDFPage, in document: PDFDocument) {
        guard let selected, !selected.ranges.isEmpty else { return }
        let restored = PDFSelection(document: document)
        let pieces = selected.ranges.compactMap { range -> PDFSelection? in
            guard range.location != NSNotFound, NSMaxRange(range) <= page.numberOfCharacters else { return nil }
            return page.selection(for: range)
        }
        restored.add(pieces)
        if restored.string == selected.text {
            view.setCurrentSelection(restored, animate: false)
        }
    }

    private func install(_ document: PDFDocument) {
        view.updatePageAppearance()
        added = Self.savedRotations(for: fileId)
        for index in added.keys where index < document.pageCount {
            if let page = document.page(at: index) { applyRotation(to: page, at: index) }
        }
        view.show(document)
        view.applyContentInsets()
        pageCount = document.pageCount
        // Fit to the panel again now that the page size is known.
        refit()
    }

    private func applyRotation(to page: PDFPage, at index: Int) {
        if let turn = added[index] { page.rotation = Self.normalized(page.rotation + turn) }
    }

    /// Nil pages means every page. The page in view stays in view.
    func rotate(pages: [PDFPage]?, by degrees: Int) {
        guard allowsRotation, let document = view.document else { return }
        let targets = pages ?? (0..<document.pageCount).compactMap { document.page(at: $0) }
        let anchor = view.currentPage
        for page in targets {
            let index = document.index(for: page)
            page.rotation = Self.normalized(page.rotation + degrees)
            added[index] = Self.normalized((added[index] ?? 0) + degrees)
        }
        changed(anchor: anchor)
    }

    /// The Rotate button in the pages panel: the page in view, or every page with Command held.
    func rotateFromButton() {
        let all = NSEvent.modifierFlags.contains(.command)
        rotate(pages: all ? nil : view.currentPage.map { [$0] }, by: 90)
    }

    var pageCountLabel: LocalizedStringKey { pageCount == 1 ? "1 page" : "\(pageCount) pages" }

    func copySlide(to pasteboard: NSPasteboard) -> Bool {
        guard let page = view.currentPage else { return false }
        let image = ReaderPDFPageStyle.originalColors {
            page.thumbnail(of: CGSize(width: 1600, height: 1600), for: view.displayBox)
        }
        pasteboard.clearContents()
        return pasteboard.writeObjects([image])
    }

    func resetRotation() {
        guard allowsRotation, let document = view.document, hasRotation else { return }
        let anchor = view.currentPage
        for (index, turn) in added {
            if let page = document.page(at: index) { page.rotation = Self.normalized(page.rotation - turn) }
        }
        added = [:]
        changed(anchor: anchor)
    }

    private func changed(anchor: PDFPage?) {
        Self.save(added, for: fileId)
        view.layoutDocumentView()
        refit()
        if let anchor { view.go(to: anchor) }
        revision += 1
    }

    func refitKeeping(pageAt index: Int) {
        if view.autoScales { refit() }
        go(toPage: index)
    }

    /// Expanding or restoring the reader makes the viewer bigger or smaller, not the page. While
    /// `autoScales` is on, PDFKit refits to every width change, so the current size is pinned first.
    /// Explicit zoom and rotation turn fitting back on through `refit()`.
    func holdScaleForResize() {
        guard view.document != nil, view.autoScales else { return }
        let scale = view.scaleFactor
        view.autoScales = false
        view.scaleFactor = scale
    }

    private func refit() {
        view.autoScales = false
        view.autoScales = true
    }

    private static func normalized(_ degrees: Int) -> Int { ((degrees % 360) + 360) % 360 }

    private static func savedRotations(for id: String) -> [Int: Int] {
        let all = UserDefaults.standard.dictionary(forKey: rotationsKey) as? [String: [String: Int]] ?? [:]
        return Dictionary((all[id] ?? [:]).compactMap { key, value in Int(key).map { ($0, value) } }) { first, _ in first }
    }

    private static func save(_ rotations: [Int: Int], for id: String) {
        var all = UserDefaults.standard.dictionary(forKey: rotationsKey) as? [String: [String: Int]] ?? [:]
        let kept = rotations.filter { $0.value != 0 }
        all[id] = kept.isEmpty ? nil : Dictionary(uniqueKeysWithValues: kept.map { (String($0.key), $0.value) })
        UserDefaults.standard.set(all, forKey: rotationsKey)
    }

    func go(toPage index: Int?) {
        guard let index, let page = view.document?.page(at: index) else { return }
        view.go(to: page)
    }

    func showSearchMatch(_ text: String?, onPage index: Int) {
        go(toPage: index)
        view.highlightedSelections = nil
        guard let text, !text.isEmpty, let page = view.document?.page(at: index), let contents = page.string else { return }
        let range = (contents as NSString).range(of: text)
        guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= page.numberOfCharacters,
              let selection = page.selection(for: range) else { return }
        selection.color = .systemYellow
        view.highlightedSelections = [selection]
        view.go(to: selection)
    }

    private func updatePage() {
        guard let page = view.currentPage, let document = view.document else { return }
        let index = document.index(for: page)
        if index != pageIndex { pageIndex = index }
    }

    private var outlineCache: (document: ObjectIdentifier, revision: Int, pageCount: Int, entries: [ReaderOutlineEntry])?
    /// How many times the outline has been read from the document.
    private(set) var outlineBuildCount = 0

    /// The outline for the open document, read again only when the document or its pages change.
    var outlineEntries: [ReaderOutlineEntry] {
        guard let document = view.document else { return [] }
        let key = ObjectIdentifier(document)
        if let cache = outlineCache, cache.document == key, cache.revision == revision, cache.pageCount == document.pageCount {
            return cache.entries
        }
        outlineBuildCount += 1
        let entries = ReaderOutlineEntry.entries(in: document)
        outlineCache = (key, revision, document.pageCount, entries)
        return entries
    }
}

private struct PDFPanel: View {
    let url: URL?
    let startPage: Int?
    let pageRequest: UUID?
    let searchMatch: String?
    let isCurrent: Bool
    let office: OfficePDFConverter?
    let firstPDFPage: Data?
    let matchingPages: Set<Int>
    let focusRequest: UUID?
    /// Floating controls over the top of the panel. The pages scroll under them.
    let topInset: CGFloat
    let usesNewUI: Bool
    let showsDrawer: Bool
    @Binding var drawerSection: ReaderDrawerSection
    let citationReadings: [Resource]
    let isSlideDeck: Bool
    let openCitation: (ReaderCitation) -> Void
    let setFindTarget: (ReaderFindTarget?, LaerPDFView?) -> Void
    private let fileId: String
    @StateObject private var controller: PDFController
    @State private var didOpenInitialPage = false
    @State private var hasLoadedPDF = false
    @AppStorage(ReaderPageAppearance.key) private var pageAppearance = ReaderPageAppearance.matchAppearance
    @AppStorage("viewerPagesLocked") private var classicPagesLocked = false
    @AppStorage(ReaderChrome.pagesPinnedKey) private var redesignedPagesPinned = false
    @AppStorage(ReaderPagesSide.preferenceKey) private var redesignedPagesSide: ReaderPagesSide = .trailing
    @State private var isOpen = false
    /// The page ticks show only while the pointer is over the document.
    @State private var isHovering = false
    /// Tracks the panel's width only where the view uses it, so a moving or resizing panel does not
    /// redraw on every frame. The pointer monitor reads the full frame from `monitor.config`.
    @State private var drawerWidth = Self.drawerWidth(panelWidth: 0)
    @State private var resizeWidth: CGFloat = 0
    @State private var monitor = ReaderPagesHover()
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Focus mode closes the gutter, so the pages reach the window's edges as in Preview.
    @Environment(\.readerFocusProgress) private var focusProgress
    @State private var openTask: Task<Void, Never>?
    @State private var closeTask: Task<Void, Never>?
    @State private var resizePage: Int?

    private var pagesSide: ReaderPagesSide { usesNewUI ? redesignedPagesSide : .trailing }

    private var hoverConfig: ReaderPagesHover.Config {
        .init(isCurrent: isCurrent, isLocked: isLocked, showsPages: showsPages, topInset: topInset,
              frame: monitor.config.frame,
              ticks: PageTicksLayout(pageCount: controller.pageCount, currentPage: controller.pageIndex,
                                     matchingPages: matchingPages),
              side: pagesSide, target: usesNewUI ? .ticks : .fullEdge)
    }

    private var isLoading: Bool { url == nil || (office?.isFinished == false) || (office == nil && !hasLoadedPDF) }

    private var isLocked: Bool { usesNewUI ? redesignedPagesPinned : classicPagesLocked }
    /// The new interface has nothing to list until the document has pages.
    private var hasPagesPanel: Bool { !usesNewUI || controller.pageCount > 0 }
    private var showsPages: Bool { hasPagesPanel && (isOpen || showsDrawer) }

    init(url: URL?, fileId: String, startPage: Int?, pageRequest: UUID?, searchMatch: String?, isCurrent: Bool,
         office: OfficePDFConverter?, firstPDFPage: Data?, matchingPages: Set<Int>, focusRequest: UUID?, topInset: CGFloat = 0,
         usesNewUI: Bool, showsDrawer: Bool, drawerSection: Binding<ReaderDrawerSection>,
         citationReadings: [Resource], isSlideDeck: Bool, openCitation: @escaping (ReaderCitation) -> Void,
         setFindTarget: @escaping (ReaderFindTarget?, LaerPDFView?) -> Void) {
        self.url = url
        self.topInset = topInset
        self.usesNewUI = usesNewUI
        self.showsDrawer = showsDrawer
        _drawerSection = drawerSection
        self.fileId = fileId
        self.setFindTarget = setFindTarget
        self.startPage = startPage
        self.pageRequest = pageRequest
        self.citationReadings = citationReadings
        self.isSlideDeck = isSlideDeck
        self.openCitation = openCitation
        self.searchMatch = searchMatch
        self.isCurrent = isCurrent
        self.office = office
        self.firstPDFPage = firstPDFPage
        self.matchingPages = matchingPages
        self.focusRequest = focusRequest
        _controller = StateObject(wrappedValue: PDFController(fileId: fileId))
    }

    var body: some View {
        configuredDocument
            .onAppear {
                startWatching()
                registerController()
            }
            .onDisappear {
                stopWatching()
                setFindTarget(nil, controller.view)
            }
            .onChange(of: url) { registerController() }
            .onChange(of: findTarget, initial: true) { previous, target in setFindTarget(target, previous?.view) }
            .onChange(of: isCurrent) { updateCurrentTab() }
            .onChange(of: hoverConfig, initial: true) { monitor.config = hoverConfig }
            .onChange(of: pagesSide) {
                cancelPendingClose()
                resetPointerTracking()
            }
            .onChange(of: isLocked) { if isLocked { resetPointerTracking() } }
    }

    private var configuredDocument: some View {
        documentLifecycle
            .onChange(of: pageAppearance, initial: true) { controller.view.setPageAppearance(pageAppearance) }
            .onChange(of: isLoading, initial: true) { configureCitations() }
            .onChange(of: citationReadings) { configureCitations() }
            .onChange(of: pageRequest) { reopenInitialPage() }
            .onChange(of: topInset, initial: true) { applyTopInset() }
            .onChange(of: model.readerIsFocused) { applyTopInset() }
            .onReceive(NotificationCenter.default.publisher(for: .PDFViewScaleChanged, object: controller.view)) { _ in
                if model.readerIsFocused { applyTopInset() }
            }
            .onChange(of: controller.markup.isOpen, initial: true) {
                controller.view.bottomContentInset = controller.markup.isOpen ? ReaderChrome.actionHeight + Space.s12 : 0
            }
            .onChange(of: usesNewUI, initial: true) {
                controller.view.usesRedesignedRotationMenu = usesNewUI
                configureMarkup()
                configureCitations()
            }
            .onChange(of: hasLoadedPDF) { configureMarkup() }
    }

    private var documentLifecycle: some View {
        panelLayout
            .task(id: url) {
                controller.view.setPageAppearance(pageAppearance)
                if let firstPDFPage { controller.showDownloadPreview(firstPDFPage) }
                if office != nil {
                    updateOfficePages()
                } else {
                    if let url {
                        await controller.load(url)
                        // A later file in the same panel attaches its annotations to the new download.
                        if !Task.isCancelled { if hasLoadedPDF { configureMarkup() } else { hasLoadedPDF = true } }
                    }
                    // Always land on a page, so the top gutter is the same whether or not a page was asked for.
                    if !didOpenInitialPage { openInitialPage() }
                }
            }
            .onChange(of: office?.capturedPages.count) { updateOfficePages() }
            .onChange(of: office?.isFinished) { updateOfficePages() }
            .onChange(of: office) { previous, current in
                // The finished file takes the same panel. Attach any final pages before releasing their buffers.
                if current == nil, let previous, previous.isFinished {
                    controller.showPages(from: previous)
                    if !didOpenInitialPage { openInitialPage() }
                }
            }
            .onChange(of: startPage) { reopenInitialPage() }
            .onChange(of: searchMatch) { reopenInitialPage() }
            // Focus mode widens the reader as the maximise does; the page keeps its size and place.
            .onChange(of: model.readerIsFocused) { controller.holdScaleForResize() }
            // Keep the starting page through rapid reversals and refit once the viewport settles.
            .onChange(of: model.viewerIsFull) {
                controller.holdScaleForResize()
                beginSettlingPage()
            }
            .task(id: isCurrent && resizePage != nil ? resizeWidth : nil) {
                guard isCurrent, let page = resizePage else { return }
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                resizePage = nil
                controller.refitKeeping(pageAt: page)
            }
    }

    private func beginSettlingPage() {
        guard isCurrent, resizePage == nil else { return }
        resizePage = controller.pageIndex
        resizeWidth = monitor.config.frame.width
    }

    private var panelLayout: some View {
        let leadingExclusion = ReaderResizeHandle.width
        return HStack(spacing: 0) {
            if isLocked && pagesSide == .leading && hasPagesPanel {
                pagesPanel
                    .padding(.top, Space.s8 + topInset)
                    .padding(.bottom, Space.s8)
                    .padding(.trailing, Space.s8)
                    .padding(.leading, max(Space.s8, leadingExclusion))
            }
            ZStack(alignment: pagesSide == .trailing ? .trailing : .leading) {
                PDFContent(view: controller.view, focusRequest: controller.pageCount > 0 ? focusRequest : nil)
                    .modifier(NoTopEdgeFade())
                    // The 12pt gutter is the same on every side in both appearances. Opening always scrolls
                    // to a page (`go(to:)`), which drops the view's own 6pt margin above the first page,
                    // so the top inset is the full 12pt here; the bottom keeps 6pt plus the last page's margin.
                    // Focus mode closes it with the rest of the frame (owner, 10 Dec 2026: Preview has no bars).
                    .padding(.leading, (pagesSide == .leading && !isLocked ? Space.s12 + leadingExclusion : Space.s12) * (1 - focusProgress))
                    .padding(.trailing, Space.s12 * (1 - focusProgress))
                    // With floating controls the view reaches the top edge, and its scroll view keeps their
                    // height plus the same gutter clear above the first page (`topContentInset`).
                    .padding(.top, topInset > 0 ? 0 : Space.s12)
                    .padding(.bottom, Space.s6 * (1 - focusProgress))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !isLocked {
                    HStack(spacing: Space.s4) {
                        if pagesSide == .leading {
                            pageTicks
                            if showsPages { pagesPanel.transition(.opacity) }
                        } else {
                            if showsPages { pagesPanel.transition(.opacity) }
                            pageTicks
                        }
                    }
                    // The ticks sit in the page's own 12pt gutter, clear of the leading resize divider.
                    .padding(.leading, pagesSide == .leading ? leadingExclusion : 0)
                    .padding(.top, Space.s8 + topInset)
                    .padding(.bottom, Space.s8)
                }
            }
            .onHover { hovering in
                isHovering = hovering
                if !hovering { pointerExited() }
            }
            if isLocked && pagesSide == .trailing && hasPagesPanel {
                pagesPanel.padding(Space.s8).padding(.top, topInset)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("viewer.pdf")
        .overlay(alignment: .topTrailing) {
            if !usesNewUI, url == nil || office?.isFinished == false {
                Spinner().padding(Space.s12).padding(.top, topInset)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if usesNewUI, isLoading {
                ReaderLoadingStatus(label: url == nil ? "Downloading file…" : "Preparing preview…")
                    .padding(Space.s12)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .offset(y: Space.s6)))
            } else if startPage != nil, controller.pageCount > 0 {
                Text("Page \(controller.pageIndex + 1) of \(controller.pageCount)")
                    .font(Type.t11)
                    .padding(.horizontal, Space.s8)
                    .padding(.vertical, Space.s4)
                    .newUIGlass(in: Capsule(), liquid: false)
                    .padding(Space.s12)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .offset(y: Space.s6)))
                    .accessibilityIdentifier("viewer.pdf.page")
                    .accessibilityLabel("Page \(controller.pageIndex + 1) of \(controller.pageCount)")
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { noteFrame(proxy.frame(in: .global)) }
                    .onChange(of: proxy.frame(in: .global)) { _, new in noteFrame(new) }
            }
        }
    }

    private func noteFrame(_ frame: CGRect) {
        monitor.config.frame = frame
        let width = Self.drawerWidth(panelWidth: frame.width)
        if drawerWidth != width { drawerWidth = width }
        if isCurrent, resizePage != nil, resizeWidth != frame.width { resizeWidth = frame.width }
    }

    private static func drawerWidth(panelWidth: CGFloat) -> CGFloat { max(124, min(156, panelWidth * 0.42)) }

    private func configureCitations() {
        guard usesNewUI, !isLoading else {
            controller.citationLinks.remove()
            return
        }
        controller.citationLinks.configure(readings: citationReadings, isSlideDeck: isSlideDeck, open: openCitation)
    }

    private func configureMarkup() {
        guard usesNewUI, hasLoadedPDF, office == nil, let url, url.pathExtension.lowercased() == "pdf",
              let item = model.viewerTabs.first(where: { $0.id == fileId }), item.fileURL == url,
              let account = model.snapshots?.accountDirectory,
              let document = controller.view.document, !document.isLocked, document.pageCount > 0 else {
            controller.markup.detach()
            controller.view.readerMarkup = nil
            return
        }
        controller.view.readerMarkup = controller.markup
        controller.markup.attach(source: url, store: ReaderMarkupStore(accountDirectory: account, fileID: fileId))
    }

    private func updateCurrentTab() {
        if isCurrent {
            registerController()
            return
        }
        controller.markup.close()
        resizePage = nil
        resetPointerTracking()
        guard usesNewUI else { return }
        isOpen = false
        cancelPendingClose()
    }

    private var findTarget: ReaderFindTarget? {
        guard isCurrent, controller.pageCount > 0, let document = controller.view.document, !document.isLocked else { return nil }
        return ReaderFindTarget(fileID: fileId, controller: controller, document: document, revision: controller.findRevision)
    }

    private func applyTopInset() {
        // Focus mode starts the first page where Preview's does; the reader's own controls leave a little more.
        // Its first page has no margin above it, so its edge sits exactly where the inset puts it. PDFKit keeps the old
        // margin until it lays the pages out again, and the scroll view's top then stops the page lower than this rest.
        let margin = model.readerIsFocused ? 0 : ReaderFocusChrome.pageBreakMargin
        let margins = NSEdgeInsets(top: margin, left: 0, bottom: ReaderFocusChrome.pageBreakMargin, right: 0)
        if controller.view.pageBreakMargins.top != margins.top || controller.view.pageBreakMargins.bottom != margins.bottom {
            controller.view.pageBreakMargins = margins
            controller.view.layoutDocumentView()
        }
        let lead = model.readerIsFocused ? ReaderFocusChrome.pageInset(atScale: controller.view.scaleFactor) : topInset + Space.s12
        controller.view.topContentInset = topInset > 0 ? lead : 0
        if model.readerIsFocused {
            controller.view.restFirstPage()
            // PDFKit lays the pages out again after a zoom or a resize, once this has run.
            DispatchQueue.main.async { [weak view = controller.view] in view?.restFirstPage() }
        }
    }

    private func registerController() {
        if let url { PDFControllers.register(controller, for: url) }
    }

    private func updateOfficePages() {
        guard let office else { return }
        controller.showPages(from: office)
        if !didOpenInitialPage { openInitialPage() }
    }

    private func reopenInitialPage() {
        didOpenInitialPage = false
        openInitialPage()
    }

    private func openInitialPage() {
        guard (startPage ?? 0) < controller.pageCount else { return }
        controller.showSearchMatch(searchMatch, onPage: startPage ?? 0)
        didOpenInitialPage = true
        // A reader that opens wide (the Home column closed beside it) can finish its first layout with the page
        // 19 pt high; the expand used to be what put it right, so the page jumped. Settle it once as it opens.
        if model.homeColumnIsEmpty { beginSettlingPage() }
    }

    /// The PDF view takes hover events for itself, so the panel listens to pointer moves directly.
    private func startWatching() {
        NSApp.keyWindow?.acceptsMouseMovedEvents = true
        NSApp.mainWindow?.acceptsMouseMovedEvents = true
        guard monitor.token == nil else { return }
        monitor.token = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { event in
            pointerMoved(event)
            return event
        }
    }

    private func stopWatching() {
        if let token = monitor.token { NSEvent.removeMonitor(token) }
        monitor.token = nil
        cancelPendingClose()
        resetPointerTracking()
    }

    private func cancelPendingOpen() {
        openTask?.cancel()
        openTask = nil
    }

    private func cancelPendingClose() {
        closeTask?.cancel()
        closeTask = nil
    }

    /// Forgets the pointer's recent path and any open that was waiting on it.
    private func resetPointerTracking() {
        cancelPendingOpen()
        monitor.reset()
    }

    private func pointerMoved(_ event: NSEvent) {
        guard let window = event.window else { return }
        monitor.lastWindow = window
        let point = CGPoint(x: event.locationInWindow.x, y: window.frame.height - event.locationInWindow.y)
        handleHoverAction(monitor.action(at: point, at: event.timestamp, isOpen: isOpen, closeScheduled: closeTask != nil))
    }

    private func pointerExited() {
        handleHoverAction(monitor.pointerExited(isOpen: isOpen, closeScheduled: closeTask != nil))
    }

    private func handleHoverAction(_ action: ReaderPagesHover.Action) {
        switch action {
        case .none: break
        case .open, .keepOpen:
            cancelPendingOpen()
            cancelPendingClose()
            if !isOpen { withMotion(Motion.fast, reduceMotion: reduceMotion) { isOpen = true } }
        case .scheduleOpen:
            cancelPendingOpen()
            let delay = Duration.seconds(ReaderPagesHover.Thresholds.dwellDelay)
            openTask = Task {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                openTask = nil
                handleHoverAction(monitor.dwellFired(at: currentPointerInWindow(), now: ProcessInfo.processInfo.systemUptime,
                                                     isOpen: isOpen))
            }
        case .cancelOpen:
            cancelPendingOpen()
        case .scheduleClose:
            cancelPendingOpen()
            let delay = Duration.seconds(ReaderPagesHover.Thresholds.closeDelay)
            closeTask = Task {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                withMotion(Motion.fast, reduceMotion: reduceMotion) { isOpen = false }
                closeTask = nil
            }
        }
    }

    private func currentPointerInWindow() -> CGPoint? {
        guard let window = monitor.lastWindow ?? NSApp.keyWindow ?? NSApp.mainWindow, window.isVisible else { return nil }
        let screenPoint = NSEvent.mouseLocation
        guard NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == window.windowNumber else {
            return nil
        }
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let point = CGPoint(x: windowPoint.x, y: window.frame.height - windowPoint.y)
        return CGRect(origin: .zero, size: window.frame.size).contains(point) ? point : nil
    }

    private var pageTicks: some View {
        PageTicks(count: controller.pageCount, current: controller.pageIndex, matchingPages: matchingPages)
            .opacity(isHovering || showsPages || !matchingPages.isEmpty ? 1 : 0)
            .motion(Motion.fast, value: isHovering)
    }

    @ViewBuilder private var pagesPanel: some View {
        if usesNewUI {
            ReaderPageDrawer(controller: controller, section: $drawerSection, pinned: $redesignedPagesPinned,
                             side: $redesignedPagesSide, width: drawerWidth)
        } else {
            classicPagesPanel
        }
    }

    private var classicPagesPanel: some View {
        VStack(spacing: Space.s6) {
            HStack {
                Text(controller.pageCountLabel)
                    .font(Type.t12)
                    .foregroundStyle(Color.textMuted)
                Spacer(minLength: 0)
                IconButton(Symbol.rotate, label: "Rotate page") { controller.rotateFromButton() }
                .help("Rotate page. Hold ⌘ to rotate all pages.")
                .accessibilityHint("Hold Command to rotate all pages")
                .accessibilityIdentifier("viewer.rotate")
                .disabled(!controller.allowsRotation)
                IconButton(isLocked ? "lock" : "lock.open", label: isLocked ? "Unlock pages" : "Lock pages") {
                    classicPagesLocked.toggle()
                    isOpen = false
                }
            }
            .padding(.horizontal, Space.s8)
            .padding(.top, Space.s4)
            ThumbnailContent(pdfView: controller.view, revision: controller.revision)
        }
        .frame(width: 148)
        .background(Color.raised, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
    }
}

/// A short tick per page along the edge, with the current page marked. Hovering opens the pages.
private struct PageTicks: View {
    let count: Int
    let current: Int
    let matchingPages: Set<Int>

    var body: some View {
        let layout = PageTicksLayout(pageCount: count, currentPage: current, matchingPages: matchingPages)
        VStack(spacing: PageTicksLayout.spacing) {
            ForEach(0..<layout.shown, id: \.self) { tick in
                let color = layout.isMatch(tick) ? Color.readerFindMatch : Color.textMuted.opacity(0.5)
                Capsule()
                    .fill(tick == layout.current && !layout.isMatch(tick) ? Color.text : color)
                    .frame(width: layout.width(of: tick), height: layout.height(of: tick))
            }
        }
        .padding(.vertical, PageTicksLayout.railPadding)
        .frame(width: PageTicksLayout.railWidth)
        .contentShape(Rectangle())
        .help("Page \(current + 1) of \(count)")
        .accessibilityElement()
        .accessibilityIdentifier("viewer.pages.ticks")
        .accessibilityLabel("Page \(current + 1) of \(count)")
        .frame(maxHeight: .infinity)
    }
}

/// Newer systems fade a scroll view's top edge under the tab bar, which lays a faint band across the
/// top of the page. The page starts below the bar, so there is nothing to fade.
private struct NoTopEdgeFade: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

@MainActor
private final class ReaderDocumentFocus {
    private var request: UUID?

    func update(_ request: UUID?, for view: NSView, model: AppModel) {
        guard self.request != request else { return }
        self.request = request
        guard let request else { return }
        // SwiftUI attaches the represented view after its first update.
        Task { @MainActor [weak self, weak view, weak model] in
            guard let self, self.request == request else { return }
            self.request = nil
            guard let view, let window = view.window, model?.takeReaderFocusRequest(request) == true else { return }
            if let editor = window.firstResponder as? NSTextView, editor.isEditable { return }
            window.makeFirstResponder(view)
        }
    }
}

private struct PDFContent: NSViewRepresentable {
    @Environment(AppModel.self) private var model
    let view: LaerPDFView
    let focusRequest: UUID?

    func makeCoordinator() -> ReaderDocumentFocus { ReaderDocumentFocus() }
    func makeNSView(context: Context) -> LaerPDFView { view }
    func updateNSView(_ nsView: LaerPDFView, context: Context) {
        let coordinator = context.coordinator
        let model = model
        let request = focusRequest
        nsView.onAttach = { [weak coordinator, weak nsView, weak model] in
            guard let nsView, let model else { return }
            coordinator?.update(request, for: nsView, model: model)
        }
        nsView.onAttach?()
    }
}

struct ThumbnailContent: NSViewRepresentable {
    let pdfView: PDFView
    let revision: Int
    var thumbnailSize = CGSize(width: 116, height: 150)

    final class Coordinator { var revision = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFThumbnailView {
        let view = PDFThumbnailView()
        view.thumbnailSize = thumbnailSize
        view.maximumNumberOfColumns = 1
        view.backgroundColor = .clear
        view.pdfView = pdfView
        Self.selectCurrentPage(of: pdfView)
        return view
    }

    /// PDFThumbnailView highlights a page only when it hears the PDF view change page, so a view attached
    /// while the first page is already showing draws no selection until the first scroll. Telling it once,
    /// after it has laid out, gives the page in view its highlight from the start.
    static func selectCurrentPage(of pdfView: PDFView) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .PDFViewPageChanged, object: pdfView)
        }
    }

    func updateNSView(_ view: PDFThumbnailView, context: Context) {
        // Reattach when the document adds or rotates pages.
        guard context.coordinator.revision != revision else { return }
        context.coordinator.revision = revision
        view.pdfView = nil
        view.pdfView = pdfView
        Self.selectCurrentPage(of: pdfView)
    }
}

private struct QuickLookContent: NSViewRepresentable {
    @Environment(AppModel.self) private var model
    let url: URL
    let focusRequest: UUID?

    func makeCoordinator() -> ReaderDocumentFocus { ReaderDocumentFocus() }
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? URL) != url { view.previewItem = url as NSURL }
        context.coordinator.update(focusRequest, for: view, model: model)
    }
}
