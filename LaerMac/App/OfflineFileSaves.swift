import Foundation
import LaerCore
import Observation

struct OfflineFileScope: Hashable, Codable, Sendable {
    let courseId: Int
    var folderId: Int?

    var saveTitle: String {
        folderId == nil ? String(localized: "Save course") : String(localized: "Save folder")
    }
}

struct OfflineFilePlan {
    let scope: OfflineFileScope
    let session: CollectionSession
    let files: [Resource]
    let skipped: Int
    /// Folders, posts or plans that could not be read in full, so files of theirs may be missing here. One the
    /// student may not open on the site either does not count: nothing in it is theirs to save.
    var unread = 0
    /// The posts whose files it looked through.
    var posts: [Int] = []
    var downloadCount = 0
    var knownBytes: Int64 = 0
    var unknownSizes = 0
    var existingBytes: Int64 = 0

    init(scope: OfflineFileScope, session: CollectionSession, candidates: [Resource], canSave: (Resource) -> Bool) {
        self.scope = scope
        self.session = session
        var seen: Set<String> = []
        let unique = candidates.filter { !$0.isFolder && ($0.elementId <= 0 || seen.insert($0.id).inserted) }
        files = unique.filter { $0.elementId > 0 && canSave($0) }
        skipped = unique.count - files.count
    }

    mutating func addDownload(size: Int64?) {
        downloadCount += 1
        if let size, size >= 0 {
            let (total, overflow) = knownBytes.addingReportingOverflow(size)
            if overflow { unknownSizes += 1 } else { knownBytes = total }
        } else {
            unknownSizes += 1
        }
    }

    var totalSize: String? {
        let (bytes, overflow) = knownBytes.addingReportingOverflow(existingBytes)
        return overflow ? nil : describedSize(bytes)
    }

    /// "41 files · 28 KB", the size left out when nothing about it is known.
    var filesLine: String {
        let count = fileCountLabel(files.count)
        return totalSize.map { "\(count) · \($0)" } ?? count
    }

    /// "39 to download · 1.2 MB", the size left out when none of the downloads has a known size.
    var downloadLine: String {
        let count = String(localized: "\(downloadCount.formatted()) to download")
        return describedSize(knownBytes).map { "\(count) · \($0)" } ?? count
    }

    private func describedSize(_ bytes: Int64) -> String? {
        if unknownSizes == 0 { return SavedFileStorage.size(bytes) }
        if bytes == 0 { return nil }
        let size = SavedFileStorage.size(bytes)
        return String(localized: "\(size) plus \(unknownSizes.formatted()) of unknown size")
    }
}

@MainActor
@Observable
final class OfflineFileSaves {
    struct Progress: Equatable {
        let scope: OfflineFileScope
        let total: Int
    }

    struct Record: Codable, Identifiable, Sendable {
        var id: OfflineFileScope
        var keys: [String]
        /// See `OfflineFilePlan.unread`. Absent from records saved before it was counted.
        var unread: Int?
        /// The posts whose files the save looked through. Absent from records saved before they were kept.
        var posts: [Int]?

        func isReady(with copies: [LocalAsset]) -> Bool {
            !keys.isEmpty && (unread ?? 0) == 0 && keys.count == copies.count && copies.allSatisfy { !$0.isAutoPrefetched }
        }
    }

    private(set) var progress: Progress?
    /// Explicit (non-auto-prefetched) copies in `progress?.scope` verified on disk while a save is running.
    /// Kept separate from `progress` so controls that only check `progress != nil` do not redraw on every file.
    private(set) var progressSavedCount = 0
    private(set) var incomplete: Set<OfflineFileScope> = []
    private var records: [OfflineFileScope: Record] = [:]
    /// The posts with files saved on this Mac for each course, and those of their files read so far.
    private var posts: [Int: (ids: Set<Int>, files: [Resource])] = [:]
    @ObservationIgnored private var transfer: Task<Void, Never>?
    @ObservationIgnored private var counting: Task<Void, Never>?

    func record(for scope: OfflineFileScope) -> Record? { records[scope] }

    func savedCopies(for scope: OfflineFileScope, using model: AppModel) -> [LocalAsset] {
        guard let record = records[scope], let store = model.downloads else { return [] }
        let assets = record.keys.compactMap { key in
            NewCourseRenders.note(.offlineCopyCheck)
            return model.savedAssets[key]
        }
        return store.copiesOnDisk(assets)
    }

    func restore(courseId: Int, using model: AppModel) async {
        let session = CollectionSession(model)
        guard let store = session.store else { return }
        let cached = await store.load(Record.self, collection: Self.key(courseId))
        guard session.isCurrent(model) else { return }
        for record in cached?.records ?? [] where records[record.id] == nil {
            records[record.id] = record
        }
        // What was posted since the save is told from the listings, which may not be in memory yet.
        for scope in records.keys where scope.courseId == courseId {
            await model.restoreListings(courseId: courseId, from: [scope.folderId])
        }
        guard records[OfflineFileScope(courseId: courseId)] != nil else { return }
        let posts = await store.savedPostFiles(courseId: courseId)
        if session.isCurrent(model) { self.posts[courseId] = posts }
    }

    /// Whether the course now lists a file that it did not when `scope` was saved.
    func hasNewFiles(in scope: OfflineFileScope, using model: AppModel) -> Bool {
        guard let record = records[scope] else { return false }
        let known = Set(record.keys)
        if scope.folderId == nil, let posts = posts[scope.courseId] {
            // A post that came after the save has files nobody has looked at yet.
            if let seen = record.posts, !posts.ids.isSubset(of: seen) { return true }
            if posts.files.contains(where: { !known.contains($0.id) && model.canSaveOffline($0) }) { return true }
        }
        return model.knownFiles(in: scope).contains { !known.contains($0.id) && model.canSaveOffline($0) }
    }

    private static func key(_ courseId: Int) -> String { "offline-files-\(courseId)" }

    /// The confirmation starts exactly one pass. Each file uses the usual validated download path.
    @discardableResult
    func start(_ plan: OfflineFilePlan, using model: AppModel) -> Task<Void, Never>? {
        guard transfer == nil, !plan.files.isEmpty, case .ready = model.authState,
              plan.session.isCurrent(model), let store = model.downloads else { return nil }
        let scope = plan.scope
        let session = CollectionSession(model)
        let keys = plan.files.map(\.id)
        let record = Record(id: scope, keys: keys, unread: plan.unread, posts: plan.posts)
        records[scope] = record
        incomplete.remove(scope)
        progressSavedCount = savedCopies(for: scope, using: model).count { !$0.isAutoPrefetched }
        progress = Progress(scope: scope, total: keys.count)
        let counting = Task { await countSavedFiles(keys, using: model, store: store) }
        self.counting = counting
        let task = Task {
            defer {
                counting.cancel()
                if session.matches(model) {
                    self.counting = nil
                    self.progress = nil
                    self.progressSavedCount = 0
                    self.transfer = nil
                }
            }
            for file in plan.files {
                guard session.isCurrent(model), store === model.downloads else { break }
                await model.download(file)
            }
            guard session.matches(model), store === model.downloads else { return }
            if !Task.isCancelled, !record.isReady(with: self.savedCopies(for: scope, using: model)) {
                self.incomplete.insert(scope)
            }
            let courseRecords = self.records.values.filter { $0.id.courseId == scope.courseId }
            try? await session.store?.save(courseRecords, collection: Self.key(scope.courseId),
                                          coverage: .complete, checkpoint: nil, at: Date())
        }
        transfer = task
        return task
    }

    static let countInterval = Duration.milliseconds(250)

    /// Counts afresh when the saved files change, whether by this save or elsewhere in Laer: away from the main thread,
    /// at most four times a second however fast files arrive, and not at all while a download stalls.
    private func countSavedFiles(_ keys: [String], using model: AppModel, store: DownloadStore) async {
        let (stream, change) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        var changes = stream.makeAsyncIterator()
        repeat {
            NewCourseRenders.note(.offlineCount)
            let assets = withObservationTracking {
                keys.compactMap { model.savedAssets[$0] }.filter { !$0.isAutoPrefetched }
            } onChange: { change.yield() }
            let count = await Task.detached(priority: .utility) {
                store.copiesOnDisk(assets).count
            }.value
            guard !Task.isCancelled else { return }
            if progressSavedCount != count { progressSavedCount = count }
            try? await Task.sleep(for: Self.countInterval)
        } while await changes.next() != nil
    }

    func stop(_ scope: OfflineFileScope) {
        if progress?.scope == scope { transfer?.cancel() }
    }

    func reset() {
        transfer?.cancel()
        transfer = nil
        counting?.cancel()
        counting = nil
        progress = nil
        progressSavedCount = 0
        records = [:]
        posts = [:]
        incomplete = []
    }
}

private enum OfflineReadError: Error { case nothingRead }

extension AppModel {
    func prepareOfflineFiles(_ scope: OfflineFileScope) async throws -> OfflineFilePlan {
        let session = CollectionSession(self)
        let courseId = scope.courseId
        var candidates: [Resource] = []
        var linkedFiles: [Resource] = []
        var websiteOnly: Set<String> = []
        var posts: [Int] = []
        var folders: [Int?] = [scope.folderId]
        var unread = 0
        var closed = 0
        /// One folder or post that cannot be read costs its own files, never the rest of the course.
        func read<Record>(_ collection: SnapshotCollection<Record>) async throws -> [Record] {
            do {
                let (result, _) = try await readAndCommit(collection, session: session, savePartial: false)
                if result.isComplete { return result.items }
                unread += 1
                return result.items
            } catch let error as APIError where error == .forbidden || error == .notFound {
                closed += 1
                return []
            } catch let error as APIError where error.isAboutOneRead {
                unread += 1
                return await session.store?.saved(collection)?.records ?? []
            }
        }
        if scope.folderId == nil {
            let plans = try await read(.plans(courseId: courseId))
            for element in plans.flatMap({ $0.elements ?? [] }) {
                let resource = Resource(planElement: element, courseId: courseId)
                if resource.isFolder { folders.append(resource.elementId) }
                else {
                    if element.isResource == false { websiteOnly.insert(resource.id) }
                    linkedFiles.append(resource)
                }
            }

            let updates = try await read(.bulletins(courseId: courseId))
            for post in updates where (post.resourcesCount ?? 0) > 0 {
                posts.append(post.id)
                let attachments = try await read(.bulletinElements(bulletinId: post.id))
                linkedFiles += attachments.map { $0.courseResource(courseId: courseId) }
            }
        }
        var seen: Set<Int?> = []
        var index = 0
        while index < folders.count {
            let folder = folders[index]
            index += 1
            guard seen.insert(folder).inserted else { continue }
            let listing = try await read(.folder(courseId: courseId, folderId: folder))
            for var resource in listing {
                resource.courseId = courseId
                if resource.isFolder { folders.append(resource.elementId) }
                else {
                    websiteOnly.remove(resource.id)
                    candidates.append(resource)
                }
            }
        }

        guard session.isCurrent(self) else { throw CancellationError() }
        var plan = OfflineFilePlan(scope: scope, session: session, candidates: candidates + linkedFiles) {
            !websiteOnly.contains($0.id) && canSaveOffline($0)
        }
        // With nothing to save, what could not be read is the whole answer.
        guard unread + closed == 0 || !plan.files.isEmpty else { throw OfflineReadError.nothingRead }
        plan.unread = unread
        plan.posts = posts
        for file in plan.files {
            guard session.isCurrent(self) else { throw CancellationError() }
            if let asset = savedAssets[file.id], downloads?.fileURLIfPresent(for: asset) != nil {
                plan.existingBytes += max(0, asset.byteCount)
            } else {
                plan.addDownload(size: await estimateDownloadSize(file))
            }
        }
        guard session.isCurrent(self) else { throw CancellationError() }
        return plan
    }

    /// The files of `scope` in the listings and plans now in memory: what a save of it would find, without asking the site.
    fileprivate func knownFiles(in scope: OfflineFileScope) -> [Resource] {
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
            for var resource in resources[Self.folderKey(courseId: scope.courseId, folderId: folder)] ?? [] {
                resource.courseId = scope.courseId
                if resource.isFolder { folders.append(resource.elementId) } else { files.append(resource) }
            }
        }
        return files.filter { $0.elementId > 0 }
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
            folders += (resources[Self.folderKey(courseId: courseId, folderId: folder)] ?? [])
                .filter { $0.isFolder && isWanted($0) }.map(\.elementId)
        }
    }
}

private extension SnapshotStore {
    /// The course's saved posts that have files, and the files of those opened or saved before.
    func savedPostFiles(courseId: Int) -> (ids: Set<Int>, files: [Resource]) {
        let ids = (saved(.bulletins(courseId: courseId))?.records ?? []).filter { ($0.resourcesCount ?? 0) > 0 }.map(\.id)
        let files = ids.flatMap { saved(.bulletinElements(bulletinId: $0))?.records ?? [] }
        return (Set(ids), files.map { $0.courseResource(courseId: courseId) })
    }
}

extension APIError {
    /// Says nothing about other reads, unlike being signed out, offline or slowed down.
    var isAboutOneRead: Bool {
        switch self {
        case .forbidden, .notFound, .server, .unexpectedStatus, .notJSON, .schema: true
        case .signedOut, .throttled, .offline: false
        }
    }
}
