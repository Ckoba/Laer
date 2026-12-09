import AppKit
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

    var body: some View {
        let hasFile = model.viewerItem != nil
        // Toggling the sidebar mid-slide must not reflow the course frame by frame.
        let detailLayoutWidth = sweep.isSliding ? restingDetailWidth ?? sweep.detailWidth : sweep.detailWidth
        GeometryReader { proxy in
            let total = proxy.size.width
            let readerWidth = hasFile ? min(total, sweep.readerWidth) : 0
            let visibleDetailWidth = max(0, total - readerWidth)
            let preservesDetailLayout = hasFile && sweep.progress > 0
            // While the reader grows, the course keeps its split layout and slides out to the left
            // with the reader's edge, behind the sidebar, rather than being covered or reflowed.
            HStack(spacing: 0) {
                detail()
                    .transaction(value: hasFile) { transaction in
                        // Reflow the page together when the reader opens or closes.
                        transaction.animation = nil
                    }
                    .frame(width: preservesDetailLayout ? detailLayoutWidth : visibleDetailWidth, alignment: .topLeading)
                    .frame(width: visibleDetailWidth, alignment: .topTrailing)
                    .clipped()
                    .contentShape(Rectangle())
                    .allowsHitTesting(visibleDetailWidth >= 1)
                    .accessibilityHidden(visibleDetailWidth < 1)
                if hasFile {
                    FileViewerHost(focusesDocument: focusesDocument, onToggleFull: onToggleFull)
                        .frame(width: readerWidth)
                        .background(Color.stage)
                        .overlay(alignment: .leading) {
                            ReaderResizeHandle(total: total, panel: readerWidth, dragStartWidth: $dragStartWidth)
                        }
                        .clipped()
                        .anchorPreference(key: ReaderTitleBarBounds.self, value: .bounds) { [.reader: $0] }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .onChange(of: sweep.detailWidth, initial: true, holdDetailWidth)
        .onChange(of: sweep.isSliding, holdDetailWidth)
    }

    private func holdDetailWidth() {
        if !sweep.isSliding { restingDetailWidth = sweep.detailWidth }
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

    var isSliding: Bool { progress > 0 && progress < 1 }
    private var splitWidth: CGFloat { max(0, windowWidth - sidebarWidth) }
    private var splitReaderWidth: CGFloat { Self.splitReaderWidth(in: splitWidth, preferred: preferredReaderWidth) }
    var detailWidth: CGFloat { splitWidth - splitReaderWidth }
    var readerWidth: CGFloat {
        splitReaderWidth + (splitWidth - splitReaderWidth) * progress
    }

    /// The sidebar can animate independently of the reader.
    func matchingSidebar(_ width: CGFloat) -> Self {
        var layout = self
        layout.sidebarWidth = width
        return layout
    }

    private static func splitReaderWidth(in total: CGFloat, preferred: CGFloat?) -> CGFloat {
        let minimum = min(minimumReaderWidth, total)
        let maximum = max(minimum, total - snapToFull)
        return min(max(preferred ?? total * 0.62, minimum), maximum)
    }
}

/// The divider on the reader's leading edge. It owns its hover state, so hovering it redraws only the handle.
private struct ReaderResizeHandle: View {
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
            .frame(width: 10)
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
            // For Close Tab and Show Previous or Next Tab, in this window only.
            .fileTabActions(
                isActive: model.viewerItem != nil,
                hasOthers: model.viewerTabs.count > 1,
                close: { if let item = model.viewerItem { model.closeTab(item) } },
                previous: { model.showTab(offset: -1) },
                next: { model.showTab(offset: 1) }
            )
    }

    private var readerWithFind: some View {
        readerLayout
            .background { ReaderPaneProbe(handoff: focusHandoff) }
            .onChange(of: model.viewerIsFull) { _, full in
                if full { focusHandoff.maximise(document: activeFindTarget?.view) } else { focusHandoff.restore() }
            }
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
        let showsActions = usesNewUI && showsReaderControls && current
        return FileContent(item: item, isCurrent: current, usesNewUI: usesNewUI,
                           showsDrawer: current && showsDrawer, drawerSection: $drawerSection,
                           topInset: showsActions || reading ? ReaderChrome.chromeHeight : 0,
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
                if reading {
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
                .padding(.top, usesNewUI && !showsReaderControls ? Space.s4 : ReaderChrome.findTop)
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
            readerAction(Symbol.search, label: "Find in document", help: "Find in document (⌘F)", selected: find.isOpen) {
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
    let item: ViewerItem
    let compact: Bool
    let canCloseLast: Bool
    @State private var isHovering = false
    @State private var showsInfo = false
    @State private var hoverTask: Task<Void, Never>?

    private var isCurrent: Bool { item.id == model.viewerItem?.id }
    private var canClose: Bool { canCloseLast || model.viewerTabs.count > 1 }

    var body: some View {
        Button { model.viewerItem = item } label: {
            HStack(spacing: compact ? Space.s4 : Space.s6) {
                if !compact {
                    Image(systemName: item.isNewTab ? Symbol.newTab
                          : item.websiteURL != nil ? Symbol.open : Symbol.file(extension: (item.title as NSString).pathExtension))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.textMuted)
                }
                Text(item.title)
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

/// Everything except Close lives here.
struct FileMenu: View {
    @Environment(AppModel.self) private var model
    @AppStorage(LaerScenePreferences.showsReaderControlsKey) private var showsReaderControls = true
    let item: ViewerItem
    let onToggleFull: () -> Void
    let usesNewUI: Bool
    let controller: PDFController?
    @Environment(\.openURL) private var openURL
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
        if let websiteURL {
            Divider()
            Button { openURL(websiteURL) } label: { Label("Open on Website", systemImage: Symbol.open) }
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

    /// Saved files have opaque names on disk. Anything leaving the app gets its real name.
    static func namedCopy(of source: URL, title: String) -> URL? {
        guard let caches = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return nil }
        let folder = caches.appending(path: "NamedFiles", directoryHint: .isDirectory)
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
                    QuickLookContent(url: displayURL, focusRequest: focusRequest)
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
        let focus = NewUITokens.FocusAppearance(ink: ink, fill: ink.opacity(0.18), pressedFill: ink.opacity(0.24))
        return NewHomeButton(radius: 16, focusAppearance: focus, action: { openURL(url) }) {
            Label("Open on Website", systemImage: Symbol.open)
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

    /// PDFView's own scroll view; the pages and the scroller live in it.
    var documentScrollView: NSScrollView? { subviews.lazy.compactMap { $0 as? NSScrollView }.first }

    func applyContentInsets() {
        guard let scroll = documentScrollView else { return }
        scroll.automaticallyAdjustsContentInsets = false
        let insets = NSEdgeInsets(top: topContentInset, left: 0, bottom: bottomContentInset, right: 0)
        let current = scroll.contentInsets
        if current.top != insets.top || current.left != 0 || current.bottom != insets.bottom || current.right != 0 {
            scroll.contentInsets = insets
        }
    }

    /// PDFKit measures the top inset in unscaled points when it scrolls a page to the top, so a zoomed page
    /// can land short of it, under the floating controls. Scroll the rest of the way.
    override func go(to page: PDFPage) {
        super.go(to: page)
        guard topContentInset > 0, let clip = documentScrollView?.contentView, let documentView else { return }
        let rect = convert(page.bounds(for: .cropBox), from: page)
        let shortfall = topContentInset - (isFlipped ? rect.minY : bounds.height - rect.maxY)
        guard shortfall > 0.5 else { return }
        // The clip view's bounds are scaled by the zoom, so measure the shortfall in them.
        let scale = clip.convert(CGSize(width: 0, height: 1), from: self).height
        let delta = abs(scale) * shortfall
        var origin = clip.bounds.origin
        origin.y += documentView.isFlipped ? -delta : delta
        clip.scroll(to: origin)
        documentScrollView?.reflectScrolledClipView(clip)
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
        findMarks.show(passive)
        currentFindMark.show(current)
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

    isolated deinit { stopTrackingOverlayScroll() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onAttach?() }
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

private final class OfficePreviewDocument: PDFDocument {
    // An imported page loses its backing Core Graphics document when the source is released.
    // PDFKit's accessibility queries need that backing document for as long as the preview lives.
    private var pageSources: [CGPDFDocument] = []

    func page(from bytes: Data) -> PDFPage? {
        guard let source = PDFDocument(data: bytes), let backing = source.documentRef,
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
        view.pageBreakMargins = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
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
        let box = await Task.detached(priority: .userInitiated) { DocumentBox(PDFDocument(url: url)) }.value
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
        guard view.document == nil, let document = PDFDocument(data: data), !document.isLocked,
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
        added = Self.savedRotations(for: fileId)
        for index in added.keys where index < document.pageCount {
            if let page = document.page(at: index) { applyRotation(to: page, at: index) }
        }
        view.document = document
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
        let image = page.thumbnail(of: CGSize(width: 1600, height: 1600), for: view.displayBox)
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

/// Decides what the Pages strip does for a pointer position. The pointer monitor outlives the view
/// values that installed it, so the live state lives here and the view refreshes it on every change.
@MainActor
final class ReaderPagesHover {
    struct Config: Equatable {
        var isCurrent = false
        var isLocked = false
        var showsPages = false
        var topInset: CGFloat = 0
        var frame: CGRect = .zero
    }

    enum Action: Equatable { case none, open, keepOpen, scheduleClose }

    static let closedRegion: CGFloat = 26
    static let openRegion: CGFloat = 184

    var config = Config()
    var token: Any?

    /// `point` is in the window's top-left space, like `config.frame`.
    func action(at point: CGPoint, isOpen: Bool, closeScheduled: Bool) -> Action {
        guard config.isCurrent, !config.isLocked else { return .none }
        let width = config.showsPages ? Self.openRegion : Self.closedRegion
        let region = CGRect(x: config.frame.maxX - width, y: config.frame.minY + config.topInset,
                            width: width, height: max(0, config.frame.height - config.topInset))
        if region.contains(point) { return isOpen ? .keepOpen : .open }
        return isOpen && !closeScheduled ? .scheduleClose : .none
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
    @AppStorage("viewerPagesLocked") private var classicPagesLocked = false
    @AppStorage(ReaderChrome.pagesPinnedKey) private var redesignedPagesPinned = false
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
    @State private var closeTask: Task<Void, Never>?
    @State private var resizePage: Int?

    private var hoverConfig: ReaderPagesHover.Config {
        .init(isCurrent: isCurrent, isLocked: isLocked, showsPages: showsPages, topInset: topInset,
              frame: monitor.config.frame)
    }

    private var isLoading: Bool { url == nil || (office?.isFinished == false) || (office == nil && !hasLoadedPDF) }

    private var isLocked: Bool { usesNewUI ? redesignedPagesPinned : classicPagesLocked }
    private var showsPages: Bool { (!usesNewUI || controller.pageCount > 0) && (isOpen || showsDrawer) }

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
    }

    private var configuredDocument: some View {
        documentLifecycle
            .onChange(of: isLoading, initial: true) { configureCitations() }
            .onChange(of: citationReadings) { configureCitations() }
            .onChange(of: pageRequest) { reopenInitialPage() }
            .onChange(of: topInset, initial: true) { applyTopInset() }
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
            // Keep the starting page through rapid reversals and refit once the viewport settles.
            .onChange(of: model.viewerIsFull) {
                controller.holdScaleForResize()
                if isCurrent, resizePage == nil {
                    resizePage = controller.pageIndex
                    resizeWidth = monitor.config.frame.width
                }
            }
            .task(id: isCurrent && resizePage != nil ? resizeWidth : nil) {
                guard isCurrent, let page = resizePage else { return }
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                resizePage = nil
                controller.refitKeeping(pageAt: page)
            }
    }

    private var panelLayout: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .trailing) {
                PDFContent(view: controller.view, focusRequest: controller.pageCount > 0 ? focusRequest : nil)
                    .modifier(NoTopEdgeFade())
                    // The 12pt gutter is the same on every side in both appearances. Opening always scrolls
                    // to a page (`go(to:)`), which drops the view's own 6pt margin above the first page,
                    // so the top inset is the full 12pt here; the bottom keeps 6pt plus the last page's margin.
                    .padding(.horizontal, Space.s12)
                    // With floating controls the view reaches the top edge, and its scroll view keeps their
                    // height plus the same gutter clear above the first page (`topContentInset`).
                    .padding(.top, topInset > 0 ? 0 : Space.s12)
                    .padding(.bottom, Space.s6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !isLocked {
                    HStack(spacing: Space.s4) {
                        if showsPages { pagesPanel.transition(.opacity) }
                        PageTicks(count: controller.pageCount, current: controller.pageIndex, matchingPages: matchingPages)
                            .opacity(isHovering || showsPages || !matchingPages.isEmpty ? 1 : 0)
                            .motion(Motion.fast, value: isHovering)
                    }
                    // The ticks sit in the page's own 12pt gutter, so nothing is drawn over the page.
                    .padding(.top, Space.s8 + topInset)
                    .padding(.bottom, Space.s8)
                }
            }
            .onHover { isHovering = $0 }
            if isLocked && (!usesNewUI || controller.pageCount > 0) {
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
                    .background(.regularMaterial, in: Capsule())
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
        guard usesNewUI else { return }
        isOpen = false
        closeTask?.cancel()
        closeTask = nil
    }

    private var findTarget: ReaderFindTarget? {
        guard isCurrent, controller.pageCount > 0, let document = controller.view.document, !document.isLocked else { return nil }
        return ReaderFindTarget(fileID: fileId, controller: controller, document: document, revision: controller.findRevision)
    }

    private func applyTopInset() {
        controller.view.topContentInset = topInset > 0 ? topInset + Space.s12 : 0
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
    }

    private func pointerMoved(_ event: NSEvent) {
        guard let window = event.window else { return }
        let point = CGPoint(x: event.locationInWindow.x, y: window.frame.height - event.locationInWindow.y)
        switch monitor.action(at: point, isOpen: isOpen, closeScheduled: closeTask != nil) {
        case .none: break
        case .open, .keepOpen:
            closeTask?.cancel()
            closeTask = nil
            if !isOpen { withMotion(Motion.fast, reduceMotion: reduceMotion) { isOpen = true } }
        case .scheduleClose:
            closeTask = Task {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                withMotion(Motion.fast, reduceMotion: reduceMotion) { isOpen = false }
                closeTask = nil
            }
        }
    }

    @ViewBuilder private var pagesPanel: some View {
        if usesNewUI {
            ReaderPageDrawer(controller: controller, section: $drawerSection, pinned: $redesignedPagesPinned,
                             width: drawerWidth)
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
    private let maxTicks = 30

    var body: some View {
        let shown = min(count, maxTicks)
        let marked = count > 0 ? current * shown / max(count, 1) : 0
        let matches = Set(matchingPages.map { $0 * shown / max(count, 1) })
        VStack(spacing: 5) {
            ForEach(0..<shown, id: \.self) { tick in
                let color = matches.contains(tick) ? Color.readerFindMatch : Color.textMuted.opacity(0.5)
                Capsule()
                    .fill(tick == marked && !matches.contains(tick) ? Color.text : color)
                    .frame(width: tick == marked ? 10 : 6, height: matches.contains(tick) ? 3 : (tick == marked ? 2 : 1))
            }
        }
        .padding(.vertical, Space.s8)
        .frame(width: Space.s12)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .help("Page \(current + 1) of \(count)")
        .accessibilityElement()
        .accessibilityLabel("Page \(current + 1) of \(count)")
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
        return view
    }

    func updateNSView(_ view: PDFThumbnailView, context: Context) {
        // Reattach when the document adds or rotates pages.
        guard context.coordinator.revision != revision else { return }
        context.coordinator.revision = revision
        view.pdfView = nil
        view.pdfView = pdfView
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
