import Foundation
import LaerCore

/// What one read of a collection leaves on screen.
enum CollectionRead<Record: Sendable>: Sendable {
    /// The read is saved: show these records.
    case loaded(CollectionSnapshot<Record>)
    /// The saved copy stays and is not current. Also a partial read where a complete copy is saved.
    case failed(String)
    /// Keep what shows: the account has left or the read was cancelled.
    case unchanged
}

/// Reads from itslearning for one account and saves what comes back in its own store. Once the account has left, no
/// request goes out with the next one's sign-in and nothing late is saved or shown.
@MainActor
final class AccountReads {
    let store: SnapshotStore
    /// Has the sign-in to read with.
    private weak var model: AppModel?
    private(set) var isClosed = false

    init(store: SnapshotStore, model: AppModel) {
        self.store = store
        self.model = model
    }

    func close() { isClosed = true }

    /// Signed in, so a read can go out.
    var isReady: Bool {
        guard !isClosed, case .ready = model?.authState else { return false }
        return true
    }

    /// For what goes on after a read: the account is still here, and whoever asked still waits.
    var isCurrent: Bool { !isClosed && !Task.isCancelled }

    /// The zone set in the person's profile. See `AppModel.profileTimeZone`.
    var timeZone: TimeZone? { model?.profileTimeZone }

    func fetch<T: Sendable>(
        key: String, usesProfileTimeZone: Bool = false, _ work: @escaping @Sendable (ItslearningClient) async throws -> T
    ) async throws -> T {
        try await inSession { try await $0.fetch(key: key, usesProfileTimeZone: usesProfileTimeZone, work) }
    }

    func fetch<Record>(_ collection: SnapshotCollection<Record>) async throws -> PagedResult<Record> {
        try await inSession { try await $0.fetch(collection) }
    }

    /// One user action, sent once. See `AppModel.write`.
    func write<T: Sendable>(_ work: @escaping @Sendable (ItslearningWriter) async throws -> T) async throws -> T {
        try await inSession { try await $0.write(work) }
    }

    /// The account stays while its person signs in again. What fails for the session that is over, such as its 401,
    /// says nothing about the new one.
    private func inSession<T: Sendable>(_ send: (AppModel) async throws -> T) async throws -> T {
        guard !isClosed, let model else { throw CancellationError() }
        let session = CollectionSession(model)
        do {
            return try await send(model)
        } catch {
            guard session.matches(model) else { throw CancellationError() }
            throw error
        }
    }

    func message(for error: Error) -> String { model?.message(for: error) ?? "" }

    /// Reads once through the coordinator and applies the collection's snapshot rules.
    /// Search can index partial rows while saving only complete source reads.
    func readAndCommit<Record>(
        _ collection: SnapshotCollection<Record>, savePartial: Bool = true, shown: () -> [Record] = { [] }
    ) async throws -> (result: PagedResult<Record>, snapshot: CollectionSnapshot<Record>?) {
        while true {
            let result = try await fetch(collection)
            guard isCurrent else { throw RefreshError.staleGeneration }
            let zone = timeZone
            guard savePartial || result.isComplete else { return (result, nil) }
            let saved = await store.commit(result, to: collection, at: Date(), shown: shown())
            guard !isClosed else { throw RefreshError.staleGeneration }
            if collection.usesProfileTimeZone, timeZone != zone {
                await store.markDue(collection)
                continue
            }
            return (result, saved)
        }
    }

    /// Reads a collection and saves it. `shown` returns what the screen shows once the read is back, which a recent
    /// window keeps.
    func read<Record>(
        _ collection: SnapshotCollection<Record>, shown: () -> [Record] = { [] }
    ) async -> CollectionRead<Record> {
        do {
            let (result, snapshot) = try await readAndCommit(collection, shown: shown)
            guard let saved = snapshot else {
                return result.isComplete || !isCurrent ? .unchanged : .failed(AppModel.refreshFailedMessage)
            }
            return .loaded(saved)
        } catch {
            guard isCurrent, !(error is CancellationError),
                  (error as? RefreshError) != .staleGeneration else { return .unchanged }
            return .failed(message(for: error))
        }
    }
}
