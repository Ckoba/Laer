import Foundation
import LaerCore
import PDFKit

@MainActor
enum FileOpen {
    struct Classification {
        let resource: Resource

        init(_ resource: Resource) {
            self.resource = resource
        }

        /// The learning-tool element route may resolve to a file even without file metadata.
        var canAcquire: Bool {
            resource.elementType.caseInsensitiveCompare("LearningToolElement") == .orderedSame
        }

        var opensAsFile: Bool {
            canAcquire && resource.learningToolId != 5 && resource.learningToolId != 5002
        }

        var canReadAsPage: Bool {
            !resource.isFolder && !canAcquire
        }

        var showsFileActions: Bool {
            guard canAcquire else { return false }
            if hasLearningObject { return true }
            let ext = (resource.title as NSString).pathExtension
            return !ext.isEmpty && ext.count <= 5 && !ext.contains(" ")
        }

        func isSearchLink(fileExtension: String?) -> Bool {
            !resource.isFolder && !hasLearningObject && fileExtension == nil
        }

        private var hasLearningObject: Bool {
            (resource.learningObjectId ?? 0) > 0 || (resource.learningObjectInstanceId ?? 0) > 0
        }
    }

    enum Outcome: Equatable {
        case opened(URL)
        case openedWebsite
        case websiteOnly
        case unavailable
    }

    static var currentInterface: HomeInterface {
        HomeInterface(usesNewUI: UserDefaults.standard.bool(forKey: HomeInterface.preferenceKey))
    }

    /// A fetcher hands over a temporary file, which is removed if it cannot be committed.
    typealias Fetch = @MainActor (Resource, FileAcquirer.PDFPageReady?) async throws -> FileAcquirer.Staged
}

extension AppModel {
    /// The page reading stopped on, for a file opened again; nil for one left on its first page.
    func pageStopped(in id: String) -> Int? {
        studyLog.positions[id].flatMap { $0.page > 0 ? $0.page : nil }
    }

    /// Shows a file at once, in a tab that fills in when the bytes arrive.
    @discardableResult
    func open(
        _ resource: Resource,
        interface: HomeInterface = FileOpen.currentInterface,
        planReadings: [Resource] = []
    ) async -> FileOpen.Outcome {
        Perf.mark("file open requested")
        let store = snapshots
        let focusSession = readerFocusForOpen
        let startPage = pageStopped(in: resource.id)
        if let url = await savedFileURL(for: resource, keep: true) {
            guard !Task.isCancelled, store === snapshots else { return .unavailable }
            let tab = viewerTabs.first { $0.id == resource.id && ($0.fileURL == nil || $0.fileURL == url) }
            // A file already open in a tab stays on the page it shows.
            var item = tab.flatMap { $0.fileURL == nil ? nil : $0 }
                ?? ViewerItem(id: resource.id, title: resource.title, fileURL: url, startPage: startPage, openingID: tab?.openingID)
            item.courseId = resource.courseId
            item.planReadings = planReadings
            showOpenedFile(item, focusSession: focusSession)
            if let asset = savedAssets[resource.id] { queueDocumentSearch(asset, resource: resource) }
            noteRecent(resource)
            Perf.mark("saved file shown")
            return .opened(url)
        }
        guard !Task.isCancelled, store === snapshots else { return .unavailable }
        let classification = FileOpen.Classification(resource)
        let websiteURL = interface == .redesigned && classification.opensAsFile && classification.showsFileActions
            ? absoluteURL(resource.url) ?? absoluteURL(resource.contentUrl)
            : nil
        let websiteTab = websiteURL.map {
            ViewerItem(id: resource.id, title: resource.title, fileURL: nil, websiteURL: $0, courseId: resource.courseId)
        }
        if let websiteTab, downloadStates[resource.id] == .websiteOnly {
            showOpenedFile(websiteTab, focusSession: focusSession)
            return .openedWebsite
        }
        let pending = viewerTabs.first { $0.id == resource.id && $0.fileURL == nil && $0.openingID != nil }
        let openingID = pending?.openingID ?? (classification.canAcquire ? UUID() : nil)
        let onPDFPage: FileAcquirer.PDFPageReady?
        if let openingID {
            beginPendingFileOpen(openingID, replacingNewTab: pending == nil)
            var opening = pending ?? ViewerItem(id: resource.id, title: resource.title, fileURL: nil, openingID: openingID)
            opening.courseId = resource.courseId
            opening.planReadings = planReadings
            opening.startPage = startPage
            showOpenedFile(opening, focusSession: focusSession)
            if OfficeConversions.converts(named: resource.title) {
                onPDFPage = nil
                Task(priority: .utility) {
                    guard store === snapshots, viewerTabs.contains(where: { $0.id == resource.id && $0.fileURL == nil }) else { return }
                    office.prepare()
                }
            } else {
                onPDFPage = { [weak self] page in
                    guard let self, store === self.snapshots else { return }
                    self.showFirstPDFPage(page, openingID: openingID)
                }
            }
        } else {
            onPDFPage = nil
        }
        defer {
            if let openingID { finishPendingFileOpen(openingID, cancelled: Task.isCancelled) }
        }
        await download(resource, onPDFPage: onPDFPage)
        guard !Task.isCancelled, store === snapshots else { return .unavailable }
        let url = await savedFileURL(for: resource)
        guard !Task.isCancelled, store === snapshots else { return .unavailable }
        if let websiteTab, url == nil, downloadStates[resource.id] == .websiteOnly {
            // A second caller can finish the same download after the first has replaced the pending tab.
            if viewerTabs.contains(websiteTab) { return .openedWebsite }
            guard let openingID, viewerTabs.contains(where: { $0.openingID == openingID }) else { return .unavailable }
            updateViewerTab(websiteTab)
            return .openedWebsite
        }
        if openingID == nil || viewerTabs.contains(where: { $0.openingID == openingID }) {
            if let url {
                let opening = openingID.flatMap { id in viewerTabs.first { $0.openingID == id } }
                let item = ViewerItem(id: resource.id, title: resource.title, fileURL: url,
                                      startPage: opening?.startPage ?? startPage, openingID: openingID,
                                      courseId: opening?.courseId ?? resource.courseId,
                                      planReadings: opening?.planReadings ?? planReadings)
                if opening != nil {
                    // The pending tab fills in; the selection only follows if it was already on it.
                    updateViewerTab(item)
                } else {
                    viewerItem = item
                }
                noteRecent(resource)
                return .opened(url)
            }
            if let tab = viewerTabs.first(where: { $0.openingID == openingID && $0.id == resource.id && $0.fileURL == nil }) {
                if let openingID {
                    dismissPendingFileTab(tab, openingID: openingID)
                } else {
                    closeTab(tab)
                }
            }
        }
        if viewerItem?.id != resource.id, downloadStates[resource.id] == .websiteOnly { return .websiteOnly }
        return .unavailable
    }

    /// Opens a second, local PDF in the reader while the slides remain current. `present` wraps the
    /// layout change, so the caller can run it in the transaction of the click that asked for it.
    func openCitedReading(
        _ citation: ReaderCitation, from source: ViewerItem, present: (() -> Void) -> Void = { $0() }
    ) async -> Bool {
        guard viewerItem == source, source.planReadings.contains(citation.reading) else { return false }
        let store = snapshots
        let reading = citation.reading
        var local = await savedFileURL(for: reading, keep: true)
        if local == nil {
            guard !Task.isCancelled, store === snapshots, viewerItem == source else { return false }
            await download(reading)
            local = await savedFileURL(for: reading)
        }
        guard !Task.isCancelled, store === snapshots, viewerItem == source,
              let url = local, url.pathExtension.lowercased() == "pdf" else { return false }

        let pageIndex = await Task.detached(priority: .userInitiated) { () -> Int? in
            guard let document = PDFDocument(url: url), !document.isLocked else { return nil }
            return ReaderCitation.pageIndex(for: citation.page, in: document)
        }.value
        guard !Task.isCancelled, store === snapshots, viewerItem == source, let pageIndex else { return false }

        var tab = viewerTabs.first { $0.id == reading.id && $0.fileURL == url }
            ?? ViewerItem(id: reading.id, title: reading.title, fileURL: url, courseId: reading.courseId)
        tab.startPage = pageIndex
        tab.searchMatch = nil
        tab.pageRequest = UUID()
        present { showCitedReading(tab) }
        noteRecent(reading)
        return true
    }
}
