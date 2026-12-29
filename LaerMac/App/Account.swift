import Foundation
import LaerCore
import Observation

/// Where one account's data is kept on this Mac. Reading it needs no main actor, so a launch can start before the
/// window is up.
struct AccountStorage: Sendable {
    struct Cache: Sendable {
        let courses: CollectionSnapshot<Course>?
        let tasks: CollectionSnapshot<StudyTask>?
        let starred: CollectionSnapshot<StoredId>?
        let assets: [LocalAsset]
        /// The saved files are there but could not be listed.
        let assetsAreUnlisted: Bool
    }

    /// Names the account's folder and its preferences.
    let key: String
    let folder: URL
    let snapshots: SnapshotStore
    let downloads: DownloadStore
    let briefs: GeneratedBriefStore

    init(root: URL, site: Site, person: Person) {
        key = "\(site.customerId)-\(person.personId)"
        folder = AccountDirectory.url(root: root, accountKey: key)
        snapshots = SnapshotStore(rootDirectory: root, accountKey: key)
        downloads = DownloadStore(rootDirectory: root, accountKey: key, mayRename: { OfficeConversions.isOnlyCopyOpen })
        briefs = GeneratedBriefStore(rootDirectory: root, accountKey: key)
    }

    func loadCache() async -> Cache {
        async let assets = downloads.allAssets()
        let courses = await snapshots.saved(.courses)
        let tasks = await snapshots.saved(.tasks)
        let starred = await snapshots.saved(.starred)
        let listed = await assets
        return await Cache(courses: courses, tasks: tasks, starred: starred, assets: listed,
                           assetsAreUnlisted: downloads.listWasUnreadable)
    }
}

/// The account on this Mac now. Made at sign-in and dropped when someone signs out or another person signs in, so what
/// it holds needs no clearing, and a late answer to one account has no way to the next. See decision 0044.
@MainActor
@Observable
final class Account {
    /// As the site last described them.
    var person: Person
    let key: String
    let folder: URL
    let snapshots: SnapshotStore
    let briefs: GeneratedBriefStore
    let reads: AccountReads
    let courses: AccountCourses
    let people: PeopleColors
    let content: CourseContent
    let tasks: AccountTasks
    let files: AccountFiles
    let study: StudyRecord
    let tabs: SavedTabs
    let school: SchoolLinks
    let search: AccountSearch
    let drafts: AccountDrafts

    init(person: Person, storage: AccountStorage, model: AppModel) {
        self.person = person
        key = storage.key
        folder = storage.folder
        snapshots = storage.snapshots
        briefs = storage.briefs
        tabs = SavedTabs(folder: storage.folder, reader: model.reader)
        school = SchoolLinks(folder: storage.folder)
        drafts = AccountDrafts(folder: storage.folder)
        reads = AccountReads(store: storage.snapshots, model: model)
        courses = AccountCourses(folder: storage.folder, reads: reads)
        people = PeopleColors(folder: storage.folder, reads: reads)
        content = CourseContent(reads: reads, courses: courses)
        tasks = AccountTasks(folder: storage.folder, reads: reads)
        files = AccountFiles(folder: storage.folder, store: storage.downloads, content: content, model: model)
        study = StudyRecord(folder: storage.folder, files: files)
        search = AccountSearch(reads: reads, files: files, content: content, tasks: tasks)
        files.search = search
        courses.search = search
        content.search = search
        tasks.search = search
    }

    /// Stops what is under way for the account, which may still stay: a sign-in that is cancelled leaves it as it was.
    func stopWork() {
        school.stop()
        content.stopWork()
        search.stopWork()
        files.stopWork()
    }

    /// Takes the account off the screen: its tabs, unsent text and study record are saved, and nothing late from its search or files
    /// shows any more.
    func putAway() {
        tabs.putAway()
        drafts.putAway()
        study.putAway()
        reads.close()
        search.close()
        files.close()
    }

    /// Ends the account's work and closes its stores; `removingData` also deletes what they keep. Wait for it before
    /// another account's stores open. False when something could not be closed or deleted.
    @discardableResult
    func close(removingData: Bool = false) async -> Bool {
        stopWork()
        search.close()
        guard removingData else {
            await files.store.retire()
            return (try? await snapshots.retire()) != nil
        }
        var removed = true
        do { try await snapshots.removeAllMetadata(retire: true) } catch { removed = false }
        do { try await files.store.removeAllDownloadedFiles(retire: true) } catch { removed = false }
        do { try await briefs.removeAll() } catch { removed = false }
        return removed
    }
}
