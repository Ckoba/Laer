import AppKit
import PDFKit
import SwiftUI

/// Focus mode's title bar, as Preview with its toolbar hidden: the window's own title beside the window buttons,
/// with the file's proxy icon, and no background, material or separator (owner, 9 Dec 2026).
enum ReaderFocusChrome {
    /// The system's own title bar height for a window without a toolbar.
    @MainActor static let titleBarHeight: CGFloat = {
        let content = NSRect(x: 0, y: 0, width: 100, height: 100)
        let height = NSWindow.frameRect(forContentRect: content, styleMask: [.titled]).height - content.height
        return height > 0 ? height : 28
    }()

    /// How far down the window Preview's fade under the title reaches: about twice the title bar (measured in Preview,
    /// 10 Dec 2026).
    static let titleFadeDepth: CGFloat = 60

    /// The gap above a PDF's pages, which PDFKit scales with the zoom (`pageBreakMargins`).
    static let pageBreakMargin: CGFloat = 6

    /// How far below the title bar's bottom edge Preview puts the first page's edge with the document at its top, which
    /// grows with the zoom: 4pt at a third of the page's own size, 19pt at 1.77 (measured in Preview at six zooms from
    /// 0.35 to 1.77, 10 Dec 2026; within half a point of each).
    static func firstPageGap(atScale scale: CGFloat) -> CGFloat { max(0, 10.5 * scale + 0.5) }

    /// The scroll inset a PDF keeps under the title bar so the first page's edge sits where Preview's does at the
    /// same zoom. The page has no margin above it in focus mode, so the inset is the whole gap.
    @MainActor static func pageInset(atScale scale: CGFloat) -> CGFloat { titleBarHeight + firstPageGap(atScale: scale) }

    /// The smallest corner radius the panel's mask takes while focus mode squares it off; see `SidebarSplit`.
    nonisolated static let leastPanelRadius: CGFloat = 0.5

    /// The window's own title shows once the old controls have gone and leaves before they come back, so the file's
    /// name never shows twice during the slide. `progress` is focus mode's, 0 at rest and 1 when the reader fills the window.
    static func showsNativeTitle(isFocused: Bool, progress: CGFloat) -> Bool { isFocused && progress >= 1 }

    /// The floating content clear above the document: the title bar and 6pt, for what starts below it as
    /// Find does. In full screen the title bar is the system's to show, so the document starts at the reader's
    /// usual gutter.
    @MainActor static func topInset(isFullScreen: Bool) -> CGFloat { isFullScreen ? 0 : titleBarHeight + Space.s6 }
}

/// Samples focus mode's progress, 0 at rest and 1 when the reader fills the window, so every edge moves together.
struct ReaderFocusExpansion<Content: View>: View, Animatable {
    nonisolated var progress: CGFloat
    @ViewBuilder var content: (CGFloat) -> Content

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let sample = min(max(progress, 0), 1)
        content(sample)
            .environment(\.readerFocusProgress, sample)
            // Each sample already places every edge.
            .transaction(value: sample) { $0.animation = nil }
    }
}

extension EnvironmentValues {
    /// How far focus mode has come in, from 0 at rest to 1 when the reader fills the window.
    @Entry var readerFocusProgress: CGFloat = 0
}

/// The focus-mode title: the file and, for a PDF or an Office preview, the page in view. AppKit draws it as the
/// window's title with the file's proxy icon, as Preview does, so its font and place are the
/// system's own, with the system's colours. A page scrolled under it fades there (see `ReaderFocusTitleFade`).
struct ReaderFocusTitleBar: View {
    let title: String
    let fileURL: URL?
    let controller: PDFController?
    let showsStrip: Bool

    var body: some View {
        ZStack {
            // Keeps clicks on the title bar off the page: it drags the window, and a double click does what
            // System Settings says.
            if showsStrip {
                if let controller { ReaderFocusTitleFade(pdfView: controller.view) }
                // The corner is the button's that ends focus mode.
                TitleBarArea().padding(.trailing, ReaderCornerReveal.size.width)
            }
            if let controller {
                ReaderFocusPageTitle(title: title, fileURL: fileURL, controller: controller)
            } else {
                ReaderFocusWindowTitle(text: ReaderFocusTitle.text(title: title, page: nil, pageCount: nil),
                                       title: title, fileURL: fileURL)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: showsStrip ? ReaderFocusChrome.titleBarHeight : 0)
    }
}

private struct ReaderFocusPageTitle: View {
    let title: String
    let fileURL: URL?
    @ObservedObject var controller: PDFController

    var body: some View {
        ReaderFocusWindowTitle(
            text: ReaderFocusTitle.text(title: title, page: controller.pageIndex, pageCount: controller.pageCount),
            title: title, fileURL: fileURL
        )
    }
}

/// Shows `text` as the window's title while it is on screen, and puts the window's own title back after.
struct ReaderFocusWindowTitle: NSViewRepresentable {
    let text: String
    let title: String
    let fileURL: URL?

    func makeNSView(context: Context) -> TitleView { TitleView() }

    func updateNSView(_ view: TitleView, context: Context) {
        view.show(text, file: fileURL, named: title)
    }

    static func dismantleNSView(_ view: TitleView, coordinator: ()) { view.restore() }

    final class TitleView: NSView {
        private struct Saved {
            var title: String
            var visibility: NSWindow.TitleVisibility
            var url: URL?
            var separator: NSTitlebarSeparatorStyle
        }

        private var text = ""
        private var file: URL?
        private var proxy: URL?
        private var title = ""
        private var saved: Saved?
        private weak var styled: NSWindow?
        private var titleObservation: NSKeyValueObservation?
        private var visibilityObservation: NSKeyValueObservation?
        private var pressMonitor: Any?
        private var copyWatch: DispatchSourceFileSystemObject?
        private var isSetting = false

        /// The window buttons and proxy icon look as they do in an inactive window until the pointer is over the buttons.
        let quiet = FocusQuietChrome()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { restore() } else { apply() }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            quiet.updateTracking()
        }

        func show(_ text: String, file: URL?, named title: String) {
            if file != self.file || title != self.title {
                self.file = file
                self.title = title
                // Saved files have opaque names on disk; the proxy icon drags and names the file by its title.
                ViewerFiles.removeFocusCopy(proxy)
                setProxy(file.flatMap { ViewerFiles.focusCopy(of: $0, title: title) })
            }
            self.text = text
            apply()
        }

        private func apply() {
            guard let window else { return }
            if styled !== window {
                // Only another window's title goes back; the copy belongs to the file and stays with it.
                restoreWindow()
                styled = window
                saved = Saved(title: window.title, visibility: window.titleVisibility, url: window.representedURL,
                              separator: window.titlebarSeparatorStyle)
                titleObservation = window.observe(\.title, options: [.new]) { [weak self] window, _ in
                    MainActor.assumeIsolated { self?.titleChanged(in: window) }
                }
                // SwiftUI can reapply the hidden title bar after writing the title, even when its text
                // is unchanged. The proxy icon and Command-click target need a visible title in focus mode.
                visibilityObservation = window.observe(\.titleVisibility) { [weak self] window, _ in
                    MainActor.assumeIsolated {
                        guard self?.styled === window, window.titleVisibility != .visible else { return }
                        window.titleVisibility = .visible
                    }
                }
            }
            if proxy == nil, let file { setProxy(ViewerFiles.focusCopy(of: file, title: title)) }
            if pressMonitor == nil {
                pressMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                    MainActor.assumeIsolated { self?.pressed(event) == true } ? nil : event
                }
            }
            isSetting = true
            defer { isSetting = false }
            window.titlebarSeparatorStyle = .none
            window.titleVisibility = .visible
            if window.representedURL != proxy { window.representedURL = proxy }
            if window.title != text { window.title = text }
            relayOutTitleBar(of: window)
            quiet.attach(to: window)
        }

        /// A press on the proxy icon (a drag to another app, or Command-click's path menu) or a Command-click on the
        /// title hands the copy out. Another app may have moved it since the last drag, so a missing one is made again,
        /// and leaving focus mode keeps a copy that went out. True when the press showed the path menu and goes no further.
        private func pressed(_ event: NSEvent) -> Bool {
            guard let window = styled, event.window === window,
                  WindowTitleRegion.takesPress(at: event.locationInWindow, modifiers: event.modifierFlags, in: window) else { return false }
            if let proxy, !FileManager.default.fileExists(atPath: proxy.path) { replaceMissingCopy() }
            ViewerFiles.markHandedOut(proxy)
            return WindowTitleRegion.showsPathMenu(for: event, in: window)
        }

        private func setProxy(_ url: URL?) {
            proxy = url
            copyWatch?.cancel()
            copyWatch = nil
            guard let folder = url?.deletingLastPathComponent() else { return }
            let descriptor = open(folder.path, O_EVTONLY)
            guard descriptor >= 0 else { return }
            // Another app moves the copy out of its folder when it takes the drop (Finder does within a volume), and
            // the title's next drag needs one there.
            let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
            watch.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.replaceMissingCopy() }
            }
            watch.setCancelHandler { close(descriptor) }
            watch.resume()
            copyWatch = watch
        }

        private func replaceMissingCopy() {
            guard let window = styled, let file, let proxy, !FileManager.default.fileExists(atPath: proxy.path) else { return }
            ViewerFiles.markHandedOut(proxy)
            setProxy(ViewerFiles.focusCopy(of: file, title: title))
            window.representedURL = self.proxy
            quiet.refresh(force: true)
        }

        /// SwiftUI sets the window title from the screen beside the reader; keep that for later and show ours.
        private func titleChanged(in window: NSWindow) {
            guard !isSetting, window.title != text else { return }
            saved?.title = window.title
            apply()
        }

        func restore() {
            // The copy goes with the title that offered it, unless it was handed out; the next time focus mode
            // shows, it makes another.
            ViewerFiles.removeFocusCopy(proxy)
            setProxy(nil)
            restoreWindow()
        }

        /// Puts back the title of the window this styled.
        private func restoreWindow() {
            visibilityObservation?.invalidate()
            visibilityObservation = nil
            titleObservation?.invalidate()
            titleObservation = nil
            if let pressMonitor { NSEvent.removeMonitor(pressMonitor) }
            pressMonitor = nil
            quiet.detach()
            guard let window = styled, let saved else { return }
            styled = nil
            self.saved = nil
            window.representedURL = saved.url
            window.title = saved.title
            window.titleVisibility = saved.visibility
            window.titlebarSeparatorStyle = saved.separator
            relayOutTitleBar(of: window)
        }

        /// The window buttons go back where the title bar puts them, as in Preview.
        private func relayOutTitleBar(of window: NSWindow) {
            guard let bar = window.standardWindowButton(.closeButton)?.superview else { return }
            bar.needsLayout = true
            bar.layoutSubtreeIfNeeded()
        }
    }
}

/// What Preview does under its title (owner, 10 Dec 2026: "a soft fade of the page edge under the title only while a
/// page is under it. No bar, no glass, no line." and, later that day, "preview's shadow fade is much more fadey"):
/// pages scrolled under the title show faded toward the canvas, most at the window's top and easing out to nothing
/// about twice the title bar's height down, and blurred in the top half; the same whether the window is active or not.
/// It comes in as the pages scroll from their rest (`LaerPDFView.titleFadeStrength`). Preview fades toward its own bar
/// colour and so tints the empty canvas; this fades toward the canvas itself, so over the empty canvas there is nothing.
///
/// PDFKit scrolls continuously beneath the fade. On screen it is two layers, a blur of what is under it and a tint over
/// that, which the window server composites with the pages, so it never trails them and costs the main thread nothing as
/// they move. (Drawing the strip again took 11 to 40 ms of every pinch step, 22 Dec 2026.) A view drawn into a bitmap has
/// no compositor, so there, and if macOS drops the blur layer, the blurred pages are drawn under the tint instead.
@MainActor
final class PDFTitleFadeView: NSView {
    /// Measured against Preview in a dark appearance (10 Dec 2026) over a white page, its title and its text.
    enum Look {
        typealias Stop = (at: CGFloat, amount: CGFloat)
        /// How far a white page goes toward a dark canvas, down the strip from its top (0) to its bottom (1), mixed in
        /// sRGB as the screen shows it: Preview's own curve over a blank page, measured beside ours on one screen and
        /// smoothed (10 Dec 2026), so it eases in, falls steadily and tails off slowly. Stops read straight off a
        /// measurement carry its noise as bends in the slope, which show as a hard drop partway down (owner: "think of
        /// it like a hair cut"; "there's still a clear and hard drop").
        static let fade: [Stop] = [(0, 0.636), (0.05, 0.633), (0.1, 0.624), (0.15, 0.604), (0.2, 0.578), (0.25, 0.544),
                                   (0.3, 0.502), (0.35, 0.455), (0.4, 0.405), (0.45, 0.35), (0.5, 0.293), (0.55, 0.239),
                                   (0.6, 0.189), (0.65, 0.144), (0.7, 0.106), (0.75, 0.076), (0.8, 0.052), (0.85, 0.034),
                                   (0.9, 0.02), (0.95, 0.009), (1, 0)]
        /// A light canvas fades the text rather than the paper, so the same curve goes further: text under the title
        /// shows only faintly. Not measured against Preview.
        static let lightFade: CGFloat = 1.4
        /// The blur at the strip's top, easing out to none halfway down, about the title bar's bottom edge.
        static let blur: CGFloat = 4
        static let blurMask: [Stop] = [(0, 1), (0.25, 0.45), (0.5, 0)]
        /// Close to PDFKit's page shadow, so it does not stop at the strip's edge.
        static let shadowBlur: CGFloat = 16
        static let shadowAlpha: CGFloat = 0.12
    }

    private weak var pdfView: LaerPDFView?
    /// Mixes in sRGB, where the fade was measured; in linear light a page under the title would stay much brighter.
    private static let context = CIContext(options: [.cacheIntermediates: false,
                                                     .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any])

    /// How far the fade has come in, from none to all of it.
    var strength: CGFloat = 1 {
        didSet { if strength != oldValue { applyStrength() } }
    }

    /// Blurs what the window shows under it. Nil draws the blurred pages instead.
    let blur: CALayer?
    private let blurMask = CAGradientLayer()
    private let tint = CAGradientLayer()

    init(pdfView: LaerPDFView, blur: CALayer? = PDFTitleFadeView.makeBlur()) {
        self.pdfView = pdfView
        self.blur = blur
        super.init(frame: .zero)
        wantsLayer = true
        layer?.actions = ["contents": NSNull()]
        layerContentsRedrawPolicy = blur == nil ? .onSetNeedsDisplay : .never
        for gradient in [blurMask, tint] {
            gradient.startPoint = CGPoint(x: 0.5, y: 1)
            gradient.endPoint = CGPoint(x: 0.5, y: 0)
        }
        blurMask.colors = Look.blurMask.map { CGColor(gray: 0, alpha: $0.amount) }
        blurMask.locations = Look.blurMask.map { $0.at as NSNumber }
        tint.locations = Look.fade.map { $0.at as NSNumber }
        if let blur {
            blur.mask = blurMask
            layer?.addSublayer(blur)
        }
        layer?.addSublayer(tint)
    }

    /// Core Animation's layer that filters what is behind it in the window (private, seen on macOS 27.3).
    private static func makeBlur() -> CALayer? {
        let make = NSSelectorFromString("filterWithType:")
        guard let layerType = NSClassFromString("CABackdropLayer") as? CALayer.Type,
              let filterType = NSClassFromString("CAFilter") as? NSObject.Type, filterType.responds(to: make),
              let filter = filterType.perform(make, with: "gaussianBlur")?.takeUnretainedValue() as? NSObject,
              let keys = filter.value(forKey: "inputKeys") as? [String],
              keys.contains("inputRadius"), keys.contains("inputNormalizeEdges") else { return nil }
        filter.setValue(Look.blur, forKey: "inputRadius")
        // The window's top edge does not darken the blur.
        filter.setValue(true, forKey: "inputNormalizeEdges")
        let layer = layerType.init()
        layer.filters = [filter]
        return layer
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private func applyStrength() {
        withoutAnimation {
            blur?.opacity = Float(strength)
            tint.opacity = Float(strength)
        }
    }

    /// Places the layers and takes the canvas's colour for the tint.
    private func layoutLayers() {
        guard let pdfView else { return }
        let canvas = canvas(of: pdfView), reach = isDark ? 1 : Look.lightFade
        withoutAnimation {
            for layer in [blur, blurMask, tint] { layer?.frame = bounds }
            tint.colors = Look.fade.map { canvas.copy(alpha: min($0.amount * reach, 1)) ?? canvas }
        }
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        layoutLayers()
        refresh()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layoutLayers()
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refresh()
    }

    var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    /// The blurred pages under the title now, without the tint, drawn again only when something under it changed since.
    var image: CGImage? {
        if isStale {
            isStale = false
            drawCount += 1
            drawn = pdfView.flatMap(render)
        }
        return drawn
    }
    private var drawn: CGImage?
    /// How many times the blurred pages have been drawn, which takes longer than a frame.
    private(set) var drawCount = 0
    private var isStale = true

    /// Marks the blurred pages to be drawn again. Call it whenever the pages move. They are drawn when the window next
    /// displays them, if it does, so a scroll that moves the pages several times in one frame draws it once.
    func refresh() {
        isStale = true
        if blur == nil { needsDisplay = true }
    }

    // Drawn rather than set as the layer's contents, so a view drawn into a bitmap (a snapshot) shows it too.
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // Only a bitmap has a width in pixels; on screen the blur layer does this.
        if blur != nil, context.width == 0 { return }
        guard let image else { return }
        context.interpolationQuality = .none
        if isFlipped {
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        context.draw(image, in: bounds)
    }

    /// What PDFKit shows behind the pages, in this view's appearance: the colours it was given, or with none (the
    /// reader's clear background) the text background colour, white in a light appearance and a dark grey in a dark
    /// one. Resolved here rather than read from PDFKit's scroll view layer: that layer takes the new appearance's
    /// colour only after this view hears of the change, and is not set at all before the view is first on screen.
    private func canvas(of pdfView: LaerPDFView) -> CGColor {
        let scroll = pdfView.documentScrollView
        let given = scroll?.drawsBackground == true ? scroll?.backgroundColor ?? pdfView.backgroundColor : pdfView.backgroundColor
        let color = (given.usingColorSpace(.sRGB)?.alphaComponent ?? 1) > 0 ? given : NSColor.textBackgroundColor
        var resolved = CGColor.clear
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = (color.usingColorSpace(.sRGB) ?? color).cgColor
        }
        return resolved
    }

    private func render(_ pdfView: LaerPDFView) -> CGImage? {
        guard !isHidden, bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = window?.backingScaleFactor ?? 2
        // Pages beyond the strip blur into it, so draw them too.
        let margin = ceil(max(Look.blur * 3, Look.shadowBlur * 1.5))
        let area = bounds.insetBy(dx: -margin, dy: -margin)
        let width = Int((area.width * scale).rounded(.up)), height = Int((area.height * scale).rounded(.up))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = Self.bitmap(width, height, in: space) else { return nil }
        let canvas = canvas(of: pdfView)
        let box = pdfView.displayBox
        let pages = nearbyPages(of: pdfView).compactMap { page -> (PDFPage, CGRect)? in
            let rect = convert(pdfView.convert(page.bounds(for: box), from: page), from: pdfView).standardized
            return rect.intersects(area) ? (page, rect) : nil
        }
        guard !pages.isEmpty else { return nil }
        context.setFillColor(canvas)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // The context runs up from the bottom, as this view does unless it is flipped.
        context.scaleBy(x: scale, y: scale)
        if isFlipped {
            context.translateBy(x: 0, y: area.height)
            context.scaleBy(x: 1, y: -1)
        }
        context.translateBy(x: -area.minX, y: -area.minY)
        // Only the strip and its margin: the rest of each page is clipped before it is drawn.
        context.clip(to: area)
        for (page, rect) in pages {
            context.saveGState()
            // PDFKit's soft page shadow, which the blur takes on as it does in the rest of the view.
            context.setShadow(offset: .zero, blur: Look.shadowBlur * scale, color: NSColor(white: 0, alpha: Look.shadowAlpha).cgColor)
            context.setFillColor((page as? LaerPDFPage)?.drawsDark == true ? LaerPDFPage.darkPaper : .white)
            context.fill(rect)
            context.setShadow(offset: .zero, blur: 0, color: nil)
            if isFlipped {
                // Pages draw upright: undo the flip within the page's rect.
                context.translateBy(x: rect.minX, y: rect.maxY)
                context.scaleBy(x: pdfView.scaleFactor, y: -pdfView.scaleFactor)
            } else {
                context.translateBy(x: rect.minX, y: rect.minY)
                context.scaleBy(x: pdfView.scaleFactor, y: pdfView.scaleFactor)
            }
            // `draw` turns the page by its rotation itself; turning it here too drew turned pages askew.
            page.draw(with: box, to: context)
            context.restoreGState()
        }
        // Find's marks sit on the pages, so under the title they blur and fade with them; the original marks
        // remain visible beneath the tint.
        for marks in [pdfView.findMarks, pdfView.currentFindMark] where marks.superview === pdfView && !marks.rects.isEmpty {
            marks.draw(PDFFindMarkOverlay.path(for: marks.rects.map { convert($0, from: marks) }), in: context)
        }
        guard let drawn = context.makeImage() else { return nil }

        // In image pixels, up from the bottom.
        let top = (margin + bounds.height) * scale, bottom = margin * scale
        let blurred = CIImage(cgImage: drawn).clampedToExtent().applyingGaussianBlur(sigma: Look.blur * scale)
        guard let mask = Self.ramp(Look.blurMask, from: top, to: bottom, height: height, in: space, color: {
                  CGColor(srgbRed: 0, green: 0, blue: 0, alpha: $0 * strength)
              })
        else { return nil }
        let crop = CGRect(x: margin * scale, y: margin * scale, width: bounds.width * scale, height: bounds.height * scale)
        let softPage = blurred.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: mask])
        return Self.context.createCGImage(softPage.cropped(to: crop), from: crop, format: .RGBA8, colorSpace: space)
    }

    /// A vertical ramp through `stops`, from the strip's top to its bottom (in image pixels, up from the bottom), as
    /// wide as anything it is laid over.
    private static func ramp(_ stops: [Look.Stop], from top: CGFloat, to bottom: CGFloat, height: Int, in space: CGColorSpace,
                             color: (CGFloat) -> CGColor) -> CIImage? {
        guard let context = bitmap(1, height, in: space),
              let gradient = CGGradient(colorsSpace: space, colors: stops.map { color($0.amount) } as CFArray,
                                        locations: stops.map(\.at)) else { return nil }
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        return context.makeImage().map { CIImage(cgImage: $0).clampedToExtent() }
    }

    private static func bitmap(_ width: Int, _ height: Int, in space: CGColorSpace) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private func nearbyPages(of pdfView: PDFView) -> [PDFPage] {
        guard let document = pdfView.document else { return [] }
        let visible = pdfView.visiblePages.map { document.index(for: $0) }
        guard let first = visible.min(), let last = visible.max() else { return [] }
        return (max(0, first - 1)...min(document.pageCount - 1, last + 1)).compactMap { document.page(at: $0) }
    }
}

/// Puts the fade under focus mode's title on a PDF while the title shows, and takes it off after.
struct ReaderFocusTitleFade: NSViewRepresentable {
    let pdfView: LaerPDFView

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        if view.pdfView !== pdfView { view.pdfView?.titleFadeHeight = 0 }
        view.pdfView = pdfView
        pdfView.titleFadeHeight = ReaderFocusChrome.titleFadeDepth
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        view.pdfView?.titleFadeHeight = 0
    }

    final class Anchor: NSView {
        weak var pdfView: LaerPDFView?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Watches the reader's window for focus mode: Esc leaves it, and full screen gives the title bar to the system.
struct ReaderFocusWindowWatch: NSViewRepresentable {
    let isFocused: Bool
    let findIsOpen: Bool
    @Binding var isFullScreen: Bool
    let exit: () -> Void

    func makeNSView(context: Context) -> WatchView { WatchView() }

    func updateNSView(_ view: WatchView, context: Context) {
        view.escape.isFocused = isFocused
        view.escape.findIsOpen = findIsOpen
        view.escape.exit = exit
        let binding = $isFullScreen
        view.onFullScreen = { full in if binding.wrappedValue != full { binding.wrappedValue = full } }
    }

    static func dismantleNSView(_ view: WatchView, coordinator: ()) { view.stop() }

    final class WatchView: NSView {
        let escape = ReaderFocusEscape()
        var onFullScreen: ((Bool) -> Void)?
        private var monitor: Any?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            escape.window = window
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.escape.takes(event) == true } ? nil : event
            }
            // A closed window may stay alive (Settings keeps the app running); it must not keep focus mode's title.
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.escape.exit() }
            })
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reportFullScreen() }
                })
            }
            DispatchQueue.main.async { [weak self] in self?.reportFullScreen() }
        }

        private func reportFullScreen() {
            guard let window else { return }
            onFullScreen?(window.styleMask.contains(.fullScreen))
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }
    }
}

/// Esc leaves focus mode only when nothing nearer takes it: Find closes first, a field being typed in (the
/// search palette, say) keeps its own Esc, and popovers, menus and sheets are other windows that handle theirs.
@MainActor
final class ReaderFocusEscape {
    weak var window: NSWindow?
    var isFocused = false
    var findIsOpen = false
    var exit: () -> Void = {}

    /// True when Esc left focus mode, so the key goes no further.
    func takes(_ event: NSEvent) -> Bool {
        guard isFocused, !findIsOpen, event.type == .keyDown, event.keyCode == 53,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              let window, event.window === window, window.attachedSheet == nil else { return false }
        if let editor = window.firstResponder as? NSTextView, editor.isEditable { return false }
        exit()
        return true
    }
}

/// What focus mode adds to the reader: the title, Esc, and keyboard focus kept out of the hidden course.
struct ReaderFocusLayer: ViewModifier {
    @Environment(AppModel.self) private var model
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = false
    /// The annotation tools open when focus mode began, reopened when it ends.
    @State private var reopensMarkup: ReaderPDFMarkup?
    @Environment(\.readerFocusProgress) private var progress
    let find: ReaderFind
    @Binding var isFullScreen: Bool
    let handoff: ReaderFocusHandoff
    let markup: ReaderPDFMarkup?
    let controller: PDFController?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if ReaderFocusChrome.showsNativeTitle(isFocused: model.readerIsFocused, progress: progress), let item = model.viewerItem {
                    ReaderFocusTitleBar(title: item.title, fileURL: item.fileURL, controller: controller,
                                        showsStrip: !isFullScreen)
                }
            }
            .background {
                ReaderFocusWindowWatch(isFocused: model.readerIsFocused, findIsOpen: find.isOpen,
                                       isFullScreen: $isFullScreen) { model.setReaderFocused(false) }
            }
            // Focus mode is part of the new interface; the classic one has no way out of it.
            .onChange(of: usesNewUI) { if !usesNewUI { model.setReaderFocused(false) } }
            .onChange(of: model.readerIsFocused) { _, focused in
                if focused {
                    // Its toolbar lives with the reader controls, which focus mode hides; leaving brings it back.
                    reopensMarkup = markup?.isOpen == true ? markup : nil
                    markup?.close()
                    handoff.maximise(document: controller?.view)
                } else {
                    if let reopensMarkup, reopensMarkup === markup, reopensMarkup.isAvailable, !reopensMarkup.isOpen {
                        reopensMarkup.toggle()
                    }
                    reopensMarkup = nil
                    if !model.viewerIsFull { handoff.restore() }
                }
            }
    }
}
