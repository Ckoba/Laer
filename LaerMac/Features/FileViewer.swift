import AppKit
import LaerCore
import PDFKit
import SwiftUI

extension ReaderChrome {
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
    @State private var leftPageForFind = false
    @State private var asksForPage = false
    @State private var pageEntry = ""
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

    /// The document the keys go to: the paired reading once it is clicked, and otherwise the open tab.
    private var keyedController: PDFController? {
        if let reading = model.viewerTabs.first(where: { $0.id == model.pairedReadingID }), let url = model.shownURL(for: reading),
           let controller = PDFControllers.controller(for: url), controller.view.holdsKeys { return controller }
        return activeFindTarget?.controller
    }

    /// A number past either end goes to the nearest page.
    private func go(toPageNumber number: Int) {
        guard let controller = keyedController, controller.pageCount > 0 else { return }
        let page = min(max(number, 1), controller.pageCount) - 1
        model.navigation.leavesPage(in: controller, for: page)
        controller.go(toPage: page)
    }

    /// The first match on another page is a move Back can undo; stepping on from it is not.
    private func leavePageForFind() {
        guard !leftPageForFind, let page = find.currentPage, let controller = activeFindTarget?.controller,
              page != controller.pageIndex else { return }
        leftPageForFind = true
        model.navigation.leavesPage(in: controller, for: page)
    }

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
            .readerPageActions(
                available: activeFindTarget != nil,
                zoom: { keyedController?.zoom($0) },
                goToPage: {
                    pageEntry = ""
                    asksForPage = true
                }
            )
            .alert("Go to Page", isPresented: $asksForPage) {
                TextField("Page", text: $pageEntry)
                Button("Go") {
                    if let page = Int(pageEntry.trimmingCharacters(in: .whitespaces)) {
                        go(toPageNumber: page)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("1 to \(keyedController?.pageCount ?? 1)")
            }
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
                leavePageForFind()
                activeFindTarget?.showMatches(find.highlighted, current: find.currentMatch)
            }
            .onChange(of: find.currentIndex) {
                leavePageForFind()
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
        if find.isOpen { find.search(find.query, in: current?.document, from: current?.controller.pageIndex ?? 0) }
        // The keys were scrolling the tab just left, which stays alive behind this one.
        if let current, let hidden = LaerPDFView.holdingKeys(in: current.view.window), hidden !== current.view {
            current.view.window?.makeFirstResponder(current.view)
        }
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
        return FileContent(item: item, isCurrent: current, isVisible: current || reading, usesNewUI: usesNewUI,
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
                          focusRequest: findFocusRequest,
                          search: { find.search($0, in: activeFindTarget?.document, from: activeFindTarget?.controller.pageIndex ?? 0) },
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
        readerAction(Symbol.close, label: closesSeveral ? "Close all tabs" : "Close file",
                     help: closesSeveral ? "Close all tabs" : "Close reader") { model.closeViewer() }
    }

    private var closesSeveral: Bool { model.viewerTabs.count > 1 }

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
        if !find.isOpen { leftPageForFind = false }
        find.open(in: activeFindTarget?.document, from: activeFindTarget?.controller.pageIndex ?? 0)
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

struct ReaderFindTarget: Equatable {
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
/// hidden (View ▸ Show Reader Controls off) or focus mode is on, and only while the pointer is near it.
enum ReaderCornerReveal {
    /// The window's corner that shows the button: all of the button and some room around it.
    static let size = CGSize(width: ReaderChrome.trailingInset + ReaderChrome.actionHeight + Space.s24,
                             height: ReaderChrome.chromeHeight + Space.s16)

    static func isVisible(controlsShown: Bool, focused: Bool, hovering: Bool) -> Bool {
        (focused || !controlsShown) && hovering
    }
}

/// The glass icon in the reader's top-right corner that brings the controls back. The corner's region
/// takes the pointer; the rest of the page keeps its clicks. Focus mode's title bar leaves the region free.
private struct ReaderCornerRevealButton: View {
    let focused: Bool
    let controlsShown: Bool
    let reveal: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let visible = ReaderCornerReveal.isVisible(controlsShown: controlsShown, focused: focused, hovering: hovering)
        let label: LocalizedStringKey = focused ? "Exit Focus Mode and show reader controls" : "Show Reader Controls"
        ZStack(alignment: .topTrailing) {
            Color.clear
            if visible {
                ReaderActionButton(Symbol.unhide, label: label, help: label, target: ReaderChrome.actionHeight, action: reveal)
                    .readerGlass()
                    .padding(.trailing, ReaderChrome.trailingInset)
                    .frame(height: ReaderChrome.chromeHeight)
                    .transition(.opacity)
                    .accessibilityIdentifier("viewer.cornerReveal")
            }
        }
        .frame(width: ReaderCornerReveal.size.width, height: ReaderCornerReveal.size.height)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : Motion.fast, value: visible)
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

/// One open file. Office files use Quick Look if a PDF preview is unavailable.
private struct FileContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let item: ViewerItem
    let isCurrent: Bool
    /// The open tab, or the reading paired with it.
    let isVisible: Bool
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
                         searchMatch: item.searchMatch, isCurrent: isCurrent, isVisible: isVisible, office: officePreview,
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
        ReaderSolidButton(title: usesNewUI ? "Open on the website" : "Open on Website", symbol: Symbol.open) { openURL(url) }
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

/// The one thing to do where the reader has no document to show.
struct ReaderSolidButton: View {
    let title: LocalizedStringKey
    let symbol: String
    let action: () -> Void

    var body: some View {
        let ink = Color.stage
        NewHomeButton(shaped: true, radius: 16, focusAppearance: NewUITokens.FocusAppearance(onSolid: ink), action: action) {
            Label(title, systemImage: symbol)
                .font(Type.t13)
                .padding(.horizontal, Space.s12)
                .frame(minHeight: Space.s32)
        }
        .foregroundStyle(ink)
        .background(Color.text, in: Capsule())
    }
}

struct ReaderLoadingStatus: View {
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
