import AppKit
import PDFKit
import SwiftUI
import Testing
@testable import Laer

/// Focus mode, as Preview's View ▸ Hide Toolbar: the open file fills the window and leaving it shows the window as
/// it was (owner, 9 Dec 2026; docs/ui-redesign.md, Reader).
@MainActor
struct ReaderFocusModeTests {
    /// The first page's edge sits as far below the title bar as Preview's at the same zoom, measured in Preview with its
    /// toolbar hidden and the document scrolled to its top (10 Dec 2026), to its half-pixel rounding.
    @Test(arguments: [(0.354, 4.0), (0.531, 6.0), (0.708, 7.5), (0.886, 10.0), (1.328, 14.0), (1.770, 19.0)])
    func theFirstPageSitsWherePreviewPutsIt(scale: CGFloat, previewGap: CGFloat) {
        let gap = ReaderFocusChrome.firstPageGap(atScale: scale)
        #expect(abs(gap - previewGap) <= 0.5, "\(gap)pt at zoom \(scale); Preview's is \(previewGap)pt")
    }

    @Test func focusModeNeedsAFileToRead() async throws {
        try await withTestModel { model in
            model.setReaderFocused(true)
            #expect(!model.readerIsFocused, "Nothing is open")

            model.openNewTab()
            model.setReaderFocused(true)
            #expect(!model.readerIsFocused, "A New tab has nothing to read")

            model.viewerItem = ViewerItem(id: "site", title: "Lab booking", fileURL: nil,
                                          websiteURL: URL(string: "https://example.itslearning.com/page"))
            model.setReaderFocused(true)
            #expect(!model.readerIsFocused, "A file that only opens on the website has nothing to read")

            model.viewerItem = ViewerItem(id: "notes", title: "Notes.pdf", fileURL: nil)
            model.setReaderFocused(true)
            #expect(model.readerIsFocused)
        }
    }

    /// Reviewer, 10 Dec 2026: View ▸ Exit Focus Mode clicked with the mouse slid, and the window's title stayed over the
    /// returning controls. Only a click on the reader's control slides, and only on the way in; the rest snap.
    @Test func onlyAClickOnTheReadersControlSlidesIn() async throws {
        try await withTestModel { model in
            model.viewerItem = ViewerItem(id: "notes", title: "Notes.pdf", fileURL: nil)
            model.toggleReaderFocus()
            #expect(model.readerIsFocused && model.readerFocusSlideCount == 0, "A menu command or key snaps in")
            model.toggleReaderFocus()
            #expect(!model.readerIsFocused && model.readerFocusSlideCount == 0, "A menu command snaps out")

            model.setReaderFocused(true, slides: true)
            #expect(model.readerFocusSlideCount == 1, "A click on the control slides in")
            model.setReaderFocused(false, slides: true)
            #expect(!model.readerIsFocused && model.readerFocusSlideCount == 1, "Leaving never slides")
        }
    }

    @Test func switchingFilesKeepsFocusModeAndLeavingTheFileEndsIt() async throws {
        try await withTestModel { model in
            let estuary = ViewerItem(id: "estuary", title: "Estuary.pdf", fileURL: nil)
            let tides = ViewerItem(id: "tides", title: "Tides.pdf", fileURL: nil)
            model.viewerItem = estuary
            model.viewerItem = tides
            model.setReaderFocused(true)

            model.viewerItem = estuary
            #expect(model.readerIsFocused, "Another tab keeps focus mode; the title follows it")

            model.openNewTab()
            #expect(!model.readerIsFocused, "A New tab ends it")

            model.viewerItem = estuary
            model.setReaderFocused(true)
            model.navigation.show(.calendar)
            #expect(!model.readerIsFocused, "Another screen ends it so the screen shows")

            model.setReaderFocused(true)
            model.closeViewer()
            #expect(!model.readerIsFocused, "Closing the reader ends it")
        }
    }

    @Test(arguments: [
        ("Notes.pdf", 1 as Int?, 15 as Int?, "Notes.pdf – Page 2 of 15"),
        ("Notes.pdf", 0, 1, "Notes.pdf – Page 1 of 1"),
        // Still loading, or not a paged document.
        ("Notes.pdf", 0, 0, "Notes.pdf"),
        ("Photo.jpg", nil, nil, "Photo.jpg"),
    ])
    func titleNamesTheFileAndThePageInView(title: String, page: Int?, count: Int?, shown: String) {
        #expect(ReaderFocusTitle.text(title: title, page: page, pageCount: count) == shown)
    }

    /// The document fills the window under a title bar holding only the title, and leaving puts it back exactly.
    @Test func theDocumentFillsTheWindowAndLeavingRestoresTheLayout() async throws {
        try await withTestModel { model in
            let url = try writeFindFixturePDF()
            defer { try? FileManager.default.removeItem(at: url) }
            let (preferences, suite) = try makeTestDefaults("LaerReaderFocus")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            model.viewerItem = ViewerItem(id: "estuary", title: "Estuary.pdf", fileURL: url)
            model.viewerItem = ViewerItem(id: "tides", title: "Tides.pdf", fileURL: url)
            model.viewerWidth = 600

            let size = CGSize(width: 1180, height: 760)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            let host = NSHostingView(rootView: MainView().environment(model).environment(Updater())
                .defaultAppStorage(preferences))
            window.contentView = host
            defer { window.contentView = nil }

            @MainActor func pdfView() -> LaerPDFView? {
                descendants(of: host).compactMap { $0 as? LaerPDFView }.first { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
            }
            /// From the window's top-left corner.
            @MainActor func frame() -> CGRect? {
                guard let view = pdfView() else { return nil }
                let rect = view.convert(view.bounds, to: nil)
                return CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
            }
            @MainActor func texts() -> [String] { AccessibilityTree.texts(in: host) }

            try await settle(host) { (pdfView()?.document?.pageCount ?? 0) > 0 }
            let split = try #require(frame())
            #expect(split.minX > 400 && split.minY >= Size.topBar, "Reader beside the course at rest: \(split)")
            #expect(texts().contains("Tides.pdf"), "The file tab shows at rest")

            model.setReaderFocused(true)
            let pages = try #require(pdfView()?.document?.pageCount)
            let title = "Tides.pdf – Page 1 of \(pages)"
            try await settle(host) { (frame()?.minX ?? .infinity) < 100 && window.title == title }
            let focused = try #require(frame())
            // The document reaches every edge of the window, as Preview's does, with no gutter beside the pages
            // (owner, 10 Dec 2026), keeping the title bar clear above the first page.
            #expect(focused.minX < 1 && focused.maxX > size.width - 1 && focused.maxY > size.height - 1, "\(focused)")
            #expect(focused.minY < 1, "The document scrolls under the title bar: \(focused)")
            // The first page's edge sits as far down the window as Preview's does at the same zoom.
            @MainActor func pageTop() -> CGFloat? {
                guard let view = pdfView(), let page = view.document?.page(at: 0) else { return nil }
                let rect = view.convert(view.convert(page.bounds(for: .cropBox), from: page), to: nil)
                return size.height - rect.maxY
            }
            @MainActor func expectedTop() -> CGFloat {
                ReaderFocusChrome.titleBarHeight + ReaderFocusChrome.firstPageGap(atScale: pdfView()?.scaleFactor ?? 1)
            }
            try await settle(host) { abs((pageTop() ?? .infinity) - expectedTop()) < 1 }
            let top = try #require(pageTop())
            #expect(abs(top - expectedTop()) < 1,
                    "The first page's edge is \(top)pt down a window; Preview's is \(expectedTop()) at scale \(pdfView()?.scaleFactor ?? 0), inset \(pdfView()?.topContentInset ?? -1), scroll \(pdfView()?.documentScrollView?.contentInsets.top ?? -1) offset \(pdfView()?.documentScrollView?.contentView.bounds.origin.y ?? -1)")
            // Scrolling down the document and back up to its top brings the first page back to the same place, as the
            // scroll view stops it there itself (reviewer, 10 Dec 2026).
            @MainActor func scrollToEnd(top: Bool) throws {
                let scroll = try #require(pdfView()?.documentScrollView)
                let clip = scroll.contentView
                let far: CGFloat = top == (clip.documentView?.isFlipped ?? true) ? -1e6 : 1e6
                clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: CGPoint(x: clip.bounds.minX, y: far), size: clip.bounds.size)).origin)
                scroll.reflectScrolledClipView(clip)
            }
            try scrollToEnd(top: false)
            try await settle(host) { (pageTop() ?? 0) < 0 }
            try scrollToEnd(top: true)
            try await settle(host) { (pageTop() ?? 0) > 0 }
            let topAgain = try #require(pageTop())
            #expect(abs(topAgain - top) < 1, "Back at the top the first page's edge is \(topAgain)pt down; it was \(top)")
            // The same after a zoom, at the zoom's own place.
            let zoomed = try #require(pdfView())
            zoomed.scaleFactor *= 1.6
            try scrollToEnd(top: false)
            try await settle(host) { (pageTop() ?? 0) < 0 }
            try scrollToEnd(top: true)
            try await settle(host) { (pageTop() ?? 0) > 0 }
            #expect(abs((pageTop() ?? .infinity) - expectedTop()) < 1,
                    "Zoomed and back at the top the first page's edge is \(pageTop() ?? -1)pt down; Preview's is \(expectedTop())")
            zoomed.scaleFactor /= 1.6
            let scale = try #require(pdfView()?.scaleFactor)
            let focusInset = ReaderFocusChrome.pageInset(atScale: scale)
            #expect(window.title == title)
            #expect(!texts().contains("Home"), "The sidebar is hidden")
            #expect(AccessibilityTree.first(in: host) { AccessibilityTree.label(of: $0) == "Close file" } == nil,
                    "The reader controls are hidden")

            model.setReaderFocused(false)
            try await settle(host) { frame() == split }
            #expect(frame() == split, "Leaving puts the reader back where it was")
            try await settle(host) { pdfView()?.topContentInset != focusInset }
            #expect(pdfView()?.topContentInset != focusInset, "The title bar's inset stays after focus mode")
            #expect(window.title != title)
            #expect(model.viewerWidth == 600 && !model.viewerIsFull && model.viewerTabs.count == 2)
        }
    }

    /// Owner, 22 Dec 2026: "zomming in jumps the text downward zooming out jumps the text upward". The room above the
    /// first page depends on the zoom, and taking the new zoom's room once the pinch had settled moved the text with it.
    @Test func aPinchKeepsTheTextUnderThePointer() async throws {
        try await withTestModel { model in
            let url = try writeFindFixturePDF(pages: 6)
            defer { try? FileManager.default.removeItem(at: url) }
            let (preferences, suite) = try makeTestDefaults("LaerReaderFocusPinch")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            model.viewerItem = ViewerItem(id: "tides", title: "Tides.pdf", fileURL: url)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            let host = NSHostingView(rootView: MainView().environment(model).environment(Updater())
                .defaultAppStorage(preferences))
            window.contentView = host
            defer { window.contentView = nil }
            @MainActor func pdfView() -> LaerPDFView? { descendants(of: host).compactMap { $0 as? LaerPDFView }.first }
            try await settle(host) { (pdfView()?.document?.pageCount ?? 0) > 0 }
            model.setReaderFocused(true)
            try await settle(host) { (pdfView()?.frame.width ?? 0) > 1100 && pdfView()?.titleFade != nil }
            let pdf = try #require(pdfView())
            let scroll = try #require(pdf.documentScrollView), clip = scroll.contentView
            let pointer = CGPoint(x: 590, y: 380)
            HeldPointer.hold(at: pointer, in: window)
            defer { HeldPointer.release() }

            // Pages scrolled `down` points from the top of the document, then pinched in eight steps.
            for (down, scale, step) in [(300.0, 2.0, 0.1), (300, 5, -0.1), (1200, 2, 0.1), (1200, 5, -0.1),
                                        (0, 1, 0.1), (0, 1, 0.002), (0, 3, -0.1)] {
                let pinch: Comment = "Pinched by \(step) a step from \(scale)x, \(down)pt down"
                pdf.scaleFactor = scale
                try await settle(host) { abs(pdf.topContentInset - ReaderFocusChrome.pageInset(atScale: scale)) < 0.01 }
                let top = clip.constrainBoundsRect(NSRect(origin: CGPoint(x: clip.bounds.minX, y: -1e6), size: clip.bounds.size)).origin
                clip.scroll(to: CGPoint(x: top.x, y: top.y + down))
                scroll.reflectScrolledClipView(clip)
                let place = pdf.convert(pointer, from: nil)
                let page = try #require(pdf.page(for: place, nearest: true))
                let spot = pdf.convert(place, to: page)
                let target = try #require(pdf.hitTest(place))

                var settled = false
                let observer = NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification,
                                                                      object: scroll, queue: nil) { _ in
                    MainActor.assumeIsolated { settled = true }
                }
                defer { NotificationCenter.default.removeObserver(observer) }
                @MainActor func send(_ amount: CGFloat, _ phase: NSEvent.Phase) { target.magnify(with: PinchEvent(amount, phase)) }
                send(0, .began)
                for _ in 0..<8 { send(step, .changed) }
                send(0, .ended)
                let insetAsItEnds = scroll.contentInsets.top
                try await settle(host, attempts: 200) { settled }
                try #require(settled, pinch)
                // The panel may rest the first page a turn after it hears of the zoom.
                await withCheckedContinuation { turn in DispatchQueue.main.async { turn.resume() } }

                #expect((step > 0) == (pdf.scaleFactor > scale), pinch)
                #expect(insetAsItEnds == scroll.contentInsets.top, pinch)
                if down == 0, step < 0 {
                    // Zoomed out past the top of the document: the first page takes its rest.
                    let first = try #require(pdf.document?.page(at: 0))
                    let edge = pdf.bounds.height - pdf.convert(first.bounds(for: .cropBox), from: first).maxY
                    #expect(abs(edge - ReaderFocusChrome.pageInset(atScale: pdf.scaleFactor)) < 1, pinch)
                } else {
                    let moved = pdf.convert(spot, from: page)
                    #expect(abs(moved.y - place.y) < 1.5, "\(pinch) the text moved \(place.y - moved.y)pt down")
                }
            }
        }
    }

    /// As Preview with its toolbar hidden (owner, 9 Dec 2026): the window's own title shows beside the window buttons
    /// with the file's proxy icon and no separator, and the buttons sit where the system puts them. Leaving puts
    /// Laer's title bar back.
    @Test func focusModeShowsTheWindowTitleAsPreviewDoes() async throws {
        try await withTestModel { model in
            let url = try writeFindFixturePDF()
            defer { try? FileManager.default.removeItem(at: url) }
            let (preferences, suite) = try makeTestDefaults("LaerReaderFocusTitle")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            // White pages in a dark window, so the fade's depth reads against the dark canvas.
            preferences.set(ReaderPageAppearance.light.rawValue, forKey: ReaderPageAppearance.key)
            model.viewerItem = ViewerItem(id: "tides", title: "Tides.pdf", fileURL: url)

            /// A window styled as SwiftUI's hidden title bar, or with its title showing as the system draws it.
            func window(showsTitle: Bool) -> NSWindow {
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 760),
                                      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                      backing: .buffered, defer: false)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = showsTitle ? .visible : .hidden
                window.title = "Home"
                return window
            }
            /// The close button's frame in its window.
            @MainActor func closeButton(in window: NSWindow) -> CGRect? {
                window.standardWindowButton(.closeButton).map { $0.convert($0.bounds, to: nil) }
            }
            let reference = window(showsTitle: true)
            reference.contentView?.layoutSubtreeIfNeeded()
            let systemButton = try #require(closeButton(in: reference))

            let main = window(showsTitle: false)
            main.appearance = NSAppearance(named: .darkAqua)
            let host = NSHostingView(rootView: MainView().environment(model).environment(Updater())
                .defaultAppStorage(preferences))
            main.contentView = host
            defer { main.contentView = nil }
            try await settle(host) {
                (descendants(of: host).compactMap { $0 as? LaerPDFView }.first?.document?.pageCount ?? 0) > 0
            }
            let laerButton = try #require(closeButton(in: main))
            let laerTitle = main.title

            model.setReaderFocused(true)
            try await settle(host) { main.titleVisibility == .visible && main.title.hasPrefix("Tides.pdf – ") }
            #expect(main.title == "Tides.pdf – Page 1 of 2")
            #expect(main.titleVisibility == .visible && main.titlebarSeparatorStyle == .none)
            #expect(main.representedURL?.lastPathComponent == "Tides.pdf", "Proxy icon for \(String(describing: main.representedURL))")
            let proxy = try #require(main.representedURL)
            #expect(FileManager.default.fileExists(atPath: proxy.path))
            // The strip that drags the window must leave the proxy icon alone, or pressing it moves the window
            // instead of dragging the file (owner re-check, 10 Dec 2026).
            let strip = try #require(descendants(of: host).compactMap { $0 as? TitleBarArea.AreaView }.first)
            let icon = try #require(main.standardWindowButton(.documentIconButton))
            let iconCenter = strip.convert(CGPoint(x: icon.bounds.midX, y: icon.bounds.midY), from: icon)
            let stripSuperview = try #require(strip.superview)
            #expect(strip.hitTest(stripSuperview.convert(iconCenter, from: strip)) == nil, "The strip takes the proxy icon's clicks")
            #expect(strip.hitTest(stripSuperview.convert(CGPoint(x: strip.bounds.midX, y: iconCenter.y), from: strip)) === strip,
                    "The strip no longer drags the window from the rest of the title bar")
            // The button that ends focus mode sits under the title bar's trailing end. The strip once covered all but
            // its bottom edge, so it vanished as the pointer reached it (owner, 22 Dec 2026).
            let corner = ReaderCornerReveal.size
            for fromTop in stride(from: 2, to: corner.height, by: 6) {
                let point = CGPoint(x: host.bounds.maxX - corner.width / 2,
                                    y: host.isFlipped ? fromTop : host.bounds.maxY - fromTop)
                #expect(!(host.hitTest(host.convert(point, to: host.superview)) is TitleBarArea.AreaView),
                        "The title bar takes the pointer \(fromTop) pt down in the corner")
            }
            // A page scrolled under the title fades there, as in Preview (owner, 10 Dec 2026), and nothing else draws
            // behind the title: at rest nothing is under it, so PDFKit draws the strip itself.
            let pdf = try #require(descendants(of: host).compactMap { $0 as? LaerPDFView }.first)
            try await settle(host) { pdf.titleFade != nil }
            let fade = try #require(pdf.titleFade)
            let fadeInWindow = fade.convert(fade.bounds, to: nil)
            #expect(abs(fade.frame.height - ReaderFocusChrome.titleFadeDepth) < 0.5 && abs(fadeInWindow.maxY - host.bounds.height) < 0.5,
                    "The fade reaches down from the window's top: \(fadeInWindow)")
            #expect(fade.hitTest(.zero) == nil && pdf.documentScrollView?.layer?.mask == nil, "The fade must leave PDFKit visible")
            #expect(fade.isHidden, "The fade shows with the document at its top")
            // Scroll the first page up well past the strip, so a blank part of it is under the title as in the owner's
            // screenshots, with no page edge for the blur to take in. Under it the white page goes most of the way toward the
            // dark canvas at the window's top and eases back to the page's own white at the strip's bottom, with no
            // edge where PDFKit's drawing starts ("preview's shadow fade is much more fadey", owner, 10 Dec 2026).
            pdf.documentScrollView.map { scroll in
                var origin = scroll.contentView.bounds.origin
                origin.y += (scroll.documentView?.isFlipped == true ? 1 : -1) * (pdf.topContentInset + 40) / pdf.scaleFactor
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            try await settle(host) { !fade.isHidden && fade.image != nil }
            let nearTop = { StripImage(fade).map { $0.value(x: $0.width / 2, fromTop: $0.height / 10) } }
            let underPage = try #require(StripImage(fade))
            // The same overlay over black and white must let the underlying tile through at the
            // bottom. An opaque redraw here can split a moving glyph across two scroll positions.
            let overBlack = try #require(StripImage(fade, paper: .black))
            let x = underPage.width / 2, y = underPage.height - 2
            #expect(Int(underPage.value(x: x, fromTop: y)) - Int(overBlack.value(x: x, fromTop: y)) > 240)
            let column = (0..<underPage.height).map { Int(underPage.value(x: underPage.width / 2, fromTop: $0)) }
            let top = try #require(nearTop())
            #expect((100...150).contains(top) && column[column.count - 2] >= 245,
                    "Page under the title at \(top) near the top and \(column[column.count - 2]) at the bottom: \(column)")
            #expect(zip(column, column.dropFirst()).allSatisfy { $1 + 2 >= $0 }, "The fade steps back toward the canvas: \(column)")
            // Preview's own fade over a blank white page in a dark appearance, measured down the strip beside ours on one
            // screen and smoothed (owner's screenshot, 10 Dec 2026): it eases in, falls steadily and tails off slowly. Ours
            // ran up to 8 levels lighter partway down, which read as a hard drop ("think of it like a hair cut … the
            // transistion from some hair to minimal hair has a gracious fading"; "there's still a clear and hard drop").
            let preview = [114, 114, 114, 114, 114, 115, 115, 116, 117, 118, 120, 121, 122, 124, 125, 127, 129, 131, 133, 135,
                           138, 140, 143, 146, 149, 151, 154, 157, 160, 163, 166, 170, 173, 176, 180, 183, 187, 190, 193, 196,
                           200, 203, 206, 209, 212, 215, 217, 220, 223, 225, 227, 230, 232, 234, 235, 237, 239, 240, 242, 243,
                           244, 245, 247, 248, 248, 249, 250, 251, 251, 251, 252, 253, 253, 254, 255]
            let misses = preview.indices.compactMap { index -> String? in
                // Between two rows of the strip, which has fewer than the curve has points on a screen that is not Retina.
                let place = Double(index) / Double(preview.count - 1) * Double(column.count - 1), row = Int(place)
                let next = min(row + 1, column.count - 1), part = place - Double(row)
                let level = Double(column[row]) * (1 - part) + Double(column[next]) * part
                return abs(level - Double(preview[index])) > 3 ? "\(index * 100 / (preview.count - 1))%: \(level) for \(preview[index])" : nil
            }
            #expect(misses.isEmpty, "The fade leaves Preview's curve at \(misses)")
            // After an appearance change, with nothing scrolled, the fade is drawn toward the new appearance's canvas,
            // never toward the old one behind a title in the new colours (reviewer, 10 Dec 2026).
            for (name, expected) in [(NSAppearance.Name.aqua, UInt8(255)), (.darkAqua, top)] {
                main.appearance = NSAppearance(named: name)
                try await settle(host) { abs(Int(nearTop() ?? 0) - Int(expected)) <= 2 }
                let switched = try #require(nearTop())
                #expect(abs(Int(switched) - Int(expected)) <= 2,
                        "After switching to \(name.rawValue) the page under the title is \(switched), not \(expected)")
            }
            // Find's marks under the title blur and fade with the page; none draws sharp over the strip (reviewer, 10 Dec
            // 2026).
            let document = try #require(pdf.document)
            let matches = document.findString("Estuary", withOptions: .caseInsensitive)
            let firstPage = try #require(document.page(at: 0))
            let match = try #require(matches.first)
            let blurCenter = fadeInWindow.maxY - fadeInWindow.height / 4
            let markInWindow = { pdf.convert(pdf.convert(match.bounds(for: firstPage), from: firstPage), to: nil) }
            pdf.documentScrollView.map { scroll in
                var origin = scroll.contentView.bounds.origin
                let up = blurCenter - markInWindow().midY
                origin.y += (scroll.documentView?.isFlipped == true ? 1 : -1) * up / pdf.scaleFactor
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            try await settle(host) { abs(markInWindow().midY - blurCenter) < 1 }
            pdf.showFindMatches(matches)
            host.layoutSubtreeIfNeeded()
            #expect(pdf.subviews.last === fade, "A find mark draws over the title fade")
            let marked = try #require(StripImage(fade))
            pdf.showFindMatches([])
            let unmarked = try #require(StripImage(fade))
            let markInFade = fade.convert(markInWindow(), from: nil)
            let withMark = marked.mean(in: markInFade, of: fade), withoutMark = unmarked.mean(in: markInFade, of: fade)
            #expect(withoutMark - withMark > 1, "The fade leaves out the mark under the title: \(withMark) with it, \(withoutMark) without")
            let bar = try #require(main.standardWindowButton(.closeButton)?.superview?.superview)
            let field = try #require(descendants(of: bar).compactMap { $0 as? NSTextField }.first { $0.stringValue == main.title })
            #expect(field.shadow == nil, "The title has no outline")
            // Command-click on the title opens its path menu, as in Preview, so the strip lets it through; only a press
            // on the title hands the copy out, never a Command-click on the page (reviewer, 10 Dec 2026).
            let titleCenter = field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
            let iconInWindow = icon.convert(CGPoint(x: icon.bounds.midX, y: icon.bounds.midY), to: nil)
            let page = pdf.convert(CGPoint(x: pdf.bounds.midX, y: pdf.bounds.midY), to: nil)
            #expect(WindowTitleRegion.takesPress(at: titleCenter, modifiers: .command, in: main), "Command-click on the title")
            #expect(WindowTitleRegion.takesPress(at: iconInWindow, modifiers: [], in: main), "A press on the proxy icon")
            #expect(!WindowTitleRegion.takesPress(at: titleCenter, modifiers: [], in: main), "A plain click on the title drags the window")
            #expect(!WindowTitleRegion.takesPress(at: page, modifiers: .command, in: main), "Command-click on the page")
            #expect(!WindowTitleRegion.takesPress(at: CGPoint(x: fadeInWindow.maxX - 40, y: titleCenter.y), modifiers: .command, in: main),
                    "Command-click on the empty title bar")
            let focusedButton = try #require(closeButton(in: main))
            #expect(abs(focusedButton.midX - systemButton.midX) < 0.5 && abs(focusedButton.midY - systemButton.midY) < 0.5,
                    "Window buttons at \(focusedButton), the system's at \(systemButton)")

            model.setReaderFocused(false)
            try await settle(host) { main.titleVisibility == .hidden }
            #expect(main.titleVisibility == .hidden && main.representedURL == nil && main.title == laerTitle)
            #expect(pdf.titleFade == nil && pdf.documentScrollView?.layer?.mask == nil, "The fade stays after focus mode")
            #expect(!FileManager.default.fileExists(atPath: proxy.path), "The title's copy of the file stays after focus mode")
            let restoredButton = try #require(closeButton(in: main))
            #expect(abs(restoredButton.midX - laerButton.midX) < 0.5 && abs(restoredButton.midY - laerButton.midY) < 0.5,
                    "Window buttons back at \(restoredButton), were \(laerButton)")

            // Closing the window while focused: the app may stay running, and the closed window keeps its own title.
            model.setReaderFocused(true)
            try await settle(host) { main.titleVisibility == .visible && main.title.hasPrefix("Tides.pdf – ") }
            let second = try #require(main.representedURL)
            main.close()
            try await settle(host) { main.representedURL == nil }
            #expect(!model.readerIsFocused, "Closing the window ends focus mode")
            #expect(main.representedURL == nil && main.title == laerTitle, "Closed window titled \(main.title)")
            #expect(!FileManager.default.fileExists(atPath: second.path), "The closed window's copy of the file stays")
        }
    }

    /// Owner, 10 Dec 2026: on a PDF whose pages are stored turned a quarter (a scanned two-page spread), the strip under
    /// the title showed the page turned again. The strip draws each page the right way up, as PDFKit does below it.
    @Test func theTitleFadeDrawsATurnedPageTheRightWayUp() async throws {
        // A portrait page, dark on its left half, stored turned a quarter clockwise: it shows landscape, dark on top.
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 400, height: 600)
        let pdfContext = try #require(CGDataConsumer(data: data).flatMap { CGContext(consumer: $0, mediaBox: &media, nil) })
        pdfContext.beginPDFPage(nil)
        pdfContext.setFillColor(.black)
        pdfContext.fill(CGRect(x: 0, y: 0, width: 200, height: 600))
        pdfContext.endPDFPage()
        pdfContext.closePDF()
        let document = try #require(PDFDocument(data: data as Data))
        let page = try #require(document.page(at: 0))
        page.rotation = 90
        let pdf = LaerPDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 300))
        let window = NSWindow(contentRect: pdf.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = pdf
        defer { pdf.titleFadeHeight = 0; window.contentView = nil }
        pdf.autoScales = true
        pdf.document = document
        pdf.layoutDocumentView()
        pdf.titleFadeHeight = ReaderFocusChrome.titleFadeDepth
        // Scroll the page's top 80pt under the title, so the strip shows the page's dark top half.
        let scroll = try #require(pdf.documentScrollView)
        var origin = scroll.contentView.bounds.origin
        origin.y += (scroll.documentView?.isFlipped == true ? 1 : -1) * 80 / pdf.scaleFactor
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
        let fade = try #require(pdf.titleFade)
        for _ in 0..<60 where fade.isHidden || fade.image == nil {
            pdf.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!fade.isHidden && fade.image != nil, "No fade with the page \(pdf.scaleFactor)x under the title")
        let strip = try #require(StripImage(fade, paper: .black))
        // Across the page's width, in the blurred part that still draws the turned page.
        let row = stride(from: strip.width / 10, to: strip.width * 9 / 10, by: max(1, strip.width / 20)).map {
            Int(strip.value(x: $0, fromTop: strip.height / 10))
        }
        #expect(row.allSatisfy { $0 < 60 }, "Under the title the page's dark top half shows \(row)")
    }

    /// Reviewer, 9 Dec 2026: two files named alike shared one copy, so the second replaced the first's, which an
    /// external app had open. Each document has its own, and removing a focus copy never takes a handed-out one.
    @Test func eachDocumentHasItsOwnNamedCopy() throws {
        let folder = FileManager.default.temporaryDirectory.appending(component: "ViewerFiles-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appending(component: "a1b2.pdf")
        let second = folder.appending(component: "c3d4.pdf")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)

        let handedOut = try #require(ViewerFiles.namedCopy(of: first, title: "Syllabus.pdf"))
        let other = try #require(ViewerFiles.namedCopy(of: second, title: "Syllabus.pdf"))
        defer { for url in [handedOut, other] { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
        #expect(handedOut.lastPathComponent == "Syllabus.pdf" && other.lastPathComponent == "Syllabus.pdf", "Named for the file, not its folder")
        #expect(handedOut != other, "Both copies are at \(handedOut.path)")
        #expect(try String(contentsOf: handedOut, encoding: .utf8) == "first", "The first copy was replaced")

        let longTitle = String(repeating: "👨‍👩‍👧‍👦", count: 120)
        let shortened = try #require(ViewerFiles.namedCopy(of: first, title: longTitle))
        #expect(shortened.pathExtension == "pdf")
        #expect(longTitle.hasPrefix(shortened.deletingPathExtension().lastPathComponent))
        #expect(try Data(contentsOf: shortened) == Data("first".utf8))

        let proxy = try #require(ViewerFiles.focusCopy(of: first, title: "Syllabus.pdf"))
        #expect(proxy != handedOut)
        ViewerFiles.removeFocusCopy(proxy)
        #expect(!FileManager.default.fileExists(atPath: proxy.path))
        #expect(FileManager.default.fileExists(atPath: handedOut.path), "Removing the focus copy took a handed-out copy")

        ViewerFiles.removeFocusCopy(handedOut)
        #expect(FileManager.default.fileExists(atPath: handedOut.path), "A copy that is not a focus copy was removed")
    }

    /// Another app saves its edits into the copy it was given. Handing the file out again keeps them, gives the
    /// original beside them, and makes no third copy.
    @Test func aCopyEditedInAnotherAppIsNeverReplaced() throws {
        let source = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).docx")
        try Data("original".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let first = try #require(ViewerFiles.namedCopy(of: source, title: "Essay.docx"))
        defer { try? FileManager.default.removeItem(at: first.deletingLastPathComponent()) }
        #expect(ViewerFiles.namedCopy(of: source, title: "Essay.docx") == first)
        try Data("my edits".utf8).write(to: first)

        let second = try #require(ViewerFiles.namedCopy(of: source, title: "Essay.docx"))
        defer { try? FileManager.default.removeItem(at: second.deletingLastPathComponent()) }
        #expect(try String(contentsOf: first, encoding: .utf8) == "my edits")
        #expect(try String(contentsOf: second, encoding: .utf8) == "original")
        #expect(second.lastPathComponent == "Essay.docx")
        #expect(ViewerFiles.namedCopy(of: source, title: "Essay.docx") == second)
    }

    /// Reviewer, 10 Dec 2026: a focus copy opened in Preview was deleted on Esc, and after a Finder drag moved the
    /// copy the next drag dropped nothing. A copy handed out stays, and the next one is made beside it.
    @Test func aHandedOutFocusCopyIsKeptAndTheNextOneIsMadeBesideIt() throws {
        let folder = FileManager.default.temporaryDirectory.appending(component: "ViewerFiles-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(component: "e5f6.pdf")
        try Data("source".utf8).write(to: source)

        let first = try #require(ViewerFiles.focusCopy(of: source, title: "Syllabus.pdf"))
        defer { try? FileManager.default.removeItem(at: first.deletingLastPathComponent()) }
        ViewerFiles.markHandedOut(first)
        ViewerFiles.removeFocusCopy(first)
        #expect(FileManager.default.fileExists(atPath: first.path), "Leaving focus mode took a copy that was handed out")

        // Another app moves it away, as Finder does with a drag.
        let moved = folder.appending(component: "Moved.pdf")
        try FileManager.default.moveItem(at: first, to: moved)
        let second = try #require(ViewerFiles.focusCopy(of: source, title: "Syllabus.pdf"))
        defer { try? FileManager.default.removeItem(at: second.deletingLastPathComponent()) }
        #expect(second.lastPathComponent == "Syllabus.pdf" && FileManager.default.fileExists(atPath: second.path), "No copy for the next drag")
        #expect(second != first)

        ViewerFiles.removeFocusCopy(second)
        #expect(!FileManager.default.fileExists(atPath: second.path), "A copy that was not handed out stays behind")
    }

    /// Reviewer, 10 Dec 2026: each entry copied the file, deleted the copy and copied it again, as SwiftUI hands the
    /// title its file before it is in a window. The copy made then is the one the window's title shows.
    @Test func theTitleMakesItsCopyOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appending(component: "ViewerFiles-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(component: "a1b2.pdf")
        try Data("source".utf8).write(to: source)
        let title = "Copy-\(UUID()).pdf"
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        let view = ReaderFocusWindowTitle.TitleView()

        view.show(title, file: source, named: title)
        let caches = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        let focus = caches.appending(path: "NamedFiles/Focus", directoryHint: .isDirectory)
        let copies = (FileManager.default.enumerator(at: focus, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.lastPathComponent == title }
        let made = try #require(copies.first, "A copy before the title is on screen")
        let madeID = try #require(made.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier)

        window.contentView?.addSubview(view)
        let shown = try #require(window.representedURL.map { URL(fileURLWithPath: $0.path) })
        let shownID = try #require(shown.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier)
        #expect(shown.standardizedFileURL == made.standardizedFileURL && madeID.isEqual(shownID),
                "The title shows another copy than the one made for it")

        view.removeFromSuperview()
        #expect(!FileManager.default.fileExists(atPath: made.path), "Leaving takes the copy away")
    }

    /// Owner, 10 Dec 2026: in focus mode the window buttons look as they do in an inactive window, "only showed there
    /// color when you hover over them", and the file icon likewise. A window that is not key already looks that way.
    @Test func focusModeQuietsTheWindowButtonsAndProxyIconUntilHovered() throws {
        let folder = FileManager.default.temporaryDirectory.appending(component: "ViewerFiles-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(component: "a1b2.pdf")
        try Data("source".utf8).write(to: source)
        let title = "Quiet-\(UUID()).pdf"
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let buttons = try types.map { try #require(window.standardWindowButton($0)) }
        @MainActor func quietButtons() -> Bool { buttons.allSatisfy { !($0.layer?.filters ?? []).isEmpty } }
        @MainActor func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        }

        let view = ReaderFocusWindowTitle.TitleView()
        var isKey = true
        view.quiet.isKey = { _ in isKey }
        view.quiet.pointer = { _ in NSPoint(x: 1000, y: 1000) }
        view.show(title, file: source, named: title)
        window.contentView?.addSubview(view)
        // The window makes its proxy icon once it has a file.
        let icon = try #require(window.standardWindowButton(.documentIconButton))

        #expect(quietButtons(), "Key window, pointer away: the buttons are grey")
        #expect(icon.alphaValue == FocusQuietChrome.Look.iconAlpha, "and the proxy icon is dimmed")
        let bar = try #require(buttons[0].superview)
        let area = try #require(bar.trackingAreas.first { $0.owner === view.quiet }, "The buttons' group is tracked where they sit")
        let expectedGroup = buttons.map { bar.convert($0.bounds, from: $0) }.dropFirst().reduce(bar.convert(buttons[0].bounds, from: buttons[0])) { $0.union($1) }
        #expect(area.rect == expectedGroup, "The tracking area matches AppKit's exact button group rect")

        view.quiet.mouseEntered(with: event(.mouseEntered))
        #expect(!quietButtons(), "The pointer over the buttons shows their colours")
        #expect(icon.alphaValue == FocusQuietChrome.Look.iconAlpha, "Hovering the buttons keeps the proxy icon dimmed")
        view.quiet.mouseExited(with: event(.mouseExited))
        #expect(quietButtons() && icon.alphaValue == FocusQuietChrome.Look.iconAlpha, "Leaving the group quiets them again")

        isKey = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(!quietButtons() && icon.alphaValue == 1, "A window that is not key shows the system's own inactive look")
        isKey = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(quietButtons() && icon.alphaValue == FocusQuietChrome.Look.iconAlpha, "Key again, quiet again")

        view.removeFromSuperview()
        #expect(!quietButtons() && icon.alphaValue == 1, "Leaving focus mode restores the normal look")
        #expect(buttons.allSatisfy { $0.layer?.filters == nil })
        #expect(!bar.trackingAreas.contains { $0.owner === view.quiet }, "Leaving focus mode removes the tracking area")
    }

    /// The pointer already over the buttons when focus mode comes in shows them in colour at once.
    @Test func focusModeEnteredWithThePointerOverTheButtonsLeavesThemInColour() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        let close = try #require(window.standardWindowButton(.closeButton))
        let view = ReaderFocusWindowTitle.TitleView()
        view.quiet.isKey = { _ in true }
        view.quiet.pointer = { _ in close.convert(NSPoint(x: close.bounds.midX, y: close.bounds.midY), to: nil) }
        view.show("Pointer.pdf", file: nil, named: "Pointer.pdf")
        window.contentView?.addSubview(view)
        defer { view.removeFromSuperview() }
        #expect(view.quiet.isHovering && close.layer?.filters == nil)
    }

    /// Reviewer, 9 Dec 2026: a file opened from Plans, focus mode entered and left with Esc, and the Plans list
    /// stayed blank. Focus mode hides the course without laying it out again, as the maximise does: a list laid
    /// out at another size loses its scroll place. After focus mode the same plans show.
    @Test func focusModeHidesTheCourseWithoutLayingItOutAgain() async throws {
        let model = await AppModel.forTesting(transport: LongCourse.transport())
        do {
            await model.refreshCourses()
            let course = try #require(model.courses.first { $0.courseId == LongCourse.courseId })
            await model.loadPlans(courseId: course.courseId)
            await model.loadTopics(courseId: course.courseId)
            let (preferences, suite) = try makeTestDefaults("LaerReaderFocusCourse")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            model.navigation.openPlans(courseId: course.courseId)
            model.viewerItem = ViewerItem(id: "syllabus", title: "Syllabus.pdf", fileURL: nil)

            let size = CGSize(width: 1280, height: 800)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            let host = NSHostingView(rootView: MainView().environment(model).environment(Updater())
                .defaultAppStorage(preferences))
            window.contentView = host
            defer { window.contentView = nil }

            @MainActor func plans() -> NSScrollView? {
                func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
                return all(host).compactMap { $0 as? NSScrollView }.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
            }
            /// The plans list's size and scroll place.
            @MainActor func layout() -> (size: CGSize, offset: CGFloat)? {
                plans().map { ($0.frame.size, $0.contentView.bounds.minY) }
            }
            /// Where the list sits in the window.
            @MainActor func minX() -> CGFloat { plans().map { $0.convert($0.bounds, to: nil).minX } ?? 0 }
            /// How many pixels of the plans list differ from its background, as drawn on screen: rows of text. A pane
            /// left with a stale mask drew none, though its size and scroll place were right.
            @MainActor func ink() -> Int {
                guard let list = plans() else { return 0 }
                let area = host.convert(list.bounds, from: list).intersection(host.bounds)
                guard !area.isEmpty, let image = host.bitmapImageRepForCachingDisplay(in: area) else { return 0 }
                host.cacheDisplay(in: area, to: image)
                // Straight from the bitmap: a colour object per pixel took seconds for each picture.
                guard let pixels = image.bitmapData, image.bitsPerSample == 8, image.samplesPerPixel >= 3,
                      !image.isPlanar, !image.bitmapFormat.contains(.alphaFirst) else { return 0 }
                func level(_ x: Int, _ y: Int) -> Int {
                    let pixel = pixels + y * image.bytesPerRow + x * image.bitsPerPixel / 8
                    return Int(max(pixel[0], pixel[1], pixel[2]))
                }
                let background = level(2, 2)
                var count = 0
                for y in stride(from: 0, to: image.pixelsHigh, by: 2) {
                    for x in stride(from: 0, to: image.pixelsWide, by: 2) {
                        if abs(level(x, y) - background) > 51 { count += 1 }
                    }
                }
                return count
            }

            // The list lands on today's lecture, part way down, once its rows are measured; wait for it to hold still.
            var last = layout()
            try await settle(host, attempts: 100) {
                defer { last = layout() }
                guard let now = layout(), now.offset > 400 else { return false }
                return now.size == last?.size && now.offset == last?.offset
            }
            let before = try #require(layout())
            try #require(before.offset > 400, "Plans did not land beside the reader")
            let inkBefore = ink()
            try #require(inkBefore > 500, "The plans list shows nothing to compare with (\(inkBefore))")

            model.setReaderFocused(true)
            try await settle(host, attempts: 100) { minX() < 1 }
            #expect(minX() < 1, "Focus mode left the course at \(minX())")
            let hidden = try #require(layout())
            #expect(hidden.size == before.size, "The hidden course laid out again at \(hidden.size), was \(before.size)")
            #expect(hidden.offset == before.offset, "The hidden list moved to \(hidden.offset), was \(before.offset)")
            model.setReaderFocused(false)
            try await settle(host, attempts: 100) { minX() > 100 }
            let after = try #require(layout())
            #expect(after.size == before.size && after.offset == before.offset,
                    "Plans should come back where they were: \(after), was \(before)")
            // The visible result: the rows are drawn again, not only laid out (reviewer, 10 Dec 2026).
            // Give the redraw a few turns, stopping as soon as the rows are back.
            for _ in 0..<15 where ink() <= inkBefore / 2 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(ink() > inkBefore / 2, "Plans drew \(ink()) marks after focus mode, \(inkBefore) before")
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    /// Focus mode belongs to the new interface: turning it off in Settings ends focus mode, so the classic reader
    /// never shows in the focus layout without a way out (reviewer, 9 Dec 2026).
    @Test func leavingTheNewInterfaceEndsFocusMode() async throws {
        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerReaderFocusUI")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            model.viewerItem = ViewerItem(id: "notes", title: "Notes.pdf", fileURL: nil)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            let host = NSHostingView(rootView: FileViewerHost(onToggleFull: {})
                .environment(model).environment(model.navigation).defaultAppStorage(preferences))
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            model.setReaderFocused(true)
            host.layoutSubtreeIfNeeded()
            try #require(model.readerIsFocused)

            preferences.set(false, forKey: HomeInterface.preferenceKey)
            for _ in 0..<50 where model.readerIsFocused {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(!model.readerIsFocused)
        }
    }

    /// Annotating, entering focus mode and leaving it brings the annotation tools back (reviewer, 9 Dec 2026). Focus
    /// mode hides them with the other reader controls.
    @Test func annotationToolsComeBackAfterFocusMode() async throws {
        try await withTestModel { model in
            let url = try writeFindFixturePDF()
            defer { try? FileManager.default.removeItem(at: url) }
            let (preferences, suite) = try makeTestDefaults("LaerReaderFocusMarkup")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            model.viewerItem = ViewerItem(id: "notes", title: "Notes.pdf", fileURL: url)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 700), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            let host = NSHostingView(rootView: FileViewerHost(onToggleFull: {}, initialMarkup: true)
                .environment(model).environment(model.navigation).defaultAppStorage(preferences))
            window.contentView = host
            defer { window.contentView = nil }
            @MainActor func toolsShown() -> Bool {
                AccessibilityTree.first(in: host) { AccessibilityTree.label(of: $0) == "Annotation tools" } != nil
            }

            try await settle(host, attempts: 100) { toolsShown() }
            try #require(toolsShown(), "Annotation tools did not open")
            model.setReaderFocused(true)
            try await settle(host, attempts: 100) { !toolsShown() }
            #expect(!toolsShown(), "Focus mode hides the annotation tools")
            model.setReaderFocused(false)
            try await settle(host, attempts: 100) { toolsShown() }
            #expect(toolsShown(), "Leaving focus mode brings the annotation tools back")
        }
    }

    /// Esc leaves focus mode, but Find closes first.
    @Test func escapeClosesFindBeforeLeavingFocusMode() async throws {
        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerReaderFocusEsc")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            model.viewerItem = ViewerItem(id: "notes", title: "Notes.pdf", fileURL: nil)
            model.setReaderFocused(true)
            let find = ReaderFind()
            find.open(in: nil)

            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: .titled,
                                  backing: .buffered, defer: false)
            let host = NSHostingView(rootView: FileViewerHost(onToggleFull: {}, find: find)
                .environment(model).environment(model.navigation).defaultAppStorage(preferences))
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            let field = try #require(descendants(of: host).first { $0 is ReaderFindField.Field })
            try #require(window.makeFirstResponder(field))
            try #require(find.isOpen && model.readerIsFocused)

            let escape = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
            ))
            // A window that is not key never receives keys through NSApp: run the local monitors, then hand the key over.
            @MainActor func press() {
                NSApp.sendEvent(escape)
                window.sendEvent(escape)
                host.layoutSubtreeIfNeeded()
            }

            press()
            try #require(!find.isOpen, "Esc closes Find")
            #expect(model.readerIsFocused, "Esc with Find open is Find's")

            try #require(window.makeFirstResponder(host))
            press()
            #expect(!model.readerIsFocused, "Esc leaves focus mode")
        }
    }
}

/// Lays the host out until `condition` holds, for up to `attempts` 20 ms turns.
@MainActor
private func settle(_ host: NSView, attempts: Int = 60, until condition: () -> Bool) async throws {
    for _ in 0..<attempts where !condition() {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(20))
    }
    host.layoutSubtreeIfNeeded()
}

@MainActor
private func descendants(of view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants(of:)) }

/// The grey levels of focus mode's title strip as it last drew, top row first.
@MainActor
private struct StripImage {
    let width: Int
    let height: Int
    private let grey: [UInt8]

    /// Composite the transparent strip over the paper that PDFKit draws beneath it.
    init?(_ fade: PDFTitleFadeView, paper: CGColor = .white) {
        guard fade.bounds.width > 0, let rep = fade.bitmapImageRepForCachingDisplay(in: fade.bounds) else { return nil }
        fade.cacheDisplay(in: fade.bounds, to: rep)
        guard let image = rep.cgImage else { return nil }
        width = image.width
        height = image.height
        var grey = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(data: &grey, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(paper)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        self.grey = grey
    }

    /// The bitmap's first row is the image's top.
    func value(x: Int, fromTop y: Int) -> UInt8 { grey[y * width + x] }

    /// The mean grey inside a rectangle in the fade's coordinates.
    func mean(in rect: CGRect, of fade: PDFTitleFadeView) -> Double {
        let scale = Double(width) / fade.bounds.width
        let area = rect.intersection(fade.bounds)
        let top = fade.isFlipped ? area.minY : fade.bounds.maxY - area.maxY
        let rows = Int(top * scale)..<Int((top + area.height) * scale)
        let columns = Int(area.minX * scale)..<Int(area.maxX * scale)
        guard !rows.isEmpty, !columns.isEmpty else { return 0 }
        let sum = rows.reduce(0) { total, y in columns.reduce(total) { $0 + Int(value(x: $1, fromTop: y)) } }
        return Double(sum) / Double(rows.count * columns.count)
    }
}
