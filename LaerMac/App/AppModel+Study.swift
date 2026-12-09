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
        do {
            let result = try await fetch(collection)
            guard session.isCurrent(self), result.isComplete,
                  let saved = await session.store?.commit(result, to: collection, at: Date()),
                  session.isCurrent(self) else { return }
            starredIds = Set(saved.records.map(\.value))
        } catch {
            // The saved list stays. Courses still show, grouped as they were.
        }
    }

    func toggleActive(_ course: Course, animation: Animation? = nil) async {
        let session = CollectionSession(self)
        let id = course.courseId
        do {
            try await write { try await $0.toggleFavorite(courseId: id) }
            guard session.isCurrent(self) else { return }
            NewHomeInput.animate(animation) {
                if starredIds.contains(id) { starredIds.remove(id) } else { starredIds.insert(id) }
            }
            await refreshStarred()
        } catch {
            if session.isCurrent(self) { sessionNoticeIfNeeded(error) }
        }
    }

    /// Loads what a course opens to, so switching between active courses is instant.
    func prefetchActiveCourses() async {
        let store = snapshots
        async let activePlans: Void = loadActivePlans()
        for (index, course) in activeCourses.enumerated() {
            guard !Task.isCancelled, store === snapshots else { return }
            let id = course.courseId
            async let topics: Void = loadTopics(courseId: id)
            async let folder: Void = loadFolder(courseId: id, folderId: nil)
            if index >= Self.activePlanLoadLimit { await loadPlans(courseId: id) }
            _ = await (topics, folder)
        }
        await activePlans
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
                                  courseId: hit.courseId ?? hit.resource?.courseId)
            showOpenedFile(item, focusSession: focusSession)
            if let resource = hit.resource { noteRecent(resource) }
        }
    }

    private func sessionNoticeIfNeeded(_ error: Error) {
        if case APIError.signedOut = error { _ = message(for: error) }
    }
}
