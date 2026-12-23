import AppKit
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
    }

    @MainActor private final class Preview {
        weak var host: CALayer?
        var image: CGImage?

        func attach(to layer: CALayer?) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            if let host, host !== layer, let image, host.contents as AnyObject? === image { host.contents = nil }
            host = layer
            if let layer, layer.contents == nil { layer.contents = image }
        }
    }

    // Serialize page rasterization. Queued work holds neither a page nor a preview alive.
    private static let queue = DispatchQueue(label: "Laer.ZoomPreviews", qos: .userInitiated)
    private weak var view: LaerPDFView?
    private var previews: [Key: Preview] = [:]
    private var observation: NSKeyValueObservation?
    private weak var root: CALayer?
    /// The index of the page that came into view last.
    private var newestPage = 0

    init(view: LaerPDFView) { self.view = view }

    // PDFKit can add a page after the scale and layout notifications. Wait for the
    // page view to finish joining the hierarchy before asking PDFKit which page it is.
    func watchPages() {
        let root = view?.documentView?.layer
        guard self.root !== root else { return }
        self.root = root
        observation = root?.observe(\.sublayers, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in self?.update() }
        }
    }

    /// PDFKit drops its provisional paper image once the visible tiles have drawn. Keep a
    /// separate image on the common parent of tiles and effects so zooming out exposes ink.
    /// If PDFKit changes that hierarchy or supplies its own contents, leave it alone.
    func update() {
        guard let view else { return }
        if let scale = view.window?.backingScaleFactor {
            (view.document as? LaerPDFDocument)?.pageStyle.pixelsPerPoint = scale
            // Every open file has a reader, and this one may be behind the one being read.
            if view.usesDarkPages, ReaderPDFDarkRenderer.isShowing(view.visiblePages) {
                ReaderPDFDarkRenderer.setZoom(pixelsPerPoint: view.scaleFactor * scale, box: view.displayBox)
            }
        }
        var next: [Key: Preview] = [:]
        // Include PDFKit's adjacent page views, up to 24 MiB of backing images per reader.
        for pageView in view.documentView?.subviews ?? [] {
            if next.count == 6 { break }
            guard let layer = pageView.layer, LaerPDFView.isPageLayer(layer) else { continue }
            let center = CGPoint(x: pageView.bounds.midX, y: pageView.bounds.midY)
            guard let page = view.page(for: view.convert(center, from: pageView), nearest: false) as? LaerPDFPage else { continue }
            let key = Key(page: page.tileToken, rotation: page.rotation, box: view.displayBox, dark: view.usesDarkPages)
            let preview = previews[key] ?? Preview()
            next[key] = preview
            if preview.image != nil, preview.host?.superlayer !== layer || preview.host?.contents == nil {
                preview.attach(to: Self.host(in: layer))
            }
            guard previews[key] == nil else { continue }
            if key.dark { prepareMaps(from: page, box: key.box) }
            Self.queue.async { [weak self, weak preview, weak page] in
                guard preview != nil, let page,
                      let image = page.zoomPreview(for: key.box, dark: key.dark) else { return }
                DispatchQueue.main.async { [weak self, weak preview] in
                    guard let preview else { return }
                    preview.image = image
                    self?.update()
                }
            }
        }
        for (key, old) in previews where next[key] == nil { old.attach(to: nil) }
        previews = next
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
