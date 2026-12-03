import Foundation
import LaerCore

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
        case websiteOnly
        case unavailable
    }

    /// A fetcher hands over a temporary file, which is removed if it cannot be committed.
    typealias Fetch = @MainActor (Resource, FileAcquirer.PDFPageReady?) async throws -> FileAcquirer.Staged
}

extension AppModel {
    /// Shows a file at once, in a tab that fills in when the bytes arrive.
    @discardableResult
    func open(_ resource: Resource) async -> FileOpen.Outcome {
        Perf.mark("file open requested")
        let store = snapshots
        if let url = await savedFileURL(for: resource, keep: true) {
            guard !Task.isCancelled, store === snapshots else { return .unavailable }
            let openingID = viewerTabs.first {
                $0.id == resource.id && ($0.fileURL == nil || $0.fileURL == url)
            }?.openingID
            viewerItem = ViewerItem(id: resource.id, title: resource.title, fileURL: url, openingID: openingID)
            if let asset = savedAssets[resource.id] { queueDocumentSearch(asset, resource: resource) }
            noteRecent(resource)
            Perf.mark("saved file shown")
            return .opened(url)
        }
        guard !Task.isCancelled, store === snapshots else { return .unavailable }
        let pending = viewerTabs.first { $0.id == resource.id && $0.fileURL == nil && $0.openingID != nil }
        let openingID = pending?.openingID ?? (FileOpen.Classification(resource).canAcquire ? UUID() : nil)
        let onPDFPage: FileAcquirer.PDFPageReady?
        if let openingID {
            beginPendingFileOpen(openingID, replacingNewTab: pending == nil)
            viewerItem = pending ?? ViewerItem(id: resource.id, title: resource.title, fileURL: nil, openingID: openingID)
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
        if openingID == nil || viewerTabs.contains(where: { $0.openingID == openingID }) {
            if let url {
                viewerItem = ViewerItem(id: resource.id, title: resource.title, fileURL: url, openingID: openingID)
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
}
