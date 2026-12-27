import AppKit
import LaerCore
import PDFKit
import Quartz
import SwiftUI

struct PDFPanel: View {
    let url: URL?
    let startPage: Int?
    let pageRequest: UUID?
    let searchMatch: String?
    let isCurrent: Bool
    let isVisible: Bool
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
    let setFindTarget: (ReaderFindTarget?, UUID) -> Void
    private let fileId: String
    private let externalController: PDFController?
    private let onDetachHoldingKeys: ((NSWindow?) -> Void)?
    private let onAttachToWindow: ((LaerPDFView) -> Void)?

    init(url: URL?, fileId: String, startPage: Int?, pageRequest: UUID?, searchMatch: String?, isCurrent: Bool, isVisible: Bool,
         office: OfficePDFConverter?, firstPDFPage: Data?, matchingPages: Set<Int>, focusRequest: UUID?, topInset: CGFloat = 0,
         usesNewUI: Bool, showsDrawer: Bool, drawerSection: Binding<ReaderDrawerSection>,
         citationReadings: [Resource], isSlideDeck: Bool,
         controller: PDFController? = nil,
         onDetachHoldingKeys: ((NSWindow?) -> Void)? = nil,
         onAttachToWindow: ((LaerPDFView) -> Void)? = nil,
         openCitation: @escaping (ReaderCitation) -> Void,
         setFindTarget: @escaping (ReaderFindTarget?, UUID) -> Void) {
        self.url = url
        self.topInset = topInset
        self.usesNewUI = usesNewUI
        self.showsDrawer = showsDrawer
        _drawerSection = drawerSection
        self.fileId = fileId
        self.externalController = controller
        self.onDetachHoldingKeys = onDetachHoldingKeys
        self.onAttachToWindow = onAttachToWindow
        self.setFindTarget = setFindTarget
        self.startPage = startPage
        self.pageRequest = pageRequest
        self.citationReadings = citationReadings
        self.isSlideDeck = isSlideDeck
        self.openCitation = openCitation
        self.searchMatch = searchMatch
        self.isCurrent = isCurrent
        self.isVisible = isVisible
        self.office = office
        self.firstPDFPage = firstPDFPage
        self.matchingPages = matchingPages
        self.focusRequest = focusRequest
    }

    var body: some View {
        if let externalController {
            PDFPanelBody(
                url: url, fileId: fileId, startPage: startPage, pageRequest: pageRequest, searchMatch: searchMatch,
                isCurrent: isCurrent, isVisible: isVisible, office: office, firstPDFPage: firstPDFPage,
                matchingPages: matchingPages, focusRequest: focusRequest, topInset: topInset, usesNewUI: usesNewUI,
                showsDrawer: showsDrawer, drawerSection: $drawerSection, citationReadings: citationReadings,
                isSlideDeck: isSlideDeck, controller: externalController,
                onDetachHoldingKeys: onDetachHoldingKeys, onAttachToWindow: onAttachToWindow,
                openCitation: openCitation, setFindTarget: setFindTarget
            )
        } else {
            OwnedPDFPanel(
                url: url, fileId: fileId, startPage: startPage, pageRequest: pageRequest, searchMatch: searchMatch,
                isCurrent: isCurrent, isVisible: isVisible, office: office, firstPDFPage: firstPDFPage,
                matchingPages: matchingPages, focusRequest: focusRequest, topInset: topInset, usesNewUI: usesNewUI,
                showsDrawer: showsDrawer, drawerSection: $drawerSection, citationReadings: citationReadings,
                isSlideDeck: isSlideDeck,
                onDetachHoldingKeys: onDetachHoldingKeys, onAttachToWindow: onAttachToWindow,
                openCitation: openCitation, setFindTarget: setFindTarget
            )
        }
    }
}

private struct OwnedPDFPanel: View {
    let url: URL?
    let fileId: String
    let startPage: Int?
    let pageRequest: UUID?
    let searchMatch: String?
    let isCurrent: Bool
    let isVisible: Bool
    let office: OfficePDFConverter?
    let firstPDFPage: Data?
    let matchingPages: Set<Int>
    let focusRequest: UUID?
    let topInset: CGFloat
    let usesNewUI: Bool
    let showsDrawer: Bool
    @Binding var drawerSection: ReaderDrawerSection
    let citationReadings: [Resource]
    let isSlideDeck: Bool
    let onDetachHoldingKeys: ((NSWindow?) -> Void)?
    let onAttachToWindow: ((LaerPDFView) -> Void)?
    let openCitation: (ReaderCitation) -> Void
    let setFindTarget: (ReaderFindTarget?, UUID) -> Void
    @StateObject private var controller: PDFController

    init(url: URL?, fileId: String, startPage: Int?, pageRequest: UUID?, searchMatch: String?, isCurrent: Bool, isVisible: Bool,
         office: OfficePDFConverter?, firstPDFPage: Data?, matchingPages: Set<Int>, focusRequest: UUID?, topInset: CGFloat,
         usesNewUI: Bool, showsDrawer: Bool, drawerSection: Binding<ReaderDrawerSection>,
         citationReadings: [Resource], isSlideDeck: Bool,
         onDetachHoldingKeys: ((NSWindow?) -> Void)?,
         onAttachToWindow: ((LaerPDFView) -> Void)?,
         openCitation: @escaping (ReaderCitation) -> Void,
         setFindTarget: @escaping (ReaderFindTarget?, UUID) -> Void) {
        self.url = url
        self.fileId = fileId
        self.startPage = startPage
        self.pageRequest = pageRequest
        self.searchMatch = searchMatch
        self.isCurrent = isCurrent
        self.isVisible = isVisible
        self.office = office
        self.firstPDFPage = firstPDFPage
        self.matchingPages = matchingPages
        self.focusRequest = focusRequest
        self.topInset = topInset
        self.usesNewUI = usesNewUI
        self.showsDrawer = showsDrawer
        _drawerSection = drawerSection
        self.citationReadings = citationReadings
        self.isSlideDeck = isSlideDeck
        self.onDetachHoldingKeys = onDetachHoldingKeys
        self.onAttachToWindow = onAttachToWindow
        self.openCitation = openCitation
        self.setFindTarget = setFindTarget
        _controller = StateObject(wrappedValue: PDFController(fileId: fileId))
    }

    var body: some View {
        PDFPanelBody(
            url: url, fileId: fileId, startPage: startPage, pageRequest: pageRequest, searchMatch: searchMatch,
            isCurrent: isCurrent, isVisible: isVisible, office: office, firstPDFPage: firstPDFPage,
            matchingPages: matchingPages, focusRequest: focusRequest, topInset: topInset, usesNewUI: usesNewUI,
            showsDrawer: showsDrawer, drawerSection: $drawerSection, citationReadings: citationReadings,
            isSlideDeck: isSlideDeck, controller: controller,
            onDetachHoldingKeys: onDetachHoldingKeys, onAttachToWindow: onAttachToWindow,
            openCitation: openCitation, setFindTarget: setFindTarget
        )
    }
}

private struct PDFPanelBody: View {
    let url: URL?
    let fileId: String
    let startPage: Int?
    let pageRequest: UUID?
    let searchMatch: String?
    let isCurrent: Bool
    let isVisible: Bool
    let office: OfficePDFConverter?
    let firstPDFPage: Data?
    let matchingPages: Set<Int>
    let focusRequest: UUID?
    let topInset: CGFloat
    let usesNewUI: Bool
    let showsDrawer: Bool
    @Binding var drawerSection: ReaderDrawerSection
    let citationReadings: [Resource]
    let isSlideDeck: Bool
    @ObservedObject var controller: PDFController
    let onDetachHoldingKeys: ((NSWindow?) -> Void)?
    let onAttachToWindow: ((LaerPDFView) -> Void)?
    let openCitation: (ReaderCitation) -> Void
    let setFindTarget: (ReaderFindTarget?, UUID) -> Void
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
    /// Names this panel to the reader, which may already show the next one on the same view.
    @State private var panel = UUID()
    @State private var openTask: Task<Void, Never>?
    @State private var closeTask: Task<Void, Never>?
    @State private var resizePage: Int?
    @State private var showsPageLabel = false
    @State private var pageChangeTick = 0

    private var pagesSide: ReaderPagesSide { usesNewUI ? redesignedPagesSide : .trailing }

    private var hoverConfig: ReaderPagesHover.Config {
        .init(isCurrent: isCurrent, isLocked: isLocked, showsPages: showsPages, topInset: topInset,
              frame: monitor.config.frame,
              ticks: PageTicksLayout(pageCount: controller.pageCount, currentPage: controller.pageIndex,
                                     matchingPages: matchingPages),
              side: pagesSide, target: usesNewUI ? .ticks : .fullEdge)
    }

    private var isLoading: Bool { url == nil || (office?.isFinished == false) || (office == nil && !controller.hasLoadedPDF) }

    private var isLocked: Bool { usesNewUI ? redesignedPagesPinned : classicPagesLocked }
    /// The new interface has nothing to list until the document has pages.
    private var hasPagesPanel: Bool { !usesNewUI || controller.pageCount > 0 }
    private var showsPages: Bool { hasPagesPanel && (isOpen || showsDrawer) }

    var body: some View {
        configuredDocument
            .onAppear {
                // Leaving cleared it, and a panel that comes back unchanged sees no new target.
                setFindTarget(findTarget, panel)
                startWatching()
                registerController()
                controller.view.setPageAppearance(pageAppearance)
                let detachKeys = onDetachHoldingKeys
                let activeController = controller
                activeController.view.onWillDetach = { [weak activeController] in
                    guard let activeController else { return }
                    activeController.saveViewport()
                    if activeController.view.holdsKeys { detachKeys?(activeController.view.window) }
                }
                activeController.view.onFirstLayoutInWindow = { [weak activeController] in
                    activeController?.restoreViewportIfNeeded()
                }
                if activeController.view.isInTab {
                    activeController.restoreViewportIfNeeded()
                    onAttachToWindow?(activeController.view)
                }
            }
            .onDisappear {
                controller.saveViewport()
                // Hidden before the reader had narrowed again.
                if !model.viewerIsFull, !model.readerIsFocused { controller.releaseHiddenFit() }
                controller.markup.close()
                stopWatching()
                setFindTarget(nil, panel)
            }
            .onChange(of: url) { registerController() }
            .onChange(of: findTarget, initial: true) { _, target in setFindTarget(target, panel) }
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
                // In a pinch the inset has followed the zoom, and the page stays where the pinch left it.
                if model.readerIsFocused, !controller.view.isPinching { applyTopInset() }
            }
            .onChange(of: controller.markup.isOpen, initial: true) {
                controller.view.bottomContentInset = controller.markup.isOpen ? ReaderChrome.actionHeight + Space.s12 : 0
            }
            .onChange(of: usesNewUI, initial: true) {
                controller.view.usesRedesignedRotationMenu = usesNewUI
                configureMarkup()
                configureCitations()
            }
            .onChange(of: controller.hasLoadedPDF) { configureMarkup() }
            .onChange(of: controller.pageIndex) {
                notePage()
                if isVisible, !isLoading, controller.pageIndex > 0 || controller.hasLeftFirstPage {
                    controller.hasLeftFirstPage = true
                    pageChangeTick += 1
                }
            }
            // The page a file opened on, or was scrolled to while it was still arriving.
            .onChange(of: isLoading) { if controller.pageIndex > 0 || startPage == 0 { notePage() } }
            // The page's number shows while moving through the pages, then leaves the page alone.
            .task(id: pageChangeTick) {
                guard pageChangeTick > 0, isVisible, !isLoading else { return }
                if !showsPageLabel {
                    NewHomeInput.animate(reduceMotion ? nil : Motion.base) { showsPageLabel = true }
                }
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                NewHomeInput.animate(reduceMotion ? nil : Motion.base) { showsPageLabel = false }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                controller.markup.commitNote()
            }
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
                        // The controller outlives this panel, and may already be on the page a newer one asked for.
                        guard !Task.isCancelled else { return }
                        // A later file in the same panel attaches its annotations to the new download.
                        if controller.hasLoadedPDF { configureMarkup() } else { controller.hasLoadedPDF = true }
                    }
                    // Always land on a page, so the top gutter is the same whether or not a page was asked for.
                    openInitialPageIfNeeded()
                }
            }
            .onChange(of: office?.capturedPages.count) { updateOfficePages() }
            .onChange(of: office?.isFinished) { updateOfficePages() }
            .onChange(of: office) { previous, current in
                // The finished file takes the same panel. Attach any final pages before releasing their buffers.
                if current == nil, let previous, previous.isFinished {
                    controller.showPages(from: previous)
                    openInitialPageIfNeeded()
                }
            }
            .onChange(of: startPage) { reopenInitialPage() }
            .onChange(of: searchMatch) { reopenInitialPage() }
            // Keep the starting page through rapid reversals and refit once the viewport settles.
            .onChange(of: model.viewerIsFull) { beginSettlingPage() }
            .task(id: isCurrent && resizePage != nil ? resizeWidth : nil) {
                guard isCurrent, let page = resizePage else { return }
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                resizePage = nil
                controller.refitKeeping(pageAt: page)
            }
    }

    /// Pages still arriving from a download or a conversion are no place the student stopped at.
    private func notePage() {
        guard isVisible, !isLoading, office == nil else { return }
        model.noteReaderPage(fileId, page: controller.pageIndex, of: controller.pageCount)
    }

    private func beginSettlingPage() {
        guard isCurrent, resizePage == nil else { return }
        resizePage = controller.pageIndex
        resizeWidth = monitor.config.frame.width
    }

    private var panelLayout: some View {
        let leadingExclusion = ReaderResizeHandle.width
        // Focus mode closes the gutter, so the pages reach the window's edges as in Preview.
        let gutter: CGFloat = model.readerIsFocused ? 0 : 1
        let pageTop = topInset > 0 ? topInset + Space.s12 : 0
        return HStack(spacing: 0) {
            if isLocked && pagesSide == .leading && hasPagesPanel {
                pagesPanel
                    .padding(.top, Space.s8 + topInset)
                    .padding(.bottom, Space.s8)
                    .padding(.trailing, Space.s8)
                    .padding(.leading, max(Space.s8, leadingExclusion))
                    .followsReaderEdge(.leading)
            }
            ZStack(alignment: pagesSide == .trailing ? .trailing : .leading) {
                SlidingPDFContent(view: controller.view, top: pageTop, focusRequest: controller.pageCount > 0 ? focusRequest : nil,
                           onAttachToWindow: onAttachToWindow)
                    .modifier(NoTopEdgeFade())
                    // The 12pt gutter is the same on every side in both appearances. Opening always scrolls
                    // to a page (`go(to:)`), which drops the view's own 6pt margin above the first page,
                    // so the top inset is the full 12pt here; the bottom keeps 6pt plus the last page's margin.
                    // Focus mode closes it with the rest of the frame (owner, 10 Dec 2026: Preview has no bars).
                    .padding(.leading, (pagesSide == .leading && !isLocked ? Space.s12 + leadingExclusion : Space.s12) * gutter)
                    .padding(.trailing, Space.s12 * gutter)
                    // With floating controls the view reaches the top edge, and its scroll view keeps their
                    // height plus the same gutter clear above the first page (`topContentInset`).
                    .padding(.top, topInset > 0 ? 0 : Space.s12)
                    .padding(.bottom, Space.s6 * gutter)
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
                    .followsReaderEdge(pagesSide == .leading ? .leading : .trailing)
                }
            }
            .onHover { hovering in
                isHovering = hovering
                if !hovering { pointerExited() }
            }
            if isLocked && pagesSide == .trailing && hasPagesPanel {
                pagesPanel.padding(Space.s8).padding(.top, topInset).followsReaderEdge(.trailing)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("viewer.pdf")
        .overlay { if controller.loadFailed { damagedFile } }
        .overlay(alignment: .topTrailing) {
            if !usesNewUI, url == nil || office?.isFinished == false {
                Spinner().padding(Space.s12).padding(.top, topInset)
            }
        }
        .overlay(alignment: .bottomLeading) {
            Group { if usesNewUI, isLoading {
                ReaderLoadingStatus(label: url == nil ? "Downloading file…" : "Preparing preview…")
                    .padding(Space.s12)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .offset(y: Space.s6)))
            } else if showsPageLabel, controller.pageCount > 1 {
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
            } }
            .followsReaderEdge(.leading)
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { noteFrame(proxy.frame(in: .global)) }
                    .onChange(of: proxy.frame(in: .global)) { _, new in noteFrame(new) }
            }
        }
    }

    private var damagedFile: some View {
        VStack(spacing: Space.s12) {
            VStack(spacing: Space.s4) {
                Text("This PDF can’t be opened").foregroundStyle(Color.text)
                Text("The saved copy may be damaged.").foregroundStyle(Color.textMuted)
            }
            .font(Type.t13)
            if let resource = model.studyOpens.last(where: { $0.id == fileId })?.resource {
                ReaderSolidButton(title: "Download Again", symbol: Symbol.save) {
                    Task { await model.download(resource, replaceExisting: true) }
                }
            }
        }
        .frame(maxWidth: 360)
        .padding(Space.s24)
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
        // Slides and documents take marks on their converted PDF, whose pages stay as the file's own.
        guard usesNewUI, controller.hasLoadedPDF, office == nil, let url, url.pathExtension.lowercased() == "pdf",
              let item = model.viewerTabs.first(where: { $0.id == fileId }), model.shownURL(for: item) == url,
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
        return ReaderFindTarget(fileID: fileId, controller: controller, document: document, revision: controller.findRevision, panel: panel)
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
        controller.view.topInsetAtScale = topInset > 0 && model.readerIsFocused ? ReaderFocusChrome.pageInset(atScale:) : nil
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
        openInitialPageIfNeeded()
    }

    private var currentPageRequest: PDFController.AppliedPageRequest {
        .init(startPage: startPage, pageRequest: pageRequest, searchMatch: searchMatch)
    }

    private func openInitialPageIfNeeded() {
        if !controller.hasOpenedInitialPage || controller.appliedPageRequest != currentPageRequest {
            openInitialPage()
        }
    }

    private func reopenInitialPage() {
        controller.hasOpenedInitialPage = false
        openInitialPage()
    }

    private func openInitialPage() {
        guard (startPage ?? 0) < controller.pageCount else { return }
        controller.clearSavedViewport()
        controller.showSearchMatch(searchMatch, onPage: startPage ?? 0)
        controller.hasOpenedInitialPage = true
        controller.appliedPageRequest = currentPageRequest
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
        // The monitor hears the moves in every Laer window.
        guard let window = event.window, window === controller.view.window else { return }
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
        guard let window = controller.view.window, window.isVisible else { return nil }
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
final class ReaderDocumentFocus {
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

/// Isolates `LaerPDFView`'s internal `NSScrollView` / `PDFDocumentView` constraint updates from
/// SwiftUI's `NSHostingView`. When `PDFDocumentView` adds or recycles `PDFPageView`s during scroll,
/// AppKit's `setNeedsUpdateConstraints:` walks `_informContainerThatSubviewsNeedUpdateConstraints`
/// up to SwiftUI's `_NSConstraintBasedLayoutHostingView`, invalidating `NSHostingView` and
/// re-running every nested `GeometryReader` in `MainView`. Stopping propagation at this boundary
/// and flushing `pdfView.updateConstraintsForSubtreeIfNeeded()` inside `layout()` keeps PDFKit's
/// internal constraints intact with zero SwiftUI layout passes.
@MainActor
private final class PDFContentContainer: NSView {
    let pdfView: LaerPDFView
    private var followedSlide: SidebarSlide?
    /// Draws the current sample again at the size a layout gave.
    var redraw: (() -> Void)?
    private var cover: (narrowing: CGFloat, top: CGFloat)?
    private var coverEnd: Task<Void, Never>?
    private var subviewsNeedConstraintUpdate = false

    private static let informConstraintsSelector = NSSelectorFromString("_informContainerThatSubviewsNeedUpdateConstraints")

    private static let isolatesConstraintUpdates: Bool = {
        guard let ours = class_getInstanceMethod(PDFContentContainer.self, #selector(isolateSubviewConstraintUpdate)),
              let theirs = class_getInstanceMethod(NSView.self, informConstraintsSelector),
              let ourEncoding = method_getTypeEncoding(ours),
              let theirEncoding = method_getTypeEncoding(theirs),
              String(cString: ourEncoding).filter({ !$0.isNumber }) == String(cString: theirEncoding).filter({ !$0.isNumber })
        else { return false }
        return class_addMethod(PDFContentContainer.self, informConstraintsSelector,
                               method_getImplementation(ours), ourEncoding)
    }()

    init(pdfView: LaerPDFView) {
        _ = Self.isolatesConstraintUpdates
        self.pdfView = pdfView
        // A tab that comes back brings its view, which keeps its size until SwiftUI gives the container one.
        super.init(frame: CGRect(origin: .zero, size: pdfView.frame.size))
        pdfView.translatesAutoresizingMaskIntoConstraints = true
        // `placePage` alone sizes the page.
        autoresizesSubviews = false
        wantsLayer = true
        guard !pdfView.isShelved else { return }
        pdfView.frame = bounds
        addSubview(pdfView)
    }

    /// A hidden tab's view waits in the window, and stays in it: it moves here once the container is there too.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, pdfView.isShelved else { return }
        pdfView.show(in: self)
        placePage()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, pdfView.superview === self { pdfView.shelf?.take(pdfView) }
        super.viewWillMove(toWindow: newWindow)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    @objc private func isolateSubviewConstraintUpdate() {
        subviewsNeedConstraintUpdate = true
        needsLayout = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placePage()
    }

    /// A page drawn smaller as the sidebar closes would end above the reader's bottom edge. Its view reaches further
    /// down until the slide is over, so the lines that were there stay in view.
    func follow(_ pane: ReaderPaneSlide, fitsWidth: Bool, top: CGFloat, slides: Bool) {
        defer { followedSlide = pane.slide }
        guard let followedSlide, followedSlide.readerPlace != pane.slide.readerPlace else { return }
        coverEnd?.cancel()
        let covers = slides && fitsWidth && !pane.slide.isExpanded && pane.slide.animation != nil
        let way = followedSlide.readerPlace - pane.slide.readerPlace
        cover = covers ? ((pane.leadingTravel - pane.trailingTravel) * way, top) : nil
        // The layout that starts the slide places the page once, at its new width.
        needsLayout = true
        guard covers else { return }
        coverEnd = Task { [weak self] in
            // Twice the slide's nominal length: a smooth spring settles a little after it.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            cover = nil
            placePage()
        }
    }

    /// Draws the page at the width its pane has at `sample`. Its trailing edge and the gap above it stay where they are.
    /// Only the picture is scaled: with the view itself scaled, AppKit rounds its size and its scroll place to pixels on
    /// every frame, which laid the pages out again and left them up to 5 pt from where they were.
    func draw(_ pane: ReaderPaneSlide, sample: CGFloat, fitsWidth: Bool, top: CGFloat) {
        guard let layer else { return }
        var transform = CATransform3DIdentity
        let moved = sample - pane.slide.readerPlace
        if fitsWidth, moved != 0, bounds.width > 0 {
            let scale = max(0.01, 1 - (pane.leadingTravel - pane.trailingTravel) * moved / bounds.width)
            let anchor = CGPoint(x: bounds.width * layer.anchorPoint.x, y: bounds.height * layer.anchorPoint.y)
            transform.m11 = scale
            transform.m22 = scale
            transform.m41 = (1 - scale) * (bounds.width - anchor.x) + pane.trailingTravel * moved
            transform.m42 = (1 - scale) * (bounds.height - top - anchor.y)
        }
        guard !CATransform3DEqualToTransform(transform, layer.sublayerTransform) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayerTransform = transform
        CATransaction.commit()
    }

    private func placePage() {
        guard pdfView.superview === self else { return }
        let size = bounds.size
        var target = CGRect(origin: .zero, size: size)
        var hidden: CGFloat = 0
        if let cover, cover.narrowing > 0, cover.narrowing < size.width {
            let extra = ((size.height - cover.top) * cover.narrowing / (size.width - cover.narrowing)).rounded(.up)
            target.origin.y -= extra
            target.size.height += extra
            hidden = extra
        }
        // The room below comes before the height and goes after it, so the end of the document is never out of reach.
        if hidden > pdfView.hiddenBottomHeight { pdfView.hiddenBottomHeight = hidden }
        if pdfView.frame != target { pdfView.frame = target }
        pdfView.hiddenBottomHeight = hidden
    }

    override func layout() {
        if subviewsNeedConstraintUpdate {
            subviewsNeedConstraintUpdate = false
            pdfView.updateConstraintsForSubtreeIfNeeded()
        }
        super.layout()
        placePage()
        redraw?()
    }
}

/// Hands the PDF's view each sample of a sidebar slide. The view itself is laid out once.
private struct SlidingPDFContent: View {
    @Environment(\.readerPaneSlide) private var pane
    let view: LaerPDFView
    let top: CGFloat
    let focusRequest: UUID?
    let onAttachToWindow: ((LaerPDFView) -> Void)?

    var body: some View {
        SlideSample(progress: pane.slide.readerProgress, isFraction: false) { sample in
            PDFContent(pane: pane, sample: sample, view: view, top: top, focusRequest: focusRequest,
                       onAttachToWindow: onAttachToWindow)
                .transaction(value: pane.slide.isExpanded) { $0.animation = nil }
        }
        .motion(pane.slide.animation, value: pane.slide.isExpanded)
    }
}

private struct PDFContent: NSViewRepresentable {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pane: ReaderPaneSlide
    let sample: CGFloat
    let view: LaerPDFView
    /// The clear space above the first page.
    let top: CGFloat
    let focusRequest: UUID?
    let onAttachToWindow: ((LaerPDFView) -> Void)?

    func makeCoordinator() -> ReaderDocumentFocus { ReaderDocumentFocus() }
    func makeNSView(context: Context) -> PDFContentContainer { PDFContentContainer(pdfView: view) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PDFContentContainer, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateNSView(_ nsView: PDFContentContainer, context: Context) {
        nsView.follow(pane, fitsWidth: view.autoScales, top: top, slides: !reduceMotion)
        nsView.redraw = { [weak nsView, pane, sample, top] in
            guard let nsView else { return }
            nsView.draw(pane, sample: sample, fitsWidth: nsView.pdfView.autoScales, top: top)
        }
        nsView.redraw?()
        let coordinator = context.coordinator
        let model = model
        let request = focusRequest
        let onAttachToWindow = onAttachToWindow
        nsView.pdfView.onAttach = { [weak coordinator, weak pdfView = nsView.pdfView, weak model] in
            guard let pdfView, let model else { return }
            coordinator?.update(request, for: pdfView, model: model)
            onAttachToWindow?(pdfView)
        }
        // Only joining a window may move the keys; an update leaves them where they are.
        coordinator.update(request, for: nsView.pdfView, model: model)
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

struct QuickLookContent: NSViewRepresentable {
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
