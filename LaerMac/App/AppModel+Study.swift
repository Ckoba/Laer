import AppKit
import Foundation
import LaerCore
import SwiftUI

extension AppModel {
    /// Starred courses are the active ones. With none starred, every course counts as active.
    var activeCourses: [Course] {
        guard !starredIds.isEmpty else { return courses }
        return courses.filter { starredIds.contains($0.courseId) }
    }

    var archivedCourses: [Course] {
        guard !starredIds.isEmpty else { return [] }
        return courses.filter { !starredIds.contains($0.courseId) }
    }

    func refreshStarred() async {
        let session = CollectionSession(self)
        let collection = SnapshotCollection<StoredId>.starred
        // A read begun before a change may not know it, so one begun after never joins it and it never replaces the list.
        let change = starChanges
        do {
            let result = try await fetch(key: "\(collection.readKey)-\(change)") { try await collection.read($0) }
            guard session.isCurrent(self), change == starChanges, result.isComplete,
                  let saved = await session.store?.commit(result, to: collection, at: Date()),
                  session.isCurrent(self), change == starChanges else { return }
            starredIds = Set(saved.records.map(\.value))
            keepCourseColors()
        } catch {
            // The saved list stays. Courses still show, grouped as they were.
        }
    }

    /// Throws when the site did not confirm the change, so the place that asked for it can say so.
    func toggleActive(_ course: Course, animation: Animation? = nil) async throws {
        let session = CollectionSession(self)
        let id = course.courseId
        do {
            try await write { try await $0.toggleFavorite(courseId: id) }
            guard session.isCurrent(self) else { return }
            starChanges += 1
            keepCourseColors()
            NewHomeInput.animate(animation) {
                if starredIds.contains(id) { starredIds.remove(id) } else { starredIds.insert(id) }
            }
            await refreshStarred()
        } catch {
            guard session.isCurrent(self) else { return }
            sessionNoticeIfNeeded(error)
            throw error
        }
    }

    /// Loads what a course opens to, so switching between active courses is instant.
    /// Home's plans go first as foreground reads; the rest follows as background work, a few courses at a time,
    /// so a course opened during launch never waits behind a background read already holding its key.
    func prefetchActiveCourses() async {
        let store = snapshots
        await loadActivePlans()
        guard !Task.isCancelled, store === snapshots else { return }
        await RequestLane.$current.withValue(.background) {
            await withTaskGroup(of: Void.self) { group in
                var running = 0
                for (index, course) in activeCourses.enumerated() {
                    if running == Self.prefetchCourseWidth {
                        await group.next()
                        running -= 1
                    }
                    guard !Task.isCancelled, store === snapshots else {
                        group.cancelAll()
                        break
                    }
                    group.addTask { await self.prefetchCourse(course.courseId, loadsPlans: index >= Self.activePlanLoadLimit) }
                    running += 1
                }
            }
        }
    }

    static let prefetchCourseWidth = 4

    private func prefetchCourse(_ id: Int, loadsPlans: Bool) async {
        async let topics: Void = loadTopics(courseId: id)
        async let folder: Void = loadFolder(courseId: id, folderId: nil)
        if loadsPlans { await loadPlans(courseId: id) }
        _ = await (topics, folder)
    }

    // MARK: - Viewer

    func openSearchDocument(_ hit: SearchHit) {
        guard let document = hit.document else { return }
        let downloads = downloads
        let focusSession = readerFocusForOpen
        Task {
            guard let downloads, let asset = await downloads.asset(for: document.resourceKey),
                  asset.relativePath == document.version, downloads === self.downloads else { return }
            await keepSavedAsset(asset.id, store: downloads)
            guard downloads === self.downloads, savedAssets[asset.id]?.relativePath == asset.relativePath,
                  let url = downloads.fileURLIfPresent(for: asset) else { return }
            let item = ViewerItem(id: asset.id, title: hit.title, fileURL: url, startPage: document.page,
                                  searchMatch: document.recognizedText == true ? nil : hit.matchedText,
                                  courseId: hit.courseId ?? hit.resource?.courseId, pageRequest: UUID())
            showOpenedFile(item, focusSession: focusSession)
            if let resource = hit.resource { noteRecent(resource) }
        }
    }

    private func sessionNoticeIfNeeded(_ error: Error) {
        if case APIError.signedOut = error { _ = message(for: error) }
    }
}
