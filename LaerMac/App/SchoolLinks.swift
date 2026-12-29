import Foundation
import LaerCore
import Observation
import OSLog
import PDFKit

/// A link the person added, opened in their browser. Nothing about it is built in, so any
/// institution's exam, mail or sign-in sites fit.
struct StudyLink: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var address: String
    /// An SF Symbol name the person picked. Nil means the guess from title and address.
    var symbol: String?

    var icon: String { symbol ?? Symbol.linkIcon(title: title, address: address) }

    var url: URL? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)"),
              url.scheme == "https" || url.scheme == "http", url.host != nil else { return nil }
        return url
    }
}

/// Where an active course appears in the exam plan PDF.
struct ExamPlanMatch: Hashable, Identifiable, Sendable {
    var courseId: Int
    var courseTitle: String
    /// Zero-based.
    var pages: [Int]
    var id: Int { courseId }
}

struct ExamPlanState: Equatable {
    enum Phase: Equatable { case idle, loading, failed(String) }
    var phase: Phase = .idle
    var fileURL: URL?
    var fetchedAt: Date?
    var matches: [ExamPlanMatch] = []
    /// The pages are being searched, so no match yet says nothing.
    var isMatching = false
    /// The courses `matches` was looked up for; nil before the first look.
    fileprivate var matchedCourses: [CourseTitle]?

    init(phase: Phase = .idle, fileURL: URL? = nil, fetchedAt: Date? = nil, matches: [ExamPlanMatch] = []) {
        self.phase = phase
        self.fileURL = fileURL
        self.fetchedAt = fetchedAt
        self.matches = matches
    }
}

private struct CourseTitle: Equatable, Sendable {
    var id: Int
    var title: String
}

/// The links an account keeps on Home and in the menu bar, such as exam or mail sites, and the exam plan it follows.
/// Both are kept in the account's own folder.
@MainActor
@Observable
final class SchoolLinks {
    private struct Saved: Codable {
        var links: [StudyLink] = []
        var examPlanAddress: String?
    }

    static let fileName = "school-links.json"
    static let examPlanName = "ExamPlan.pdf"

    var links: [StudyLink] { didSet { if links != oldValue { save() } } }
    /// A PDF address the person entered, such as their programme's published exam plan.
    var examPlanAddress: String? { didSet { if examPlanAddress != oldValue { save() } } }
    var examPlan = ExamPlanState()
    let examPlanFile: URL

    @ObservationIgnored private let file: URL
    /// The file is there and could not be read, or is damaged and could not be moved aside: it is not written over.
    @ObservationIgnored private var isFileBlocked = false
    @ObservationIgnored private var examPlanTask: Task<Void, Never>?
    @ObservationIgnored private var examPlanGeneration = 0

    init(folder: URL) {
        file = folder.appending(path: Self.fileName)
        examPlanFile = folder.appending(path: Self.examPlanName)
        var saved = Saved()
        if FileManager.default.fileExists(atPath: file.path) {
            if let data = try? Data(contentsOf: file) {
                do { saved = try JSONDecoder().decode(Saved.self, from: data) } catch {
                    isFileBlocked = (try? FileManager.default.setDamagedAside(file)) == nil
                }
            } else {
                isFileBlocked = true
            }
        }
        links = saved.links
        examPlanAddress = saved.examPlanAddress
    }

    private func save() {
        do {
            guard !isFileBlocked else { throw CocoaError(.fileReadUnknown) }
            try Self.write(Saved(links: links, examPlanAddress: examPlanAddress), to: file)
        } catch {
            Logger(subsystem: "app.laer.Laer", category: "school-links").error("could not save the school links")
        }
    }

    private static func write(_ saved: Saved, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(saved).write(to: file, options: .atomic)
    }

    // MARK: - From earlier versions

    /// Up to version 0.1.14 the Mac had one set of links and one exam plan, which whoever signed in next saw as well.
    /// They go to the account that had them: the one signed in when Laer was updated, or else the one used last. That
    /// is settled once, before anyone new has kept anything here, so theirs wait if somebody else signs in first.
    static func adopt(for folder: URL, wasSignedIn: Bool, root: URL, in defaults: UserDefaults) {
        let links = defaults.data(forKey: oldLinksKey)
        let address = defaults.string(forKey: oldAddressKey)
        let oldPlan = root.appending(path: examPlanName)
        let hasPlan = FileManager.default.fileExists(atPath: oldPlan.path)
        guard links != nil || address != nil || hasPlan else { return }
        let owner = defaults.string(forKey: ownerKey)
            ?? (wasSignedIn ? nil : lastUsedFolder(root: root)) ?? folder.lastPathComponent
        defaults.set(owner, forKey: ownerKey)
        guard owner == folder.lastPathComponent else { return }

        let file = folder.appending(path: fileName)
        do {
            if links != nil || address != nil {
                // An earlier try may have failed, and the person has kept links here since.
                var saved = Saved()
                if FileManager.default.fileExists(atPath: file.path) {
                    saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))
                }
                let old = links.flatMap { try? JSONDecoder().decode([StudyLink].self, from: $0) } ?? []
                saved.links += old.filter { link in !saved.links.contains { $0.id == link.id || $0.address == link.address } }
                saved.examPlanAddress = saved.examPlanAddress ?? address
                try write(saved, to: file)
                // Gone before the plan is moved: a link removed while that waits must not come back.
                for key in [oldLinksKey, oldAddressKey] { defaults.removeObject(forKey: key) }
            }
            let plan = folder.appending(path: examPlanName)
            if hasPlan, !FileManager.default.fileExists(atPath: plan.path) {
                try FileManager.default.moveItem(at: oldPlan, to: plan)
            }
        } catch {
            // What could not be brought over stays where it was, for the next launch.
            Logger(subsystem: "app.laer.Laer", category: "school-links").error("could not bring over the school links")
            return
        }
        defaults.removeObject(forKey: ownerKey)
    }

    static let oldLinksKey = "studyLinks"
    static let oldAddressKey = "examPlanAddress"
    static let ownerKey = "studyLinksOwner"

    private static func lastUsedFolder(root: URL) -> String? {
        let accounts = root.appending(path: "Accounts", directoryHint: .isDirectory)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        func changed(_ url: URL) -> Date { (try? url.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast }
        func contents(_ url: URL) -> [URL] {
            (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))) ?? []
        }
        return contents(accounts)
            .filter { $0.lastPathComponent.count == 32 && $0.lastPathComponent.allSatisfy(\.isHexDigit) }
            .map { folder in
                let inside = contents(folder) + contents(folder.appending(path: "Snapshots"))
                return (folder.lastPathComponent, inside.map(changed).max() ?? changed(folder))
            }
            .max { $0.1 < $1.1 }?.0
    }

    // MARK: - Exam plan

    /// Follows another exam plan, or none.
    func setExamPlan(address: String, using model: AppModel) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        examPlanAddress = trimmed.isEmpty ? nil : trimmed
        stop()
        examPlan = ExamPlanState()
        try? FileManager.default.removeItem(at: examPlanFile)
        if !trimmed.isEmpty { Task { await loadExamPlan(using: model, force: true) } }
    }

    func stop() {
        examPlanGeneration += 1
        examPlanTask?.cancel()
        examPlanTask = nil
        if examPlan.phase == .loading { examPlan.phase = .idle }
        examPlan.isMatching = false
    }

    /// Shows the saved copy at once and fetches a new one at most every twelve hours.
    /// A failed fetch keeps the saved copy.
    func loadExamPlan(using model: AppModel, force: Bool = false) async {
        guard case .ready = model.authState, !Task.isCancelled,
              let address = examPlanAddress else { return }
        guard let url = StudyLink(title: "", address: address).url else {
            examPlan.phase = .failed("The exam plan’s address isn’t a web address.")
            return
        }
        if !force, let examPlanTask {
            await examPlanTask.value
            return
        }
        stop()
        let generation = examPlanGeneration
        let task = Task { await fetchExamPlan(url: url, using: model, force: force, generation: generation) }
        examPlanTask = task
        await task.value
        if examPlanTask == task { examPlanTask = nil }
    }

    private func fetchExamPlan(url: URL, using model: AppModel, force: Bool, generation: Int) async {
        let file = examPlanFile
        // Also false once the account has left: nothing of it is written then.
        func isCurrent() -> Bool { generation == examPlanGeneration && !Task.isCancelled }
        guard isCurrent() else { return }
        if examPlan.fileURL == nil, FileManager.default.fileExists(atPath: file.path) {
            examPlan.fileURL = file
            examPlan.fetchedAt = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
        // Courses can arrive or be starred after the saved plan was read, also while it is being read.
        func matchCourses() async -> Bool {
            while examPlan.fileURL != nil, examPlan.matchedCourses != Self.courses(of: model) {
                let courses = Self.courses(of: model)
                examPlan.isMatching = true
                let matches = await matchExamPlan(file, courses: courses)
                guard isCurrent() else { return false }
                examPlan.matches = matches
                examPlan.matchedCourses = courses
            }
            examPlan.isMatching = false
            return true
        }
        guard await matchCourses() else { return }
        if !force, let last = examPlan.fetchedAt, Date().timeIntervalSince(last) < 12 * 60 * 60 { return }
        examPlan.phase = .loading
        do {
            guard !LiveCopy.isOn else { throw URLError(.notConnectedToInternet) }
            let (data, response) = try await URLSession.shared.data(from: url)
            guard isCurrent() else { return }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw APIError.unexpectedStatus(0) }
            // A reply cut off on the way still starts as a PDF. One that shows no page never replaces the saved plan.
            let (hasPages, isNew) = await Task.detached(priority: .utility) {
                (data.starts(with: Array("%PDF".utf8)) && (PDFDocument(data: data)?.pageCount ?? 0) > 0,
                 (try? Data(contentsOf: file)) != data)
            }.value
            guard isCurrent() else { return }
            guard hasPages else { throw APIError.notJSON }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            if isNew { model.examPlanReplaced() }
            examPlan.fileURL = file
            examPlan.fetchedAt = Date()
            examPlan.matches = []
            examPlan.matchedCourses = nil
            guard await matchCourses() else { return }
            examPlan.phase = .idle
        } catch {
            guard isCurrent() else { return }
            Logger(subsystem: "app.laer.Laer", category: "exam-plan").notice("fetch failed: \(String(describing: type(of: error)), privacy: .public)")
            examPlan.phase = .failed(examPlan.fileURL == nil ? "The exam plan couldn't be fetched." : "Showing the saved copy. The update failed.")
            _ = await matchCourses()
        }
    }

    private static func courses(of model: AppModel) -> [CourseTitle] {
        (model.account?.courses.active ?? []).map { CourseTitle(id: $0.courseId, title: $0.shortTitle) }
    }

    /// Finds the pages that name each course, off the main thread.
    private func matchExamPlan(_ file: URL, courses titles: [CourseTitle]) async -> [ExamPlanMatch] {
        let task = Task.detached(priority: .utility) { () -> [ExamPlanMatch] in
            guard !Task.isCancelled, let document = PDFDocument(url: file) else { return [] }
            var pages: [String] = []
            for index in 0..<document.pageCount {
                guard !Task.isCancelled else { return [] }
                pages.append(Self.squeezed(document.page(at: index)?.string ?? ""))
            }
            return titles.compactMap { course in
                let needle = Self.squeezed(course.title)
                guard !Task.isCancelled, needle.count >= 4 else { return nil }
                let hits = pages.indices.filter { pages[$0].contains(needle) }
                return hits.isEmpty ? nil : ExamPlanMatch(courseId: course.id, courseTitle: course.title, pages: hits)
            }
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private nonisolated static func squeezed(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
