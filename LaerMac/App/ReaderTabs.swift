import AppKit
import Foundation

/// The files open in the reader, and how the reader shows them: which is in front, what was closed, whether it fills
/// the window, and focus mode. The window's state: `AppModel` saves the tabs for the account and brings them back.
@MainActor
@Observable
final class ReaderTabs {
    /// Where a file is on this Mac now, if it is saved.
    @ObservationIgnored private let savedFile: (String) -> URL?
    /// The page reading stopped on in a file.
    @ObservationIgnored private let pageStopped: (String) -> Int?
    /// Whether the screen being shown gives the keyboard to a file it opens.
    @ObservationIgnored private let takesKeysOnOpen: () -> Bool
    /// The tabs or the one in front changed.
    @ObservationIgnored private let changed: () -> Void

    init(
        savedFile: @escaping (String) -> URL?, pageStopped: @escaping (String) -> Int?,
        takesKeysOnOpen: @escaping () -> Bool, changed: @escaping () -> Void
    ) {
        self.savedFile = savedFile
        self.pageStopped = pageStopped
        self.takesKeysOnOpen = takesKeysOnOpen
        self.changed = changed
    }

    // MARK: Tabs

    /// The file showing in the right panel. Setting one adds its tab.
    var item: ViewerItem? {
        didSet {
            if isFocused, !canFocus { isFocused = false }
            if item?.id != oldValue?.id {
                choice += 1
                keyFocusRequest = nil
                pairedReadingID = nil
            }
            if (item == nil) != (oldValue == nil), !NewHomeInput.isKeyPress, item == nil || !choiceIsKeyPress { paneSlideCount += 1 }
            choiceIsKeyPress = false
            changed()
            guard let item else { return }
            tabChosen(item.id)
            if let index = tabs.firstIndex(where: { $0.id == item.id }) {
                // The same tab, now holding the file that was on its way.
                if tabs[index] != item { tabs[index] = item }
            } else if let old = oldValue, old.isNewTab, !item.isNewTab,
                      let index = tabs.firstIndex(where: { $0.id == old.id }) {
                // A file picked from a New tab takes that tab's place.
                tabs[index] = item
            } else {
                tabs.append(item)
            }
        }
    }
    /// Counts the files asked for and the tabs chosen. A file that took time to find shows only if this has not moved on.
    @ObservationIgnored private(set) var choice = 0

    /// A key asked for the file on its way. The press itself is over by the time a downloaded one arrives.
    @ObservationIgnored private var choiceIsKeyPress = false
    /// Counts the times the reader's pane opens or closes without a key, so only those slide it. A key brings it at once.
    private(set) var paneSlideCount = 0

    func beginChoice() -> Int {
        choice += 1
        choiceIsKeyPress = NewHomeInput.isKeyPress
        return choice
    }

    private(set) var tabs: [ViewerItem] = [] { didSet { changed() } }
    /// Tabs brought back at launch and not chosen since: their files are not read yet.
    private(set) var unread: Set<String> = []

    func showRestored(_ restored: [ViewerItem], front: Int?) {
        unread = Set(restored.map(\.id))
        tabs = restored
        if let front { item = restored[front] }
    }

    private func tabChosen(_ id: String) {
        if unread.contains(id) { unread.remove(id) }
    }

    /// Opens a New tab in the viewer, or shows the one already open.
    func openNewTab() {
        item = tabs.first(where: \.isNewTab) ?? .newTab()
    }

    /// Shows the tab `offset` places along from the one showing, wrapping round at either end.
    func showTab(offset: Int) {
        guard let current = item, tabs.count > 1,
              let index = tabs.firstIndex(where: { $0.id == current.id }) else { return }
        let count = tabs.count
        item = tabs[((index + offset) % count + count) % count]
    }

    /// The number that means "the last tab", as ⌘9 does in Safari.
    static let lastTabNumber = 9

    /// The place in `tabs` a tab number picks: 1 is the first tab and 9 the last, whatever the count. A number
    /// past the open tabs picks none.
    static func tabIndex(forNumber number: Int, tabCount: Int) -> Int? {
        guard tabCount > 0, number >= 1 else { return nil }
        if number == lastTabNumber { return tabCount - 1 }
        return number <= tabCount ? number - 1 : nil
    }

    /// Shows the tab a number picks (⌘1 to ⌘9). Setting the item keeps focus mode on, unless the tab has nothing to read.
    @discardableResult
    func showTab(number: Int) -> Bool {
        guard let index = Self.tabIndex(forNumber: number, tabCount: tabs.count) else { return false }
        item = tabs[index]
        return true
    }

    /// Changes an open tab without selecting it if the user moved to a different file.
    func updateTab(_ updated: ViewerItem) {
        guard let index = tabs.firstIndex(where: { $0.id == updated.id }) else { return }
        if item?.id == updated.id {
            item = updated
        } else {
            tabs[index] = updated
        }
    }

    /// A newer copy of a file was saved: the tab showing the old one shows it instead.
    func savedCopyChanged(_ id: String, to url: URL) {
        guard var tab = tabs.first(where: { $0.id == id }), let previousURL = tab.fileURL, url != previousURL else { return }
        tab.fileURL = url
        // The replacement needs its own PDF view and must discard any preview of the old file.
        tab.openingID = nil
        tab.firstPDFPage = nil
        tab.websiteURL = nil
        updateTab(tab)
    }

    /// The file at the tab's address was replaced by a newer one: the tab reads it again, and stays on `page`.
    func fileReplaced(_ id: String, page: Int?) {
        guard var tab = tabs.first(where: { $0.id == id }), tab.fileURL != nil, !unread.contains(id) else { return }
        // Tells this reading of the address from the one before.
        tab.openingID = UUID()
        tab.startPage = page ?? tab.startPage
        tab.searchMatch = nil
        tab.pageRequest = nil
        updateTab(tab)
    }

    // MARK: Closing

    /// Newest last: each close, and closing the reader puts all its tabs in one.
    private var closedTabs: [ClosedTabs] = []

    private struct ClosedTabs {
        var items: [ViewerItem]
        var index: Int
        var selectedID: String?
    }

    private func noteClosed(_ tabs: [ViewerItem], at index: Int) {
        let items = tabs.filter { $0.fileURL != nil }
        guard !items.isEmpty else { return }
        closedTabs.append(ClosedTabs(items: items, index: index, selectedID: item?.id))
        if closedTabs.count > 20 { closedTabs.removeFirst() }
    }

    /// The account leaves the screen: its files go, also from what can be reopened. The window keeps the reader's width.
    func clear() {
        close()
        closedTabs = []
        unread = []
    }

    /// A file opened again from its course is no longer a destination for Reopen Closed Tab.
    var canReopenClosedTab: Bool {
        guard !closedTabs.isEmpty else { return false }
        let open = Set(tabs.map(\.id))
        return closedTabs.contains { group in group.items.contains { !open.contains($0.id) } }
    }

    /// Keep the rest of a group when one of its saved copies goes away.
    func forgetClosedFile(_ id: String) {
        for index in closedTabs.indices where closedTabs[index].items.contains(where: { $0.id == id }) {
            closedTabs[index].items.removeAll { $0.id == id }
        }
        closedTabs.removeAll { $0.items.isEmpty }
    }

    /// Brings back what was closed last, in its place and at the page reading stopped on. A file since removed from
    /// the Mac, or open again already, is passed over for the close before it.
    func reopenClosedTab() {
        while let closed = closedTabs.popLast() {
            let reopened = closed.items.compactMap { item -> ViewerItem? in
                // A newer copy may have replaced the one the tab showed.
                guard !tabs.contains(where: { $0.id == item.id }), let url = savedFile(item.id) ?? item.fileURL,
                      FileManager.default.fileExists(atPath: url.path) else { return nil }
                return ViewerItem(id: item.id, title: item.title, fileURL: url, startPage: pageStopped(item.id),
                                  courseId: item.courseId, planReadings: item.planReadings)
            }
            guard !reopened.isEmpty else { continue }
            tabs.insert(contentsOf: reopened, at: min(closed.index, tabs.count))
            item = reopened.first { $0.id == closed.selectedID } ?? reopened.last
            return
        }
    }

    func close() {
        noteClosed(tabs, at: 0)
        item = nil
        tabs = []
        isFull = false
    }

    func closeTab(_ closing: ViewerItem) {
        // The tab that takes its place was not chosen, so a file on its way still shows.
        let chosen = choice
        defer { choice = chosen }
        guard let index = tabs.firstIndex(where: { $0.id == closing.id }) else { return }
        noteClosed([tabs[index]], at: index)
        tabs.remove(at: index)
        if pairedReadingID == closing.id { pairedReadingID = nil }
        if item?.id == closing.id { showNeighbour(of: index) }
    }

    /// Shows the tab now in the place of the one that went, or the last. The reader closes with its last tab.
    private func showNeighbour(of index: Int) {
        if tabs.isEmpty { close() } else { item = tabs[min(index, tabs.count - 1)] }
    }

    // MARK: A file on its way

    private struct PendingOpen {
        var count: Int
        var previousID: String?
        var replacedNewTab: ViewerItem?
    }
    @ObservationIgnored private var pendingOpens: [UUID: PendingOpen] = [:]

    func beginPendingOpen(_ id: UUID, replacingNewTab: Bool) {
        if pendingOpens[id] == nil {
            pendingOpens[id] = PendingOpen(
                count: 1,
                previousID: item?.id,
                replacedNewTab: replacingNewTab && item?.isNewTab == true ? item : nil
            )
        } else {
            pendingOpens[id]?.count += 1
        }
    }

    /// Whether something is still bringing the bytes for the tabs opened as `id`.
    func isOpeningFile(_ id: UUID) -> Bool { pendingOpens[id] != nil }

    /// Removes a pending tab that never loaded bytes, restoring the viewer state that was on screen before it opened.
    func dismissPendingTab(_ tab: ViewerItem, openingID: UUID) {
        let chosen = choice
        defer { choice = chosen }
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        guard item?.id == tab.id else {
            tabs.remove(at: index)
            return
        }
        let pending = pendingOpens[openingID]
        if let replacedNewTab = pending?.replacedNewTab, !tabs.contains(where: \.isNewTab) {
            tabs[index] = replacedNewTab
            item = replacedNewTab
            return
        }
        tabs.remove(at: index)
        if let pending, pending.previousID == nil {
            item = nil
            isFull = false
        } else if let previous = tabs.first(where: { $0.id == pending?.previousID }) {
            item = previous
        } else {
            showNeighbour(of: index)
        }
    }

    func finishPendingOpen(_ id: UUID, cancelled: Bool) {
        guard let pending = pendingOpens[id] else { return }
        if pending.count > 1 {
            pendingOpens[id]?.count = pending.count - 1
            return
        }
        if cancelled, let tab = tabs.first(where: { $0.openingID == id && $0.fileURL == nil }) {
            dismissPendingTab(tab, openingID: id)
        }
        pendingOpens[id] = nil
    }

    func showFirstPDFPage(_ page: Data, openingID: UUID) {
        guard let index = tabs.firstIndex(where: { $0.openingID == openingID && $0.fileURL == nil }) else { return }
        var item = tabs[index]
        item.firstPDFPage = page
        updateTab(item)
    }

    // MARK: The reading beside the slides

    private(set) var pairedReadingID: String?

    func showCitedReading(_ reading: ViewerItem) {
        guard let source = item, source.id != reading.id else { return }
        if let location = tabs.firstIndex(where: { $0.id == reading.id }) {
            tabs[location] = reading
        } else {
            tabs.append(reading)
        }
        tabChosen(reading.id)
        pairedReadingID = reading.id
    }

    func closeCitedReading() { pairedReadingID = nil }

    // MARK: The keyboard, for a file just opened

    /// The document in front is to take the keyboard, once it is there to.
    private(set) var keyFocusRequest: UUID?
    @ObservationIgnored private var keyFocusSession: UUID?

    var keyFocusForOpen: UUID? {
        takesKeysOnOpen() ? keyFocusSession : nil
    }

    func setKeyFocusOnOpen(_ enabled: Bool) {
        keyFocusSession = enabled ? UUID() : nil
        keyFocusRequest = nil
    }

    func showOpened(_ opened: ViewerItem, focusSession: UUID?) {
        item = opened
        if let focusSession, focusSession == keyFocusForOpen {
            keyFocusRequest = UUID()
        }
    }

    func takeKeyFocusRequest(_ request: UUID) -> Bool {
        guard keyFocusRequest == request else { return false }
        keyFocusRequest = nil
        return keyFocusForOpen != nil
    }

    // MARK: Size

    /// The part of the window, less the sidebar, that the person gave the reader beside the course: half stays half in full
    /// screen and with the sidebar hidden (owner, 29 Dec 2026). Nil until they drag the divider.
    var share: CGFloat?
    /// Fills the window beside the sidebar.
    var isFull = false
    /// Counts the clicks that maximise or restore the reader, so only those animate the slide.
    /// Keyboard shortcuts and menu commands snap.
    private(set) var fullSlideCount = 0

    /// Maximises or restores the reader. A click slides it; anything else snaps.
    func setFull(_ full: Bool) {
        guard isFull != full else { return }
        if NewHomeInput.isPointer { fullSlideCount += 1 }
        isFull = full
    }

    // MARK: Focus mode

    /// Focus mode, as Preview's View ▸ Hide Toolbar: the open file fills the window and the title bar shows only the
    /// window buttons and "<file> – Page N of M". It hides the sidebar, course, tabs and reader controls without
    /// changing them, so leaving it shows the window exactly as it was (owner, 9 Dec 2026). Not kept between launches.
    private(set) var isFocused = false
    /// Counts the clicks that enter or leave focus mode, so only those animate.
    private(set) var focusSlideCount = 0
    /// The current focus mode slid in; see `setFocused`.
    private(set) var focusSlides = false

    /// A file is open in the reader. A New tab or a file that only opens on the website has nothing to read.
    var canFocus: Bool {
        guard let item else { return false }
        return !item.isNewTab && item.websiteURL == nil
    }

    /// Enters or leaves focus mode. Only a click on the reader's own control slides in; leaving, a key, a menu
    /// command (even one clicked with the mouse) and Esc snap, so the window's title never shows over the old
    /// controls coming back (docs/ui-redesign.md, focus mode).
    func setFocused(_ focused: Bool, slides: Bool = false) {
        guard isFocused != focused, !focused || canFocus else { return }
        if focused, slides { focusSlideCount += 1 }
        focusSlides = focused && slides
        isFocused = focused
    }

    /// Enters focus mode from the reader's control: a mouse click slides, a key press on it snaps.
    func focusFromControl() { setFocused(true, slides: NewHomeInput.isPointer) }

    func toggleFocus() { setFocused(!isFocused) }
}
