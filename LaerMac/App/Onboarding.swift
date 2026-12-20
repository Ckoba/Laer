import Foundation
import Observation

/// What this launch is next to the last one. It decides between the new-user welcome and the updating-user note.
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

/// Remembers the last launched version, so the updating-user note shows once after an update.
@MainActor
enum LaunchHistory {
    static let lastVersionKey = "LaerLastLaunchedVersion"
    /// The version whose what's-new note has not been shown yet.
    static let whatsNewDueKey = "LaerWhatsNewDue"
    /// Set once an update or downgrade is seen: this person installed before, so they never get the new-user welcome.
    static let earlierInstallKey = "LaerEarlierInstall"

    /// Saved state only an earlier run leaves behind: a saved school or person, or a choice made in the app.
    static let existingStateKeys = [
        AppModel.siteKey, AppModel.personKey, AppModel.optionalFeaturesAskedKey, HomeInterface.preferenceKey,
        AppModel.fetchesAheadKey, LaerScenePreferences.showsMenuBarKey,
    ]

    /// Records this launch and returns what it is. An update makes the what's-new note due.
    /// `hasCachedData` covers someone whose settings were never written but whose courses are on disk.
    @discardableResult
    static func record(version: String, in defaults: UserDefaults, hasCachedData: Bool = false) -> LaunchKind {
        let existing = hasCachedData || existingStateKeys.contains { defaults.object(forKey: $0) != nil }
        let kind = LaunchKind.resolve(
            stored: defaults.string(forKey: lastVersionKey), current: version, hasExistingState: existing
        )
        defaults.set(version, forKey: lastVersionKey)
        switch kind {
        case .update:
            defaults.set(version, forKey: whatsNewDueKey)
            defaults.set(true, forKey: earlierInstallKey)
        case .downgrade:
            defaults.removeObject(forKey: whatsNewDueKey)
            defaults.set(true, forKey: earlierInstallKey)
        case .firstLaunch: defaults.removeObject(forKey: whatsNewDueKey)
        case .same: break
        }
        return kind
    }

    nonisolated static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
}

/// The welcome for new users and the what's-new note for updating ones. Several versions of each exist
/// while the owner picks one (docs/ui-redesign.md, "Onboarding and what's new").
@MainActor @Observable
final class Onboarding {
    enum Moment: Equatable {
        case welcome(Int)
        case whatsNew(Int)

        /// A modal moment covers the window and takes Return; the others sit beside Home and leave it usable.
        var isModal: Bool { self == .welcome(2) || self == .whatsNew(3) }

        var isWhatsNew: Bool {
            if case .whatsNew = self { true } else { false }
        }

        /// `welcome-2`, `whatsnew-3`: snapshot names and the preview launch argument's spelling.
        var slug: String {
            switch self {
            case .welcome(let version): "welcome-\(version)"
            case .whatsNew(let version): "whatsnew-\(version)"
            }
        }
    }

    /// The versions in the app. Each is described in one line in docs/ui-redesign.md.
    static let welcomeNames = ["Corner card", "Centred moment", "Bottom strip"]
    static let whatsNewNames = ["Corner note", "Title bar chip", "Spotlight"]
    /// The centred welcome and the corner update note (owner, 16 Dec 2026). `LaerWelcomeVersion` and
    /// `LaerWhatsNewVersion` in the defaults (or as launch arguments) override them.
    static let defaultWelcome = 2
    static let defaultWhatsNew = 1
    static let welcomeVersionKey = "LaerWelcomeVersion"
    static let whatsNewVersionKey = "LaerWhatsNewVersion"
    static var allMoments: [Moment] {
        welcomeNames.indices.map { .welcome($0 + 1) } + whatsNewNames.indices.map { .whatsNew($0 + 1) }
    }

    private(set) var shown: Moment?
    /// A Debug preview: it changes nothing the person has set and marks nothing seen.
    private(set) var isPreview = false
    /// True while a what's-new version switches the interface itself, so its own change is not read as the person's.
    private(set) var isSwitchingInterface = false
    /// Bumped each time a moment is shown, so a preview of the same version starts over.
    private(set) var generation = 0
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var welcomeVersion: Int { Self.version(defaults.integer(forKey: Self.welcomeVersionKey), names: Self.welcomeNames, fallback: Self.defaultWelcome) }
    var whatsNewVersion: Int { Self.version(defaults.integer(forKey: Self.whatsNewVersionKey), names: Self.whatsNewNames, fallback: Self.defaultWhatsNew) }

    private static func version(_ stored: Int, names: [String], fallback: Int) -> Int {
        (1...names.count).contains(stored) ? stored : fallback
    }

    /// The new-user welcome is due until it has been seen, and never for someone who installed before.
    var welcomeIsDue: Bool {
        !defaults.bool(forKey: AppModel.optionalFeaturesAskedKey) && !defaults.bool(forKey: LaunchHistory.earlierInstallKey)
    }

    /// Whether the what's-new note is due for this version. Someone already on the new interface has
    /// nothing to learn from it, so it is dropped for them.
    func whatsNewIsDue(version: String, usesNewUI: Bool) -> Bool {
        guard defaults.string(forKey: LaunchHistory.whatsNewDueKey) == version else { return false }
        if usesNewUI {
            defaults.removeObject(forKey: LaunchHistory.whatsNewDueKey)
            return false
        }
        return true
    }

    /// What this launch shows, if anything. An update gets what's new and never the welcome.
    func dueMoment(version: String, usesNewUI: Bool) -> Moment? {
        if whatsNewIsDue(version: version, usesNewUI: usesNewUI) { return .whatsNew(whatsNewVersion) }
        if welcomeIsDue { return .welcome(welcomeVersion) }
        return nil
    }

    /// Shows a moment. A what's-new note counts as seen once it is on screen, so it never comes back;
    /// a preview counts as nothing.
    func show(_ moment: Moment, isPreview: Bool = false) {
        if case .whatsNew = moment, !isPreview { defaults.removeObject(forKey: LaunchHistory.whatsNewDueKey) }
        generation += 1
        self.isPreview = isPreview
        isSwitchingInterface = false
        shown = moment
    }

    func finish() {
        shown = nil
        isPreview = false
        isSwitchingInterface = false
    }

    /// A what's-new version is about to switch the interface itself.
    func beginSwitchingInterface() { isSwitchingInterface = true }

    /// The interface changed, from Settings or the menu: a what's-new note about it has nothing left to say.
    func interfaceDidChange() {
        guard let shown, shown.isWhatsNew, !isSwitchingInterface else { return }
        finish()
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
    /// Debug builds: `-LaerOnboardingPreview welcome:2` or `whatsnew:3` shows that version once Home is up.
    static let previewKey = "LaerOnboardingPreview"
    /// The launch argument cannot be removed from the argument domain, so its use is remembered here.
    @ObservationIgnored private var launchPreviewUsed = false

    /// The launch argument's moment the first time it is asked for, and nil after.
    func takeLaunchPreview(_ argument: String?) -> Moment? {
        guard !launchPreviewUsed, let moment = Self.moment(fromPreview: argument) else { return nil }
        launchPreviewUsed = true
        return moment
    }

    /// The launch argument's moment, if any: `welcome:2` or `welcome-2`, `whatsnew:3`.
    static func moment(fromPreview argument: String?) -> Moment? {
        guard let argument else { return nil }
        let parts = argument.lowercased().split { $0 == ":" || $0 == "-" }
        guard parts.count == 2, let number = Int(parts[1]) else { return nil }
        switch parts[0] {
        case "welcome" where welcomeNames.indices.contains(number - 1): return .welcome(number)
        case "whatsnew" where whatsNewNames.indices.contains(number - 1): return .whatsNew(number)
        default: return nil
        }
    }
    #endif
}
