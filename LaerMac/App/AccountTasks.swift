import Foundation
import LaerCore
import Observation
import OSLog

/// The account's tasks, and when Laer first saw each of them.
@MainActor
@Observable
final class AccountTasks {
    private(set) var all: [StudyTask] = []
    private(set) var state = CollectionState()
    /// By task, for Home's activity: itslearning does not say when a task was posted.
    private(set) var firstSeen: [Int: Date] = [:]
    @ObservationIgnored private var firstSeenNeedsSave = false

    let firstSeenFile: URL
    private let reads: AccountReads
    /// Finds the tasks as well.
    @ObservationIgnored weak var search: AccountSearch?

    init(folder: URL, reads: AccountReads) {
        self.reads = reads
        firstSeenFile = folder.appending(path: "home.activity-task-first-seen.json")
        firstSeen = (try? Data(contentsOf: firstSeenFile)).flatMap { try? JSONDecoder().decode([Int: Date].self, from: $0) } ?? [:]
    }

    @ObservationIgnored private var changedWhileReading = false

    /// Shows the copy saved on this Mac when the account was opened.
    func show(_ saved: CollectionSnapshot<StudyTask>?) {
        guard let saved else { return }
        all = saved.records
        state = CollectionState(saved)
        recordFirstSeen(all.map(\.id))
    }

    func load() async {
        if state.isDue { await refresh() }
    }

    /// - Parameter afterChange: The person has just changed a task. A read already under way may have begun before that, so
    ///   another follows it.
    func refresh(afterChange: Bool = false) async {
        if afterChange, state.phase == .loading { changedWhileReading = true }
        guard reads.isReady, state.phase != .loading, !Task.isCancelled else { return }
        await read()
        while changedWhileReading, reads.isReady, !Task.isCancelled {
            changedWhileReading = false
            await read()
        }
    }

    private func read() async {
        state.phase = .loading
        defer { if state.phase == .loading { state.phase = .idle } }
        switch await reads.read(.tasks) {
        case .loaded(let saved):
            // Only a complete, non-empty read says which tasks are gone; a partial one never prunes.
            recordFirstSeen(saved.records.map(\.id), pruning: !saved.isIncomplete && !saved.records.isEmpty)
            all = saved.records
            state = CollectionState(saved)
            await search?.indexGroup("tasks", hits: saved.records.map(AccountSearch.taskHit), complete: !saved.isIncomplete)
        case .failed(let message): state.phase = .failed(message)
        case .unchanged: break
        }
    }

    func recordFirstSeen(_ ids: [Int], at time: Date = Date(), pruning: Bool = false) {
        if pruning {
            let listed = Set(ids)
            let kept = firstSeen.filter { listed.contains($0.key) }
            if kept.count != firstSeen.count {
                firstSeen = kept
                firstSeenNeedsSave = true
            }
        }
        for id in ids where firstSeen[id] == nil {
            firstSeen[id] = time
            firstSeenNeedsSave = true
        }
        guard firstSeenNeedsSave else { return }
        do {
            try FileManager.default.createDirectory(at: firstSeenFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(firstSeen).write(to: firstSeenFile, options: .atomic)
            firstSeenNeedsSave = false
        } catch {
            Logger(subsystem: "app.laer.Laer", category: "home").error("could not save task first-seen times")
        }
    }
}
