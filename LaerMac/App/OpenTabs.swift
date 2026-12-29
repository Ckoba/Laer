import Foundation
import LaerCore
import os

/// The tabs that come back after quitting (owner, 27 Dec 2026), kept in the account's own folder on this Mac. A tab is
/// known by its saved file; no address is ever written.
struct OpenTabs: Codable, Equatable {
    struct Tab: Codable, Equatable {
        var id: String
        var title: String
        var courseId: Int?
    }

    static let currentVersion = 1

    var version = currentVersion
    var tabs: [Tab] = []
    /// The place in `tabs` of the one in front; nil while the reader is hidden with its tabs kept.
    var front: Int?
    /// Set while the front file is being brought back at launch, and still there next time if Laer did not survive it.
    var isOpening: Bool?

    init(_ items: [ViewerItem], frontID: String?) {
        let kept = Self.keep(items, front: items.firstIndex { $0.id == frontID }) { $0.fileURL != nil }
        tabs = kept.items.map { Tab(id: $0.id, title: $0.title, courseId: $0.courseId) }
        front = kept.front
    }

    /// Nil for a file that is damaged or that another version of Laer wrote in another form.
    init?(data: Data) {
        guard let saved = try? JSONDecoder().decode(Self.self, from: data), saved.version == Self.currentVersion,
              saved.front.map(saved.tabs.indices.contains) ?? true,
              Set(saved.tabs.map(\.id)).count == saved.tabs.count else { return nil }
        self = saved
    }

    /// Leaves out what `keeps` refuses. When that is the one in front, the next one along takes its place, or the last.
    static func keep<Item>(_ items: [Item], front: Int?, where keeps: (Item) -> Bool) -> (items: [Item], front: Int?) {
        let kept = items.filter(keeps)
        guard let front, !kept.isEmpty else { return (kept, nil) }
        return (kept, min(items.prefix(front).filter(keeps).count, kept.count - 1))
    }
}

/// Keeps one account's open tabs in its folder while it is signed in, and brings them back.
@MainActor
final class SavedTabs {
    static let fileName = "open-tabs.json"

    private let url: URL
    private let reader: ReaderTabs
    /// Between `restore` and `putAway`. Before and after, what the reader shows is not this account's to save.
    private var isInUse = false
    private var onDisk: OpenTabs?
    private var save: Task<Void, Never>?
    private var settling: Task<Void, Never>?
    /// The front file was just brought back, and Laer may not survive showing it.
    private var isOpening = false
    /// The file holds tabs that could not be brought back: the saved files could not be listed, or Laer can't read what
    /// the file says, as when a newer version wrote it.
    private var holdsOthers = false

    init(folder: URL, reader: ReaderTabs) {
        url = folder.appending(path: Self.fileName)
        self.reader = reader
    }

    /// Brings back the tabs open when Laer was last left. Only a file still on this Mac comes back, so nothing is
    /// downloaded, and only the one in front is read before it is chosen. When Laer did not survive bringing one back
    /// last time, none is in front. `file` finds a tab's file, and is nil when the saved files could not be listed.
    /// Laer must run on for `settleDelay` with the file in front before that file counts as safe to show.
    func restore(
        file: ((OpenTabs.Tab) -> URL?)?, pageStopped: (String) -> Int?, settleDelay: Duration, shown: () -> Void
    ) {
        isInUse = true
        onDisk = nil
        let saved = (try? Data(contentsOf: url)).flatMap(OpenTabs.init(data:))
        holdsOthers = file == nil || (saved == nil && FileManager.default.fileExists(atPath: url.path))
        guard let file, let saved else { return }
        onDisk = saved
        let files = saved.tabs.reduce(into: [String: URL]()) { $0[$1.id] = file($1) }
        let kept = OpenTabs.keep(saved.tabs, front: saved.isOpening == true ? nil : saved.front) { files[$0.id] != nil }
        isOpening = kept.front != nil
        reader.showRestored(kept.items.map {
            ViewerItem(id: $0.id, title: $0.title, fileURL: files[$0.id], startPage: pageStopped($0.id), courseId: $0.courseId)
        }, front: kept.front)
        shown()
        // On disk before the file is drawn, which happens after this returns.
        flush()
        guard isOpening else { return }
        settling = Task { [weak self] in
            try? await Task.sleep(for: settleDelay)
            if !Task.isCancelled { self?.settle() }
        }
    }

    /// One action can change the tabs several times, so the save waits for its end.
    func changed() {
        guard isInUse, save == nil else { return }
        save = Task { flush() }
    }

    /// Writes the tabs as they are now, unless the file already says so.
    func flush() {
        save?.cancel()
        save = nil
        guard isInUse else { return }
        var tabs = OpenTabs(reader.tabs, frontID: reader.item?.id)
        if isOpening { tabs.isOpening = true }
        // The file waits for the next launch or the next tab.
        if holdsOthers, tabs.tabs.isEmpty { return }
        holdsOthers = false
        guard tabs != onDisk else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(tabs).write(to: url, options: .atomic)
            onDisk = tabs
        } catch {
            Logger(subsystem: "app.laer.Laer", category: "tabs").error("could not save the open tabs")
        }
    }

    /// Laer has run on with the file it brought back, or is quitting as it should: the file is safe to show again.
    func settle() {
        settling?.cancel()
        settling = nil
        isOpening = false
        flush()
    }

    /// The account leaves the screen. Its tabs stay in its folder, for when the same person signs in again.
    func putAway() {
        settle()
        isInUse = false
    }

    /// Removes the tabs kept for every account but the one in `folder`: someone signed out, or another person signed
    /// in. False when a file could not be removed.
    @discardableResult
    static func forget(besides folder: URL? = nil, root: URL) -> Bool {
        let accounts = root.appending(path: "Accounts", directoryHint: .isDirectory)
        var removed = true
        for name in (try? FileManager.default.contentsOfDirectory(atPath: accounts.path)) ?? []
        where name != folder?.lastPathComponent {
            let file = accounts.appending(path: name).appending(path: fileName)
            do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {} catch {
                if FileManager.default.fileExists(atPath: file.path) { removed = false }
            }
        }
        return removed
    }
}

extension AppModel {
    /// Brings back the tabs `account` left open. `assets` is nil when the saved files could not be listed.
    func restoreTabs(of account: Account, assets: [LocalAsset]?) {
        SavedTabs.forget(besides: account.folder, root: localDataRoot)
        let saved = assets.map { Dictionary($0.map { ($0.id, $0) }, uniquingKeysWith: { $1 }) }
        let file = saved.map { saved in
            { (tab: OpenTabs.Tab) -> URL? in
                let plan = account.school.examPlanFile
                if tab.id == Self.examPlanTabID, FileManager.default.fileExists(atPath: plan.path) { return plan }
                return saved[tab.id].flatMap(account.files.store.fileURLIfPresent)
            }
        }
        account.tabs.restore(file: file, pageStopped: pageStopped, settleDelay: openTabsSettleDelay) { navigation.tabsRestored() }
    }
}
