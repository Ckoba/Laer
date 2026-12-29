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

    /// The whole list was read, so an empty one has nothing in it.
    var isWhole: Bool { lastSuccess != nil && !isIncomplete }

    /// Old enough to read again.
    var isDue: Bool { SnapshotFreshness.isDue(lastSuccess: lastSuccess) }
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

private struct StartupAccount {
    let person: Person
    let storage: AccountStorage
    let cache: Task<AccountStorage.Cache, Never>
}

/// Checks before each request of a write that its account is still the signed-in one. A message uploads its files
/// first, and must not follow once the student has left. A request already sent keeps its own answer.
private struct SessionWriteTransport: WriteTransport {
    let base: any WriteTransport
    let maySend: @MainActor @Sendable () -> Bool

    func send(_ request: ReadRequest) async throws -> ReadResponse { try await base.send(request) }

    func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
        guard await maySend() else { throw CancellationError() }
        return try await base.sendWrite(request)
    }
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

    private(set) var authState: AuthState = .choosingSite
    /// What the signed-in account's own data is kept under; nil when no one is signed in.
    var accountKey: String? {
        guard case .ready = authState else { return nil }
        return account?.key
    }

    /// A file kept for the signed-in account.
    func accountFile(_ name: String) -> URL? {
        guard case .ready = authState else { return nil }
        return account?.folder.appending(path: name)
    }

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
    /// What the app menu is asking in the main window: `.localData` or `.institution`. There is one at a time, so a newer
    /// choice takes the place of one still waiting. Nil once it is answered or its window closes.
    var accountQuestion: SettingsConfirmation?

    /// Shared by the main window and the menu bar, including when the window is closed.
    @ObservationIgnored private(set) lazy var navigation = Navigation(model: self)
    /// Each command's keyboard shortcut: its default, or the person's choice in Settings ▸ Keyboard.
    @ObservationIgnored var shortcuts = ShortcutStore()
    var selection: Selection { navigation.selection }
    /// The open files and how the reader shows them. The tabs saved for the account are its `tabs`.
    @ObservationIgnored private(set) lazy var reader = ReaderTabs(
        savedFile: { [weak self] in self?.account?.files.localFileURL(for: $0) },
        pageStopped: { [weak self] in self?.pageStopped(in: $0) },
        takesKeysOnOpen: { [weak self] in
            guard let self else { return false }
            return selection == .home || selection == .updates
        },
        changed: { [weak self] in self?.account?.tabs.changed() }
    )
    /// How long Laer must run on with the file it brought back in front before that file counts as safe to show.
    @ObservationIgnored var openTabsSettleDelay: Duration = .seconds(5)

    /// Home's column has nothing to show (the session ended with no saved week), so beside the reader it
    /// narrows to its slim width instead of taking its share of the window. Set by Home, read by the split.
    var homeColumnIsEmpty = false
    static let fetchesAheadKey = "LaerFetchFilesAhead"
    static let optionalFeaturesAskedKey = "LaerOptionalFeaturesAsked"
    /// Off until turned on in onboarding or Settings: links are found and readings saved before a click.
    var fetchesAhead: Bool { UserDefaults.standard.bool(forKey: Self.fetchesAheadKey) }

    func setFetchesAhead(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.fetchesAheadKey)
        if !enabled {
            account?.files.stopFetchingAhead()
        } else if case .ready = authState {
            Task { await account?.files.saveUpcomingReadings() }
        }
    }

    private(set) var hasSeenOptionalFeaturesPrompt: Bool = UserDefaults.standard.bool(forKey: AppModel.optionalFeaturesAskedKey)

    /// The welcome. See `Onboarding`.
    var onboarding = Onboarding()
    /// Specs drive the real decision on an isolated model with this on.
    @ObservationIgnored var showsOnboardingWithIsolatedStorage = false

    /// Shows the welcome once after the first sign-in.
    /// Fixture and UI-test runs show one only when asked (`-LaerOnboardingPreview`).
    func showOnboardingIfDue(launchPreview: String? = Onboarding.launchPreview) {
        guard case .ready = authState, onboarding.shown == nil else { return }
        #if DEBUG
        if let preview = onboarding.takeLaunchPreview(launchPreview) {
            onboarding.show(preview, isPreview: true)
            return
        }
        #endif
        if ProcessInfo.processInfo.arguments.contains("-LaerUITestReset") { return }
        if usesIsolatedStorage, !showsOnboardingWithIsolatedStorage { return }
        if let moment = onboarding.dueMoment { onboarding.show(moment) }
    }

    #if DEBUG
    /// Debug: shows the welcome again, as for a new user.
    func resetOnboardingSeen() {
        hasSeenOptionalFeaturesPrompt = false
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.optionalFeaturesAskedKey)
        defaults.removeObject(forKey: LaunchHistory.earlierInstallKey)
        onboarding.finish()
    }
    #endif

    /// Marks the welcome seen and applies the answers. A nil answer leaves that setting as it is, so
    /// nothing the person did not touch is changed (turning briefs off would delete the briefs).
    func dismissOptionalFeaturesPrompt(fetchAhead: Bool?, lectureBriefs: Bool?) async {
        hasSeenOptionalFeaturesPrompt = true
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: Self.optionalFeaturesAskedKey)
        briefs.markAsked()
        if let fetchAhead { setFetchesAhead(fetchAhead) }
        if let lectureBriefs, briefs.isAvailable {
            await setOnDeviceBriefs(lectureBriefs)
        }
    }
    /// Office-to-PDF conversion for the viewer, look-ahead and Lecture briefs.
    let office = OfficeConversions()
    /// Counts the moments saved data is checked for age: coming back to Laer, waking the Mac, and every few minutes in
    /// front. A screen that reads its own data watches this and reads again when that is old.
    private(set) var staleChecks = 0
    /// Briefs made on this Mac from saved readings. See `AppModel+Briefs`.
    let briefs = LectureBriefs()
    private(set) var unreadThreadCount: Int?
    /// Counts each refresh of everything, so screens holding their own data, such as the bell, refresh with it.
    private(set) var refreshAllCount = 0
    let scheduleWeeks = ScheduleWeeks()
    /// Marks the latest submission by the snapshots it outdates: a read that began before it is not saved.
    @ObservationIgnored private(set) var submitMarks: [String: UUID] = [:]
    /// The signed-in account's own data; nil when no one is signed in. Another account starts at Home.
    private(set) var account: Account? {
        didSet { if account !== oldValue { navigation.resetForAccount() } }
    }
    private var coordinator = RefreshCoordinator()
    private var recovery: SessionRecovery?
    private var generation = 0
    private(set) var authGeneration = 0
    private var isSwitchingAccount = false
    private var isVerifyingStartup = false
    @ObservationIgnored private var startupTask: Task<Void, Never>?
    /// The sign-in the site has named the owner of. A check that failed, as when offline, leaves it unset.
    @ObservationIgnored private var confirmedTokens: TokenBox?
    @ObservationIgnored private var ownerCheck: Task<Void, Never>?
    private let oauthPresentation = OAuthPresentationContext()
    @ObservationIgnored private var oauthSession: ASWebAuthenticationSession?
    @ObservationIgnored private var fileSessionTask: Task<Void, Never>?
    @ObservationIgnored private var refreshAllTask: Task<Void, Never>?
    private var bearer: BearerTransport? {
        // The limited transport holds the bearer (and its tokens); drop it with the bearer on sign-out.
        didSet { if bearer !== oldValue { limitedTransport = nil } }
    }
    private var tokenBox: TokenBox?
    @ObservationIgnored private(set) var courseFileFetch: FileOpen.Fetch?
    private let injectedTransport: (any ReadTransport)?
    /// The limited transport and the bearer it wraps (nil for an injected one, which never changes).
    @ObservationIgnored private var limitedTransport: (owner: ObjectIdentifier?, transport: RequestLimitTransport)?
    private let isolatedStorageRoot: URL?
    private let restoreInjectedSession: (@MainActor () -> Void)?
    private var pollTask: Task<Void, Never>?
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
                let storage = AccountStorage(root: Self.storageRoot(), site: saved, person: person)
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
            let left = account
            resetAccountState()
            authState = .signingIn
            await left?.close()
            guard isCurrentAuth(attempt) else { return }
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
        ownerCheck = nil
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
            confirmedTokens = tokenBox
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

    private var ownerIsConfirmed: Bool { tokenBox == nil || tokenBox === confirmedTokens }

    /// Waits for the check at launch, and checks again when it could not say whose the saved sign-in is: the person
    /// shown comes from the last launch, and the token may be another's. Everyone who asks meanwhile shares one check.
    private func confirmOwner() async {
        if isVerifyingStartup { await startupTask?.value }
        guard !ownerIsConfirmed, !isVerifyingStartup, let site, case .ready = authState else { return }
        if let ownerCheck { return await ownerCheck.value }
        let attempt = authGeneration
        let task = Task { await verifyOAuthSession(site: site, attempt: attempt) }
        ownerCheck = task
        await task.value
        if ownerCheck == task { ownerCheck = nil }
    }

    private func installVerifiedIdentity(_ person: Person, site: Site) async {
        if case .ready(let current) = authState, current.personId == person.personId {
            authState = .ready(person)
            account?.person = person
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
        if let left = account, left.snapshots !== startup?.storage.snapshots {
            isSwitchingAccount = true
            // A sign-in keeps its field up while the old store closes; only a switch from Home blanks it.
            if !finishesSignIn { authState = .launching }
            cancelAccountWork()
            let nextGeneration = await coordinator.invalidateAll()
            guard isCurrentAuth(attempt) else { return }
            generation = nextGeneration
            await left.close()
            guard isCurrentAuth(attempt) else { return }
            resetAccountState()
            isSwitchingAccount = false
        }
        let root = localDataRoot
        savePerson(person)
        let storage = startup?.storage ?? AccountStorage(root: root, site: site, person: person)
        let isOnlyAccount = AccountDirectory.isOnly(storage.key, root: root)
        if !usesIsolatedStorage, isOnlyAccount {
            CoursePreference.adopt(for: storage.key, in: .standard)
        }
        if !usesIsolatedStorage {
            SchoolLinks.adopt(for: storage.folder, wasSignedIn: startup != nil, root: root, in: .standard)
        }
        // Before the account, which reads what this moves into its folder.
        Self.migrateLegacyAccountState(root: root, accountKey: storage.key)
        let entered = Account(person: person, storage: storage, model: self)
        if !usesIsolatedStorage {
            entered.files.adoptRecent(personId: person.personId, isOnlyAccount: isOnlyAccount, from: .standard)
        }
        account = entered
        async let openBriefs: Void = briefs.open(entered.briefs)
        let cache = if let startup { await startup.cache.value } else { await storage.loadCache() }
        await openBriefs
        guard isCurrentAuth(attempt), entered === account else { return }
        entered.courses.show(cache.courses, starred: cache.starred)
        entered.tasks.show(cache.tasks)
        entered.files.show(cache.assets)
        Perf.mark("cache loaded")
        showsSignInCompletion = finishesSignIn
        authState = .ready(person)
        restoreTabs(of: entered, assets: cache.assetsAreUnlisted ? nil : cache.assets)
        Perf.mark("ready shown")
        startPolling()
        entered.search.open()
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
        accountQuestion = nil
        isVerifyingStartup = false
        isSwitchingAccount = false
        authState = .launching
        let oldRecovery = recovery
        let oldSession = webSession
        let left = account
        recovery = nil
        webSession?.cancelPreparation()
        webSession = nil
        bearer = nil
        tokenBox = nil
        account?.files.forgetRecent()
        account?.putAway()
        let forgotTabs = SavedTabs.forget(root: localDataRoot)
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
            if removeLocalData { ViewerFiles.removeEverything() } else { ViewerFiles.removeDerivedFiles(keepingChangedIn: left?.folder) }
            await oldSession?.clearWebsiteData()
            await WebSession.clearLegacyWebsiteData()
        }

        var removedFiles = forgotTabs
        if !usesIsolatedStorage {
            do { try await CourseImageDiskCache.shared.clear() } catch { removedFiles = false }
        }
        if let left, !(await left.close(removingData: removeLocalData)) { removedFiles = false }
        if removeLocalData {
            do { try Self.removeIfPresent(localDataRoot.appending(path: "Accounts")) } catch { removedFiles = false }
            do { try Self.removeIfPresent(localDataRoot.appending(path: SchoolLinks.examPlanName)) } catch { removedFiles = false }
            if !Self.sweepTemporarySessionFolders() { removedFiles = false }
            if !usesIsolatedStorage {
                URLCache.shared.removeAllCachedResponses()
                Self.removeAccountPreferences(from: .standard)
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
    /// topics (named after topics), pinned plans and hidden resources. The library address is the student's own.
    static let accountPreferencePrefixes = [
        "recentFiles-", "viewerPageRotations", SchoolLinks.oldLinksKey, SchoolLinks.oldAddressKey, LibrarySearchAddress.preferencePrefix,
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
        CourseImageLoader.shared.reset()
        fileSessionTask?.cancel()
        fileSessionTask = nil
        webSession?.cancelPreparation()
        pollTask?.cancel()
        pollTask = nil
        refreshAllTask?.cancel()
        refreshAllTask = nil
        account?.stopWork()
        office.cancelAll()
        backgroundRefreshTask?.cancel()
        backgroundRefreshTask = nil
    }

    private func resetAccountState() {
        cancelAccountWork()
        AvatarLoader.shared.reset()
        webSession?.invalidateFileSession()
        unreadThreadCount = nil
        scheduleWeeks.reset()
        submitMarks = [:]
        account?.putAway()
        reader.clear()
        office.reset()
        account = nil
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
        guard case .ready = authState else { return nil }
        return account?.person.timeZone
    }

    func makeClient() -> ItslearningClient? {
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
    /// host, once it is asked whose the sign-in is, as `fetch` does. Any other host, or no OAuth session, gets nil.
    /// Never put it in a URL or a log.
    func avatarAuthorization(for url: URL) async -> String? {
        guard let origin = site?.baseURL, ItslearningHosts.sameOrigin(url, origin) else { return nil }
        let session = CollectionSession(self)
        await confirmOwner()
        guard maySend(in: session), let box = tokenBox else { return nil }
        let tokens = await box.tokens
        guard tokenBox === box, !Task.isCancelled else { return nil }
        return "Bearer \(tokens.accessToken)"
    }

    /// Hosted-file fetches for this account and website session. They stop with `CancellationError` once either changes.
    func hostedFiles() -> HostedFiles? {
        guard let origin = site?.baseURL else { return nil }
        let asked = CollectionSession(self)
        let session = webSession
        var cookies: (@MainActor () async -> [HTTPCookie])?
        if let session { cookies = { await session.allCookies() } }
        let isCurrent: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return asked.isCurrent(self) && session === self.webSession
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
        async let courses: Void? = account?.courses.refresh()
        async let tasks: Void? = account?.tasks.refresh()
        async let starred: Void? = account?.courses.refreshStarred()
        async let unread: Void = refreshUnreadThreadCount()
        _ = await (courses, tasks, starred, unread)
        guard session.isCurrent(self) else { return }
        Perf.mark("refresh done")
        if case .course(let id) = selection {
            await account?.content.refreshUpdates(courseId: id)
        }
        guard session.isCurrent(self) else { return }
        // What an earlier refresh left behind can take minutes, and a new course should not wait for that.
        account?.search.indexNewCourses()
        guard backgroundRefreshTask == nil else { return }
        backgroundRefreshTask = Task(priority: .utility) { [weak self] in
            guard let self, session.isCurrent(self) else { return }
            defer { if session.matches(self) { backgroundRefreshTask = nil } }
            await account?.content.prefetchActiveCourses()
            guard session.isCurrent(self) else { return }
            // Saving readings can take minutes; briefs and the search index don't wait for it.
            async let readings: Void? = account?.files.saveUpcomingReadings()
            scheduleBriefsForUpcoming()
            let search = account?.search
            await search?.opening?.value
            guard session.isCurrent(self) else { return }
            await search?.refreshIfStale()
            _ = await readings
        }
    }

    func refreshIfStale() async {
        guard case .ready = authState, !isVerifyingStartup else { return }
        staleChecks += 1
        // Independent reads, so they go together; each keeps its saved copy when it fails.
        let staleCourses = account?.courses.state.isDue == true, staleTasks = account?.tasks.state.isDue == true
        var staleUpdates: Int?
        if case .course(let id) = selection, account?.content.updatesState[id]?.isDue != false { staleUpdates = id }
        async let courses: Void? = staleCourses ? account?.courses.refresh() : nil
        async let tasks: Void? = staleTasks ? account?.tasks.refresh() : nil
        async let updates: Void? = if let staleUpdates { account?.content.refreshUpdates(courseId: staleUpdates) } else { nil }
        _ = await (courses, tasks, updates)
        account?.search.indexNewCourses()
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
        // Another owner's sign-in ends this session. A check that fails stops no read: the person route may fail alone.
        await confirmOwner()
        while true {
            guard maySend(in: session) else { throw CancellationError() }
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
        let session = CollectionSession(self)
        await confirmOwner()
        guard maySend(in: session) else { throw CancellationError() }
        guard recovery != nil else { throw APIError.signedOut }
        guard ownerIsConfirmed else { throw WriteError.ownerUnconfirmed }
        // Writes go straight to the bearer: they are never queued behind reads.
        let base: (any ReadTransport)? = injectedTransport ?? bearer
        guard let transport = base as? any WriteTransport else { throw WriteError.unavailable }
        // An expired token would only be refused, so it is renewed before the attempt. The write itself is still sent once.
        if let box = tokenBox, let recovery {
            try? await recovery.renewIfNeeded { await box.tokens.expiresAt < Date().addingTimeInterval(15) }
            guard maySend(in: session) else { throw CancellationError() }
        }
        let checked = SessionWriteTransport(base: transport) { [weak self] in self?.maySend(in: session) ?? false }
        return try await work(ItslearningWriter(transport: checked))
    }

    /// The client to fetch a course file with, once it is asked whose the sign-in is, as `fetch` does: the file is
    /// kept in the folder of the person shown.
    func fileClient() async throws -> ItslearningClient {
        let session = CollectionSession(self)
        await confirmOwner()
        guard maySend(in: session) else { throw CancellationError() }
        guard case .ready = authState, let client = makeClient() else { throw APIError.signedOut }
        return client
    }

    /// Whether a read or write begun in `session` may still send: the same account, signed in and known.
    private func maySend(in session: CollectionSession) -> Bool {
        session.isCurrent(self) && !isEndingSession && !isSwitchingAccount && !isVerifyingStartup
    }

    /// Checks current availability before starting any upload for this answer.
    func submitAssignment(elementId: Int, text: String, attachments: [UploadPart]) async throws -> Int {
        let session = CollectionSession(self)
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
    static let refreshFailedMessage = "The refresh failed."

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
        default: return Self.refreshFailedMessage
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

    func refreshUnreadThreadCount() async {
        guard case .ready = authState else { return }
        let session = CollectionSession(self)
        if let count = try? await fetch(key: "unread-thread-count", { try await $0.unreadThreadCount() }),
           session.isCurrent(self) {
            unreadThreadCount = count
        }
    }

    static func folderKey(courseId: Int, folderId: Int?) -> String {
        SnapshotCollection.folder(courseId: courseId, folderId: folderId).key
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
        confirmedTokens = tokenBox
        if let recovery { self.recovery = recovery }
    }

    /// A launch that shows the current person while the saved token's own person is still being read.
    @discardableResult
    func verifyStartupForTesting(_ tokens: OAuthTokens) -> Task<Void, Never>? {
        guard let site else { return nil }
        isVerifyingStartup = true
        useOAuth(tokens, site: site)
        startupTask = Task {
            await verifyOAuthSession(site: site, attempt: authGeneration)
            startupTask = nil
        }
        return startupTask
    }

    /// Course files come through a website session, as in the app, not from the fixture's own fetcher.
    func fetchCourseFilesFromWebsiteForTesting() {
        guard let site else { return }
        courseFileFetch = nil
        webSession = WebSession(site: site)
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
        await account?.search.opening?.value
        await backgroundRefreshTask?.value
        await account?.search.documentWorker?.value
    }

    func waitForDocumentSearchForTesting() async {
        await account?.search.documentWorker?.value
    }

    func cleanupForTesting() async {
        pollTask?.cancel()
        pollTask = nil
        backgroundRefreshTask?.cancel()
        backgroundRefreshTask = nil
        account?.search.stopWork()
        await account?.search.documentWorker?.value
        resetAccountState()
        if let isolatedStorageRoot { try? Self.removeIfPresent(isolatedStorageRoot) }
    }
    #endif
}
