import AppKit
import PDFKit
import SwiftUI

private struct DocumentBox: @unchecked Sendable {
    let document: PDFDocument?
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

    static func unregister(_ controller: PDFController) {
        table = table.filter { $0.value.value != nil && $0.value.value !== controller }
    }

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
    @Published private(set) var pageCount = 0
    @Published private(set) var pageIndex = 0
    @Published private(set) var loadFailed = false
    /// The document still waits for its password.
    @Published private(set) var isLocked = false
    private var unlockObserver: NSObjectProtocol?
    struct AppliedPageRequest: Equatable {
        var startPage: Int?
        var pageRequest: UUID?
        var searchMatch: String?
    }

    private struct SavedViewport {
        var autoScales: Bool
        var scaleFactor: CGFloat
        var pageIndex: Int
        /// The spot on that page just below the floating controls.
        var point: CGPoint
        var clipX: CGFloat?
        var width: CGFloat
    }

    @Published var hasLoadedPDF = false
    var hasLeftFirstPage = false
    var appliedPageRequest: AppliedPageRequest?
    private var savedViewport: SavedViewport?

    /// Bumps when pages change so the thumbnails redraw.
    @Published private(set) var revision = 0
    /// What Find watches. While an Office preview is still gaining pages it holds still, so each new page
    /// does not restart the search. It catches up with `revision` once the conversion is finished.
    @Published private(set) var findRevision = 0
    @Published private(set) var allowsRotation = true {
        didSet { view.allowsRotation = allowsRotation }
    }
    private var observers: [NSObjectProtocol] = []
    /// Quarter turns the person added, by page index, on top of the file's own rotation.
    private var added: [Int: Int] = [:]
    private let fileId: String
    private var hasCover = false
    private var showsDownloadPreview = false
    /// An Office preview still missing pages. If the conversion ends while the tab is hidden, the finished file replaces it.
    private var showsPartialOffice = false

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
        // A 12pt gap separates the pages; `LaerPDFView.updateSurround` sets what shows in it.
        view.pageBreakMargins = NSEdgeInsets(top: ReaderFocusChrome.pageBreakMargin, left: 0, bottom: ReaderFocusChrome.pageBreakMargin, right: 0)
        view.minScaleFactor = 0.25
        view.maxScaleFactor = 6
        pdfView.updateSurround()
        pdfView.onRotate = { [weak self] page in self?.rotate(pages: page.map { [$0] }, by: 90) }
        pdfView.onReset = { [weak self] in self?.resetRotation() }
        pdfView.onWidthChange = { [weak self] in self?.endHeldFit(atWidth: $0) }
        // Thumbnails draw through the same pages, so they follow the reader once redrawn.
        pdfView.onPageAppearanceChange = { [weak self] in self?.revision += 1 }
        pdfView.hasCustomRotation = { [weak self] in self?.hasRotation == true }
        observers = [
            NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePage() }
            },
            NotificationCenter.default.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let selected = self.view.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    if selected != self.hasSelection { self.hasSelection = selected }
                }
            },
        ]
    }

    isolated deinit { stopObserving() }

    private func stopObserving() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        stopWatchingForUnlock()
    }

    private func stopWatchingForUnlock() {
        unlockObserver.map(NotificationCenter.default.removeObserver)
        unlockObserver = nil
    }

    /// Called as the panel goes and as the view leaves the window, in either order. The first one counts until the place is
    /// restored: `releaseHiddenFit` may have changed it since.
    func saveViewport() {
        guard savedViewport == nil, view.isInTab, let document = view.document, view.bounds.width > 0,
              let place = view.topPlace, let index = document.number(of: place.page) else { return }
        savedViewport = SavedViewport(
            autoScales: view.autoScales,
            scaleFactor: view.scaleFactor,
            pageIndex: index,
            point: place.point,
            clipX: view.documentScrollView?.contentView.bounds.minX,
            width: view.bounds.width
        )
    }

    func clearSavedViewport() { savedViewport = nil }

    func restoreViewportIfNeeded() {
        guard let saved = savedViewport, view.isInTab, view.bounds.width > 0, let document = view.document else { return }
        savedViewport = nil
        let widthChanged = abs(view.bounds.width - saved.width) >= 0.5
        var fits = saved.autoScales
        // Still held, but in a window that has become too small for the page.
        if let held = heldFit, view.bounds.width <= held.width + 0.5 {
            heldFit = nil
            fits = fits || abs(saved.scaleFactor - held.scale) < 0.001
        }
        if fits {
            if widthChanged || !view.autoScales {
                refit()
                view.layoutDocumentView()
            }
        } else {
            if view.autoScales { view.autoScales = false }
            if abs(view.scaleFactor - saved.scaleFactor) > 0.0005 { view.scaleFactor = saved.scaleFactor }
        }
        if let page = document.page(at: min(saved.pageIndex, document.pageCount - 1)) {
            view.scroll(to: saved.point, on: page, x: fits ? nil : saved.clipX)
        }
    }

    /// Ends the reader for good when its tab closes. Leaving the window only pauses its work.
    func tearDown() {
        savedViewport = nil
        markup.detach()
        citationLinks.remove()
        stopObserving()
        view.tearDown()
        PDFControllers.unregister(self)
    }

    /// Opening a large document can take a moment, so it happens away from the main thread.
    func load(_ url: URL) async {
        guard view.document == nil || showsDownloadPreview || showsPartialOffice else { return }
        let box = await Task.detached(priority: .userInitiated) { DocumentBox(document: LaerPDFDocument(url: url)) }.value
        guard !Task.isCancelled else { return }
        guard let document = box.document else {
            loadFailed = true
            return
        }
        let index = view.currentPage.flatMap { view.document?.number(of: $0) } ?? 0
        // A conversion may have ended while the file opened, so what stood there then does not say.
        let replacesPreview = view.document != nil
        if replacesPreview, view.document?.page(at: index) != nil, let page = document.page(at: index) {
            let scale = view.scaleFactor
            let autoScales = view.autoScales
            keepingPlace(to: page, in: document) {
                install(document)
                if !autoScales {
                    view.autoScales = false
                    view.scaleFactor = scale
                }
            }
        } else {
            install(document)
        }
        if replacesPreview {
            showsDownloadPreview = false
            showsPartialOffice = false
            hasCover = false
            allowsRotation = true
            revision += 1
            // Find still holds the stand-in document.
            findRevision = revision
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
        showsPartialOffice = !office.isFinished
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
        guard document.page(at: 0) != nil else { return }
        keepingPlace(to: page, in: document) {
            document.removePage(at: 0)
            applyRotation(to: page, at: 0)
            document.insert(page, at: 0)
            view.layoutDocumentView()
        }
    }

    /// A stand-in page or document gives way to the real one where the reader was, with their selection.
    private func keepingPlace(to new: PDFPage, in document: PDFDocument, _ swap: () -> Void) {
        let viewport = view.currentDestination?.point
        let selected = selectedText()
        swap()
        if let viewport { view.go(to: PDFDestination(page: new, at: viewport)) }
        restoreSelection(selected, in: document)
    }

    private struct SelectedText {
        var pageIndex: Int
        var range: NSRange
        var text: String?
    }

    /// The selection by page number, so it can be made again on the pages that replace these.
    private func selectedText() -> [SelectedText] {
        guard let selection = view.currentSelection, let document = view.document else { return [] }
        return selection.pages.flatMap { page in
            (0..<selection.numberOfTextRanges(on: page)).map {
                let range = selection.range(at: $0, on: page)
                return SelectedText(pageIndex: document.index(for: page), range: range, text: page.selection(for: range)?.string)
            }
        }
    }

    private func restoreSelection(_ selected: [SelectedText], in document: PDFDocument) {
        let pieces = selected.compactMap { piece -> PDFSelection? in
            guard piece.pageIndex < document.pageCount, let page = document.page(at: piece.pageIndex),
                  piece.range.location != NSNotFound, NSMaxRange(piece.range) <= page.numberOfCharacters,
                  let selection = page.selection(for: piece.range), selection.string == piece.text else { return nil }
            return selection
        }
        guard !pieces.isEmpty, pieces.count == selected.count else { return }
        let restored = PDFSelection(document: document)
        restored.add(pieces)
        view.setCurrentSelection(restored, animate: false)
    }

    private func install(_ document: PDFDocument) {
        view.updatePageAppearance()
        added = Self.savedRotations(for: fileId)
        watchForUnlock(document)
        if !isLocked { applyRotations(in: document) }
        view.show(document)
        view.applyContentInsets()
        pageCount = document.pageCount
        // Fit to the panel again now that the page size is known.
        refit()
    }

    private func applyRotations(in document: PDFDocument) {
        for index in added.keys where index < document.pageCount {
            if let page = document.page(at: index) { applyRotation(to: page, at: index) }
        }
    }

    /// PDFKit asks for the password on the page itself.
    private func watchForUnlock(_ document: PDFDocument) {
        stopWatchingForUnlock()
        isLocked = document.isLocked
        guard isLocked else { return }
        unlockObserver = NotificationCenter.default.addObserver(forName: .PDFDocumentDidUnlock, object: document, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.unlocked() }
        }
    }

    private func unlocked() {
        guard isLocked, let document = view.document, !document.isLocked else { return }
        applyRotations(in: document)
        pageCount = document.pageCount
        view.layoutDocumentView()
        refit()
        revision += 1
        findRevision = revision
        isLocked = false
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
            guard let index = document.number(of: page) else { continue }
            page.rotation = Self.normalized(page.rotation + degrees)
            added[index] = Self.normalized((added[index] ?? 0) + degrees)
        }
        changed(anchor: anchor)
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
        view.zoomPreviews.discard()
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
        guard view.document != nil, savedViewport?.autoScales ?? view.autoScales else { return }
        let scale = savedViewport?.scaleFactor ?? view.scaleFactor
        view.autoScales = false
        view.scaleFactor = scale
        heldFit = (scale, savedViewport?.width ?? view.frame.width)
        savedViewport?.autoScales = false
    }

    /// The reader is back in the split. A visible page fits again as its view narrows; a hidden one has no layout to
    /// see that, and the split may be wider by the time its tab returns.
    func releaseHiddenFit() {
        guard let saved = savedViewport, let held = heldFit else { return }
        heldFit = nil
        guard abs(saved.scaleFactor - held.scale) < 0.001 else { return }
        savedViewport?.autoScales = true
        savedViewport?.width = held.width
    }

    private func endHeldFit(atWidth width: CGFloat) {
        // A hidden tab's fit is settled when its place is restored.
        guard savedViewport == nil, let held = heldFit, width <= held.width + 0.5 else { return }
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
        var range = (contents as NSString).range(of: text)
        if range.location == NSNotFound {
            // An Office file's lines break elsewhere on its pages than in the text the search read.
            let words = text.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
            range = (contents as NSString).range(of: words.joined(separator: #"\s+"#), options: .regularExpression)
        }
        guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= page.numberOfCharacters,
              let selection = page.selection(for: range) else { return }
        selection.color = .systemYellow
        view.highlightedSelections = [selection]
        view.go(to: selection)
    }

    private func updatePage() {
        guard let page = view.currentPage, let index = view.document?.number(of: page) else { return }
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
