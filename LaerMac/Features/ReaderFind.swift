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
    private(set) var currentIndex = 0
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

    var currentMatch: PDFSelection? {
        matches.indices.contains(currentIndex) ? matches[currentIndex] : nil
    }

    var countText: String? {
        guard isOpen else { return nil }
        if !matches.isEmpty { return String(localized: "\(currentIndex + 1) of \(matches.count)") }
        return phase == .finished ? String(localized: "No results") : nil
    }

    func open(in document: PDFDocument?) {
        guard !isOpen else { return }
        isOpen = true
        // The query was already typed, so there is nothing to coalesce.
        search(query, in: document, debounce: false)
    }

    func close() {
        isOpen = false
        clearResults()
    }

    func search(_ query: String, in document: PDFDocument?, debounce: Bool = true) {
        self.query = query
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
        guard !matches.isEmpty else { return }
        let offset = direction == .next ? 1 : -1
        currentIndex = (currentIndex + offset + matches.count) % matches.count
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
        currentIndex = 0
        highlightTask?.cancel()
        highlightTask = nil
        highlighted = []
    }

    func receiveEnd(generation: Int) {
        guard generation == self.generation, phase == .searching else { return }
        searchingDocument = nil
        removeObservers()
        phase = .finished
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
