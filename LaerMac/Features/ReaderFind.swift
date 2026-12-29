import PDFKit

@MainActor
@Observable
final class ReaderFind {
    enum Direction { case previous, next }

    private enum SearchPhase { case idle, searching, finished }

    /// Whether the document has any text to search. A scan has none until PDFKit has recognised some.
    private enum DocumentText { case unread, reading, some, none }

    private(set) var isOpen = false
    private var phase: SearchPhase = .idle
    private(set) var query = ""
    private(set) var matches: [PDFSelection] = []
    /// Nil until the search reaches the page it starts from, and with no match.
    private(set) var currentIndex: Int?
    /// The page Find starts from: the first match on it or after it is the first one shown.
    @ObservationIgnored private var origin = 0
    /// The page Find last brought up, also while the next search has found nothing yet; nil until it has shown a match.
    var shownPage: Int? { currentPage ?? lastShownPage }
    @ObservationIgnored private var lastShownPage: Int?
    private(set) var matchingPages: Set<Int> = []
    /// Matches PDFKit has reported that are not in `matches` yet. A letter in a long PDF has over a hundred thousand,
    /// so they join in batches.
    @ObservationIgnored private(set) var arrived: [PDFSelection] = []
    @ObservationIgnored private(set) var batchTask: Task<Void, Never>?
    /// Waits between batches. Tests pass their own, to decide when the next batch comes.
    private let pause: @MainActor (Duration) async -> Void
    /// The page the last match was on. Matches come in page order, so one lookup serves all of a page's matches.
    @ObservationIgnored private var lastPage: (page: PDFPage, index: Int?)?
    /// How many times a batch asked the document for a page's number, so tests can check it is not once per match.
    @ObservationIgnored private(set) var pageLookups = 0
    /// The matches the page view draws. It trails `matches` while a search runs, because the page view sorts the whole
    /// list by page each time.
    private(set) var highlighted: [PDFSelection] = []
    /// How many times `highlighted` changed, so tests can check it trails `matches`.
    @ObservationIgnored private(set) var highlightPublications = 0
    /// The wait before the next batch, and how many batches the highlights sit out. That number doubles each time, so
    /// a long search does not send its growing list over and over.
    private static let batchInterval = Duration.milliseconds(100)
    private static let longestHighlightWait = 10
    @ObservationIgnored private var highlightWait = 1
    @ObservationIgnored private var batchesUntilHighlights = 0

    private var documentText = DocumentText.unread
    /// The document last searched, which `documentText` is about: it is read once, not for every letter typed.
    @ObservationIgnored private weak var readDocument: PDFDocument?
    @ObservationIgnored private var textTask: Task<Void, Never>?
    @ObservationIgnored private var textObserver: NSObjectProtocol?

    @ObservationIgnored private var pendingSearch: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private weak var searchingDocument: PDFDocument?
    /// Bumped whenever a search is cancelled or replaced; notifications from an earlier search carry an older value.
    @ObservationIgnored private(set) var generation = 0

    init(pause: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.pause = pause
    }

    var isSearching: Bool { phase == .searching }

    var currentMatch: PDFSelection? { currentIndex.map { matches[$0] } }

    /// The search has ended and the word is nowhere.
    var foundNothing: Bool { isOpen && phase == .finished && matches.isEmpty }

    var countText: String? {
        guard isOpen else { return nil }
        if let currentIndex { return String(localized: "\(currentIndex + 1) of \(matches.count)") }
        guard phase == .finished else { return nil }
        switch documentText {
        // "No results" would say that the word is not on the pages.
        case .none: return String(localized: "No searchable text")
        case .reading: return nil
        case .unread, .some: return String(localized: "No results")
        }
    }

    /// The document has no text, so no word can be found in it.
    var hasNoText: Bool { foundNothing && documentText == .none }

    func open(in document: PDFDocument?, from page: Int = 0) {
        guard !isOpen else { return }
        isOpen = true
        lastShownPage = nil
        // The query was already typed, so there is nothing to coalesce.
        search(query, in: document, from: page, debounce: false)
    }

    func close() {
        isOpen = false
        clearResults()
    }

    /// `page` is the page on screen. While it is still the one the last match brought up, more typing goes on from
    /// where the search began, so "ti" does not move the start for "tide".
    func search(_ query: String, in document: PDFDocument?, from page: Int = 0, debounce: Bool = true) {
        self.query = query
        lastShownPage = shownPage
        if lastShownPage != page { origin = page }
        clearResults()
        guard isOpen, !query.isEmpty, let document else { return }
        phase = .searching

        guard debounce else { return beginPDFSearch(query, in: document) }
        // Coalesce typing before starting PDFKit's asynchronous page search.
        pendingSearch = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.beginPDFSearch(query, in: document)
        }
    }

    func step(_ direction: Direction) {
        takeArrived()
        guard let currentIndex else { return }
        let offset = direction == .next ? 1 : -1
        let next = (currentIndex + offset + matches.count) % matches.count
        self.currentIndex = next
        origin = currentPage ?? origin
        if next >= highlighted.count { publishHighlights() }
    }

    /// The page the current match starts on.
    var currentPage: Int? { currentMatch.flatMap(Self.firstPage) }

    private static func firstPage(of match: PDFSelection) -> Int? {
        match.pages.first.flatMap(index)
    }

    private static func index(of page: PDFPage) -> Int? {
        guard let document = page.document else { return nil }
        let index = document.index(for: page)
        return index < document.pageCount ? index : nil
    }

    private func beginPDFSearch(_ query: String, in document: PDFDocument) {
        searchingDocument = document
        if readDocument !== document {
            textTask?.cancel()
            readDocument = document
            documentText = .unread
        }
        listenForText()
        let generation = generation
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .PDFDocumentDidFindMatch, object: document, queue: .main) { [weak self] note in
                // The observer runs on the main queue. Read the notification and hand off its selection there.
                nonisolated(unsafe) let note = note
                MainActor.assumeIsolated {
                    guard let selection = note.userInfo?["PDFDocumentFoundSelection"] as? PDFSelection else { return }
                    self?.receiveMatch(selection, generation: generation)
                }
            },
            center.addObserver(forName: .PDFDocumentDidEndFind, object: document, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.receiveEnd(generation: generation) }
            }
        ]
        document.beginFindString(query, withOptions: .caseInsensitive)
    }

    /// The first match shows at once. Later ones join the list in batches, so the count still grows while the search runs.
    func receiveMatch(_ selection: PDFSelection, generation: Int) {
        guard generation == self.generation, phase == .searching else { return }
        arrived.append(selection)
        guard batchTask == nil else { return }
        takeBatch()
        batchTask = Task { [weak self, pause] in
            while true {
                await pause(Self.batchInterval)
                guard !Task.isCancelled, let self else { return }
                takeBatch()
            }
        }
    }

    private func takeBatch() {
        takeArrived()
        guard highlighted.count != matches.count else { return }
        batchesUntilHighlights -= 1
        // The page view marks only the matches it has been given, so the current one never waits.
        guard batchesUntilHighlights <= 0 || (currentIndex ?? 0) >= highlighted.count else { return }
        publishHighlights()
        batchesUntilHighlights = highlightWait
        highlightWait = min(highlightWait * 2, Self.longestHighlightWait)
    }

    private func takeArrived() {
        guard !arrived.isEmpty else { return }
        var pages = matchingPages
        var first = currentIndex
        for (offset, match) in arrived.enumerated() {
            let indexes = match.pages.map(pageIndex)
            if first == nil, (indexes.first.flatMap { $0 } ?? 0) >= origin { first = matches.count + offset }
            for case let index? in indexes { pages.insert(index) }
        }
        matches.append(contentsOf: arrived)
        arrived = []
        if pages.count != matchingPages.count { matchingPages = pages }
        if first != currentIndex { currentIndex = first }
    }

    private func pageIndex(_ page: PDFPage) -> Int? {
        if let lastPage, lastPage.page === page { return lastPage.index }
        pageLookups += 1
        let index = Self.index(of: page)
        lastPage = (page, index)
        return index
    }

    private func publishHighlights() {
        guard highlighted.count != matches.count else { return }
        highlighted = matches
        highlightPublications += 1
    }

    private func clearResults() {
        cancelSearch()
        matches = []
        matchingPages = []
        currentIndex = nil
        highlighted = []
    }

    func receiveEnd(generation: Int) {
        guard generation == self.generation, phase == .searching else { return }
        let document = searchingDocument
        searchingDocument = nil
        removeObservers()
        takeArrived()
        stopBatches()
        phase = .finished
        // Nothing from the starting page on, so the search goes round to the top.
        if currentIndex == nil, !matches.isEmpty { currentIndex = 0 }
        publishHighlights()
        if matches.isEmpty, let document { lookForText(in: document) }
    }

    private func lookForText(in document: PDFDocument) {
        if ReaderPDFScanText.documentsWithAddedText.contains(document) { documentText = .some }
        guard documentText == .unread else { return }
        // A stand-in for a file still on its way has no address, and says nothing of the pages to come.
        guard document.page(at: 0)?.hasReadableText == false, let url = document.documentURL else {
            documentText = .some
            return
        }
        documentText = .reading
        textTask = Task { [weak self] in
            let hasText = await ReaderPDFScanText.fileHasText(url)
            guard !Task.isCancelled, let self, documentText == .reading else { return }
            documentText = hasText == false ? .none : .some
        }
    }

    /// PDFKit recognises the text of a scan while its pages are on screen.
    private func listenForText() {
        guard textObserver == nil else { return }
        textObserver = NotificationCenter.default.addObserver(forName: ReaderPDFScanText.textAdded, object: nil, queue: .main) { [weak self] note in
            nonisolated(unsafe) let page = note.object as? PDFPage
            MainActor.assumeIsolated {
                if let page { self?.textArrived(on: page) }
            }
        }
    }

    /// Pages get their text one by one, so a word found nowhere may be on the next. Only a page that seems to have it
    /// starts the search again, also one the running search has already passed.
    private func textArrived(on page: PDFPage) {
        guard let document = page.document, document === readDocument,
              ReaderPDFScanText.documentsWithAddedText.contains(document) else { return }
        documentText = .some
        guard phase != .idle, matches.isEmpty, arrived.isEmpty, Self.mayHave(query, on: page) else { return }
        search(query, in: document, from: lastShownPage ?? origin, debounce: false)
    }

    /// PDFKit decides what matches. This only leaves out pages that can't: spaces don't count, as a match may run over a
    /// line's end.
    private static func mayHave(_ query: String, on page: PDFPage) -> Bool {
        let word = query.filter { !$0.isWhitespace }
        guard !word.isEmpty, let text = page.string?.filter({ !$0.isWhitespace }) else { return false }
        return text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private func stopBatches() {
        batchTask?.cancel()
        batchTask = nil
        arrived = []
        lastPage = nil
        highlightWait = 1
        batchesUntilHighlights = 0
    }

    private func cancelSearch() {
        generation += 1
        pendingSearch?.cancel()
        pendingSearch = nil
        stopBatches()
        removeObservers()
        searchingDocument?.cancelFindString()
        searchingDocument = nil
        phase = .idle
    }

    private func removeObservers() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    isolated deinit {
        cancelSearch()
        textTask?.cancel()
        if let textObserver { NotificationCenter.default.removeObserver(textObserver) }
    }
}
