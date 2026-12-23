import AppKit
import LaerCore
import PDFKit
import ScreenCaptureKit
import SwiftUI
import Testing
@testable import Laer

/// Prints how a trackpad pinch moves the page in the reader and in Apple's own `PDFView`, frame by frame. Off unless
/// asked for: `LAER_ZOOM_PROBE=1 just app-test ReaderZoomProbeTests`, optionally `LAER_ZOOM_ONLY=focus-dark`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LAER_ZOOM_PROBE"] != nil))
struct ReaderZoomProbeTests {
    static let size = CGSize(width: 1180, height: 760)
    static let pointer = CGPoint(x: 700, y: 330)

    @Test(arguments: ["apple-light", "reader-light", "reader-dark", "focus-light", "focus-dark"])
    func pinch(_ name: String) async throws {
        guard Self.runs(name) else { return }
        try await withReader(name, document: scannedSpreads(pages: 8)) { pdf, window, _ in try await gestures(name, pdf, window) }
    }

    /// What a frame of scrolling costs the main thread, with Find's marks, highlights and citation underlines on every page.
    @Test(arguments: ["scroll-apple-light", "scroll-reader-light", "scroll-reader-dark", "scroll-focus-light", "scroll-focus-dark"])
    func scroll(_ name: String) async throws {
        guard Self.runs(name) else { return }
        let folder = FileManager.default.temporaryDirectory.appending(component: "LaerZoomProbe-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await withReader(String(name.dropFirst("scroll-".count)), document: scannedSpreads(pages: 12, asText: true)) { pdf, window, url in
            pdf.scaleFactor = 1.3
            try await Task.sleep(for: .seconds(1))
            try await scroll("\(name) bare", pdf, window)
            guard let reader = pdf as? LaerPDFView, let controller = PDFControllers.controller(for: url), let document = pdf.document else { return }
            reader.showFindMatches(document.findString("gauges", withOptions: .caseInsensitive))
            try await scroll("\(name) find", pdf, window)
            reader.showFindMatches([])
            let store = ReaderMarkupStore(accountDirectory: folder, fileID: "tides")
            var marks = try ReaderMarkup(store: store)
            try marks.add((0..<document.pageCount).flatMap { page in
                (0..<12).map { ReaderMark.highlight(page: page, lines: [CGRect(x: 48, y: 90 + 34.5 * Double($0), width: 300, height: 10)], color: .yellow) }
            })
            reader.readerMarkup = controller.markup
            controller.markup.detach()
            controller.markup.attach(source: url, store: store)
            try await scroll("\(name) highlights", pdf, window)
            let reading = Resource(elementId: 31, elementType: "LearningToolElement", title: "Lind, 2021 — Salt Marsh Tides.pdf", courseId: 4)
            controller.citationLinks.configure(readings: [reading], isSlideDeck: true) { _ in }
            try await scroll("\(name) citations too", pdf, window)
            reader.showFindMatches(document.findString("gauges", withOptions: .caseInsensitive))
            try await scroll("\(name) everything", pdf, window)
        }
    }

    /// What a step of a window resize costs, and where it takes the text at the top of the view.
    @Test(arguments: ["resize-apple-light", "resize-reader-light", "resize-focus-light", "resize-focus-dark"])
    func resize(_ name: String) async throws {
        guard Self.runs(name) else { return }
        try await withReader(String(name.dropFirst("resize-".count)), document: scannedSpreads(pages: 8)) { pdf, window, _ in
            for fitted in [true, false] {
                pdf.autoScales = false
                if fitted { pdf.autoScales = true } else { pdf.scaleFactor = 1.2 }
                if let page = pdf.document?.page(at: 3) { pdf.go(to: CGRect(x: 300, y: 200, width: 300, height: 250), on: page) }
                try await Task.sleep(for: .seconds(1))
                let clock = ContinuousClock()
                var busy: [Double] = [], places: [String] = []
                for step in 0..<40 {
                    let before = clock.now
                    window.setContentSize(CGSize(width: Self.size.width - 8 * CGFloat(step < 20 ? step : 40 - step), height: Self.size.height))
                    window.contentView?.layoutSubtreeIfNeeded()
                    CATransaction.flush()
                    busy.append(Double((clock.now - before).components.attoseconds) / 1e15)
                    if step % 8 == 0, let top = pdf.page(for: CGPoint(x: pdf.bounds.midX, y: pdf.bounds.maxY - 80), nearest: true) {
                        let point = pdf.convert(CGPoint(x: pdf.bounds.midX, y: pdf.bounds.maxY - 80), to: top)
                        places.append(String(format: "x%.3f p%ld y%.0f", pdf.scaleFactor, pdf.document?.index(for: top) ?? -1, point.y))
                    }
                    try await Task.sleep(for: .milliseconds(16) - min(.milliseconds(16), clock.now - before))
                }
                busy.sort()
                print("[ZOOM] == \(name) \(fitted ? "fitted" : "zoomed"): step cost median \(String(format: "%.1f max %.1f", busy[20], busy[39])) ms; \(places.joined(separator: ", "))")
            }
        }
    }

    private static func runs(_ name: String) -> Bool {
        guard let only = ProcessInfo.processInfo.environment["LAER_ZOOM_ONLY"] else { return true }
        return only.split(separator: ",").contains(Substring(name))
    }

    /// Opens the document in Apple's plain view or in Laer's window, on screen behind the other windows.
    private func withReader(_ name: String, document: Data, _ body: (PDFView, NSWindow, URL) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        try document.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: name.hasSuffix("dark") ? .darkAqua : .aqua)
        defer { window.orderOut(nil); window.contentView = nil }
        if name.hasPrefix("apple") {
            let view = PDFView(frame: CGRect(origin: .zero, size: Self.size))
            view.displayMode = .singlePageContinuous
            view.autoScales = true
            view.minScaleFactor = 0.25
            view.maxScaleFactor = 6
            window.contentView = view
            view.document = PDFDocument(url: url)
            window.orderBack(nil)
            try await body(view, window, url)
            return
        }
        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerZoomProbe")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            model.viewerItem = ViewerItem(id: "tides", title: "Tides.pdf", fileURL: url)
            let host = NSHostingView(rootView: MainView().environment(model).environment(Updater()).defaultAppStorage(preferences))
            window.contentView = host
            window.orderBack(nil)
            func find(_ view: NSView) -> LaerPDFView? { (view as? LaerPDFView) ?? view.subviews.lazy.compactMap(find).first }
            try await wait { (find(host)?.document?.pageCount ?? 0) > 0 }
            if name.hasPrefix("focus") {
                model.setReaderFocused(true)
                try await wait { (find(host)?.frame.width ?? 0) > 1100 && find(host)?.titleFade != nil }
            }
            try await body(try #require(find(host)), window, url)
        }
    }

    private func scroll(_ label: String, _ pdf: PDFView, _ window: NSWindow) async throws {
        let scroll = try #require(pdf.subviews.lazy.compactMap { $0 as? NSScrollView }.first), clip = scroll.contentView
        let clock = ContinuousClock()
        var busy: [Double] = []
        for step in 0..<90 {
            let before = clock.now
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: 300 + 24 * CGFloat(step)))
            scroll.reflectScrolledClipView(clip)
            window.contentView?.layoutSubtreeIfNeeded()
            CATransaction.flush()
            busy.append(Double((clock.now - before).components.attoseconds) / 1e15)
            try await Task.sleep(for: .milliseconds(8) - min(.milliseconds(8), clock.now - before))
        }
        busy.sort()
        print("[ZOOM] == \(label): frame cost median \(String(format: "%.1f, 95%% %.1f, max %.1f", busy[busy.count / 2], busy[busy.count * 95 / 100], busy.last ?? 0)) ms")
    }

    /// Focus mode's title fade as the window shows it, beside the same strip drawn from the pages: prints how far apart
    /// they are in grey levels.
    @Test(arguments: ["fade-light", "fade-dark", "fade-white-pages-in-dark"])
    func titleFade(_ name: String) async throws {
        guard #available(macOS 14.4, *) else { return }
        guard Self.runs(name) else { return }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: name == "fade-light" ? .aqua : .darkAqua)
        defer { window.orderOut(nil); window.contentView = nil }
        let pdf = LaerPDFView(frame: CGRect(x: 0, y: 0, width: 900, height: 400))
        pdf.displayMode = .singlePageContinuous
        pdf.setPageAppearance(name == "fade-white-pages-in-dark" ? .light : .matchAppearance)
        window.contentView = pdf
        pdf.show(try #require(LaerPDFDocument(data: try scannedSpreads(pages: 3))))
        pdf.scaleFactor = 1
        window.orderBack(nil)
        pdf.titleFadeHeight = ReaderFocusChrome.titleFadeDepth
        pdf.go(to: CGRect(x: 40, y: 100, width: 300, height: 200), on: try #require(pdf.document?.page(at: 1)))
        try await Task.sleep(for: .seconds(2))
        let fade = try #require(pdf.titleFade)
        try #require(fade.strength == 1 && fade.blur != nil)
        let shown = try await picture(of: window)
        let drawn = PDFTitleFadeView(pdfView: pdf, blur: nil)
        drawn.frame = fade.frame
        pdf.addSubview(drawn)
        fade.isHidden = true
        try await Task.sleep(for: .milliseconds(500))
        let reference = try await picture(of: window)
        drawn.isHidden = true
        try await Task.sleep(for: .milliseconds(200))
        let bare = try await picture(of: window)
        func grey(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) -> Double { Double(image.colorAt(x: x, y: y)?.brightnessComponent ?? 0) * 255 }
        for row in stride(from: 1, to: 140, by: 9) {
            var most = 0.0, total = 0.0, without = 0.0, signed = 0.0
            for x in 0..<shown.pixelsWide {
                let difference = grey(shown, x, row) - grey(reference, x, row)
                most = max(most, abs(difference)); total += abs(difference); signed += difference
                without += abs(grey(bare, x, row) - grey(reference, x, row))
            }
            let count = Double(shown.pixelsWide)
            print("[ZOOM] \(name) row \(row): differs by \(String(format: "%.1f mean, %+.1f signed, %.0f most; no fade %.1f", total / count, signed / count, most, without / count))")
        }
    }

    @available(macOS 14.4, *)
    private func picture(of window: NSWindow) async throws -> NSBitmapImageRep {
        let content = try await SCShareableContent.currentProcess
        let shown = try #require(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: shown), settings = SCStreamConfiguration()
        settings.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
        settings.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
        settings.showsCursor = false
        settings.colorSpaceName = CGColorSpace.sRGB
        return NSBitmapImageRep(cgImage: try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: settings))
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(done())
    }

    private func gestures(_ name: String, _ pdf: PDFView, _ window: NSWindow) async throws {
        try await Task.sleep(for: .seconds(1))
        let fit = pdf.scaleFactor
        // From the fitted page in, back out past the fit, and a wobble; mid-document unless said.
        for (label, start, steps) in [
            ("in", fit, Array(repeating: 0.06, count: 20)),
            ("out", fit * 2.5, Array(repeating: -0.05, count: 16)),
            ("out-past-fit", fit * 1.4, Array(repeating: -0.05, count: 20)),
            ("wobble", fit * 1.6, (0..<20).map { $0 % 8 < 4 ? 0.04 : -0.04 }),
        ] as [(String, CGFloat, [CGFloat])] {
            pdf.scaleFactor = start
            if let page = pdf.document?.page(at: 3) { pdf.go(to: CGRect(x: 300, y: 200, width: 300, height: 250), on: page) }
            try await Task.sleep(for: .milliseconds(900))
            try await pinch("\(name) \(label)", pdf, window, steps)
        }
    }

    private func pinch(_ label: String, _ pdf: PDFView, _ window: NSWindow, _ steps: [CGFloat]) async throws {
        let scroll = try #require(pdf.subviews.lazy.compactMap { $0 as? NSScrollView }.first)
        scroll.scrollerStyle = .overlay
        HeldPointer.hold(at: Self.pointer, in: window)
        defer { HeldPointer.release() }
        let spot = pdf.convert(Self.pointer, from: nil)
        let page = try #require(pdf.page(for: spot, nearest: true))
        let anchor = pdf.convert(spot, to: page)
        let target = try #require(pdf.hitTest(pdf.superview?.convert(Self.pointer, from: nil) ?? spot))
        let clock = ContinuousClock(), start = clock.now
        var rows: [String] = [], last = (CGFloat.nan, CGFloat.nan, CGFloat.nan, CGFloat.nan, CGFloat.nan)
        var busy: [Double] = []
        func note(_ phase: String, _ cost: Double = 0) {
            let now = pdf.convert(anchor, from: page)
            let bar = scroll.verticalScroller
            let alpha = scroll.scrollerStyle == .legacy ? 1 : (bar?.value(forKey: "overlayScrollerKnobAlpha") as? CGFloat ?? 0)
            let state = (pdf.scaleFactor, now.x - spot.x, now.y - spot.y, scroll.contentInsets.top, alpha)
            guard phase != "rest" || state != last else { return }
            last = state
            let ms = Double((clock.now - start).components.attoseconds) / 1e15 + Double((clock.now - start).components.seconds) * 1000
            rows.append(String(format: "%6.0fms %-5@ x%.3f dx%+7.1f dy%+7.1f inset %.1f bar %.2f cost %.1fms", ms, phase as NSString,
                               state.0, state.1, state.2, state.3, state.4, cost))
        }
        func send(_ amount: CGFloat, _ phase: NSEvent.Phase, _ name: String) async throws {
            let before = clock.now
            target.magnify(with: PinchEvent(amount, phase))
            window.contentView?.layoutSubtreeIfNeeded()
            CATransaction.flush()
            let cost = Double((clock.now - before).components.attoseconds) / 1e15
            busy.append(cost)
            note(name, cost)
            try await Task.sleep(for: .milliseconds(16) - min(.milliseconds(16), clock.now - before))
        }
        try await send(0, .began, "began")
        for step in steps { try await send(step, .changed, "zoom") }
        try await send(0, .ended, "ended")
        let end = clock.now
        while clock.now - end < .milliseconds(1500) {
            note("rest")
            try await Task.sleep(for: .milliseconds(8))
        }
        let sorted = busy.sorted()
        print("[ZOOM] == \(label): step cost median \(String(format: "%.1f", sorted[sorted.count / 2])) max \(String(format: "%.1f", sorted.last ?? 0)) ms")
        for row in rows { print("[ZOOM] \(row)") }
    }

    /// Two-page book spreads scanned as one grey picture a page, or set as text. The words are invented.
    private func scannedSpreads(pages: Int, asText: Bool = false) throws -> Data {
        let output = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 842, height: 595)
        let consumer = try #require(CGDataConsumer(data: output))
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for number in 1...pages {
            let scale = 2.5
            let scan = try #require(CGContext(data: nil, width: Int(box.width * scale), height: Int(box.height * scale), bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            scan.scaleBy(x: scale, y: scale)
            scan.setFillColor(gray: 0.94, alpha: 1)
            scan.fill(box)
            if !asText { drawText(of: number, in: scan) }
            pdf.beginPDFPage(nil)
            if asText {
                drawText(of: number, in: pdf)
            } else {
                pdf.draw(try #require(scan.makeImage()), in: box)
            }
            pdf.endPDFPage()
        }
        pdf.closePDF()
        return output as Data
    }

    private func drawText(of number: Int, in context: CGContext) {
        for column in [48.0, 460.0] {
            for line in 0..<44 {
                let citation = line % 8 == 3 ? " Lind (2021, p. \(line + 1))" : ""
                let text = NSAttributedString(string: "Spread \(number), line \(line + 1): tide gauges record the level of the water\(citation.isEmpty ? " every minute" : "").\(citation)",
                                              attributes: [.font: NSFont(name: "Times New Roman", size: 9.5) ?? .systemFont(ofSize: 9.5),
                                                           .foregroundColor: NSColor(white: 0.1, alpha: 1)])
                context.textPosition = CGPoint(x: column, y: 550 - 11.5 * Double(line))
                CTLineDraw(CTLineCreateWithAttributedString(text), context)
            }
        }
    }
}
