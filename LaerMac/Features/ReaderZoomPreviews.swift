import AppKit
import os
import PDFKit

/// A small picture of each page behind PDFKit's tiles, so a zoom shows the page and not bare paper where tiles are
/// still to come.
@MainActor
final class ReaderZoomPreviews {
    private struct Key: Hashable {
        let page: UInt64
        let rotation: Int
        let box: PDFDisplayBox
        let dark: Bool
        let colorSpace: CGColorSpace?
    }

    private struct DarkPageKey: Hashable {
        let page: UInt64
        let rotation: Int
        let box: PDFDisplayBox
    }

    @MainActor private final class Preview {
        weak var host: CALayer?
        var image: CGImage?
        var requestedGeneration: UInt64?
        var isRasterizing: Bool { requestedGeneration != nil }
        var lastUsed: UInt64 = 0

        @discardableResult
        func attach(to layer: CALayer?) -> Bool {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            if let host, host !== layer, let image, host.contents as AnyObject? === image { host.contents = nil }
            host = layer
            if let layer, layer.contents == nil, let image {
                layer.contents = image
                return true
            }
            return false
        }
    }

    // Serialize page rasterization. Queued work holds neither a page nor a preview alive.
    static let queue = DispatchQueue(label: "Laer.ZoomPreviews", qos: .userInitiated)
    private static let cacheLimit = 6

    /// How long scrolling or zooming stays still before visible pages rasterize fallback zoom previews.
    var idleDelay: Duration = .milliseconds(250)

    /// Deterministic counters for tests verifying deferral and cache reuse.
    private(set) var rasterizationCount = 0
    private(set) var attachmentCount = 0

    private weak var view: LaerPDFView?
    private var previews: [Key: Preview] = [:]
    private var seenDarkPages: Set<DarkPageKey> = []
    private var useCounter: UInt64 = 0
    private var observation: NSKeyValueObservation?
    private weak var root: CALayer?
    private let watchScheduled = OSAllocatedUnfairLock(initialState: false)
    var beforeRaster: (@Sendable () -> Void)?
    private(set) var idleTask: Task<Void, Never>?
    private var needsIdleWork = false
    private let generation = OSAllocatedUnfairLock(initialState: UInt64(0))
    private var lastViewport: (origin: CGPoint, scale: CGFloat, dark: Bool, box: PDFDisplayBox)?
    /// The index of the page that came into view last.
    private var newestPage = 0

    init(view: LaerPDFView) { self.view = view }

    isolated deinit {
        idleTask?.cancel()
        generation.withLock { $0 &+= 1 }
    }

    /// Stops pending preview work when the view leaves its window, closes or shows another document.
    func cancel() {
        // Page maps stopped here are asked for again when the reader comes back.
        seenDarkPages.removeAll()
        idleTask?.cancel()
        idleTask = nil
        needsIdleWork = true
        generation.withLock { $0 &+= 1 }
    }

    /// Drops every picture when pages turn. One being drawn right then can come out the new way up, and must not be
    /// kept as the picture of the page's old rotation.
    func discard() {
        for preview in previews.values { preview.attach(to: nil) }
        previews.removeAll()
        cancel()
        update()
    }

    // PDFKit can add a page after the scale and layout notifications. Wait for the
    // page view to finish joining the hierarchy before asking PDFKit which page it is.
    func watchPages() {
        guard let view, !view.isWorkCancelled else { return }
        let root = view.documentView?.layer
        guard self.root !== root else { return }
        self.root = root
        observation = root?.observe(\.sublayers, options: [.initial, .new]) { [weak self] _, _ in
            guard let self else { return }
            let shouldSchedule = self.watchScheduled.withLock { scheduled -> Bool in
                guard !scheduled else { return false }
                scheduled = true
                return true
            }
            guard shouldSchedule else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.watchScheduled.withLock { $0 = false }
                self.update(fromSublayers: true)
            }
        }
    }

    /// PDFKit drops its provisional paper image once the visible tiles have drawn. Keep a
    /// separate image on the common parent of tiles and effects so zooming out exposes ink.
    /// If PDFKit changes that hierarchy or supplies its own contents, leave it alone.
    ///
    /// Preview rasterization and layer attachment are deferred until scrolling and zooming settle
    /// so fast scrolling never burns main-thread commit time on transient pages; dark-mode
    /// `prepareMaps` lookahead still runs immediately so upcoming dark pages render sharp.
    func update(fromSublayers: Bool = false) {
        guard let view, !view.isWorkCancelled, !view.isShelved else { return }
        if let scale = view.window?.backingScaleFactor, let style = (view.document as? LaerPDFDocument)?.pageStyle {
            style.pixelsPerPoint = scale
            if view.usesDarkPages, ReaderPDFDarkRenderer.isShowing(view.visiblePages, in: style.tiles) {
                ReaderPDFDarkRenderer.setZoom(pixelsPerPoint: view.scaleFactor * scale, box: view.displayBox, in: style.tiles)
            }
        }

        let origin = view.documentScrollView?.contentView.bounds.origin ?? .zero
        let scale = view.scaleFactor
        let dark = view.usesDarkPages
        let box = view.displayBox
        let appearanceOrBoxChanged = lastViewport.map { $0.dark != dark || $0.box != box } ?? false
        let scaleChanged = lastViewport.map { $0.scale != scale } ?? false
        let moved = lastViewport.map {
            $0.origin != origin || $0.scale != scale || $0.dark != dark || $0.box != box
        } ?? true
        lastViewport = (origin, scale, dark, box)

        if appearanceOrBoxChanged {
            detachMismatched(dark: dark, box: box)
        }

        // Always keep dark-mode page-map lookahead running during scroll.
        if dark {
            prepareDarkLookahead(in: view, box: box)
        } else if !seenDarkPages.isEmpty {
            seenDarkPages.removeAll()
        }

        // During a zoom or pinch, immediately re-attach any already-cached previews (zero rasterization)
        // so zooming out exposes ink without a blank flash.
        if view.isPinching || scaleChanged {
            attachCachedPreviews(in: view)
        }

        if moved {
            generation.withLock { $0 &+= 1 }
            idleTask?.cancel()
            idleTask = nil
            needsIdleWork = true
        } else if fromSublayers {
            needsIdleWork = true
        }

        guard view.window != nil, !view.isPinching, needsIdleWork else { return }
        if idleTask == nil {
            scheduleIdlePreviews()
        }
    }

    private func scheduleIdlePreviews() {
        idleTask?.cancel()
        let delay = idleDelay
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.idleTask = nil
            self?.buildVisiblePreviews()
        }
    }

    private func detachMismatched(dark: Bool, box: PDFDisplayBox) {
        for (key, preview) in previews where key.dark != dark || key.box != box {
            preview.attach(to: nil)
        }
    }

    private func prepareDarkLookahead(in view: LaerPDFView, box: PDFDisplayBox) {
        var live: Set<DarkPageKey> = []
        for pageView in view.documentView?.subviews ?? [] {
            guard let layer = pageView.layer, LaerPDFView.isPageLayer(layer) else { continue }
            guard let page = Self.page(for: pageView, in: view) else { continue }
            let key = DarkPageKey(page: page.tileToken, rotation: page.rotation, box: box)
            live.insert(key)
            if !seenDarkPages.contains(key) {
                prepareMaps(from: page, box: box)
            }
        }
        seenDarkPages = live
    }

    private func attachCachedPreviews(in view: LaerPDFView) {
        let colorSpace = Self.displayColorSpace(for: view)
        for pageView in view.documentView?.subviews ?? [] {
            guard let layer = pageView.layer, LaerPDFView.isPageLayer(layer) else { continue }
            guard let page = Self.page(for: pageView, in: view) else { continue }
            let key = Key(page: page.tileToken, rotation: page.rotation, box: view.displayBox,
                          dark: view.usesDarkPages, colorSpace: colorSpace)
            guard let preview = previews[key], preview.image != nil else { continue }
            useCounter += 1
            preview.lastUsed = useCounter
            mount(preview, on: layer)
        }
    }

    private func mount(_ preview: Preview, on layer: CALayer) {
        guard preview.host?.superlayer !== layer || preview.host?.contents == nil else { return }
        if preview.attach(to: Self.host(in: layer)) { attachmentCount += 1 }
    }

    private func buildVisiblePreviews() {
        guard let view, !view.isPinching else { return }
        needsIdleWork = false
        let visibleTokens = Set(view.visiblePages.compactMap { ($0 as? LaerPDFPage)?.tileToken })
        guard !visibleTokens.isEmpty else { return }

        let colorSpace = Self.displayColorSpace(for: view)
        let box = view.displayBox
        let dark = view.usesDarkPages
        let token = generation.withLock { $0 }

        var activeKeys: Set<Key> = []
        var mountedLayers: Set<ObjectIdentifier> = []

        for pageView in view.documentView?.subviews ?? [] {
            guard let layer = pageView.layer, LaerPDFView.isPageLayer(layer) else { continue }
            mountedLayers.insert(ObjectIdentifier(layer))
            guard activeKeys.count < Self.cacheLimit,
                  let page = Self.page(for: pageView, in: view),
                  visibleTokens.contains(page.tileToken) else { continue }
            let key = Key(page: page.tileToken, rotation: page.rotation, box: box, dark: dark, colorSpace: colorSpace)
            activeKeys.insert(key)
            let preview = previews[key] ?? Preview()
            useCounter += 1
            preview.lastUsed = useCounter
            previews[key] = preview

            if preview.image != nil {
                mount(preview, on: layer)
                continue
            }

            // A later idle pass can still need this exact image. Let it claim the
            // pending result without starting another raster during scrolling.
            let pending = preview.isRasterizing
            preview.requestedGeneration = token
            if pending { continue }
            let generation = self.generation
            Self.queue.async { [weak self, weak preview, weak page, beforeRaster] in
                var image: CGImage?
                if generation.withLock({ $0 }) == token, preview != nil, let page, !page.isWorkCancelled {
                    beforeRaster?()
                    image = page.zoomPreview(for: key.box, dark: key.dark, colorSpace: colorSpace)
                }
                DispatchQueue.main.async { [weak self, weak preview] in
                    guard let self, let preview else { return }
                    let requested = preview.requestedGeneration
                    preview.requestedGeneration = nil
                    guard let image else {
                        // Only retry a skipped or stopped job if a newer idle pass asked for it.
                        if requested != token, requested == self.generation.withLock({ $0 }) {
                            self.buildVisiblePreviews()
                        }
                        return
                    }
                    self.rasterizationCount += 1
                    preview.image = image
                    guard self.generation.withLock({ $0 }) == requested else { return }
                    self.attach(preview, for: key)
                }
            }
        }

        // Detach previews whose host layer is no longer mounted or whose appearance/box changed.
        for (key, preview) in previews {
            let superID = preview.host?.superlayer.map(ObjectIdentifier.init)
            if key.dark != dark || key.box != box || (superID != nil && !mountedLayers.contains(superID!)) {
                preview.attach(to: nil)
            }
        }

        // Keep a small LRU cache across zooms so zooming in and back out reuses previews.
        if previews.count > Self.cacheLimit {
            let candidates = previews
                .filter { !activeKeys.contains($0.key) && !$0.value.isRasterizing }
                .sorted { $0.value.lastUsed < $1.value.lastUsed }
            for (key, old) in candidates.prefix(max(0, previews.count - Self.cacheLimit)) {
                old.attach(to: nil)
                previews.removeValue(forKey: key)
            }
        }
    }

    private func attach(_ preview: Preview, for key: Key) {
        guard let view, key.dark == view.usesDarkPages, key.box == view.displayBox else { return }
        for pageView in view.documentView?.subviews ?? [] {
            guard let layer = pageView.layer, LaerPDFView.isPageLayer(layer) else { continue }
            guard let page = Self.page(for: pageView, in: view),
                  page.tileToken == key.page, page.rotation == key.rotation else { continue }
            mount(preview, on: layer)
            return
        }
    }

    private static func displayColorSpace(for view: LaerPDFView) -> CGColorSpace? {
        if let space = view.window?.colorSpace?.cgColorSpace, space.model == .rgb { return space }
        if let space = NSScreen.main?.colorSpace?.cgColorSpace, space.model == .rgb { return space }
        return CGColorSpace(name: CGColorSpace.sRGB)
    }

    private static func page(for pageView: NSView, in view: LaerPDFView) -> LaerPDFPage? {
        let visibleInPage = pageView.bounds.intersection(pageView.convert(view.bounds, from: view))
        if !visibleInPage.isNull, !visibleInPage.isEmpty {
            let point = CGPoint(x: visibleInPage.midX, y: visibleInPage.midY)
            if let page = view.page(for: view.convert(point, from: pageView), nearest: false) as? LaerPDFPage {
                return page
            }
        }
        let center = CGPoint(x: pageView.bounds.midX, y: pageView.bounds.midY)
        return view.page(for: view.convert(center, from: pageView), nearest: false) as? LaerPDFPage
    }

    func clear() {
        observation = nil
        root = nil
        for preview in previews.values { preview.attach(to: nil) }
        previews.removeAll()
    }

    /// A dark page shows nothing sharp until its map is built. Builds the maps of a page that came into view and of the
    /// next few the way the reader is going, side by side, so a fast scroll does not catch up with them.
    private func prepareMaps(from page: LaerPDFPage, box: PDFDisplayBox) {
        page.prepareMap(for: box)
        guard let document = view?.document else { return }
        let index = document.index(for: page)
        guard index != NSNotFound else { return }
        let step = index < newestPage ? -1 : 1
        newestPage = index
        for ahead in 1...4 where (0..<document.pageCount).contains(index + step * ahead) {
            (document.page(at: index + step * ahead) as? LaerPDFPage)?.prepareMap(for: box)
        }
    }

    private static func host(in page: CALayer) -> CALayer? {
        page.sublayers?.first { group in
            guard group.bounds.size == page.bounds.size, group.contents == nil else { return false }
            return group.sublayers?.contains { container in
                guard let child = container.sublayers?.first else { return false }
                let name = String(describing: type(of: child))
                return name.hasPrefix("PDFPageLayerTile") || name.contains(LaerPDFView.selectionLayerName)
            } == true
        }
    }
}
