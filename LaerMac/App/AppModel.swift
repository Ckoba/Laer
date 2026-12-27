import AppKit
import AuthenticationServices
import Foundation
import LaerCore
import Observation
import OSLog

/// Freshness and progress for one collection. Each collection tracks its own.
struct CollectionState: Equatable {
    enum Phase: Equatable {
        case idle
        case loading
        case failed(String)
    }

    var phase: Phase = .idle
    var lastSuccess: Date?
    var isIncomplete = false
}

extension CollectionState {
    /// A collection's state once `snapshot` is on screen.
    init<Record>(_ snapshot: CollectionSnapshot<Record>) {
        self.init(lastSuccess: snapshot.lastSuccess, isIncomplete: snapshot.isIncomplete)
    }
}

/// Rows observe one entry. The few consumers that enumerate files observe the whole collection.
@MainActor
@Observable
final class FileValues<Value: Equatable> {
    @Observable
    fileprivate final class Entry {
        var value: Value?
    }

    @ObservationIgnored private var entries: [String: Entry] = [:]
    private var stored: [String: Value] = [:]

    var values: Dictionary<String, Value>.Values { stored.values }

    subscript(key: String) -> Value? {
        get { entry(for: key).value }
        set {
            let entry = entry(for: key)
            guard entry.value != newValue else { return }
            entry.value = newValue
            stored[key] = newValue
        }
    }

    private func entry(for key: String) -> Entry {
        if let entry = entries[key] { return entry }
        let entry = Entry()
        entries[key] = entry
        return entry
    }
}

private struct AccountStorage: Sendable {
    struct Cache: Sendable {
        let courses: CollectionSnapshot<Course>?
        let tasks: CollectionSnapshot<StudyTask>?
        let starred: CollectionSnapshot<StoredId>?
        let assets: [LocalAsset]
        /// The saved files are there but could not be listed.
        let assetsAreUnlisted: Bool
    }

    let snapshots: SnapshotStore
    let downloads: DownloadStore

    init(root: URL, accountKey: String) {
        snapshots = SnapshotStore(rootDirectory: root, accountKey: accountKey)
        downloads = DownloadStore(rootDirectory: root, accountKey: accountKey)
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

private struct StartupAccount {
    let person: Person
    let storage: AccountStorage
    let cache: Task<AccountStorage.Cache, Never>
}

/// UI state and user actions. Networking, storage and refresh rules live in LaerCore.
@MainActor
@Observable
final class AppModel {
    enum AuthState: Equatable {
        /// A saved institution is opening. Nothing to choose, nothing to show yet.
        case launching
        case choosingSite
        case signingIn
        case ready(Person)
    }

    enum Selection: Hashable {
        case home
        case upcoming
        case messages
        case calendar
        case updates
        case course(Int)
    }

    enum DownloadState: Equatable {
        case idle
        case downloading
        case failed(String)
        /// Not a file Laer can save; the row opens it on the website instead.
        case websiteOnly
    }

    private(set) var authState: AuthState = .choosingSite
    /// What the signed-in account's own data is kept under; nil when no one is signed in.
    var accountKey: String? {
        guard let site, case .ready(let person) = authState else { return nil }
        return Self.accountKey(site, person)
    }

    /// A file kept for the signed-in account.
    func accountFile(_ name: String) -> URL? {
        accountKey.map { AccountDirectory.url(root: localDataRoot, accountKey: $0).appending(path: name) }
    }

    private static func accountKey(_ site: Site, _ person: Person) -> String { "\(site.customerId)-\(person.personId)" }
    private(set) var site: Site?
    private(set) var webSession: WebSession?
    /// The sessions hosted-file fetches use; tests answer them with synthetic data.
    let hostedNetwork: HostedNetwork
    var siteError: String?
    var isResolvingSite = false
    /// The public institution list, read once when the picker shows, for suggestions as the person types.
    private(set) var siteList: [Site] = []
    private(set) var siteDirectoryState: NewSignInSearch.Directory = .loading
    @ObservationIgnored private var directoryLoadTask: Task<[Site], Error>?
    private(set) var sessionNotice: String?
    /// The sign-in page couldn't load, usually because there's no connection.
    private(set) var isSigningIn = false
    private(set) var isWaitingForBrowser = false
    /// A sign-in the user just finished: the sign-in field shows its check and hands off to Home.
    /// Set with the ready state, never on a launch that restores a saved session.
    private(set) var showsSignInCompletion = false
    private(set) var isEndingSession = false
    private(set) var signInStatus: String?
    var confirmsRemovingLocalData = false
    /// File > Change Institution… asks first while signed in, as Settings does (owner, 16 Dec 2026).
    var confirmsChangingInstitution = false

    /// Shared by the main window and the menu bar, including when the window is closed.
    @ObservationIgnored private(set) lazy var navigation = Navigation(model: self)
    /// Each command's keyboard shortcut: its default, or the person's choice in Settings ▸ Keyboard.
    @ObservationIgnored var shortcuts = ShortcutStore()
    var selection: Selection? { navigation.selection }
    /// The file showing in the right panel. Setting one adds its tab.
    var viewerItem: ViewerItem? {
        didSet {
            if readerIsFocused, !canFocusReader { readerIsFocused = false }
            if viewerItem?.id != oldValue?.id {
                readerFocusRequest = nil
                pairedReadingID = nil
            }
            openTabsChanged()
            guard let viewerItem else { return }
            tabChosen(viewerItem.id)
            if let index = viewerTabs.firstIndex(where: { $0.id == viewerItem.id }) {
                // The same tab, now holding the file that was on its way.
                if viewerTabs[index] != viewerItem { viewerTabs[index] = viewerItem }
            } else if let old = oldValue, old.isNewTab, !viewerItem.isNewTab,
                      let index = viewerTabs.firstIndex(where: { $0.id == old.id }) {
                // A file picked from a New tab takes that tab's place.
                viewerTabs[index] = viewerItem
            } else {
                viewerTabs.append(viewerItem)
            }
        }
    }
    private(set) var viewerTabs: [ViewerItem] = [] { didSet { openTabsChanged() } }
    /// Tabs brought back at launch and not chosen since: their files are not read yet.
    private(set) var unreadTabs: Set<String> = []
    @ObservationIgnored var openTabsURL: URL?
    @ObservationIgnored var openTabsOnDisk: OpenTabs?
    @ObservationIgnored var openTabsSave: Task<Void, Never>?
    /// How long Laer must run on with the file it brought back in front before that file counts as safe to show.
    @ObservationIgnored var openTabsSettleDelay: Duration = .seconds(5)
    @ObservationIgnored var openTabsSettle: Task<Void, Never>?
    /// The front file was just brought back, and Laer may not survive showing it.
    @ObservationIgnored var openTabsAreOpening = false
    /// The saved files could not be listed, so the tabs that belong to them are still only in the file.
    @ObservationIgnored var openTabsAreUnlisted = false

    func showRestoredTabs(_ tabs: [ViewerItem], front: Int?) {
        unreadTabs = Set(tabs.map(\.id))
        viewerTabs = tabs
        if let front { viewerItem = tabs[front] }
    }

    private func tabChosen(_ id: String) {
        if unreadTabs.contains(id) { unreadTabs.remove(id) }
    }

    /// Newest last: each close, and closing the reader puts all its tabs in one.
    private var closedTabs: [ClosedTabs] = []

    private struct ClosedTabs {
        var items: [ViewerItem]
        var index: Int
        var selectedID: String?
    }

    private func noteClosed(_ tabs: [ViewerItem], at index: Int) {
        let items = tabs.filter { $0.fileURL != nil }
        guard !items.isEmpty else { return }
        closedTabs.append(ClosedTabs(items: items, index: index, selectedID: viewerItem?.id))
        if closedTabs.count > 20 { closedTabs.removeFirst() }
    }

    func forgetClosedTabs() { closedTabs = [] }

    var canReopenClosedTab: Bool { !closedTabs.isEmpty }

    /// Brings back what was closed last, in its place and at the page reading stopped on. A file since removed from
    /// the Mac, or open again already, is passed over for the close before it.
    func reopenClosedTab() {
        while let closed = closedTabs.popLast() {
            let reopened = closed.items.compactMap { item -> ViewerItem? in
                // A newer copy may have replaced the one the tab showed.
                guard !viewerTabs.contains(where: { $0.id == item.id }), let url = localFileURL(for: item.id) ?? item.fileURL,
                      FileManager.default.fileExists(atPath: url.path) else { return nil }
                return ViewerItem(id: item.id, title: item.title, fileURL: url, startPage: pageStopped(in: item.id),
                                  courseId: item.courseId, planReadings: item.planReadings)
            }
            guard !reopened.isEmpty else { continue }
            viewerTabs.insert(contentsOf: reopened, at: min(closed.index, viewerTabs.count))
            viewerItem = reopened.first { $0.id == closed.selectedID } ?? reopened.last
            return
        }
    }
    private(set) var pairedReadingID: String?
    private(set) var readerFocusRequest: UUID?
    @ObservationIgnored private var readerFocusSession: UUID?

    var readerFocusForOpen: UUID? {
        guard selection == nil || selection == .home || selection == .updates else { return nil }
        return readerFocusSession
    }

    func setReaderFocusOnOpen(_ enabled: Bool) {
        readerFocusSession = enabled ? UUID() : nil
        readerFocusRequest = nil
    }

    func showOpenedFile(_ item: ViewerItem, focusSession: UUID?) {
        viewerItem = item
        if let focusSession, focusSession == readerFocusForOpen {
            readerFocusRequest = UUID()
        }
    }

    func showCitedReading(_ item: ViewerItem) {
        guard let source = viewerItem, source.id != item.id else { return }
        if let location = viewerTabs.firstIndex(where: { $0.id == item.id }) {
            viewerTabs[location] = item
        } else {
            viewerTabs.append(item)
        }
        tabChosen(item.id)
        pairedReadingID = item.id
    }

    func closeCitedReading() { pairedReadingID = nil }

    func takeReaderFocusRequest(_ request: UUID) -> Bool {
        guard readerFocusRequest == request else { return false }
        readerFocusRequest = nil
        return readerFocusForOpen != nil
    }

    private struct PendingFileOpen {
        var count: Int
        var previousViewerID: String?
        var replacedNewTab: ViewerItem?
    }
    @ObservationIgnored private var pendingFileOpens: [UUID: PendingFileOpen] = [:]

    func beginPendingFileOpen(_ id: UUID, replacingNewTab: Bool) {
        if pendingFileOpens[id] == nil {
            pendingFileOpens[id] = PendingFileOpen(
                count: 1,
                previousViewerID: viewerItem?.id,
                replacedNewTab: replacingNewTab && viewerItem?.isNewTab == true ? viewerItem : nil
            )
        } else {
            pendingFileOpens[id]?.count += 1
        }
    }

    /// Whether something is still bringing the bytes for the tabs opened as `id`.
    func isOpeningFile(_ id: UUID) -> Bool { pendingFileOpens[id] != nil }

    /// Removes a pending tab that never loaded bytes, restoring the viewer state that was on screen before it opened.
    func dismissPendingFileTab(_ tab: ViewerItem, openingID: UUID) {
        guard let index = viewerTabs.firstIndex(where: { $0.id == tab.id }) else { return }
        guard viewerItem?.id == tab.id else {
            viewerTabs.remove(at: index)
            return
        }
        let pending = pendingFileOpens[openingID]
        if let replacedNewTab = pending?.replacedNewTab, !viewerTabs.contains(where: \.isNewTab) {
            viewerTabs[index] = replacedNewTab
            viewerItem = replacedNewTab
            return
        }
        viewerTabs.remove(at: index)
        guard let pending else {
            if viewerTabs.isEmpty { closeViewer() } else { viewerItem = viewerTabs[min(index, viewerTabs.count - 1)] }
            return
        }
        if pending.previousViewerID == nil {
            viewerItem = nil
            viewerIsFull = false
        } else if let previous = viewerTabs.first(where: { $0.id == pending.previousViewerID }) {
            viewerItem = previous
        } else if viewerTabs.isEmpty {
            closeViewer()
        } else {
            viewerItem = viewerTabs[min(index, viewerTabs.count - 1)]
        }
    }

    func finishPendingFileOpen(_ id: UUID, cancelled: Bool) {
        guard let pending = pendingFileOpens[id] else { return }
        if pending.count > 1 {
            pendingFileOpens[id]?.count = pending.count - 1
            return
        }
        if cancelled, let tab = viewerTabs.first(where: { $0.openingID == id && $0.fileURL == nil }) {
            dismissPendingFileTab(tab, openingID: id)
        }
        pendingFileOpens[id] = nil
    }

    func showFirstPDFPage(_ page: Data, openingID: UUID) {
        guard let index = viewerTabs.firstIndex(where: { $0.openingID == openingID && $0.fileURL == nil }) else { return }
        var item = viewerTabs[index]
        item.firstPDFPage = page
        updateViewerTab(item)
    }

    /// Changes an open tab without selecting it if the user moved to a different file.
    func updateViewerTab(_ item: ViewerItem) {
        guard let index = viewerTabs.firstIndex(where: { $0.id == item.id }) else { return }
        if viewerItem?.id == item.id {
            viewerItem = item
        } else {
            viewerTabs[index] = item
        }
    }

    private func updateViewerAfterSaving(_ asset: LocalAsset, in store: DownloadStore) {
        guard let index = viewerTabs.firstIndex(where: { $0.id == asset.id }),
              let previousURL = viewerTabs[index].fileURL,
              let url = store.fileURLIfPresent(for: asset), url != previousURL else { return }
        var tab = viewerTabs[index]
        tab.fileURL = url
        // The replacement needs its own PDF view and must discard any preview of the old file.
        tab.openingID = nil
        tab.firstPDFPage = nil
        tab.websiteURL = nil
        updateViewerTab(tab)
    }

    var viewerWidth: CGFloat?
    /// Home's column has nothing to show (the session ended with no saved week), so beside the reader it
    /// narrows to its slim width instead of taking its share of the window. Set by Home, read by the split.
    var homeColumnIsEmpty = false
    @ObservationIgnored var readingPrefetch: Task<Void, Never>?
    /// Finds the links of files on screen and under the pointer before a click, while fetching ahead is on.
    @ObservationIgnored private(set) lazy var links = LinkLookahead(
        isNeeded: { [weak self] in self?.needsLinkLookup($0) ?? false },
        resolver: { [weak self] resource in
            guard let session = self?.webSession, let client = self?.makeClient() else { return nil }
            return { await FileAcquirer(session: session, client: client).resolveAhead(resource) }
        }
    )

    static let fetchesAheadKey = "LaerFetchFilesAhead"
    static let optionalFeaturesAskedKey = "LaerOptionalFeaturesAsked"
    /// Off until turned on in onboarding or Settings: links are found and readings saved before a click.
    var fetchesAhead: Bool { UserDefaults.standard.bool(forKey: Self.fetchesAheadKey) }
    private(set) var hasSeenOptionalFeaturesPrompt: Bool = UserDefaults.standard.bool(forKey: AppModel.optionalFeaturesAskedKey)

    /// The welcome and what's-new moments. See `Onboarding`.
    var onboarding = Onboarding()
    /// Specs drive the real decision on an isolated model with this on.
    @ObservationIgnored var showsOnboardingWithIsolatedStorage = false

    /// Shows the welcome once after the first sign-in, or the what's-new note once after an update.
    /// Fixture and UI-test runs show one only when asked (`-LaerOnboardingPreview`).
    func showOnboardingIfDue(
        usesNewUI: Bool, version: String = LaunchHistory.appVersion, launchPreview: String? = Onboarding.launchPreview
    ) {
        guard case .ready = authState, onboarding.shown == nil else { return }
        #if DEBUG
        if let preview = onboarding.takeLaunchPreview(launchPreview) {
            onboarding.show(preview, isPreview: true)
            return
        }
        #endif
        if ProcessInfo.processInfo.arguments.contains("-LaerUITestReset") { return }
        if usesIsolatedStorage, !showsOnboardingWithIsolatedStorage { return }
        if let moment = onboarding.dueMoment(version: version, usesNewUI: usesNewUI) { onboarding.show(moment) }
    }

    #if DEBUG
    /// Debug: shows the welcome and the what's-new note again, as for a new user and after an update.
    func resetOnboardingSeen() {
        hasSeenOptionalFeaturesPrompt = false
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.optionalFeaturesAskedKey)
        defaults.removeObject(forKey: LaunchHistory.earlierInstallKey)
        defaults.set(LaunchHistory.appVersion, forKey: LaunchHistory.whatsNewDueKey)
        onboarding.finish()
    }
    #endif

    /// Marks the welcome seen and applies the answers. A nil answer leaves that setting as it is, so
    /// nothing the person did not touch is changed (turning briefs off would delete the briefs).
    func dismissOptionalFeaturesPrompt(fetchAhead: Bool?, lectureBriefs: Bool?, tryNewUI: Bool = false) async {
        hasSeenOptionalFeaturesPrompt = true
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: Self.optionalFeaturesAskedKey)
        if tryNewUI { defaults.set(true, forKey: HomeInterface.preferenceKey) }
        briefs.markAsked()
        if let fetchAhead { setFetchesAhead(fetchAhead) }
        if let lectureBriefs, briefs.isAvailable {
            await setOnDeviceBriefs(lectureBriefs)
        }
    }
    /// Links the person keeps on Home and in the menu bar, such as exam or mail sites. See `AppModel+Home`.
    var studyLinks: [StudyLink] = StudyLink.saved()
    var examPlan = ExamPlanState()
    @ObservationIgnored var examPlanTask: Task<Void, Never>?
    @ObservationIgnored var examPlanGeneration = 0
    var viewerIsFull = false
    /// Counts the clicks that maximise or restore the reader, so only those animate the slide.
    /// Keyboard shortcuts and menu commands snap.
    private(set) var readerSlideCount = 0

    /// Maximises or restores the reader. A click slides it; anything else snaps.
    func setReaderFull(_ full: Bool) {
        guard viewerIsFull != full else { return }
        switch NSApp.currentEvent?.type {
        case .leftMouseDown, .leftMouseUp: readerSlideCount += 1
        default: break
        }
        viewerIsFull = full
    }
    /// Focus mode: the reader fills the window. Window state only, not kept between launches. See `AppModel+ReaderFocus`.
    var readerIsFocused = false
    /// Counts the clicks that enter or leave focus mode, so only those animate.
    var readerFocusSlideCount = 0
    /// The current focus mode slid in; see `setReaderFocused`.
    var readerFocusSlides = false
    /// Office-to-PDF conversion for the viewer, look-ahead and Lecture briefs.
    let office = OfficeConversions()
    /// Files opened in the viewer, newest first, for the New tab page. See `AppModel+NewTab`.
    var recentFiles: [RecentFile] = []
    var recentFilesPersonId: Int?
    /// Counts the stars changed from Laer, so a list read before the latest change is told apart.
    @ObservationIgnored var starChanges = 0
    var starredIds: Set<Int> = [] {
        didSet { assignCourseColorSlots() }
    }
    var searchIndex: SearchDatabase?
    var searchIndexFailed = false
    var searchCoverageIncomplete = true
    var searchRevision = 0
    @ObservationIgnored var onlineSearchAnswers = OnlineSearchAnswers()
    @ObservationIgnored var searchDocumentWorker: Task<Void, Never>?
    @ObservationIgnored var searchDocumentQueue: [String: SearchDocumentWork] = [:]
    @ObservationIgnored var searchOCRBatch: Task<DocumentOCRBatch, Error>?
    var searchOCRIsRunning = false
    var searchOCRIsClearing = false
    var searchOCRPowerPaused = ProcessInfo.processInfo.isLowPowerModeEnabled
    var searchIndexedAt: Date?
    var isIndexing = false
    private(set) var courses: [Course] = [] {
        didSet { assignCourseColorSlots() }
    }
    private(set) var courseColorSlots: [Int: Int] = [:]
    /// The slots that stay, saved with the account. A course is given one when the starred courses are known.
    @ObservationIgnored private var keptCourseColors: [Int: Int] = [:]
    @ObservationIgnored private var courseColorsURL: URL?
    @ObservationIgnored private var starsAreKnown = false
    private(set) var coursesState = CollectionState()
    private(set) var updates: [Int: [CourseUpdate]] = [:]
    private(set) var updatesState: [Int: CollectionState] = [:]
    private(set) var plans: [Int: [PlanPreview]] = [:]
    /// Counts the moments saved data is checked for age: coming back to Laer, waking the Mac, and every few minutes in
    /// front. A screen that reads its own data watches this and reads again when that is old.
    private(set) var staleChecks = 0
    private(set) var plansState: [Int: CollectionState] = [:]
    static let activePlanLoadLimit = 16
    @ObservationIgnored private var activePlansLoad: (courseIds: Set<Int>, task: Task<Void, Never>)?
    /// Courses whose plans are being read right now, by Home's batch or a course tab.
    @ObservationIgnored private var plansReadsInFlight: Set<Int> = []
    /// Callers waiting for a course's plans read that another caller started.
    @ObservationIgnored private(set) var plansReadWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]
    /// Moves a course's plans read that background work started to the foreground, once someone opens the course.
    @ObservationIgnored private var plansReadPromotions: [Int: LanePromotion] = [:]
    @ObservationIgnored private var folderReadPromotions: [String: LanePromotion] = [:]
    @ObservationIgnored private(set) var updatesReadWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]
    @ObservationIgnored private(set) var folderReadWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// A course's topics in the order itslearning lists them. Plans group under these on the Plans tab.
    private(set) var topics: [Int: [Topic]] = [:]
    private var topicsRefreshedAt: [Int: Date] = [:]
    /// Briefs made on this Mac from saved readings. See `AppModel+Briefs`.
    let briefs = LectureBriefs()
    private(set) var unreadThreadCount: Int?
    /// Counts each refresh of everything, so screens holding their own data, such as the bell, refresh with it.
    private(set) var refreshAllCount = 0
    private(set) var tasks: [StudyTask] = []
    private(set) var homeTaskFirstSeen: [Int: Date] = [:]
    var openedHomeMaterial: Set<String> = []
    /// The same ids, oldest first, so the saved list can keep only the newest.
    @ObservationIgnored var openedHomeMaterialOrder: [String] = []
    /// Not observed: every page turned in the reader changes it, and Home beside the reader has no use for that.
    @ObservationIgnored var studyLog = StudyLog()
    /// The save still waiting, and the account's file it goes to.
    @ObservationIgnored var studyLogSave: (url: URL, task: Task<Void, Never>)?
    var studyLogSaveFailed = false
    /// The course the student chose on Home in the exams, and when; Laer chooses until then.
    var studyCoursePick: (courseId: Int, at: Date)?
    @ObservationIgnored private var homeTaskFirstSeenNeedsSave = false
    private(set) var tasksState = CollectionState()
    let scheduleWeeks = ScheduleWeeks()
    private(set) var resources: [String: [Resource]] = [:]
    private(set) var resourcesState: [String: CollectionState] = [:]
    private(set) var downloadStates = FileValues<DownloadState>()
    private var messageAttachmentWebsiteURLs = FileValues<URL>()
    private(set) var submittingAssignments: Set<Int> = []
    /// Marks the latest submission by the snapshots it outdates: a read that began before it is not saved.
    @ObservationIgnored private(set) var submitMarks: [String: UUID] = [:]
    private(set) var savedAssets = FileValues<LocalAsset>()
    private(set) var fileSaves = FileValues<Task<Void, Never>>()
    var savedStorageRevision = 0
    let offlineFileSaves = OfflineFileSaves()
    private struct PendingDownload {
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Void, Never>]
    }

    @ObservationIgnored private var pendingDownloads: [String: PendingDownload] = [:]
    @ObservationIgnored private var downloadsToKeep: Set<String> = []
    /// Files the person deleted since launch, which are not fetched ahead again.
    @ObservationIgnored private(set) var removedFiles: Set<String> = []
    /// Files whose save the person stopped, which are not fetched ahead until someone asks for them again.
    @ObservationIgnored private(set) var stoppedFileSaves: Set<String> = []

    /// Each account has its own store, so a new one means another account: navigation starts again at Home.
    private(set) var snapshots: SnapshotStore? {
        didSet { if snapshots !== oldValue { navigation.resetForAccount() } }
    }
    private(set) var downloads: DownloadStore?
    private var coordinator = RefreshCoordinator()
    private var recovery: SessionRecovery?
    private var generation = 0
    private(set) var authGeneration = 0
    private var isSwitchingAccount = false
    private var isVerifyingStartup = false
    @ObservationIgnored private var startupTask: Task<Void, Never>?
    private let oauthPresentation = OAuthPresentationContext()
    @ObservationIgnored private var oauthSession: ASWebAuthenticationSession?
    @ObservationIgnored private var fileSessionTask: Task<Void, Never>?
    @ObservationIgnored private var refreshAllTask: Task<Void, Never>?
    private var bearer: BearerTransport? {
        // The limited transport holds the bearer (and its tokens); drop it with the bearer on sign-out.
        didSet { if bearer !== oldValue { limitedTransport = nil } }
    }
    private var tokenBox: TokenBox?
    private let courseFileFetch: FileOpen.Fetch?
    private let injectedTransport: (any ReadTransport)?
    /// The limited transport and the bearer it wraps (nil for an injected one, which never changes).
    @ObservationIgnored private var limitedTransport: (owner: ObjectIdentifier?, transport: RequestLimitTransport)?
    private let isolatedStorageRoot: URL?
    private let restoreInjectedSession: (@MainActor () -> Void)?
    private var pollTask: Task<Void, Never>?
    private var startupSearchTask: Task<Void, Never>?
    private var backgroundRefreshTask: Task<Void, Never>?

    /// A tunable default, not a documented service limit. Staleness is `SnapshotFreshness`.
    private let pollInterval: Duration = .seconds(5 * 60)

    static let siteKey = "selectedSite"
    static let personKey = "lastPerson"
    /// Where the signed-in person is kept for the next launch; nil for an isolated session.
    @ObservationIgnored var personDefaults: UserDefaults? = .standard

    init() {
        precondition(!LiveCopy.isBuild, "A live copy only ever runs on fixture data")
        hostedNetwork = .live
        courseFileFetch = nil
        injectedTransport = nil
        isolatedStorageRoot = nil
        restoreInjectedSession = nil
        Perf.begin()
        let defaults = UserDefaults.standard
        _ = Self.sweepTemporarySessionFolders(abandonedDownloads: true)
        let converted = OfficeConversions.defaultCacheRoot
        Task.detached(priority: .background) {
            if OfficeConversions.isOnlyCopyOpen { OfficeConversions.removeSuperseded(in: converted) }
        }
        // Tests start as a first run without touching the real saved institution.
        if defaults.bool(forKey: "LaerUITestReset") { return }
        // Before anything this launch writes, so an earlier install is told apart from a fresh one.
        LaunchHistory.record(
            version: LaunchHistory.appVersion, in: defaults,
            hasCachedData: FileManager.default.fileExists(atPath: Self.storageRoot().path)
        )
        if let data = defaults.data(forKey: Self.siteKey),
           let saved = try? JSONDecoder().decode(Site.self, from: data) {
            authState = .launching
            // The main actor may be busy opening the window. Warm the local reads now.
            let startup = Self.cachedPerson(defaults).map { person in
                let storage = AccountStorage(root: Self.storageRoot(), accountKey: Self.accountKey(saved, person))
                let cache = Task.detached(priority: .userInitiated) { await storage.loadCache() }
                return StartupAccount(person: person, storage: storage, cache: cache)
            }
            let keychain = Self.readTokens(for: saved)
            startupTask = Task { [weak self] in
                guard let self else { return }
                await self.open(site: saved, startup: startup, keychainRead: keychain)
                self.startupTask = nil
            }
        } else if let preset = defaults.string(forKey: "LaerInstitution") {
            // The Sign in pill starts the browser, in either interface.
            Task { await chooseSite(shortName: preset, startsBrowser: false) }
        }
    }

    // MARK: - Site and session

    /// Reads the public institution list for the picker. A failure leaves typing a short name working.
    func loadSiteList() async {
        guard siteList.isEmpty else { return }
        if let directoryLoadTask {
            _ = try? await directoryLoadTask.value
            return
        }
        siteDirectoryState = .loading
        let task = Task { try await SiteDirectory.app.allSites() }
        directoryLoadTask = task
        defer { directoryLoadTask = nil }
        do {
            siteList = try await task.value
            siteDirectoryState = .available
        } catch {
            siteDirectoryState = .unavailable
        }
    }

    private func saveChosen(_ site: Site) {
        if let data = try? JSONEncoder().encode(site) {
            UserDefaults.standard.set(data, forKey: Self.siteKey)
        }
    }

    func chooseSite(_ site: Site) async {
        guard !isResolvingSite else { return }
        isResolvingSite = true
        siteError = nil
        defer { isResolvingSite = false }
        saveChosen(site)
        await open(site: site)
    }

    /// Looks the text up as a short name. When no site has it, `fallback` (the top suggestion) opens instead.
    func chooseSite(shortName: String, fallback: Site? = nil, startsBrowser: Bool = true) async {
        guard !isResolvingSite else { return }
        isResolvingSite = true
        siteError = nil
        defer { isResolvingSite = false }
        do {
            let site = try await SiteDirectory.app.site(shortName: shortName)
            saveChosen(site)
            await open(site: site, startsBrowser: startsBrowser)
        } catch APIError.notFound {
            if let fallback {
                saveChosen(fallback)
                await open(site: fallback, startsBrowser: startsBrowser)
            } else {
                siteError = "No itslearning site has that name."
            }
        } catch {
            siteError = "The site lookup failed. Check your connection and try again."
        }
    }

    static func cachedPerson(_ defaults: UserDefaults) -> Person? {
        guard let data = defaults.data(forKey: personKey),
              let person = try? JSONDecoder().decode(Person.self, from: data), person.personId != 0 else { return nil }
        return person
    }

    private static func readTokens(for site: Site) -> Task<OAuthTokens?, Never> {
        let vault = TokenVault(site: site)
        return Task.detached(priority: .userInitiated) { vault.load() }
    }

    private func open(
        site: Site, startup: StartupAccount? = nil, keychainRead: Task<OAuthTokens?, Never>? = nil,
        startsBrowser: Bool = true
    ) async {
        let attempt = authGeneration
        self.site = site
        guard !LiveCopy.isOn else { return refuseSignIn() }
        let session = WebSession(site: site)
        webSession = session

        // Show cached content during verification, but defer reads until the account is known.
        isVerifyingStartup = true
        let keychain = keychainRead ?? Self.readTokens(for: site)
        if let startup {
            await enter(person: startup.person, site: site, startup: startup)
            guard isCurrentAuth(attempt) else { return }
        }
        Perf.mark("saved content shown")
        let tokens = await keychain.value
        guard isCurrentAuth(attempt) else { return }
        Perf.mark("tokens read")
        if let tokens {
            useOAuth(tokens, site: site)
            await verifyOAuthSession(site: site, attempt: attempt)
        } else {
            isVerifyingStartup = false
            resetAccountState()
            authState = .signingIn
            if startsBrowser, keychainRead == nil, (NSApp.keyWindow ?? NSApp.mainWindow) != nil {
                beginSignIn()
            }
        }
    }

    private func isCurrentAuth(_ attempt: Int) -> Bool {
        attempt == authGeneration && !isEndingSession && !Task.isCancelled
    }

    /// A live copy never opens the browser or a real session.
    private func refuseSignIn() {
        isSigningIn = false
        isWaitingForBrowser = false
        authState = .signingIn
        signInStatus = "Couldn’t open sign-in. Try again."
    }

    private func startOAuthSignIn(site: Site, attempt: Int) {
        guard !LiveCopy.isOn else { return refuseSignIn() }
        let state = UUID().uuidString
        guard let pkce = try? OAuthPKCE(), let url = OAuthClient.authorizeURL(site: site, state: state, pkce: pkce) else {
            isSigningIn = false
            isWaitingForBrowser = false
            signInStatus = "Couldn’t start sign-in. Try again."
            return
        }
        let session = ASWebAuthenticationSession(
            url: url, callbackURLScheme: OAuthClient.redirectScheme,
            completionHandler: Self.oauthCompletion { [weak self] redirect, didCancel in
                guard let self else { return }
                await self.receiveOAuthCompletion(redirect, didCancel: didCancel, attempt: attempt) { redirect in
                    await self.finishOAuth(redirect: redirect, site: site, state: state, pkce: pkce, attempt: attempt)
                }
            }
        )
        session.presentationContextProvider = oauthPresentation
        session.prefersEphemeralWebBrowserSession = false
        oauthSession = session
        if !session.start() {
            oauthSession = nil
            isSigningIn = false
            isWaitingForBrowser = false
            signInStatus = "Couldn’t open sign-in. Try again."
        }
    }

    private func receiveOAuthCompletion(
        _ redirect: URL?, didCancel: Bool, attempt: Int, finish: (URL) async -> Void
    ) async {
        guard isCurrentAuth(attempt) else { return }
        isWaitingForBrowser = false
        defer {
            if authGeneration == attempt {
                oauthSession = nil
                isSigningIn = false
            }
        }
        guard let redirect else {
            signInStatus = didCancel ? nil : "Couldn’t open sign-in. Try again."
            return
        }
        await finish(redirect)
    }

    /// The browser sign-in's completion handler. AuthenticationServices may call it on a background
    /// queue (Safari's launch agent replies over XPC), so it is built outside the main actor: a closure
    /// written inside `AppModel` would be main-actor isolated, and Swift's executor check would end the
    /// app the moment sign-in returned. `deliver` runs on the main actor.
    nonisolated static func oauthCompletion(
        _ deliver: @escaping @MainActor @Sendable (_ redirect: URL?, _ didCancel: Bool) async -> Void
    ) -> @Sendable (URL?, (any Error)?) -> Void {
        { redirect, error in
            let didCancel = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
            Task { @MainActor in await deliver(redirect, didCancel) }
        }
    }

    private func finishOAuth(
        redirect: URL, site: Site, state: String, pkce: OAuthPKCE, attempt: Int,
        exchange: (String, String) async throws -> OAuthTokens,
        save: (OAuthTokens) -> Bool
    ) async {
        guard isCurrentAuth(attempt) else { return }
        do {
            let code = try OAuthClient.parseCallback(redirect, expectedState: state)
            let tokens = try await exchange(code, pkce.verifier)
            guard isCurrentAuth(attempt) else { return }
            if !save(tokens) {
                signInStatus = "Laer couldn’t save your sign-in to the Keychain."
                return
            }
            useOAuth(tokens, site: site)
            await verifyOAuthSession(site: site, attempt: attempt)
        } catch {
            guard isCurrentAuth(attempt) else { return }
            signInStatus = "Sign-in couldn’t be completed. Try again."
        }
    }

    private func finishOAuth(redirect: URL, site: Site, state: String, pkce: OAuthPKCE, attempt: Int) async {
        await finishOAuth(redirect: redirect, site: site, state: state, pkce: pkce, attempt: attempt,
                          exchange: { code, verifier in
            try await OAuthTokenClient(baseURL: site.baseURL).exchange(code: code, pkceVerifier: verifier)
        }, save: { TokenVault(site: site).save($0) })
    }

    private func useOAuth(_ tokens: OAuthTokens, site: Site) {
        let box = TokenBox(tokens: tokens)
        tokenBox = box
        bearer = BearerTransport(baseURL: site.baseURL, box: box)
        let client = OAuthTokenClient(baseURL: site.baseURL)
        let vault = TokenVault(site: site)
        let log = Logger(subsystem: "app.laer.Laer", category: "session")
        recovery = SessionRecovery(refresh: {
            try await client.refresh(box.tokens.refreshToken)
        }, persist: { [weak self] renewed in
            // Keep rotated tokens in memory even if the Keychain write fails, so the active
            // session is not broken by a transient Keychain error; still surface the failure.
            if !vault.save(renewed) {
                log.error("token renewal keychain save failed")
                Task { @MainActor [weak self] in
                    self?.sessionNotice = "Laer couldn’t save your renewed sign-in to the Keychain."
                }
            }
        }, install: { renewed in
            await box.update(renewed)
        })
    }

    private func verifyOAuthSession(site: Site, attempt: Int) async {
        guard isCurrentAuth(attempt), let bearer, let recovery else { return }
        defer { if authGeneration == attempt { isVerifyingStartup = false } }
        // Fixture models verify against their synthetic routes; the app always uses the bearer.
        let client = ItslearningClient(transport: makeTransport() ?? bearer)
        let log = Logger(subsystem: "app.laer.Laer", category: "session")
        do {
            if let box = tokenBox {
                try await recovery.renewIfNeeded { await box.tokens.expiresAt < Date().addingTimeInterval(15) }
                guard isCurrentAuth(attempt) else { return }
            }
            let person = try await recovery.withRecovery { try await client.person() }
            guard isCurrentAuth(attempt) else { return }
            guard person.personId > 0 else { throw APIError.signedOut }
            sessionNotice = nil
            await installVerifiedIdentity(person, site: site)
            guard isCurrentAuth(attempt) else { return }
            isVerifyingStartup = false
            if let webSession {
                fileSessionTask = Task(priority: .utility) { [weak self] in
                    guard self?.isCurrentAuth(attempt) == true else { return }
                    let revision = webSession.fileSessionRevision
                    await webSession.prepareFileSession(client: client)
                    guard self?.isCurrentAuth(attempt) == true, self?.webSession === webSession,
                          revision == webSession.fileSessionRevision else { return }
                    FileAcquirer.prepareResolver(for: webSession)
                }
            }
            // Not awaited: reads asked for while the sign-in was checked wait for this check, not for the refresh.
            Task { await refreshAll() }
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "LaerRunProbe"), let webSession {
                await refreshAll()
                guard isCurrentAuth(attempt) else { return }
                await RouteProbe(session: webSession).runShapes(transport: bearer)
            }
            #endif
        } catch APIError.signedOut {
            guard isCurrentAuth(attempt) else { return }
            await recovery.invalidateAll()
            guard isCurrentAuth(attempt) else { return }
            log.notice("verify rejected")
            webSession?.invalidateFileSession()
            let cleared = TokenVault(site: site).clear()
            tokenBox = nil
            self.bearer = nil
            self.recovery = nil
            let notice = cleared ? "Your session has ended." : "Laer couldn’t remove the saved sign-in from the Keychain."
            if case .ready = authState {
                sessionNotice = notice
            } else {
                authState = .signingIn
                signInStatus = notice
            }
        } catch {
            guard isCurrentAuth(attempt) else { return }
            log.notice("verify failed: \(String(describing: type(of: error)), privacy: .public)")
            if case .ready = authState {
                // Keep the ready state when a background verification hits a transient error.
            } else {
                authState = .signingIn
                signInStatus = "Laer couldn’t verify your sign-in. Try again."
            }
        }
    }

    private func installVerifiedIdentity(_ person: Person, site: Site) async {
        if case .ready(let current) = authState, current.personId == person.personId {
            authState = .ready(person)
            savePerson(person)
        } else {
            await enter(person: person, site: site)
        }
    }

    private func savePerson(_ person: Person) {
        guard let personDefaults, let data = try? JSONEncoder().encode(person) else { return }
        personDefaults.set(data, forKey: Self.personKey)
    }

    private func enter(person: Person, site: Site, startup: StartupAccount? = nil) async {
        let attempt = authGeneration
        let finishesSignIn = authState == .signingIn || isSigningIn
        if let oldStore = snapshots, startup?.storage.snapshots !== oldStore {
            isSwitchingAccount = true
            // A sign-in keeps its field up while the old store closes; only a switch from Home blanks it.
            if !finishesSignIn { authState = .launching }
            cancelAccountWork()
            let nextGeneration = await coordinator.invalidateAll()
            guard isCurrentAuth(attempt) else { return }
            generation = nextGeneration
            try? await oldStore.retire()
            guard isCurrentAuth(attempt) else { return }
            resetAccountState()
            isSwitchingAccount = false
        }
        let root = localDataRoot
        if !usesIsolatedStorage {
            loadRecentFiles(personId: person.personId)
        }
        savePerson(person)
        let accountKey = Self.accountKey(site, person)
        if !usesIsolatedStorage, AccountDirectory.isOnly(accountKey, root: root) {
            CoursePreference.adopt(for: accountKey, in: .standard)
        }
        let storage = startup?.storage ?? AccountStorage(root: root, accountKey: accountKey)
        snapshots = storage.snapshots
        let store = storage.downloads
        downloads = store
        async let openBriefs: Void = briefs.open(root: root, accountKey: accountKey)
        let cache = if let startup { await startup.cache.value } else { await storage.loadCache() }
        await openBriefs
        guard isCurrentAuth(attempt), store === downloads else { return }
        openCourseColors(at: AccountDirectory.url(root: root, accountKey: accountKey).appending(path: "course-colors.json"))
        applyCachedAccountData(cache)
        for asset in cache.assets where !asset.id.hasPrefix(Self.messageAttachmentPrefix) {
            savedAssets[asset.id] = asset
        }
        Perf.mark("cache loaded")
        showsSignInCompletion = finishesSignIn
        authState = .ready(person)
        Self.migrateLegacyAccountState(root: root, accountKey: accountKey)
        let replyDraftsURL = AccountDirectory.url(root: root, accountKey: accountKey).appending(path: "message-drafts.json")
        navigation.restoreRedesignedReplyDrafts(from: replyDraftsURL)
        openedHomeMaterialOrder = Array((homeOpenedMaterialURL
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []).suffix(Self.openedHomeMaterialLimit))
        openedHomeMaterial = Set(openedHomeMaterialOrder)
        loadStudyLog()
        forgetOpenTabs(besides: accountKey)
        restoreOpenTabs(assets: cache.assetsAreUnlisted ? nil : cache.assets, store: store)
        let firstSeenData = homeTaskFirstSeenURL.flatMap { try? Data(contentsOf: $0) }
        homeTaskFirstSeen = firstSeenData.flatMap { try? JSONDecoder().decode([Int: Date].self, from: $0) } ?? [:]
        homeTaskFirstSeenNeedsSave = false
        recordHomeTaskFirstSeen(tasks.map(\.id))
        Perf.mark("ready shown")
        startPolling()
        startupSearchTask?.cancel()
        startupSearchTask = Task(priority: .utility) { [weak self] in
            guard let self, self.downloads === store, !Task.isCancelled else { return }
            await self.loadSearchIndex()
            Perf.mark("startup search loaded")
        }
    }

    func closeViewer() {
        noteClosed(viewerTabs, at: 0)
        viewerItem = nil
        viewerTabs = []
        viewerIsFull = false
    }

    func closeTab(_ item: ViewerItem) {
        guard let index = viewerTabs.firstIndex(where: { $0.id == item.id }) else { return }
        noteClosed([viewerTabs[index]], at: index)
        viewerTabs.remove(at: index)
        if pairedReadingID == item.id { pairedReadingID = nil }
        if viewerItem?.id == item.id {
            if viewerTabs.isEmpty {
                closeViewer()
            } else {
                viewerItem = viewerTabs[min(index, viewerTabs.count - 1)]
            }
        }
    }

    /// Home has taken over from the sign-in field.
    func finishSignInCompletion() {
        showsSignInCompletion = false
    }

    func beginSignIn() {
        guard !isEndingSession else { return }
        if let restoreInjectedSession {
            #if DEBUG
            // The test account has no other institution to sign in to.
            if LiveCopy.isOn, site?.baseURL != FixtureTransport.site.baseURL { return refuseSignIn() }
            if authState == .signingIn || authState == .choosingSite {
                playFixtureSignIn()
                return
            }
            #endif
            authGeneration += 1
            sessionNotice = nil
            restoreInjectedSession()
            Task { await refreshAll() }
            return
        }
        guard let site else { return }
        guard !LiveCopy.isOn else { return refuseSignIn() }
        let attempt = startSignInAttempt()
        let previousRecovery = recovery
        Task {
            await previousRecovery?.invalidateAll()
            guard isCurrentAuth(attempt) else { return }
            recovery = nil
            webSession = WebSession(site: site)
            startOAuthSignIn(site: site, attempt: attempt)
        }
    }

    func cancelBrowserSignIn() {
        guard isWaitingForBrowser else { return }
        // Invalidate before cancel(), which delivers a completion. After a callback has
        // arrived, verification and Keychain changes run to completion.
        authGeneration += 1
        oauthSession?.cancel()
        oauthSession = nil
        isWaitingForBrowser = false
        isSigningIn = false
    }

    private func startSignInAttempt() -> Int {
        authGeneration += 1
        oauthSession?.cancel()
        oauthSession = nil
        bearer = nil
        tokenBox = nil
        sessionNotice = nil
        signInStatus = nil
        isVerifyingStartup = false
        isSwitchingAccount = false
        isSigningIn = true
        isWaitingForBrowser = true
        showsSignInCompletion = false
        AvatarLoader.shared.reset()
        webSession?.invalidateFileSession()
        webSession?.cancelPreparation()
        webSession = nil
        cancelAccountWork()
        authState = .signingIn
        return authGeneration
    }

    /// Ends the session. The destructive option also removes local data for every account.
    func signOut(removeLocalData: Bool = false) async {
        guard !isEndingSession else { return }
        authGeneration += 1
        isEndingSession = true
        defer { isEndingSession = false }
        oauthSession?.cancel()
        oauthSession = nil
        startupTask?.cancel()
        isSigningIn = false
        isWaitingForBrowser = false
        showsSignInCompletion = false
        onboarding.finish()
        confirmsRemovingLocalData = false
        confirmsChangingInstitution = false
        isVerifyingStartup = false
        isSwitchingAccount = false
        authState = .launching
        let oldRecovery = recovery
        let oldSession = webSession
        let oldSnapshots = snapshots
        let oldDownloads = downloads
        let oldBriefs = briefs.store
        recovery = nil
        webSession?.cancelPreparation()
        webSession = nil
        bearer = nil
        tokenBox = nil
        if !usesIsolatedStorage { forgetRecentFiles() }
        let forgotTabs = forgetOpenTabs()
        resetAccountState()
        await oldRecovery?.invalidateAll()
        generation = await coordinator.invalidateAll()

        var removedCredentials = true
        if !usesIsolatedStorage {
            UserDefaults.standard.removeObject(forKey: Self.personKey)
            if let site {
                let clearedSession = SessionVault(site: site).clear()
                let clearedToken = TokenVault(site: site).clear()
                removedCredentials = clearedSession && clearedToken
            }
            office.removeCachedFiles()
            ViewerFiles.removeDerivedFiles()
            await oldSession?.clearWebsiteData()
            await WebSession.clearLegacyWebsiteData()
        }

        var removedFiles = forgotTabs
        if !usesIsolatedStorage {
            do { try await CourseImageDiskCache.shared.clear() } catch { removedFiles = false }
        }
        if removeLocalData {
            if !(await wipeAccount(snapshots: oldSnapshots, downloads: oldDownloads, briefs: oldBriefs)) { removedFiles = false }
        } else {
            do { try await oldSnapshots?.retire() } catch { removedFiles = false }
        }
        if removeLocalData {
            do { try Self.removeIfPresent(localDataRoot.appending(path: "Accounts")) } catch { removedFiles = false }
            do { try Self.removeIfPresent(localDataRoot.appending(path: "ExamPlan.pdf")) } catch { removedFiles = false }
            if !Self.sweepTemporarySessionFolders() { removedFiles = false }
            if !usesIsolatedStorage {
                URLCache.shared.removeAllCachedResponses()
                Self.removeAccountPreferences(from: .standard)
                studyLinks = []
                examPlanAddress = nil
            }
        }
        if !removedCredentials || !removedFiles {
            Logger(subsystem: "app.laer.Laer", category: "session").error("sign-out cleanup failed")
        }
        if !removedCredentials && !removedFiles {
            signInStatus = "Laer couldn’t remove all saved credentials and local data."
        } else if !removedCredentials {
            signInStatus = "Laer couldn’t remove the saved sign-in from the Keychain."
        } else if !removedFiles {
            signInStatus = "Laer couldn’t finish cleaning up your local data."
        } else {
            signInStatus = nil
        }
        authState = site == nil ? .choosingSite : .signingIn
    }

    /// Keys whose names start with these hold account content: recent files, and per course the collapsed
    /// topics (named after topics), pinned plans and hidden resources.
    static let accountPreferencePrefixes = [
        "recentFiles-", "viewerPageRotations", StudyLink.key,
    ] + CoursePreference.allCases.map(\.rawValue)

    static func removeAccountPreferences(from defaults: UserDefaults) {
        for key in defaults.dictionaryRepresentation().keys where accountPreferencePrefixes.contains(where: key.hasPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    func changeInstitution() async {
        guard !isEndingSession else { return }
        await signOut()
        guard signInStatus == nil else { return }
        UserDefaults.standard.removeObject(forKey: Self.siteKey)
        webSession = nil
        site = nil
        authState = .choosingSite
    }

    @discardableResult
    private func wipeAccount(snapshots: SnapshotStore?, downloads: DownloadStore?, briefs: GeneratedBriefStore?) async -> Bool {
        var removed = true
        do { try await snapshots?.removeAllMetadata(retire: true) } catch { removed = false }
        do { try await downloads?.removeAllDownloadedFiles(retire: true) } catch { removed = false }
        do { try await briefs?.removeAll() } catch { removed = false }
        return removed
    }

    var hasVerifiedIdentity: Bool {
        if case .ready = authState { return true }
        return false
    }

    private static func removeIfPresent(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Removes what an app that quit or crashed mid-work left in its temporary folder, which macOS never empties for
    /// a sandboxed app: Office conversions, playback and the website-login folders (`LaerEphemeral-`) of earlier
    /// versions. `abandonedDownloads`, at launch, adds downloads: URLSession's own files and the ones Laer moves aside
    /// under a bare UUID. Only files a day old, since another copy of Laer may be fetching into the same folder.
    @discardableResult
    static func sweepTemporarySessionFolders(
        in directory: URL = FileManager.default.temporaryDirectory, abandonedDownloads: Bool = false
    ) -> Bool {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsSubdirectoryDescendants]
        ) else { return true }
        func isAbandonedDownload(_ entry: URL) -> Bool {
            let name = entry.lastPathComponent
            guard abandonedDownloads, name.hasPrefix("CFNetworkDownload_") || UUID(uuidString: name) != nil,
                  let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true, let modified = values.contentModificationDate else { return false }
            return modified < Date().addingTimeInterval(-24 * 3600)
        }
        var removedAll = true
        for entry in entries {
            let name = entry.lastPathComponent
            if name.hasPrefix("LaerEphemeral-") || name.hasPrefix("LaerOffice-") || name == FileAcquirer.playbackStagingDirectoryName
                || isAbandonedDownload(entry) {
                do { try FileManager.default.removeItem(at: entry) } catch { removedAll = false }
            }
        }
        return removedAll
    }

    var localDataRoot: URL { isolatedStorageRoot ?? Self.storageRoot() }

    var usesIsolatedStorage: Bool { isolatedStorageRoot != nil }

    private func cancelAccountWork() {
        activePlansLoad?.task.cancel()
        activePlansLoad = nil
        settlePlansReads(plansReadsInFlight.union(plansReadWaiters.keys))
        CourseImageLoader.shared.reset()
        fileSessionTask?.cancel()
        fileSessionTask = nil
        webSession?.cancelPreparation()
        pollTask?.cancel()
        pollTask = nil
        refreshAllTask?.cancel()
        refreshAllTask = nil
        stopFetchingAhead()
        cancelExamPlan()
        office.cancelAll()
        backgroundRefreshTask?.cancel()
        backgroundRefreshTask = nil
        startupSearchTask?.cancel()
        startupSearchTask = nil
        searchDocumentWorker?.cancel()
        searchOCRBatch?.cancel()
        for download in pendingDownloads.values { download.task.cancel() }
    }

    private func resetAccountState() {
        cancelAccountWork()
        AvatarLoader.shared.reset()
        webSession?.invalidateFileSession()
        examPlan = ExamPlanState()
        courseColorsURL = nil
        keptCourseColors = [:]
        starsAreKnown = false
        courses = []
        coursesState = CollectionState()
        updates = [:]
        updatesState = [:]
        plans = [:]
        plansState = [:]
        topics = [:]
        topicsRefreshedAt = [:]
        unreadThreadCount = nil
        tasks = []
        homeTaskFirstSeen = [:]
        openedHomeMaterial = []
        openedHomeMaterialOrder = []
        flushStudyLog()
        // One account's unsaved log must never reach the next one's file, nor the next one's log this file.
        studyLogSave = nil
        studyLogSaveFailed = false
        examDays = [:]
        studyLog = StudyLog()
        studyCoursePick = nil
        homeTaskFirstSeenNeedsSave = false
        tasksState = CollectionState()
        scheduleWeeks.reset()
        resources = [:]
        resourcesState = [:]
        for download in pendingDownloads.values {
            for waiter in download.waiters.values { waiter.resume() }
        }
        offlineFileSaves.reset()
        for save in fileSaves.values { save.cancel() }
        fileSaves = FileValues()
        pendingDownloads = [:]
        downloadsToKeep = []
        removedFiles = []
        stoppedFileSaves = []
        downloadStates = FileValues()
        messageAttachmentWebsiteURLs = FileValues()
        submittingAssignments = []
        submitMarks = [:]
        savedAssets = FileValues()
        putOpenTabsAway()
        closeViewer()
        forgetClosedTabs()
        unreadTabs = []
        office.reset()
        recentFiles = []
        recentFilesPersonId = nil
        starredIds = []
        searchIndex = nil
        searchIndexedAt = nil
        searchIndexFailed = false
        searchCoverageIncomplete = true
        searchRevision = 0
        onlineSearchAnswers = OnlineSearchAnswers()
        isIndexing = false
        searchDocumentWorker = nil
        searchDocumentQueue = [:]
        searchOCRBatch = nil
        searchOCRIsRunning = false
        searchOCRIsClearing = false
        snapshots = nil
        downloads = nil
        briefs.close()
    }

    private static func storageRoot() -> URL {
        let support = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return support.appending(path: "Laer", directoryHint: .isDirectory)
    }

    /// The zone set in the person's profile, which some routes write their times in. Nil when
    /// website sessions can't read the profile or Laer doesn't know the zone ID.
    var profileTimeZone: TimeZone? {
        guard case .ready(let person) = authState else { return nil }
        return person.timeZone
    }

    private func makeClient() -> ItslearningClient? {
        let zone = profileTimeZone
        return makeTransport().map { ItslearningClient(transport: $0, profileTimeZone: zone) }
    }

    /// The transport behind every client. The debug route probe also reads through it directly.
    /// Every API read shares one limit per site, so a burst can't draw enough throttling to pause refreshes.
    func makeTransport() -> (any ReadTransport)? {
        guard let base: any ReadTransport = injectedTransport ?? bearer else {
            limitedTransport = nil
            return nil
        }
        let owner = bearer.map(ObjectIdentifier.init)
        if let limitedTransport, limitedTransport.owner == owner { return limitedTransport.transport }
        let transport = RequestLimitTransport(base: base)
        limitedTransport = (owner, transport)
        return transport
    }

    /// The transport for the institution's own pages, such as an activity's overview. Only the website
    /// session reads them, whichever way the account signed in; the OAuth token never goes with them.
    func makePageTransport() -> (any ReadTransport)? {
        if let injectedTransport { return injectedTransport }
        return webSession.map { WebKitTransport(session: $0) }
    }

    /// The Authorization header value for a picture request, only for https on the institution's own
    /// host. Any other host, or no OAuth session, gets nil. Never put it in a URL or a log.
    func avatarAuthorization(for url: URL) async -> String? {
        guard let box = tokenBox, let origin = site?.baseURL, ItslearningHosts.sameOrigin(url, origin) else { return nil }
        let tokens = await box.tokens
        guard tokenBox === box, !Task.isCancelled else { return nil }
        return "Bearer \(tokens.accessToken)"
    }

    /// Hosted-file fetches for this account and website session, and `store` when given. They stop
    /// with `CancellationError` once any of those changes.
    func hostedFiles(store: DownloadStore? = nil) -> HostedFiles? {
        guard let origin = site?.baseURL else { return nil }
        let account = CollectionSession(self)
        let session = webSession
        var cookies: (@MainActor () async -> [HTTPCookie])?
        if let session { cookies = { await session.allCookies() } }
        let isCurrent: @MainActor () -> Bool = { [weak self] in
            guard let self, account.isCurrent(self), session === self.webSession else { return false }
            guard let store else { return true }
            return store === self.downloads
        }
        let signIn: @MainActor (String, URL) async throws -> URL = { [weak self] key, url in
            guard let self else { throw CancellationError() }
            return try await self.fetch(key: key) { try await $0.ssoURL(for: url) }
        }
        return HostedFiles(site: origin, network: hostedNetwork, cookies: cookies, isCurrent: isCurrent, signIn: signIn)
    }

    func waitForFileSession() async {
        await fileSessionTask?.value
    }

    func absoluteURL(_ string: String?) -> URL? {
        guard let site else { return nil }
        return ReaderRoute.websiteURL(string, site: site.baseURL)
    }

    // MARK: - Refresh

    private func applyCachedAccountData(_ cache: AccountStorage.Cache) {
        if let snapshot = cache.courses {
            courses = snapshot.records
            coursesState.lastSuccess = snapshot.lastSuccess
            coursesState.isIncomplete = snapshot.coverage == .incomplete
        }
        if let snapshot = cache.tasks {
            tasks = snapshot.records
            tasksState.lastSuccess = snapshot.lastSuccess
            tasksState.isIncomplete = snapshot.coverage == .incomplete
        }
        if let snapshot = cache.starred {
            starredIds = Set(snapshot.records.map(\.value))
            keepCourseColors()
        }
    }

    func refreshAll() async {
        guard case .ready = authState, !isVerifyingStartup, !Task.isCancelled else { return }
        if let refreshAllTask {
            await refreshAllTask.value
            return
        }
        let session = CollectionSession(self)
        refreshAllCount += 1
        let task = Task { await runRefreshAll(session: session) }
        refreshAllTask = task
        await task.value
        if refreshAllTask == task { refreshAllTask = nil }
    }

    private func runRefreshAll(session: CollectionSession) async {
        async let courses: Void = refreshCourses()
        async let tasks: Void = refreshTasks()
        async let starred: Void = refreshStarred()
        async let unread: Void = refreshUnreadThreadCount()
        _ = await (courses, tasks, starred, unread)
        guard session.isCurrent(self) else { return }
        Perf.mark("refresh done")
        if case .course(let id) = selection {
            await refreshUpdates(courseId: id)
        }
        guard session.isCurrent(self), backgroundRefreshTask == nil else { return }
        backgroundRefreshTask = Task(priority: .utility) { [weak self] in
            guard let self, session.isCurrent(self) else { return }
            defer { if session.matches(self) { backgroundRefreshTask = nil } }
            await prefetchActiveCourses()
            guard session.isCurrent(self) else { return }
            // Saving readings can take minutes; briefs and the search index don't wait for it.
            async let readings: Void = saveUpcomingReadings()
            scheduleBriefsForUpcoming()
            await startupSearchTask?.value
            guard session.isCurrent(self) else { return }
            await refreshSearchIndexIfStale()
            await readings
        }
    }

    func refreshIfStale() async {
        guard case .ready = authState, !isVerifyingStartup else { return }
        staleChecks += 1
        // Independent reads, so they go together; each keeps its saved copy when it fails.
        let staleCourses = isStale(coursesState), staleTasks = isStale(tasksState)
        var staleUpdates: Int?
        if case .course(let id) = selection, isStale(updatesState[id] ?? CollectionState()) { staleUpdates = id }
        async let courses: Void = staleCourses ? refreshCourses() : ()
        async let tasks: Void = staleTasks ? refreshTasks() : ()
        async let updates: Void = if let staleUpdates { refreshUpdates(courseId: staleUpdates) } else { () }
        _ = await (courses, tasks, updates)
    }

    private func isStale(_ state: CollectionState) -> Bool {
        SnapshotFreshness.isDue(lastSuccess: state.lastSuccess)
    }

    private func startPolling() {
        pollTask?.cancel()
        let interval = pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                // Becoming active refreshes anyway, so a background app stays quiet.
                if NSApp.isActive { await self?.refreshIfStale() }
            }
        }
    }

    /// Runs one read through coalescing, retry and session recovery, committing only on full success.
    func fetch<T: Sendable>(
        key: String, usesProfileTimeZone: Bool = false,
        _ work: @escaping @Sendable (ItslearningClient) async throws -> T
    ) async throws -> T {
        let session = CollectionSession(self)
        if isVerifyingStartup { await startupTask?.value }
        while true {
            guard session.isCurrent(self), !isEndingSession, !isSwitchingAccount, !isVerifyingStartup else {
                throw CancellationError()
            }
            guard case .ready = authState, let client = makeClient(), let recovery else { throw APIError.signedOut }
            let zone = client.profileTimeZone
            let flightKey = usesProfileTimeZone ? "\(key)@\(zone?.identifier ?? "")" : key
            let box = tokenBox
            let result = try await coordinator.run(key: flightKey, generation: generation) {
                if let box {
                    do {
                        try await recovery.renewIfNeeded { await box.tokens.expiresAt < Date().addingTimeInterval(15) }
                    } catch {
                        try Task.checkCancellation()
                    }
                }
                return try await recovery.withRecovery { try await work(client) }
            }
            guard session.isCurrent(self) else { throw CancellationError() }
            if !usesProfileTimeZone || profileTimeZone == zone { return result }
        }
    }

    /// Reads with the same `mark` share one request, apart from those without it.
    func fetch<Record>(_ collection: SnapshotCollection<Record>, since mark: UUID? = nil) async throws -> PagedResult<Record> {
        try await fetch(key: collection.readKey + (mark.map { "-since-\($0)" } ?? ""), usesProfileTimeZone: collection.usesProfileTimeZone) {
            try await collection.read($0)
        }
    }

    /// One user action, one attempt. Writes skip coalescing, retry and replay, and need the OAuth route.
    func write<T: Sendable>(_ work: @escaping @Sendable (ItslearningWriter) async throws -> T) async throws -> T {
        // Writes go straight to the bearer: they are never queued behind reads.
        let base: (any ReadTransport)? = injectedTransport ?? bearer
        guard let transport = base as? any WriteTransport else { throw WriteError.unavailable }
        // An expired token would only be refused, so it is renewed before the attempt. The write itself is still sent once.
        if let box = tokenBox, let recovery {
            let session = CollectionSession(self)
            try? await recovery.renewIfNeeded { await box.tokens.expiresAt < Date().addingTimeInterval(15) }
            guard session.isCurrent(self) else { throw CancellationError() }
        }
        return try await work(ItslearningWriter(transport: transport))
    }

    /// Checks current availability before starting any upload for this answer.
    func submitAssignment(elementId: Int, text: String, attachments: [UploadPart]) async throws -> Int {
        let session = CollectionSession(self)
        guard submittingAssignments.insert(elementId).inserted else {
            throw WriteError.assignmentUnavailable("A submission for this assignment is already in progress")
        }
        defer { if session.matches(self) { submittingAssignments.remove(elementId) } }
        let assignment: Assignment
        do {
            // Use a separate read from the screen's refresh, which may have started before Submit.
            assignment = try await fetch(key: "assignment-submit-\(elementId)", usesProfileTimeZone: true) {
                try await $0.assignment(elementId: elementId)
            }
        } catch APIError.signedOut {
            throw APIError.signedOut
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw WriteError.assignmentUnavailable("Laer couldn't check whether this assignment is open for submissions")
        }
        guard session.isCurrent(self) else { throw CancellationError() }
        guard assignment.elementId == elementId else {
            throw WriteError.assignmentUnavailable("Laer couldn't verify the assignment")
        }
        // Also after a failure: the answer may have arrived all the same.
        defer { if session.matches(self) { submitMarks[SnapshotCollection.assignment(elementId: elementId).key] = UUID() } }
        return try await write { try await $0.submitAssignment(for: assignment, text: text, attachments: attachments) }
    }

    /// A list's error once the session has ended. The banner over the window already says it,
    /// so lists show this nowhere else.
    static let signedOutMessage = "Sign in to refresh."

    func message(for error: Error) -> String {
        switch error {
        case APIError.signedOut:
            sessionNotice = "Your session has ended."
            return Self.signedOutMessage
        case APIError.offline: return "You appear to be offline."
        case APIError.forbidden: return "You don't have access to this."
        case APIError.notFound: return "This is no longer available."
        case APIError.throttled, RefreshError.paused: return "The service asked Laer to slow down. Try again later."
        case APIError.server: return "The service had a problem."
        case APIError.schema, APIError.notJSON, APIError.unexpectedStatus: return "The service sent an unexpected response."
        case is URLError: return "You appear to be offline."
        default: return "The refresh failed."
        }
    }

    /// From here on a course keeps its colour, whatever is starred.
    func keepCourseColors() {
        starsAreKnown = true
        assignCourseColorSlots()
    }

    private func openCourseColors(at url: URL) {
        courseColorsURL = url
        keptCourseColors = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Int: Int].self, from: $0) } ?? [:]
    }

    private func assignCourseColorSlots() {
        let ids = Set(courses.map(\.courseId))
        let active = starredIds.isEmpty ? ids : ids.intersection(starredIds)
        let new = ids.subtracting(keptCourseColors.keys)
        // Active courses choose first. By ID, so the order the site lists them in does not matter.
        let ordered = new.intersection(active).sorted() + new.subtracting(active).sorted()
        var slots = keptCourseColors
        var uses = Array(repeating: 0, count: NewUITokens(scheme: .light).coursePalette.count)
        for id in active { if let slot = slots[id], uses.indices.contains(slot) { uses[slot] += 1 } }
        for id in ordered {
            // The hue the fewest active courses have.
            let slot = uses.indices.min { (uses[$0], $0) < (uses[$1], $1) } ?? 0
            slots[id] = slot
            uses[slot] += 1
        }
        if slots != courseColorSlots { courseColorSlots = slots }
        guard starsAreKnown, slots != keptCourseColors else { return }
        keptCourseColors = slots
        guard let courseColorsURL else { return }
        try? FileManager.default.createDirectory(at: courseColorsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(slots).write(to: courseColorsURL, options: .atomic)
    }

    func refreshCourses() async {
        let session = CollectionSession(self)
        guard case .ready = authState, coursesState.phase != .loading, !Task.isCancelled else { return }
        coursesState.phase = .loading
        defer { if session.matches(self), coursesState.phase == .loading { coursesState.phase = .idle } }
        switch await read(.courses, session: session) {
        case .loaded(let saved):
            courses = saved.records
            coursesState = CollectionState(saved)
            await indexSearchGroup("courses", hits: saved.records.map(Self.courseSearchHit), complete: !saved.isIncomplete, store: session.store)
            if !saved.isIncomplete, session.isCurrent(self) {
                await retainSearchCourses(Set(saved.records.map(\.courseId)), store: session.store)
            }
        case .failed(let message): coursesState.phase = .failed(message)
        case .unchanged: break
        }
    }

    func refreshTasks() async {
        let session = CollectionSession(self)
        guard case .ready = authState, tasksState.phase != .loading, !Task.isCancelled else { return }
        tasksState.phase = .loading
        defer { if session.matches(self), tasksState.phase == .loading { tasksState.phase = .idle } }
        let result = await read(.tasks, session: session)
        guard session.matches(self) else { return }
        switch result {
        case .loaded(let saved):
            // Only a complete, non-empty read says which tasks are gone; a partial one never prunes.
            recordHomeTaskFirstSeen(saved.records.map(\.id), pruning: !saved.isIncomplete && !saved.records.isEmpty)
            tasks = saved.records
            tasksState = CollectionState(saved)
            await indexSearchGroup("tasks", hits: saved.records.map(Self.taskSearchHit), complete: !saved.isIncomplete, store: session.store)
        case .failed(let message): tasksState.phase = .failed(message)
        case .unchanged: break
        }
    }

    /// Draft and Home state used to sit in files named after the person id. They now live in the
    /// account's hashed folder; an old file moves once, and only where the new one doesn't exist.
    static func migrateLegacyAccountState(root: URL, accountKey: String) {
        let fileManager = FileManager.default
        let accounts = root.appending(path: "Accounts", directoryHint: .isDirectory)
        let folder = AccountDirectory.url(root: root, accountKey: accountKey)
        func move(_ old: URL, to name: String) {
            let new = folder.appending(path: name)
            guard fileManager.fileExists(atPath: old.path), !fileManager.fileExists(atPath: new.path) else { return }
            try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            try? fileManager.moveItem(at: old, to: new)
        }
        move(accounts.appending(path: "Message Drafts", directoryHint: .isDirectory).appending(path: "\(accountKey).json"),
             to: "message-drafts.json")
        let home = accounts.appending(path: "Home", directoryHint: .isDirectory)
        let names = (try? fileManager.contentsOfDirectory(atPath: home.path)) ?? []
        for name in names where name == "\(accountKey).json" || name.hasPrefix("\(accountKey).") {
            move(home.appending(path: name), to: "home" + name.dropFirst(accountKey.count))
        }
    }

    func recordHomeTaskFirstSeen(_ ids: [Int], at time: Date = Date(), pruning: Bool = false) {
        if pruning {
            let listed = Set(ids)
            let kept = homeTaskFirstSeen.filter { listed.contains($0.key) }
            if kept.count != homeTaskFirstSeen.count {
                homeTaskFirstSeen = kept
                homeTaskFirstSeenNeedsSave = true
            }
        }
        for id in ids where homeTaskFirstSeen[id] == nil {
            homeTaskFirstSeen[id] = time
            homeTaskFirstSeenNeedsSave = true
        }
        guard homeTaskFirstSeenNeedsSave, let url = homeTaskFirstSeenURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(homeTaskFirstSeen).write(to: url, options: .atomic)
            homeTaskFirstSeenNeedsSave = false
        } catch {
            Logger(subsystem: "app.laer.Laer", category: "home").error("could not save task first-seen times")
        }
    }

    /// What one read of a collection leaves on screen.
    private enum CollectionRead<Record: Sendable>: Sendable {
        /// The read is saved: show these records.
        case loaded(CollectionSnapshot<Record>)
        case failed(String)
        /// Keep what shows: the account changed, the read was cancelled, or it was partial and a complete copy is saved.
        case unchanged
    }

    /// Reads once through the coordinator and applies the collection's snapshot rules for the same account.
    /// Search can index partial rows while saving only complete source reads.
    func readAndCommit<Record>(
        _ collection: SnapshotCollection<Record>, session: CollectionSession, savePartial: Bool = true,
        shown: () -> [Record] = { [] }
    ) async throws -> (result: PagedResult<Record>, snapshot: CollectionSnapshot<Record>?) {
        while true {
            guard session.isCurrent(self) else { throw RefreshError.staleGeneration }
            let result = try await fetch(collection)
            guard session.isCurrent(self) else { throw RefreshError.staleGeneration }
            let zone = profileTimeZone
            guard savePartial || result.isComplete else { return (result, nil) }
            let saved = await session.store?.commit(result, to: collection, at: Date(), shown: shown())
            guard session.matches(self) else { throw RefreshError.staleGeneration }
            if collection.usesProfileTimeZone, profileTimeZone != zone {
                await session.store?.markDue(collection)
                continue
            }
            return (result, saved)
        }
    }

    /// Reads a collection and saves it to the account it was asked for. `shown` returns what the
    /// screen shows once the read is back, which a recent window keeps.
    private func read<Record>(
        _ collection: SnapshotCollection<Record>, session: CollectionSession, shown: () -> [Record] = { [] }
    ) async -> CollectionRead<Record> {
        do {
            let (_, snapshot) = try await readAndCommit(collection, session: session, shown: shown)
            guard let saved = snapshot else { return .unchanged }
            return .loaded(saved)
        } catch {
            guard session.isCurrent(self), !(error is CancellationError),
                  (error as? RefreshError) != .staleGeneration else { return .unchanged }
            return .failed(message(for: error))
        }
    }

    func refreshUnreadThreadCount() async {
        guard ParityGate.messages, case .ready = authState else { return }
        let session = CollectionSession(self)
        if let count = try? await fetch(key: "unread-thread-count", { try await $0.unreadThreadCount() }),
           session.isCurrent(self) {
            unreadThreadCount = count
        }
    }

    func loadTasks() async {
        if isStale(tasksState) { await refreshTasks() }
    }

    func loadUpdates(courseId: Int) async {
        let session = CollectionSession(self)
        if updates[courseId] == nil,
           let snapshot = await session.store?.saved(.updates(courseId: courseId)) {
            guard session.isCurrent(self) else { return }
            if updates[courseId] == nil {
                updates[courseId] = snapshot.records
                updatesState[courseId, default: CollectionState()].lastSuccess = snapshot.lastSuccess
            }
        }
        guard session.isCurrent(self), isStale(updatesState[courseId] ?? CollectionState()) else { return }
        await refreshUpdates(courseId: courseId)
    }

    func refreshUpdates(courseId: Int) async {
        let session = CollectionSession(self)
        // Someone else's read of these updates will do, unless it is cancelled along with whoever asked for it.
        let before = updatesState[courseId]?.lastSuccess
        while session.isCurrent(self), let state = updatesState[courseId], state.phase == .loading {
            await withCheckedContinuation { updatesReadWaiters[courseId, default: []].append($0) }
            guard let settled = updatesState[courseId] else { return }
            if case .failed = settled.phase { return }
            if settled.lastSuccess != before { return }
        }
        guard session.isCurrent(self), case .ready = authState else { return }
        updatesState[courseId, default: CollectionState()].phase = .loading
        defer {
            if session.matches(self), updatesState[courseId]?.phase == .loading { updatesState[courseId]?.phase = .idle }
            updatesReadWaiters.removeValue(forKey: courseId)?.forEach { $0.resume() }
        }
        switch await read(.updates(courseId: courseId), session: session, shown: { updates[courseId] ?? [] }) {
        case .loaded(let saved):
            updates[courseId] = saved.records
            updatesState[courseId] = CollectionState(saved)
        case .failed(let message): updatesState[courseId]?.phase = .failed(message)
        case .unchanged: break
        }
    }

    /// `force` reads the website even when the saved plans are fresh, for Refresh.
    func loadPlans(courseId: Int, force: Bool = false) async {
        let session = CollectionSession(self)
        while true {
            await loadPlans(courseIds: [courseId], force: force)
            // Another caller may own this course's read; return only once it has settled, so a link
            // that needs the result never has to poll for it. That read will do, unless it is cancelled
            // along with whoever asked for it.
            guard session.isCurrent(self), plansReadsInFlight.contains(courseId) else { return }
            let before = plansState[courseId]?.lastSuccess
            if RequestLane.isForeground { plansReadPromotions[courseId]?.promote() }
            await withCheckedContinuation { plansReadWaiters[courseId, default: []].append($0) }
            guard session.isCurrent(self), let settled = plansState[courseId] else { return }
            if case .failed = settled.phase { return }
            if settled.lastSuccess != before { return }
        }
    }

    private func settlePlansReads(_ courseIds: some Sequence<Int>) {
        for id in courseIds {
            plansReadsInFlight.remove(id)
            plansReadPromotions[id] = nil
            plansReadWaiters.removeValue(forKey: id)?.forEach { $0.resume() }
        }
    }

    /// Home, startup and the menu bar share the same first batch of active courses.
    func loadActivePlans() async {
        guard !Task.isCancelled else { return }
        let ids = Set(activeCourses.prefix(Self.activePlanLoadLimit).map(\.courseId))
        while let load = activePlansLoad {
            await load.task.value
            // A load begun before a course was starred does not read that course.
            if ids.isSubset(of: load.courseIds) || Task.isCancelled { return }
            if activePlansLoad?.task == load.task { activePlansLoad = nil }
        }
        let task = Task { await loadPlans(courseIds: ids) }
        activePlansLoad = (ids, task)
        await task.value
        if activePlansLoad?.task == task { activePlansLoad = nil }
    }

    /// Publish cached plans and refreshed plans in batches so Home sees a coherent collection.
    private func loadPlans(courseIds: Set<Int>, force: Bool = false) async {
        let session = CollectionSession(self)
        Perf.mark("plans requested")
        defer { Perf.mark("plans ready") }

        // Plans shown without their reading lists (`showPlanLists`) give way to a saved copy, which has them.
        func isUnread(_ id: Int) -> Bool {
            (plans[id] == nil || plansState[id]?.lastSuccess == nil) && plansState[id]?.phase != .loading
        }
        let missing = courseIds.filter(isUnread)
        if let store = session.store, !missing.isEmpty {
            let cached = await withTaskGroup(of: (Int, CollectionSnapshot<PlanPreview>?).self) { group in
                for id in missing {
                    group.addTask { (id, await store.saved(.plans(courseId: id))) }
                }
                var saved: [Int: CollectionSnapshot<PlanPreview>] = [:]
                for await (id, plans) in group { saved[id] = plans }
                return saved
            }
            guard session.isCurrent(self) else { return }
            let newSnapshots = cached.filter { isUnread($0.key) }
            if !newSnapshots.isEmpty {
                plans.merge(newSnapshots.mapValues(\.records)) { _, saved in saved }
                // Plans saved in an older format still show, but count as never refreshed until a read replaces them.
                plansState.merge(newSnapshots.mapValues(CollectionState.init)) { _, saved in saved }
            }
        }

        guard session.isCurrent(self), case .ready = authState else { return }
        let pending = courseIds.filter {
            plansState[$0]?.phase != .loading && (force || isStale(plansState[$0] ?? CollectionState()))
        }
        guard !pending.isEmpty else { return }
        var loading = plansState
        for id in pending { loading[id, default: CollectionState()].phase = .loading }
        plansState = loading
        plansReadsInFlight.formUnion(pending)
        let promotion = LanePromotion()
        for id in pending { plansReadPromotions[id] = promotion }
        let reads = await RequestLane.$promotion.withValue(promotion) {
            await showPlanLists(of: pending.filter { plans[$0] == nil }, session: session)
            return await withTaskGroup(of: (Int, CollectionRead<PlanPreview>).self) { group in
                for id in pending {
                    group.addTask { (id, await self.read(.plans(courseId: id), session: session)) }
                }
                var reads: [Int: CollectionRead<PlanPreview>] = [:]
                for await (id, read) in group { reads[id] = read }
                return reads
            }
        }
        guard session.matches(self) else { return settlePlansReads(pending) }
        var states = plansState
        var loaded: [Int: CollectionSnapshot<PlanPreview>] = [:]
        for (id, read) in reads {
            switch read {
            case let .loaded(saved):
                loaded[id] = saved
                states[id] = CollectionState(saved)
            case let .failed(message) where !Task.isCancelled:
                states[id]?.phase = .failed(message)
            case .failed, .unchanged:
                states[id]?.phase = .idle
            }
        }
        if !loaded.isEmpty { plans.merge(loaded.mapValues(\.records)) { _, fresh in fresh } }
        plansState = states
        settlePlansReads(pending)
        for (id, saved) in loaded {
            await indexFreshRead(session: session) {
                await self.indexPlans(PagedResult(items: saved.records, isComplete: !saved.isIncomplete), courseId: id, store: session.store)
            }
        }
    }

    /// A course with nothing saved shows its plans after one read; the reading lists, a read for each plan, follow.
    /// A failure is left to the full read, which reports it.
    private func showPlanLists(of courseIds: Set<Int>, session: CollectionSession) async {
        guard !courseIds.isEmpty else { return }
        let lists = await withTaskGroup(of: (Int, [PlanPreview]?).self) { group in
            for id in courseIds {
                group.addTask {
                    (id, try? await self.fetch(key: "plan-list-\(id)", usesProfileTimeZone: true) {
                        try await $0.planList(courseId: id).items
                    })
                }
            }
            var lists: [Int: [PlanPreview]] = [:]
            for await (id, list) in group where list?.isEmpty == false { lists[id] = list }
            return lists
        }
        guard session.isCurrent(self), !lists.isEmpty else { return }
        plans.merge(lists) { current, _ in current }
    }

    /// A course's topic list. A failure leaves the plans' own topic names and order to group by, so
    /// it is silent; the Plans tab reports its own state.
    func loadTopics(courseId: Int, force: Bool = false) async {
        guard case .ready = authState else { return }
        let session = CollectionSession(self)
        let collection = SnapshotCollection.topics(courseId: courseId)

        if topics[courseId] == nil, let saved = await session.store?.saved(collection) {
            guard session.isCurrent(self) else { return }
            if topics[courseId] == nil {
                topics[courseId] = saved.records
                topicsRefreshedAt[courseId] = saved.lastSuccess
            }
        }
        guard session.isCurrent(self),
              force || SnapshotFreshness.isDue(lastSuccess: topicsRefreshedAt[courseId]),
              let read = try? await readAndCommit(collection, session: session), let saved = read.snapshot,
              session.isCurrent(self) else { return }

        topics[courseId] = saved.records
        topicsRefreshedAt[courseId] = saved.lastSuccess
    }

    // MARK: - Materials

    /// When the oldest of the course's folder listings that show an earlier copy, because reading them again failed,
    /// was read.
    func oldestStaleListing(courseId: Int) -> Date? {
        let prefix = SnapshotCollection.folderKeyPrefix(courseId: courseId)
        return resourcesState.compactMap { key, state -> Date? in
            guard key.hasPrefix(prefix), case .failed = state.phase, resources[key]?.isEmpty == false else { return nil }
            return state.lastSuccess
        }.min()
    }

    static func folderKey(courseId: Int, folderId: Int?) -> String {
        SnapshotCollection.folder(courseId: courseId, folderId: folderId).key
    }

    func loadFolder(courseId: Int, folderId: Int?) async {
        let session = CollectionSession(self)
        let folder = SnapshotCollection.folder(courseId: courseId, folderId: folderId)
        await restoreFolder(folder, session: session)
        guard session.isCurrent(self), isStale(resourcesState[folder.key] ?? CollectionState()) else { return }
        await refreshFolder(courseId: courseId, folderId: folderId)
    }

    func restoreFolder(courseId: Int, folderId: Int?) async {
        await restoreFolder(.folder(courseId: courseId, folderId: folderId), session: CollectionSession(self))
    }

    private func restoreFolder(_ folder: SnapshotCollection<Resource>, session: CollectionSession) async {
        let key = folder.key
        if resources[key] == nil, let snapshot = await session.store?.saved(folder) {
            guard session.isCurrent(self), resources[key] == nil, resourcesState[key]?.phase != .loading else { return }
            resources[key] = snapshot.records
            resourcesState[key] = CollectionState(snapshot)
        }
    }

    func refreshFolder(courseId: Int, folderId: Int?) async {
        let session = CollectionSession(self)
        let folder = SnapshotCollection.folder(courseId: courseId, folderId: folderId)
        let key = folder.key
        await restoreFolder(folder, session: session)
        // Someone else's read of this folder will do, unless it is cancelled along with whoever asked for it.
        let before = resourcesState[key]?.lastSuccess
        while session.isCurrent(self), let state = resourcesState[key], state.phase == .loading {
            if RequestLane.isForeground { folderReadPromotions[key]?.promote() }
            await withCheckedContinuation { folderReadWaiters[key, default: []].append($0) }
            guard let settled = resourcesState[key] else { return }
            if case .failed = settled.phase { return }
            if settled.lastSuccess != before { return }
        }
        guard session.isCurrent(self), case .ready = authState else { return }
        resourcesState[key, default: CollectionState()].phase = .loading
        let promotion = LanePromotion()
        folderReadPromotions[key] = promotion
        defer {
            if folderReadPromotions[key] === promotion { folderReadPromotions[key] = nil }
            if session.matches(self), resourcesState[key]?.phase == .loading { resourcesState[key]?.phase = .idle }
            folderReadWaiters.removeValue(forKey: key)?.forEach { $0.resume() }
        }
        switch await RequestLane.$promotion.withValue(promotion, operation: { await read(folder, session: session) }) {
        case .loaded(let saved):
            resources[key] = saved.records
            resourcesState[key] = CollectionState(saved)
            await indexFreshRead(session: session) {
                await self.indexFolder(PagedResult(items: saved.records, isComplete: !saved.isIncomplete),
                                       courseId: courseId, folderId: folderId, context: nil, store: session.store)
            }
        case .failed(let message): resourcesState[key]?.phase = .failed(message)
        case .unchanged: break
        }
    }

    /// Indexes a committed screen read even if the screen's task was cancelled, stopping only when the account changes.
    private func indexFreshRead(session: CollectionSession, _ work: @escaping @MainActor () async -> Bool) async {
        guard session.matches(self), searchIndex != nil else { return }
        if !Task.isCancelled {
            if await work() || !Task.isCancelled { return }
            guard session.matches(self), searchIndex != nil else { return }
        }
        let task = Task { @MainActor in
            guard session.matches(self) else { return }
            _ = await work()
        }
        await task.value
    }

    func savedFileURL(for resource: Resource, keep: Bool = false) async -> URL? {
        guard let downloads else { return nil }
        if keep { await keepSavedAsset(resource.id, store: downloads) }
        let asset = await downloads.asset(for: resource.id)
        guard downloads === self.downloads else { return nil }
        if let asset, let url = downloads.fileURLIfPresent(for: asset) { return url }
        forgetMissingSavedAsset(resource.id, in: downloads)
        return nil
    }

    private func forgetMissingSavedAsset(_ key: String, in store: DownloadStore) {
        guard let asset = savedAssets[key], store.fileURLIfPresent(for: asset) == nil else { return }
        savedAssets[key] = nil
    }

    func keepSavedAsset(_ key: String, store: DownloadStore) async {
        guard store === downloads else { return }
        do {
            try await store.markKept(resourceKey: key)
            let asset = await store.asset(for: key)
            guard store === downloads, savedAssets[key] != nil else { return }
            savedAssets[key] = asset
        } catch {
            Logger(subsystem: "app.laer.Laer", category: "downloads").error("could not keep prefetched file")
        }
    }

    private static let messageAttachmentPrefix = "message-attachment:"

    static func messageAttachmentKey(_ messageId: Int64) -> String {
        messageAttachmentPrefix + String(messageId)
    }

    func messageAttachmentWebsiteURL(_ message: InstantMessage) -> URL? {
        messageAttachmentWebsiteURLs[Self.messageAttachmentKey(message.messageId)] ?? absoluteURL(message.attachmentUrl)
    }

    @discardableResult
    func openMessageAttachment(_ message: InstantMessage, threadId: Int, fromNotification: Bool = false) async -> URL? {
        let focusSession = readerFocusForOpen
        let place = selection
        let messageId = message.messageId
        let key = Self.messageAttachmentKey(messageId)
        guard downloadStates[key] != .downloading, case .ready = authState,
              let downloads, let origin = site?.baseURL else { return nil }
        var website = fromNotification ? messageAttachmentWebsiteURL(message) : absoluteURL(message.attachmentUrl)
        if let website, !ItslearningHosts.isHostedFile(website, site: origin) {
            return fromNotification ? website : nil
        }
        if fromNotification, downloadStates[key] == .websiteOnly, let website { return website }
        guard website != nil || fromNotification else { return nil }

        let name = message.attachmentName.flatMap { $0.isBlank ? nil : $0 }
        Perf.mark("message attachment requested")
        downloadStates[key] = .downloading
        defer {
            if downloads === self.downloads, downloadStates[key] == .downloading {
                downloadStates[key] = .idle
            }
        }

        do {
            let asset: LocalAsset
            if let saved = await downloads.asset(for: key) {
                asset = saved
                Perf.mark("message attachment cache hit")
            } else {
                try Task.checkCancellation()
                guard downloads === self.downloads else { return nil }
                let staged = try await stageMessageAttachment(
                    at: &website, origin: origin, threadId: threadId, messageId: messageId, store: downloads
                )
                Perf.mark("message attachment acquired")
                defer { try? FileManager.default.removeItem(at: staged.file) }
                try Task.checkCancellation()
                guard downloads === self.downloads else { return nil }
                let suggestedName = name ?? staged.suggestedName ?? String(localized: "Attachment")
                if fromNotification,
                   !DownloadStore.canOpenDirectlyInDefaultApp(name: suggestedName, contentType: staged.contentType) {
                    // Not savable for the reader, so nothing is kept that can't be reached in the app.
                    if website == nil, let files = hostedFiles(store: downloads) {
                        website = try await refreshedMessageAttachmentURL(threadId: threadId, messageId: messageId, files: files)
                    }
                    throw FileAcquirerError.websiteOnly
                }
                asset = try await downloads.commit(
                    stagedFile: staged.file, resourceKey: key,
                    suggestedName: suggestedName,
                    contentType: staged.contentType, at: Date()
                )
                if downloads === self.downloads { savedStorageRevision += 1 }
            }
            try Task.checkCancellation()
            guard downloads === self.downloads, !fromNotification || selection == place,
                  let file = downloads.fileURLIfPresent(for: asset) else { return nil }
            if fromNotification, !DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: file.pathExtension) {
                if website == nil, let files = hostedFiles(store: downloads) {
                    website = try await refreshedMessageAttachmentURL(threadId: threadId, messageId: messageId, files: files)
                }
                throw FileAcquirerError.websiteOnly
            }
            showOpenedFile(
                ViewerItem(id: key, title: asset.displayName, fileURL: file, pagesRequest: fromNotification ? UUID() : nil),
                focusSession: focusSession
            )
            Perf.mark("message attachment shown")
        } catch {
            guard downloads === self.downloads else { return nil }
            switch error {
            case is CancellationError: break
            case FileAcquirerError.websiteOnly, DownloadError.notADocument:
                if fromNotification { messageAttachmentWebsiteURLs[key] = website }
                downloadStates[key] = .websiteOnly
                if fromNotification, selection == place, !Task.isCancelled { return website }
            default:
                downloadStates[key] = .failed("The attachment couldn’t be opened.")
            }
        }
        return nil
    }

    private func stageMessageAttachment(
        at url: inout URL?, origin: URL, threadId: Int, messageId: Int64, store: DownloadStore
    ) async throws -> FileAcquirer.Staged {
        guard let files = hostedFiles(store: store) else { throw CancellationError() }
        if let url, let staged = try await files.stage(url) { return staged }
        try files.ensureCurrent()
        if url.map({ !ItslearningHosts.sameOrigin($0, origin) }) != false,
           let fresh = try await refreshedMessageAttachmentURL(threadId: threadId, messageId: messageId, files: files),
           fresh != url {
            url = fresh
            if let staged = try await files.stage(fresh) { return staged }
        }
        throw FileAcquirerError.websiteOnly
    }

    private func refreshedMessageAttachmentURL(threadId: Int, messageId: Int64, files: HostedFiles) async throws -> URL? {
        guard messageId < Int64.max else { return nil }
        // A listed message may omit the download URL or have an expired one.
        let page = try await fetch(key: "message-attachment-refresh:\(messageId)") {
            try await $0.messages(threadId: threadId, before: messageId + 1, pageSize: 2)
        }
        try files.ensureCurrent()
        let message = page.messages.first { $0.messageId == messageId && $0.isDeleted != true }
        return absoluteURL(message?.attachmentUrl)
    }

    func freshPageLink(_ link: String, resource: Resource, blockId: Int, base: URL? = nil) async -> String? {
        let session = CollectionSession(self)
        let collection = SnapshotCollection.page(for: resource)
        guard let result = try? await fetch(collection), session.isCurrent(self),
              let page = result.items.first, page.elementId == resource.elementId else { return nil }
        let matchingBlocks = page.contentBlocks?.filter { $0.id == blockId }
        guard matchingBlocks?.count == 1 else { return nil }
        return matchingBlocks?.first?.freshLink(matching: link, relativeTo: base)
    }

    /// The key a file on a page's content block is saved under.
    static func contentFileKey(_ file: ContentFile, blockId: Int) -> String {
        "content-file:\(blockId):\(file.downloadIdentifier)"
    }

    private static func previousContentFileKeys(_ file: ContentFile, blockId: Int) -> [String] {
        file.previousDownloadIdentifiers.map { "content-file:\(blockId):\($0)" }
    }

    private func contentFileURL(_ file: ContentFile) -> URL? {
        guard let origin = site?.baseURL, let url = absoluteURL(file.url),
              ItslearningHosts.isHostedFile(url, site: origin) else { return nil }
        return url
    }

    /// A saved attachment can open offline even when its signed URL is absent.
    func canOpenContentFile(_ file: ContentFile, blockId: Int) -> Bool {
        if contentFileURL(file) != nil { return true }
        if savedAssets[Self.contentFileKey(file, blockId: blockId)] != nil { return true }
        return Self.previousContentFileKeys(file, blockId: blockId).contains { savedAssets[$0] != nil }
    }

    private func savedContentFile(
        _ file: ContentFile, blockId: Int, key: String, store: DownloadStore
    ) async -> LocalAsset? {
        if let saved = await store.asset(for: key) { return saved }
        for previous in Self.previousContentFileKeys(file, blockId: blockId) {
            guard let saved = await store.asset(for: previous) else { continue }
            if let renamed = try? await store.rekey(saved, to: key) {
                if store === downloads, renamed.relativePath == saved.relativePath { savedAssets[saved.id] = nil }
                return renamed
            }
            return saved
        }
        return nil
    }

    /// A file on a page, fetched the way a message attachment is and shown in the reader.
    func openContentFile(_ file: ContentFile, blockId: Int) async {
        let key = Self.contentFileKey(file, blockId: blockId)
        _ = await openHostedAttachment(key: key, name: file.name) { store in
            await savedContentFile(file, blockId: blockId, key: key, store: store)
        } stage: { files in
            guard let url = contentFileURL(file) else { return nil }
            return try await files.stage(url)
        }
    }

    static func assignmentAttachmentKey(_ file: AssignmentFile, elementId: Int) -> String {
        "assignment-file:\(elementId):\(file.id)"
    }

    /// Returns the assignment page when its attachment can't be shown in Laer.
    func openHomeAssignmentAttachment(_ file: AssignmentFile, task: StudyTask) async -> URL? {
        let website = absoluteURL(task.url) ?? absoluteURL(task.contentUrl)
        guard let elementId = task.elementId, elementId > 0, file.id > 0 else { return website }
        let key = Self.assignmentAttachmentKey(file, elementId: elementId)
        if downloadStates[key] == .websiteOnly, let website { return website }
        return await openHostedAttachment(key: key, name: file.name, website: website, showPages: true) { store in
            await store.asset(for: key)
        } stage: { files in
            let url: URL?
            do {
                url = try await fetch(key: key) {
                    try await $0.assignmentFileURL(elementId: elementId, fileId: file.id)
                }
            } catch APIError.forbidden {
                return nil
            }
            guard let url else { return nil }
            return try await files.fetch(url)
        }
    }

    private func openHostedAttachment(
        key: String, name: String?, website: URL? = nil, showPages: Bool = false,
        cached: (DownloadStore) async -> LocalAsset?,
        stage: (HostedFiles) async throws -> FileAcquirer.Staged?
    ) async -> URL? {
        guard downloadStates[key] != .downloading, case .ready = authState,
              let downloads else { return nil }
        let account = CollectionSession(self)
        let place = selection
        let focusSession = readerFocusForOpen
        downloadStates[key] = .downloading
        defer {
            if downloads === self.downloads, downloadStates[key] == .downloading {
                downloadStates[key] = .idle
            }
        }
        do {
            let asset: LocalAsset
            if let saved = await cached(downloads) {
                asset = saved
            } else {
                try Task.checkCancellation()
                guard account.isCurrent(self), downloads === self.downloads else { return nil }
                guard let files = hostedFiles(store: downloads),
                      let staged = try await stage(files) else { throw FileAcquirerError.websiteOnly }
                defer { try? FileManager.default.removeItem(at: staged.file) }
                try Task.checkCancellation()
                guard downloads === self.downloads else { return nil }
                let suggestedName = name.flatMap { $0.isBlank ? nil : $0 } ?? staged.suggestedName ?? String(localized: "File")
                if showPages,
                   !DownloadStore.canOpenDirectlyInDefaultApp(name: suggestedName, contentType: staged.contentType) {
                    throw FileAcquirerError.websiteOnly
                }
                asset = try await downloads.commit(
                    stagedFile: staged.file, resourceKey: key,
                    suggestedName: suggestedName,
                    contentType: staged.contentType, at: Date()
                )
                if downloads === self.downloads { savedStorageRevision += 1 }
            }
            try Task.checkCancellation()
            guard downloads === self.downloads, account.isCurrent(self) else { return nil }
            guard let shown = downloads.fileURLIfPresent(for: asset) else { return nil }
            if showPages, !DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: shown.pathExtension) {
                throw FileAcquirerError.websiteOnly
            }
            savedAssets[asset.id] = asset
            // A slow read doesn't pull the reader open after the person has moved on.
            guard selection == place else { return nil }
            showOpenedFile(
                ViewerItem(id: key, title: asset.displayName, fileURL: shown, pagesRequest: showPages ? UUID() : nil),
                focusSession: focusSession
            )
        } catch {
            guard downloads === self.downloads, account.isCurrent(self), !Task.isCancelled else { return nil }
            switch error {
            case is CancellationError: break
            case FileAcquirerError.websiteOnly, DownloadError.notADocument:
                downloadStates[key] = .websiteOnly
                if selection == place { return website }
            default:
                downloadStates[key] = .failed("The file couldn’t be opened.")
            }
        }
        return nil
    }

    func estimateDownloadSize(_ resource: Resource) async -> Int64? {
        guard courseFileFetch == nil, let session = webSession, let client = makeClient() else { return nil }
        return await FileAcquirer(session: session, client: client).estimatedSize(resource)
    }

    func canSaveOffline(_ resource: Resource) -> Bool {
        let classification = FileOpen.Classification(resource)
        return classification.opensAsFile && classification.showsFileActions
            && downloadStates[resource.id] != .websiteOnly
    }

    /// The caller can stop its explicit save without cancelling someone else's open of the same file.
    func startFileSave(_ resource: Resource) {
        guard case .ready = authState, let downloads, canSaveOffline(resource),
              fileSaves[resource.id] == nil else { return }
        fileSaves[resource.id] = Task {
            await download(resource)
            if downloads === self.downloads { fileSaves[resource.id] = nil }
        }
    }

    func stopFileSave(_ resource: Resource) {
        guard let save = fileSaves[resource.id] else { return }
        stoppedFileSaves.insert(resource.id)
        save.cancel()
    }

    func localFileURL(for key: String) -> URL? {
        guard let asset = savedAssets[key] else { return nil }
        NewCourseRenders.note(.fileCheck)
        return downloads?.fileURLIfPresent(for: asset)
    }

    func download(
        _ resource: Resource, onPDFPage: FileAcquirer.PDFPageReady? = nil,
        isAutoPrefetched: Bool = false, replaceExisting: Bool = false
    ) async {
        guard case .ready = authState, let downloads, !Task.isCancelled else { return }
        let key = resource.id
        if !isAutoPrefetched { stoppedFileSaves.remove(key) }
        // Let a cancelled transfer finish unwinding before starting another for the same file.
        while let pending = pendingDownloads[key], pending.task.isCancelled {
            await pending.task.value
            guard case .ready = authState, downloads === self.downloads, !Task.isCancelled else { return }
        }
        if pendingDownloads[key] == nil {
            forgetMissingSavedAsset(key, in: downloads)
            if !replaceExisting, savedAssets[key] != nil {
                if !isAutoPrefetched { await keepSavedAsset(key, store: downloads) }
                return
            }
        }
        let caller = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                if pendingDownloads[key] != nil {
                    if !isAutoPrefetched { downloadsToKeep.insert(key) }
                    pendingDownloads[key]?.waiters[caller] = continuation
                    return
                }
                let task = Task {
                    await acquireDownload(resource, store: downloads, onPDFPage: onPDFPage, isAutoPrefetched: isAutoPrefetched)
                    if downloadsToKeep.contains(key) { await keepSavedAsset(key, store: downloads) }
                    guard downloads === self.downloads else { return }
                    downloadsToKeep.remove(key)
                    if let finished = pendingDownloads.removeValue(forKey: key) {
                        for waiter in finished.waiters.values { waiter.resume() }
                    }
                }
                pendingDownloads[key] = PendingDownload(task: task, waiters: [caller: continuation])
            }
        } onCancel: {
            Task { @MainActor in
                guard let waiter = self.pendingDownloads[key]?.waiters.removeValue(forKey: caller) else { return }
                if let pending = self.pendingDownloads[key], pending.waiters.isEmpty { pending.task.cancel() }
                waiter.resume()
            }
        }
    }

    private func acquireDownload(
        _ resource: Resource, store downloads: DownloadStore, onPDFPage: FileAcquirer.PDFPageReady?,
        isAutoPrefetched: Bool
    ) async {
        let key = resource.id
        let session = webSession
        guard let fetch = courseFileFetch ?? fileFetcher(for: session) else { return }
        downloadStates[key] = .downloading
        defer {
            if downloads === self.downloads, downloadStates[key] == .downloading {
                downloadStates[key] = .idle
            }
        }
        do {
            let asset: LocalAsset
            do {
                Perf.mark("file requested")
                let staged = try await fetch(resource, onPDFPage)
                Perf.mark("file acquired")
                defer { try? FileManager.default.removeItem(at: staged.file) }
                try Task.checkCancellation()
                guard downloads === self.downloads, session === webSession else { return }
                asset = try await downloads.commit(
                    stagedFile: staged.file, resourceKey: key, suggestedName: staged.suggestedName ?? resource.title,
                    contentType: staged.contentType, at: Date(),
                    isAutoPrefetched: isAutoPrefetched && !downloadsToKeep.contains(key), courseId: resource.courseId
                )
            }
            guard downloads === self.downloads else { return }
            savedAssets[key] = asset
            savedStorageRevision += 1
            downloadStates[key] = .idle
            // Replacing an original invalidates its converted PDF.
            office.invalidate(key)
            updateViewerAfterSaving(asset, in: downloads)
            queueDocumentSearch(asset, resource: resource)
            scheduleBrief(forReading: resource)
        } catch is CancellationError {
            return
        } catch DownloadError.notADocument, FileAcquirerError.websiteOnly {
            guard downloads === self.downloads else { return }
            downloadStates[key] = .websiteOnly
        } catch {
            guard downloads === self.downloads else { return }
            downloadStates[key] = .failed("The download failed.")
        }
    }

    private func fileFetcher(for session: WebSession?) -> FileOpen.Fetch? {
        guard let session, let client = makeClient() else { return nil }
        return { resource, onPDFPage in
            let lookup = self.links.lookup(for: resource)
            return try await FileAcquirer(session: session, client: client, onPDFPage: onPDFPage)
                .acquire(resource, after: lookup)
        }
    }

    /// Deletes a saved file. Only ever called from an explicit user action.
    func removeSavedFile(_ resource: Resource) async {
        guard let downloads, let asset = savedAssets[resource.id] else { return }
        _ = await removeSavedFiles([asset], in: downloads)
    }

    /// Clears the saved copies listed when the user requested removal.
    func removeSavedFiles(_ assets: [LocalAsset], in store: DownloadStore) async -> Bool {
        var complete = true
        for asset in assets {
            guard store === downloads else { return false }
            do {
                guard try await store.remove(asset) else {
                    complete = false
                    continue
                }
            } catch {
                complete = false
                continue
            }
            guard store === downloads else { return false }
            let key = asset.id
            if let current = savedAssets[key], current.relativePath != asset.relativePath { continue }
            savedStorageRevision += 1
            removedFiles.insert(key)
            if let tab = viewerTabs.first(where: { $0.id == key }) { closeTab(tab) }
            await forgetSavedCopy(key)
        }
        return complete
    }

    /// A saved copy is no longer on disk: nothing in memory or in the search index speaks of it.
    func forgetSavedCopy(_ key: String) async {
        savedAssets[key] = nil
        searchDocumentQueue[key] = nil
        office.invalidate(key)
        let index = searchIndex
        do {
            try await index?.removeDocument(resourceKey: key)
            if index === searchIndex { searchRevision += 1 }
        } catch {
            if index === searchIndex { searchIndexFailed = true }
        }
    }

    // MARK: - Isolated sessions and hosted test support

    #if DEBUG
    init(
        site: Site, transport: any ReadTransport, storageRoot: URL,
        hostedNetwork: HostedNetwork, courseFileFetch: @escaping FileOpen.Fetch,
        restoreInjectedSession: @escaping @MainActor () -> Void,
        retryDelay: Duration? = nil
    ) {
        self.site = site
        if let retryDelay { coordinator = RefreshCoordinator(policy: .init(baseDelay: retryDelay)) }
        injectedTransport = transport
        isolatedStorageRoot = storageRoot
        personDefaults = nil
        self.hostedNetwork = hostedNetwork
        self.courseFileFetch = courseFileFetch
        self.restoreInjectedSession = restoreInjectedSession
        recovery = SessionRecovery { throw APIError.signedOut }
    }

    func startIsolatedSession(person: Person?) async {
        guard let site else { return }
        guard let person else {
            authState = .signingIn
            return
        }
        await enter(person: person, site: site)
    }

    func beginBrowserSignInForTesting(
        finish: @escaping @MainActor (URL) async -> Void
    ) -> @MainActor (URL) async -> Void {
        let attempt = startSignInAttempt()
        return { redirect in
            await self.receiveOAuthCompletion(redirect, didCancel: false, attempt: attempt, finish: finish)
        }
    }

    /// Fixture mode only: Sign in plays a browser sign-in without a browser, so the hand-off to Home
    /// can be seen with synthetic data. Cancel works as it does for the real browser.
    private func playFixtureSignIn() {
        guard let restoreInjectedSession, let transport = injectedTransport else { return }
        let attempt = startSignInAttempt()
        restoreInjectedSession()
        // Sign-out drops recovery; reads need one, as the fixture init gives them.
        recovery = SessionRecovery { throw APIError.signedOut }
        Task {
            try? await Task.sleep(for: .milliseconds(1500))
            guard let site, let callback = URL(string: "itsl-itslearning://login?state=fixture&code=fixture") else { return }
            await receiveOAuthCompletion(callback, didCancel: false, attempt: attempt) { _ in
                try? await Task.sleep(for: .milliseconds(700))
                guard isCurrentAuth(attempt),
                      let person = try? await ItslearningClient(transport: transport).person(),
                      isCurrentAuth(attempt) else { return }
                await enter(person: person, site: site)
                // A first read as slow as a real one, so Home's skeleton shows.
                try? await Task.sleep(for: .milliseconds(1200))
                guard isCurrentAuth(attempt) else { return }
                await refreshAll()
            }
        }
    }

    func finishOAuthForTesting(
        exchange: (String, String) async throws -> OAuthTokens, save: (OAuthTokens) -> Bool
    ) async {
        guard let site, let pkce = try? OAuthPKCE(),
              let callback = URL(string: "itsl-itslearning://login?state=fixture&code=fixture") else { return }
        await finishOAuth(redirect: callback, site: site, state: "fixture", pkce: pkce, attempt: authGeneration,
                          exchange: exchange, save: save)
    }

    func useOAuthForTesting(_ tokens: OAuthTokens, recovery: SessionRecovery? = nil) {
        guard let site else { return }
        useOAuth(tokens, site: site)
        if let recovery { self.recovery = recovery }
    }

    func setSessionNoticeForTesting(_ notice: String?) { sessionNotice = notice }

    func installWebsiteIdentityForTesting(_ person: Person) async {
        guard let site else { return }
        await enter(person: person, site: site)
    }

    func installVerifiedIdentityForTesting(_ person: Person) async {
        guard let site else { return }
        await installVerifiedIdentity(person, site: site)
    }


    /// As when the saved sign-in cannot be read at launch.
    func putAccountAwayForTesting() {
        resetAccountState()
        authState = .signingIn
    }

    func waitForSearchReadyForTesting() async {
        await startupSearchTask?.value
        await backgroundRefreshTask?.value
        await searchDocumentWorker?.value
    }

    func waitForDocumentSearchForTesting() async {
        await searchDocumentWorker?.value
    }

    func cleanupForTesting() async {
        pollTask?.cancel()
        pollTask = nil
        backgroundRefreshTask?.cancel()
        backgroundRefreshTask = nil
        startupSearchTask?.cancel()
        startupSearchTask = nil
        searchDocumentWorker?.cancel()
        await searchDocumentWorker?.value
        searchDocumentWorker = nil
        searchOCRBatch?.cancel()
        searchOCRBatch = nil
        resetAccountState()
        if let isolatedStorageRoot { try? Self.removeIfPresent(isolatedStorageRoot) }
    }
    #endif
}
