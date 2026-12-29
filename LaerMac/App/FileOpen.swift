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

    /// A fetcher hands over a temporary file, which is removed if it cannot be committed.
    typealias Fetch = @MainActor (Resource, FileAcquirer.PDFPageReady?) async throws -> FileAcquirer.Staged
}

extension AppModel {
    /// The page reading stopped on, for a file opened again; nil for one left on its first page.
    func pageStopped(in id: String) -> Int? {
        account?.study.log.positions[id].flatMap { $0.page > 0 ? $0.page : nil }
    }

    /// Shows a file at once, in a tab that fills in when the bytes arrive.
    @discardableResult
    func open(
        _ resource: Resource,
        planReadings: [Resource] = []
    ) async -> FileOpen.Outcome {
        Perf.mark("file open requested")
        let store = account?.snapshots
        let focusSession = reader.keyFocusForOpen
        let choice = reader.beginChoice()
        let startPage = pageStopped(in: resource.id)
        if let url = await account?.files.savedFileURL(for: resource, keep: true) {
            guard !Task.isCancelled, store === account?.snapshots, reader.choice == choice else { return .unavailable }
            let tab = reader.tabs.first { $0.id == resource.id && ($0.fileURL == nil || $0.fileURL == url) }
            // A file already open in a tab stays on the page it shows.
            var item = tab.flatMap { $0.fileURL == nil ? nil : $0 }
                ?? ViewerItem(id: resource.id, title: resource.title, fileURL: url, startPage: startPage, openingID: tab?.openingID)
            item.courseId = resource.courseId
            // Opened again from Home, Search or Resources, which know no plan, it keeps its citation links.
            if !planReadings.isEmpty { item.planReadings = planReadings }
            reader.showOpened(item, focusSession: focusSession)
            if let asset = account?.files.saved[resource.id] { account?.search.queueDocument(asset, resource: resource) }
            noteRecent(resource)
            Perf.mark("saved file shown")
            return .opened(url)
        }
        guard !Task.isCancelled, store === account?.snapshots, reader.choice == choice else { return .unavailable }
        let classification = FileOpen.Classification(resource)
        let websiteURL = classification.opensAsFile && classification.showsFileActions
            ? absoluteURL(resource.url) ?? absoluteURL(resource.contentUrl)
            : nil
        let websiteTab = websiteURL.map {
            ViewerItem(id: resource.id, title: resource.title, fileURL: nil, websiteURL: $0, courseId: resource.courseId)
        }
        if let websiteTab, account?.files.states[resource.id] == .websiteOnly {
            reader.showOpened(websiteTab, focusSession: focusSession)
            return .openedWebsite
        }
        let pending = reader.tabs.first { $0.id == resource.id && $0.fileURL == nil && $0.openingID != nil }
        let openingID = pending?.openingID ?? (classification.canAcquire ? UUID() : nil)
        let onPDFPage: FileAcquirer.PDFPageReady?
        if let openingID {
            reader.beginPendingOpen(openingID, replacingNewTab: pending == nil)
            var opening = pending ?? ViewerItem(id: resource.id, title: resource.title, fileURL: nil, openingID: openingID)
            opening.courseId = resource.courseId
            if !planReadings.isEmpty { opening.planReadings = planReadings }
            opening.startPage = startPage
            reader.showOpened(opening, focusSession: focusSession)
            if OfficeConversions.converts(named: resource.title) {
                onPDFPage = nil
                Task(priority: .utility) {
                    guard store === account?.snapshots, reader.tabs.contains(where: { $0.id == resource.id && $0.fileURL == nil }) else { return }
                    office.prepare()
                }
            } else {
                onPDFPage = { [weak self] page in
                    guard let self, store === self.account?.snapshots else { return }
                    self.reader.showFirstPDFPage(page, openingID: openingID)
                }
            }
        } else {
            onPDFPage = nil
        }
        defer {
            if let openingID { reader.finishPendingOpen(openingID, cancelled: Task.isCancelled) }
        }
        await account?.files.download(resource, onPDFPage: onPDFPage)
        guard !Task.isCancelled, store === account?.snapshots else { return .unavailable }
        let url = await account?.files.savedFileURL(for: resource)
        guard !Task.isCancelled, store === account?.snapshots else { return .unavailable }
        if let websiteTab, url == nil, account?.files.states[resource.id] == .websiteOnly {
            // A second caller can finish the same download after the first has replaced the pending tab.
            if reader.tabs.contains(websiteTab) { return .openedWebsite }
            guard let openingID, reader.tabs.contains(where: { $0.openingID == openingID }) else { return .unavailable }
            reader.updateTab(websiteTab)
            return .openedWebsite
        }
        if openingID == nil ? reader.choice == choice : reader.tabs.contains(where: { $0.openingID == openingID }) {
            if let url {
                let opening = openingID.flatMap { id in reader.tabs.first { $0.openingID == id } }
                let item = ViewerItem(id: resource.id, title: resource.title, fileURL: url,
                                      startPage: opening?.startPage ?? startPage, openingID: openingID,
                                      courseId: opening?.courseId ?? resource.courseId,
                                      planReadings: opening?.planReadings ?? planReadings)
                if opening != nil {
                    // The pending tab fills in; the selection only follows if it was already on it.
                    reader.updateTab(item)
                } else {
                    reader.item = item
                }
                noteRecent(resource)
                return .opened(url)
            }
            if let tab = reader.tabs.first(where: { $0.openingID == openingID && $0.id == resource.id && $0.fileURL == nil }) {
                if let openingID {
                    reader.dismissPendingTab(tab, openingID: openingID)
                } else {
                    reader.closeTab(tab)
                }
            }
        }
        if reader.item?.id != resource.id, account?.files.states[resource.id] == .websiteOnly { return .websiteOnly }
        return .unavailable
    }

    /// Opens a second, local PDF in the reader while the slides remain current. `present` wraps the
    /// layout change, so the caller can run it in the transaction of the click that asked for it.
    func openCitedReading(
        _ citation: ReaderCitation, from source: ViewerItem, present: (() -> Void) -> Void = { $0() }
    ) async -> Bool {
        guard reader.item == source, source.planReadings.contains(citation.reading) else { return false }
        let store = account?.snapshots
        let reading = citation.reading
        var local = await account?.files.savedFileURL(for: reading, keep: true)
        if local == nil {
            guard !Task.isCancelled, store === account?.snapshots, reader.item == source else { return false }
            await account?.files.download(reading)
            local = await account?.files.savedFileURL(for: reading)
        }
        guard !Task.isCancelled, store === account?.snapshots, reader.item == source,
              let url = local, url.pathExtension.lowercased() == "pdf" else { return false }

        let pageIndex = await Task.detached(priority: .userInitiated) { () -> Int? in
            guard let document = PDFDocument(url: url), !document.isLocked else { return nil }
            return ReaderCitation.pageIndex(for: citation.page, in: document)
        }.value
        guard !Task.isCancelled, store === account?.snapshots, reader.item == source, let pageIndex else { return false }

        var tab = reader.tabs.first { $0.id == reading.id && $0.fileURL == url }
            ?? ViewerItem(id: reading.id, title: reading.title, fileURL: url, courseId: reading.courseId)
        tab.startPage = pageIndex
        tab.searchMatch = nil
        tab.pageRequest = UUID()
        present { reader.showCitedReading(tab) }
        noteRecent(reading)
        return true
    }
}
