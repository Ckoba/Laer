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

    /// What the files still to download weigh, or nil when none of their sizes is known, so the line
    /// says only how many there are instead of "Size unavailable".
    var downloadSize: String? { describedSize(knownBytes) }

    var totalSize: String? {
        let (bytes, overflow) = knownBytes.addingReportingOverflow(existingBytes)
        return overflow ? nil : describedSize(bytes)
    }

    /// "41 files · 28 KB", the size left out when nothing about it is known.
    var filesLine: String {
        let count = files.count == 1 ? String(localized: "1 file") : String(localized: "\(files.count.formatted()) files")
        return totalSize.map { "\(count) · \($0)" } ?? count
    }

    /// "39 to download · 1.2 MB", the size left out when none of the downloads has a known size.
    var downloadLine: String {
        let count = String(localized: "\(downloadCount.formatted()) to download")
        return downloadSize.map { "\(count) · \($0)" } ?? count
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

        func isReady(with copies: [LocalAsset]) -> Bool {
            !keys.isEmpty && keys.count == copies.count && copies.allSatisfy { !$0.isAutoPrefetched }
        }
    }

    private(set) var progress: Progress?
    private(set) var incomplete: Set<OfflineFileScope> = []
    private var records: [OfflineFileScope: Record] = [:]
    @ObservationIgnored private var transfer: Task<Void, Never>?

    func record(for scope: OfflineFileScope) -> Record? { records[scope] }

    func savedCopies(for scope: OfflineFileScope, using model: AppModel) -> [LocalAsset] {
        guard let record = records[scope], let store = model.downloads else { return [] }
        return record.keys.compactMap { key in
            guard let asset = model.savedAssets[key], store.fileURLIfPresent(for: asset) != nil else { return nil }
            return asset
        }
    }

    func restore(courseId: Int, using model: AppModel) async {
        let session = CollectionSession(model)
        guard let store = session.store else { return }
        let cached = await store.load(Record.self, collection: Self.key(courseId))
        guard session.isCurrent(model) else { return }
        for record in cached?.records ?? [] where records[record.id] == nil {
            records[record.id] = record
        }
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
        let record = Record(id: scope, keys: keys)
        records[scope] = record
        incomplete.remove(scope)
        progress = Progress(scope: scope, total: keys.count)
        let task = Task {
            defer {
                if session.matches(model) {
                    self.progress = nil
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

    func stop(_ scope: OfflineFileScope) {
        if progress?.scope == scope { transfer?.cancel() }
    }

    func reset() {
        transfer?.cancel()
        transfer = nil
        progress = nil
        records = [:]
        incomplete = []
    }
}

private enum OfflineReadError: Error { case incomplete }

extension AppModel {
    func prepareOfflineFiles(_ scope: OfflineFileScope) async throws -> OfflineFilePlan {
        let session = CollectionSession(self)
        let courseId = scope.courseId
        var candidates: [Resource] = []
        var linkedFiles: [Resource] = []
        var websiteOnly: Set<String> = []
        var folders: [Int?] = [scope.folderId]
        if scope.folderId == nil {
            let plans = try await completeOfflineRead(.plans(courseId: courseId), session: session)
            for element in plans.flatMap({ $0.elements ?? [] }) {
                let resource = Resource(planElement: element, courseId: courseId)
                if resource.isFolder { folders.append(resource.elementId) }
                else {
                    if element.isResource == false { websiteOnly.insert(resource.id) }
                    linkedFiles.append(resource)
                }
            }

            let updates = try await completeOfflineRead(.bulletins(courseId: courseId), session: session)
            for post in updates where (post.resourcesCount ?? 0) > 0 {
                let attachments = try await completeOfflineRead(.bulletinElements(bulletinId: post.id), session: session)
                linkedFiles += attachments.map { $0.courseResource(courseId: courseId) }
            }
        }
        var seen: Set<Int?> = []
        var index = 0
        while index < folders.count {
            let folder = folders[index]
            index += 1
            guard seen.insert(folder).inserted else { continue }
            let listing = try await completeOfflineRead(.folder(courseId: courseId, folderId: folder), session: session)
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

    private func completeOfflineRead<Record>(_ collection: SnapshotCollection<Record>, session: CollectionSession) async throws -> [Record] {
        let (result, _) = try await readAndCommit(collection, session: session, savePartial: false)
        guard result.isComplete else { throw OfflineReadError.incomplete }
        return result.items
    }
}
