import Foundation
import LaerCore
import OSLog

/// Files fetched before they are asked for, once the person turns that on (decision 0020): the coming lectures' files,
/// kept within a quota, and the links of files on screen (`LinkLookahead`).
extension AccountFiles {
    /// Settings turned this off: nothing more is looked up or saved ahead.
    func stopFetchingAhead() {
        links.stop()
        readingPrefetch?.cancel()
        readingPrefetch = nil
    }

    func needsLinkLookup(_ resource: Resource) -> Bool {
        guard let model, model.fetchesAhead, case .ready = model.authState, saved[resource.id] == nil,
              canFetchAhead(resource.id), let session = model.webSession else { return false }
        return FileAcquirer.canResolveAhead(resource, in: session)
    }

    /// Nothing says the file can't be saved. One that is already on its way, failed before or opens on the website is
    /// left alone; one whose fetch was stopped, or whose copy made room for another, is not.
    private func canFetchAhead(_ key: String) -> Bool {
        switch states[key] {
        case nil, .idle: true
        case .downloading, .failed, .websiteOnly: false
        }
    }

    /// After a refresh, the next lessons' readings are saved and their Office files converted,
    /// so they open at once. See decision 0020.
    func saveUpcomingReadings() async {
        guard model?.fetchesAhead == true, case .ready = model?.authState, readingPrefetch == nil else { return }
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
        guard let model else { return }
        await enforcePrefetchQuota()
        for lecture in content.upcomingLectures(limit: Self.lecturesFetchedAhead) {
            for resource in filesFetchedAhead(for: lecture) {
                guard !Task.isCancelled, !isClosed, model.fetchesAhead else { return }
                guard FileAcquirer.canAttempt(resource) else { continue }
                if saved[resource.id] == nil {
                    guard hasRoomToFetchAhead, canFetchAhead(resource.id), !removedFiles.contains(resource.id),
                          !stoppedFileSaves.contains(resource.id) else { continue }
                    await download(resource, isAutoPrefetched: true)
                    await enforcePrefetchQuota()
                }
                await convertAhead(resource)
            }
            // Readings saved earlier get a brief too; ones saved just now are already queued.
            guard !Task.isCancelled, !isClosed else { return }
            model.scheduleBrief(for: lecture.plan, courseId: lecture.course.courseId)
        }
    }

    private func convertAhead(_ resource: Resource) async {
        guard let office = model?.office, saved[resource.id] != nil, !office.failed.contains(resource.id),
              let source = await savedFileURL(for: resource),
              OfficeConversions.converts(source), office.pdf(for: resource.id, source: source) == nil else { return }
        _ = try? await office.convert(source, id: resource.id)
    }

    /// Makes room for files fetched ahead by letting go of the ones no coming lecture needs. Lectures come soonest
    /// first. When their files fill the quota the later ones wait, rather than push out the ones needed next and be
    /// fetched again at every launch.
    func enforcePrefetchQuota(maxBytes: UInt64 = AccountFiles.prefetchQuota) async {
        guard !isClosed else { return }
        let kept = Set(content.upcomingLectures(limit: Self.lecturesFetchedAhead).flatMap(filesFetchedAhead).map(\.id))
        do {
            let evicted = try await store.evictAutoPrefetchedIfNeeded(maxBytes: maxBytes, keeping: kept)
            if !evicted.isEmpty { storageRevision += 1 }
            for key in evicted {
                guard let asset = saved[key], asset.isAutoPrefetched, store.fileURLIfPresent(for: asset) == nil else { continue }
                guard !isClosed else { return }
                await forgetSavedCopy(key)
            }
        } catch {
            Logger(subsystem: "app.laer.Laer", category: "downloads").error("prefetch quota cleanup failed")
        }
    }

    static let prefetchQuota: UInt64 = 300 * 1024 * 1024

    /// A full quota still has room: the file that goes over it pushes out one no coming lecture needs.
    var hasRoomToFetchAhead: Bool {
        saved.values.reduce(0) { $0 + ($1.isAutoPrefetched ? UInt64(max(0, $1.byteCount)) : 0) } <= Self.prefetchQuota
    }
}
