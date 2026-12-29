import Foundation
import LaerCore
import Observation
import OSLog

/// The files one account has on this Mac: the saved copies, what is being saved, and the files opened last.
/// Attachments are in `AccountFiles+Attachments`, and saving ahead of a click in `AccountFiles+FetchAhead`.
@MainActor
@Observable
final class AccountFiles {
    enum DownloadState: Equatable {
        case idle
        case downloading
        case failed(String)
        /// Not a file Laer can save; the row opens it on the website instead.
        case websiteOnly
    }

    /// The saved copies by the file's key. Message attachments are saved too, but not listed here.
    let saved = FileValues<LocalAsset>()
    let states = FileValues<DownloadState>()
    /// Files opened in the viewer, newest first, for the New tab page.
    var recent: [RecentFile] = []
    /// The saves someone asked for, which they can stop.
    let saving = FileValues<Task<Void, Never>>()
    /// Changes with what is on disk, so its size is counted again.
    var storageRevision = 0
    /// The folders and courses saved for use offline.
    @ObservationIgnored private(set) lazy var offline = OfflineFileSaves(files: self)
    /// Where a message's attachment opens instead, once Laer has found that it can't show it.
    let messageWebsites = FileValues<URL>()

    private struct PendingDownload {
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Void, Never>]
    }

    @ObservationIgnored private var pendingDownloads: [String: PendingDownload] = [:]
    @ObservationIgnored private var downloadsToKeep: Set<String> = []
    /// Files the person deleted since launch, which are not fetched ahead again.
    @ObservationIgnored private(set) var removedFiles: Set<String> = []
    /// Files whose save the person stopped, which are not fetched ahead until someone asks for them again.
    @ObservationIgnored private(set) var stoppedFileSaves: Set<String> = []
    @ObservationIgnored var readingPrefetch: Task<Void, Never>?
    /// Finds the links of files on screen and under the pointer before a click, while fetching ahead is on.
    @ObservationIgnored private(set) lazy var links = LinkLookahead(
        isNeeded: { [weak self] in self?.needsLinkLookup($0) ?? false },
        resolver: { [weak self] resource in
            guard let model = self?.model, let session = model.webSession, model.makeClient() != nil else { return nil }
            return {
                guard let client = try? await model.fileClient() else { return false }
                return await FileAcquirer(session: session, client: client).resolveAhead(resource)
            }
        }
    )
    /// The account has left: what still ends late shows nothing.
    @ObservationIgnored private(set) var isClosed = false

    let store: DownloadStore
    let recentFile: URL
    /// Lists the courses' files.
    let content: CourseContent
    /// Has the session to fetch with, and the reader files are shown in.
    @ObservationIgnored private(set) weak var model: AppModel?
    /// Reads the text of saved files.
    @ObservationIgnored weak var search: AccountSearch?

    init(folder: URL, store: DownloadStore, content: CourseContent, model: AppModel) {
        self.store = store
        self.content = content
        self.model = model
        recentFile = folder.appending(path: Self.recentName)
        loadRecent()
    }

    /// Shows the copies found on disk when the account was opened.
    func show(_ assets: [LocalAsset]) {
        for asset in assets where !asset.id.hasPrefix(Self.messageAttachmentPrefix) { saved[asset.id] = asset }
    }

    func stopWork() {
        stopFetchingAhead()
        for download in pendingDownloads.values { download.task.cancel() }
    }

    /// The account has left. Whoever waits for a file goes on without it, and nothing more is shown.
    func close() {
        isClosed = true
        stopWork()
        for download in pendingDownloads.values {
            for waiter in download.waiters.values { waiter.resume() }
        }
        pendingDownloads = [:]
        offline.stop()
        for save in saving.values { save.cancel() }
    }

    // MARK: - Saved copies

    func savedFileURL(for resource: Resource, keep: Bool = false) async -> URL? {
        if keep { await keepSavedAsset(resource.id) }
        let asset = await store.asset(for: resource.id)
        guard !isClosed else { return nil }
        if let asset, let url = store.fileURLIfPresent(for: asset) { return url }
        forgetMissingSavedAsset(resource.id)
        return nil
    }

    private func forgetMissingSavedAsset(_ key: String) {
        guard let asset = saved[key], store.fileURLIfPresent(for: asset) == nil else { return }
        saved[key] = nil
    }

    func keepSavedAsset(_ key: String) async {
        guard !isClosed else { return }
        do {
            try await store.markKept(resourceKey: key)
            let asset = await store.asset(for: key)
            guard saved[key] != nil else { return }
            saved[key] = asset
        } catch {
            Logger(subsystem: "app.laer.Laer", category: "downloads").error("could not keep prefetched file")
        }
    }

    func localFileURL(for key: String) -> URL? {
        guard let asset = saved[key] else { return nil }
        NewCourseRenders.note(.fileCheck)
        return store.fileURLIfPresent(for: asset)
    }

    /// Deletes a saved file. Only ever called from an explicit user action.
    func removeSavedFile(_ resource: Resource) async {
        guard let asset = saved[resource.id] else { return }
        _ = await removeSavedFiles([asset])
    }

    /// Clears the saved copies listed when the user requested removal.
    func removeSavedFiles(_ assets: [LocalAsset]) async -> Bool {
        var complete = true
        for asset in assets {
            guard !isClosed else { return false }
            do {
                guard try await store.remove(asset) else {
                    complete = false
                    continue
                }
            } catch {
                complete = false
                continue
            }
            guard !isClosed, let model else { return false }
            let key = asset.id
            if let current = saved[key], current.relativePath != asset.relativePath { continue }
            storageRevision += 1
            removedFiles.insert(key)
            if let tab = model.reader.tabs.first(where: { $0.id == key }) { model.reader.closeTab(tab) }
            await forgetSavedCopy(key)
        }
        return complete
    }

    /// A saved copy is no longer on disk: nothing in memory or in the search index speaks of it.
    func forgetSavedCopy(_ key: String) async {
        saved[key] = nil
        model?.reader.forgetClosedFile(key)
        model?.office.invalidate(key)
        await search?.forgetDocument(key)
    }

    // MARK: - Saving

    func estimateDownloadSize(_ resource: Resource) async -> Int64? {
        guard let model, model.courseFileFetch == nil, let session = model.webSession,
              let client = try? await model.fileClient() else { return nil }
        return await FileAcquirer(session: session, client: client).estimatedSize(resource)
    }

    func canSaveOffline(_ resource: Resource) -> Bool {
        let classification = FileOpen.Classification(resource)
        return classification.opensAsFile && classification.showsFileActions
            && states[resource.id] != .websiteOnly
    }

    /// The caller can stop its explicit save without cancelling someone else's open of the same file.
    func startFileSave(_ resource: Resource) {
        guard case .ready = model?.authState, canSaveOffline(resource), saving[resource.id] == nil else { return }
        saving[resource.id] = Task {
            await download(resource)
            saving[resource.id] = nil
        }
    }

    func stopFileSave(_ resource: Resource) {
        guard let save = saving[resource.id] else { return }
        stoppedFileSaves.insert(resource.id)
        save.cancel()
    }

    func download(
        _ resource: Resource, onPDFPage: FileAcquirer.PDFPageReady? = nil,
        isAutoPrefetched: Bool = false, replaceExisting: Bool = false
    ) async {
        guard case .ready = model?.authState, !isClosed, !Task.isCancelled else { return }
        let key = resource.id
        if !isAutoPrefetched { stoppedFileSaves.remove(key) }
        // Let a cancelled transfer finish unwinding before starting another for the same file.
        while let pending = pendingDownloads[key], pending.task.isCancelled {
            await pending.task.value
            guard case .ready = model?.authState, !isClosed, !Task.isCancelled else { return }
        }
        if pendingDownloads[key] == nil {
            forgetMissingSavedAsset(key)
            if !replaceExisting, saved[key] != nil {
                if !isAutoPrefetched { await keepSavedAsset(key) }
                return
            }
        }
        let caller = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                if pendingDownloads[key] != nil {
                    if !isAutoPrefetched { downloadsToKeep.insert(key) }
                    pendingDownloads[key]?.waiters[caller] = continuation
                    return
                }
                let task = Task {
                    await acquireDownload(resource, onPDFPage: onPDFPage, isAutoPrefetched: isAutoPrefetched)
                    if downloadsToKeep.contains(key) { await keepSavedAsset(key) }
                    downloadsToKeep.remove(key)
                    if let finished = pendingDownloads.removeValue(forKey: key) {
                        for waiter in finished.waiters.values { waiter.resume() }
                    }
                }
                pendingDownloads[key] = PendingDownload(task: task, waiters: [caller: continuation])
            }
        } onCancel: {
            Task { @MainActor in
                guard let waiter = self.pendingDownloads[key]?.waiters.removeValue(forKey: caller) else { return }
                if let pending = self.pendingDownloads[key], pending.waiters.isEmpty { pending.task.cancel() }
                waiter.resume()
            }
        }
    }

    private func acquireDownload(
        _ resource: Resource, onPDFPage: FileAcquirer.PDFPageReady?, isAutoPrefetched: Bool
    ) async {
        guard let model else { return }
        let key = resource.id
        let session = model.webSession
        guard let fetch = model.courseFileFetch ?? fileFetcher(for: session) else { return }
        states[key] = .downloading
        defer { if states[key] == .downloading { states[key] = .idle } }
        do {
            let asset: LocalAsset
            do {
                Perf.mark("file requested")
                let staged = try await fetch(resource, onPDFPage)
                Perf.mark("file acquired")
                defer { try? FileManager.default.removeItem(at: staged.file) }
                try Task.checkCancellation()
                guard !isClosed, session === model.webSession else { return }
                asset = try await store.commit(
                    stagedFile: staged.file, resourceKey: key, suggestedName: staged.suggestedName ?? resource.title,
                    contentType: staged.contentType, at: Date(),
                    isAutoPrefetched: isAutoPrefetched && !downloadsToKeep.contains(key), courseId: resource.courseId
                )
            }
            saved[key] = asset
            storageRevision += 1
            states[key] = .idle
            // The reader and its conversions are the next account's now.
            guard !isClosed else { return }
            // Replacing an original invalidates its converted PDF.
            model.office.invalidate(key)
            if let url = store.fileURLIfPresent(for: asset) { model.reader.savedCopyChanged(asset.id, to: url) }
            search?.queueDocument(asset, resource: resource)
            model.scheduleBrief(forReading: resource)
        } catch is CancellationError {
            return
        } catch DownloadError.notADocument, FileAcquirerError.websiteOnly {
            states[key] = .websiteOnly
        } catch {
            states[key] = .failed("The download failed.")
        }
    }

    private func fileFetcher(for session: WebSession?) -> FileOpen.Fetch? {
        guard let session, let model, model.makeClient() != nil else { return nil }
        return { resource, onPDFPage in
            let client = try await model.fileClient()
            let lookup = self.links.lookup(for: resource)
            return try await FileAcquirer(session: session, client: client, onPDFPage: onPDFPage)
                .acquire(resource, after: lookup)
        }
    }
}
