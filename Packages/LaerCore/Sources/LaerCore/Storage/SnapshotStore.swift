import Foundation

/// How much of a collection the last successful fetch covered.
public enum Coverage: String, Codable, Sendable {
    case complete
    case recentWindow
    case incomplete
}

/// The on-disk envelope for one cached collection.
public struct Snapshot<Record: Codable & Sendable>: Codable, Sendable {
    public var schemaVersion: Int
    public var accountKey: String
    public var collectionKey: String
    public var records: [Record]
    public var lastSuccess: Date
    public var coverage: Coverage
    public var checkpoint: String?
    /// The record type's own format version when it was saved. Nil before the type had one.
    /// A mismatch keeps the records readable, so the caller can show them and refetch.
    public var recordVersion: Int?
    /// True when the snapshot was invalidated (for example, the profile time zone changed mid-commit)
    /// and must be reread before being treated as fresh.
    public var isStale: Bool? = nil
}

/// Cached collections for one account. Only successful fetches are saved, so a failed refresh
/// never replaces what is on disk.
public actor SnapshotStore {
    public static let schemaVersion = 1

    public nonisolated let accountDirectory: URL
    private let accountKey: String
    private let directory: URL
    private var index: SearchDatabase?
    private var indexCleanup: Task<Void, Error>?
    private(set) var isRetired = false
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(rootDirectory: URL, accountKey: String) {
        self.accountKey = accountKey
        self.accountDirectory = AccountDirectory.url(root: rootDirectory, accountKey: accountKey)
        self.directory = accountDirectory
            .appendingPathComponent("Snapshots", isDirectory: true)
    }

    public func searchDatabase() throws -> SearchDatabase {
        guard indexCleanup == nil, !isRetired else { throw SearchDatabaseError.unavailable }
        if let index { return index }
        let opened = try SearchDatabase(url: directory.appendingPathComponent("search.sqlite"))
        index = opened
        return opened
    }

    private func searchMarkers(courseIds: [Int]) -> [URL] {
        [fileURL(for: "search-coverage")] + courseIds.map { fileURL(for: "search-folders-\($0)") }
    }

    /// A new index cannot resume a previous index's folder walks, even unfinished ones.
    public func clearSearchMarkers(courseIds: [Int]) throws {
        guard indexCleanup == nil, !isRetired else { throw SearchDatabaseError.unavailable }
        for url in searchMarkers(courseIds: courseIds) where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Clears the derived search index and its crawl markers. Source snapshots remain readable.
    public func removeSearchIndex(courseIds: [Int]) async throws {
        guard indexCleanup == nil, !isRetired else { throw SearchDatabaseError.unavailable }
        let databaseFiles = ["search.sqlite", "search.sqlite-journal", "search.sqlite-wal", "search.sqlite-shm"]
        let paths = databaseFiles.map { directory.appendingPathComponent($0) } + searchMarkers(courseIds: courseIds)
        try await closeIndexAndRemove(paths)
    }

    private func closeIndexAndRemove(_ paths: [URL]) async throws {
        let cleanup = Task {
            defer { indexCleanup = nil }
            try await index?.close()
            index = nil
            for url in paths where FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
        indexCleanup = cleanup
        try await cleanup.value
    }

    /// Replaces the collection atomically. If encoding or writing fails, the previous snapshot,
    /// including its checkpoint, stays in place.
    public func save<R: Codable & Sendable>(
        _ records: [R], collection: String, coverage: Coverage, checkpoint: String?, at date: Date,
        recordVersion: Int? = nil
    ) throws {
        try write(Snapshot(
            schemaVersion: Self.schemaVersion, accountKey: accountKey, collectionKey: collection,
            records: records, lastSuccess: date, coverage: coverage, checkpoint: checkpoint,
            recordVersion: recordVersion))
    }

    /// Marks the saved copy of `collection` due for a fresh read while keeping its records readable offline.
    public func markDue<R>(_ collection: SnapshotCollection<R>) {
        guard !isRetired, var snapshot = load(R.self, collection: collection.key) else { return }
        snapshot.isStale = true
        try? write(snapshot)
    }

    private func write<R>(_ snapshot: Snapshot<R>) throws {
        guard !isRetired else { throw CancellationError() }
        let data = try encoder.encode(snapshot)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL(for: snapshot.collectionKey), options: .atomic)
    }

    /// Returns nil for a missing, corrupt, foreign or outdated snapshot. The caller refetches.
    public func load<R: Codable & Sendable>(_ type: R.Type, collection: String) -> Snapshot<R>? {
        guard let data = try? Data(contentsOf: fileURL(for: collection)),
              var snapshot = try? decoder.decode(Snapshot<R>.self, from: data),
              snapshot.schemaVersion == Self.schemaVersion,
              snapshot.accountKey == accountKey,
              snapshot.collectionKey == collection
        else { return nil }
        // Remove signed HTML from older records in memory as well as on disk.
        if let pages = snapshot.records as? [PageContent] {
            let sanitized = pages.map { page in
                var copy = page
                copy.contentBlocks = page.contentBlocks?.map(\.snapshotBlock)
                return copy
            }
            if let records = sanitized as? [R] { snapshot.records = records }
            if !isRetired, sanitized != pages || pages.contains(where: { page in
                page.contentBlocks?.contains { block in
                    block.files?.contains { $0.url != $0.snapshotURL } == true
                } == true
            }) {
                try? write(snapshot)
            }
        }
        return snapshot
    }

    /// Closes this account's index while keeping the offline data for the next session.
    public func retire() async throws {
        isRetired = true
        while let indexCleanup { _ = try? await indexCleanup.value }
        try await closeIndexAndRemove([])
    }

    /// Deletes every cached collection for this account. Downloads live elsewhere.
    /// Retiring the store prevents old tasks from recreating snapshots or reopening the database.
    public func removeAllMetadata(retire: Bool = false) async throws {
        if retire { isRetired = true }
        while let indexCleanup { _ = try? await indexCleanup.value }
        try await closeIndexAndRemove([directory])
    }

    func fileURL(for collection: String) -> URL {
        directory.appendingPathComponent(StableHash.hex("collection:" + collection, length: 32) + ".json")
    }
}
