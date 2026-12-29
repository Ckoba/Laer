import Foundation

extension AppModel {
    /// The menu opened: plans refresh if stale, and the shown readings are saved ahead so they open at once.
    func menuBarOpened() {
        guard case .ready = authState else { return }
        let session = CollectionSession(self)
        Task(priority: .userInitiated) {
            await account?.content.loadActivePlans()
            if session.isCurrent(self) { await account?.files.saveUpcomingReadings() }
        }
    }
}
