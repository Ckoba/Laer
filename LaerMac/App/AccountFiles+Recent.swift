import Foundation
import LaerCore
import OSLog

/// A file opened in the viewer, kept so the New tab page can reopen it.
struct RecentFile: Codable, Hashable, Identifiable {
    var resource: Resource
    var openedAt: Date

    var id: String { resource.id }
}

extension AccountFiles {
    /// Enough for "Show more"; older files drop off the end.
    static let recentLimit = 10
    static let recentName = "recent-files.json"

    func noteRecent(_ resource: Resource) {
        recent.removeAll { $0.id == resource.id }
        recent.insert(RecentFile(resource: resource, openedAt: Date()), at: 0)
        recent = Array(recent.prefix(Self.recentLimit))
        saveRecent()
    }

    func loadRecent() {
        recent = (try? Data(contentsOf: recentFile)).flatMap { try? JSONDecoder().decode([RecentFile].self, from: $0) } ?? []
    }

    /// Signing out removes the list from disk as well as from screen.
    func forgetRecent() {
        recent = []
        saveRecent()
    }

    private func saveRecent() {
        do {
            try FileManager.default.createDirectory(at: recentFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(recent).write(to: recentFile, options: .atomic)
        } catch {
            Logger(subsystem: "app.laer.Laer", category: "downloads").error("could not save the recent files")
        }
    }

    // MARK: - From earlier versions

    /// Up to version 0.1.14 the list was kept by the person's number alone, and another institution can have a person
    /// with the same number. So an account gets it only when no other has been on this Mac, and either way it is gone
    /// from there afterwards.
    func adoptRecent(personId: Int, isOnlyAccount: Bool, from defaults: UserDefaults) {
        let key = "recentFiles-\(personId)"
        guard let data = defaults.data(forKey: key) else { return }
        defaults.removeObject(forKey: key)
        guard isOnlyAccount, recent.isEmpty, let old = try? JSONDecoder().decode([RecentFile].self, from: data) else { return }
        recent = old
        saveRecent()
    }
}
