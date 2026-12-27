import AppKit
import Foundation
import LaerCore
import LaerFixtures
import os
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Laer

@Suite(.serialized)
@MainActor
struct AppModelSpecTests {
    @Test func turningBriefsOffAllowsFreshAttemptsWhenEnabledAgain() async {
        let briefs = LectureBriefs()
        let enabled = briefs.isEnabled
        defer { briefs.isEnabled = enabled }
        briefs.attempted.insert("7|source")
        await briefs.setEnabled(false)
        await briefs.setEnabled(true)
        #expect(!briefs.attempted.contains("7|source"))
    }

    @Test func cancelledBrowserSignInIgnoresALateSuccess() async throws {
        try await withTestModel { model in
            await model.signOut()
            let redirect = try #require(URL(string: "itsl-itslearning://login?state=fixture&code=fixture"))
            var finished = false
            let callback = model.beginBrowserSignInForTesting { _ in finished = true }
            try #require(model.isWaitingForBrowser)

            model.cancelBrowserSignIn()
            await callback(redirect)

            #expect(!finished)
            #expect(model.authState == .signingIn)
            #expect(!model.isWaitingForBrowser)
            #expect(!model.isSigningIn)
            #expect(model.snapshots == nil)
            #expect(model.signInStatus == nil)
            #expect(!model.showsSignInCompletion)
        }
    }

    /// Owner, 8 Dec 2026: browser, spinner, green check, skeleton, Home. The check shows only for a
    /// sign-in that opened the account, never for a launch that restores a saved one.
    @Test func finishedBrowserSignInShowsTheCheckUntilHomeTakesOver() async throws {
        try await withTestModel { model in
            guard case .ready(let person) = model.authState else { throw TestFailure.notReady }
            #expect(!model.showsSignInCompletion)
            await model.signOut()
            let redirect = try #require(URL(string: "itsl-itslearning://login?state=fixture&code=fixture"))
            let callback = model.beginBrowserSignInForTesting { _ in
                #expect(Self.isWaiting(SignInOverlay.Stage.current(model: model, search: NewSignInSearch()), canCancel: false))
                await model.installWebsiteIdentityForTesting(person)
            }
            #expect(Self.isWaiting(SignInOverlay.Stage.current(model: model, search: NewSignInSearch()), canCancel: true))

            await callback(redirect)

            #expect(model.authState == .ready(person))
            #expect(model.showsSignInCompletion)
            guard case .signedIn = SignInOverlay.Stage.current(model: model, search: NewSignInSearch()) else {
                throw TestFailure.wrongStage
            }
            model.finishSignInCompletion()
            #expect(!model.showsSignInCompletion)
        }
    }

    /// The real path: token exchange, Keychain save, identity check and the account opening,
    /// here with the previous account's store still open, as after an expired session.
    @Test func browserSignInThroughTheTokenExchangeEndsOnTheCheck() async throws {
        try await withTestModel { model in
            let oldStore = try #require(model.snapshots)
            var saved = 0
            let callback = model.beginBrowserSignInForTesting { _ in
                await model.finishOAuthForTesting { _, _ in Self.freshTokens } save: { _ in
                    saved += 1
                    return true
                }
            }
            await callback(try #require(URL(string: "itsl-itslearning://login?state=fixture&code=fixture")))

            guard case .ready = model.authState else { throw TestFailure.notReady }
            #expect(saved == 1)
            #expect(model.snapshots !== oldStore)
            #expect(model.showsSignInCompletion)
            #expect(model.signInStatus == nil)
        }
    }

    @Test func failedBrowserSignInShowsItsErrorWithNoCheck() async throws {
        try await withTestModel { model in
            await model.signOut()
            await model.finishOAuthForTesting { _, _ in throw URLError(.badServerResponse) } save: { _ in true }

            #expect(model.authState == .signingIn)
            #expect(!model.showsSignInCompletion)
            guard case .chosen(_, let notice) = SignInOverlay.Stage.current(model: model, search: NewSignInSearch()) else {
                throw TestFailure.wrongStage
            }
            #expect(notice == "Sign-in couldn’t be completed. Try again.")
        }
    }

    /// Reviewer, 8 Dec 2026: a fresh account offline must show Home the courses error, not
    /// "Unavailable until the next refresh".
    @Test func failedFirstCoursesReadIsTheErrorHomeShowsForLectures() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/v4" else { return nil }
            throw URLError(.notConnectedToInternet)
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            guard case .failed(let coursesError) = model.coursesState.phase else { throw TestFailure.wrongStage }
            #expect(model.courses.isEmpty)
            #expect(model.homeHasFirstRead)
            #expect(model.upcomingPlansState.phase == .failed(coursesError))
        }
    }

    private enum TestFailure: Error { case notReady, wrongStage }

    private static func isWaiting(_ stage: SignInOverlay.Stage, canCancel expected: Bool) -> Bool {
        if case .waiting(_, let canCancel) = stage { return canCancel == expected }
        return false
    }

    @Test func signOutDiscardsOAuthExchangeThatFinishesAfterwards() async throws {
        try await withTestModel { model in
            let delayed = SuspendedOperation()
            var saveCount = 0
            let exchange = Task {
                await model.finishOAuthForTesting { code, verifier in
                    #expect(code == "fixture")
                    #expect(verifier.count == 43)
                    await delayed.pause()
                    return Self.tokens
                } save: { _ in
                    saveCount += 1
                    return true
                }
            }
            await delayed.waitUntilStarted()
            await model.signOut()
            delayed.resume()
            await exchange.value

            #expect(saveCount == 0)
            #expect(model.authState == .signingIn)
            #expect(model.snapshots == nil)
            #expect(await model.avatarAuthorization(for: FixtureTransport.site.baseURL) == nil)
        }
    }

    @Test func signOutInvalidatesOAuthRenewalBeforeItCanPersist() async throws {
        try await withTestModel { model in
            await model.waitForSearchReadyForTesting()
            let delayed = SuspendedOperation()
            let saves = OSAllocatedUnfairLock(initialState: 0)
            let recovery = SessionRecovery(refresh: {
                await delayed.pause()
                return Self.tokens
            }, persist: { _ in
                saves.withLock { $0 += 1 }
            })
            model.useOAuthForTesting(Self.tokens, recovery: recovery)
            let renewal = Task {
                try await model.fetch(key: "renewal-test") { try await $0.person() }
            }
            await delayed.waitUntilStarted()
            await model.signOut()
            delayed.resume()

            await #expect(throws: RefreshError.staleGeneration) { try await renewal.value }
            #expect(saves.withLock { $0 } == 0)
            #expect(model.authState == .signingIn)
            #expect(await model.avatarAuthorization(for: FixtureTransport.site.baseURL) == nil)
        }
    }

    @Test func verifiedStartupIdentityInvalidatesReadsBeforeSwitchingStores() async throws {
        try await withTestModel { model in
            await model.waitForSearchReadyForTesting()
            let oldStore = try #require(model.snapshots)
            let delayed = SuspendedOperation()
            let oldRead = Task {
                try await model.fetch(key: "identity-test") { _ in
                    await delayed.pause()
                    return 1
                }
            }
            await delayed.waitUntilStarted()
            await model.installVerifiedIdentityForTesting(Person(personId: 2002))
            await #expect(throws: RefreshError.staleGeneration) { try await oldRead.value }
            delayed.resume()

            #expect(model.snapshots !== oldStore)
            #expect(model.authState == .ready(Person(personId: 2002)))
            #expect(model.courses.isEmpty)
            #expect(try await model.fetch(key: "identity-test") { _ in 2 } == 2)
        }
    }

    @Test func planTimesMatchTheCalendarInTheProfilesTimeZone() async throws {
        try await withTestModel { model in
            let date = try #require(ISO8601DateFormatter().date(from: "2026-11-02T13:00:00Z"))
            let events = await model.events(weekContaining: date)
            let event = try #require(events.first { $0.eventId == 41 })
            let start = try #require(event.fromDate)
            let stop = try #require(event.toDate)
            let courseId = try #require(event.courseId)
            try #require(try #require(model.profileTimeZone).secondsFromGMT(for: start) != TimeZone.current.secondsFromGMT(for: start))

            await model.loadPlans(courseId: courseId)
            let plan = try #require(model.plans[courseId]?.first { $0.planId == 602 })
            #expect(plan.courseId == courseId)
            #expect(plan.start == start)
            #expect(plan.stop == stop)
        }
    }

    /// Plans saved before plan times were read in the profile's zone hold shifted times. They stay
    /// on screen until a refresh succeeds, even when the snapshot is recent.
    @Test func plansSavedBeforeProfileZoneTimesAreRefetched() async throws {
        try await withTestModel { model in
            let fresh = try await ItslearningClient(transport: FixtureTransport()).plans(courseId: 11).items
            var shifted = fresh
            shifted[0].start = shifted[0].start?.addingTimeInterval(3600)
            let other = SnapshotStore(rootDirectory: model.localDataRoot, accountKey: "1-2002")
            try await other.save(shifted, collection: "plans-11", coverage: .complete, checkpoint: nil, at: Date())
            await model.installVerifiedIdentityForTesting(Person(personId: 2002))

            await model.loadPlans(courseId: 11)

            #expect(model.plans[11] == fresh)
            #expect(await other.load(PlanPreview.self, collection: "plans-11")?.records == fresh)
        }
    }

    @Test func profileTimeZoneArrivingMidPlansReadDoesNotSaveMacZoneTimes() async throws {
        struct GatedPlansTransport: ReadTransport {
            let base = FixtureTransport()
            let delayed = SuspendedOperation()
            let plansReads = OSAllocatedUnfairLock(initialState: 0)

            func send(_ request: ReadRequest) async throws -> ReadResponse {
                if request.routeTemplate == "course/{id}/plans/all/v1" {
                    let attempt = plansReads.withLock { count in
                        count += 1
                        return count
                    }
                    if attempt == 1 {
                        await delayed.pause()
                    }
                }
                return try await base.send(request)
            }
        }
        let transport = GatedPlansTransport()
        try await withTestModel(transport: transport) { model in
            guard case .ready(let verified) = model.authState else {
                Issue.record("Expected ready auth state")
                return
            }
            let date = try #require(ISO8601DateFormatter().date(from: "2026-11-02T13:00:00Z"))
            let events = await model.events(weekContaining: date)
            let event = try #require(events.first { $0.eventId == 41 })
            let start = try #require(event.fromDate)
            let stop = try #require(event.toDate)
            let courseId = try #require(event.courseId)
            try #require(try #require(verified.timeZone).secondsFromGMT(for: start) != TimeZone.current.secondsFromGMT(for: start))

            await model.installVerifiedIdentityForTesting(Person(personId: verified.personId, fullName: verified.fullName, timeZoneId: nil))
            #expect(model.profileTimeZone == nil)

            let read = Task { await model.loadPlans(courseId: courseId) }
            await transport.delayed.waitUntilStarted()
            await model.installVerifiedIdentityForTesting(verified)
            transport.delayed.resume()
            await read.value

            let plan = try #require(model.plans[courseId]?.first { $0.planId == 602 })
            #expect(plan.start == start)
            #expect(plan.stop == stop)

            let store = try #require(model.snapshots)
            let saved = try #require(await store.saved(.plans(courseId: courseId)))
            let savedPlan = try #require(saved.records.first { $0.planId == 602 })
            #expect(savedPlan.start == start)
            #expect(savedPlan.stop == stop)
        }
    }

    @Test func localDataRemainsUntilDestructiveSignOutIsRequested() async throws {
        try await withTestModel { model in
            guard case .ready(let person) = model.authState else {
                Issue.record("The fixture account must be signed in")
                return
            }
            let folder = model.localDataRoot
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let examPlan = folder.appending(path: "ExamPlan.pdf")
            let fixture = Data("%PDF-fixture".utf8)
            try fixture.write(to: examPlan)

            await model.signOut()
            #expect(try Data(contentsOf: examPlan) == fixture)

            await model.startIsolatedSession(person: person)
            await model.signOut(removeLocalData: true)
            #expect(model.signInStatus == nil)
            #expect(!FileManager.default.fileExists(atPath: examPlan.path))
        }
    }

    @Test func signOutClearsPerCourseAccountPreferences() throws {
        let suite = "signout-prefs-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { discardTestDefaults(defaults, suite: suite) }
        let keys = [
            "recentFiles-1", "studyLinks", CoursePreference.foldedTopics.key(courseId: 7, account: nil), CoursePreference.pinnedPlans.key(courseId: 7, account: nil),
            CoursePreference.donePlans.key(courseId: 7, account: "1-2"), CoursePreference.hiddenResources.key(courseId: 7, account: nil),
        ]
        for key in keys { defaults.set("Example topic", forKey: key) }
        defaults.set("kept", forKey: "coursePlansOverviewOrder")
        AppModel.removeAccountPreferences(from: defaults)
        for key in keys { #expect(defaults.object(forKey: key) == nil, "\(key) survived") }
        #expect(defaults.string(forKey: "coursePlansOverviewOrder") == "kept")
    }

    @Test func destructiveSignOutWipesAllOfflineData() async throws {
        try await withTestModel { model in
            await model.waitForSearchReadyForTesting()
            await model.refreshCourses()
            let store = try #require(model.snapshots)
            try #require(await store.load(Course.self, collection: "courses") != nil)
            let downloads = try #require(model.downloads)
            let briefs = try #require(model.briefs.store)
            let index = try await store.searchDatabase()
            await model.loadFolder(courseId: 11, folderId: nil)
            let syllabus = try #require(model.resources[AppModel.folderKey(courseId: 11, folderId: nil)]?.first { $0.elementId == 702 })
            await model.download(syllabus)
            let file = try #require(await model.savedFileURL(for: syllabus))
            try await briefs.save(GeneratedBrief(planId: 601, courseId: 11, lectureTitle: nil, sourceKey: "example",
                                                  readingTitles: [], language: nil, generatedAt: Date(),
                                                  summary: "Example brief", keyQuestions: [], concepts: []))
            let examPlan = model.localDataRoot.appending(path: "ExamPlan.pdf")
            try Data("%PDF-fixture".utf8).write(to: examPlan)
            let other = SnapshotStore(rootDirectory: model.localDataRoot, accountKey: "1-2002")
            try await other.save([StoredId(1)], collection: "starred", coverage: .complete, checkpoint: nil, at: Date())

            await model.signOut(removeLocalData: true)

            #expect(model.authState == .signingIn)
            #expect(model.signInStatus == nil)
            #expect(model.searchIndex == nil)
            #expect(await store.load(Course.self, collection: "courses") == nil)
            #expect(await other.load(StoredId.self, collection: "starred") == nil)
            #expect(await downloads.allAssets().isEmpty)
            #expect(await briefs.all().isEmpty)
            #expect(!FileManager.default.fileExists(atPath: model.localDataRoot.appending(path: "Accounts").path))
            #expect(!FileManager.default.fileExists(atPath: file.path))
            #expect(!FileManager.default.fileExists(atPath: examPlan.path))
            await #expect(throws: SearchDatabaseError.self) { try await index.count() }
            await #expect(throws: SearchDatabaseError.self) { try await store.searchDatabase() }
            await #expect(throws: CancellationError.self) {
                try await store.save([StoredId(1)], collection: "starred", coverage: .complete, checkpoint: nil, at: Date())
            }
        }
    }

    @Test func conversationLoaderUsesCursorToReachPastFirstTenThreads() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "instantmessages/messagethreads/v4" else { return nil }
            let cursor = request.query.first(where: { $0.name == "fromSortIndex" })?.value
            let range: ClosedRange<Int>
            switch cursor {
            case nil: range = 1...10
            case "90": range = 10...16
            default: return .json("{}", status: 403)
            }
            let items = range.map {
                #"{"InstantMessageThreadId":\#($0),"SortIndex":\#(100 - $0)}"#
            }.joined(separator: ",")
            return .json(#"{"Threads":{"EntityArray":[\#(items)]},"HasMore":\#(cursor == nil)}"#)
        }
        try await withTestModel(transport: transport) { model in
            let loader = ConversationLoader()
            await loader.load(using: model)
            #expect(loader.records.map(\.threadId) == Array(1...10))
            #expect(loader.cursor == 90)
            await loader.loadMore(using: model)
            #expect(loader.records.map(\.threadId) == Array(1...16))
            #expect(loader.cursor == nil)
            #expect(loader.pageError == nil)
            let snapshot = await model.snapshots?.load(MessageThread.self, collection: "message-conversations")
            #expect(snapshot?.records.count == 16)
        }
    }

    @Test func failedConversationContinuationKeepsCompleteSnapshot() async throws {
        let refreshing = OSAllocatedUnfairLock(initialState: false)
        let continuationFails = OSAllocatedUnfairLock(initialState: true)
        let transport = specTransport { request in
            guard request.routeTemplate == "instantmessages/messagethreads/v4" else { return nil }
            if request.query.contains(where: { $0.name == "fromSortIndex" }) {
                if continuationFails.withLock({ $0 }) { return .json("{}", status: 403) }
                return .json(#"{"Threads":{"EntityArray":[{"InstantMessageThreadId":4,"SortIndex":25}]},"HasMore":false}"#)
            }
            if refreshing.withLock({ $0 }) {
                return .json(#"{"Threads":{"EntityArray":[{"InstantMessageThreadId":3,"SortIndex":30}]},"HasMore":true}"#)
            }
            return .json(#"{"Threads":{"EntityArray":[{"InstantMessageThreadId":2,"SortIndex":20},{"InstantMessageThreadId":1,"SortIndex":10}]},"HasMore":false}"#)
        }
        try await withTestModel(transport: transport) { model in
            await model.waitForSearchReadyForTesting()
            let store = try #require(model.snapshots)
            let loader = ConversationLoader()
            await loader.refresh(using: model)
            let saved = try #require(await store.load(MessageThread.self, collection: "message-conversations"))
            try #require(saved.records.map(\.threadId) == [2, 1])
            try #require(saved.checkpoint == nil)

            refreshing.withLock { $0 = true }
            await loader.refresh(using: model)
            try #require(loader.cursor == 30)
            #expect(loader.records.map(\.threadId) == [3])
            #expect(await store.load(MessageThread.self, collection: "message-conversations")?.records == saved.records)
            await loader.loadMore(using: model)
            try #require(loader.pageError != nil)

            let after = try #require(await store.load(MessageThread.self, collection: "message-conversations"))
            #expect(after.records == saved.records)
            #expect(after.lastSuccess == saved.lastSuccess)

            continuationFails.withLock { $0 = false }
            await loader.loadMore(using: model)
            #expect(loader.records.map(\.threadId) == [3, 4])
            #expect(loader.cursor == nil)
            #expect(loader.pageError == nil)
            let complete = try #require(await store.load(MessageThread.self, collection: "message-conversations"))
            #expect(complete.records == loader.records)
            #expect(complete.coverage == .complete)
            #expect(complete.checkpoint == nil)
        }
    }

    @Test func refreshOverlappingAFullyPagedListSavesTheMergedList() async throws {
        let newMessage = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "instantmessages/messagethreads/v4" else { return nil }
            if request.query.contains(where: { $0.name == "fromSortIndex" }) {
                return .json(#"{"Threads":{"EntityArray":[{"InstantMessageThreadId":1,"SortIndex":10}]},"HasMore":false}"#)
            }
            if newMessage.withLock({ $0 }) {
                return .json(#"{"Threads":{"EntityArray":[{"InstantMessageThreadId":2,"SortIndex":40},{"InstantMessageThreadId":3,"SortIndex":30}]},"HasMore":true}"#)
            }
            return .json(#"{"Threads":{"EntityArray":[{"InstantMessageThreadId":3,"SortIndex":30},{"InstantMessageThreadId":2,"SortIndex":20}]},"HasMore":true}"#)
        }
        try await withTestModel(transport: transport) { model in
            await model.waitForSearchReadyForTesting()
            let store = try #require(model.snapshots)
            let loader = ConversationLoader()
            await loader.refresh(using: model)
            await loader.loadMore(using: model)
            let paged = try #require(await store.load(MessageThread.self, collection: "message-conversations"))
            try #require(paged.records.map(\.threadId) == [3, 2, 1])
            try #require(paged.coverage == .complete)

            newMessage.withLock { $0 = true }
            await loader.refresh(using: model)
            try #require(loader.records.map(\.threadId) == [2, 3, 1])
            try #require(loader.cursor == nil)

            let saved = try #require(await store.load(MessageThread.self, collection: "message-conversations"))
            #expect(saved.records.map(\.threadId) == [2, 3, 1])
            #expect(saved.coverage == .complete)
            #expect(saved.lastSuccess > paged.lastSuccess)
        }
    }

    @Test func calendarDistinguishesACompleteEmptyWeekFromAReadFailure() async throws {
        let fails = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "calendar/events/v1" else { return nil }
            return .json(FixtureResponses.page("", count: 0), status: fails.withLock({ $0 }) ? 403 : 200)
        }
        try await withTestModel(transport: transport) { model in
            let date = Date()
            guard case .loaded(let events, let complete) = await model.loadWeekEvents(weekContaining: date) else {
                Issue.record("Expected a successful empty week")
                return
            }
            #expect(events.isEmpty && complete)
            fails.withLock { $0 = true }
            guard case .failed(let message) = await model.loadWeekEvents(weekContaining: date) else {
                Issue.record("Expected a failed refresh")
                return
            }
            #expect(!message.isEmpty)
            #expect(await model.cachedWeekEvents(weekContaining: date)?.coverage == .complete)
        }
    }

    @Test func prefetchedFilesAreEvictedAndExplicitlyOpenedFilesAreKept() async throws {
        try await withTestModel { model in
            await model.waitForSearchReadyForTesting()
            await model.loadFolder(courseId: 11, folderId: nil)
            await model.loadFolder(courseId: 11, folderId: 701)
            let store = try #require(model.downloads)
            let syllabus = try #require(model.resources[AppModel.folderKey(courseId: 11, folderId: nil)]?.first { $0.elementId == 702 })
            let notes = try #require(model.resources[AppModel.folderKey(courseId: 11, folderId: 701)]?.first { $0.elementId == 704 })
            await model.download(syllabus, isAutoPrefetched: true)
            await model.download(notes, isAutoPrefetched: true)
            #expect(model.savedAssets[syllabus.id]?.isAutoPrefetched == true)
            #expect(model.savedAssets[notes.id]?.isAutoPrefetched == true)
            await model.open(syllabus)
            let keptFile = try #require(model.viewerItem?.fileURL)
            await model.enforcePrefetchQuota(store: store, maxBytes: 0)
            #expect(model.savedAssets[syllabus.id]?.isAutoPrefetched == false)
            #expect(model.savedAssets[notes.id] == nil)
            #expect(await store.asset(for: notes.id) == nil)
            #expect(FileManager.default.fileExists(atPath: keptFile.path))
        }
    }

    private nonisolated static let freshTokens = OAuthTokens(
        accessToken: "example-access", refreshToken: "example-refresh", expiresAt: .distantFuture
    )

    private nonisolated static let tokens = OAuthTokens(
        accessToken: "example-access", refreshToken: "example-refresh", expiresAt: .distantPast
    )

    @Test func coursesLoadAndToggleActiveMovesBetweenActiveAndArchived() async throws {
        let transport = FixtureTransport()
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            await model.refreshStarred()
            #expect(model.courses.map(\.courseId) == [11, 12, 13])
            #expect(model.activeCourses.map(\.courseId) == [12])
            #expect(model.archivedCourses.map(\.courseId) == [11, 13])

            let active = try #require(model.courses.first { $0.courseId == 12 })
            try await model.toggleActive(active)

            #expect(model.starredIds.isEmpty)
            #expect(model.archivedCourses.isEmpty)
            #expect(model.activeCourses.map(\.courseId) == [11, 12, 13])
            #expect(transport.writes.all.contains { $0.routeTemplate == "courses/{id}/toggleFavorite/v1" })
        }
    }

    /// Also after a restart, and a new course takes the hue the active ones use least.
    @Test func aCourseKeepsItsColourWhateverIsStarred() async throws {
        let list = OSAllocatedUnfairLock(initialState: [11, 12, 13])
        let transport = RecordingTransport(writes: ["courses/{id}/toggleFavorite/v1": .json("{}")], reads: specTransport { request in
            guard request.routeTemplate == "courses/v4" else { return nil }
            let ids = list.withLock { $0 }
            return .json(FixtureResponses.page(ids.map { #"{"CourseId":\#($0),"Title":"Course \#($0)"}"# }.joined(separator: ","), count: ids.count))
        })
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            await model.refreshStarred()
            let first = model.courseColorSlots
            #expect(first == [12: 0, 11: 1, 13: 2], "a first run numbers the active courses first")
            for id in [11, 13, 12, 11] {
                try await model.toggleActive(try #require(model.courses.first { $0.courseId == id }))
                #expect(model.courseColorSlots == first)
            }
            list.withLock { $0 = [9, 11, 12, 13] }
            model.starredIds = [9, 12]
            await model.refreshCourses()
            #expect(model.courseColorSlots == first.merging([9: 1]) { old, _ in old })
            let url = try #require(model.accountFile("course-colors.json"))
            #expect(try JSONDecoder().decode([Int: Int].self, from: Data(contentsOf: url)) == model.courseColorSlots)
        }
    }

    @Test func courseContentLoadsAndEmptyCourseHasEmptyCollections() async throws {
        try await withTestModel { model in
            await model.loadUpdates(courseId: 11)
            await model.loadPlans(courseId: 11)
            await model.loadFolder(courseId: 11, folderId: nil)

            #expect(model.updates[11]?.isEmpty == false)
            #expect(model.plans[11]?.first?.planId == 601)
            let rootResources = model.resources[AppModel.folderKey(courseId: 11, folderId: nil)] ?? []
            #expect(rootResources.contains { $0.title == "Syllabus.pdf" })
            #expect(rootResources.contains { $0.title == "Course page" })

            await model.refreshUpdates(courseId: 11)
            #expect(model.updatesState[11]?.phase == .idle)
            #expect(model.updates[11]?.isEmpty == false)

            await model.loadUpdates(courseId: 13)
            await model.loadFolder(courseId: 13, folderId: nil)
            #expect(model.updates[13]?.isEmpty == true)
            #expect(model.resources[AppModel.folderKey(courseId: 13, folderId: nil)]?.isEmpty == true)
        }
    }

    @Test func signedOutSessionRecoversOnBeginSignIn() async throws {
        try await withTestModel(signedOut: true) { model in
            await model.refreshCourses()
            #expect(model.courses.isEmpty)
            #expect(model.sessionNotice != nil)

            model.beginSignIn()
            await model.refreshAll()

            #expect(model.courses.map(\.courseId) == [11, 12, 13])
        }
    }

    @Test func openingMaterialSavesOpensTabAndReusesLocalFile() async throws {
        try await withTestModel { model in
            await model.loadFolder(courseId: 11, folderId: nil)
            let rootResources = model.resources[AppModel.folderKey(courseId: 11, folderId: nil)] ?? []
            let syllabus = try #require(rootResources.first { $0.title == "Syllabus.pdf" })
            let coursePage = try #require(rootResources.first { $0.title == "Course page" })

            await model.open(syllabus)

            let savedURL = try #require(model.viewerItem?.fileURL)
            #expect(FileManager.default.fileExists(atPath: savedURL.path))
            #expect(model.savedAssets[syllabus.id] != nil)
            #expect(model.viewerTabs.contains { $0.id == syllabus.id })

            let tab = try #require(model.viewerTabs.first { $0.id == syllabus.id })
            model.closeTab(tab)
            #expect(model.viewerItem == nil)
            #expect(model.viewerTabs.isEmpty)

            await model.open(syllabus)
            #expect(model.viewerItem?.fileURL == savedURL)

            await model.open(coursePage)
            #expect(model.downloadStates[coursePage.id] == .websiteOnly)
            #expect(!model.viewerTabs.contains { $0.id == coursePage.id })
        }
    }

    @Test func messagesAndAssignmentsSupportReadsAndExplicitWrites() async throws {
        let transport = FixtureTransport()
        try await withTestModel(transport: transport) { model in
            let list = try await model.fetch(key: "threads") { try await $0.messageThreads() }
            #expect(list.threads.map(\.threadId) == [300, 301, 302])

            let first = UploadPart(fileName: "draft.txt", contentType: "text/plain", data: Data("first".utf8))
            let second = UploadPart(fileName: "image.png", contentType: "image/png", data: Data([0, 1, 2]))
            let parts = [first, second]
            let composedThreadId = try await model.write {
                try await $0.sendMessage(text: "  Hello & welcome\n", toPersonIds: [3, 4], attachments: parts).threadId
            }
            #expect(composedThreadId == 300)

            let reply = try await model.write {
                try await $0.sendMessage(text: "  Reply <3\n", threadId: 300, attachments: parts)
            }
            #expect(reply.threadId == 300)

            let assignment = try await model.fetch(key: "assignment-70") { try await $0.assignment(elementId: 70) }
            #expect(assignment.title == "Essay draft")
            let answerId = try await model.submitAssignment(
                elementId: assignment.elementId, text: "  A & B < C > D\nnext line\n\nnew paragraph  \n", attachments: parts
            )
            #expect(answerId == 900)

            await #expect(throws: APIError.self) {
                try await model.fetch(key: "assignment-999") { try await $0.assignment(elementId: 999) }
            }

            let messageUpload = "/restapi/personal/instantmessages/attachment/v1"
            let messages = "/restapi/personal/instantmessages/v2"
            let answerUpload = "/restapi/personal/fileupload/temp/v1"
            let answers = "/restapi/personal/assignments/70/answers/v1"
            let writes = transport.writes.all
            #expect(writes.map(\.method) == Array(repeating: .post, count: 9))
            #expect(writes.map(\.relativeURLString) == [
                messageUpload, messageUpload, messages,
                messageUpload, messageUpload, messages,
                answerUpload, answerUpload, answers,
            ])
            let fileId = "00000000-0000-0000-0000-000000000001"
            let answerFile = #"{"FileRepoId":"repo-1","SignedFileRepoId":"signed-1","Name":"answer.pdf","MimeType":"application/pdf"}"#
            let expected: [WriteBody] = [
                .multipart([first]), .multipart([second]),
                .json(Data(#"{"Text":"  Hello & welcome\n","ToPersonIds":[3,4],"FileIds":["\#(fileId)","\#(fileId)"]}"#.utf8)),
                .multipart([first]), .multipart([second]),
                .json(Data(#"{"Text":"  Reply <3\n","InstantMessageThreadId":300,"FileIds":["\#(fileId)","\#(fileId)"]}"#.utf8)),
                .multipart([first]), .multipart([second]),
                .json(Data(#"{"Text":"<p>A &amp; B &lt; C &gt; D<br>next line</p><p>new paragraph</p>","Files":[\#(answerFile),\#(answerFile)]}"#.utf8)),
            ]
            let actualBodies = try writes.map { try canonicalWriteBody($0.body) }
            #expect(actualBodies == (try expected.map(canonicalWriteBody)))
        }
    }

    @Test func assignmentPreflightChecksFreshAvailabilityBeforeUploading() async throws {
        let fresh = #"{"ElementId":70,"ActiveFrom":"2099-01-15T14:00:00Z","Files":[]}"#
        let reads = RecordingTransport(routes: ["assignments/{id}/v1": fresh])
        let transport = RecordingTransport(writes: [
            "fileupload/temp/v1": .json(#"{"FileRepoId":"fixture-upload"}"#),
            "assignments/{id}/answers/v1": .json(#"{"AnswerId":55}"#),
        ], reads: reads)
        try await withTestModel(transport: transport) { model in
            let collection = SnapshotCollection.assignment(elementId: 70)
            let store = try #require(model.snapshots)
            let legacy = try JSONDecoder().decode(Assignment.self, from: Data(#"{"ElementId":70,"ActiveFrom":0}"#.utf8))
            try await store.save([legacy], collection: collection.key, coverage: .complete, checkpoint: nil, at: Date())
            let loader = CollectionLoader(collection)
            await loader.restore(using: model)
            let displayed = try #require(loader.records.first)
            try #require(ItslearningWriter.assignmentSubmissionUnavailableReason(for: displayed) == nil)
            let file = UploadPart(fileName: "draft.txt", contentType: "text/plain", data: Data("Fixture".utf8))

            await #expect(throws: WriteError.assignmentUnavailable("This assignment isn't open for submissions yet")) {
                try await model.submitAssignment(elementId: displayed.elementId, text: "Draft", attachments: [file])
            }
            #expect(transport.requests.filter { $0.routeTemplate == "assignments/{id}/v1" }.map(\.path) == [
                "/restapi/personal/assignments/70/v1",
            ])
            #expect(transport.writes.isEmpty)
        }
    }

    @Test func signedPageLinkOnlyOpensTheSameDestinationFromAFreshRead() async throws {
        let body = #"""
            {"elementId":10,"contentBlocks":[{"contentBlockId":1,
              "processedText":"<a href='/file/11?signature=fixture-renewed&amp;document=one'>Read</a><a href='/file/11?document=two&amp;signature=fixture-other'>Other</a>"}]}
            """#
        let transport = RecordingTransport(routes: ["pages/{id}/v1": body])
        try await withTestModel(transport: transport) { model in
            let resource = Resource(elementId: 10, elementType: "LearningToolElement", title: "Page")
            let link = "/file/11?document=one&Signature=laer-redacted-link"
            let refreshed = await model.freshPageLink(link, resource: resource, blockId: 1)
            #expect(refreshed == "/file/11?signature=fixture-renewed&document=one")
            #expect(await model.freshPageLink(link, resource: resource, blockId: 2) == nil)
            #expect(await model.freshPageLink("/file/11?document=removed&sig=fixture-old", resource: resource, blockId: 1) == nil)
            let site = try #require(model.site?.baseURL)
            let absolute = await model.freshPageLink("https://example.itslearning.com" + link, resource: resource, blockId: 1, base: site)
            #expect(absolute == "https://example.itslearning.com/file/11?signature=fixture-renewed&document=one")
            #expect(transport.requests.filter { $0.routeTemplate == "pages/{id}/v1" }.count == 4)
        }
    }

    @Test func pageAttachmentsWithoutIdsKeepSeparateSavedFiles() async throws {
        try await withTestModel { model in
            let decoder = JSONDecoder()
            let first = try decoder.decode(ContentFile.self, from: Data(
                #"{"name":"First.pdf","url":"https://example.itslearning.com/file/11?document=first-fixture&Signature=fixture-first"}"#.utf8))
            let second = try decoder.decode(ContentFile.self, from: Data(
                #"{"name":"Second.pdf","url":"https://example.itslearning.com/file/11?document=second-fixture"}"#.utf8))

            await model.openContentFile(first, blockId: 1)
            let firstTab = try #require(model.viewerItem)
            await model.openContentFile(second, blockId: 1)
            let secondTab = try #require(model.viewerItem)

            #expect(firstTab.id != secondTab.id)
            #expect(firstTab.fileURL != secondTab.fileURL)
            #expect(secondTab.title == "Second.pdf")
            #expect(!firstTab.id.contains("first-fixture"))
            #expect(!secondTab.id.contains("second-fixture"))

            var signedAgain = first
            signedAgain.url = "https://example.itslearning.com/file/11?signature=fixture-second&document=first-fixture"
            await model.openContentFile(signedAgain, blockId: 1)
            #expect(model.viewerItem?.fileURL == firstTab.fileURL)
            let cached = try decoder.decode(ContentFile.self, from: JSONEncoder().encode(signedAgain))
            #expect(cached.url == nil)
            model.closeViewer()
            await model.openContentFile(cached, blockId: 1)
            #expect(model.viewerItem?.fileURL == firstTab.fileURL)
            #expect(await model.downloads?.allAssets().count == 2)
        }
    }

    @Test(arguments: [
        "https://example.itslearning.com/file/11?document=replacement&Signature=fixture-new",
        "https://example.itslearning.com/file/11",
    ])
    func pageAttachmentDoesNotReuseUnverifiedLegacyBytes(url: String) async throws {
        try await withTestModel { model in
            let link = #"{"name":"Fixture.pdf","url":"\#(url)"}"#
            let file = try JSONDecoder().decode(ContentFile.self, from: Data(link.utf8))
            let store = try #require(model.downloads)
            let stage = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: stage) }
            try FixtureFiles.pdf(title: "Old fixture").write(to: stage)
            let old = try await store.commit(
                stagedFile: stage, resourceKey: "content-file:1:https://example.itslearning.com/file/11",
                suggestedName: "Fixture.pdf", contentType: "application/pdf", at: Date()
            )
            let oldURL = try #require(store.fileURLIfPresent(for: old))

            await model.openContentFile(file, blockId: 1)

            let opened = try #require(model.viewerItem?.fileURL)
            #expect(opened != oldURL)
            #expect(await store.asset(for: old.id) == old)
            #expect(FileManager.default.fileExists(atPath: oldURL.path))
            #expect(await store.allAssets().count == 2)
        }
    }

    @Test func legacyPageAttachmentWithAProvenFullURLCanReopenWithAnExpiredLink() async throws {
        try await withTestModel { model in
            let link = #"""
                {"name":"Fixture.pdf","url":"https://example.itslearning.com/file/missing?document=one&Signature=fixture-new"}
                """#
            let file = try JSONDecoder().decode(ContentFile.self, from: Data(link.utf8))
            let previous = try #require(file.previousDownloadIdentifier)
            let store = try #require(model.downloads)
            let stage = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: stage) }
            try FixtureFiles.pdf(title: "Fixture").write(to: stage)
            let old = try await store.commit(
                stagedFile: stage, resourceKey: "content-file:1:\(previous)",
                suggestedName: "Fixture.pdf", contentType: "application/pdf", at: Date()
            )
            let savedURL = try #require(store.fileURLIfPresent(for: old))

            await model.openContentFile(file, blockId: 1)
            #expect(model.viewerItem?.fileURL == savedURL)
            #expect(await store.allAssets().map(\.id) == [AppModel.contentFileKey(file, blockId: 1)])
        }
    }

    @Test func aResignedPageAttachmentFindsItsSavedFullURLHashAfterRefresh() async throws {
        let fresh = #"""
            {"elementId":10,"contentBlocks":[{"contentBlockId":1,"files":[
              {"name":"Fixture.pdf","url":"https://example.itslearning.com/file/11?document=other&Signature=fixture-replacement"},
              {"name":"Fixture.pdf","url":"https://example.itslearning.com/file/11?Signature=fixture-renewed&document=one"}
            ]}]}
            """#
        let transport = RecordingTransport(routes: ["pages/{id}/v1": fresh])
        try await withTestModel(transport: transport) { model in
            let resource = Resource(elementId: 10, elementType: "LearningToolElement", title: "Page")
            let collection = SnapshotCollection.page(for: resource)
            let previous = #"""
                {"elementId":10,"contentBlocks":[{"contentBlockId":1,"files":[
                  {"name":"Fixture.pdf","url":"https://example.itslearning.com/file/11?document=one&Signature=fixture-old"}
                ]}]}
                """#
            let oldPage = try JSONDecoder().decode(PageContent.self, from: Data(previous.utf8))
            let oldHash = try #require(oldPage.contentBlocks?.first?.files?.first?.previousDownloadIdentifier)
            let snapshots = try #require(model.snapshots)
            try await snapshots.save([oldPage], collection: collection.key, coverage: .complete, checkpoint: nil, at: Date())
            let store = try #require(model.downloads)
            let stage = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: stage) }
            try FixtureFiles.pdf(title: "Previously downloaded fixture").write(to: stage)
            let old = try await store.commit(
                stagedFile: stage, resourceKey: "content-file:1:\(oldHash)", suggestedName: "Fixture.pdf",
                contentType: "application/pdf", at: Date()
            )
            let oldURL = try #require(store.fileURLIfPresent(for: old))

            let loader = CollectionLoader(collection)
            await loader.refresh(using: model)
            let files = try #require(loader.records.first?.orderedBlocks.first?.files)
            await model.openContentFile(files[0], blockId: 1)
            #expect(model.viewerItem?.fileURL != oldURL)
            #expect(await store.asset(for: old.id) == old)
            model.closeViewer()

            // A second refresh can overwrite the page snapshot before the user opens a file.
            await loader.refresh(using: model)
            let cached = try #require(await snapshots.saved(collection)?.records.first?.orderedBlocks.first?.files?[1])
            #expect(cached.url == nil)
            await model.openContentFile(cached, blockId: 1)
            #expect(model.viewerItem?.fileURL == oldURL)
            #expect(await store.asset(for: old.id) == nil)
            #expect(await store.allAssets().count == 2)
        }
    }

    @Test func messageAttachmentSavesOpensAndReusesLocalFile() async throws {
        try await withTestModel { model in
            let list = try await model.fetch(key: "threads") { try await $0.messageThreads() }
            let thread = try #require(list.threads.first { $0.threadId == 300 })
            var message = try #require(thread.recentMessages?.items?.first { $0.attachmentUrl != nil })
            let key = AppModel.messageAttachmentKey(message.messageId)

            await model.openMessageAttachment(message, threadId: thread.threadId)

            let savedURL = try #require(model.viewerItem?.fileURL)
            #expect(model.viewerItem?.title == "outline.pdf")
            #expect(FileManager.default.fileExists(atPath: savedURL.path))
            let store = try #require(model.downloads)
            #expect(await store.asset(for: key) != nil)

            model.closeViewer()
            message.attachmentUrl = "/file/missing"
            await model.openMessageAttachment(message, threadId: thread.threadId)
            #expect(model.viewerItem?.fileURL == savedURL)

            model.closeViewer()
            message.messageId += 1
            await model.openMessageAttachment(message, threadId: thread.threadId)
            #expect(model.downloadStates[AppModel.messageAttachmentKey(message.messageId)] == .websiteOnly)
            #expect(model.viewerItem == nil)
        }
    }

    @Test func unsupportedNotificationAttachmentIsNotSaved() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "instantmessages/messagethreads/{id}/messages/v3" else { return nil }
            return .json(#"""
            {"Messages": {"EntityArray": [
              {"MessageId": 12, "AttachmentName": "bundle.zip", "AttachmentUrl": "/file/archive"}
            ]}, "HasMore": false}
            """#)
        }
        try await withTestModel(transport: transport) { model in
            let message = try JSONDecoder().decode(InstantMessage.self, from: Data(
                #"{"MessageId": 12, "AttachmentName": "bundle.zip"}"#.utf8))
            let website = FixtureTransport.site.baseURL.appending(path: "file/archive")
            #expect(await model.openMessageAttachment(message, threadId: 300, fromNotification: true) == website)
            #expect(model.downloadStates[AppModel.messageAttachmentKey(12)] == .websiteOnly)
            #expect(await model.downloads?.allAssets().isEmpty == true)
        }
    }

    @Test(arguments: [false, true])
    func notificationAttachmentReusesWebsiteURLResolvedOnFirstOpen(hasSavedCopy: Bool) async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "instantmessages/messagethreads/{id}/messages/v3" else { return nil }
            return .json(#"""
            {"Messages": {"EntityArray": [
              {"MessageId": 11, "AttachmentName": "outline.bin", "AttachmentUrl": "/file/11"}
            ]}, "HasMore": false}
            """#)
        }
        try await withTestModel(transport: transport) { model in
            let message = try JSONDecoder().decode(InstantMessage.self, from: Data(
                #"{"MessageId": 11, "AttachmentName": "outline.bin"}"#.utf8
            ))
            let key = AppModel.messageAttachmentKey(message.messageId)
            let website = FixtureTransport.site.baseURL.appending(path: "file/11")
            let store = try #require(model.downloads)
            if hasSavedCopy {
                var previousMessage = message
                previousMessage.attachmentUrl = "/file/11"
                await model.openMessageAttachment(previousMessage, threadId: 300)
                try #require(await store.asset(for: key) != nil)
                model.closeViewer()
            }
            #expect(model.messageAttachmentWebsiteURL(message) == nil)

            let first = await model.openMessageAttachment(message, threadId: 300, fromNotification: true)
            #expect(first == website)
            #expect(model.downloadStates[key] == .websiteOnly)
            #expect((await store.asset(for: key) != nil) == hasSavedCopy)
            #expect(model.messageAttachmentWebsiteURL(message) == website)

            let second = await model.openMessageAttachment(message, threadId: 300, fromNotification: true)
            #expect(second == website)

            await model.signOut()
            #expect(model.messageAttachmentWebsiteURL(message) == nil)
        }
    }

    @Test func explicitWriteShowsSignedOutError() async throws {
        let transport = RecordingTransport(writes: ["instantmessages/v2": .json("{}", status: 401)], reads: FixtureWorld())
        try await withTestModel(transport: transport) { model in
            #expect(transport.requests.isEmpty)
            let action = WriteAction()
            let sent = await action.run {
                _ = try await model.write {
                    try await $0.sendMessage(text: "Hello", threadId: 300, attachments: [])
                }
            }
            #expect(!sent)
            #expect(action.phase == .failed("Your session has ended. Sign in, then try again."))
            #expect(transport.writes.map(\.routeTemplate) == ["instantmessages/v2"])
        }
    }

    private func canonicalWriteBody(_ body: WriteBody) throws -> WriteBody {
        guard case .json(let data) = body else { return body }
        let object = try JSONSerialization.jsonObject(with: data)
        return .json(try JSONSerialization.data(withJSONObject: object, options: .sortedKeys))
    }

    @Test func calendarEventsFilterToRequestedWeek() async throws {
        try await withTestModel { model in
            let formatter = ISO8601DateFormatter()
            let targetWeek = try #require(formatter.date(from: "2026-11-03T12:00:00Z"))
            let earlierWeek = try #require(formatter.date(from: "2026-10-20T12:00:00Z"))

            let activeEvents = await model.events(weekContaining: targetWeek)
            #expect(activeEvents.map(\.eventId) == [41])

            let emptyWeekEvents = await model.events(weekContaining: earlierWeek)
            #expect(emptyWeekEvents.isEmpty)
        }
    }

    /// Online answers were kept under the account store's address in memory, which the next account's store can get.
    @Test func onlineAnswersAreNotReusedAfterTheAccountChanges() async throws {
        let transport = specTransport { _ in nil }
        try await withTestModel(transport: transport) { model in
            let course = Course(courseId: 11, title: "Course one")
            func reads() -> Int { transport.requests.count { $0.routeTemplate == "courses/{id}/resources/search/v1" } }
            func search() async -> (reads: Int, answered: Int) {
                let before = reads()
                let summary = await model.onlineSearch("Syllabus", courses: [course], fileExtension: nil) { _ in }
                return (reads() - before, summary.searched)
            }
            for person in 100..<110 {
                await model.startIsolatedSession(person: Person(personId: person))
                let first = await search()
                #expect(first.answered == 1, "Account \(person) got no answer at all")
                #expect(first.reads == 1, "Account \(person) got an earlier account's answer")
                let again = await search()
                #expect(again.answered == 1 && again.reads == 0, "The same account asks once")
            }
        }
    }

    /// Found once saved, and once after updating from a version that did not read these files. A hit opens at its slide.
    @Test(arguments: [("docx", nil), ("pptx", 1)] as [(String, Int?)])
    func aWordInsideASavedOfficeFileIsFoundAndOpensThere(format: String, page: Int?) async throws {
        let bytes = format == "docx" ? OfficeFileFixture.docx(["Opening", "The zanzibar example"])
            : OfficeFileFixture.pptx([.init("Opening"), .init("Left out", isHidden: true), .init("The zanzibar example")])
        try await withTestModel(fileFetcher: { _, _ in
            let staged = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try bytes.write(to: staged)
            return .init(file: staged, suggestedName: "Example.\(format)", contentType: UTType(filenameExtension: format)?.preferredMIMEType)
        }) { model in
            @MainActor func hits() async -> [SearchHit] {
                await model.search("zanzibar", scope: .course(11), kinds: [], fileExtension: nil)
            }
            await model.waitForSearchReadyForTesting()
            let resource = Resource(elementId: 702, elementType: "LearningToolElement", title: "Example.\(format)", courseId: 11)
            await model.download(resource)
            await model.waitForDocumentSearchForTesting()
            #expect(await hits().map { $0.document?.page } == [page])

            // As an earlier version left it: the file saved, and nothing about it in the index.
            let index = try #require(model.searchIndex)
            try await index.removeDocument(resourceKey: resource.id)
            try #require(await hits().isEmpty)
            await model.loadSearchIndex()
            await model.waitForDocumentSearchForTesting()
            let hit = try #require(await hits().first)
            #expect(try await index.documentKeysNeedingIndex(Array(model.savedAssets.values), includeOCR: false).isEmpty, "it is read again at every launch")

            model.openSearchDocument(hit)
            await waitUntil { model.viewerItem != nil }
            #expect(model.viewerItem?.id == resource.id && model.viewerItem?.startPage == page)
        }
    }

    @Test func searchIndexesCoursesPlansSavedPDFPagesAndMergesOnlineHits() async throws {
        try await withTestModel { model in
            await model.waitForSearchReadyForTesting()
            await model.refreshCourses()
            await model.loadFolder(courseId: 11, folderId: nil)
            await model.loadPlans(courseId: 11)

            let courseHits = await model.search("Course two", scope: .everywhere, kinds: Set(SearchKind.allCases), fileExtension: nil)
            #expect(courseHits.contains { $0.id == "course-12" })

            let planHits = await model.search("introduction and reading", scope: .everywhere, kinds: Set(SearchKind.allCases), fileExtension: nil)
            #expect(planHits.contains { $0.id == "plan-11-601" })

            let rootResources = model.resources[AppModel.folderKey(courseId: 11, folderId: nil)] ?? []
            let syllabus = try #require(rootResources.first { $0.title == "Syllabus.pdf" })
            await model.open(syllabus)
            await model.waitForDocumentSearchForTesting()

            let pdfHits = await model.search("silted up", scope: .everywhere, kinds: Set(SearchKind.allCases), fileExtension: nil)
            let pageHit = try #require(pdfHits.first { $0.id == "document-LearningToolElement-702-1" })
            #expect(pageHit.document?.page == 1)

            var streamedOnlineHits: [SearchHit] = []
            let summary = await model.onlineSearch("Syllabus", courses: model.courses, fileExtension: nil) { batch in
                streamedOnlineHits.append(contentsOf: batch)
            }
            #expect(summary.searched == model.courses.count)
            #expect(streamedOnlineHits.contains { $0.id == "material-11-learningtoolelement-702" })
            #expect(streamedOnlineHits.contains { $0.id == "material-11-learningtoolelement-799" })

            let localMaterialHits = await model.search("Syllabus", scope: .everywhere, kinds: [.material], fileExtension: nil)
            let merged = SearchHit.unique(localMaterialHits + streamedOnlineHits)
            #expect(merged.filter { $0.id == "material-11-learningtoolelement-702" }.count == 1)
        }
    }

    @Test func sweepTemporarySessionFoldersRemovesLegacyEphemeralAndOfficeDirectories() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LaerSweepTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let ephemeral = dir.appending(path: "LaerEphemeral-123")
        let office = dir.appending(path: "LaerOffice-456")
        let unrelated = dir.appending(path: "KeepMe")
        try FileManager.default.createDirectory(at: ephemeral, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: office, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: true)

        #expect(AppModel.sweepTemporarySessionFolders(in: dir))
        #expect(!FileManager.default.fileExists(atPath: ephemeral.path))
        #expect(!FileManager.default.fileExists(atPath: office.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }

    @Test func launchSweepsAbandonedDownloadsAndSignOutLeavesRunningOnes() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LaerSweepTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let running = UUID().uuidString, folder = UUID().uuidString
        let yesterday: [FileAttributeKey: Any] = [.modificationDate: Date(timeIntervalSinceNow: -25 * 3600)]
        for name in [UUID().uuidString, "CFNetworkDownload_Ab12.tmp", "KeepMe", running] {
            let file = dir.appending(path: name)
            try Data("example".utf8).write(to: file)
            if name != running { try FileManager.default.setAttributes(yesterday, ofItemAtPath: file.path) }
        }
        try FileManager.default.createDirectory(at: dir.appending(path: folder), withIntermediateDirectories: false, attributes: yesterday)
        AppModel.sweepTemporarySessionFolders(in: dir)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 5)
        AppModel.sweepTemporarySessionFolders(in: dir, abandonedDownloads: true)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: dir.path)) == ["KeepMe", running, folder])
    }

    @Test func optionalFeaturesDefaultOffAndPersistOnboardingChoice() async throws {
        let defaults = UserDefaults.standard
        let priorFetch = defaults.object(forKey: AppModel.fetchesAheadKey)
        let priorAsked = defaults.object(forKey: AppModel.optionalFeaturesAskedKey)
        defaults.removeObject(forKey: AppModel.fetchesAheadKey)
        defaults.removeObject(forKey: AppModel.optionalFeaturesAskedKey)
        defer {
            if let priorFetch { defaults.set(priorFetch, forKey: AppModel.fetchesAheadKey) }
            else { defaults.removeObject(forKey: AppModel.fetchesAheadKey) }
            if let priorAsked { defaults.set(priorAsked, forKey: AppModel.optionalFeaturesAskedKey) }
            else { defaults.removeObject(forKey: AppModel.optionalFeaturesAskedKey) }
        }

        try await withTestModel { model in
            #expect(!model.fetchesAhead)
            #expect(!model.hasSeenOptionalFeaturesPrompt)
            await model.dismissOptionalFeaturesPrompt(fetchAhead: true, lectureBriefs: false)
            #expect(model.hasSeenOptionalFeaturesPrompt)
            #expect(model.fetchesAhead)
            await model.dismissOptionalFeaturesPrompt(fetchAhead: false, lectureBriefs: false)
            #expect(!model.fetchesAhead)
        }
    }

    @Test func choosingTheSameSearchResultAgainAsksForItsPageAgain() async throws {
        try await withTestModel { model in
            await model.waitForSearchReadyForTesting()
            await model.loadFolder(courseId: 11, folderId: nil)
            let folder = model.resources[AppModel.folderKey(courseId: 11, folderId: nil)] ?? []
            await model.download(try #require(folder.first { $0.title == "Syllabus.pdf" }))
            await model.waitForDocumentSearchForTesting()
            let hits = await model.search("silted up", scope: .everywhere, kinds: [.material], fileExtension: nil)
            let hit = try #require(hits.first { $0.document?.page != nil })

            model.openSearchDocument(hit)
            await waitUntil { model.viewerItem != nil }
            let first = try #require(model.viewerItem)
            #expect(first.startPage == hit.document?.page)
            model.openSearchDocument(hit)
            await waitUntil(timeout: .seconds(2)) { model.viewerItem?.pageRequest != first.pageRequest }
            #expect(model.viewerItem?.pageRequest != first.pageRequest)
            #expect(model.viewerItem?.startPage == first.startPage)
        }
    }

    /// Only a file that failed before, or one the person deleted, is left alone.
    @Test func aReadingWhoseFetchAheadWasStoppedIsFetchedNextTime() async throws {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: AppModel.fetchesAheadKey)
        defer {
            if let original { defaults.set(original, forKey: AppModel.fetchesAheadKey) }
            else { defaults.removeObject(forKey: AppModel.fetchesAheadKey) }
        }
        defaults.set(true, forKey: AppModel.fetchesAheadKey)
        let start = Date().addingTimeInterval(3600)
        let plan = FixturePlans.plan(id: 1, title: "Next lecture", start: start, stop: start.addingTimeInterval(3600),
                                     courseId: 11, resources: [(702, "Reading.pdf")])
        let transport = specTransport { request in
            request.routeTemplate == "course/{id}/plans/all/v1" && request.path.contains("/11/")
                ? .json(FixtureResponses.plansPage([plan])) : nil
        }
        var attempts = 0
        let fetcher: FileOpen.Fetch = { resource, _ in
            attempts += 1
            if attempts == 1 { throw CancellationError() }
            return try FixtureFiles.stage(resource, chosenPDF: nil)
        }
        try await withTestModel(transport: transport, fileFetcher: fetcher) { model in
            await model.refreshCourses()
            model.starredIds = [11]
            await model.loadPlans(courseId: 11)
            await model.saveUpcomingReadings()
            #expect(attempts == 1)
            let file = Resource(elementId: 702, elementType: "LearningToolElement", title: "Reading.pdf", courseId: 11)
            #expect(model.savedAssets[file.id] == nil)

            await model.saveUpcomingReadings()
            #expect(attempts == 2)
            #expect(model.savedAssets[file.id]?.isAutoPrefetched == true)

            await model.removeSavedFile(file)
            await model.saveUpcomingReadings()
            #expect(attempts == 2, "a file the person deleted is not fetched again")
            #expect(model.savedAssets[file.id] == nil)
        }
    }

    /// Until the person asks for the file again.
    @Test func aSaveThePersonStoppedIsNotFetchedAhead() async throws {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: AppModel.fetchesAheadKey)
        defer {
            if let original { defaults.set(original, forKey: AppModel.fetchesAheadKey) }
            else { defaults.removeObject(forKey: AppModel.fetchesAheadKey) }
        }
        defaults.set(true, forKey: AppModel.fetchesAheadKey)
        let start = Date().addingTimeInterval(3600)
        let plan = FixturePlans.plan(id: 1, title: "Next lecture", start: start, stop: start.addingTimeInterval(3600),
                                     courseId: 11, resources: [(702, "Reading.pdf")])
        let transport = specTransport { request in
            request.routeTemplate == "course/{id}/plans/all/v1" && request.path.contains("/11/")
                ? .json(FixtureResponses.plansPage([plan])) : nil
        }
        var attempts = 0
        let fetcher: FileOpen.Fetch = { resource, _ in
            attempts += 1
            if attempts <= 2 { try await Task.sleep(for: .seconds(30)) }
            return try FixtureFiles.stage(resource, chosenPDF: nil)
        }
        try await withTestModel(transport: transport, fileFetcher: fetcher) { model in
            await model.refreshCourses()
            model.starredIds = [11]
            await model.loadPlans(courseId: 11)
            let file = Resource(elementId: 702, elementType: "LearningToolElement", title: "Reading.pdf", courseId: 11)
            model.startFileSave(file)
            await waitUntil { attempts == 1 }
            model.stopFileSave(file)
            await waitUntil { model.downloadStates[file.id] == .idle && model.fileSaves[file.id] == nil }
            try #require(model.downloadStates[file.id] == .idle)

            // The third attempt is the first that would succeed, so a wrong fetch ahead is stopped here.
            let ahead = Task { await model.saveUpcomingReadings() }
            await waitUntil(timeout: .milliseconds(300)) { attempts > 1 }
            #expect(attempts == 1, "the save the person stopped came back")
            ahead.cancel()
            await ahead.value
            try #require(attempts == 1)

            // Opening it asks for it again. Leaving before it arrives is no reason to stop fetching it ahead.
            let opened = Task { await model.download(file) }
            await waitUntil { attempts == 2 }
            opened.cancel()
            await opened.value
            await waitUntil { model.downloadStates[file.id] == .idle }
            await model.saveUpcomingReadings()
            #expect(attempts == 3)
            #expect(model.savedAssets[file.id]?.isAutoPrefetched == true)
        }
    }

    @Test func aProfileChangedOnTheSiteIsKeptForTheNextLaunch() async throws {
        let suite = "LaerTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await withTestModel { model in
            guard case .ready(var person) = model.authState else { throw TestFailure.notReady }
            model.personDefaults = defaults
            person.timeZoneId = "Example zone"
            await model.installVerifiedIdentityForTesting(person)
            #expect(model.authState == .ready(person))
            #expect(AppModel.cachedPerson(defaults) == person)
        }
    }

    /// An expired token is renewed before the one attempt, never after it.
    @Test func aWriteWithAnExpiredTokenRenewsItFirst() async throws {
        let transport = FixtureTransport()
        try await withTestModel(transport: transport) { model in
            let writesAtRenewal = OSAllocatedUnfairLock(initialState: [Int]())
            model.useOAuthForTesting(Self.tokens, recovery: SessionRecovery {
                writesAtRenewal.withLock { $0.append(transport.writes.all.count) }
            })
            let sent = try await model.write { try await $0.sendMessage(text: "Hello", threadId: 300, attachments: []) }
            #expect(sent.threadId == 300)
            #expect(writesAtRenewal.withLock { $0 } == [0])
            #expect(transport.writes.all.map(\.routeTemplate) == ["instantmessages/v2"])

            model.useOAuthForTesting(Self.freshTokens, recovery: SessionRecovery {
                writesAtRenewal.withLock { $0.append(-1) }
            })
            _ = try await model.write { try await $0.sendMessage(text: "Again", threadId: 300, attachments: []) }
            #expect(writesAtRenewal.withLock { $0 } == [0], "a token that still works is not renewed")
            #expect(transport.writes.all.count == 2)
        }
    }

    /// The welcome never writes an interface nobody picked, so a later default can still reach them.
    @Test func onboardingStoresAnInterfaceOnlyWhenChosen() async throws {
        let defaults = UserDefaults.standard
        let keys = [HomeInterface.preferenceKey, AppModel.optionalFeaturesAskedKey, AppModel.fetchesAheadKey]
        let previous = keys.map { defaults.object(forKey: $0) }
        for key in keys { defaults.removeObject(forKey: key) }
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }

        try await withTestModel { model in
            await model.dismissOptionalFeaturesPrompt(fetchAhead: false, lectureBriefs: false, tryNewUI: false)
            #expect(defaults.object(forKey: HomeInterface.preferenceKey) == nil)
            await model.dismissOptionalFeaturesPrompt(fetchAhead: false, lectureBriefs: false, tryNewUI: true)
            #expect(defaults.object(forKey: HomeInterface.preferenceKey) as? Bool == true)
        }
    }
}

struct SuspendedOperation: Sendable {
    private let started = AsyncStream<Void>.makeStream()
    private let released = AsyncStream<Void>.makeStream()

    func pause() async {
        started.continuation.yield()
        started.continuation.finish()
        for await _ in released.stream { break }
    }

    func waitUntilStarted() async {
        for await _ in started.stream { break }
    }

    func resume() {
        released.continuation.yield()
        released.continuation.finish()
    }
}
