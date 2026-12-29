import AppKit
import PDFKit
import SwiftUI

extension PDFDocument {
    /// The page's place from 0, or nil once it is no longer in the document. PDFKit answers `NSNotFound`, which is no
    /// number to count on from.
    nonisolated func number(of page: PDFPage) -> Int? {
        let index = index(for: page)
        return index == NSNotFound ? nil : index
    }
}

/// A PDF view whose right-click menu also rotates the page under the pointer or the whole file.
final class LaerPDFView: PDFView {
    private var pageAppearance = ReaderPageAppearance.matchAppearance
    /// The delegate whenever no other reader feature (citation links) has taken it.
    let linkPolicy = ReaderPDFLinkPolicy()

    override init(frame: NSRect) {
        super.init(frame: frame)
        delegate = linkPolicy
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        delegate = linkPolicy
    }

    /// Whether the pages draw dark. PDFKit still renders and tiles them; each tile is remapped as it is drawn.
    private(set) var usesDarkPages = false
    /// Whether background dark rendering and preview work is stopped, as it is while the view is out of its window.
    private(set) var isWorkCancelled = false

    /// Where the view waits while its tab is hidden, if it may.
    weak var shelf: HiddenPDFShelf?
    /// Whether the view waits there now: in the window, so PDFKit keeps the drawn pages, but not on screen.
    private(set) var isShelved = false {
        didSet { (document as? LaerPDFDocument)?.pageStyle.isHidden = isShelved }
    }
    /// Whether the view is in a window, in its tab.
    var isInTab: Bool { window != nil && !isShelved }

    /// Shows a document with the current page appearance. (`document` itself is not overridden:
    /// PDFKit reads it from its page analysis threads.)
    func show(_ document: PDFDocument) {
        if self.document !== document {
            if let previous = self.document as? LaerPDFDocument {
                previous.pageStyle.cancelWork()
                ReaderPDFDarkRenderer.discardTiles(for: previous)
            }
            zoomPreviewsStorage?.cancel()
        }
        isWorkCancelled = false
        if let darkDocument = document as? LaerPDFDocument {
            darkDocument.pageStyle.resumeWork()
            darkDocument.pageStyle.isHidden = isShelved
            darkDocument.pageStyle.isDark = usesDarkPages
        }
        self.document = document
        observePages()
        zoomPreviews.watchPages()
        prepareNearbyPages()
        setPaperAtSource()
        watchPaper()
    }

    func setPageAppearance(_ appearance: ReaderPageAppearance) {
        pageAppearance = appearance
        updatePageAppearance()
    }

    func updatePageAppearance() {
        let scheme: ColorScheme = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        let dark = pageAppearance.usesDarkPages(in: scheme)
        guard dark != usesDarkPages else { return }
        // A hidden tab would come back in its old look for a moment. Out of the window, PDFKit forgets the drawn pages.
        if isShelved { removeFromSuperview() }
        usesDarkPages = dark
        (document as? LaerPDFDocument)?.pageStyle.isDark = dark
        if dark { ReaderPDFDarkRenderer.prepare() }
        if !isWorkCancelled { prepareNearbyPages() }
        setPaperAtSource()
        redrawPages()
        if !dark { stopWatchingPaper() }
        blendSelections(clearPaperContents: true)
        if dark, !isWorkCancelled { watchPaper() }
        layoutOverlays()
        onPageAppearanceChange?()
    }

    override func layoutDocumentView() {
        super.layoutDocumentView()
        zoomPreviews.watchPages()
        zoomPreviews.update()
        watchPaper()
    }

    /// PDFKit multiplies its pale blue selection into the page, which barely shows on dark paper.
    /// On dark pages the selection's layers take the difference instead: the dark paper under a
    /// selection turns close to a light page's selection blue and light text turns dark on it, as
    /// on a light page. PDFKit's selection layers are found by class name; if a macOS update
    /// renames them, selections keep PDFKit's own look.
    func blendSelections(clearPaperContents: Bool = false) {
        let blends = ["multiplyBlendMode", "differenceBlendMode"]
        let wanted = blends[usesDarkPages ? 1 : 0]
        var visited: Set<ObjectIdentifier> = []
        func visit(_ layer: CALayer, inSelection: Bool) {
            guard visited.insert(ObjectIdentifier(layer)).inserted else { return }
            let kind = Self.kind(of: layer)
            let selection = inSelection || kind == .selection
            if selection, let filter = layer.compositingFilter as? String, blends.contains(filter), filter != wanted {
                layer.compositingFilter = wanted
            }
            if kind == .page {
                if usesDarkPages, usesPaperWatchers { observePageLayer(layer) }
                paintPaper(under: layer, clearContents: clearPaperContents)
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
        return PrivateMethod.has(PDFView.self, setter, as: "v@:@") && PrivateMethod.has(PDFView.self, getter, as: "@@:")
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
        var visited: Set<ObjectIdentifier> = []
        var livePages: Set<ObjectIdentifier> = []
        var livePapers: Set<ObjectIdentifier> = []
        func visit(_ layer: CALayer) {
            let id = ObjectIdentifier(layer)
            guard visited.insert(id).inserted else { return }
            if Self.isPageLayer(layer) {
                livePages.insert(id)
                observePageLayer(layer)
                livePapers.formUnion(paintPaper(under: layer))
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
                    self.paintPaper(under: layer)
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

    static func isPageLayer(_ layer: CALayer) -> Bool { kind(of: layer) == .page }

    private enum LayerKind { case page, selection, other }
    private static var layerKinds: [ObjectIdentifier: LayerKind] = [:]

    /// PDFKit's layers are looked over at every step of a scroll or zoom, and spelling out a class's name took most of
    /// that time, so each class is named once.
    private static func kind(of layer: CALayer) -> LayerKind {
        let type = type(of: layer)
        if let known = layerKinds[ObjectIdentifier(type)] { return known }
        let name = String(describing: type)
        let kind: LayerKind = name.contains(selectionLayerName) ? .selection
            : name.hasPrefix(pageLayerName) && !name.contains("Tile") ? .page : .other
        layerKinds[ObjectIdentifier(type)] = kind
        return kind
    }

    /// PDFKit puts a plain white layer under a page's tiles, and a tile has no picture until it
    /// has been drawn. When a zoom or scroll brings in tiles or whole pages, that white paper shows
    /// through for a few frames before the dark tiles land (a white tear in dark mode). On dark
    /// pages the paper layer is the dark paper, so a tile still to come is the colour its pixels
    /// will be near. It is found by shape (an opaque white or dark paper layer the size of the page,
    /// with nothing in it); if a macOS update changes the layers, the paper stays PDFKit's white.
    /// Returns the dark paper layers it found.
    @discardableResult
    private func paintPaper(under pageLayer: CALayer, clearContents: Bool = false) -> Set<ObjectIdentifier> {
        let dark = usesDarkPages
        let paper = dark ? LaerPDFPage.darkPaper : Self.lightPaper
        var livePapers: Set<ObjectIdentifier> = []
        // Only the page-sized paper layer is watched; tiles and annotation layers keep their own colours.
        for layer in pageLayer.sublayers ?? []
        where layer.sublayers?.isEmpty ?? true && layer.bounds.size == pageLayer.bounds.size {
            if dark {
                livePapers.insert(ObjectIdentifier(layer))
                if usesPaperWatchers { observePaperLayer(layer) }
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
        return livePapers
    }

    /// Part of the class name of PDFKit's selection layers (`PDFPageLayerSelectionEffect` in macOS 26).
    static let selectionLayerName = "SelectionEffect"

    var onPageAppearanceChange: (() -> Void)?

    private var pageObservers: [NSObjectProtocol] = []

    private func observePages() {
        guard pageObservers.isEmpty else { return }
        let center = NotificationCenter.default
        pageObservers = [
            center.addObserver(forName: LaerPDFPage.mapReady, object: nil, queue: .main) { [weak self] note in
                let page = note.object as? LaerPDFPage
                MainActor.assumeIsolated {
                    guard let self, let page, let current = self.document, page.document === current else { return }
                    self.redrawAnnotations(afterMapOf: page)
                    self.titleFade?.refresh()
                }
            },
            center.addObserver(forName: .PDFViewPageChanged, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.prepareNearbyPages()
                    // Without continuous scrolling a page can turn with nothing scrolled, so `pagesMoved` never hears of it.
                    if self.tracksOverlayScroll { self.layoutOverlays() }
                }
            },
            center.addObserver(forName: .PDFViewSelectionChanged, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.usesDarkPages else { return }
                    self.blendSelections()
                }
            },
            center.addObserver(forName: .PDFViewScaleChanged, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pagesMoved() }
            },
        ]
        if let scroll = documentScrollView {
            pageObservers.append(center.addObserver(forName: NSScrollView.willStartLiveMagnifyNotification, object: scroll,
                                                        queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isPinching = true
                    self?.scrollBar?.pinchBegan()
                }
            })
            pageObservers.append(center.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification, object: scroll,
                                                        queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pagesMoved()
                    self?.isPinching = false
                    self?.scrollBar?.pinchEnded()
                    self?.zoomPreviews.update()
                }
            })
        }
        if let clip = documentScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            pageObservers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip,
                                                        queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pagesMoved() }
            })
        }
    }

    /// Every scroll and zoom step comes through here, so it does each thing once, with the pages where they end up.
    private func pagesMoved() {
        // Moves within `followZoom` are steps on the way.
        guard !isPlacingPages else { return }
        followZoom()
        publishVisibleRects()
        layoutTitleFade()
        if tracksOverlayScroll { layoutOverlays() }
    }

    private var zoomPreviewsStorage: ReaderZoomPreviews?
    var zoomPreviews: ReaderZoomPreviews {
        if let existing = zoomPreviewsStorage { return existing }
        let created = ReaderZoomPreviews(view: self)
        zoomPreviewsStorage = created
        return created
    }

    /// Tells the dark renderer what is on screen, so it can render a zoom's or scroll's tiles
    /// together rather than one at a time.
    private func publishVisibleRects() {
        guard !isWorkCancelled, !isShelved else { return }
        // After the pages, so the zoom it gives is taken for theirs.
        defer { zoomPreviews.update() }
        guard let tiles = (document as? LaerPDFDocument)?.pageStyle.tiles else { return }
        guard usesDarkPages else {
            ReaderPDFDarkRenderer.setVisible([:], in: tiles)
            return
        }
        // Page views that scroll in have PDFKit's own selection blend.
        blendSelections()
        var rects: [UInt64: CGRect] = [:]
        for page in visiblePages {
            guard let darkPage = page as? LaerPDFPage else { continue }
            rects[darkPage.tileToken] = convert(bounds, to: page).applying(page.transform(for: displayBox))
        }
        ReaderPDFDarkRenderer.setVisible(rects, in: tiles)
    }

    /// Builds dark page maps for the pages around the current one before they scroll into view.
    private func prepareNearbyPages() {
        guard !isWorkCancelled, !isShelved else { return }
        publishVisibleRects()
        guard usesDarkPages, let document, let index = currentPage.flatMap(document.number) else { return }
        if let darkDocument = document as? LaerPDFDocument {
            let style = darkDocument.pageStyle
            let generation = style.workGeneration
            darkDocument.scanDecision.prepare { [weak style] in style?.isPreparing(generation: generation) == true }
        }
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
        if let document = document as? LaerPDFDocument { ReaderPDFDarkRenderer.discardPreparedTiles(for: document) }
        let retile = NSSelectorFromString("forceTileUpdate")
        for page in documentView?.subviews ?? [] {
            if PrivateMethod.has(type(of: page), retile, as: "v@:") {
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
        updateSurround()
        updatePageAppearance()
    }

    /// What lies round and between the pages. In Light it is the reader's own surface, a step off the paper: a shadow
    /// there ended short of the pane's sides and stood as a grey band between two pages. Dark keeps PDFKit's surround
    /// and its soft shadow.
    func updateSurround() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if pageShadowsEnabled != dark { pageShadowsEnabled = dark }
        let surround = dark ? NSColor.clear : NSColor(Color.readerStage)
        if backgroundColor != surround { backgroundColor = surround }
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
    /// Rotates a page, or every page for nil.
    var onRotate: ((PDFPage?) -> Void)?
    var onReset: (() -> Void)?
    var onAttach: (() -> Void)?
    var onWillDetach: (() -> Void)?
    var onFirstLayoutInWindow: (() -> Void)?
    var onWidthChange: ((CGFloat) -> Void)?

    static func holdingKeys(in window: NSWindow?) -> LaerPDFView? {
        guard let focused = window?.firstResponder as? NSView else { return nil }
        return sequence(first: focused, next: \.superview).lazy.compactMap { $0 as? LaerPDFView }.first
    }

    var holdsKeys: Bool { window != nil && Self.holdingKeys(in: window) === self }

    override func setFrameSize(_ size: NSSize) {
        let width = frame.width
        if size.width != width, placeBeforeResize == nil, isInTab, let place = topPlace {
            placeBeforeResize = (place.page, place.point, scaleFactor)
        }
        super.setFrameSize(size)
        if size.width != width { onWidthChange?(size.width) }
    }

    /// The `topPlace` before the width changed, and the zoom then.
    private var placeBeforeResize: (page: PDFPage, point: CGPoint, scale: CGFloat)?

    /// Fitting the pages to a new width, PDFKit keeps the spot at the view's edge where it was, and what was below the
    /// floating controls slides under them.
    private func keepPlaceAfterResize() {
        guard let place = placeBeforeResize else { return }
        placeBeforeResize = nil
        guard scaleFactor != place.scale, place.page.document === document else { return }
        scrollBelowControls(place.point, on: place.page)
    }

    var allowsRotation = true
    var hasCustomRotation: (() -> Bool)?
    private var currentFindMatch: PDFSelection?
    private var findMatchesByPage: [PDFPage: [PDFSelection]] = [:]
    private var visibleFindRects: [PDFPage: [(match: PDFSelection, rect: CGRect)]] = [:]
    let findMarks = PDFFindMarkOverlay(color: NSColor(NewUITokens(scheme: .light).findMatch))
    let currentFindMark = PDFFindMarkOverlay(color: NSColor(NewUITokens(scheme: .light).findCurrentMatch))
    /// Whether the find, markup and citation overlays have anything to lay out again while the pages scroll.
    private var tracksOverlayScroll = false

    /// Room kept clear above the first page at rest while pages scroll under floating controls.
    var topContentInset: CGFloat = 0 {
        didSet { if topContentInset != oldValue { applyContentInsets() } }
    }

    /// How far the Find bar reaches down this view; 0 while Find is closed.
    var findBarBottom: CGFloat = 0 {
        didSet { if findBarBottom == 0 { findRoom = 0 } }
    }

    /// Extra room above the first page while the match shown is at its top. It stays until another match needs less or
    /// Find closes, so the page does not move at every letter typed.
    private var findRoom: CGFloat = 0 {
        didSet { if findRoom != oldValue { applyContentInsets() } }
    }

    /// The top inset for a zoom, when it depends on the zoom (focus mode); nil keeps `topContentInset` as it is.
    var topInsetAtScale: (@MainActor (CGFloat) -> CGFloat)?

    var scrollBar: ReaderScrollBar? {
        if madeScrollBar == nil { madeScrollBar = documentScrollView.map { ReaderScrollBar($0) } }
        return madeScrollBar
    }
    private var madeScrollBar: ReaderScrollBar?
    private var scrollMonitor: Any?

    private func watchFingers() {
        if isInTab, let documentScrollView { ReaderPinch.prepare(documentScrollView) }
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        guard isInTab else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let window = self.window, event.window === window else { return }
                // A scroll ends wherever the pointer is by then.
                if event.phase != .mayBegin || self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    self.scrollBar?.hear(event.phase)
                }
            }
            return event
        }
    }

    /// From the start of a trackpad pinch until its bounce has settled. PDFKit reports the new scale just before that.
    private(set) var isPinching = false

    /// The scale the pages were last placed at.
    private var placedScale: CGFloat = 0
    private var isPlacingPages = false

    /// While a pinch takes a step: where the pages were before it, and the spot in them under the pointer.
    private var pinchStart: (bounds: CGRect, spot: CGPoint)?

    /// Runs one step of a pinch, which `followZoom` places. The pointer rather than the event says where: a pinch's
    /// events keep the place it began at.
    func pinchStep(_ zoom: () -> Void) {
        if let window, let clip = documentScrollView?.contentView {
            pinchStart = (clip.bounds, clip.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil))
        }
        zoom()
        pinchStart = nil
    }

    /// `bounds` moved so the spot under the pointer stays there through the step.
    private func aboutPointer(_ bounds: CGRect) -> CGRect {
        guard let pinchStart, pinchStart.bounds.width > 0 else { return bounds }
        let (start, spot) = pinchStart, scale = bounds.width / start.width
        return CGRect(x: spot.x + (start.minX - spot.x) * scale, y: spot.y + (start.minY - spot.y) * scale, width: bounds.width, height: bounds.height)
    }

    /// The room above the first page follows the zoom through every step of it, however it is zoomed. Set only once a
    /// pinch had settled, it moved the text in one step, and a first page bounced to its old rest before going to the new
    /// one; a double tap's zoom posts no scale change at all, and kept the old zoom's room.
    ///
    /// AppKit lets a pinch carry the pages past where they can rest, and slides them back once the fingers lift: up to
    /// 118 pt sideways (measured 22 Dec 2026). Each step stops at the pages' own limits instead, so nothing is left to
    /// put right when the pinch ends. Within the limits the text stays under the pointer.
    private func followZoom() {
        guard let scroll = documentScrollView, scaleFactor > 0 else { return }
        if scaleFactor != placedScale {
            placedScale = scaleFactor
            scrollBar?.zoomed()
        }
        let inset = topInsetAtScale?(scaleFactor) ?? topContentInset
        guard isPinching || inset != topContentInset else { return }
        isPlacingPages = true
        defer { isPlacingPages = false }
        let clip = scroll.contentView
        // AppKit moves the pages by an inset's change; in a zoom they stay with the pointer.
        let zoomed = clip.bounds
        topContentInset = inset
        var held = isPinching ? clip.constrainBoundsRect(aboutPointer(zoomed)).origin : zoomed.origin
        if held != clip.bounds.origin { clip.scroll(to: held) }
        // AppKit does not hold a double tap's animated steps to the inset.
        if topInsetAtScale != nil, let documentView, documentView.frame.height > clip.bounds.height,
           let distance = firstPageDistanceFromTop, distance > restDistance(inset: inset) + 0.01 {
            let excess = abs(clip.convert(CGSize(width: 0, height: 1), from: self).height) * (distance - restDistance(inset: inset))
            held.y += documentView.isFlipped ? excess : -excess
            clip.scroll(to: held)
        }
        if clip.bounds.origin != zoomed.origin { scroll.reflectScrolledClipView(clip) }
    }

    var bottomContentInset: CGFloat = 0 {
        didSet { if bottomContentInset != oldValue { applyContentInsets() } }
    }

    /// How far this view reaches below the reader while the sidebar closes. The document still ends at the reader's edge.
    var hiddenBottomHeight: CGFloat = 0 {
        didSet { if hiddenBottomHeight != oldValue { applyContentInsets() } }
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
        guard titleFadeHeight > 0, documentScrollView != nil else {
            titleFade?.removeFromSuperview()
            titleFade = nil
            return
        }
        let fade = titleFade ?? PDFTitleFadeView(pdfView: self)
        if fade.superview !== self { addSubview(fade, positioned: .above, relativeTo: nil) }
        titleFade = fade
        // `pagesMoved` places it as the pages scroll and zoom.
        observePages()
        for name in [Notification.Name.PDFViewDocumentChanged, .PDFViewDisplayBoxChanged] {
            titleFadeObservers.append(NotificationCenter.default.addObserver(forName: name, object: self, queue: nil) { @Sendable [weak self] _ in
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
        fade.refresh()
    }

    /// The fade stays above the find, markup and citation overlays added after it, so their colours fade
    /// with the page.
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
        let insets = NSEdgeInsets(top: topContentInset + findRoom, left: 0, bottom: bottomContentInset + hiddenBottomHeight, right: 0)
        let current = scroll.contentInsets
        if current.top != insets.top || current.left != 0 || current.bottom != insets.bottom || current.right != 0 {
            // A first page resting under the old inset follows the new one, instead of staying where it was.
            let wasResting = !isPlacingPages && abs((firstPageDistanceFromTop ?? .infinity) - restDistance(inset: current.top)) <= 12
            if let scrollBar { scrollBar.quietly { scroll.contentInsets = insets } } else { scroll.contentInsets = insets }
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
        (document?.page(at: 0)).map { distanceFromTop(of: $0.bounds(for: .cropBox), on: $0) }
    }

    private func distanceFromTop(of rect: CGRect, on page: PDFPage) -> CGFloat {
        let rect = convert(rect, from: page)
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

    /// The page and the spot on it just below the floating controls. Unlike a scroll offset it means the same place
    /// at another width, zoom or page margin.
    var topPlace: (page: PDFPage, point: CGPoint)? {
        let top = CGPoint(x: bounds.midX, y: isFlipped ? topContentInset : bounds.height - topContentInset)
        return page(for: top, nearest: true).map { ($0, convert(top, to: $0)) }
    }

    private func scrollBelowControls(_ point: CGPoint, on page: PDFPage) {
        let spot = convert(point, from: page)
        scrollPages(down: topContentInset - (isFlipped ? spot.y : bounds.height - spot.y))
    }

    /// Scrolls so `point` is the `topPlace`, as far as the pages can go, with the clip view at `x` if given.
    func scroll(to point: CGPoint, on page: PDFPage, x: CGFloat?) {
        scrollBelowControls(point, on: page)
        guard let scroll = documentScrollView else { return }
        let clip = scroll.contentView
        var wanted = clip.bounds
        if let x { wanted.origin.x = x }
        let origin = clip.constrainBoundsRect(wanted).origin
        if origin != clip.bounds.origin {
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
        }
        restFirstPage()
    }

    /// PDFKit measures the top inset in unscaled points when it scrolls a page to the top, so a zoomed page
    /// can land short of it, under the floating controls. Scroll the rest of the way.
    override func go(to page: PDFPage) {
        super.go(to: page)
        guard topContentInset > 0 else { return }
        let shortfall = topContentInset - distanceFromTop(of: page.bounds(for: .cropBox), on: page)
        if shortfall > 0.5 { scrollPages(down: shortfall) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        // AppKit sends a whole pinch to the view it began on, and drops the rest of it if that view goes. The page under
        // the pointer can leave the screen on the way; the scroll view, which does the zooming, stays.
        if NSApp.currentEvent?.type == .magnify, let hit, let scroll = documentScrollView, hit.isDescendant(of: scroll) { return scroll }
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

    func showCurrentFindMatch(_ match: PDFSelection?, again: Bool = false) {
        guard again || currentFindMatch !== match else { return }
        currentFindMatch = match
        if let match {
            go(to: match)
            clearFindBar(of: match)
        }
        layoutFindMarks()
    }

    /// PDFKit puts a match right under the top inset, where the Find bar floats. Moves it to just below the bar.
    private func clearFindBar(of match: PDFSelection) {
        guard findBarBottom > 0, let page = match.pages.first else { return }
        func shortfall() -> CGFloat {
            findBarBottom + Space.s8 - distanceFromTop(of: match.bounds(for: page), on: page)
        }
        // A match at the top of the first page can only get there with more room above the page.
        let distance = shortfall() + (firstPageDistanceFromTop ?? -.infinity)
        findRoom = shortfall() > 0.5 ? max(0, distance - restDistance(inset: topContentInset)) : 0
        let left = shortfall()
        if left > 0.5 { scrollPages(down: left) }
    }

    /// Whether some of page number `index` (from 0) is in view.
    func isShowing(page index: Int) -> Bool {
        guard let document else { return false }
        return pagesInView.contains { document.index(for: $0) == index }
    }

    /// Where the pages are, for `returnFromFind`.
    var findStart: FindStart? {
        topPlace.map { FindStart(page: $0.page, point: $0.point, x: documentScrollView?.contentView.bounds.minX) }
    }

    struct FindStart {
        let page: PDFPage, point: CGPoint, x: CGFloat?
    }

    /// Goes back to where a search began, once its word is nowhere.
    func returnFromFind(to start: FindStart) {
        guard start.page.document === document else { return }
        findRoom = 0
        // Without continuous scrolling only the page or spread shown can scroll.
        go(to: start.page)
        scroll(to: start.point, on: start.page, x: start.x)
    }

    override func layout() {
        super.layout()
        keepPlaceAfterResize()
        if isInTab, bounds.width > 0 { onFirstLayoutInWindow?() }
        zoomPreviews.watchPages()
        layoutTitleFade()
        readerMarkup?.layoutMarks()
        readerCitationLinks?.layoutUnderlines()
        if !findMatchesByPage.isEmpty { layoutFindMarks() }
    }

    func updatePageOverlays() {
        tracksOverlayScroll = !findMatchesByPage.isEmpty || readerMarkup?.hasMarks == true || readerCitationLinks?.hasLinks == true
        if tracksOverlayScroll { observePages() }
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

        let pages = pagesInView
        visibleFindRects = visibleFindRects.filter { pages.contains($0.key) }
        var passive: [CGRect] = []
        var current: [CGRect] = []
        for page in pages {
            let rects = visibleFindRects[page] ?? findRects(on: page)
            visibleFindRects[page] = rects
            let place = transform(from: page)
            for (match, rect) in rects {
                let viewport = rect.applying(place)
                if match === currentFindMatch { current.append(currentFindMark.convert(viewport, from: self)) }
                else { passive.append(findMarks.convert(viewport, from: self)) }
            }
        }
        let blend: PDFFindMarkOverlay.Blend = usesDarkPages ? .markOnDarkPage : .multiply
        findMarks.show(passive, blend: blend)
        currentFindMark.show(current, blend: blend)
    }

    /// The pages in view by where they are now. Right after a jump PDFKit's `visiblePages` still lists the pages it left,
    /// and with nothing moving afterwards the match kept no mark. It also leaves out pages that show only under the
    /// floating controls.
    var pagesInView: [PDFPage] {
        guard let document, let middle = page(for: CGPoint(x: bounds.midX, y: bounds.midY), nearest: true),
              let index = document.number(of: middle) else { return visiblePages }
        func inView(_ page: PDFPage) -> Bool {
            bounds.intersects(page.bounds(for: displayBox).applying(transform(from: page)))
        }
        let sideBySide = displayMode == .twoUp || displayMode == .twoUpContinuous
        guard displayMode == .singlePageContinuous || displayMode == .twoUpContinuous else {
            // Only one page or spread is shown, and PDFKit gives the others the same place.
            guard sideBySide else { return [middle] }
            // As a book, the first page stands alone.
            let first = displaysAsBook ? (index + 1) / 2 * 2 - 1 : index / 2 * 2
            return [first, first + 1].filter { 0..<document.pageCount ~= $0 }.compactMap { document.page(at: $0) }
        }
        var pages = [middle]
        for step in [-1, 1] {
            var next = index + step
            // Zoomed in on one column, the page beside it is out of view while the next spread is not.
            var missed = 0
            while missed < (sideBySide ? 2 : 1), next >= 0, next < document.pageCount, let page = document.page(at: next) {
                if inView(page) {
                    pages.append(page)
                    missed = 0
                } else {
                    missed += 1
                }
                next += step
            }
        }
        return pages
    }

    /// From the page's points to this view's. PDFKit works this out again for every rectangle it converts, which adds up
    /// over a page of marks at every step of a scroll.
    func transform(from page: PDFPage) -> CGAffineTransform {
        let origin = convert(CGPoint.zero, from: page)
        let x = convert(CGPoint(x: 1000, y: 0), from: page), y = convert(CGPoint(x: 0, y: 1000), from: page)
        return CGAffineTransform(a: (x.x - origin.x) / 1000, b: (x.y - origin.y) / 1000,
                                 c: (y.x - origin.x) / 1000, d: (y.y - origin.y) / 1000, tx: origin.x, ty: origin.y)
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

    private func cancelActiveWork() {
        isWorkCancelled = true
        stopWatchingPaper()
        zoomPreviewsStorage?.cancel()
        if let darkDocument = document as? LaerPDFDocument {
            darkDocument.pageStyle.cancelWork()
            ReaderPDFDarkRenderer.discardTiles(for: darkDocument)
        }
    }

    private func resumeActiveWork() {
        let wasCancelled = isWorkCancelled
        isWorkCancelled = false
        if let darkDocument = document as? LaerPDFDocument {
            darkDocument.pageStyle.resumeWork()
            darkDocument.pageStyle.isDark = usesDarkPages
        }
        guard wasCancelled, document != nil else { return }
        observePages()
        zoomPreviews.watchPages()
        setPaperAtSource()
        if usesDarkPages { redrawPages() }
        // Thumbnails asked for meanwhile are plain paper. The view may be joining the window in the middle of an update.
        DispatchQueue.main.async { [weak self] in self?.onPageAppearanceChange?() }
    }

    isolated deinit {
        cancelActiveWork()
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        pageObservers.forEach(NotificationCenter.default.removeObserver)
        titleFadeObservers.forEach(NotificationCenter.default.removeObserver)
    }

    func tearDown() {
        cancelActiveWork()
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        pageObservers.forEach(NotificationCenter.default.removeObserver)
        pageObservers = []
        titleFadeHeight = 0
        showFindMatches([])
        showCurrentFindMatch(nil)
        readerMarkup = nil
        readerCitationLinks = nil
        onWillDetach = nil
        onAttach = nil
        onFirstLayoutInWindow = nil
        onRotate = nil
        onReset = nil
        onWidthChange = nil
        onPageAppearanceChange = nil
        hasCustomRotation = nil
        zoomPreviewsStorage?.clear()
        document = nil
        shelf = nil
        if isShelved { removeFromSuperview() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, isInTab { onWillDetach?() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { isShelved = false }
        placeChanged()
    }

    private func placeChanged() {
        watchFingers()
        if isInTab {
            resumeActiveWork()
            watchPaper()
            if document != nil { prepareNearbyPages() }
            onAttach?()
        } else if window == nil {
            cancelActiveWork()
        }
    }

    /// Hides the view with its tab. The tiles PDFKit is drawing are finished; nothing new is started, and page maps still
    /// queued are dropped.
    func hide(on shelf: HiddenPDFShelf) {
        onWillDetach?()
        let heldKeys = holdsKeys
        isShelved = true
        zoomPreviewsStorage?.cancel()
        if let document = document as? LaerPDFDocument { ReaderPDFDarkRenderer.discardTiles(for: document) }
        shelf.addSubview(self)
        if heldKeys { window?.makeFirstResponder(nil) }
        placeChanged()
    }

    /// Brings the view back with its tab. It is laid out again even at the same size, which puts its place back.
    func show(in container: NSView) {
        isShelved = false
        container.addSubview(self)
        needsLayout = true
        placeChanged()
    }

    /// PDFKit shows the pointing hand over any picture, and a scanned page is one picture. Only a link or a
    /// control can be clicked, so a picture counts as the page or text it holds.
    override func setCursorFor(_ area: PDFAreaOfInterest) {
        super.setCursorFor(area.subtracting(.imageArea))
    }

    override func mouseDown(with event: NSEvent) {
        if readerMarkup?.handleClick(at: convert(event.locationInWindow, from: nil)) == true { return }
        let marks = readerMarkup?.marksDrags == true && !event.modifierFlags.contains(.control)
        // Only what this press selects is marked, not what was selected before it.
        if marks { clearSelection() }
        super.mouseDown(with: event)
        // PDFKit follows the drag to its end in here.
        if marks { readerMarkup?.highlightSelection() }
    }

    /// The author can turn copying off in a PDF. PDFKit then does nothing on ⌘C and leaves Copy out of its menu.
    private var refusesCopying: Bool {
        document.map { !$0.isLocked && !$0.allowsCopying } ?? false
    }

    /// Says why ⌘C did nothing.
    lazy var explainRefusedCopy: () -> Void = { [weak self] in
        guard let window = self?.window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "This PDF doesn’t allow copying")
        alert.informativeText = String(localized: "Its author turned copying off.")
        alert.beginSheetModal(for: window)
    }

    override func copy(_ sender: Any?) {
        if refusesCopying { explainRefusedCopy() } else { super.copy(sender) }
    }

    /// Edit > Undo and ⌘Z while the page has the keyboard: the last highlight or note, as the toolbar's arrow.
    @objc func undo(_ sender: Any?) { readerMarkup?.undo() }

    /// Edit > Redo and ⇧⌘Z put back what `undo` took.
    @objc func redo(_ sender: Any?) { readerMarkup?.redo() }

    /// With no mark to take back, Undo is the window's as before, and the menu shows that.
    override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(undo(_:)) { return readerMarkup?.canUndo == true }
        if selector == #selector(redo(_:)) { return readerMarkup?.canRedo == true }
        return super.responds(to: selector)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        putCopyFirst(in: menu)
        if let note = readerMarkup?.noteAction(at: convert(event.locationInWindow, from: nil)) {
            menu.addItem(.separator())
            menu.addItem(MenuAction(note).menuItem(String(localized: "Add or Edit Note")))
        }
        guard allowsRotation else { return menu }
        let page = self.page(for: convert(event.locationInWindow, from: nil), nearest: true)
        menu.addItem(.separator())
        for (title, page) in [(String(localized: "Rotate"), page), (String(localized: "Rotate All"), nil)] {
            menu.addItem(MenuAction { [weak self] in self?.onRotate?(page) }.menuItem(title))
        }
        let reset = MenuAction(isEnabled: { [weak self] in
            self?.hasCustomRotation?() == true
        }) { [weak self] in self?.onReset?() }
        menu.addItem(reset.menuItem(String(localized: "Reset Rotation")))
        return menu
    }

    /// PDFKit's menu puts Copy in the middle of some twenty items, most of them about zoom and page layout. Copy goes
    /// first and those go into a submenu.
    private func putCopyFirst(in menu: NSMenu) {
        let copying = #selector(NSText.copy(_:))
        let refused = refusesCopying
        var groups = menu.items.split(whereSeparator: \.isSeparatorItem).map { $0.filter { $0.action != copying } }
        menu.removeAllItems()
        let copy = MenuAction(isEnabled: { [weak self] in
            !refused && self?.currentSelection?.string?.isEmpty == false
        }) { [weak self] in self?.copy(nil) }
        groups.insert([copy.menuItem(refused ? String(localized: "This PDF Doesn’t Allow Copying")
                                             : String(localized: "Copy"))], at: 0)

        func group(with action: Selector) -> Int? { groups.firstIndex { $0.contains { $0.action == action } } }
        if let first = group(with: #selector(PDFView.zoomIn(_:))),
           let last = group(with: #selector(PDFView.goToNextPage(_:))) ?? group(with: #selector(PDFView.goToPreviousPage(_:))),
           first <= last {
            let view = NSMenuItem(title: String(localized: "Page View"), action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: view.title)
            Self.fill(submenu, with: Array(groups[first...last]))
            view.submenu = submenu
            groups.replaceSubrange(first...last, with: [[view]])
        }
        Self.fill(menu, with: groups)
    }

    private static func fill(_ menu: NSMenu, with groups: [[NSMenuItem]]) {
        for group in groups where !group.isEmpty {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            group.forEach { menu.addItem($0) }
        }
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

/// Holds the PDF views of hidden tabs. PDFKit forgets a page's drawn tiles when its view leaves the window, and the page
/// came back empty for a quarter to half a second. Here the views stay in the window, hidden, and keep their size however
/// the reader is dragged, so they cost nothing until their tab returns.
final class HiddenPDFShelf: NSView {
    /// Hidden tabs whose drawn pages are kept, those shown last: roughly 50 to 130 MB each in dark, in a
    /// large window. Others are drawn again when they return.
    static let limit = 4

    init() {
        super.init(frame: .zero)
        isHidden = true
        autoresizesSubviews = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Takes the view of a tab being hidden. One whose tab has closed, or whose window is going, is left alone.
    func take(_ view: LaerPDFView) {
        guard window != nil, view.window === window, view.shelf === self else { return }
        view.hide(on: self)
        for forgotten in subviews.dropLast(Self.limit) { forgotten.removeFromSuperview() }
    }
}

final class OfficePreviewDocument: LaerPDFDocument {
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
