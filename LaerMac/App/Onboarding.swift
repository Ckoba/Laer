import Foundation
import Observation

/// What this launch is next to the last one. Only a fresh install gets the welcome.
enum LaunchKind: Equatable {
    /// A fresh install: no recorded version and nothing an earlier run leaves behind.
    case firstLaunch
    /// A newer version than last time. `from` is nil for someone who installed before versions were recorded.
    case update(from: String?)
    case same
    case downgrade(from: String)

    static func resolve(stored: String?, current: String, hasExistingState: Bool) -> LaunchKind {
        guard let stored else { return hasExistingState ? .update(from: nil) : .firstLaunch }
        switch stored.compare(current, options: .numeric) {
        case .orderedSame: return .same
        case .orderedAscending: return .update(from: stored)
        case .orderedDescending: return .downgrade(from: stored)
        }
    }
}

/// Remembers the last launched version, so someone who installed before never gets the new-user welcome.
@MainActor
enum LaunchHistory {
    static let lastVersionKey = "LaerLastLaunchedVersion"
    /// Written by versions that announced the new interface; removed at launch (decision 0043).
    static let whatsNewDueKey = "LaerWhatsNewDue"
    /// Set once an update or downgrade is seen: this person installed before, so they never get the new-user welcome.
    static let earlierInstallKey = "LaerEarlierInstall"

    /// Whether Classic's reader kept its Pages panel open.
    static let classicPagesPinnedKey = "viewerPagesLocked"

    /// Saved state only an earlier run leaves behind: a saved school or person, or a choice made in the app.
    static let existingStateKeys = [
        AppModel.siteKey, AppModel.personKey, AppModel.optionalFeaturesAskedKey, HomeInterface.preferenceKey,
        AppModel.fetchesAheadKey, LaerScenePreferences.showsMenuBarKey,
    ]

    /// Records this launch and returns what it is, then removes what the choice of interface left behind.
    /// `hasCachedData` covers someone whose settings were never written but whose courses are on disk.
    @discardableResult
    static func record(version: String, in defaults: UserDefaults, hasCachedData: Bool = false) -> LaunchKind {
        let existing = hasCachedData || existingStateKeys.contains { defaults.object(forKey: $0) != nil }
        let kind = LaunchKind.resolve(
            stored: defaults.string(forKey: lastVersionKey), current: version, hasExistingState: existing
        )
        defaults.set(version, forKey: lastVersionKey)
        switch kind {
        case .update, .downgrade: defaults.set(true, forKey: earlierInstallKey)
        case .firstLaunch, .same: break
        }
        let wasOnClassic = defaults.object(forKey: HomeInterface.preferenceKey) as? Bool == false
        if wasOnClassic, defaults.object(forKey: ReaderChrome.pagesPinnedKey) == nil,
           let pinned = defaults.object(forKey: classicPagesPinnedKey) as? Bool {
            defaults.set(pinned, forKey: ReaderChrome.pagesPinnedKey)
        }
        defaults.removeObject(forKey: classicPagesPinnedKey)
        defaults.removeObject(forKey: HomeInterface.preferenceKey)
        defaults.removeObject(forKey: whatsNewDueKey)
        return kind
    }

    nonisolated static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
}

/// The welcome for new users. Several versions exist while the owner picks one (docs/ui-redesign.md, "Onboarding and what's new").
@MainActor @Observable
final class Onboarding {
    enum Moment: Equatable {
        case welcome(Int)

        /// A modal moment covers the window and takes Return; the others sit beside Home and leave it usable.
        var isModal: Bool { self == .welcome(2) }

        /// `welcome-2`: snapshot names and the preview launch argument's spelling.
        var slug: String {
            switch self {
            case .welcome(let version): "welcome-\(version)"
            }
        }
    }

    /// The versions in the app. Each is described in one line in docs/ui-redesign.md.
    static let welcomeNames = ["Corner card", "Centred moment", "Bottom strip"]
    /// The centred welcome (owner, 16 Dec 2026). `LaerWelcomeVersion` in the defaults (or as a launch argument)
    /// overrides it.
    static let defaultWelcome = 2
    static let welcomeVersionKey = "LaerWelcomeVersion"
    static var allMoments: [Moment] { welcomeNames.indices.map { .welcome($0 + 1) } }

    private(set) var shown: Moment?
    /// A Debug preview: it changes nothing the person has set and marks nothing seen.
    private(set) var isPreview = false
    /// Bumped each time a moment is shown, so a preview of the same version starts over.
    private(set) var generation = 0
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var welcomeVersion: Int {
        let stored = defaults.integer(forKey: Self.welcomeVersionKey)
        return (1...Self.welcomeNames.count).contains(stored) ? stored : Self.defaultWelcome
    }

    /// The new-user welcome is due until it has been seen, and never for someone who installed before.
    var welcomeIsDue: Bool {
        !defaults.bool(forKey: AppModel.optionalFeaturesAskedKey) && !defaults.bool(forKey: LaunchHistory.earlierInstallKey)
    }

    /// What this launch shows, if anything.
    var dueMoment: Moment? { welcomeIsDue ? .welcome(welcomeVersion) : nil }

    func show(_ moment: Moment, isPreview: Bool = false) {
        generation += 1
        self.isPreview = isPreview
        shown = moment
    }

    func finish() {
        shown = nil
        isPreview = false
    }

    /// The `-LaerOnboardingPreview` launch argument. Debug builds only; a release build never reads it.
    static var launchPreview: String? {
        #if DEBUG
        UserDefaults.standard.string(forKey: previewKey)
        #else
        nil
        #endif
    }

    #if DEBUG
    /// Debug builds: `-LaerOnboardingPreview welcome:2` shows that version once Home is up.
    static let previewKey = "LaerOnboardingPreview"
    /// The launch argument cannot be removed from the argument domain, so its use is remembered here.
    @ObservationIgnored private var launchPreviewUsed = false

    /// The launch argument's moment the first time it is asked for, and nil after.
    func takeLaunchPreview(_ argument: String?) -> Moment? {
        guard !launchPreviewUsed, let moment = Self.moment(fromPreview: argument) else { return nil }
        launchPreviewUsed = true
        return moment
    }

    /// The launch argument's moment, if any: `welcome:2` or `welcome-2`.
    static func moment(fromPreview argument: String?) -> Moment? {
        guard let argument else { return nil }
        let parts = argument.lowercased().split { $0 == ":" || $0 == "-" }
        guard parts.count == 2, let number = Int(parts[1]) else { return nil }
        switch parts[0] {
        case "welcome" where welcomeNames.indices.contains(number - 1): return .welcome(number)
        default: return nil
        }
    }
    #endif
}
