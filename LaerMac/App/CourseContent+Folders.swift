import Foundation
import LaerCore

extension CourseContent {
    func loadFolder(courseId: Int, folderId: Int?) async {
        let folder = SnapshotCollection.folder(courseId: courseId, folderId: folderId)
        await restoreFolder(courseId: courseId, folderId: folderId)
        guard reads.isCurrent, (resourcesState[folder.key] ?? CollectionState()).isDue else { return }
        await refreshFolder(courseId: courseId, folderId: folderId)
    }

    /// Shows the folder's saved listing while nothing newer is on screen, without reading the website.
    func restoreFolder(courseId: Int, folderId: Int?) async {
        let folder = SnapshotCollection.folder(courseId: courseId, folderId: folderId), key = folder.key
        if resources[key] == nil, let snapshot = await reads.store.saved(folder) {
            guard reads.isCurrent, resources[key] == nil, resourcesState[key]?.phase != .loading else { return }
            resources[key] = snapshot.records
            resourcesState[key] = CollectionState(snapshot)
        }
    }

    func refreshFolder(courseId: Int, folderId: Int?) async {
        let folder = SnapshotCollection.folder(courseId: courseId, folderId: folderId)
        let key = folder.key
        await restoreFolder(courseId: courseId, folderId: folderId)
        if await folderReads.join(key) { return }
        guard reads.isCurrent, reads.isReady else { return }
        resourcesState[key, default: CollectionState()].phase = .loading
        let promotion = folderReads.begin([key])
        var givenUp: Set<String> = []
        defer {
            if !reads.isClosed, resourcesState[key]?.phase == .loading { resourcesState[key]?.phase = .idle }
            folderReads.end(promotion, givenUp: givenUp)
        }
        switch await RequestLane.$promotion.withValue(promotion, operation: { await reads.read(folder) }) {
        case .loaded(let saved):
            resources[key] = saved.records
            resourcesState[key] = CollectionState(saved)
            await self.search?.indexFreshRead {
                await self.search?.indexFolder(PagedResult(items: saved.records, isComplete: !saved.isIncomplete),
                                         courseId: courseId, folderId: folderId, context: nil) == true
            }
        case .failed(let message): resourcesState[key]?.phase = .failed(message)
        case .unchanged: if Task.isCancelled { givenUp = [key] }
        }
    }

    /// When the oldest of the course's folder listings that show an earlier copy, because reading them again failed,
    /// was read.
    func oldestStaleListing(courseId: Int) -> Date? {
        let prefix = SnapshotCollection.folderKeyPrefix(courseId: courseId)
        return resourcesState.compactMap { key, state -> Date? in
            guard key.hasPrefix(prefix), case .failed = state.phase, resources[key] != nil else { return nil }
            return state.lastSuccess
        }.min()
    }

    /// Brings the saved listings of `folders`, and of every folder in them that `isWanted`, into memory without
    /// reading the site.
    func restoreListings(courseId: Int, from folders: [Int?], isWanted: (Resource) -> Bool = { _ in true }) async {
        var folders = folders
        var seen: Set<Int?> = []
        while let folder = folders.popLast() {
            guard !Task.isCancelled else { return }
            guard seen.insert(folder).inserted else { continue }
            await restoreFolder(courseId: courseId, folderId: folder)
            folders += (resources[AppModel.folderKey(courseId: courseId, folderId: folder)] ?? [])
                .filter { $0.isFolder && isWanted($0) }.map(\.elementId)
        }
    }

    /// The files of `scope` in the listings and plans now in memory: what a save of it would find, without asking the site.
    func knownFiles(in scope: OfflineFileScope) -> [Resource] {
        var files: [Resource] = []
        var folders: [Int?] = [scope.folderId]
        if scope.folderId == nil {
            for element in (plans[scope.courseId] ?? []).flatMap({ $0.elements ?? [] }) {
                let resource = Resource(planElement: element, courseId: scope.courseId)
                if resource.isFolder { folders.append(resource.elementId) }
                else if element.isResource != false { files.append(resource) }
            }
        }
        var seen: Set<Int?> = []
        while let folder = folders.popLast() {
            guard seen.insert(folder).inserted else { continue }
            for var resource in resources[AppModel.folderKey(courseId: scope.courseId, folderId: folder)] ?? [] {
                resource.courseId = scope.courseId
                if resource.isFolder { folders.append(resource.elementId) } else { files.append(resource) }
            }
        }
        return files.filter { $0.elementId > 0 }
    }
}
