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

extension AppModel {
    static let openTabsFile = "open-tabs.json"

    /// Brings back the tabs open when Laer was last left. Only a file still on this Mac comes back, so nothing is
    /// downloaded, and only the one in front is read before it is chosen. When Laer did not survive bringing one back
    /// last time, none is in front. `assets` is nil when the saved files could not be listed.
    func restoreOpenTabs(assets: [LocalAsset]?, store: DownloadStore) {
        openTabsURL = accountFile(Self.openTabsFile)
        openTabsOnDisk = nil
        openTabsAreUnlisted = assets == nil
        guard let assets, let url = openTabsURL, let data = try? Data(contentsOf: url),
              let saved = OpenTabs(data: data) else { return }
        openTabsOnDisk = saved
        let wanted = Set(saved.tabs.map(\.id))
        var files = assets.reduce(into: [String: URL]()) { files, asset in
            if wanted.contains(asset.id) { files[asset.id] = store.fileURLIfPresent(for: asset) }
        }
        if wanted.contains(Self.examPlanTabID), FileManager.default.fileExists(atPath: examPlanFile.path) {
            files[Self.examPlanTabID] = examPlanFile
        }
        let kept = OpenTabs.keep(saved.tabs, front: saved.isOpening == true ? nil : saved.front) { files[$0.id] != nil }
        openTabsAreOpening = kept.front != nil
        showRestoredTabs(kept.items.map {
            ViewerItem(id: $0.id, title: $0.title, fileURL: files[$0.id], startPage: pageStopped(in: $0.id), courseId: $0.courseId)
        }, front: kept.front)
        navigation.tabsRestored()
        // On disk before the file is drawn, which happens after this returns.
        flushOpenTabs()
        guard openTabsAreOpening else { return }
        openTabsSettle = Task { [weak self, openTabsSettleDelay] in
            try? await Task.sleep(for: openTabsSettleDelay)
            if !Task.isCancelled { self?.settleOpenTabs() }
        }
    }

    /// One action can change the tabs several times, so the save waits for its end.
    func openTabsChanged() {
        guard openTabsURL != nil, openTabsSave == nil else { return }
        openTabsSave = Task { flushOpenTabs() }
    }

    /// Writes the tabs as they are now, unless the file already says so.
    func flushOpenTabs() {
        openTabsSave?.cancel()
        openTabsSave = nil
        guard let url = openTabsURL else { return }
        var tabs = OpenTabs(viewerTabs, frontID: viewerItem?.id)
        if openTabsAreOpening { tabs.isOpening = true }
        // Nothing came back because nothing could be looked up. The file waits for the next launch or the next tab.
        if openTabsAreUnlisted, tabs.tabs.isEmpty { return }
        openTabsAreUnlisted = false
        guard tabs != openTabsOnDisk else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(tabs).write(to: url, options: .atomic)
            openTabsOnDisk = tabs
        } catch {
            Logger(subsystem: "app.laer.Laer", category: "tabs").error("could not save the open tabs")
        }
    }

    /// Laer has run on with the file it brought back, or is quitting as it should: the file is safe to show again.
    func settleOpenTabs() {
        openTabsSettle?.cancel()
        openTabsSettle = nil
        openTabsAreOpening = false
        flushOpenTabs()
    }

    /// The account leaves the screen. Its tabs stay in its folder, for when the same person signs in again.
    func putOpenTabsAway() {
        settleOpenTabs()
        openTabsURL = nil
        openTabsOnDisk = nil
        openTabsAreUnlisted = false
    }

    /// Removes the tabs kept for every account but `key`: someone signed out, or another person signed in. False when a
    /// file could not be removed.
    @discardableResult
    func forgetOpenTabs(besides key: String? = nil) -> Bool {
        if key == nil { putOpenTabsAway() }
        let accounts = localDataRoot.appending(path: "Accounts", directoryHint: .isDirectory)
        let kept = key.map { AccountDirectory.url(root: localDataRoot, accountKey: $0).lastPathComponent }
        var removed = true
        for folder in (try? FileManager.default.contentsOfDirectory(atPath: accounts.path)) ?? [] where folder != kept {
            let file = accounts.appending(path: folder).appending(path: Self.openTabsFile)
            do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {} catch {
                if FileManager.default.fileExists(atPath: file.path) { removed = false }
            }
        }
        return removed
    }
}
