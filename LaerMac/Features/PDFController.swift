import AppKit
import PDFKit
import SwiftUI

private struct DocumentBox: @unchecked Sendable {
    let document: PDFDocument?
    init(_ document: PDFDocument?) { self.document = document }
}

/// Open PDF panels by the file they show, so the file menu can act on the visible document.
@MainActor
enum PDFControllers {
    private final class Weak { weak var value: PDFController?; init(_ value: PDFController) { self.value = value } }
    private static var table: [URL: Weak] = [:]

    static func register(_ controller: PDFController, for url: URL) {
        table = table.filter { $0.value.value != nil }
        table[url] = Weak(controller)
    }

    static func controller(for url: URL) -> PDFController? { table[url]?.value }

    /// The document as rotated on screen, for exporting. Nil when nothing is rotated.
    static func rotatedDocument(_ url: URL) -> PDFDocument? {
        guard let controller = controller(for: url), controller.hasRotation else { return nil }
        return controller.view.document
    }
}

enum ReaderZoom { case larger, smaller, fit }

/// Holds the PDF view, so the page and its thumbnails share one document.
@MainActor
final class PDFController: ObservableObject {
    let view: LaerPDFView
    let markup: ReaderPDFMarkup
    let citationLinks: ReaderCitationLinks
    @Published private(set) var hasSelection = false
    private var selectionObserver: NSObjectProtocol?
    @Published private(set) var pageCount = 0
    @Published private(set) var pageIndex = 0
    @Published private(set) var loadFailed = false
    /// Bumps when pages change so the thumbnails redraw.
    @Published private(set) var revision = 0
    /// What Find watches. While an Office preview is still gaining pages it holds still, so each new page
    /// does not restart the search. It catches up with `revision` once the conversion is finished.
    @Published private(set) var findRevision = 0
    @Published private(set) var allowsRotation = true {
        didSet { view.allowsRotation = allowsRotation }
    }
    private var observer: NSObjectProtocol?
    /// Quarter turns the person added, by page index, on top of the file's own rotation.
    private var added: [Int: Int] = [:]
    private let fileId: String
    private var hasCover = false
    private var showsDownloadPreview = false

    private static let rotationsKey = "viewerPageRotations"

    var hasRotation: Bool { added.values.contains { $0 % 360 != 0 } }

    init(fileId: String) {
        self.fileId = fileId
        let pdfView = LaerPDFView()
        view = pdfView
        markup = ReaderPDFMarkup(view: pdfView)
        citationLinks = ReaderCitationLinks(view: pdfView)
        pdfView.readerCitationLinks = citationLinks
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        // A soft shadow and a 12pt gap separate the pages from the reading surface.
        view.pageShadowsEnabled = true
        view.pageBreakMargins = NSEdgeInsets(top: ReaderFocusChrome.pageBreakMargin, left: 0, bottom: ReaderFocusChrome.pageBreakMargin, right: 0)
        view.minScaleFactor = 0.25
        view.maxScaleFactor = 6
        view.backgroundColor = .clear
        observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePage() }
        }
        pdfView.onRotate = { [weak self] page, all, clockwise in
            guard let self else { return }
            self.rotate(pages: all ? nil : page.map { [$0] }, by: clockwise ? 90 : -90)
        }
        pdfView.onReset = { [weak self] in self?.resetRotation() }
        pdfView.onWidthChange = { [weak self] in self?.endHeldFit(atWidth: $0) }
        // Thumbnails draw through the same pages, so they follow the reader once redrawn.
        pdfView.onPageAppearanceChange = { [weak self] in self?.revision += 1 }
        pdfView.hasCustomRotation = { [weak self] in self?.hasRotation == true }
        selectionObserver = NotificationCenter.default.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let selected = self.view.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                if selected != self.hasSelection { self.hasSelection = selected }
            }
        }
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
    }

    /// Opening a large document can take a moment, so it happens away from the main thread.
    func load(_ url: URL) async {
        guard view.document == nil || showsDownloadPreview else { return }
        let box = await Task.detached(priority: .userInitiated) { DocumentBox(LaerPDFDocument(url: url)) }.value
        guard !Task.isCancelled else { return }
        guard let document = box.document else {
            loadFailed = true
            return
        }
        if showsDownloadPreview, let preview = view.document?.page(at: 0), let first = document.page(at: 0) {
            let scale = view.scaleFactor
            let autoScales = view.autoScales
            keepingPlace(from: preview, to: first, in: document) {
                install(document)
                if !autoScales {
                    view.autoScales = false
                    view.scaleFactor = scale
                }
            }
            showsDownloadPreview = false
            allowsRotation = true
            revision += 1
        } else {
            install(document)
        }
        if pageCount > 0 { Perf.mark("PDF document loaded") }
    }

    func showDownloadPreview(_ data: Data) {
        guard view.document == nil, let document = LaerPDFDocument(data: data), !document.isLocked,
              document.pageCount == 1, document.page(at: 0) != nil else { return }
        showsDownloadPreview = true
        allowsRotation = false
        install(document)
        Perf.mark("PDF first page usable")
    }

    func showPages(from office: some OfficePreviewSource) {
        let installed = view.document as? OfficePreviewDocument
        guard view.document == nil || installed != nil else { return }
        let document = installed ?? OfficePreviewDocument()
        if allowsRotation != office.isFinished { allowsRotation = office.isFinished }

        if installed == nil, office.capturedPages.isEmpty,
           let bytes = office.coverPDF, let page = document.page(from: bytes) {
            document.insert(page, at: 0)
            hasCover = true
        }

        let replacedCover: Bool
        if hasCover, let bytes = office.capturedPages.first, let page = document.page(from: bytes) {
            replaceCover(with: page, in: document)
            hasCover = false
            replacedCover = true
        } else {
            replacedCover = false
        }

        for bytes in office.capturedPages.dropFirst(document.pageCount) {
            guard let page = document.page(from: bytes) else { break }
            if installed != nil { applyRotation(to: page, at: document.pageCount) }
            document.insert(page, at: document.pageCount)
        }

        guard document.pageCount > 0 else { return }
        if installed == nil {
            install(document)
            Perf.mark("office first PDF page usable")
        } else if pageCount != document.pageCount || replacedCover {
            if pageCount != document.pageCount { view.layoutDocumentView() }
            pageCount = document.pageCount
            revision += 1
            if replacedCover { findRevision = revision }
        }
        if office.isFinished, findRevision != revision { findRevision = revision }
    }

    private func replaceCover(with page: PDFPage, in document: PDFDocument) {
        guard let cover = document.page(at: 0) else { return }
        keepingPlace(from: cover, to: page, in: document) {
            document.removePage(at: 0)
            applyRotation(to: page, at: 0)
            document.insert(page, at: 0)
            view.layoutDocumentView()
        }
    }

    /// A stand-in first page gives way to the real one where the reader was, with their selection.
    private func keepingPlace(from old: PDFPage, to new: PDFPage, in document: PDFDocument, _ swap: () -> Void) {
        let viewport = view.currentDestination?.point
        let selected = selection(on: old)
        swap()
        if let viewport { view.go(to: PDFDestination(page: new, at: viewport)) }
        restoreSelection(selected, on: new, in: document)
    }

    private func selection(on page: PDFPage) -> (text: String, ranges: [NSRange])? {
        guard let selection = view.currentSelection, let text = selection.string else { return nil }
        let ranges = (0..<selection.numberOfTextRanges(on: page)).map { selection.range(at: $0, on: page) }
        return (text, ranges)
    }

    private func restoreSelection(_ selected: (text: String, ranges: [NSRange])?, on page: PDFPage, in document: PDFDocument) {
        guard let selected, !selected.ranges.isEmpty else { return }
        let restored = PDFSelection(document: document)
        let pieces = selected.ranges.compactMap { range -> PDFSelection? in
            guard range.location != NSNotFound, NSMaxRange(range) <= page.numberOfCharacters else { return nil }
            return page.selection(for: range)
        }
        restored.add(pieces)
        if restored.string == selected.text {
            view.setCurrentSelection(restored, animate: false)
        }
    }

    private func install(_ document: PDFDocument) {
        view.updatePageAppearance()
        added = Self.savedRotations(for: fileId)
        for index in added.keys where index < document.pageCount {
            if let page = document.page(at: index) { applyRotation(to: page, at: index) }
        }
        view.show(document)
        view.applyContentInsets()
        pageCount = document.pageCount
        // Fit to the panel again now that the page size is known.
        refit()
    }

    private func applyRotation(to page: PDFPage, at index: Int) {
        if let turn = added[index] { page.rotation = Self.normalized(page.rotation + turn) }
    }

    /// Nil pages means every page. The page in view stays in view.
    func rotate(pages: [PDFPage]?, by degrees: Int) {
        guard allowsRotation, let document = view.document else { return }
        let targets = pages ?? (0..<document.pageCount).compactMap { document.page(at: $0) }
        let anchor = view.currentPage
        for page in targets {
            let index = document.index(for: page)
            page.rotation = Self.normalized(page.rotation + degrees)
            added[index] = Self.normalized((added[index] ?? 0) + degrees)
        }
        changed(anchor: anchor)
    }

    /// The Rotate button in the pages panel: the page in view, or every page with Command held.
    func rotateFromButton() {
        let all = NSEvent.modifierFlags.contains(.command)
        rotate(pages: all ? nil : view.currentPage.map { [$0] }, by: 90)
    }

    var pageCountLabel: LocalizedStringKey { pageCount == 1 ? "1 page" : "\(pageCount) pages" }

    func copySlide(to pasteboard: NSPasteboard) -> Bool {
        guard let page = view.currentPage else { return false }
        let image = ReaderPDFPageStyle.originalColors {
            page.thumbnail(of: CGSize(width: 1600, height: 1600), for: view.displayBox)
        }
        pasteboard.clearContents()
        return pasteboard.writeObjects([image])
    }

    func resetRotation() {
        guard allowsRotation, let document = view.document, hasRotation else { return }
        let anchor = view.currentPage
        for (index, turn) in added {
            if let page = document.page(at: index) { page.rotation = Self.normalized(page.rotation - turn) }
        }
        added = [:]
        changed(anchor: anchor)
    }

    private func changed(anchor: PDFPage?) {
        Self.save(added, for: fileId)
        view.layoutDocumentView()
        refit()
        if let anchor { view.go(to: anchor) }
        revision += 1
    }

    func refitKeeping(pageAt index: Int) {
        if view.autoScales { refit() }
        go(toPage: index)
    }

    /// The size and width of a fitted page the reader grew around.
    private var heldFit: (scale: CGFloat, width: CGFloat)?

    /// Expanding or restoring the reader makes the viewer bigger or smaller, not the page. While
    /// `autoScales` is on, PDFKit refits to every width change, so the current size is pinned first.
    /// The page fits again once the reader is back at the width it had, or narrower, unless it was zoomed since.
    func holdScaleForResize() {
        guard view.document != nil, view.autoScales else { return }
        let scale = view.scaleFactor
        view.autoScales = false
        view.scaleFactor = scale
        heldFit = (scale, view.frame.width)
    }

    private func endHeldFit(atWidth width: CGFloat) {
        guard let held = heldFit, width <= held.width + 0.5 else { return }
        heldFit = nil
        if abs(view.scaleFactor - held.scale) < 0.001 { refit() }
    }

    func zoom(_ zoom: ReaderZoom) {
        guard view.document != nil else { return }
        heldFit = nil
        switch zoom {
        case .larger: view.zoomIn(nil)
        case .smaller: view.zoomOut(nil)
        case .fit: refit()
        }
    }

    private func refit() {
        heldFit = nil
        view.autoScales = false
        view.autoScales = true
    }

    private static func normalized(_ degrees: Int) -> Int { ((degrees % 360) + 360) % 360 }

    private static func savedRotations(for id: String) -> [Int: Int] {
        let all = UserDefaults.standard.dictionary(forKey: rotationsKey) as? [String: [String: Int]] ?? [:]
        return Dictionary((all[id] ?? [:]).compactMap { key, value in Int(key).map { ($0, value) } }) { first, _ in first }
    }

    private static func save(_ rotations: [Int: Int], for id: String) {
        var all = UserDefaults.standard.dictionary(forKey: rotationsKey) as? [String: [String: Int]] ?? [:]
        let kept = rotations.filter { $0.value != 0 }
        all[id] = kept.isEmpty ? nil : Dictionary(uniqueKeysWithValues: kept.map { (String($0.key), $0.value) })
        UserDefaults.standard.set(all, forKey: rotationsKey)
    }

    func go(toPage index: Int?) {
        guard let index, let page = view.document?.page(at: index) else { return }
        view.go(to: page)
    }

    func showSearchMatch(_ text: String?, onPage index: Int) {
        go(toPage: index)
        view.highlightedSelections = nil
        guard let text, !text.isEmpty, let page = view.document?.page(at: index), let contents = page.string else { return }
        let range = (contents as NSString).range(of: text)
        guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= page.numberOfCharacters,
              let selection = page.selection(for: range) else { return }
        selection.color = .systemYellow
        view.highlightedSelections = [selection]
        view.go(to: selection)
    }

    private func updatePage() {
        guard let page = view.currentPage, let document = view.document else { return }
        let index = document.index(for: page)
        if index != pageIndex { pageIndex = index }
    }

    private var outlineCache: (document: ObjectIdentifier, revision: Int, pageCount: Int, entries: [ReaderOutlineEntry])?
    /// How many times the outline has been read from the document.
    private(set) var outlineBuildCount = 0

    /// The outline for the open document, read again only when the document or its pages change.
    var outlineEntries: [ReaderOutlineEntry] {
        guard let document = view.document else { return [] }
        let key = ObjectIdentifier(document)
        if let cache = outlineCache, cache.document == key, cache.revision == revision, cache.pageCount == document.pageCount {
            return cache.entries
        }
        outlineBuildCount += 1
        let entries = ReaderOutlineEntry.entries(in: document)
        outlineCache = (key, revision, document.pageCount, entries)
        return entries
    }
}
