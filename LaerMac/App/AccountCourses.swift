import Foundation
import LaerCore
import Observation
import SwiftUI

/// The account's courses, which of them are starred, and the colour each one keeps.
@MainActor
@Observable
final class AccountCourses {
    private(set) var all: [Course] = [] {
        didSet { assignColorSlots() }
    }
    private(set) var state = CollectionState()
    var starred: Set<Int> = [] {
        didSet { assignColorSlots() }
    }
    private(set) var colorSlots: [Int: Int] = [:]

    /// Counts the stars changed from Laer, so a list read before the latest change is told apart.
    @ObservationIgnored private var starChanges = 0
    @ObservationIgnored private var starsAreKnown = false
    /// The slots that stay, saved with the account. A course is given one when the starred courses are known.
    @ObservationIgnored private var keptColors: [Int: Int]

    private let colorsFile: URL
    private let reads: AccountReads
    /// Finds the courses as well.
    @ObservationIgnored weak var search: AccountSearch?

    init(folder: URL, reads: AccountReads) {
        self.reads = reads
        colorsFile = folder.appending(path: "course-colors.json")
        keptColors = (try? Data(contentsOf: colorsFile)).flatMap { try? JSONDecoder().decode([Int: Int].self, from: $0) } ?? [:]
    }

    /// Shows the copies saved on this Mac when the account was opened.
    func show(_ courses: CollectionSnapshot<Course>?, starred saved: CollectionSnapshot<StoredId>?) {
        if let courses {
            all = courses.records
            state = CollectionState(courses)
        }
        if let saved { setStarred(saved.records) }
    }

    /// Starred courses are the active ones. With none starred, every course counts as active.
    var active: [Course] {
        guard !starred.isEmpty else { return all }
        return all.filter { starred.contains($0.courseId) }
    }

    var archived: [Course] {
        guard !starred.isEmpty else { return [] }
        return all.filter { !starred.contains($0.courseId) }
    }

    func refresh() async {
        guard reads.isReady, state.phase != .loading, !Task.isCancelled else { return }
        state.phase = .loading
        defer { if state.phase == .loading { state.phase = .idle } }
        switch await reads.read(.courses) {
        case .loaded(let saved):
            all = saved.records
            state = CollectionState(saved)
            await search?.indexGroup("courses", hits: saved.records.map(AccountSearch.courseHit), complete: !saved.isIncomplete)
            if !saved.isIncomplete, !Task.isCancelled { await search?.retainCourses(Set(saved.records.map(\.courseId))) }
        case .failed(let message): state.phase = .failed(message)
        case .unchanged: break
        }
    }

    // MARK: - Stars

    func refreshStarred() async {
        let collection = SnapshotCollection<StoredId>.starred
        // A read begun before a change may not know it, so one begun after never joins it and it never replaces the list.
        let change = starChanges
        do {
            let result = try await reads.fetch(key: "\(collection.readKey)-\(change)") { try await collection.read($0) }
            guard reads.isCurrent, change == starChanges, result.isComplete,
                  let saved = await reads.store.commit(result, to: collection, at: Date()),
                  reads.isCurrent, change == starChanges else { return }
            setStarred(saved.records)
        } catch {
            // The saved list stays. Courses still show, grouped as they were.
        }
    }

    /// Throws when the site did not confirm the change, so the place that asked for it can say so.
    func toggleActive(_ course: Course, animation: Animation? = nil) async throws {
        let id = course.courseId
        do {
            try await reads.write { try await $0.toggleFavorite(courseId: id) }
            guard reads.isCurrent else { return }
            starChanges += 1
            keepColors()
            NewHomeInput.animate(animation) {
                if starred.contains(id) { starred.remove(id) } else { starred.insert(id) }
            }
            await refreshStarred()
            search?.indexNewCourses()
        } catch {
            guard reads.isCurrent, reads.isReady else { return }
            // Says over the window that the session has ended.
            if case APIError.signedOut = error { _ = reads.message(for: error) }
            throw error
        }
    }

    private func setStarred(_ ids: [StoredId]) {
        starred = Set(ids.map(\.value))
        keepColors()
    }

    // MARK: - Colours

    /// From here on a course keeps its colour, whatever is starred.
    private func keepColors() {
        starsAreKnown = true
        assignColorSlots()
    }

    private func assignColorSlots() {
        let ids = Set(all.map(\.courseId))
        let active = starred.isEmpty ? ids : ids.intersection(starred)
        let new = ids.subtracting(keptColors.keys)
        // Active courses choose first. By ID, so the order the site lists them in does not matter.
        let ordered = new.intersection(active).sorted() + new.subtracting(active).sorted()
        var slots = keptColors
        var uses = Array(repeating: 0, count: NewUITokens(scheme: .light).coursePalette.count)
        for id in active { if let slot = slots[id], uses.indices.contains(slot) { uses[slot] += 1 } }
        for id in ordered {
            // The hue the fewest active courses have.
            let slot = uses.indices.min { (uses[$0], $0) < (uses[$1], $1) } ?? 0
            slots[id] = slot
            uses[slot] += 1
        }
        if slots != colorSlots { colorSlots = slots }
        guard starsAreKnown, slots != keptColors else { return }
        keptColors = slots
        guard !reads.isClosed else { return }
        try? FileManager.default.createDirectory(at: colorsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(slots).write(to: colorsFile, options: .atomic)
    }
}
