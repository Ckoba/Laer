import AppKit
import LaerCore
import PDFKit
import SwiftUI

/// Temporary link annotations make matched citations clickable in PDFKit's own document view.
@MainActor
final class ReaderCitationLinks: NSObject, @preconcurrency PDFViewDelegate {
    private static let scheme = "laer-reading"
    private weak var view: LaerPDFView?
    private let underlines = PDFFindMarkOverlay(color: NSColor(NewUITokens(scheme: .light).schoolLinkInk))
    private weak var document: PDFDocument?
    private var readings: [Resource] = []
    private var isSlideDeck = false
    private var open: ((ReaderCitation) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var processedPages: Set<PDFPage> = []
    private var annotations: [PDFAnnotation] = []
    private var destinations: [URL: ReaderCitation] = [:]

    init(view: LaerPDFView) { self.view = view }

    static func isCitation(_ annotation: PDFAnnotation) -> Bool { annotation.url?.scheme == scheme }

    var hasLinks: Bool { !annotations.isEmpty }

    isolated deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func configure(readings: [Resource], isSlideDeck: Bool, open: @escaping (ReaderCitation) -> Void) {
        guard let view, let document = view.document, !document.isLocked, document.allowsCopying, !readings.isEmpty else {
            remove()
            return
        }
        self.open = open
        if self.document !== document || self.readings != readings || self.isSlideDeck != isSlideDeck {
            self.document = nil
            clearAnnotations()
            self.document = document
            self.readings = readings
            self.isSlideDeck = isSlideDeck
        }

        if observers.isEmpty {
            view.delegate = self
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: .PDFViewVisiblePagesChanged, object: view, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.addVisibleLinks() }
                },
                // A scan gets its text some time after it is shown, and the student may stay on that page.
                center.addObserver(forName: ReaderPDFScanText.textAdded, object: nil, queue: .main) { [weak self] note in
                    nonisolated(unsafe) let page = note.object as? PDFPage
                    MainActor.assumeIsolated {
                        guard let self, let page, let document = self.document, page.document === document else { return }
                        self.addLinks(to: [page])
                    }
                },
            ]
        }
        addVisibleLinks()
    }

    func remove() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        if let view, view.delegate === self { view.delegate = view.linkPolicy }
        open = nil
        document = nil
        readings = []
        clearAnnotations()
    }

    func layoutUnderlines() {
        guard let view, hasLinks else {
            underlines.removeFromSuperview()
            return
        }
        // Links are added a page at a time, so each page is placed once.
        var placed: (page: PDFPage, transform: CGAffineTransform, isShown: Bool)?
        let rects = annotations.compactMap { annotation -> CGRect? in
            guard let page = annotation.page else { return nil }
            if placed?.page !== page {
                let transform = view.transform(from: page)
                placed = (page, transform, view.bounds.intersects(page.bounds(for: view.displayBox).applying(transform)))
            }
            guard let placed, placed.isShown else { return nil }
            let bounds = annotation.bounds
            let line = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: 1.2)
            let rect = line.applying(placed.transform)
            return view.bounds.intersects(rect) ? rect : nil
        }
        if underlines.superview == nil { view.addSubview(underlines, positioned: .above, relativeTo: nil) }
        underlines.frame = view.bounds
        let blend: PDFFindMarkOverlay.Blend = view.usesDarkPages ? .tint(NSColor(NewUITokens(scheme: .dark).schoolLinkInk)) : .multiply
        underlines.show(rects.map { underlines.convert($0, from: view) }, blend: blend)
    }

    private func clearAnnotations() {
        var changed: Set<PDFPage> = []
        for annotation in annotations {
            if let page = annotation.page {
                page.removeAnnotation(annotation)
                changed.insert(page)
            }
        }
        annotations.removeAll()
        destinations.removeAll()
        processedPages.removeAll()
        for page in changed { view?.annotationsChanged(on: page) }
        if !changed.isEmpty { view?.updatePageOverlays() }
    }

    private func addVisibleLinks() {
        guard let view, let document, document === view.document else { return }
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let pages = view.visiblePages + [view.currentPage, view.page(for: center, nearest: true), document.page(at: 0)]
            .compactMap { $0 }
        addLinks(to: pages)
    }

    private func addLinks(to pages: [PDFPage]) {
        guard let view, let document, document === view.document else { return }
        var added = false
        for page in pages where !processedPages.contains(page) {
            let bounds = page.bounds(for: view.displayBox)
            let canHaveLinks = isSlideDeck || bounds.width > bounds.height
            // A scan gets its text some time after it is shown, so a page without text is asked again. PDFKit keeps the
            // count, so that costs next to nothing as the reader scrolls.
            if canHaveLinks, page.numberOfCharacters == 0 { continue }
            processedPages.insert(page)
            guard canHaveLinks, let text = page.string else { continue }
            let originalLinks = page.annotations.filter { $0.type == "Link" }.map(\.bounds)
            var changed = false
            for reference in ReaderCitation.links(in: text, among: readings) {
                guard let selection = page.selection(for: reference.range),
                      let selected = selection.string,
                      Self.words(in: selected) == Self.words(in: reference.label),
                      let url = URL(string: "\(Self.scheme)://\(UUID().uuidString)") else { continue }
                let rects = selection.selectionsByLine().map { $0.bounds(for: page) }
                guard !rects.isEmpty, rects.allSatisfy({ rect in
                    !rect.isEmpty && !originalLinks.contains(where: { $0.intersects(rect) })
                }) else { continue }
                destinations[url] = reference
                for rect in rects {
                    let annotation = PDFAnnotation(bounds: rect, forType: .link, withProperties: nil)
                    annotation.url = url
                    annotation.contents = reference.label
                    let border = PDFBorder()
                    border.lineWidth = 0
                    annotation.border = border
                    annotation.shouldPrint = false
                    page.addAnnotation(annotation)
                    annotations.append(annotation)
                }
                changed = true
            }
            if changed {
                view.annotationsChanged(on: page)
                added = true
            }
        }
        if added { view.updatePageOverlays() }
    }

    private static func words(in text: String) -> [Substring] {
        text.split(whereSeparator: \.isWhitespace)
    }

    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        if url.scheme == Self.scheme {
            if let citation = destinations[url] { open?(citation) }
        } else {
            ReaderPDFLinkPolicy.open(url)
        }
    }
}
