import Foundation
import LaerCore
import OSLog

/// Files fetched before they are asked for, once the person turns that on (decision 0020): the coming lectures' files,
/// kept within a quota, and the links of files on screen (`LinkLookahead`).
extension AppModel {
    func setFetchesAhead(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.fetchesAheadKey)
        if !enabled {
            stopFetchingAhead()
        } else if case .ready = authState {
            Task { await saveUpcomingReadings() }
        }
    }

    /// Settings turned this off: nothing more is looked up or saved ahead.
    func stopFetchingAhead() {
        links.stop()
        readingPrefetch?.cancel()
        readingPrefetch = nil
    }

    func needsLinkLookup(_ resource: Resource) -> Bool {
        guard fetchesAhead, case .ready = authState, savedAssets[resource.id] == nil,
              canFetchAhead(resource.id), let session = webSession else { return false }
        return FileAcquirer.canResolveAhead(resource, in: session)
    }

    /// Nothing says the file can't be saved. One that is already on its way, failed before or opens on the website is
    /// left alone; one whose fetch was stopped, or whose copy made room for another, is not.
    private func canFetchAhead(_ key: String) -> Bool {
        switch downloadStates[key] {
        case nil, .idle: true
        case .downloading, .failed, .websiteOnly: false
        }
    }

    /// After a refresh, the next lessons' readings are saved and their Office files converted,
    /// so they open at once. See decision 0020.
    func saveUpcomingReadings() async {
        guard fetchesAhead, case .ready = authState, readingPrefetch == nil else { return }
        let task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.prefetchReadings()
        }
        readingPrefetch = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if readingPrefetch == task { readingPrefetch = nil }
    }

    private static let lecturesFetchedAhead = 6

    private func filesFetchedAhead(for lecture: UpcomingLecture) -> [Resource] {
        lecture.readings.prefix(8).filter { $0.isResource != false }
            .map { Resource(planElement: $0, courseId: lecture.course.courseId) }
    }

    /// Saves the coming lectures' files one at a time, skipping ones that failed before, that the
    /// person deleted or whose save they stopped.
    /// Saved Office files are converted too, so they show as pages without waiting.
    private func prefetchReadings() async {
        guard let downloads else { return }
        await enforcePrefetchQuota(store: downloads)
        for lecture in upcomingLectures(limit: Self.lecturesFetchedAhead) {
            for resource in filesFetchedAhead(for: lecture) {
                guard !Task.isCancelled, downloads === self.downloads, fetchesAhead else { return }
                guard FileAcquirer.canAttempt(resource) else { continue }
                if savedAssets[resource.id] == nil {
                    guard hasRoomToFetchAhead, canFetchAhead(resource.id), !removedFiles.contains(resource.id),
                          !stoppedFileSaves.contains(resource.id) else { continue }
                    await download(resource, isAutoPrefetched: true)
                    await enforcePrefetchQuota(store: downloads)
                }
                await convertAhead(resource)
            }
            // Readings saved earlier get a brief too; ones saved just now are already queued.
            guard !Task.isCancelled, downloads === self.downloads else { return }
            scheduleBrief(for: lecture.plan, courseId: lecture.course.courseId)
        }
    }

    private func convertAhead(_ resource: Resource) async {
        guard savedAssets[resource.id] != nil, !office.failed.contains(resource.id),
              let source = await savedFileURL(for: resource),
              OfficeConversions.converts(source), office.pdf(for: resource.id, source: source) == nil else { return }
        _ = try? await office.convert(source, id: resource.id)
    }

    /// Makes room for files fetched ahead by letting go of the ones no coming lecture needs. Lectures come soonest
    /// first. When their files fill the quota the later ones wait, rather than push out the ones needed next and be
    /// fetched again at every launch.
    func enforcePrefetchQuota(store: DownloadStore, maxBytes: UInt64 = AppModel.prefetchQuota) async {
        guard store === downloads else { return }
        let kept = Set(upcomingLectures(limit: Self.lecturesFetchedAhead).flatMap(filesFetchedAhead).map(\.id))
        do {
            let evicted = try await store.evictAutoPrefetchedIfNeeded(maxBytes: maxBytes, keeping: kept)
            guard store === downloads else { return }
            if !evicted.isEmpty { savedStorageRevision += 1 }
            for key in evicted {
                guard let asset = savedAssets[key], asset.isAutoPrefetched, store.fileURLIfPresent(for: asset) == nil else { continue }
                await forgetSavedCopy(key)
                guard store === downloads else { return }
            }
        } catch {
            Logger(subsystem: "app.laer.Laer", category: "downloads").error("prefetch quota cleanup failed")
        }
    }

    static let prefetchQuota: UInt64 = 300 * 1024 * 1024

    /// A full quota still has room: the file that goes over it pushes out one no coming lecture needs.
    var hasRoomToFetchAhead: Bool {
        savedAssets.values.reduce(0) { $0 + ($1.isAutoPrefetched ? UInt64(max(0, $1.byteCount)) : 0) } <= Self.prefetchQuota
    }
}
