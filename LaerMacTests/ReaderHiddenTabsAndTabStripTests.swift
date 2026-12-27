import AppKit
import AVKit
import LaerCore
import PDFKit
import Quartz
import SwiftUI
import Testing
@testable import Laer

@MainActor
@Suite(.serialized)
struct ReaderHiddenTabsAndTabStripTests {
    /// The PDF views on screen. Those of hidden tabs wait in a hidden view of the same window.
    private func pdfViews(in root: NSView) -> [LaerPDFView] {
        guard !root.isHidden else { return [] }
        var result: [LaerPDFView] = []
        if let pdf = root as? LaerPDFView { result.append(pdf) }
        for child in root.subviews { result.append(contentsOf: pdfViews(in: child)) }
        return result
    }

    private func settle(_ host: NSView, attempts: Int = 200, until condition: () -> Bool) async throws {
        for _ in 0..<attempts {
            host.layoutSubtreeIfNeeded()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        host.layoutSubtreeIfNeeded()
    }

    private func makePDFs(count: Int, pages: Int = 6) throws -> [URL] {
        let data = readerFindFixture(pages: pages)
        return try (0..<count).map { index in
            let url = FileManager.default.temporaryDirectory.appending(component: "laer-tab-\(index)-\(UUID()).pdf")
            try data.write(to: url)
            return url
        }
    }

    /// With 7 open PDF tabs, only the visible tab (or 2 when paired reading is open) is mounted in the view
    /// hierarchy during window resize, divider drag, and Focus Mode.
    @Test func onlyVisiblePDFTabsAreMountedDuringResizeDividerDragAndFocusMode() async throws {
        let urls = try makePDFs(count: 7, pages: 4)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }

        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerHiddenTabsResize")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)

            for (index, url) in urls.enumerated() {
                model.viewerItem = ViewerItem(id: "tab-\(index)", title: "Lecture \(index + 1).pdf", fileURL: url)
            }
            model.viewerWidth = 640

            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1200, height: 800),
                styleMask: .borderless, backing: .buffered, defer: false
            )
            var main = MainView()
            #if DEBUG
            var windowLayouts = 0
            main.onWindowLayout = { windowLayouts += 1 }
            #endif
            let host = NSHostingView(
                rootView: main.environment(model).environment(Updater()).defaultAppStorage(preferences)
            )
            window.contentView = host
            defer { window.contentView = nil }

            try await settle(host) {
                let views = self.pdfViews(in: host)
                return !views.isEmpty && views.allSatisfy { $0.document != nil }
            }

            // 1 active + 6 hidden tabs: only 1 LaerPDFView should be mounted.
            #expect(pdfViews(in: host).count == 1, "Expected 1 mounted PDF view with 6 hidden tabs, found \(pdfViews(in: host).count)")

            // Every tab has been in front, so each of the hidden ones holds a laid-out page.
            for (index, url) in urls.enumerated() {
                model.viewerItem = model.viewerTabs[index]
                _ = try await showPDF(url, in: host)
            }

            // Resize window & drag split divider across 6 steps each: never mount hidden tabs and never re-evaluate FileTabs.
            #if DEBUG
            FileTabStripMetrics.reset(model)
            #endif
            let shown = try #require(pdfViews(in: host).first)
            let waiting = urls.compactMap { PDFControllers.controller(for: $0)?.view }.filter { $0 !== shown }
            let waitingFrames = waiting.map(\.frame)
            try #require(waiting.count == 6)
            for step in 1...6 {
                window.setContentSize(CGSize(width: 1200 - CGFloat(step * 20), height: 800))
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
                #expect(pdfViews(in: host).count == 1)
            }
            #if DEBUG
            try #require(windowLayouts > 0)
            windowLayouts = 0
            #endif
            let pdf = try #require(pdfViews(in: host).first)
            let before = pdf.frame.width
            for step in 1...6 {
                model.viewerWidth = 640 - CGFloat(step * 20)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
                #expect(pdfViews(in: host).count == 1)
            }
            #expect(pdf.frame.width < before - 100)
            #if DEBUG
            #expect(windowLayouts == 0, "Changing the split rebuilt the window \(windowLayouts) times")
            #expect(FileTabStripMetrics.tabEvaluations(in: model) == 0,
                    "Resizing and dragging divider should not re-evaluate FileTab bodies, ran \(FileTabStripMetrics.tabEvaluations(in: model)) times")
            #endif

            #expect(waiting.map(\.frame) == waitingFrames, "A drag laid out a hidden tab's PDF")

            // Opening a paired reading mounts exactly 2 PDF views (primary + reading), never the 5 hidden ones.
            let paired = model.viewerTabs[0]
            model.showCitedReading(paired)
            try await settle(host) {
                let views = self.pdfViews(in: host)
                return views.count == 2 && views.allSatisfy { $0.document != nil }
            }
            #expect(pdfViews(in: host).count == 2, "Expected 2 mounted PDF views with paired reading, found \(pdfViews(in: host).count)")

            model.closeCitedReading()
            try await settle(host) { self.pdfViews(in: host).count == 1 }
            #expect(pdfViews(in: host).count == 1)

            // Focus mode keeps only the 1 visible PDF view mounted.
            model.setReaderFocused(true, slides: true)
            try await settle(host) { (self.pdfViews(in: host).first?.frame.width ?? 0) > 1000 }
            #expect(pdfViews(in: host).count == 1)
            model.setReaderFocused(false)
        }
    }

    /// How many tiles PDFKit has drawn for a view's pages.
    private func drawnTiles(_ view: LaerPDFView) -> Int {
        func count(_ layer: CALayer) -> Int {
            if String(describing: type(of: layer)).hasPrefix("PDFPageLayerTile") { return layer.contents == nil ? 0 : 1 }
            return (layer.sublayers ?? []).reduce(0) { $0 + count($1) }
        }
        return (view.documentView?.subviews ?? []).reduce(0) { $0 + ($1.layer.map(count) ?? 0) }
    }

    /// A page came back empty for a quarter to half a second, since PDFKit forgets its tiles out of the window. A tab
    /// whose page look changed while it was hidden is drawn anew instead, so it never flashes the old one.
    @Test(.timeLimit(.minutes(1)), arguments: [ReaderPageAppearance.light, .dark])
    func aHiddenTabReturnsWithItsPagesDrawn(_ appearance: ReaderPageAppearance) async throws {
        let urls = try makePDFs(count: 2)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
        let tabs = urls.enumerated().map { ViewerItem(id: "drawn-\($0.offset)", title: "File \($0.offset).pdf", fileURL: $0.element) }
        try await withReader(tabs) { model, host, _, preferences in
            preferences.set(appearance.rawValue, forKey: ReaderPageAppearance.key)
            let first = try await showPDF(urls[1], in: host)
            while drawnTiles(first) == 0 { try await Task.sleep(for: .milliseconds(10)) }

            model.viewerItem = tabs[0]
            _ = try await showPDF(urls[0], in: host)
            #expect(first.isShelved)
            model.viewerItem = tabs[1]
            while !first.isInTab { host.layoutSubtreeIfNeeded(); await Task.yield() }
            #expect(drawnTiles(first) > 0, "The page came back empty")

            model.viewerItem = tabs[0]
            _ = try await showPDF(urls[0], in: host)
            preferences.set((appearance == .dark ? ReaderPageAppearance.light : .dark).rawValue, forKey: ReaderPageAppearance.key)
            try await settle(host) { first.window == nil }
            #expect(first.window == nil, "The page would come back in its old look")
            model.viewerItem = tabs[1]
            #expect(try await showPDF(urls[1], in: host) === first)
            #expect(first.usesDarkPages == (appearance == .light))
        }
    }

    /// Drawn pages take memory, so only the tabs shown last keep theirs.
    @Test func theShelfKeepsTheTabsShownLast() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(), shelf = HiddenPDFShelf()
        window.contentView = content
        defer { window.contentView = nil }
        content.addSubview(shelf)
        let views = (0...HiddenPDFShelf.limit).map { _ in LaerPDFView() }
        for view in views {
            view.shelf = shelf
            content.addSubview(view)
            shelf.take(view)
        }
        #expect(views.map(\.isShelved) == [false] + Array(repeating: true, count: HiddenPDFShelf.limit))
        #expect(views[0].window == nil)
        views[1].tearDown()
        #expect(views[1].window == nil && !views[1].isShelved)
    }

    /// The reader slides out with its pages on it. Its document goes only once it has left the window.
    @Test(.timeLimit(.minutes(1))) func closingTheReaderKeepsItsDocumentUntilItHasSlidOut() async throws {
        let url = try makePDFs(count: 1)[0]
        defer { try? FileManager.default.removeItem(at: url) }
        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerClosingReader")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            model.viewerItem = ViewerItem(id: "slide", title: "Slide.pdf", fileURL: url)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 800),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            let host = NSHostingView(
                rootView: MainView().environment(model).environment(Updater()).defaultAppStorage(preferences)
            )
            window.contentView = host
            defer { window.contentView = nil }
            try await settle(host) { self.pdfViews(in: host).first?.document != nil }
            let view = try #require(pdfViews(in: host).first)
            let document = try #require(view.document)

            withAnimation(.linear(duration: 0.5)) { model.closeViewer() }
            host.layoutSubtreeIfNeeded()
            #expect(view.window != nil, "The reader should still be sliding out")
            var blank = false
            while view.window != nil {
                if view.document !== document { blank = true }
                try await Task.sleep(for: .milliseconds(5))
                host.layoutSubtreeIfNeeded()
            }
            #expect(!blank, "The reader lost its document while still on screen")
            while view.document != nil { try await Task.sleep(for: .milliseconds(5)) }
        }
    }

    /// Title-bar FileTabStrip fits tabs + add button naturally when wide, scrolls tabs with a pinned trailing
    /// add button when narrow, and avoids double-evaluating FileTab bodies on width changes.
    @Test func titleBarFileTabStripAvoidsDoubleEvaluationAndKeepsLayoutAndAddButton() async throws {
        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerTabStripLayout")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)

            for index in 0..<7 {
                model.viewerItem = ViewerItem(id: "strip-\(index)", title: "Long Lecture Notes \(index + 1).pdf", fileURL: nil)
            }

            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1200, height: 60),
                styleMask: .borderless, backing: .buffered, defer: false
            )
            let host = NSHostingView(
                rootView: FileTabStrip(inTitleBar: true)
                    .environment(model)
                    .environment(model.navigation)
                    .defaultAppStorage(preferences)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            )
            window.contentView = host
            defer { window.contentView = nil }

            @MainActor func addButtonFrame() -> CGRect? {
                AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "viewer.newTab" }?.accessibilityFrame?()
            }
            @MainActor func tabFrame(_ title: String) -> CGRect? {
                AccessibilityTree.first(in: host) {
                    AccessibilityTree.label(of: $0) == title && $0.accessibilityRole?() == .button
                }?.accessibilityFrame?()
            }

            // Wide enough for all 7 tabs + add button: add button sits right next to the last tab (not far trailing).
            try await settle(host) { addButtonFrame() != nil && tabFrame("Long Lecture Notes 7.pdf") != nil }
            let wideAdd = try #require(addButtonFrame())
            let lastTab = try #require(tabFrame("Long Lecture Notes 7.pdf"))
            #expect(abs(wideAdd.minX - lastTab.maxX) <= Space.s8 + 2,
                    "Add button \(wideAdd) should sit right after last tab \(lastTab) when all tabs fit")

            // Narrow width (overflowing): add button stays pinned inside the container and resizing does not re-evaluate FileTab bodies.
            window.setContentSize(CGSize(width: 460, height: 60))
            try await settle(host) {
                guard let frame = addButtonFrame() else { return false }
                return frame.maxX <= window.frame.maxX + 1
            }
            let narrowAdd = try #require(addButtonFrame())
            #expect(narrowAdd.maxX <= window.frame.maxX + 1 && narrowAdd.minX >= window.frame.minX,
                    "Add button \(narrowAdd) must remain visible within narrow window \(window.frame)")

            #if DEBUG
            FileTabStripMetrics.reset(model)
            #endif
            // The very first layout must already include the selected tab's close button.
            // Waiting for another event here would hide a one-frame scroll correction.
            @MainActor func resize(_ width: Int) throws {
                window.setContentSize(CGSize(width: CGFloat(width), height: 60))
                host.layoutSubtreeIfNeeded()
                let tab = try #require(tabFrame("Long Lecture Notes 7.pdf"))
                let add = try #require(addButtonFrame())
                #expect(abs(tab.maxX - add.minX + Space.s4) <= 1, "Width \(width), tab \(tab), add \(add)")
            }
            for width in [440, 420, 400, 380, 360, 340] {
                try resize(width)
            }
            // Expand across the point where every tab fits, then reverse partway through restoring.
            for width in [600, 920, 1500, 960, 660, 480, 710, 1050, 1500] {
                try resize(width)
            }
            #if DEBUG
            #expect(FileTabStripMetrics.tabEvaluations(in: model) == 0,
                    "Resizing overflowing FileTabStrip re-evaluated FileTab \(FileTabStripMetrics.tabEvaluations(in: model)) times (expected 0)")
            #endif

            // A user can still scroll back to the first tab without the selection pulling it away.
            try resize(440)
            @MainActor func scrollView(in view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView { return scroll }
                for child in view.subviews {
                    if let scroll = scrollView(in: child) { return scroll }
                }
                return nil
            }
            let scroll = try #require(scrollView(in: host))
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            host.layoutSubtreeIfNeeded()
            let first = try #require(tabFrame("Long Lecture Notes 1.pdf"))
            #expect(abs(first.minX - window.frame.minX) <= 1)

            model.viewerItem = model.viewerTabs[3]
            try await settle(host) {
                guard let middle = tabFrame("Long Lecture Notes 4.pdf"), let add = addButtonFrame() else { return false }
                return middle.maxX <= add.minX && middle.minX >= window.frame.minX
            }
            let selected = try #require(tabFrame("Long Lecture Notes 4.pdf"))
            #expect(selected.maxX <= window.frame.maxX && selected.minX >= window.frame.minX)
            for width in [820, 400, 490, 340, 800, 1400] {
                window.setContentSize(CGSize(width: CGFloat(width), height: 60))
                host.layoutSubtreeIfNeeded()
                let tab = try #require(tabFrame("Long Lecture Notes 4.pdf"))
                let add = try #require(addButtonFrame())
                #expect(tab.minX >= window.frame.minX && tab.maxX <= add.minX, "Middle at \(width), tab \(tab), add \(add)")
            }
        }
    }

    /// A lone tab cut short by a narrow reader gets its whole label back once the reader is wide again.
    @Test func loneTabRegainsItsWidthAfterTheReaderWasNarrow() async throws {
        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerTabStripWidth")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            let title = "Long Lecture Notes on Estuary Tides and Currents.pdf"
            model.viewerItem = ViewerItem(id: "lone", title: title, fileURL: nil)

            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 60),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            let host = NSHostingView(
                rootView: FileTabStrip(inTitleBar: true)
                    .environment(model)
                    .environment(model.navigation)
                    .defaultAppStorage(preferences)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            )
            window.contentView = host
            defer { window.contentView = nil }
            @MainActor func tabWidth() -> CGFloat {
                AccessibilityTree.first(in: host) {
                    AccessibilityTree.label(of: $0) == title && $0.accessibilityRole?() == .button
                }?.accessibilityFrame?().width ?? 0
            }

            try await settle(host) { tabWidth() > 150 }
            let whole = tabWidth()
            try #require(whole > 150)
            // Below 110 pt the tab is also compact; at 170 pt it is only cut short.
            for narrow in [170, 100] as [CGFloat] {
                window.setContentSize(CGSize(width: narrow, height: 60))
                try await settle(host) { tabWidth() < narrow }
                try #require(tabWidth() < narrow)
                window.setContentSize(CGSize(width: 600, height: 60))
                try await settle(host) { abs(tabWidth() - whole) < 1 }
                #expect(abs(tabWidth() - whole) < 1, "After \(narrow) pt the tab is \(tabWidth()) pt wide, not \(whole)")
            }
        }
    }

    /// Switching tabs preserves page, exact scroll offset, custom zoom, fit-to-width refit after hidden resize,
    /// dark appearance, unsaved note commit, and keyboard firstResponder handoff.
    @Test func switchingTabsPreservesViewportZoomDarkModeNotesAndFocus() async throws {
        let urls = try makePDFs(count: 3, pages: 6)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }

        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerTabStatePreservation")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            preferences.set(ReaderPageAppearance.light.rawValue, forKey: ReaderPageAppearance.key)

            let tab1 = ViewerItem(id: "preserve-1", title: "Alpha.pdf", fileURL: urls[0])
            let tab2 = ViewerItem(id: "preserve-2", title: "Beta.pdf", fileURL: urls[1])
            let tab3 = ViewerItem(id: "preserve-3", title: "Gamma.pdf", fileURL: urls[2])
            model.viewerItem = tab1
            model.viewerItem = tab2
            model.viewerItem = tab3
            model.viewerItem = tab1
            model.viewerWidth = 600

            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760),
                styleMask: .borderless, backing: .buffered, defer: false
            )
            let host = NSHostingView(
                rootView: MainView().environment(model).environment(Updater()).defaultAppStorage(preferences)
            )
            window.contentView = host
            defer { window.contentView = nil }

            // Tab 1: wait for load, set custom zoom, scroll to page 3 + mid-page offset, add unsaved note, give focus.
            try await settle(host) { self.pdfViews(in: host).first?.document?.documentURL == urls[0] }
            let pdf1 = try #require(pdfViews(in: host).first)
            let doc1 = try #require(pdf1.document)
            let ctrl1 = try #require(PDFControllers.controller(for: urls[0]))
            try await settle(host) { ctrl1.markup.isAvailable }

            pdf1.autoScales = false
            pdf1.scaleFactor = 1.65
            let page3 = try #require(doc1.page(at: 2))
            pdf1.go(to: page3)
            try await settle(host) { ctrl1.pageIndex == 2 }
            if let scroll = pdf1.documentScrollView {
                var origin = scroll.contentView.bounds.origin
                origin.y += (scroll.documentView?.isFlipped == true ? 1 : -1) * 120
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            let savedOrigin1 = try #require(pdf1.documentScrollView?.contentView.bounds.origin)
            let savedScale1 = pdf1.scaleFactor

            // Unsaved note draft on Tab 1 must commit when switching away.
            ctrl1.markup.showNote(mark: nil, on: page3, at: CGPoint(x: 100, y: 300))
            ctrl1.markup.noteDraft?.text = "Saved on tab switch"
            #expect(window.makeFirstResponder(pdf1))

            // Switch to Tab 2: leave autoScales = true, go to page 4, record scale.
            model.viewerItem = tab2
            try await settle(host) {
                self.pdfViews(in: host).first?.document?.documentURL == urls[1]
                    && window.firstResponder is LaerPDFView
                    && window.firstResponder !== pdf1
            }
            let pdf2 = try #require(pdfViews(in: host).first)
            let doc2 = try #require(pdf2.document)
            let ctrl2 = try #require(PDFControllers.controller(for: urls[1]))
            #expect(window.firstResponder === pdf2, "First responder should follow switch to Tab 2")
            // Verify Tab 1's note was committed when switching away.
            let account = try #require(model.snapshots?.accountDirectory)
            let savedMarks = try ReaderMarkup(store: ReaderMarkupStore(accountDirectory: account, fileID: tab1.id)).marks
            #expect(savedMarks.count == 1, "Unsaved note should commit on tab switch")

            pdf2.go(to: try #require(doc2.page(at: 3)))
            try await settle(host) { ctrl2.pageIndex == 3 }
            let tab2NarrowScale = pdf2.scaleFactor
            #expect(pdf2.autoScales)

            // Switch to Tab 3, then widen window AND toggle dark mode while Tab 1 and Tab 2 are hidden.
            model.viewerItem = tab3
            try await settle(host) { self.pdfViews(in: host).first?.document?.documentURL == urls[2] }
            #expect(pdfViews(in: host).count == 1)

            window.setContentSize(CGSize(width: 1520, height: 760))
            model.viewerWidth = 920
            preferences.set(ReaderPageAppearance.dark.rawValue, forKey: ReaderPageAppearance.key)
            try await settle(host) { self.pdfViews(in: host).first?.usesDarkPages == true }

            // Switch back to Tab 1: same LaerPDFView, exact custom zoom, page 3, scroll position, dark mode, firstResponder!
            model.viewerItem = tab1
            try await settle(host) {
                self.pdfViews(in: host).first === pdf1 && window.firstResponder === pdf1 && pdf1.usesDarkPages
            }
            #expect(pdfViews(in: host).first === pdf1, "Returning to Tab 1 should reuse its cached PDF view")
            #expect(!pdf1.autoScales)
            #expect(abs(pdf1.scaleFactor - savedScale1) < 0.01, "Scale \(pdf1.scaleFactor) should match saved \(savedScale1)")
            #expect(ctrl1.pageIndex == 2, "Should stay on page 3 (index 2), got \(ctrl1.pageIndex)")
            let restoredOrigin1 = try #require(pdf1.documentScrollView?.contentView.bounds.origin)
            #expect(abs(restoredOrigin1.y - savedOrigin1.y) < 40,
                    "Scroll origin y \(restoredOrigin1.y) drifted far from saved \(savedOrigin1.y)")
            #expect(pdf1.usesDarkPages, "Dark mode toggled while hidden must apply on return")
            #expect(window.firstResponder === pdf1, "Keyboard focus must return to Tab 1")

            // Switch back to Tab 2: autoScales refits to wider window while staying on page 4!
            model.viewerItem = tab2
            try await settle(host) {
                self.pdfViews(in: host).first === pdf2 && pdf2.scaleFactor > tab2NarrowScale + 0.05
            }
            #expect(pdf2.autoScales)
            #expect(pdf2.scaleFactor > tab2NarrowScale + 0.05,
                    "Fit-to-width tab should refit from \(tab2NarrowScale) to wider pane, got \(pdf2.scaleFactor)")
            #expect(ctrl2.pageIndex == 3, "Fit-to-width tab should stay on page 4 (index 3), got \(ctrl2.pageIndex)")
            #expect(pdf2.usesDarkPages)
        }
    }

    /// Closing individual tabs or closing all tabs clears their PDFDocuments immediately in both light and dark modes.
    @Test(arguments: [ReaderPageAppearance.light, ReaderPageAppearance.dark])
    func closingTabsClearsPDFDocumentsCleanly(_ appearance: ReaderPageAppearance) async throws {
        let urls = try makePDFs(count: 4, pages: 3)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }

        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerCloseTabs-\(appearance.rawValue)")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            preferences.set(appearance.rawValue, forKey: ReaderPageAppearance.key)

            let items = urls.enumerated().map { ViewerItem(id: "close-\($0.offset)", title: "File \($0.offset).pdf", fileURL: $0.element) }
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760),
                styleMask: .borderless, backing: .buffered, defer: false
            )
            let host = NSHostingView(
                rootView: MainView().environment(model).environment(Updater()).defaultAppStorage(preferences)
            )
            window.contentView = host
            defer { window.contentView = nil }

            // Open each tab so every tab actually loads its PDFController & PDFDocument.
            var controllers: [PDFController] = []
            for (index, item) in items.enumerated() {
                model.viewerItem = item
                try await settle(host) { self.pdfViews(in: host).first?.document?.documentURL == urls[index] }
                controllers.append(try #require(PDFControllers.controller(for: urls[index])))
            }

            // Close a hidden tab (index 0): its document must clear immediately.
            model.closeTab(items[0])
            try await settle(host) { controllers[0].view.document == nil }
            #expect(controllers[0].view.document == nil, "Closed hidden tab should release its PDFDocument")

            // Close the active tab (index 3): its document clears and index 2 becomes visible.
            model.closeTab(items[3])
            try await settle(host) {
                controllers[3].view.document == nil && self.pdfViews(in: host).first?.document?.documentURL == urls[2]
            }
            #expect(controllers[3].view.document == nil, "Closed active tab should release its PDFDocument")

            // Close all remaining tabs: every controller clears its document cleanly.
            model.closeViewer()
            try await settle(host) { self.pdfViews(in: host).isEmpty }
            for (index, controller) in controllers.enumerated() {
                #expect(controller.view.document == nil, "Tab \(index) retained its PDFDocument after closeViewer()")
            }
        }
    }

    @MainActor private final class ClosedTab {
        weak var document: PDFDocument?
        weak var view: LaerPDFView?
        weak var controller: PDFController?
        init(_ controller: PDFController) { (document, view, self.controller) = (controller.view.document, controller.view, controller) }
        var isGone: Bool { document == nil && view == nil && controller == nil }
    }

    /// Clearing a closed tab's view is not enough: anything else holding its document or view keeps the whole file in
    /// memory, hundreds of megabytes for a scanned book.
    @Test(.timeLimit(.minutes(1)), arguments: [ReaderPageAppearance.light, .dark])
    func aClosedTabLeavesMemory(_ appearance: ReaderPageAppearance) async throws {
        let urls = try makePDFs(count: 6, pages: 3)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
        let tabs = urls.enumerated().map { ViewerItem(id: "gone-\($0.offset)", title: "File \($0.offset).pdf", fileURL: $0.element) }
        try await withReader([tabs[0]]) { model, host, _, preferences in
            preferences.set(appearance.rawValue, forKey: ReaderPageAppearance.key)
            var closed: [ClosedTab] = []
            for (tab, url) in zip(tabs, urls) {
                model.viewerItem = tab
                let view = try await showPDF(url, in: host)
                #expect(host.window?.makeFirstResponder(view) == true)
                closed.append(ClosedTab(try #require(PDFControllers.controller(for: url))))
            }
            // A hidden tab, the tab in front, then the rest.
            for index in [1, 5] {
                model.closeTab(tabs[index])
                await released(host, "tab \(index)") { closed[index].isGone }
            }
            model.closeViewer()
            await released(host, "the reader") { closed.allSatisfy { $0.isGone } }
        }
    }

    /// Waits until PDFKit has let go. It finishes the page it is reading first, which has no fixed length: on a busy or
    /// slower Mac it took over five seconds. Something of ours that holds on never lets go, and meets the test's time limit.
    private func released(_ host: NSView, _ what: String, _ isGone: () -> Bool) async {
        while !isGone() {
            host.layoutSubtreeIfNeeded()
            do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
        }
        #expect(isGone(), "Closing \(what) left a document, its view or its controller in memory")
    }

    // MARK: - What a hidden tab keeps

    private func views<Kind: NSView>(_ kind: Kind.Type, in root: NSView) -> [Kind] {
        (root as? Kind).map { [$0] } ?? root.subviews.flatMap { views(kind, in: $0) }
    }

    /// The reader in a window, with a text field beside it that can take the keys.
    private func withReader(
        _ tabs: [ViewerItem], _ body: @MainActor (AppModel, NSView, NSTextField, UserDefaults) async throws -> Void
    ) async throws {
        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerHiddenTabState")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            for tab in tabs { model.viewerItem = tab }
            model.viewerWidth = 640

            let frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            let host = NSHostingView(
                rootView: MainView().environment(model).environment(Updater()).defaultAppStorage(preferences)
            )
            host.frame = frame
            let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 80, height: 22))
            let content = NSView(frame: frame)
            content.addSubview(host)
            content.addSubview(field)
            window.contentView = content
            defer { window.contentView = nil }
            try await body(model, host, field, preferences)
        }
    }

    private func showPDF(_ url: URL, in host: NSView) async throws -> LaerPDFView {
        @MainActor func shown() -> LaerPDFView? {
            pdfViews(in: host).first { $0.document?.documentURL == url && $0.window != nil }
        }
        try await settle(host) { shown() != nil && PDFControllers.controller(for: url)?.hasLoadedPDF == true }
        return try #require(shown())
    }

    /// Ten silent seconds of audio.
    private func makeAudio() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(component: "laer-tab-\(UUID()).wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 80_000))
        buffer.frameLength = 80_000
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        return url
    }

    @Test func mediaTabPausesAndKeepsItsPlaceWhileHidden() async throws {
        let audio = try makeAudio()
        let pdf = try makePDFs(count: 1)[0]
        defer { [audio, pdf].forEach { try? FileManager.default.removeItem(at: $0) } }
        let media = ViewerItem(id: "media", title: "Recording.wav", fileURL: audio)
        let slides = ViewerItem(id: "slides", title: "Slides.pdf", fileURL: pdf)

        try await withReader([slides, media]) { model, host, _, _ in
            @MainActor func player() -> AVPlayer? { views(AVPlayerView.self, in: host).first?.player }
            try await settle(host) { player()?.currentItem?.status == .readyToPlay }
            let playing = try #require(player())
            await playing.seek(to: CMTime(seconds: 4, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            playing.play()

            model.viewerItem = slides
            _ = try await showPDF(pdf, in: host)
            #expect(playing.rate == 0, "A hidden recording should pause")

            model.viewerItem = media
            try await settle(host) { self.pdfViews(in: host).isEmpty && player()?.currentItem?.status == .readyToPlay }
            #expect(player() === playing)
            #expect((player()?.currentTime().seconds ?? 0) >= 4, "The recording should resume where it was left")
        }
    }

    /// An image, and an Office original whose conversion failed: both keep their preview, with its scroll, zoom and page.
    @Test(arguments: ["png", "docx"])
    func quickLookTabKeepsItsPreviewWhileHidden(_ kind: String) async throws {
        let file = FileManager.default.temporaryDirectory.appending(component: "laer-tab-\(UUID()).\(kind)")
        if kind == "png" {
            let bitmap = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
        } else {
            try Data("Synthetic Office file".utf8).write(to: file)
        }
        let pdf = try makePDFs(count: 1)[0]
        defer { [file, pdf].forEach { try? FileManager.default.removeItem(at: $0) } }
        let preview = ViewerItem(id: "preview-\(kind)", title: "Preview.\(kind)", fileURL: file)
        let slides = ViewerItem(id: "slides", title: "Slides.pdf", fileURL: pdf)

        try await withReader([slides, preview]) { model, host, _, _ in
            try await settle(host, attempts: 2000) { !self.views(QLPreviewView.self, in: host).isEmpty }
            let shown = try #require(views(QLPreviewView.self, in: host).first)

            model.viewerItem = slides
            _ = try await showPDF(pdf, in: host)
            model.viewerItem = preview
            try await settle(host) { self.pdfViews(in: host).isEmpty }
            #expect(views(QLPreviewView.self, in: host).first === shown)
            #expect(!model.office.isConverting(preview.id), "Coming back should not convert a failed file again")
        }
    }

    @Test func newTabKeepsItsExpandedRecentFilesWhileHidden() async throws {
        let pdf = try makePDFs(count: 1)[0]
        defer { try? FileManager.default.removeItem(at: pdf) }
        let slides = ViewerItem(id: "slides", title: "Slides.pdf", fileURL: pdf)

        try await withReader([slides]) { model, host, _, _ in
            model.recentFiles = (1...6).map {
                RecentFile(resource: Resource(elementId: $0, elementType: "LearningToolElement", title: "Tide table \($0).pdf", courseId: 31),
                           openedAt: Date(timeIntervalSinceNow: -Double($0) * 60))
            }
            @MainActor func more() -> AnyObject? {
                AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "newTab.recentMore" }
            }
            _ = try await showPDF(pdf, in: host)
            model.viewerItem = slides
            model.openNewTab()
            let opened = try #require(model.viewerItem)
            try await settle(host) { more() != nil }
            _ = try #require(more()).accessibilityPerformPress?()
            try await settle(host) { more().flatMap { AccessibilityTree.label(of: $0) } == "Show less" }
            #expect(more().flatMap { AccessibilityTree.label(of: $0) } == "Show less")

            model.viewerItem = slides
            _ = try await showPDF(pdf, in: host)
            model.viewerItem = opened
            try await settle(host) { self.pdfViews(in: host).isEmpty && more() != nil }
            #expect(more().flatMap { AccessibilityTree.label(of: $0) } == "Show less")
        }
    }

    private final class PartialOfficePreview: OfficePreviewSource {
        var coverPDF: Data?
        var capturedPages: [Data] = []
        var isFinished = false
    }

    /// The conversion finished while its tab was hidden, so the panel comes back to the finished file and no job.
    @Test(arguments: [false, true])
    func returningToAnOfficeTabShowsThePagesThatArrivedWhileHidden(coverOnly: Bool) async throws {
        let finished = try makePDFs(count: 1, pages: 6)[0]
        defer { try? FileManager.default.removeItem(at: finished) }
        let page = readerFindFixture(pages: 1)
        let office = PartialOfficePreview()
        if coverOnly { office.coverPDF = page } else { office.capturedPages = [page, page, page] }
        let controller = PDFController(fileId: "office-hidden-\(UUID())")
        defer { controller.tearDown() }
        controller.showPages(from: office)
        let left = coverOnly ? 0 : 2
        controller.go(toPage: left)
        controller.hasOpenedInitialPage = true
        controller.appliedPageRequest = .init(startPage: nil, pageRequest: nil, searchMatch: nil)
        let watched = controller.findRevision

        try await withTestModel { model in
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 700),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            let host = NSHostingView(rootView: PDFPanel(
                url: finished, fileId: "office-hidden", startPage: nil, pageRequest: nil, searchMatch: nil,
                isCurrent: true, isVisible: true, office: nil, firstPDFPage: nil, matchingPages: [], focusRequest: nil,
                usesNewUI: true, showsDrawer: false, drawerSection: .constant(.pages), citationReadings: [],
                isSlideDeck: true, controller: controller, openCitation: { _ in }, setFindTarget: { _, _ in }
            ).environment(model))
            window.contentView = host
            defer { window.contentView = nil }
            try await settle(host) { controller.hasLoadedPDF }

            #expect(controller.pageCount == 6)
            #expect(controller.view.document?.pageCount == 6)
            #expect(controller.pageIndex == left, "The reader should stay on the page it was left on")
            #expect(controller.allowsRotation)
            #expect(controller.findRevision != watched, "Find should search the pages that arrived")
        }
    }

    /// The finished file replaces the preview a hidden Office tab was left on, with text selected over two of its pages.
    @Test func selectionAcrossOfficePagesSurvivesTheFinishedFile() async throws {
        let finished = try makePDFs(count: 1, pages: 3)[0]
        defer { try? FileManager.default.removeItem(at: finished) }
        let source = try #require(PDFDocument(url: finished))
        let office = PartialOfficePreview()
        office.capturedPages = try (0..<2).map { index in
            let single = PDFDocument()
            let page = try #require(source.page(at: index)?.copy() as? PDFPage)
            single.insert(page, at: 0)
            return try #require(single.dataRepresentation())
        }
        let controller = PDFController(fileId: "office-selection-\(UUID())")
        defer { controller.tearDown() }
        controller.showPages(from: office)
        let preview = try #require(controller.view.document)
        let first = try #require(preview.page(at: 0))
        let second = try #require(preview.page(at: 1))
        let selection = try #require(preview.selection(from: first, atCharacterIndex: 8, to: second, atCharacterIndex: 12))
        controller.view.setCurrentSelection(selection, animate: false)
        let selected = try #require(controller.view.currentSelection?.string)
        try #require(controller.view.currentSelection?.pages.count == 2)

        await controller.load(finished)

        let document = try #require(controller.view.document)
        #expect(document !== preview && document.pageCount == 3)
        #expect(controller.view.currentSelection?.string == selected)
        #expect(controller.view.currentSelection?.pages.map { document.index(for: $0) } == [0, 1])
    }

    private final class PanelLife {}

    /// A tab left while it loads and reopened at another page, whose first load then ends last.
    @Test func aLoadLeftBehindKeepsTheNewerPageRequest() async throws {
        let file = try makePDFs(count: 1)[0]
        // Opening a pipe waits for a writer, which holds the first load until the test lets it go.
        let slow = FileManager.default.temporaryDirectory.appending(component: "laer-tab-\(UUID()).pdf")
        try #require(mkfifo(slow.path, 0o600) == 0)
        @MainActor func letGo() {
            let writer = open(slow.path, O_WRONLY | O_NONBLOCK)
            if writer >= 0 { close(writer) }
        }
        defer {
            letGo()
            [file, slow].forEach { try? FileManager.default.removeItem(at: $0) }
        }
        let controller = PDFController(fileId: "left-behind-\(UUID())")
        defer { controller.tearDown() }

        try await withTestModel { model in
            @MainActor func panel(_ url: URL, startPage: Int, life: PanelLife) -> AnyView {
                AnyView(PDFPanel(
                    url: url, fileId: "left-behind", startPage: startPage, pageRequest: UUID(), searchMatch: nil,
                    isCurrent: true, isVisible: true, office: nil, firstPDFPage: nil, matchingPages: [], focusRequest: nil,
                    usesNewUI: true, showsDrawer: false, drawerSection: .constant(.pages), citationReadings: [],
                    isSlideDeck: false, controller: controller, openCitation: { _ in _ = life }, setFindTarget: { _, _ in }
                ).environment(model))
            }
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 700),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            let host = NSHostingView(rootView: AnyView(Color.clear))
            window.contentView = host
            defer { window.contentView = nil }

            // The first panel's load is over once nothing holds that panel any more.
            weak var firstPanel: PanelLife?
            do {
                let life = PanelLife()
                firstPanel = life
                host.rootView = panel(slow, startPage: 1, life: life)
            }
            host.layoutSubtreeIfNeeded()
            host.rootView = AnyView(Color.clear)
            host.layoutSubtreeIfNeeded()
            host.rootView = panel(file, startPage: 4, life: PanelLife())
            try await settle(host, attempts: 1000) { controller.hasLoadedPDF && controller.pageIndex == 4 }
            try #require(controller.pageIndex == 4)
            try #require(firstPanel != nil, "The first load should still be running")

            try await settle(host, attempts: 1000) {
                letGo()
                return firstPanel == nil
            }
            try #require(firstPanel == nil, "The first load should have ended")
            #expect(controller.pageIndex == 4)
            #expect(controller.appliedPageRequest?.startPage == 4)
        }
    }

    /// The two ways the reader grows without the page growing with it.
    enum ReaderGrowth: CaseIterable {
        case expand, focusMode

        @MainActor func set(_ grown: Bool, in model: AppModel) {
            switch self {
            case .expand: model.viewerIsFull = grown
            case .focusMode: model.setReaderFocused(grown)
            }
        }
    }

    /// Where the reader's width ends up, against the split it started in.
    enum ReaderWidth {
        case split, widerSplit, grown, narrower

        func matches(_ width: CGFloat, split: CGFloat) -> Bool {
            switch self {
            case .split: abs(width - split) < 1
            case .widerSplit: width > split + 20 && width < split + 100
            case .grown: width > split + 100
            case .narrower: width < split - 20
            }
        }
    }

    /// Two long PDFs in the split, the first one at `page`; far in, focus mode's smaller page margins add up.
    /// `show` puts a tab in front and waits for its width, so what follows sees the finished layout.
    private func withTwoPDFs(
        page: Int = 50,
        _ body: @MainActor (_ model: AppModel, _ host: NSView, _ first: LaerPDFView,
                            _ show: (_ first: Bool, _ width: ReaderWidth) async throws -> Void) async throws -> Void
    ) async throws {
        let urls = try makePDFs(count: 2, pages: 60)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
        let tabs = urls.enumerated().map { ViewerItem(id: "grow-\($0.offset)", title: "File \($0.offset).pdf", fileURL: $0.element) }
        try await withReader([tabs[1], tabs[0]]) { model, host, _, _ in
            let first = try await showPDF(urls[0], in: host)
            let controller = try #require(PDFControllers.controller(for: urls[0]))
            controller.go(toPage: page)
            try await settle(host) { controller.pageIndex == page }
            try #require(controller.pageIndex == page && first.autoScales)
            let split = first.bounds.width
            var placeLeft: (page: PDFPage, point: CGPoint)?
            try await body(model, host, first) { showsFirst, width in
                if !showsFirst, first.isInTab { placeLeft = first.topPlace }
                model.viewerItem = tabs[showsFirst ? 0 : 1]
                let view = try await showPDF(urls[showsFirst ? 0 : 1], in: host)
                @MainActor func isLaidOut() -> Bool { width.matches(view.bounds.width, split: split) }
                try await settle(host) { isLaidOut() }
                try #require(isLaidOut(), "The reader is \(view.bounds.width) pt wide, and was \(split) in the split, not \(width)")
                if showsFirst, let left = placeLeft {
                    placeLeft = nil
                    @MainActor func drift() -> CGFloat {
                        let spot = first.convert(left.point, from: left.page)
                        return (first.isFlipped ? spot.y : first.bounds.height - spot.y) - first.topContentInset
                    }
                    // Focus mode has no margin above a page, so a page may move by that much.
                    try await settle(host) { abs(drift()) < 12 }
                    #expect(abs(drift()) < 12, "The text moved \(drift()) pt while its tab was hidden")
                }
            }
        }
    }

    /// Expanding the reader or entering focus mode never zooms the page, and back in the split it fits again
    /// (ui-redesign.md, Reader), whichever tab was in front for either.
    @Test(arguments: ReaderGrowth.allCases, [0, 50])
    func aHiddenFittedPageKeepsItsSizeAsTheReaderGrows(_ growth: ReaderGrowth, page: Int) async throws {
        try await withTwoPDFs(page: page) { model, _, first, show in
            let fitted = first.scaleFactor
            @MainActor func expectFitted(_ comment: Comment) {
                #expect(abs(first.scaleFactor - fitted) < 0.001, comment)
                #expect(first.autoScales, comment)
            }

            try await show(false, .split)
            growth.set(true, in: model)
            try await show(false, .grown)
            try await show(true, .grown)
            #expect(abs(first.scaleFactor - fitted) < 0.001, "Growing while hidden zoomed from \(fitted) to \(first.scaleFactor)")
            growth.set(false, in: model)
            try await show(true, .split)
            expectFitted("Grown while hidden, back in the split in front")

            growth.set(true, in: model)
            try await show(true, .grown)
            try await show(false, .grown)
            growth.set(false, in: model)
            try await show(false, .split)
            try await show(true, .split)
            expectFitted("Grown in front, back in the split while hidden")

            try await show(false, .split)
            growth.set(true, in: model)
            try await show(false, .grown)
            growth.set(false, in: model)
            try await show(false, .split)
            try await show(true, .split)
            expectFitted("Grown and back in the split while hidden")
        }
    }

    @Test(arguments: ReaderGrowth.allCases)
    func aHiddenPageZoomedByHandKeepsItsZoomAsTheReaderGrows(_ growth: ReaderGrowth) async throws {
        try await withTwoPDFs { model, _, first, show in
            @MainActor func expectZoom(_ zoom: CGFloat, _ comment: Comment) {
                #expect(abs(first.scaleFactor - zoom) < 0.001, comment)
                #expect(!first.autoScales, comment)
            }
            first.scaleFactor = 0.6
            try await show(false, .split)
            growth.set(true, in: model)
            try await show(false, .grown)
            try await show(true, .grown)
            expectZoom(0.6, "Zoomed in the split, grown while hidden")

            first.scaleFactor = 0.7
            try await show(false, .grown)
            growth.set(false, in: model)
            try await show(false, .split)
            try await show(true, .split)
            expectZoom(0.7, "Zoomed while grown, back in the split while hidden")
        }
    }

    /// Zooming a page after the reader grew around it ends its fit, even if it is hidden before the reader shrinks.
    @Test(arguments: ReaderGrowth.allCases)
    func aPageZoomedAfterTheReaderGrewIsNotFittedAgain(_ growth: ReaderGrowth) async throws {
        try await withTwoPDFs { model, _, first, show in
            growth.set(true, in: model)
            try await show(true, .grown)
            first.scaleFactor = 0.6
            try await show(false, .grown)
            growth.set(false, in: model)
            try await show(false, .split)
            try await show(true, .split)
            #expect(abs(first.scaleFactor - 0.6) < 0.001)
            #expect(!first.autoScales)
        }
    }

    /// Back in the split, a page that fitted fits again even when the split was widened before its tab came back.
    @Test(arguments: ReaderGrowth.allCases)
    func aHiddenFittedPageFitsASplitWidenedAfterTheReaderShrank(_ growth: ReaderGrowth) async throws {
        try await withTwoPDFs { model, _, first, show in
            let fitted = first.scaleFactor
            growth.set(true, in: model)
            try await show(true, .grown)
            try await show(false, .grown)
            growth.set(false, in: model)
            try await show(false, .split)
            model.viewerWidth = 700
            try await show(false, .widerSplit)
            try await show(true, .widerSplit)
            let wider = first.scaleFactor
            #expect(wider > fitted + 0.05 && first.autoScales, "Grown in front: \(wider), fitted at \(fitted) before")

            // Both changes while hidden, then the split narrowed so the fit has to follow again.
            try await show(false, .widerSplit)
            growth.set(true, in: model)
            try await show(false, .grown)
            growth.set(false, in: model)
            model.viewerWidth = 640
            try await show(false, .split)
            try await show(true, .split)
            #expect(abs(first.scaleFactor - fitted) < 0.001 && first.autoScales, "Grown while hidden: \(first.scaleFactor)")

            // Growing once more before the tab comes back keeps the size it was last seen at.
            growth.set(true, in: model)
            try await show(true, .grown)
            try await show(false, .grown)
            growth.set(false, in: model)
            try await show(false, .split)
            growth.set(true, in: model)
            try await show(false, .grown)
            try await show(true, .grown)
            #expect(abs(first.scaleFactor - fitted) < 0.001, "Grown twice: \(first.scaleFactor)")
        }
    }

    /// Switching tabs before the reader has narrowed again hides the page while it still looks grown.
    @Test(arguments: ReaderGrowth.allCases)
    func aFittedPageHiddenAsTheReaderShrinksFitsAWidenedSplit(_ growth: ReaderGrowth) async throws {
        try await withTwoPDFs { model, host, first, show in
            let fitted = first.scaleFactor
            growth.set(true, in: model)
            try await show(true, .grown)
            // The reader hears of the change with the page in front, and the tab changes before the next layout.
            growth.set(false, in: model)
            await Task.yield()
            try #require(first.isInTab && first.bounds.width > host.bounds.width / 2)
            try await show(false, .split)
            model.viewerWidth = 700
            try await show(false, .widerSplit)
            try await show(true, .widerSplit)
            #expect(first.scaleFactor > fitted + 0.05 && first.autoScales, "\(first.scaleFactor), fitted at \(fitted) before")
        }
    }

    /// A hiding tab saves its place when its panel goes and when its view leaves the window, in either order.
    @Test(arguments: ReaderGrowth.allCases)
    func aFitReleasedBeforeTheViewLeavesTheWindowIsKept(_ growth: ReaderGrowth) async throws {
        try await withTwoPDFs { model, _, first, show in
            let fitted = first.scaleFactor
            growth.set(true, in: model)
            try await show(true, .grown)
            let url = try #require(first.document?.documentURL)
            let controller = try #require(PDFControllers.controller(for: url))
            growth.set(false, in: model)
            // The panel went first; `show` then takes the view out of the window.
            controller.saveViewport()
            controller.releaseHiddenFit()
            try await show(false, .split)
            model.viewerWidth = 700
            try await show(false, .widerSplit)
            try await show(true, .widerSplit)
            #expect(first.scaleFactor > fitted + 0.05 && first.autoScales, "\(first.scaleFactor), fitted at \(fitted) before")
        }
    }

    @Test(arguments: ReaderGrowth.allCases)
    func aHiddenPageZoomedByHandKeepsItsZoomInAWidenedSplit(_ growth: ReaderGrowth) async throws {
        try await withTwoPDFs { model, _, first, show in
            growth.set(true, in: model)
            try await show(true, .grown)
            first.scaleFactor = 0.6
            try await show(false, .grown)
            growth.set(false, in: model)
            try await show(false, .split)
            model.viewerWidth = 700
            try await show(false, .widerSplit)
            try await show(true, .widerSplit)
            #expect(abs(first.scaleFactor - 0.6) < 0.001 && !first.autoScales)
        }
    }

    /// The reader can stay expanded and still end up no wider than it was, in a smaller window.
    @Test func aHiddenFittedPageFitsAnExpandedReaderNarrowerThanTheSplitWas() async throws {
        try await withTwoPDFs { model, host, first, show in
            let fitted = first.scaleFactor
            model.viewerIsFull = true
            try await show(true, .grown)
            try await show(false, .grown)
            host.setFrameSize(CGSize(width: 640, height: 800))
            try await show(false, .narrower)
            try await show(true, .narrower)
            #expect(first.scaleFactor < fitted - 0.05 && first.autoScales, "\(first.scaleFactor), fitted at \(fitted) before")
        }
    }

    /// Switching the interface builds a new panel on the same document. The old one, going away last, took the file from the
    /// new one, and Mark up, the page list and Find went with it.
    @Test func switchingTheInterfaceKeepsTheFileButtons() async throws {
        try await withTestModel { model in
            let url = try writeFindFixturePDF(pages: 3)
            defer { try? FileManager.default.removeItem(at: url) }
            let (preferences, suite) = try makeTestDefaults("LaerInterfaceSwitch")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            model.viewerItem = ViewerItem(id: "switched", title: "Notes.pdf", fileURL: url)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 680, height: 760), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let find = ReaderFind()
            let host = NSHostingView(rootView: FileViewerHost(onToggleFull: {}, find: find)
                .environment(model).environment(model.navigation).defaultAppStorage(preferences))
            window.contentView = host
            defer { window.contentView = nil }
            @MainActor func shows(_ id: String) -> Bool {
                AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == id } != nil
            }
            let buttons = ["viewer.markup", "viewer.pages", "viewer.find"]
            @MainActor func waitForButtons() async {
                await waitUntil(timeout: .seconds(2)) { host.layoutSubtreeIfNeeded(); return buttons.allSatisfy(shows) }
            }
            await waitForButtons()
            try #require(buttons.allSatisfy(shows))
            for _ in 0..<2 {
                preferences.set(false, forKey: HomeInterface.preferenceKey)
                await waitUntil(timeout: .seconds(2)) { host.layoutSubtreeIfNeeded(); return !shows("viewer.markup") }
                preferences.set(true, forKey: HomeInterface.preferenceKey)
                await waitForButtons()
                #expect(buttons.filter { !shows($0) } == [])
            }
        }
    }

    @Test func pairedReadingKeepsTheKeysUntilItCloses() async throws {
        let urls = try makePDFs(count: 2)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
        let slides = ViewerItem(id: "slides", title: "Slides.pdf", fileURL: urls[0])
        let reading = ViewerItem(id: "reading", title: "Reading.pdf", fileURL: urls[1])

        try await withReader([reading, slides]) { model, host, _, preferences in
            let slidesView = try await showPDF(urls[0], in: host)
            model.showCitedReading(reading)
            let readingView = try await showPDF(urls[1], in: host)
            let window = try #require(host.window)
            #expect(window.makeFirstResponder(readingView))

            // Hiding the controls updates the slides' view, which is not a reason to take the keys.
            let inset = slidesView.topContentInset
            #expect(inset > 0)
            preferences.set(false, forKey: LaerScenePreferences.showsReaderControlsKey)
            try await settle(host) { slidesView.topContentInset != inset }
            #expect(slidesView.topContentInset != inset)
            #expect(window.firstResponder === readingView)

            model.closeCitedReading()
            try await settle(host) { self.pdfViews(in: host).count == 1 && window.firstResponder === slidesView }
            #expect(window.firstResponder === slidesView, "The slides take the keys when the reading closes")
        }
    }

    @Test func returningToAPDFTabLeavesTheKeysInATextField() async throws {
        let audio = try makeAudio()
        let pdf = try makePDFs(count: 1)[0]
        defer { [audio, pdf].forEach { try? FileManager.default.removeItem(at: $0) } }
        let media = ViewerItem(id: "media", title: "Recording.wav", fileURL: audio)
        let slides = ViewerItem(id: "slides", title: "Slides.pdf", fileURL: pdf)

        try await withReader([media, slides]) { model, host, field, _ in
            let view = try await showPDF(pdf, in: host)
            let window = try #require(host.window)
            #expect(window.makeFirstResponder(view))
            model.viewerItem = media
            try await settle(host) { self.pdfViews(in: host).isEmpty }
            #expect(LaerPDFView.holdingKeys(in: window) == nil, "The keys would scroll a hidden page")
            #expect(window.makeFirstResponder(field))
            let editor = try #require(field.currentEditor())

            model.viewerItem = slides
            #expect(try await showPDF(pdf, in: host) === view)
            #expect(window.firstResponder === editor, "Typing should stay in the text field")
        }
    }

    @Test func pageNumberStillShowsOnReturningToTheFirstPage() async throws {
        let urls = try makePDFs(count: 2)
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
        let tabs = urls.enumerated().map { ViewerItem(id: "label-\($0.offset)", title: "File \($0.offset).pdf", fileURL: $0.element) }

        try await withReader(tabs) { model, host, _, _ in
            _ = try await showPDF(urls[1], in: host)
            let controller = try #require(PDFControllers.controller(for: urls[1]))
            @MainActor func label() -> String? {
                AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "viewer.pdf.page" }
                    .flatMap { AccessibilityTree.label(of: $0) ?? AccessibilityTree.text(of: $0) }
            }
            controller.go(toPage: 3)
            try await settle(host) { label() == "Page 4 of 6" }
            #expect(label() == "Page 4 of 6")
            model.viewerItem = tabs[0]
            _ = try await showPDF(urls[0], in: host)
            model.viewerItem = tabs[1]
            _ = try await showPDF(urls[1], in: host)
            controller.go(toPage: 0)
            try await settle(host) { label() == "Page 1 of 6" }
            #expect(label() == "Page 1 of 6")
        }
    }
}
