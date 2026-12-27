import Foundation
@testable import Laer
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
        (Earlier.nothing, LaunchKind.firstLaunch, false),
        (.savedSchool, .update(from: nil), true),
        (.cachedDataOnly, .update(from: nil), true),
        (.recorded("2.0"), .same, false),
        (.recorded("1.9.2"), .update(from: "1.9.2"), true),
        (.recorded("2.0.1"), .downgrade(from: "2.0.1"), false),
        (.recorded("10.0"), .downgrade(from: "10.0"), false),
    ])
    func launchIsToldApart(earlier: Earlier, expected: LaunchKind, whatsNewDue: Bool) throws {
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
        #expect(onboarding.whatsNewIsDue(version: "2.0", usesNewUI: false) == whatsNewDue)

        // The next launch of the same version is never an update.
        #expect(LaunchHistory.record(version: "2.0", in: store) == .same)
    }

    /// Someone who never chose gets the new interface, and a stored Classic stays. Asking stores nothing, so a fresh
    /// install is still told from an earlier one.
    @Test func theNewInterfaceIsTheDefaultAndClassicIsKept() throws {
        let (store, suite) = try makeTestDefaults("LaerOnboardingSpec")
        defer { discardTestDefaults(store, suite: suite) }
        #expect(HomeInterface.usesNewUI(in: store))
        #expect(LaunchHistory.record(version: "2.0", in: store) == .firstLaunch)

        store.set(false, forKey: HomeInterface.preferenceKey)
        #expect(!HomeInterface.usesNewUI(in: store))
        store.set(true, forKey: HomeInterface.preferenceKey)
        #expect(HomeInterface.usesNewUI(in: store))
    }

    @Test func whatsNewShowsOnceAndNeverToSomeoneAlreadyOnTheNewInterface() throws {
        let (store, suite) = try makeTestDefaults("LaerOnboardingSpec")
        defer { discardTestDefaults(store, suite: suite) }
        store.set("1.0", forKey: LaunchHistory.lastVersionKey)
        LaunchHistory.record(version: "2.0", in: store)
        let onboarding = Onboarding(defaults: store)

        #expect(onboarding.whatsNewIsDue(version: "2.0", usesNewUI: false))
        onboarding.show(.whatsNew(1))
        onboarding.finish()
        #expect(!onboarding.whatsNewIsDue(version: "2.0", usesNewUI: false))

        LaunchHistory.record(version: "2.1", in: store)
        #expect(!onboarding.whatsNewIsDue(version: "2.1", usesNewUI: true))
        #expect(!onboarding.whatsNewIsDue(version: "2.1", usesNewUI: false))
    }

    @Test func versionsComeFromTheSettingWithinRange() throws {
        let (store, suite) = try makeTestDefaults("LaerOnboardingSpec")
        defer { discardTestDefaults(store, suite: suite) }
        let onboarding = Onboarding(defaults: store)
        #expect(onboarding.welcomeVersion == Onboarding.defaultWelcome)
        store.set(Onboarding.welcomeNames.count, forKey: Onboarding.welcomeVersionKey)
        store.set(99, forKey: Onboarding.whatsNewVersionKey)
        #expect(onboarding.welcomeVersion == Onboarding.welcomeNames.count)
        #expect(onboarding.whatsNewVersion == Onboarding.defaultWhatsNew)
        #expect(Onboarding.moment(fromPreview: "whatsnew:2") == .whatsNew(2))
        #expect(Onboarding.moment(fromPreview: "welcome:9") == nil)
    }

    /// Runs the model's real decision on an isolated model, with this launch recorded in `store`.
    private func launch(
        _ model: AppModel, store: UserDefaults, version: String, savedSchool: Bool = false, usesNewUI: Bool = false
    ) -> Onboarding.Moment? {
        if savedSchool { store.set(Data([1]), forKey: AppModel.siteKey) }
        LaunchHistory.record(version: version, in: store)
        model.onboarding = Onboarding(defaults: store)
        model.showsOnboardingWithIsolatedStorage = true
        model.showOnboardingIfDue(usesNewUI: usesNewUI, version: version)
        let shown = model.onboarding.shown
        model.onboarding.finish()
        return shown
    }

    /// Someone who installed before versions were recorded is an update: what's new, never the welcome, ever.
    @Test func anUpdateWithoutRecordedStateGetsWhatsNewOnlyAndNeverTheWelcome() async throws {
        let (store, suite) = try makeTestDefaults("LaerOnboardingSpec")
        defer { discardTestDefaults(store, suite: suite) }
        try await withTestModel { model in
            #expect(launch(model, store: store, version: "2.0", savedSchool: true) == .whatsNew(Onboarding.defaultWhatsNew))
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
            #expect(launch(model, store: store, version: "2.1") == .whatsNew(Onboarding.defaultWhatsNew))
        }
    }

    @Test func signingOutClosesTheMoment() async throws {
        try await withTestModel { model in
            model.onboarding.show(.welcome(2))
            await model.signOut()
            #expect(model.onboarding.shown == nil)
        }
    }

    /// Settings changing the interface ends a what's-new note for good; the note's own switch does not cut itself short.
    @Test func changingTheInterfaceEndsWhatsNewButNotTheWelcomeOrItsOwnSwitch() throws {
        let (store, suite) = try makeTestDefaults("LaerOnboardingSpec")
        defer { discardTestDefaults(store, suite: suite) }
        let onboarding = Onboarding(defaults: store)

        onboarding.show(.whatsNew(3))
        onboarding.interfaceDidChange()
        #expect(onboarding.shown == nil)

        onboarding.show(.whatsNew(1))
        onboarding.beginSwitchingInterface()
        onboarding.interfaceDidChange()
        #expect(onboarding.shown == .whatsNew(1))
        onboarding.finish()

        // The next what's-new is a fresh moment: the flag does not carry over.
        onboarding.show(.whatsNew(2))
        onboarding.interfaceDidChange()
        #expect(onboarding.shown == nil)

        onboarding.show(.welcome(2))
        onboarding.interfaceDidChange()
        #expect(onboarding.shown == .welcome(2))
    }

    /// Only a moment that covers the window takes Return and locks Home.
    @Test(arguments: [
        (Onboarding.Moment.welcome(1), false), (.welcome(2), true), (.welcome(3), false),
        (.whatsNew(1), false), (.whatsNew(2), false), (.whatsNew(3), true),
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
        let keys = [AppModel.optionalFeaturesAskedKey, AppModel.fetchesAheadKey, LaunchHistory.whatsNewDueKey]
        let previous = keys.map { defaults.object(forKey: $0) }
        for key in keys { defaults.removeObject(forKey: key) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }

        try await withTestModel { model in
            defaults.set(LaunchHistory.appVersion, forKey: LaunchHistory.whatsNewDueKey)
            model.onboarding.show(.welcome(2), isPreview: true)
            var choice = WelcomeChoice(model: model)
            choice.features.fetchAhead = true
            choice.features.briefs = true
            await choice.apply(to: model)?.value
            #expect(!model.fetchesAhead)
            #expect(!model.hasSeenOptionalFeaturesPrompt)
            #expect(defaults.object(forKey: AppModel.optionalFeaturesAskedKey) == nil)

            // A preview of what's new leaves it due for the real update.
            model.onboarding.show(.whatsNew(1), isPreview: true)
            #expect(defaults.string(forKey: LaunchHistory.whatsNewDueKey) == LaunchHistory.appVersion)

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
            model.showOnboardingIfDue(usesNewUI: false, launchPreview: "welcome:3")
            #expect(model.onboarding.shown == .welcome(3))
            #expect(model.onboarding.isPreview)
            model.onboarding.finish()
            // Home is left and re-entered: the same argument is still there.
            model.showOnboardingIfDue(usesNewUI: false, launchPreview: "welcome:3")
            #expect(model.onboarding.shown == nil)
        }
    }
}
