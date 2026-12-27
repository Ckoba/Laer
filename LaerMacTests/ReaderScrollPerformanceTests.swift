import AppKit
import os
import PDFKit
import SwiftUI
import Testing
@testable import Laer

/// Deterministic regression tests for PDF scroll zoom-preview deferral, display colorspace matching,
/// dark lookahead retention, zoom cache reuse, and AppKit/SwiftUI layout isolation during scroll.
@MainActor
@Suite(.serialized)
struct ReaderScrollPerformanceTests {
    private static let windowSize = CGSize(width: 1180, height: 760)

    /// Creates a fast synthetic multi-page text PDF in memory.
    private static func makeTextPDF(pages: Int) throws -> Data {
        let output = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let consumer = try #require(CGDataConsumer(data: output))
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        let font = NSFont(name: "Times New Roman", size: 12) ?? .systemFont(ofSize: 12)
        for number in 1...pages {
            pdf.beginPDFPage(nil)
            pdf.setFillColor(gray: 1, alpha: 1)
            pdf.fill(box)
            for line in 0..<24 {
                let text = NSAttributedString(
                    string: "Page \(number), line \(line + 1): synthetic harbour tide readings for scroll checks.",
                    attributes: [.font: font, .foregroundColor: NSColor(white: 0.1, alpha: 1)]
                )
                pdf.textPosition = CGPoint(x: 54, y: 760 - 24 * CGFloat(line))
                CTLineDraw(CTLineCreateWithAttributedString(text), pdf)
            }
            pdf.endPDFPage()
        }
        pdf.closePDF()
        return output as Data
    }

    /// Returns any `CGImage` currently attached to a page layer's tile/effect container (where `ReaderZoomPreviews` attaches).
    private static func attachedPreviewImages(in view: LaerPDFView) -> [CGImage] {
        var images: [CGImage] = []
        for pageView in view.documentView?.subviews ?? [] {
            guard let layer = pageView.layer, LaerPDFView.isPageLayer(layer) else { continue }
            for group in layer.sublayers ?? [] where group.bounds.size == layer.bounds.size {
                if let contents = group.contents, CFGetTypeID(contents as AnyObject) == CGImage.typeID {
                    images.append(contents as! CGImage)
                }
            }
        }
        return images
    }

    /// Samples the corner brightness (0...1) of a preview image in sRGB to distinguish dark paper from light paper.
    private static func cornerLuminance(of image: CGImage) -> Double? {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return nil }
        let crop = image.cropping(to: CGRect(x: 2, y: 2, width: 4, height: 4)) ?? image
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let px = data.assumingMemoryBound(to: UInt8.self)
        return (0.2126 * Double(px[0]) + 0.7152 * Double(px[1]) + 0.0722 * Double(px[2])) / 255.0
    }

    private final class CountingHostingView<Content: View>: NSHostingView<Content> {
        var layoutCount = 0

        override func layout() {
            layoutCount += 1
            super.layout()
        }
    }

    @Test(arguments: [false, true])
    func settledPagesKeepBothRunningAndQueuedPreviews(reattach: Bool) async throws {
        let document = try #require(LaerPDFDocument(data: Self.makeTextPDF(pages: 2)))
        let frame = CGRect(x: 0, y: 0, width: 700, height: 1000)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let view = LaerPDFView(frame: frame)
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        // Hold the first page after its generation check. The second is still queued.
        let started = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let previews = view.zoomPreviews
        previews.beforeRaster = {
            let first = started.withLock { started in
                defer { started = true }
                return !started
            }
            if first { release.wait() }
        }
        view.displayMode = .singlePageContinuous
        view.show(document)
        view.scaleFactor = 1
        view.layoutSubtreeIfNeeded()
        let clip = try #require(view.documentScrollView?.contentView)
        func scroll() {
            let delta: CGFloat = view.documentView?.isFlipped == true ? 10 : -10
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + delta))
            previews.update()
        }
        window.layoutIfNeeded()
        let content = try #require(view.documentView)
        clip.scroll(to: CGPoint(x: 0, y: content.bounds.midY - clip.bounds.height / 2))
        previews.update()
        await waitUntil { started.withLock { $0 } }
        try #require(view.visiblePages.count == 2)
        try #require(started.withLock { $0 })
        previews.beforeRaster = nil
        if reattach {
            window.contentView = nil
            window.contentView = view
        } else {
            let origin = clip.bounds.origin
            scroll()
            try #require(clip.bounds.origin != origin)
        }
        let idle = try #require(previews.idleTask)
        await idle.value
        try #require(!idle.isCancelled)
        try #require(view.visiblePages.count == 2)
        release.signal()
        await waitUntil { previews.attachmentCount == 2 }
        #expect(Self.attachedPreviewImages(in: view).count == 2)
        #expect(previews.rasterizationCount == 2)
    }

    /// A preview being drawn while its page turns comes out sideways, so turning back must not show it.
    @Test(.timeLimit(.minutes(1)))
    func turningAPageWhileItsPreviewDrawsLeavesNoSidewaysPreview() async throws {
        let document = try #require(LaerPDFDocument(data: Self.makeTextPDF(pages: 1)))
        let controller = PDFController(fileId: "preview-turn-\(UUID())")
        let view = controller.view
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 1000),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        defer { controller.resetRotation(); window.orderOut(nil); window.contentView = nil }

        let started = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        view.zoomPreviews.beforeRaster = {
            let first = started.withLock { started in
                defer { started = true }
                return !started
            }
            if first { release.wait() }
        }
        view.show(document)
        view.layoutSubtreeIfNeeded()
        view.zoomPreviews.update()
        await waitUntil { started.withLock { $0 } }
        try #require(started.withLock { $0 })

        func isShowing(_ matches: (CGImage) -> Bool) -> Bool {
            view.layoutSubtreeIfNeeded()
            return Self.attachedPreviewImages(in: view).contains(where: matches)
        }
        try controller.rotate(pages: [#require(document.page(at: 0))], by: 90)
        release.signal()
        await waitUntil { isShowing { $0.width > $0.height } }
        try #require(isShowing { $0.width > $0.height }, "The turned page should get its own preview")

        controller.resetRotation()
        await waitUntil { isShowing { _ in true } }
        #expect(isShowing { $0.height > $0.width }, "The upright page shows the preview drawn while it was turned")
    }

    /// During sustained scrolling, `ReaderZoomPreviews` must not eagerly rasterize and attach preview bitmaps
    /// for pages flying past; once scrolling settles, visible pages receive Display P3 previews that reuse the
    /// cache across zooms without re-rasterizing.
    @Test(.timeLimit(.minutes(1)))
    func fastScrollDefersZoomPreviewAttachmentAndUsesDisplayColorSpace() async throws {
        let data = try Self.makeTextPDF(pages: 30)
        let document = try #require(LaerPDFDocument(data: data))
        let frame = CGRect(x: 0, y: 0, width: 700, height: 760)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.colorSpace = .displayP3
        let view = LaerPDFView(frame: frame)
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        view.displayMode = .singlePageContinuous
        view.autoScales = true
        view.setPageAppearance(.light)
        view.show(document)
        view.layoutSubtreeIfNeeded()

        let scroll = try #require(view.documentScrollView)
        let clip = scroll.contentView
        let flip: CGFloat = view.documentView?.isFlipped == true ? 1 : -1

        if let start = document.page(at: 2) { view.go(to: start) }
        let rasterBefore = view.zoomPreviews.rasterizationCount
        let attachBefore = view.zoomPreviews.attachmentCount
        var seenDuringScroll: Set<ObjectIdentifier> = []
        for _ in 0..<40 {
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + flip * 240))
            scroll.reflectScrolledClipView(clip)
            view.layoutSubtreeIfNeeded()
            CATransaction.flush()
            for image in Self.attachedPreviewImages(in: view) {
                seenDuringScroll.insert(ObjectIdentifier(image))
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(seenDuringScroll.isEmpty, "Attached \(seenDuringScroll.count) zoom preview image(s) mid-scroll")
        #expect(view.zoomPreviews.rasterizationCount == rasterBefore,
                "Rasterized \(view.zoomPreviews.rasterizationCount - rasterBefore) preview(s) mid-scroll")
        #expect(view.zoomPreviews.attachmentCount == attachBefore,
                "Recorded \(view.zoomPreviews.attachmentCount - attachBefore) attachment(s) mid-scroll")

        // Once scrolling stops and settles, visible page(s) must get a preview in Display P3 (no sRGB mismatch).
        var settledImages: [CGImage] = []
        for _ in 0..<150 {
            settledImages = Self.attachedPreviewImages(in: view)
            if settledImages.count >= max(1, view.visiblePages.count) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(settledImages.count >= max(1, view.visiblePages.count), "A page in view never received a zoom preview after settling")
        let expectedSpace = try #require(NSColorSpace.displayP3.cgColorSpace)
        for image in settledImages {
            #expect(image.colorSpace == expectedSpace,
                    "Preview color space \(String(describing: image.colorSpace?.name)) did not match Display P3")
            #expect(max(image.width, image.height) <= 512,
                    "Preview dimensions \(image.width)x\(image.height) exceeded 512px cap")
        }

        // Zooming in and back out on the settled page must reuse the cached preview without re-rasterizing.
        let rasterAfterSettle = view.zoomPreviews.rasterizationCount
        let baseScale = view.scaleFactor
        view.autoScales = false
        view.scaleFactor = baseScale * 2.0
        view.layoutSubtreeIfNeeded()
        CATransaction.flush()
        view.scaleFactor = baseScale
        view.layoutSubtreeIfNeeded()
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(350))
        #expect(!Self.attachedPreviewImages(in: view).isEmpty, "Cached zoom preview missing after zoom round-trip")
        #expect(view.zoomPreviews.rasterizationCount == rasterAfterSettle,
                "Zoom round-trip re-rasterized \(view.zoomPreviews.rasterizationCount - rasterAfterSettle) cached preview(s)")
    }

    /// Dark-mode `prepareMaps` lookahead must stay active during scroll while zoom preview rasterization stays deferred,
    /// and once settled the dark preview renders with dark paper in Display P3.
    @Test(.timeLimit(.minutes(1)))
    func darkLookaheadRunsDuringScrollWhilePreviewsStayDeferred() async throws {
        let data = try Self.makeTextPDF(pages: 20)
        let document = try #require(LaerPDFDocument(data: data))
        let frame = CGRect(x: 0, y: 0, width: 700, height: 760)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.colorSpace = .displayP3
        let view = LaerPDFView(frame: frame)
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        view.displayMode = .singlePageContinuous
        view.autoScales = true
        view.setPageAppearance(.dark)
        view.show(document)
        view.go(to: try #require(document.page(at: 4)))
        view.layoutSubtreeIfNeeded()

        // Scroll across pages 4 -> 8 while keeping idle reset; lookahead must still prepare maps ahead.
        let scroll = try #require(view.documentScrollView)
        let clip = scroll.contentView
        let flip: CGFloat = view.documentView?.isFlipped == true ? 1 : -1
        let rasterBefore = view.zoomPreviews.rasterizationCount
        for _ in 0..<15 {
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + flip * 240))
            scroll.reflectScrolledClipView(clip)
            view.layoutSubtreeIfNeeded()
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(view.zoomPreviews.rasterizationCount == rasterBefore,
                "Dark scroll rasterized \(view.zoomPreviews.rasterizationCount - rasterBefore) zoom preview(s) mid-scroll")

        let ahead = try #require(document.page(at: 8) as? LaerPDFPage)
        for _ in 0..<200 where !ahead.holdsMap {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(ahead.holdsMap, "Dark lookahead did not build map for upcoming page 8")

        // After settling, a dark Display P3 zoom preview must attach with dark paper luminance.
        var settledImages: [CGImage] = []
        for _ in 0..<200 {
            settledImages = Self.attachedPreviewImages(in: view)
            if !settledImages.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let preview = try #require(settledImages.first, "Visible dark page never received a zoom preview after settling")
        let expectedSpace = try #require(NSColorSpace.displayP3.cgColorSpace)
        #expect(preview.colorSpace == expectedSpace)
        let lum = try #require(Self.cornerLuminance(of: preview))
        #expect(lum < 0.25, "Dark zoom preview corner was too bright (luminance \(lum))")
    }

    /// Scrolling inside `PDFView` must not bubble constraint/layout invalidation up to `NSHostingView`
    /// while window resize, split width, sidebar toggle, and maximize still resize `LaerPDFView`.
    @Test(.timeLimit(.minutes(1)))
    func scrollingPDFDoesNotTriggerRootHostingViewLayout() async throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "ScrollLayout-\(UUID()).pdf")
        try Self.makeTextPDF(pages: 30).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("ReaderScrollLayout")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: HomeInterface.preferenceKey)
            model.viewerItem = ViewerItem(id: "scroll-layout", title: "Tides.pdf", fileURL: url)

            let window = NSWindow(contentRect: CGRect(origin: .zero, size: Self.windowSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            let host = CountingHostingView(
                rootView: MainView().environment(model).environment(Updater()).defaultAppStorage(preferences)
            )
            window.contentView = host
            window.orderBack(nil)
            defer { window.orderOut(nil); window.contentView = nil }

            func findPDF(_ view: NSView) -> LaerPDFView? {
                (view as? LaerPDFView) ?? view.subviews.lazy.compactMap(findPDF).first
            }
            for _ in 0..<200 where (findPDF(host)?.document?.pageCount ?? 0) == 0 {
                try await Task.sleep(for: .milliseconds(20))
            }
            let pdf = try #require(findPDF(host))
            try #require(pdf.document?.pageCount == 30)
            host.layoutSubtreeIfNeeded()
            // Wait for initial open animations to settle on page 0 (no pending page-label fade timer).
            var quietTicks = 0
            for _ in 0..<120 where quietTicks < 5 {
                let before = host.layoutCount
                host.layoutSubtreeIfNeeded()
                CATransaction.flush()
                try await Task.sleep(for: .milliseconds(25))
                quietTicks = host.layoutCount == before ? quietTicks + 1 : 0
            }

            let scroll = try #require(pdf.documentScrollView)
            let clip = scroll.contentView
            let flip: CGFloat = pdf.documentView?.isFlipped == true ? 1 : -1
            let startY = clip.bounds.minY

            // Scroll 30 steps at display cadence across multiple pages and count root NSHostingView.layout() calls.
            host.layoutCount = 0
            for _ in 0..<30 {
                clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + flip * 240))
                scroll.reflectScrolledClipView(clip)
                window.contentView?.layoutSubtreeIfNeeded()
                CATransaction.flush()
                try await Task.sleep(for: .milliseconds(16))
            }
            let movedDistance = abs(clip.bounds.minY - startY)
            #expect(movedDistance > 2000, "Expected scroll loop to travel >2000pt across pages, moved \(movedDistance)pt")
            #expect(host.layoutCount == 0, "Root NSHostingView ran layout() \(host.layoutCount) time(s) during PDF scroll")

            // Window resize, split width, sidebar toggle, and maximize must still resize the embedded LaerPDFView.
            let widthBefore = pdf.frame.width
            window.setContentSize(CGSize(width: Self.windowSize.width - 200, height: Self.windowSize.height))
            host.layoutSubtreeIfNeeded()
            #expect(pdf.frame.width < widthBefore - 50,
                    "LaerPDFView did not shrink on window resize (\(widthBefore) -> \(pdf.frame.width))")

            let shrunkWidth = pdf.frame.width
            model.viewerIsFull = true
            for _ in 0..<40 where pdf.frame.width <= shrunkWidth + 50 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(15))
            }
            #expect(pdf.frame.width > shrunkWidth + 50,
                    "LaerPDFView did not expand when maximizing (\(shrunkWidth) -> \(pdf.frame.width))")

            let fullWidth = pdf.frame.width
            model.viewerIsFull = false
            for _ in 0..<40 where pdf.frame.width >= fullWidth - 50 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(15))
            }
            #expect(pdf.frame.width < fullWidth - 50,
                    "LaerPDFView did not restore width after un-maximizing (\(fullWidth) -> \(pdf.frame.width))")
        }
    }
}
