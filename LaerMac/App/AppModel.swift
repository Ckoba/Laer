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
        return await Cache(courses: courses, tasks: tasks, starred: starred, assets: assets)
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
    private(set) var site: Site?
    private(set) var webSession: WebSession?
    /// The sessions hosted-file fetches use; tests answer them with synthetic data.
    let hostedNetwork: HostedNetwork
    var siteError: String?
    var isResolvingSite = false
    /// The public institution list, read once when the picker shows, for suggestions as the person types.
    private(set) var siteList: [Site] = []
    @ObservationIgnored private var directoryLoadTask: Task<[Site], Error>?
    private(set) var sessionNotice: String?
    /// The sign-in page couldn't load, usually because there's no connection.
    private(set) var signInLoadFailed = false
    private(set) var usesWebsiteSignIn = false
    private(set) var offersWebsiteSignIn = false
    private(set) var isSigningIn = false
    private(set) var isEndingSession = false
    private(set) var signInStatus: String?
    var confirmsRemovingLocalData = false

    /// Shared by the main window and the menu bar, including when the window is closed.
    @ObservationIgnored private(set) lazy var navigation = Navigation(model: self)
    var selection: Selection? { navigation.selection }
    /// The file showing in the right panel. Setting one adds its tab.
    var viewerItem: ViewerItem? {
        didSet {
            guard let viewerItem else { return }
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
    private(set) var viewerTabs: [ViewerItem] = []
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
        if viewerItem?.openingID == openingID {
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
        if viewerItem?.id == tab.id {
            viewerItem = tab
        } else {
            viewerTabs[index] = tab
        }
    }

    var viewerWidth: CGFloat?
    @ObservationIgnored var readingPrefetch: Task<Void, Never>?
    /// The file row under the pointer and the one link lookup in flight. See `pointer(_:isOver:)`.
    @ObservationIgnored private var pointedResource: Resource?
    @ObservationIgnored private var pointerDwell: Task<Void, Never>?
    @ObservationIgnored private var linkLookup: (resource: Resource, byPointer: Bool, task: Task<Bool, Never>)?
    /// Unsaved files on screen in an open folder or lesson, looked up after the pointer's row.
    @ObservationIgnored private var visibleLookups: (place: String, queue: [Resource]) = ("", [])

    static let fetchesAheadKey = "LaerFetchFilesAhead"
    static let optionalFeaturesAskedKey = "LaerOptionalFeaturesAsked"
    /// Off until turned on in onboarding or Settings: links are found and readings saved before a click.
    var fetchesAhead: Bool { UserDefaults.standard.bool(forKey: Self.fetchesAheadKey) }
    private(set) var hasSeenOptionalFeaturesPrompt: Bool = UserDefaults.standard.bool(forKey: AppModel.optionalFeaturesAskedKey)

    /// Shown once as a non-invasive corner card after sign-in so optional features stay opt-in.
    var shouldPromptOptionalFeatures: Bool {
        guard case .ready = authState, !hasSeenOptionalFeaturesPrompt else { return false }
        if ProcessInfo.processInfo.arguments.contains("-LaerUITestReset") { return false }
        return !usesIsolatedStorage
    }

    func setFetchesAhead(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.fetchesAheadKey)
        if !enabled {
            stopFetchingAhead()
        } else if case .ready = authState {
            Task { await saveUpcomingReadings() }
        }
    }

    func dismissOptionalFeaturesPrompt(fetchAhead: Bool, lectureBriefs: Bool) async {
        hasSeenOptionalFeaturesPrompt = true
        UserDefaults.standard.set(true, forKey: Self.optionalFeaturesAskedKey)
        briefs.markAsked()
        setFetchesAhead(fetchAhead)
        if briefs.isAvailable {
            await setOnDeviceBriefs(lectureBriefs)
        }
    }
    /// Links the person keeps on Home and in the menu bar, such as exam or mail sites. See `AppModel+Home`.
    var studyLinks: [StudyLink] = StudyLink.saved()
    var examPlan = ExamPlanState()
    @ObservationIgnored var examPlanTask: Task<Void, Never>?
    @ObservationIgnored var examPlanGeneration = 0
    var viewerIsFull = false
    /// Office-to-PDF conversion for the viewer, look-ahead and Lecture briefs.
    let office = OfficeConversions()
    /// Files opened in the viewer, newest first, for the New tab page. See `AppModel+NewTab`.
    var recentFiles: [RecentFile] = []
    var recentFilesPersonId: Int?
    var starredIds: Set<Int> = []
    var searchIndex: SearchDatabase?
    var searchIndexFailed = false
    var searchCoverageIncomplete = true
    var searchRevision = 0
    @ObservationIgnored var searchDocumentWorker: Task<Void, Never>?
    @ObservationIgnored var searchDocumentQueue: [String: SearchDocumentWork] = [:]
    @ObservationIgnored var searchOCRBatch: Task<DocumentOCRBatch, Error>?
    var searchOCRIsRunning = false
    var searchOCRIsClearing = false
    var searchOCRPowerPaused = ProcessInfo.processInfo.isLowPowerModeEnabled
    var searchIndexedAt: Date?
    var isIndexing = false
    private(set) var courses: [Course] = []
    private(set) var coursesState = CollectionState()
    private(set) var updates: [Int: [CourseUpdate]] = [:]
    private(set) var updatesState: [Int: CollectionState] = [:]
    private(set) var plans: [Int: [PlanPreview]] = [:]
    private(set) var plansState: [Int: CollectionState] = [:]
    static let activePlanLoadLimit = 16
    @ObservationIgnored private var activePlansLoad: (courseIds: Set<Int>, task: Task<Void, Never>)?
    /// A course's topics in the order itslearning lists them. Plans group under these on the Plans tab.
    private(set) var topics: [Int: [Topic]] = [:]
    private var topicsRefreshedAt: [Int: Date] = [:]
    /// Briefs made on this Mac from saved readings. See `AppModel+Briefs`.
    let briefs = LectureBriefs()
    private(set) var unreadThreadCount: Int?
    /// Counts each refresh of everything, so screens holding their own data, such as the bell, refresh with it.
    private(set) var refreshAllCount = 0
    private(set) var tasks: [StudyTask] = []
    private(set) var tasksState = CollectionState()
    let scheduleWeeks = ScheduleWeeks()
    private(set) var resources: [String: [Resource]] = [:]
    private(set) var resourcesState: [String: CollectionState] = [:]
    private(set) var downloadStates = FileValues<DownloadState>()
    private(set) var submittingAssignments: Set<Int> = []
    private(set) var savedAssets = FileValues<LocalAsset>()
    private struct PendingDownload {
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Void, Never>]
    }

    @ObservationIgnored private var pendingDownloads: [String: PendingDownload] = [:]
    @ObservationIgnored private var downloadsToKeep: Set<String> = []

    /// Each account has its own store, so a new one means another account: navigation starts again at Home.
    private(set) var snapshots: SnapshotStore? {
        didSet { if snapshots !== oldValue { navigation.resetForAccount() } }
    }
    private(set) var downloads: DownloadStore?
    private let coordinator = RefreshCoordinator()
    private var recovery: SessionRecovery?
    private var generation = 0
    private(set) var authGeneration = 0
    private var isSwitchingAccount = false
    private var isVerifyingStartup = false
    @ObservationIgnored private var startupTask: Task<Void, Never>?
    private var checkingGeneration: Int?
    private var ephemeralRoot: URL?
    private let oauthPresentation = OAuthPresentationContext()
    @ObservationIgnored private var oauthSession: ASWebAuthenticationSession?
    @ObservationIgnored private var fileSessionTask: Task<Void, Never>?
    @ObservationIgnored private var refreshAllTask: Task<Void, Never>?
    private var bearer: BearerTransport?
    private var tokenBox: TokenBox?
    private let courseFileFetch: FileOpen.Fetch?
    private let injectedTransport: (any ReadTransport)?
    private let isolatedStorageRoot: URL?
    private let restoreInjectedSession: (@MainActor () -> Void)?
    private var websiteSessionVerified = false
    private var pollTask: Task<Void, Never>?
    private var startupSearchTask: Task<Void, Never>?
    private var backgroundRefreshTask: Task<Void, Never>?

    /// A tunable default, not a documented service limit. Staleness is `SnapshotFreshness`.
    private let pollInterval: Duration = .seconds(5 * 60)

    private static let siteKey = "selectedSite"
    private static let personKey = "lastPerson"

    init() {
        hostedNetwork = .live
        courseFileFetch = nil
        injectedTransport = nil
        isolatedStorageRoot = nil
        restoreInjectedSession = nil
        Perf.begin()
        let defaults = UserDefaults.standard
        _ = Self.sweepTemporarySessionFolders()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let root = self?.ephemeralRoot else { return }
                try? Self.removeIfPresent(root)
                self?.ephemeralRoot = nil
            }
        }
        // Tests start as a first run without touching the real saved institution.
        if defaults.bool(forKey: "LaerUITestReset") { return }
        if let data = defaults.data(forKey: Self.siteKey),
           let saved = try? JSONDecoder().decode(Site.self, from: data) {
            authState = .launching
            // The main actor may be busy opening the window. Warm the local reads now.
            let startup = Self.cachedPerson(defaults).map { person in
                let storage = AccountStorage(root: Self.storageRoot(), accountKey: "\(saved.customerId)-\(person.personId)")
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
            Task { await chooseSite(shortName: preset) }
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
        let task = Task { try await SiteDirectory().allSites() }
        directoryLoadTask = task
        defer { directoryLoadTask = nil }
        if let sites = try? await task.value { siteList = sites }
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
    func chooseSite(shortName: String, fallback: Site? = nil) async {
        guard !isResolvingSite else { return }
        isResolvingSite = true
        siteError = nil
        defer { isResolvingSite = false }
        do {
            let site = try await SiteDirectory().site(shortName: shortName)
            saveChosen(site)
            await open(site: site)
        } catch APIError.notFound {
            if let fallback {
                saveChosen(fallback)
                await open(site: fallback)
            } else {
                siteError = "No itslearning site has that name."
            }
        } catch {
            siteError = "The site lookup failed. Check your connection and try again."
        }
    }

    private static func cachedPerson(_ defaults: UserDefaults) -> Person? {
        guard let data = defaults.data(forKey: personKey),
              let person = try? JSONDecoder().decode(Person.self, from: data), person.personId != 0 else { return nil }
        return person
    }

    private static func readTokens(for site: Site) -> Task<OAuthTokens?, Never> {
        let vault = TokenVault(site: site)
        return Task.detached(priority: .userInitiated) { vault.load() }
    }

    private func open(
        site: Site, startup: StartupAccount? = nil, keychainRead: Task<OAuthTokens?, Never>? = nil
    ) async {
        let attempt = authGeneration
        self.site = site
        let session = makeWebSession(site: site)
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
            if keychainRead == nil, (NSApp.keyWindow ?? NSApp.mainWindow) != nil { beginSignIn() }
        }
    }

    private func makeWebSession(site: Site) -> WebSession {
        let session = WebSession(site: site)
        session.onNavigationFinished = { [weak self, weak session] in
            guard let self, let session, self.webSession === session else { return }
            Task { await self.checkSession() }
        }
        session.onLoadFailed = { [weak self, weak session] in
            guard let self, let session, self.webSession === session, self.usesWebsiteSignIn else { return }
            self.signInLoadFailed = true
        }
        return session
    }

    private func isCurrentAuth(_ attempt: Int) -> Bool {
        attempt == authGeneration && !isEndingSession && !Task.isCancelled
    }

    private func startOAuthSignIn(site: Site, attempt: Int) {
        let state = UUID().uuidString
        guard let pkce = try? OAuthPKCE(), let url = OAuthClient.authorizeURL(site: site, state: state, pkce: pkce) else {
            isSigningIn = false
            offerWebsiteSignIn(status: "Couldn’t start sign-in. Try again.")
            return
        }
        let session = ASWebAuthenticationSession(
            url: url, callbackURLScheme: OAuthClient.redirectScheme,
            completionHandler: Self.oauthCompletion { [weak self] redirect, didCancel in
                guard let self, self.isCurrentAuth(attempt) else { return }
                defer {
                    if self.authGeneration == attempt {
                        self.oauthSession = nil
                        self.isSigningIn = false
                    }
                }
                guard let redirect else {
                    self.offerWebsiteSignIn(status: didCancel ? nil : "Couldn’t open sign-in. Try again.")
                    return
                }
                await self.finishOAuth(redirect: redirect, site: site, state: state, pkce: pkce, attempt: attempt)
            }
        )
        session.presentationContextProvider = oauthPresentation
        session.prefersEphemeralWebBrowserSession = false
        oauthSession = session
        if !session.start() {
            oauthSession = nil
            isSigningIn = false
            offerWebsiteSignIn(status: "Couldn’t open sign-in. Try again.")
        }
    }

    private func offerWebsiteSignIn(status: String?) {
        offersWebsiteSignIn = true
        signInStatus = status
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
                offerWebsiteSignIn(status: "Laer couldn’t save your sign-in to the Keychain.")
                return
            }
            useOAuth(tokens, site: site)
            await verifyOAuthSession(site: site, attempt: attempt)
        } catch {
            guard isCurrentAuth(attempt) else { return }
            offerWebsiteSignIn(status: "Sign-in couldn’t be completed. Try again.")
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
        let client = ItslearningClient(transport: bearer)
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
            await refreshAll()
            guard isCurrentAuth(attempt) else { return }
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "LaerRunProbe"), let webSession {
                UserDefaults.standard.removeObject(forKey: "LaerVaultRestored")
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
                offersWebsiteSignIn = isSigningIn
            }
        } catch {
            guard isCurrentAuth(attempt) else { return }
            log.notice("verify failed: \(String(describing: type(of: error)), privacy: .public)")
            if case .ready = authState {
                // Keep the ready state when a background verification hits a transient error.
            } else {
                authState = .signingIn
                signInStatus = "Laer couldn’t verify your sign-in. Try again."
                offersWebsiteSignIn = isSigningIn
            }
        }
    }

    func beginWebsiteSignIn() {
        guard let site, !isEndingSession else { return }
        let attempt = startSignInAttempt(website: true)
        let previousRecovery = recovery
        Task {
            await previousRecovery?.invalidateAll()
            guard isCurrentAuth(attempt) else { return }
            recovery = nil
            await startWebsiteSession(site: site, attempt: attempt)
        }
    }

    /// The fallback uses only the app's own website session.
    private func startWebsiteSession(site: Site, attempt: Int) async {
        tokenBox = nil
        bearer = nil
        let session = makeWebSession(site: site)
        webSession = session
        recovery = SessionRecovery { [weak self] in
            guard let self else { throw APIError.signedOut }
            try await self.renewSession()
        }
        let restored = await SessionVault(site: site).restore(into: session.cookieStore)
        guard isCurrentAuth(attempt) else { return }
        #if DEBUG
        UserDefaults.standard.set(restored > 0, forKey: "LaerVaultRestored")
        #else
        _ = restored
        #endif
        await session.loadSiteAndWait()
        guard isCurrentAuth(attempt) else { return }
        await checkSession()
    }

    /// First try the identity route. The website may accept course reads while rejecting identity.
    private func checkSession() async {
        let attempt = authGeneration
        guard isCurrentAuth(attempt), usesWebsiteSignIn, bearer == nil, !websiteSessionVerified,
              let session = webSession, let site, session.isOnSiteOrigin, checkingGeneration != attempt else { return }
        checkingGeneration = attempt
        defer { if checkingGeneration == attempt { checkingGeneration = nil } }
        let client = ItslearningClient(transport: WebKitTransport(session: session))
        let identity = try? await client.person()
        guard isCurrentAuth(attempt), session.isOnSiteOrigin else { return }
        let person: Person
        if let identity, identity.personId > 0 {
            person = identity
        } else {
            guard await Self.hasValidSession(session), isCurrentAuth(attempt), session.isOnSiteOrigin else { return }
            person = Person(personId: 0)
        }
        let saved = await SessionVault(site: site).save(from: session.cookieStore) {
            self.isCurrentAuth(attempt)
        }
        guard isCurrentAuth(attempt) else { return }
        signInStatus = nil
        sessionNotice = saved ? nil : "Laer couldn’t save your website session to the Keychain."
        await enter(person: person, site: site)
        guard isCurrentAuth(attempt) else { return }
        session.noteFileSession(ifCurrent: session.fileSessionRevision)
        websiteSessionVerified = true
        await refreshAll()
        #if DEBUG
        if isCurrentAuth(attempt), UserDefaults.standard.bool(forKey: "LaerRunProbe") {
            await RouteProbe(session: session).run()
        }
        #endif
    }

    /// Reloads the site once. Any further need to sign in goes to the user.
    private func renewSession() async throws {
        guard usesWebsiteSignIn, let session = webSession else { throw APIError.signedOut }
        let attempt = authGeneration
        await session.loadSiteAndWait()
        guard isCurrentAuth(attempt), session.isOnSiteOrigin, await Self.hasValidSession(session),
              isCurrentAuth(attempt) else { throw APIError.signedOut }
    }

    private static func hasValidSession(_ session: WebSession) async -> Bool {
        (try? await ItslearningClient(transport: WebKitTransport(session: session)).sessionIsValid()) == true
    }

    private func installVerifiedIdentity(_ person: Person, site: Site) async {
        if case .ready(let current) = authState, current.personId == person.personId {
            authState = .ready(person)
        } else {
            await enter(person: person, site: site)
        }
    }

    private func enter(person: Person, site: Site, startup: StartupAccount? = nil) async {
        let attempt = authGeneration
        if let oldStore = snapshots, startup?.storage.snapshots !== oldStore {
            isSwitchingAccount = true
            authState = .launching
            cancelAccountWork()
            let nextGeneration = await coordinator.invalidateAll()
            guard isCurrentAuth(attempt) else { return }
            generation = nextGeneration
            if let ephemeralRoot {
                await wipeAccount(snapshots: oldStore, downloads: downloads, briefs: briefs.store)
                guard isCurrentAuth(attempt) else { return }
                try? Self.removeIfPresent(ephemeralRoot)
                self.ephemeralRoot = nil
            } else {
                try? await oldStore.retire()
                guard isCurrentAuth(attempt) else { return }
            }
            resetAccountState()
            isSwitchingAccount = false
        }
        let root: URL
        if person.personId == 0 {
            root = FileManager.default.temporaryDirectory.appending(path: "LaerEphemeral-\(UUID().uuidString)")
            ephemeralRoot = root
            if !usesIsolatedStorage { UserDefaults.standard.removeObject(forKey: Self.personKey) }
        } else {
            root = localDataRoot
            if !usesIsolatedStorage {
                loadRecentFiles(personId: person.personId)
                if let data = try? JSONEncoder().encode(person) {
                    UserDefaults.standard.set(data, forKey: Self.personKey)
                }
            }
        }
        let accountKey = "\(site.customerId)-\(person.personId)"
        let storage = startup?.storage ?? AccountStorage(root: root, accountKey: accountKey)
        snapshots = storage.snapshots
        let store = storage.downloads
        downloads = store
        async let openBriefs: Void = briefs.open(root: root, accountKey: accountKey)
        let cache = if let startup { await startup.cache.value } else { await storage.loadCache() }
        await openBriefs
        guard isCurrentAuth(attempt), store === downloads else { return }
        applyCachedAccountData(cache)
        for asset in cache.assets where !asset.id.hasPrefix(Self.messageAttachmentPrefix) {
            savedAssets[asset.id] = asset
        }
        Perf.mark("cache loaded")
        authState = .ready(person)
        Perf.mark("ready shown")
        startPolling()
        startupSearchTask?.cancel()
        startupSearchTask = Task(priority: .utility) { [weak self] in
            guard let self, self.downloads === store, !Task.isCancelled else { return }
            await self.loadSearchIndex()
            Perf.mark("startup search loaded")
        }
    }

    func retrySignInPage() {
        if usesWebsiteSignIn { beginWebsiteSignIn() } else { beginSignIn() }
    }

    func closeViewer() {
        viewerItem = nil
        viewerTabs = []
        viewerIsFull = false
    }

    func closeTab(_ item: ViewerItem) {
        guard let index = viewerTabs.firstIndex(where: { $0.id == item.id }) else { return }
        viewerTabs.remove(at: index)
        if viewerItem?.id == item.id {
            if viewerTabs.isEmpty {
                closeViewer()
            } else {
                viewerItem = viewerTabs[min(index, viewerTabs.count - 1)]
            }
        }
    }

    func beginSignIn() {
        guard !isEndingSession else { return }
        if let restoreInjectedSession {
            authGeneration += 1
            sessionNotice = nil
            restoreInjectedSession()
            Task { await refreshAll() }
            return
        }
        guard let site else { return }
        let attempt = startSignInAttempt(website: false)
        let previousRecovery = recovery
        Task {
            await previousRecovery?.invalidateAll()
            guard isCurrentAuth(attempt) else { return }
            recovery = nil
            webSession = makeWebSession(site: site)
            startOAuthSignIn(site: site, attempt: attempt)
        }
    }

    private func startSignInAttempt(website: Bool) -> Int {
        authGeneration += 1
        oauthSession?.cancel()
        oauthSession = nil
        bearer = nil
        tokenBox = nil
        sessionNotice = nil
        signInStatus = nil
        signInLoadFailed = false
        offersWebsiteSignIn = false
        isVerifyingStartup = false
        websiteSessionVerified = false
        isSwitchingAccount = false
        usesWebsiteSignIn = website
        isSigningIn = !website
        AvatarLoader.shared.reset()
        webSession?.invalidateFileSession()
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
        usesWebsiteSignIn = false
        offersWebsiteSignIn = false
        confirmsRemovingLocalData = false
        isVerifyingStartup = false
        websiteSessionVerified = false
        isSwitchingAccount = false
        authState = .launching
        let oldRecovery = recovery
        let oldSession = webSession
        let oldSnapshots = snapshots
        let oldDownloads = downloads
        let oldBriefs = briefs.store
        let temporary = ephemeralRoot
        ephemeralRoot = nil
        recovery = nil
        webSession = nil
        bearer = nil
        tokenBox = nil
        if !usesIsolatedStorage { forgetRecentFiles() }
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

        var removedFiles = true
        if !usesIsolatedStorage {
            do { try await CourseImageDiskCache.shared.clear() } catch { removedFiles = false }
        }
        if removeLocalData || temporary != nil {
            if !(await wipeAccount(snapshots: oldSnapshots, downloads: oldDownloads, briefs: oldBriefs)) { removedFiles = false }
        } else {
            do { try await oldSnapshots?.retire() } catch { removedFiles = false }
        }
        if let temporary {
            do { try Self.removeIfPresent(temporary) } catch { removedFiles = false }
        }
        if removeLocalData {
            do { try Self.removeIfPresent(localDataRoot.appending(path: "Accounts")) } catch { removedFiles = false }
            do { try Self.removeIfPresent(localDataRoot.appending(path: "ExamPlan.pdf")) } catch { removedFiles = false }
            if !Self.sweepTemporarySessionFolders() { removedFiles = false }
            if !usesIsolatedStorage {
                URLCache.shared.removeAllCachedResponses()
                for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("recentFiles-") {
                    UserDefaults.standard.removeObject(forKey: key)
                }
                examPlanAddress = nil
            }
        }
        signInLoadFailed = false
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
        if case .ready(let person) = authState { return person.personId > 0 }
        return false
    }

    private static func removeIfPresent(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    @discardableResult
    static func sweepTemporarySessionFolders(in directory: URL = FileManager.default.temporaryDirectory) -> Bool {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants]
        ) else { return true }
        var removedAll = true
        for entry in entries {
            let name = entry.lastPathComponent
            if name.hasPrefix("LaerEphemeral-") || name.hasPrefix("LaerOffice-") || name == FileAcquirer.playbackStagingDirectoryName {
                do { try FileManager.default.removeItem(at: entry) } catch { removedAll = false }
            }
        }
        return removedAll
    }

    var localDataRoot: URL { isolatedStorageRoot ?? Self.storageRoot() }

    var usesIsolatedStorage: Bool { isolatedStorageRoot != nil }

    var examPlanRoot: URL { ephemeralRoot ?? localDataRoot }

    private func cancelAccountWork() {
        activePlansLoad?.task.cancel()
        activePlansLoad = nil
        CourseImageLoader.shared.reset()
        fileSessionTask?.cancel()
        fileSessionTask = nil
        pollTask?.cancel()
        pollTask = nil
        refreshAllTask?.cancel()
        refreshAllTask = nil
        stopFetchingAhead()
        cancelExamPlan()
        pointedResource = nil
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
        tasksState = CollectionState()
        scheduleWeeks.reset()
        resources = [:]
        resourcesState = [:]
        for download in pendingDownloads.values {
            for waiter in download.waiters.values { waiter.resume() }
        }
        pendingDownloads = [:]
        downloadsToKeep = []
        downloadStates = FileValues()
        submittingAssignments = []
        savedAssets = FileValues()
        closeViewer()
        office.reset()
        recentFiles = []
        recentFilesPersonId = nil
        starredIds = []
        searchIndex = nil
        searchIndexedAt = nil
        searchIndexFailed = false
        searchCoverageIncomplete = true
        searchRevision = 0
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
    func makeTransport() -> (any ReadTransport)? {
        if let injectedTransport { return injectedTransport }
        if let bearer { return bearer }
        guard usesWebsiteSignIn, let session = webSession else { return nil }
        return WebKitTransport(session: session)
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
        let session = CollectionSession(self)
        if isStale(coursesState) { await refreshCourses() }
        guard session.isCurrent(self) else { return }
        if isStale(tasksState) { await refreshTasks() }
        guard session.isCurrent(self) else { return }
        if case .course(let id) = selection, isStale(updatesState[id] ?? CollectionState()) {
            await refreshUpdates(courseId: id)
        }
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

    func fetch<Record>(_ collection: SnapshotCollection<Record>) async throws -> PagedResult<Record> {
        try await fetch(key: collection.readKey, usesProfileTimeZone: collection.usesProfileTimeZone) {
            try await collection.read($0)
        }
    }

    /// One user action, one attempt. Writes skip coalescing, retry and replay, and need the OAuth route.
    func write<T: Sendable>(_ work: @escaping @Sendable (ItslearningWriter) async throws -> T) async throws -> T {
        guard let transport = makeTransport() as? any WriteTransport else { throw WriteError.unavailable }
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
        switch await read(.tasks, session: session) {
        case .loaded(let saved):
            tasks = saved.records
            tasksState = CollectionState(saved)
            await indexSearchGroup("tasks", hits: saved.records.map(Self.taskSearchHit), complete: !saved.isIncomplete, store: session.store)
        case .failed(let message): tasksState.phase = .failed(message)
        case .unchanged: break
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
        guard case .ready = authState, updatesState[courseId]?.phase != .loading, !Task.isCancelled else { return }
        updatesState[courseId, default: CollectionState()].phase = .loading
        defer {
            if session.matches(self), updatesState[courseId]?.phase == .loading { updatesState[courseId]?.phase = .idle }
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
        await loadPlans(courseIds: [courseId], force: force)
        // A link can need this result while the shared batch still owns the course's read.
        if session.isCurrent(self), plansState[courseId]?.phase == .loading,
           let activePlansLoad, activePlansLoad.courseIds.contains(courseId) {
            await activePlansLoad.task.value
        }
    }

    /// Home, startup and the menu bar share the same first batch of active courses.
    func loadActivePlans() async {
        guard !Task.isCancelled else { return }
        if let activePlansLoad { return await activePlansLoad.task.value }
        let ids = Set(activeCourses.prefix(Self.activePlanLoadLimit).map(\.courseId))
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

        let missing = courseIds.filter { plans[$0] == nil && plansState[$0]?.phase != .loading }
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
            let newSnapshots = cached.filter { plans[$0.key] == nil && plansState[$0.key]?.phase != .loading }
            if !newSnapshots.isEmpty {
                plans.merge(newSnapshots.mapValues(\.records)) { current, _ in current }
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
        let reads = await withTaskGroup(of: (Int, CollectionRead<PlanPreview>).self) { group in
            for id in pending {
                group.addTask { (id, await self.read(.plans(courseId: id), session: session)) }
            }
            var reads: [Int: CollectionRead<PlanPreview>] = [:]
            for await (id, read) in group { reads[id] = read }
            return reads
        }
        guard session.matches(self) else { return }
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
        for (id, saved) in loaded {
            await indexFreshRead(session: session) {
                await self.indexPlans(PagedResult(items: saved.records, isComplete: !saved.isIncomplete), courseId: id, store: session.store)
            }
        }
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

    static func folderKeyPrefix(courseId: Int) -> String { SnapshotCollection.folderKeyPrefix(courseId: courseId) }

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
        guard session.isCurrent(self), case .ready = authState, resourcesState[key]?.phase != .loading else { return }
        resourcesState[key, default: CollectionState()].phase = .loading
        defer {
            if session.matches(self), resourcesState[key]?.phase == .loading { resourcesState[key]?.phase = .idle }
        }
        switch await read(folder, session: session) {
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

    func openMessageAttachment(_ message: InstantMessage, threadId: Int) async {
        let messageId = message.messageId
        let key = Self.messageAttachmentKey(messageId)
        guard downloadStates[key] != .downloading, case .ready = authState,
              let downloads, let origin = site?.baseURL, let url = absoluteURL(message.attachmentUrl),
              ItslearningHosts.isHostedFile(url, site: origin) else { return }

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
                guard downloads === self.downloads else { return }
                let staged = try await stageMessageAttachment(
                    at: url, origin: origin, threadId: threadId, messageId: messageId, store: downloads
                )
                Perf.mark("message attachment acquired")
                defer { try? FileManager.default.removeItem(at: staged.file) }
                try Task.checkCancellation()
                guard downloads === self.downloads else { return }
                asset = try await downloads.commit(
                    stagedFile: staged.file, resourceKey: key,
                    suggestedName: name ?? staged.suggestedName ?? String(localized: "Attachment"),
                    contentType: staged.contentType, at: Date()
                )
            }
            try Task.checkCancellation()
            guard downloads === self.downloads, let file = downloads.fileURLIfPresent(for: asset) else { return }
            viewerItem = ViewerItem(id: key, title: asset.displayName, fileURL: file)
            Perf.mark("message attachment shown")
        } catch {
            guard downloads === self.downloads else { return }
            switch error {
            case is CancellationError: break
            case FileAcquirerError.websiteOnly, DownloadError.notADocument:
                downloadStates[key] = .websiteOnly
            default:
                downloadStates[key] = .failed("The attachment couldn’t be opened.")
            }
        }
    }

    private func stageMessageAttachment(
        at url: URL, origin: URL, threadId: Int, messageId: Int64, store: DownloadStore
    ) async throws -> FileAcquirer.Staged {
        guard let files = hostedFiles(store: store) else { throw CancellationError() }
        if let staged = try await files.stage(url) { return staged }
        try files.ensureCurrent()
        if !ItslearningHosts.sameOrigin(url, origin), messageId < Int64.max {
            // A download URL in a cached message may have expired. Refresh just this message and retry once.
            let page = try await fetch(key: "message-attachment-refresh:\(messageId)") {
                try await $0.messages(threadId: threadId, before: messageId + 1, pageSize: 2)
            }
            try files.ensureCurrent()
            if let message = page.messages.first(where: { $0.messageId == messageId && $0.isDeleted != true }),
               let fresh = absoluteURL(message.attachmentUrl), fresh != url,
               let staged = try await files.fetch(fresh) {
                return staged
            }
        }
        throw FileAcquirerError.websiteOnly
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
        guard downloadStates[key] != .downloading, case .ready = authState,
              let downloads else { return }
        let name = file.name.flatMap { $0.isBlank ? nil : $0 }
        let account = CollectionSession(self)
        let place = selection
        downloadStates[key] = .downloading
        defer {
            if downloads === self.downloads, downloadStates[key] == .downloading {
                downloadStates[key] = .idle
            }
        }
        do {
            let asset: LocalAsset
            if let saved = await savedContentFile(file, blockId: blockId, key: key, store: downloads) {
                asset = saved
            } else {
                try Task.checkCancellation()
                guard account.isCurrent(self), downloads === self.downloads else { return }
                guard let url = contentFileURL(file), let files = hostedFiles(store: downloads),
                      let staged = try await files.stage(url) else { throw FileAcquirerError.websiteOnly }
                defer { try? FileManager.default.removeItem(at: staged.file) }
                try Task.checkCancellation()
                guard downloads === self.downloads else { return }
                asset = try await downloads.commit(
                    stagedFile: staged.file, resourceKey: key,
                    suggestedName: name ?? staged.suggestedName ?? String(localized: "File"),
                    contentType: staged.contentType, at: Date()
                )
            }
            try Task.checkCancellation()
            guard downloads === self.downloads, account.isCurrent(self) else { return }
            savedAssets[asset.id] = asset
            // A slow read doesn't pull the reader open after the person has moved on.
            guard selection == place, let shown = downloads.fileURLIfPresent(for: asset) else { return }
            viewerItem = ViewerItem(id: key, title: asset.displayName, fileURL: shown)
        } catch {
            guard downloads === self.downloads else { return }
            switch error {
            case is CancellationError: break
            case FileAcquirerError.websiteOnly, DownloadError.notADocument:
                downloadStates[key] = .websiteOnly
            default:
                downloadStates[key] = .failed("The file couldn’t be opened.")
            }
        }
    }

    /// The pointer rests on a file row that isn't saved. After a short pause its download link is
    /// found, so a click only has to fetch the bytes. One lookup runs at a time; when it ends, the
    /// row under the pointer by then gets the next one.
    func pointer(_ resource: Resource, isOver: Bool) {
        guard isOver, fetchesAhead else {
            if pointedResource?.id == resource.id {
                pointedResource = nil
                pointerDwell?.cancel()
            }
            return
        }
        pointedResource = resource
        pointerDwell?.cancel()
        guard needsLinkLookup(resource) else { return }
        pointerDwell = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self, !Task.isCancelled, needsLinkLookup(resource) else { return }
            // The row under the pointer goes before the rest of the screen.
            if let current = linkLookup, !current.byPointer, current.resource.id != resource.id {
                current.task.cancel()
                linkLookup = nil
                visibleLookups.queue.insert(current.resource, at: 0)
            }
            lookUpLinkAhead(resource, byPointer: true)
        }
    }

    /// A folder or lesson opened: its first unsaved files are looked up one at a time, so a click
    /// without a pause on the row is quick too. Leaving the place drops the rest.
    func lookUpLinksAhead(for resources: [Resource], place: String) {
        guard fetchesAhead else { return }
        visibleLookups = (place, Array(resources.filter(needsLinkLookup).prefix(8)))
        continueLookups()
    }

    func stopLinksAhead(place: String) {
        guard visibleLookups.place == place else { return }
        visibleLookups = ("", [])
    }

    /// Settings turned this off: nothing more is looked up or saved ahead.
    func stopFetchingAhead() {
        cancelLinkLookups()
        readingPrefetch?.cancel()
        readingPrefetch = nil
    }

    private func cancelLinkLookups() {
        visibleLookups = ("", [])
        pointerDwell?.cancel()
        linkLookup?.task.cancel()
        linkLookup = nil
    }

    private func needsLinkLookup(_ resource: Resource) -> Bool {
        guard fetchesAhead, case .ready = authState, savedAssets[resource.id] == nil,
              downloadStates[resource.id] == nil, let session = webSession else { return false }
        return FileAcquirer.canResolveAhead(resource, in: session)
    }

    private func lookUpLinkAhead(_ resource: Resource, byPointer: Bool) {
        guard linkLookup == nil, needsLinkLookup(resource), let session = webSession,
              let client = makeClient() else { return }
        let task = Task { [weak self] in
            let finished = await FileAcquirer(session: session, client: client).resolveAhead(resource)
            guard let self, linkLookup?.resource.id == resource.id else { return finished }
            linkLookup = nil
            continueLookups()
            return finished
        }
        linkLookup = (resource, byPointer, task)
    }

    private func continueLookups() {
        guard linkLookup == nil else { return }
        if let pointed = pointedResource, needsLinkLookup(pointed) {
            lookUpLinkAhead(pointed, byPointer: true)
            return
        }
        while linkLookup == nil, !visibleLookups.queue.isEmpty {
            lookUpLinkAhead(visibleLookups.queue.removeFirst(), byPointer: false)
        }
    }

    func download(
        _ resource: Resource, onPDFPage: FileAcquirer.PDFPageReady? = nil,
        isAutoPrefetched: Bool = false, replaceExisting: Bool = false
    ) async {
        guard case .ready = authState, let downloads, !Task.isCancelled else { return }
        let key = resource.id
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
                    contentType: staged.contentType, at: Date(), isAutoPrefetched: isAutoPrefetched && !downloadsToKeep.contains(key)
                )
            }
            guard downloads === self.downloads else { return }
            savedAssets[key] = asset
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
            let lookup = self.linkLookup.flatMap { $0.resource.id == resource.id ? $0.task : nil }
            return try await FileAcquirer(session: session, client: client, onPDFPage: onPDFPage)
                .acquire(resource, after: lookup)
        }
    }

    func enforcePrefetchQuota(store: DownloadStore, maxBytes: UInt64 = 300 * 1024 * 1024) async {
        guard store === downloads else { return }
        do {
            let evicted = try await store.evictAutoPrefetchedIfNeeded(maxBytes: maxBytes)
            guard store === downloads else { return }
            for key in evicted {
                guard let asset = savedAssets[key], asset.isAutoPrefetched, store.fileURLIfPresent(for: asset) == nil else { continue }
                savedAssets[key] = nil
                searchDocumentQueue[key] = nil
                office.invalidate(key)
                let index = searchIndex
                try? await index?.removeDocument(resourceKey: key)
                guard store === downloads else { return }
                if index === searchIndex { searchRevision += 1 }
            }
        } catch {
            Logger(subsystem: "app.laer.Laer", category: "downloads").error("prefetch quota cleanup failed")
        }
    }

    /// Deletes a saved file. Only ever called from an explicit user action.
    func removeSavedFile(_ resource: Resource) async {
        guard let downloads else { return }
        let index = searchIndex
        do { try await downloads.remove(resourceKey: resource.id) } catch { return }
        guard downloads === self.downloads else { return }
        savedAssets[resource.id] = nil
        searchDocumentQueue[resource.id] = nil
        do {
            try await index?.removeDocument(resourceKey: resource.id)
            if index === searchIndex { searchRevision += 1 }
        } catch {
            if index === searchIndex { searchIndexFailed = true }
        }
        guard downloads === self.downloads else { return }
        office.invalidate(resource.id)
        // Its tab would otherwise show a file that no longer exists.
        if let tab = viewerTabs.first(where: { $0.id == resource.id }) { closeTab(tab) }
    }

    // MARK: - Isolated sessions and hosted test support

    #if DEBUG
    init(
        site: Site, transport: any ReadTransport, storageRoot: URL,
        hostedNetwork: HostedNetwork, courseFileFetch: @escaping FileOpen.Fetch,
        restoreInjectedSession: @escaping @MainActor () -> Void
    ) {
        self.site = site
        injectedTransport = transport
        isolatedStorageRoot = storageRoot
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

    func hasBearerForTesting() -> Bool { bearer != nil }

    func installWebsiteIdentityForTesting(_ person: Person) async {
        guard let site else { return }
        await enter(person: person, site: site)
    }

    func installVerifiedIdentityForTesting(_ person: Person) async {
        guard let site else { return }
        await installVerifiedIdentity(person, site: site)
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
        let ephemeral = ephemeralRoot
        ephemeralRoot = nil
        resetAccountState()
        if let ephemeral { try? Self.removeIfPresent(ephemeral) }
        if let isolatedStorageRoot { try? Self.removeIfPresent(isolatedStorageRoot) }
    }
    #endif
}
