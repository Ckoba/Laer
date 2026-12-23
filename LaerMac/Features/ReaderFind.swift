import PDFKit

@MainActor
@Observable
final class ReaderFind {
    enum Direction { case previous, next }

    private enum SearchPhase { case idle, searching, finished }

    private(set) var isOpen = false
    private var phase: SearchPhase = .idle
    private(set) var query = ""
    private(set) var matches: [PDFSelection] = []
    /// Nil until the search reaches the page it starts from, and with no match.
    private(set) var currentIndex: Int?
    /// The page Find starts from: the first match on it or after it is the first one shown.
    @ObservationIgnored private var origin = 0
    private(set) var matchingPages: Set<Int> = []
    /// The matches the page view draws. It trails `matches` while a search runs, so a common letter in
    /// a long PDF does not rebuild every page's highlights once per match.
    private(set) var highlighted: [PDFSelection] = []
    /// How many times `highlighted` changed, so tests can check it trails `matches`.
    @ObservationIgnored private(set) var highlightPublications = 0
    @ObservationIgnored private var highlightTask: Task<Void, Never>?

    @ObservationIgnored private var pendingSearch: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private weak var searchingDocument: PDFDocument?
    /// Bumped whenever a search is cancelled or replaced; notifications from an earlier search carry an older value.
    @ObservationIgnored private(set) var generation = 0

    var isSearching: Bool { phase == .searching }

    var currentMatch: PDFSelection? { currentIndex.map { matches[$0] } }

    var countText: String? {
        guard isOpen else { return nil }
        if let currentIndex { return String(localized: "\(currentIndex + 1) of \(matches.count)") }
        return phase == .finished ? String(localized: "No results") : nil
    }

    func open(in document: PDFDocument?, from page: Int = 0) {
        guard !isOpen else { return }
        isOpen = true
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
        if currentPage != page { origin = page }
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
        guard let currentIndex else { return }
        let offset = direction == .next ? 1 : -1
        self.currentIndex = (currentIndex + offset + matches.count) % matches.count
        origin = currentPage ?? origin
    }

    /// The page the current match starts on.
    var currentPage: Int? { currentMatch.flatMap(Self.firstPage) }

    private static func firstPage(of match: PDFSelection) -> Int? {
        guard let page = match.pages.first, let document = page.document else { return nil }
        let index = document.index(for: page)
        return index < document.pageCount ? index : nil
    }

    private func beginPDFSearch(_ query: String, in document: PDFDocument) {
        searchingDocument = document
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

    /// Matches join the list as PDFKit reports them, so the count and highlight update while the search runs.
    func receiveMatch(_ selection: PDFSelection, generation: Int) {
        guard generation == self.generation, phase == .searching else { return }
        matches.append(selection)
        if currentIndex == nil, (Self.firstPage(of: selection) ?? 0) >= origin { currentIndex = matches.count - 1 }
        for page in selection.pages {
            guard let document = page.document else { continue }
            let index = document.index(for: page)
            if index < document.pageCount, !matchingPages.contains(index) { matchingPages.insert(index) }
        }
        scheduleHighlights()
    }

    private func scheduleHighlights() {
        guard highlightTask == nil else { return }
        publishHighlights()
        highlightTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            highlightTask = nil
            if highlighted.count != matches.count { scheduleHighlights() }
        }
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
        highlightTask?.cancel()
        highlightTask = nil
        highlighted = []
    }

    func receiveEnd(generation: Int) {
        guard generation == self.generation, phase == .searching else { return }
        searchingDocument = nil
        removeObservers()
        phase = .finished
        // Nothing from the starting page on, so the search goes round to the top.
        if currentIndex == nil, !matches.isEmpty { currentIndex = 0 }
        highlightTask?.cancel()
        highlightTask = nil
        publishHighlights()
    }

    private func cancelSearch() {
        generation += 1
        pendingSearch?.cancel()
        pendingSearch = nil
        removeObservers()
        searchingDocument?.cancelFindString()
        searchingDocument = nil
        phase = .idle
    }

    private func removeObservers() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    isolated deinit { cancelSearch() }
}
