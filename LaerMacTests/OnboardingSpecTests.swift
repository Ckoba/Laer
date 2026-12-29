import AppKit
@testable import Laer
import SwiftUI
import Testing

@MainActor
struct OnboardingSpecTests {
    enum Earlier: CustomStringConvertible {
        case nothing, savedSchool, cachedDataOnly, recorded(String)
        var description: String {
            switch self {
            case .nothing: "fresh install"
            case .savedSchool: "existing user without a stored version"
            case .cachedDataOnly: "existing user with only cached course data"
            case .recorded(let version): "last launched \(version)"
            }
        }
    }

    /// A fresh install gets the welcome only; an earlier install, recorded or not, counts as an update once.
    @Test(arguments: [
        (Earlier.nothing, LaunchKind.firstLaunch, true),
        (.savedSchool, .update(from: nil), false),
        (.cachedDataOnly, .update(from: nil), false),
        (.recorded("2.0"), .same, true),
        (.recorded("1.9.2"), .update(from: "1.9.2"), false),
        (.recorded("2.0.1"), .downgrade(from: "2.0.1"), false),
        (.recorded("10.0"), .downgrade(from: "10.0"), false),
    ])
    func launchIsToldApart(earlier: Earlier, expected: LaunchKind, welcomeDue: Bool) throws {
        let (store, suite) = try makeTestDefaults("LaerOnboardingSpec")
        defer { discardTestDefaults(store, suite: suite) }
        var cached = false
        switch earlier {
        case .nothing: break
        case .savedSchool: store.set(Data([1]), forKey: AppModel.siteKey)
        case .cachedDataOnly: cached = true
        case .recorded(let version): store.set(version, forKey: LaunchHistory.lastVersionKey)
        }

        #expect(LaunchHistory.record(version: "2.0", in: store, hasCachedData: cached) == expected)
        #expect(store.string(forKey: LaunchHistory.lastVersionKey) == "2.0")
        let onboarding = Onboarding(defaults: store)
        #expect(onboarding.welcomeIsDue == welcomeDue)

        // The next launch of the same version is never an update.
        #expect(LaunchHistory.record(version: "2.0", in: store) == .same)
    }

    /// Classic is gone (decision 0043): whoever had chosen it is told from a new user, meets the one interface, and only
    /// the choice itself is removed. Their settings and saved school stay.
    @Test(arguments: [nil, "0.1.13"] as [String?])
    func someoneOnClassicKeepsEverythingButTheChoice(lastVersion: String?) async throws {
        let (store, suite) = try makeTestDefaults("LaerOnboardingSpec")
        defer { discardTestDefaults(store, suite: suite) }
        store.set(false, forKey: HomeInterface.preferenceKey)
        store.set("0.1.13", forKey: LaunchHistory.whatsNewDueKey)
        if let lastVersion { store.set(lastVersion, forKey: LaunchHistory.lastVersionKey) }
        let kept: [String: NSObject] = [
            "examPlanAddress": "https://example.itslearning.com/exams.pdf" as NSString,
            "studyLinks": try JSONEncoder().encode([StudyLink]()) as NSData,
            AppModel.fetchesAheadKey: true as NSNumber,
            LaerScenePreferences.showsMenuBarKey: false as NSNumber,
            "sidebarWidth": 210 as NSNumber,
        ]
        for (key, value) in kept { store.set(value, forKey: key) }
        store.set(true, forKey: LaunchHistory.classicPagesPinnedKey)

        #expect(LaunchHistory.record(version: "2.0", in: store) == .update(from: lastVersion))
        #expect(store.object(forKey: HomeInterface.preferenceKey) == nil)
        #expect(store.object(forKey: LaunchHistory.whatsNewDueKey) == nil)
        for (key, value) in kept { #expect(store.object(forKey: key) as? NSObject == value, "\(key)") }
        #expect(store.object(forKey: ReaderChrome.pagesPinnedKey) as? Bool == true, "pinned pages move to the new reader")
        #expect(store.object(forKey: LaunchHistory.classicPagesPinnedKey) == nil)
        #expect(Onboarding(defaults: store).dueMoment == nil)

        // With the choice gone the next launch still knows them.
        #expect(LaunchHistory.record(version: "2.0", in: store) == .same)
        #expect(Onboarding(defaults: store).dueMoment == nil)

        // And the window opens on the new interface.
        try await withTestModel { model in
            let host = NSHostingView(rootView: MainView()
                .environment(model).environment(Updater()).defaultAppStorage(store).frame(width: 1200, height: 800))
            let window = unshownWindow(host, 1200, 800)
            defer { window.contentView = nil }
            @MainActor func shows(_ id: String) -> Bool {
                AccessibilityTree.identified(id, in: host) != nil
            }
            await waitUntil(timeout: .seconds(2)) { host.layoutSubtreeIfNeeded(); return shows("home.redesigned") }
            #expect(shows("home.redesigned"))
        }
    }

    @Test func versionsComeFromTheSettingWithinRange() throws {
        let (store, suite) = try makeTestDefaults("LaerOnboardingSpec")
        defer { discardTestDefaults(store, suite: suite) }
        let onboarding = Onboarding(defaults: store)
        #expect(onboarding.welcomeVersion == Onboarding.defaultWelcome)
        store.set(Onboarding.welcomeNames.count, forKey: Onboarding.welcomeVersionKey)
        #expect(onboarding.welcomeVersion == Onboarding.welcomeNames.count)
        #expect(Onboarding.moment(fromPreview: "welcome:9") == nil)
    }

    /// Runs the model's real decision on an isolated model, with this launch recorded in `store`.
    private func launch(
        _ model: AppModel, store: UserDefaults, version: String, savedSchool: Bool = false
    ) -> Onboarding.Moment? {
        if savedSchool { store.set(Data([1]), forKey: AppModel.siteKey) }
        LaunchHistory.record(version: version, in: store)
        model.onboarding = Onboarding(defaults: store)
        model.showsOnboardingWithIsolatedStorage = true
        model.showOnboardingIfDue()
        let shown = model.onboarding.shown
        model.onboarding.finish()
        return shown
    }

    /// Someone who installed before versions were recorded is an update and never gets the welcome.
    @Test func anUpdateWithoutRecordedStateNeverGetsTheWelcome() async throws {
        let (store, suite) = try makeTestDefaults("LaerOnboardingSpec")
        defer { discardTestDefaults(store, suite: suite) }
        try await withTestModel { model in
            #expect(launch(model, store: store, version: "2.0", savedSchool: true) == nil)
            #expect(launch(model, store: store, version: "2.0") == nil)
        }
    }

    @Test func aFreshInstallGetsTheWelcomeUntilItIsSeen() async throws {
        let (store, suite) = try makeTestDefaults("LaerOnboardingSpec")
        defer { discardTestDefaults(store, suite: suite) }
        try await withTestModel { model in
            #expect(launch(model, store: store, version: "2.0") == .welcome(Onboarding.defaultWelcome))
            // Quitting before finishing it brings it back; a later version is an update and never shows it.
            #expect(launch(model, store: store, version: "2.0") == .welcome(Onboarding.defaultWelcome))
            store.set(true, forKey: AppModel.optionalFeaturesAskedKey)
            #expect(launch(model, store: store, version: "2.0") == nil)
            #expect(launch(model, store: store, version: "2.1") == nil)
        }
    }

    @Test func signingOutClosesTheMoment() async throws {
        try await withTestModel { model in
            model.onboarding.show(.welcome(2))
            await model.signOut()
            #expect(model.onboarding.shown == nil)
        }
    }

    /// Only a moment that covers the window takes Return and locks Home.
    @Test(arguments: [
        (Onboarding.Moment.welcome(1), false), (.welcome(2), true), (.welcome(3), false),
    ])
    func onlyCoveringMomentsAreModal(moment: Onboarding.Moment, modal: Bool) {
        #expect(moment.isModal == modal)
    }

    /// The welcome applies what the person changed, and never turns existing briefs off (that deletes them).
    @Test func theWelcomeAppliesOnlyWhatChanged() {
        let untouched = WelcomeFeatures(fetchAhead: false, briefs: false)
        #expect(untouched.changes(from: untouched) == (nil, nil))
        #expect(WelcomeFeatures(fetchAhead: true, briefs: true).changes(from: untouched) == (true, true))
        let briefsOn = WelcomeFeatures(fetchAhead: true, briefs: true)
        let briefsOff = WelcomeFeatures(fetchAhead: false, briefs: false)
        #expect(briefsOff.changes(from: briefsOn) == (false, nil))
    }

    @Test func aPreviewChangesNothingAndMarksNothingSeen() async throws {
        let defaults = UserDefaults.standard
        let keys = [AppModel.optionalFeaturesAskedKey, AppModel.fetchesAheadKey]
        let previous = keys.map { defaults.object(forKey: $0) }
        for key in keys { defaults.removeObject(forKey: key) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }

        try await withTestModel { model in
            model.onboarding.show(.welcome(2), isPreview: true)
            var choice = WelcomeChoice(model: model)
            choice.features.fetchAhead = true
            choice.features.briefs = true
            await choice.apply(to: model)?.value
            #expect(!model.fetchesAhead)
            #expect(!model.hasSeenOptionalFeaturesPrompt)
            #expect(defaults.object(forKey: AppModel.optionalFeaturesAskedKey) == nil)

            // The real welcome applies the change.
            model.onboarding.show(.welcome(2))
            await choice.apply(to: model)?.value
            #expect(model.fetchesAhead)
            #expect(model.hasSeenOptionalFeaturesPrompt)
        }
    }

    /// `-LaerOnboardingPreview` stays in the argument domain, so one use is remembered in memory.
    @Test func theLaunchPreviewShowsOnceEvenIfTheArgumentStays() async throws {
        try await withTestModel { model in
            model.showOnboardingIfDue(launchPreview: "welcome:3")
            #expect(model.onboarding.shown == .welcome(3))
            #expect(model.onboarding.isPreview)
            model.onboarding.finish()
            // Home is left and re-entered: the same argument is still there.
            model.showOnboardingIfDue(launchPreview: "welcome:3")
            #expect(model.onboarding.shown == nil)
        }
    }
}
