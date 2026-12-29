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
    @AppStorage(LaerScenePreferences.showsReaderControlsKey) private var showsReaderControls = true
    var focusesDocument = false
    @State private var find: ReaderFind
    @State private var front = ReaderInFront()
    @State private var findFocusRequest = 0
    @State private var leftPageForFind = false
    @State private var asksForPage = false
    @State private var pageEntry = ""
    @AppStorage(ReaderChrome.pagesPinnedKey) private var pagesPinned = false
    @AppStorage(ReaderPageAppearance.key) private var pageAppearance = ReaderPageAppearance.matchAppearance
    @State private var showsDrawer: Bool
    @State private var drawerSection: ReaderDrawerSection
    private let initialMarkup: Bool
    @State private var citationTask: Task<Void, Never>?
    @State private var citationFailed = false
    @State private var focusHandoff = ReaderFocusHandoff()
    @State private var tabControllers = ReaderTabControllers()
    @State private var tabKeyFocus = TabKeyFocus()
    @State private var isFullScreen = false
    @Environment(\.readerSlide) private var readerSlide
    /// The two files of a pair sit side by side, not one above the other.
    @State private var pairsSideways = false

    init(focusesDocument: Bool = false, find: ReaderFind = ReaderFind(),
         initialDrawer: ReaderDrawerSection? = nil, initialMarkup: Bool = false) {
        self.focusesDocument = focusesDocument
        self.initialMarkup = initialMarkup
        _find = State(initialValue: find)
        _showsDrawer = State(initialValue: initialDrawer != nil)
        _drawerSection = State(initialValue: initialDrawer ?? .pages)
    }

    private func toggleFull() {
        model.reader.setFull(!model.reader.isFull)
    }

    private var activeFindTarget: ReaderFindTarget? {
        guard front.target?.fileID == model.reader.item?.id else { return nil }
        return front.target
    }

    private var activeMarkup: ReaderPDFMarkup? { activeFindTarget?.controller.markup }

    /// The document the keys go to: the paired reading once it is clicked, and otherwise the open tab.
    private var keyedController: PDFController? {
        if let reading = model.reader.tabs.first(where: { $0.id == model.reader.pairedReadingID }), let url = model.shownURL(for: reading),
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

    /// While the page Find brought up is still in view, more typing goes on from where the search began.
    private func search(_ query: String, in target: ReaderFindTarget?) {
        var page = target?.controller.pageIndex ?? 0
        if let shown = find.shownPage, let view = target?.view, front.findStart?.page.document === view.document, view.isShowing(page: shown) {
            page = shown
        } else {
            front.findStart = target?.view.findStart
        }
        find.search(query, in: target?.document, from: page)
    }

    /// The match stepped to is where more typing goes on from.
    private func step(_ direction: ReaderFind.Direction) {
        let shown = find.currentMatch
        find.step(direction)
        guard let view = activeFindTarget?.view, let match = find.currentMatch else { return }
        leavePageForFind()
        view.findBarBottom = findBarBottom
        // The only match is stepped to again: someone may have scrolled away from it.
        view.showCurrentFindMatch(match, again: match === shown)
        front.findStart = view.findStart
    }

    private func returnFromFind() {
        guard find.foundNothing, let shown = find.shownPage, let start = front.findStart, let view = activeFindTarget?.view,
              // Someone who has scrolled away since stays there.
              view.isShowing(page: shown) else { return }
        view.returnFromFind(to: start)
    }

    var body: some View {
        readerWithFind
            .findPane(.reader)
            .background { tabKeyAlternates }
            // For Close Tab, Show Previous or Next Tab and the numbered tabs, in this window only.
            .fileTabActions(
                isActive: model.reader.item != nil,
                hasOthers: model.reader.tabs.count > 1,
                close: { if let item = model.reader.item { model.reader.closeTab(item) } },
                previous: { model.reader.showTab(offset: -1) },
                next: { model.reader.showTab(offset: 1) },
                show: { model.reader.showTab(number: $0) }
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
            Button("Show Previous Tab") { model.reader.showTab(offset: -1) }
                .shortcut(.previousTabAlternate)
            Button("Show Next Tab") { model.reader.showTab(offset: 1) }
                .shortcut(.nextTabAlternate)
        }
        .disabled(model.reader.tabs.count < 2)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var readerWithTabs: some View {
        readerDocuments
            .background { ReaderPaneProbe(handoff: focusHandoff) }
            .background { HiddenPDFTabs(shelf: tabControllers.shelf).frame(width: 0, height: 0) }
            .onChange(of: pageAppearance) { tabControllers.setHiddenPageAppearance(pageAppearance) }
            // Focus mode widens the reader as the maximise does. Pages keep their size, in hidden tabs too, whose
            // panels are not there to see it.
            .onChange(of: model.reader.isFocused) { readerWidthChanged() }
            .onChange(of: model.reader.isFull) { _, full in
                readerWidthChanged()
                if full { focusHandoff.maximise(document: activeFindTarget?.view) } else { focusHandoff.restore() }
            }
            .modifier(ReaderFocusLayer(find: find, isFullScreen: $isFullScreen, handoff: focusHandoff,
                                       markup: activeMarkup, controller: activeFindTarget?.controller))
            .onChange(of: model.reader.tabs) { _, tabs in
                // A closed reader slides out with its pages on it; they go once it has disappeared.
                if !tabs.isEmpty { tabControllers.prune(keeping: tabs) }
            }
            .onChange(of: model.reader.item?.id) {
                if let window = focusHandoff.window, LaerPDFView.holdingKeys(in: window) != nil {
                    tabKeyFocus.window = window
                }
                if let item = model.reader.item, item.isNewTab || item.websiteURL != nil {
                    tabKeyFocus.window = nil
                }
                find.close()
                // Its page keeps a closed file's pictures in memory.
                front.findStart = nil
                cancelCitationOpen()
            }
            .onChange(of: model.reader.pairedReadingID) { _, reading in
                if reading == nil { restoreKeyFocusIfNeeded(for: activeFindTarget?.view) }
            }
            .onChange(of: model.reader.item?.pagesRequest, initial: true) { _, request in
                if request != nil {
                    drawerSection = .pages
                    showsDrawer = true
                }
            }
    }

    private func readerWidthChanged() {
        tabControllers.readerWidthChanged(inSplit: !model.reader.isFull && !model.reader.isFocused)
    }

    private var readerWithFind: some View {
        readerWithTabs
            .onChange(of: activeFindTarget, updateFindTarget)
            .onChange(of: activeMarkup?.isAvailable, initial: true) {
                if initialMarkup, activeMarkup?.isOpen == false { activeMarkup?.toggle() }
            }
            .onChange(of: showsReaderControls) {
                if !showsReaderControls { activeMarkup?.close() }
            }
            .onChange(of: find.highlighted) {
                leavePageForFind()
                activeFindTarget?.showMatches(find.highlighted, current: find.currentMatch, barBottom: findBarBottom)
            }
            .onChange(of: find.currentIndex) {
                leavePageForFind()
                activeFindTarget?.view.findBarBottom = findBarBottom
                activeFindTarget?.view.showCurrentFindMatch(find.currentMatch)
            }
            .onChange(of: find.foundNothing, returnFromFind)
            .onDisappear {
                activeFindTarget?.showMatches([], current: nil)
                find.close()
                cancelCitationOpen()
                tabKeyFocus.window = nil
                front.target = nil
                // A closed window still has its file open, and may come back as the same view.
                if model.reader.item == nil { tabControllers.tearDownAll() }
            }
            .readerFindActions(
                available: activeFindTarget != nil || find.isOpen, canStep: find.currentMatch != nil,
                open: openFind, step: step
            )
            .onExitCommand(perform: findExitAction)
    }

    private var findExitAction: (() -> Void)? {
        guard find.isOpen else { return nil }
        return { closeFind() }
    }

    private func updateFindTarget(_ previous: ReaderFindTarget?, _ current: ReaderFindTarget?) {
        if previous?.view !== current?.view { previous?.showMatches([], current: nil) }
        if find.isOpen { search(find.query, in: current) }
        restoreKeyFocusIfNeeded(for: current?.view)
    }

    private func restoreKeyFocusIfNeeded(for view: LaerPDFView?) {
        guard let view, let window = view.window else { return }
        if tabKeyFocus.window === window {
            tabKeyFocus.window = nil
            // Something clicked since, such as a text field, keeps the keys.
            if window.firstResponder === window || LaerPDFView.holdingKeys(in: window) != nil {
                window.makeFirstResponder(view)
            }
            return
        }
        // The keys were scrolling the paired reading or another mounted PDF view in this window.
        if let hidden = LaerPDFView.holdingKeys(in: window), hidden !== view {
            window.makeFirstResponder(view)
        }
    }

    private var readerDocuments: some View {
        let currentID = model.reader.item?.id
        let readingID = model.reader.pairedReadingID
        let slidesPane = ReaderPaneSlide(slide: readerSlide, pane: readingID == nil || !pairsSideways ? 0...1 : 0...0.5)
        return ReaderPairPaneLayout(paired: readingID != nil) {
            // Hidden tabs stay alive, so media, previews and the New tab keep their state. Only their PDF panel,
            // whose layout is slow, is taken out (`FileContent`); its PDF view waits on the shelf.
            ForEach(model.reader.tabs) { item in
                let current = item.id == currentID
                let reading = item.id == readingID
                document(item, current: current, reading: reading)
                    .opacity(current || reading ? 1 : 0)
                    .allowsHitTesting(current || reading)
                    .accessibilityHidden(!current && !reading)
                    .layoutValue(key: ReaderPaneRoleKey.self, value: reading ? .reading : current ? .slides : .hidden)
                    .environment(\.readerPaneSlide, reading && pairsSideways
                                 ? ReaderPaneSlide(slide: readerSlide, pane: 0.5...1) : slidesPane)
            }
            if readingID != nil {
                Rectangle().fill(Color.border)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .layoutValue(key: ReaderPaneRoleKey.self, value: .divider)
            }
            // One toolbar for whichever tab is in front. Building it anew with each tab took over a third of a switch.
            if showsReaderControls, currentID != nil, !model.reader.isFocused {
                readerActions.padding(.trailing, ReaderChrome.trailingInset).frame(height: ReaderChrome.chromeHeight)
                    .followsReaderEdge(.trailing)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .layoutValue(key: ReaderPaneRoleKey.self, value: .slides)
                    .environment(\.readerPaneSlide, slidesPane)
            }
        }
        .onGeometryChange(for: Bool.self) {
            ReaderPairLayout(size: $0.size, paired: true).slides.width < $0.size.width
        } action: { pairsSideways = $0 }
    }

    private func document(_ item: ViewerItem, current: Bool, reading: Bool) -> some View {
        let focused = model.reader.isFocused
        let showsActions = showsReaderControls && current && !focused
        let topInset = focused ? ReaderFocusChrome.topInset(isFullScreen: isFullScreen)
            : showsActions || reading ? ReaderChrome.chromeHeight : 0
        return FileContent(item: item, isCurrent: current, isVisible: current || reading,
                           showsDrawer: current && showsDrawer, drawerSection: $drawerSection,
                           topInset: topInset,
                           matchingPages: current ? find.matchingPages : [],
                           focusRequest: focusesDocument && current && !find.isOpen ? model.reader.keyFocusRequest : nil,
                           tabControllers: tabControllers,
                           onDetachHoldingKeys: { window in
                               if let window { tabKeyFocus.window = window }
                           },
                           onAttachToWindow: { view in
                               if current { restoreKeyFocusIfNeeded(for: view) }
                           },
                           openCitation: { openCitation($0, from: item) },
                           setFindTarget: { target, panel in
                               if let target, item.id == model.reader.item?.id {
                                   front.target = target
                               } else if front.target?.panel == panel {
                                   front.target = nil
                               }
                           })
            .overlay(alignment: .topTrailing) {
                if reading && !focused {
                    ReaderActionButton(Symbol.close, label: "Close paired reading", help: "Close paired reading") {
                        let animation = NewHomeInput.pointerAnimation(
                            Motion.sidebarCollapse, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
                        )
                        NewHomeInput.animate(animation) { model.reader.closeCitedReading() }
                    }
                    .frame(width: ReaderChrome.actionHeight, height: ReaderChrome.actionHeight)
                    .readerSurface()
                    .padding(.trailing, ReaderChrome.trailingInset)
                    .frame(height: ReaderChrome.chromeHeight)
                    .followsReaderEdge(.trailing)
                }
            }
            .overlay(alignment: .topLeading) {
                // The reading pane has no tab of its own, so its row names the file, clear of the close button.
                if reading && !focused {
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
                        .followsReaderEdge(.leading)
                }
            }
            .overlay(alignment: .topTrailing) {
                if current, focused || !showsReaderControls {
                    ReaderCornerRevealButton(focused: focused) {
                        if focused { model.reader.setFocused(false) } else { showsReaderControls = true }
                    }
                    .followsReaderEdge(.trailing)
                }
            }
            .overlay(alignment: .topTrailing) { if current { findBar.followsReaderEdge(.trailing) } }
            .overlay(alignment: .bottom) {
                if showsActions, let controller = activeFindTarget?.controller, controller.markup.isOpen {
                    ReaderMarkupToolbar(controller: controller, title: item.title)
                        .padding(.bottom, Space.s12)
                        .transition(.offset(y: Space.s8).combined(with: .opacity).combined(with: .scale(0.96)))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if current { citationStatus.followsReaderEdge(.leading) }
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
            .readerSurface()
            .padding(Space.s12)
            .transition(.offset(y: Space.s6).combined(with: .opacity))
        }
    }

    private func openCitation(_ citation: ReaderCitation, from source: ViewerItem) {
        guard model.reader.item == source else { return }
        cancelCitationOpen()
        let pointer = NewHomeInput.isPointer
        let statusAnimation = NewHomeInput.pointerAnimation(Motion.base, pointer: pointer, reduceMotion: reduceMotion)
        let layoutAnimation = NewHomeInput.pointerAnimation(
            Motion.sidebarCollapse, pointer: pointer, reduceMotion: reduceMotion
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
            ReaderFindBar(query: find.query, countText: find.countText, countIsLong: find.hasNoText, canStep: find.currentMatch != nil,
                          focusRequest: findFocusRequest,
                          search: { search($0, in: activeFindTarget) },
                          step: step, close: closeFind)
                .padding(.horizontal, ReaderChrome.trailingInset)
                .padding(.top, findBarTop)
        }
    }

    private var findBarTop: CGFloat {
        model.reader.isFocused ? ReaderFocusChrome.topInset(isFullScreen: isFullScreen) + Space.s4
            : !showsReaderControls ? Space.s4 : ReaderChrome.findTop
    }

    private var findBarBottom: CGFloat { find.isOpen ? findBarTop + ReaderChrome.findHeight : 0 }

    private var readerActions: some View {
        HStack(spacing: Space.s4) { readerActionItems }
            .padding(.horizontal, Space.s4)
            .frame(height: ReaderChrome.actionHeight)
            .readerSurface()
    }

    @ViewBuilder private var readerActionItems: some View {
        if let markup = activeMarkup, markup.isAvailable {
            readerAction(Symbol.markup, label: "Annotate PDF", help: "Show or hide annotation tools", selected: markup.isOpen) {
                let animation = NewHomeInput.pointerAnimation(
                    Motion.pop, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion
                )
                NewHomeInput.animate(animation) { markup.toggle() }
            }
            .accessibilityIdentifier("viewer.markup")
        }
        if let item = model.reader.item, let controller = activeFindTarget?.controller {
            let courseId = item.courseId ?? model.account?.files.recent.first { $0.id == item.id }?.resource.courseId
            let course = model.account?.courses.all.first { $0.courseId == courseId }?.title
            ReaderCopyButton(controller: controller, title: item.title, course: course)
                .id(item.id)
        }
        if activeFindTarget != nil {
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
            model.reader.isFull ? Symbol.readerContract : Symbol.readerExpand,
            label: model.reader.isFull ? "Restore split view" : "Expand reader",
            help: model.reader.isFull ? "Restore side-by-side view" : "Expand reader. You can also drag the divider left.",
            action: toggleFull
        )
        .accessibilityIdentifier("viewer.toggleFull")
        readerAction(Symbol.readerFocus, label: "Enter Focus Mode", help: model.shortcuts.hint("Enter Focus Mode", .focusMode)) {
            model.reader.focusFromControl()
        }
        .disabled(!model.reader.canFocus)
        .accessibilityIdentifier("viewer.focusMode")
        if let item = model.reader.item, item.fileURL != nil {
            FileMenu(item: item, controller: activeFindTarget?.controller)
        } else {
            readerAction(Symbol.hide, label: "Hide Reader Controls", help: "Hide Reader Controls") {
                showsReaderControls = false
            }
        }
        readerAction(Symbol.close, label: closesSeveral ? "Close all tabs" : "Close file",
                     help: closesSeveral ? "Close all tabs" : "Close reader") { model.reader.close() }
    }

    private var closesSeveral: Bool { model.reader.tabs.count > 1 }

    private func readerAction(
        _ symbol: String, label: String, help: String, selected: Bool = false, action: @escaping () -> Void
    ) -> some View {
        ReaderActionButton(symbol, label: LocalizedStringKey(label), help: LocalizedStringKey(help),
                           selected: selected, action: action)
    }

    private func openFind() {
        guard activeFindTarget != nil || find.isOpen else { return }
        if !find.isOpen {
            leftPageForFind = false
            front.findStart = activeFindTarget?.view.findStart
        }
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
                tint: confirmed ? Color.readerChromeSuccess : nil, animatesSymbolReplace: pointerCopy && !reduceMotion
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
                    let animation = NewHomeInput.pointerAnimation(Motion.fast, pointer: pointerCopy, reduceMotion: reduceMotion)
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
    /// The panel that registered it. The next panel can be there, on the same view, before the old one goes.
    let panel: UUID

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.view === rhs.view && lhs.document === rhs.document && lhs.fileID == rhs.fileID && lhs.revision == rhs.revision && lhs.panel == rhs.panel
    }

    @MainActor
    func showMatches(_ matches: [PDFSelection], current: PDFSelection?, barBottom: CGFloat = 0) {
        view.findBarBottom = barBottom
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

enum ReaderCornerReveal {
    /// The window's corner that shows the button: all of the button and some room around it.
    static let size = CGSize(width: ReaderChrome.trailingInset + ReaderChrome.actionHeight + Space.s24,
                             height: ReaderChrome.chromeHeight + Space.s16)
}

/// The floating icon in the reader's top-right corner that brings the controls back, there while they are hidden or
/// focus mode is on, and seen while the pointer is near it. The corner's region takes the pointer; the rest of the page
/// keeps its clicks. Focus mode's title bar leaves the region free.
private struct ReaderCornerRevealButton: View {
    let focused: Bool
    let reveal: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let label: LocalizedStringKey = focused ? "Exit Focus Mode and show reader controls" : "Show Reader Controls"
        ZStack(alignment: .topTrailing) {
            Color.clear
            if hovering {
                ReaderActionButton(Symbol.unhide, label: label, help: label, target: ReaderChrome.actionHeight, action: reveal)
                    .readerSurface()
                    .padding(.trailing, ReaderChrome.trailingInset)
                    .frame(height: ReaderChrome.chromeHeight)
                    .transition(.opacity)
                    .accessibilityIdentifier("viewer.cornerReveal")
            }
        }
        .frame(width: ReaderCornerReveal.size.width, height: ReaderCornerReveal.size.height)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : Motion.fast, value: hovering)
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
    let showsDrawer: Bool
    @Binding var drawerSection: ReaderDrawerSection
    /// The height of floating controls over the top of the document; zero when nothing floats there. A PDF
    /// scrolls under it and keeps it clear at rest. Other content starts below it.
    var topInset: CGFloat = 0
    let matchingPages: Set<Int>
    let focusRequest: UUID?
    let tabControllers: ReaderTabControllers
    let onDetachHoldingKeys: (NSWindow?) -> Void
    let onAttachToWindow: (LaerPDFView) -> Void
    let openCitation: (ReaderCitation) -> Void
    let setFindTarget: (ReaderFindTarget?, UUID) -> Void
    /// This view's own attempt failed, so it shows the original. A new attempt starts each time
    /// the view opens, even if look-ahead failed on the file earlier.
    @State private var conversionFailed = false
    @State private var mediaFailed = false

    private var displayURL: URL? { model.shownURL(for: item) }
    private var isUnread: Bool { model.reader.unread.contains(item.id) }

    private var officePreview: OfficePDFConverter? {
        guard let job = model.office.job(for: item.id, source: item.fileURL), job.hasPreview,
              !model.office.showsOriginal(item.id) else { return nil }
        return job
    }

    var body: some View {
        // One container for whatever the file shows. In a `Group` what lies over the file, Find's field among it, belonged
        // to the panel inside and was built again with it.
        ZStack {
            if isUnread {
                Color.clear
            } else if item.isNewTab {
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
                // A hidden tab's controller keeps its document, page, scroll and zoom until the tab closes.
                if isVisible {
                    PDFPanel(url: displayURL, fileId: item.id, startPage: item.startPage, pageRequest: item.pageRequest,
                             searchMatch: item.searchMatch, isCurrent: isCurrent, office: officePreview,
                             firstPDFPage: item.firstPDFPage, matchingPages: matchingPages, focusRequest: focusRequest,
                             topInset: topInset, showsDrawer: showsDrawer, drawerSection: $drawerSection,
                             citationReadings: item.planReadings,
                             isSlideDeck: OfficeConversions.isSlides(extension: item.fileURL?.pathExtension
                                                                     ?? (item.title as NSString).pathExtension),
                             controller: tabControllers.controller(for: item),
                             onDetachHoldingKeys: onDetachHoldingKeys,
                             onAttachToWindow: onAttachToWindow,
                             openCitation: openCitation, setFindTarget: setFindTarget)
                        .id(item.openingID.map(AnyHashable.init) ?? AnyHashable(item.fileURL))
                } else {
                    Color.clear
                }
            } else if item.supportsPDFConversion,
                      !model.office.showsOriginal(item.id), !conversionFailed {
                loading("Preparing preview…")
                    .padding(.top, topInset)
            } else if let displayURL, !DownloadStore.isKnownType(pathExtension: displayURL.pathExtension) {
                unknownType(displayURL).padding(.top, topInset)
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
        .task(id: isUnread ? nil : item.fileURL) { await convertIfNeeded() }
        .onChange(of: displayURL) { mediaFailed = false }
        // Plans may be read after the tab is there, as they are at launch, and the file may arrive after both.
        .onChange(of: item.courseId.flatMap { model.account?.content.plans[$0] }, initial: true) { findPlanReadings() }
        .onChange(of: item.fileURL) { findPlanReadings() }
    }

    private func findPlanReadings() {
        guard item.fileURL != nil, item.planReadings.isEmpty else { return }
        var found = item
        found.planReadings = model.navigation.planReadings(for: item)
        if !found.planReadings.isEmpty { model.reader.updateTab(found) }
    }

    private func websiteButton(_ url: URL) -> some View {
        ReaderSolidButton(title: "Open on the website", symbol: Symbol.open) { openURL(url) }
    }

    /// Quick Look shows a page with a question mark for a file nothing says the type of. As in the file's menu, one Laer
    /// doesn't know is not opened from here but shown in Finder, where the person chooses the app.
    private func unknownType(_ file: URL) -> some View {
        VStack(spacing: Space.s12) {
            VStack(spacing: Space.s4) {
                Text("Laer can’t show this file").foregroundStyle(Color.text)
                Text("Its type is unknown. You can open it in another app from Finder.").foregroundStyle(Color.textMuted)
            }
            .font(Type.t13)
            .multilineTextAlignment(.center)
            ReaderSolidButton(title: "Show in Finder", symbol: Symbol.showInFinder) {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }
        .frame(maxWidth: 360)
        .padding(Space.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loading(_ label: LocalizedStringKey) -> some View {
        ReaderLoadingStatus(label: label)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func convertIfNeeded() async {
        conversionFailed = false
        guard !isUnread, item.supportsPDFConversion, let source = item.fileURL else { return }
        let office = model.office
        let converted = try? await office.convert(source, id: item.id)
        guard !Task.isCancelled, converted == nil, office.failed.contains(item.id),
              model.reader.tabs.contains(where: { $0.id == item.id && $0.fileURL == source }) else { return }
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
        .readerSurface()
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// The document in front. The menus' actions outlive the reader that made them, along with a copy of its state. Holding
/// this instead of the document, they no longer keep closed files in memory.
@MainActor @Observable
private final class ReaderInFront {
    var target: ReaderFindTarget?
    /// Where the pages were as the search began.
    @ObservationIgnored var findStart: LaerPDFView.FindStart?
}

private struct HiddenPDFTabs: NSViewRepresentable {
    let shelf: HiddenPDFShelf
    func makeNSView(context: Context) -> NSView {
        let holder = NSView()
        holder.addSubview(shelf)
        return holder
    }
    func updateNSView(_ holder: NSView, context: Context) {}
}

/// Keeps each open tab's `PDFController` alive while its tab stays open, even when hidden tabs are unmounted,
/// and tears down closed tabs immediately so their `PDFDocument`s are freed.
@MainActor
private final class ReaderTabControllers {
    private struct Key: Hashable {
        let fileID: String
        let openingID: UUID?
        let fileURL: URL?

        init(_ item: ViewerItem) {
            fileID = item.id
            openingID = item.openingID
            fileURL = item.openingID == nil ? item.fileURL : nil
        }
    }

    private var controllers: [Key: PDFController] = [:]
    let shelf = HiddenPDFShelf()

    func controller(for item: ViewerItem) -> PDFController {
        let key = Key(item)
        if let existing = controllers[key] { return existing }
        let created = PDFController(fileId: item.id)
        created.view.shelf = shelf
        controllers[key] = created
        return created
    }

    func readerWidthChanged(inSplit: Bool) {
        for controller in controllers.values {
            controller.holdScaleForResize()
            if inSplit { controller.releaseHiddenFit() }
        }
    }

    /// A visible tab's panel tells its own view.
    func setHiddenPageAppearance(_ appearance: ReaderPageAppearance) {
        for controller in controllers.values where controller.view.isShelved { controller.view.setPageAppearance(appearance) }
    }

    func prune(keeping items: [ViewerItem]) {
        let live = Set(items.map(Key.init))
        let removed = controllers.filter { !live.contains($0.key) }
        for (key, controller) in removed {
            controllers.removeValue(forKey: key)
            controller.tearDown()
        }
    }

    func tearDownAll() {
        let all = Array(controllers.values)
        controllers.removeAll()
        for controller in all { controller.tearDown() }
    }

    isolated deinit { tearDownAll() }
}

/// Tracks whether a PDF view held keyboard focus before detaching on a tab switch, so focus follows the next tab.
@MainActor
private final class TabKeyFocus {
    weak var window: NSWindow?
}

private enum ReaderPaneRole { case slides, reading, divider, hidden }

private struct ReaderPaneRoleKey: LayoutValueKey {
    static let defaultValue = ReaderPaneRole.slides
}

/// Places the reader panes and optional paired-reading divider directly in layout, without a
/// `GeometryReader` re-evaluating the document subtree on every resize step.
private struct ReaderPairPaneLayout: Layout {
    let paired: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = ReaderPairLayout(size: bounds.size, paired: paired)
        for subview in subviews {
            let rect: CGRect? = switch subview[ReaderPaneRoleKey.self] {
            case .slides: layout.slides
            case .reading: layout.reading ?? layout.slides
            case .divider: layout.divider
            case .hidden: CGRect(origin: .zero, size: bounds.size)
            }
            guard let rect else { continue }
            subview.place(
                at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(rect.size)
            )
        }
    }
}
