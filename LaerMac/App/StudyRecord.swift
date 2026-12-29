import Foundation
import LaerCore
import Observation

/// What one account's student opened, read and planned, kept in the account's own folder. See `StudyLog`.
@MainActor
@Observable
final class StudyRecord {
    /// Not observed: every page turned in the reader changes it, and Home beside the reader has no use for that.
    @ObservationIgnored var log = StudyLog()
    /// The course the student chose on Home in the exams, and when; Laer chooses until then.
    var coursePick: (courseId: Int, at: Date)?
    private(set) var saveFailed = false
    /// The files opened, which no longer count as new on Home.
    private(set) var openedMaterial: Set<String> = []
    /// The same ids, oldest first, so the saved list can keep only the newest.
    @ObservationIgnored private(set) var openedMaterialOrder: [String] = []

    let file: URL
    let openedMaterialFile: URL
    private let files: AccountFiles
    /// The file is there and could not be read, or is damaged and could not be moved aside: it is not written over.
    @ObservationIgnored private var isFileBlocked = false
    /// The save still waiting.
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    /// The account has left. The same person may be back already, and the file is then the next object's to write.
    @ObservationIgnored private var isPutAway = false

    init(folder: URL, files: AccountFiles) {
        self.files = files
        file = folder.appending(path: "study.json")
        openedMaterialFile = folder.appending(path: "home.opened-material.json")
        let opened = (try? Data(contentsOf: openedMaterialFile)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        openedMaterialOrder = Array(opened.suffix(Self.openedMaterialLimit))
        openedMaterial = Set(openedMaterialOrder)
        load()
    }

    /// When each course's exam is, as the student set it.
    var examDays: [Int: StudyLog.Day] {
        get {
            access(keyPath: \.examDays)
            return log.examDays
        }
        set { withMutation(keyPath: \.examDays) { log.examDays = newValue } }
    }

    /// Every open Laer knows of, oldest first: the log, and the recent files from before it was kept.
    var opens: [RecentFile] {
        let logged = Set(log.opens.map(\.id))
        return files.recent.filter { !logged.contains($0.id) }.sorted { $0.openedAt < $1.openedAt } + log.opens
    }

    func load() {
        isFileBlocked = false
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        guard let data = try? Data(contentsOf: file) else {
            isFileBlocked = true
            return
        }
        var isRecovered = false
        if let saved = try? JSONDecoder().decode(StudyLog.self, from: data) {
            log = saved
        } else {
            log = StudyLog.salvaged(from: data)
            isRecovered = (try? FileManager.default.setDamagedAside(file)) != nil
            isFileBlocked = !isRecovered
        }
        examDays = log.examDays
        if isRecovered { save() }
    }

    // MARK: - What the student did

    func opened(_ resource: Resource) {
        recordOpenedMaterial(resource)
        log.opened(resource, at: Date())
        save()
    }

    /// The page on screen, kept so Home can take the student back to it.
    func readPage(_ id: String, page: Int, of pageCount: Int) {
        guard pageCount > 0, files.saved[id] != nil else { return }
        log.read(id, page: page, of: pageCount, at: Date())
        save(after: .seconds(1))
    }

    static let openedMaterialLimit = 500

    func recordOpenedMaterial(_ resource: Resource) {
        guard !isPutAway, openedMaterial.insert(resource.id).inserted else { return }
        openedMaterialOrder.append(resource.id)
        if openedMaterialOrder.count > Self.openedMaterialLimit {
            let dropped = openedMaterialOrder.prefix(openedMaterialOrder.count - Self.openedMaterialLimit)
            openedMaterialOrder.removeFirst(dropped.count)
            openedMaterial.subtract(dropped)
        }
        try? FileManager.default.createDirectory(at: openedMaterialFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(openedMaterialOrder).write(to: openedMaterialFile, options: .atomic)
    }

    func setExamDay(_ date: Date?, courseId: Int, calendar: Calendar) {
        examDays[courseId] = date.map { StudyLog.Day($0, calendar: calendar) }
        save()
    }

    /// A date that could not be removed from the file comes back, so it never looks gone when it is not.
    func removeExamDay(courseId: Int) {
        let day = examDays[courseId]
        examDays[courseId] = nil
        save()
        flush()
        guard saveFailed else { return }
        examDays[courseId] = day
        save()
    }

    // MARK: - Saving

    /// Turning pages asks many times a second, so those saves wait for the last one.
    func save(after delay: Duration = .zero) {
        guard !isPutAway else { return }
        pendingSave?.cancel()
        pendingSave = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            if !Task.isCancelled { flush() }
        }
    }

    /// Writes what is still waiting, at once: Laer is quitting or left, or the account is about to change. What could
    /// not be written goes on waiting for the next save, and the exam date's popover says so.
    func flush() {
        guard !isPutAway, let save = pendingSave else { return }
        save.cancel()
        do {
            guard !isFileBlocked else { throw CocoaError(.fileReadUnknown) }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(log).write(to: file, options: .atomic)
            pendingSave = nil
            if saveFailed { saveFailed = false }
        } catch {
            saveFailed = true
        }
    }

    func putAway() {
        flush()
        isPutAway = true
    }
}

extension FileManager {
    /// Moves a damaged file aside, kept beside the new one rather than written over, as is any set aside before it.
    func setDamagedAside(_ file: URL) throws {
        let name = file.deletingPathExtension()
        var aside = name.appendingPathExtension("unreadable.json")
        if fileExists(atPath: aside.path) { aside = name.appendingPathExtension("unreadable-\(UUID().uuidString).json") }
        try moveItem(at: file, to: aside)
    }
}
