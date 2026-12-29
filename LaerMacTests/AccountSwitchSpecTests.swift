import Foundation
import LaerCore
import LaerFixtures
import os
import Testing
@testable import Laer

/// One account's data never shows in, or is saved with, the account that follows it on this Mac. The specs look at
/// everything the model holds and at every file it wrote, so a new property or file is covered without being named here.
@Suite(.serialized)
@MainActor
struct AccountSwitchSpecTests {
    enum Leaving: CaseIterable { case straightToTheNext, signOut }

    private typealias Invented = TwoAccountsTransport.Account

    @Test(arguments: Leaving.allCases)
    func nothingOfOneAccountIsLeftForTheNext(leaving: Leaving) async throws {
        try await withFirstAccount { model, site in
            try await fill(model)
            try await expectFilled(model)
            try await leave(model, how: leaving, site: site)

            #expect(leftBehind(in: model) == [])
            try await useSecondAccount(model)
            #expect(leftBehind(in: model) == [])
            #expect(await model.search.find("Quagga", scope: .everywhere, kinds: [], fileExtension: nil).isEmpty)
            #expect(filesNaming(.first, outside: .first, in: model) == [])
            #expect(filesNaming(.second, outside: .second, in: model) == [])
            let school = try #require(model.account?.school)
            #expect(school.links.isEmpty && school.examPlanAddress == nil && school.examPlan.fileURL == nil)
        }
    }

    /// Every read is under way when the account leaves, and is answered once the next account is there.
    @Test(arguments: Leaving.allCases)
    func readsThatEndAfterTheSwitchLandNowhere(leaving: Leaving) async throws {
        try await withFirstAccount { model, site in
            try await fill(model)
            let course = Invented.first.course, other = Invented.first.file(704)
            site.holdReads(of: .first)
            let week = ScheduleWeeks.Request(weekContaining: Date(), model: model)
            var lateHits: [SearchHit] = []
            let reads: [Task<Void, Never>] = [
                Task { await model.courses.refresh() },
                Task { await model.tasks.refresh() },
                Task { await model.courses.refreshStarred() },
                Task { await model.refreshUnreadThreadCount() },
                Task { await model.content.refreshUpdates(courseId: course.courseId) },
                Task { await model.content.loadPlans(courseId: course.courseId, force: true) },
                Task { await model.content.loadTopics(courseId: course.courseId, force: true) },
                Task { await model.content.refreshFolder(courseId: course.courseId, folderId: nil) },
                Task { await model.scheduleWeeks.load(week, on: .redesignedCalendar, using: model) },
                Task { _ = await model.search.findOnline("later", courses: [course], fileExtension: nil) { lateHits += $0 } },
                Task { await model.files.download(other) },
            ]
            await waitUntil { site.heldRoutes.count == reads.count }
            try #require(site.heldRoutes.count == reads.count, "only these were under way: \(site.heldRoutes)")

            try await leave(model, how: leaving, site: site)
            site.release()
            for read in reads { await read.value }
            #expect(lateHits.isEmpty)
            #expect(leftBehind(in: model) == [])
            try await useSecondAccount(model)
            #expect(leftBehind(in: model) == [])
            #expect(site.askedForFirstAfterTheSwitch == [])
            #expect(filesNaming(.first, outside: .first, in: model) == [])
            #expect(filesNaming(.second, outside: .second, in: model) == [])
        }
    }

    /// A screen or a task can still hold the account it began with. What it asks of it now must not go out with the next
    /// person's sign-in, nor bring that person's courses into the first one's folder.
    @Test(arguments: Leaving.allCases)
    func anAccountLeftBehindReadsNothingMore(leaving: Leaving) async throws {
        try await withFirstAccount { model, site in
            try await fill(model)
            let left = try #require(model.account), course = Invented.first.course
            try await leave(model, how: leaving, site: site)
            try await useSecondAccount(model)
            await waitUntil { !model.search.isIndexing }
            let sent = site.requestCount

            await left.courses.refresh()
            await left.courses.refreshStarred()
            await left.tasks.refresh()
            await left.content.refreshUpdates(courseId: course.courseId)
            await left.content.loadPlans(courseId: course.courseId, force: true)
            await left.content.loadTopics(courseId: course.courseId, force: true)
            await left.content.refreshFolder(courseId: course.courseId, folderId: nil)
            #expect(site.requestCount == sent)
            #expect(filesNaming(.second, outside: .second, in: model) == [])
            #expect(leftBehind(in: model) == [])
        }
    }

    /// A request sent now would carry the next account's sign-in, with what the person before typed.
    @Test(arguments: Leaving.allCases)
    func anOnlineSearchLeftBehindAsksNothingMore(leaving: Leaving) async throws {
        try await withFirstAccount { model, site in
            await model.courses.refresh()
            // Three courses are asked at a time, so the last two still wait for their turn when the account leaves.
            let courses = (1...5).map { Course(courseId: Invented.first.id($0), title: "\(Invented.first.word) course") }
            var hits: [SearchHit] = []
            site.holdReads(of: .first)
            let begun = Task { _ = await model.search.findOnline("begun", courses: courses, fileExtension: nil) { hits += $0 } }
            // Another one is still in the short wait after typing.
            let pause = AsyncStream.makeStream(of: Void.self)
            var isPaused = false
            let session = SearchSession(pauses: .init(waitOnline: { _ in
                isPaused = true
                for await _ in pause.stream {}
            }))
            session.text = "typed"
            let typed = Task { await session.runOnline(model, enabled: true) }
            await waitUntil { site.heldRoutes.count == 3 && isPaused }
            try #require(site.heldRoutes.count == 3 && isPaused)

            try await leave(model, how: leaving, site: site)
            site.release()
            pause.continuation.finish()
            _ = await (begun.value, typed.value)
            #expect(site.askedForFirstAfterTheSwitch == [])
            #expect(hits.isEmpty && session.onlineHits.isEmpty)
        }
    }

    /// Two accounts can have the same course. A read the first one left behind must not tell the next one's screens
    /// that their plans are there.
    @Test func aPlansReadLeftBehindDoesNotEndTheNextAccountsWait() async throws {
        let site = TwoAccountsTransport()
        try await withTestModel(transport: site) { model in
            let shared = 11
            await model.startIsolatedSession(person: Person(personId: 1, timeZoneId: "Tokyo Standard Time"))
            await model.waitForSearchReadyForTesting()
            await model.content.loadPlans(courseId: shared)
            try #require(model.content.plansState[shared]?.lastSuccess != nil)

            let listing = "course/{id}/plans/all/v1"
            site.holdReads(of: .first, only: listing)
            let left = Task { await model.content.loadPlans(courseId: shared, force: true) }
            await waitUntil { site.heldRoutes.count == 1 }
            // Leaves without waiting for its reads, as when the saved sign-in cannot be read at launch.
            model.putAccountAwayForTesting()
            site.answer(as: .second)
            site.holdReads(of: .second, only: listing)
            // Another time zone, so the same course is read again instead of joining the read left behind.
            await model.startIsolatedSession(person: Person(personId: 2, timeZoneId: "W. Europe Standard Time"))
            let reads = Task { await model.content.loadPlans(courseId: shared) }
            await waitUntil { site.heldRoutes.count == 2 }
            var foundPlans: Bool?
            let waits = Task {
                await model.content.loadPlans(courseId: shared)
                foundPlans = model.content.plansState[shared]?.lastSuccess != nil
            }
            await waitUntil { model.content.plansReads.waiters[shared]?.count == 1 }
            try #require(site.heldRoutes.count == 2 && model.content.plansReads.waiters[shared]?.count == 1)

            site.release(.first)
            await left.value
            for _ in 0..<20 { await Task.yield() }
            site.release()
            _ = await (reads.value, waits.value)
            #expect(model.content.plansState[shared]?.lastSuccess != nil)
            #expect(foundPlans == true)
        }
    }

    /// The same person can sign in again, and the new store then has the same folder.
    @Test(arguments: Leaving.allCases)
    func aFileThatArrivesAfterTheAccountLeftIsNotSaved(leaving: Leaving) async throws {
        try await withFirstAccount { model, site in
            let left = try #require(model.account)
            let file = Invented.first.file(702)
            await model.files.download(file)
            try #require(model.files.saved[file.id] != nil)
            try await leave(model, how: leaving, site: site)

            let staged = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: staged) }
            try Data("%PDF late".utf8).write(to: staged)
            await #expect(throws: CancellationError.self) {
                try await left.files.store.commit(stagedFile: staged, resourceKey: "late", suggestedName: "Late.pdf",
                                                contentType: "application/pdf", at: Date())
            }
            let again = DownloadStore(rootDirectory: model.localDataRoot, accountKey: left.key)
            #expect(await again.allAssets().map(\.id) == [file.id])
        }
    }

    /// Text typed a moment ago is not on disk yet when the account leaves. It waits there for its own account, and what
    /// the next one types stays with the next one.
    @Test(arguments: Leaving.allCases)
    func unsentTextComesBackWithItsAccount(leaving: Leaving) async throws {
        try await withFirstAccount { model, site in
            let first = Invented.first, second = Invented.second
            model.drafts.setRedesignedReplyDraft("first reply", threadId: first.id(300))
            model.drafts.setRedesignedReplyDraft("first other reply", threadId: first.id(301))
            model.drafts.newMessage.add(Recipient(recipientId: 3, label: "Ida Berg"))
            model.drafts.newMessage.text = "first message"
            model.drafts.assignmentDraft(for: first.id(70)).text = "first answer"

            try await leave(model, how: leaving, site: site)
            #expect(model.drafts.redesignedReplyDrafts.isEmpty && !model.drafts.newMessage.hasContent)
            #expect(model.drafts.replyCompose(for: first.id(300)).replyText.isEmpty)
            #expect(!model.drafts.assignmentDraft(for: first.id(70)).hasInput)
            model.drafts.setRedesignedReplyDraft("second reply", threadId: second.id(300))
            model.drafts.newMessage.text = "second message"

            if leaving == .signOut { await model.signOut() }
            await model.startIsolatedSession(person: first.person)
            #expect(model.drafts.redesignedReplyDrafts
                == [first.id(300): "first reply", first.id(301): "first other reply"])
            #expect(model.drafts.replyCompose(for: first.id(300)).replyText == "first reply")
            #expect(model.drafts.newMessage.text == "first message")
            #expect(model.drafts.newMessage.recipients.map(\.label) == ["Ida Berg"])
            #expect(model.drafts.assignmentDraft(for: first.id(70)).text == "first answer")

            await model.startIsolatedSession(person: second.person)
            #expect(model.drafts.redesignedReplyDrafts == [second.id(300): "second reply"])
            #expect(model.drafts.newMessage.text == "second message")
        }
    }

    /// The conversation's view goes after the account has, and saves once more as it does.
    @Test func removingLocalDataLeavesNoUnsentText() async throws {
        try await withFirstAccount { model, _ in
            model.drafts.setRedesignedReplyDraft("first reply", threadId: 300)
            model.drafts.newMessage.text = "first message"
            model.drafts.flush()
            let left = try #require(model.account)
            try #require(FileManager.default.fileExists(atPath: left.folder.appending(path: "new-message.json").path))

            await model.signOut(removeLocalData: true)
            left.drafts.newMessage.text = "typed too late"
            left.drafts.assignmentDraft(for: 70).text = "typed too late"
            left.drafts.setRedesignedReplyDraft("typed too late", threadId: 300)
            left.drafts.flush()
            #expect(!FileManager.default.fileExists(atPath: left.folder.path))
        }
    }

    // MARK: - Steps

    private func withFirstAccount(_ body: (AppModel, TwoAccountsTransport) async throws -> Void) async throws {
        let site = TwoAccountsTransport()
        try await withTestModel(transport: site, fileFetcher: { resource, _ in
            await site.holdFile(of: resource)
            let staged = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try OfficeFileFixture.docx(["\(resource.title) says something"]).write(to: staged)
            return .init(file: staged, suggestedName: resource.title,
                         contentType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
        }) { model in
            await model.startIsolatedSession(person: Invented.first.person)
            await model.waitForSearchReadyForTesting()
            try await body(model, site)
        }
    }

    /// Every kind of data an account can have.
    private func fill(_ model: AppModel) async throws {
        let account = Invented.first, course = account.course, id = course.courseId
        await model.courses.refresh()
        await model.courses.refreshStarred()
        await model.tasks.refresh()
        await model.refreshUnreadThreadCount()
        await model.content.refreshUpdates(courseId: id)
        await model.content.loadPlans(courseId: id)
        await model.content.loadTopics(courseId: id)
        await model.content.refreshFolder(courseId: id, folderId: nil)
        await model.scheduleWeeks.load(.init(weekContaining: Date(), model: model), on: .home, using: model)
        _ = await model.search.findOnline("syllabus", courses: [course], fileExtension: nil) { _ in }

        // Opening saves the file, and puts it in the tabs, the recent files and the study log.
        await model.open(account.file(702))
        model.reader.openNewTab()
        model.study.readPage(account.file(702).id, page: 3, of: 9)
        model.study.setExamDay(Date(), courseId: id, calendar: .current)
        model.study.coursePick = (id, Date())
        await model.briefs.record(GeneratedBrief(
            planId: account.id(601), courseId: id, lectureTitle: account.word, sourceKey: account.word, readingTitles: [],
            language: nil, generatedAt: Date(), summary: account.word, keyQuestions: [], concepts: []))

        model.navigation.show(.course(id))
        model.drafts.setRedesignedReplyDraft("\(account.word) reply", threadId: account.id(300))
        model.drafts.newMessage.text = "\(account.word) message"
        model.drafts.assignmentDraft(for: account.id(70)).text = "\(account.word) answer"

        let school = try #require(model.account?.school)
        school.links = [StudyLink(title: account.word, address: "https://example.itslearning.com/links")]
        school.examPlanAddress = "https://example.itslearning.com/exams.pdf"
        // Saved just now, so nothing is fetched.
        try Data("%PDF \(account.word)".utf8).write(to: school.examPlanFile)
        await school.loadExamPlan(using: model)
        school.examPlan.matches = [ExamPlanMatch(courseId: id, courseTitle: course.title, pages: [0])]

        await model.search.refreshIfStale()
        await model.waitForDocumentSearchForTesting()
    }

    /// A kind of data that was never there proves nothing by being gone.
    private func expectFilled(_ model: AppModel) async throws {
        let held = Set(leftBehind(in: model).flatMap { $0.split(separator: ".").map(String.init) })
        let kinds = [
            "authState", "courses", "starred", "tasks", "updates", "plans", "topics", "resources", "unreadThreadCount",
            "files", "saved", "states", "scheduleWeeks", "onlineAnswers", "briefs", "reader", "recent", "log",
            "coursePick", "firstSeen", "openedMaterial", "links", "examPlan", "colorSlots",
            "redesignedReplyDrafts", "newMessage", "assignmentDrafts",
        ]
        #expect(kinds.filter { !held.contains($0) } == [], "never filled")
        #expect(model.account?.school.examPlan.fileURL != nil)
        let hits = await model.search.find("Quagga", scope: .everywhere, kinds: [], fileExtension: nil)
        #expect(Set(hits.map(\.kind)).isSuperset(of: [.course, .plan, .material, .task, .event, .message, .announcement]))
        #expect(hits.contains { $0.document != nil })
        flush(model)
        let files = try #require(model.accountFile("study.json")).deletingLastPathComponent()
        for name in ["study.json", "open-tabs.json", "recent-files.json", "message-drafts.json", "new-message.json", "assignment-drafts.json", "course-colors.json", "school-links.json"] {
            #expect(names(.first, files.appending(path: name)), "\(name) was never written")
        }
    }

    private func leave(_ model: AppModel, how: Leaving, site: TwoAccountsTransport) async throws {
        if how == .signOut {
            await model.signOut()
            // Signing in brings the means to read back; without them every read below would fail as signed out.
            model.useOAuthForTesting(
                OAuthTokens(accessToken: "example-access", refreshToken: "example-refresh", expiresAt: .distantFuture),
                recovery: SessionRecovery { throw APIError.signedOut })
        }
        site.answer(as: .second)
        await model.startIsolatedSession(person: Invented.second.person)
        await model.waitForSearchReadyForTesting()
    }

    private func useSecondAccount(_ model: AppModel) async throws {
        let account = Invented.second, id = account.course.courseId
        await model.courses.refresh()
        await model.courses.refreshStarred()
        await model.tasks.refresh()
        await model.content.loadPlans(courseId: id)
        await model.account?.school.loadExamPlan(using: model)
        await model.search.changeCoverage()
        #expect(model.courses.all.map(\.courseId) == [id])
        #expect(model.tasks.all.map(\.taskId) == [account.id(801)])
        #expect(model.content.plans[id]?.map(\.planId) == [account.id(601)])
        #expect(await !model.search.find(account.word, scope: .everywhere, kinds: [.plan], fileExtension: nil).isEmpty)
        flush(model)
    }

    private func flush(_ model: AppModel) {
        model.study.flush()
        model.account?.tabs.flush()
        model.drafts.flush()
    }

    // MARK: - Looking

    /// Where the model still holds something of the first account, as paths of property names.
    private func leftBehind(in model: AppModel) -> [String] {
        var found: Set<String> = []
        var seen: Set<ObjectIdentifier> = []
        func look(_ value: Any, at path: String) {
            switch value {
            case let text as String: if Invented.first.isNamed(in: text) { found.insert(path) }
            case let url as URL: if Invented.first.isNamed(in: url.absoluteString) { found.insert(path) }
            case let number as Int: if Invented.first.ids.contains(number) { found.insert(path) }
            default:
                let mirror = Mirror(reflecting: value)
                if mirror.displayStyle == .class {
                    let object = value as AnyObject
                    // AppKit's own objects show nothing to look at, and an actor's state is not this thread's to read.
                    guard !(value is NSObject), !(value is any Actor), seen.insert(ObjectIdentifier(object)).inserted else { return }
                }
                var level: Mirror? = mirror
                while let current = level {
                    for child in current.children {
                        // `_name` and `$__lazy_storage_$_name` are both `name`.
                        let name = child.label.flatMap { label -> String? in
                            guard !label.hasPrefix("."), Int(label) == nil else { return nil }
                            return String(label.replacingOccurrences(of: "$__lazy_storage_$", with: "").drop { $0 == "_" })
                        }
                        look(child.value, at: name.map { path.isEmpty ? $0 : "\(path).\($0)" } ?? path)
                    }
                    level = current.superclassMirror
                }
            }
        }
        look(model, at: "")
        return found.sorted()
    }

    /// The files that name `account`, apart from those in `owner`'s own folder.
    private func filesNaming(_ account: Invented, outside owner: Invented, in model: AppModel) -> [String] {
        let root = model.localDataRoot.resolvingSymlinksInPath()
        let own = AccountDirectory.url(root: root, accountKey: "1-\(owner.person.personId)").path + "/"
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return files.filter { !$0.resolvingSymlinksInPath().path.hasPrefix(own) && names(account, $0) }.map(\.lastPathComponent).sorted()
    }

    private func names(_ account: Invented, _ file: URL) -> Bool {
        (try? Data(contentsOf: file)).map { account.isNamed(in: String(decoding: $0, as: UTF8.self)) } ?? false
    }
}

/// Two invented accounts whose every record names its owner, by a word and by its ids. A read is answered for the
/// account it was asked for, also when it is held until another one has signed in.
final class TwoAccountsTransport: ReadTransport, Sendable {
    enum Account: Sendable {
        case first, second

        var word: String { self == .first ? "Quagga" : "Okapi" }
        var base: Int { self == .first ? 7_700_000 : 8_800_000 }
        var ids: Range<Int> { base..<base + 1000 }
        func id(_ number: Int) -> Int { base + number }

        var person: Person { Person(personId: id(100), fullName: "\(word) Person", timeZoneId: "W. Europe Standard Time") }
        var course: Course { Course(courseId: id(1), title: "\(word) course") }
        func file(_ number: Int) -> Resource {
            Resource(elementId: id(number), elementType: "LearningToolElement", title: "\(word) \(number).docx", courseId: id(1))
        }

        func isNamed(in text: String) -> Bool {
            text.contains(word) || text.range(of: "(?<![0-9A-Za-z.])\(base / 1000)[0-9]{3}(?![0-9A-Za-z])", options: .regularExpression) != nil
        }

        fileprivate func body(for request: ReadRequest) -> String {
            func page(_ item: String) -> String { FixtureResponses.page(item, count: item.isEmpty ? 0 : 1) }
            let now = Date().ISO8601Format()
            func file(_ number: Int) -> String {
                #"{"ElementId": \#(id(number)), "ElementType": "LearningToolElement", "Title": "\#(word) \#(number).docx"}"#
            }
            switch request.routeTemplate {
            case "courses/v4": return page(#"{"CourseId": \#(id(1)), "Title": "\#(word) course"}"#)
            case "courses/cards/starred/v1": return page(#"{"CourseId": \#(id(1)), "IsFavouriteCourse": true}"#)
            case "tasks/v1":
                return page(#"{"TaskId": \#(id(801)), "Title": "\#(word) task", "LocationId": \#(id(1)), "LocationTitle": "\#(word) course"}"#)
            case "courses/{id}/stream/v1":
                return page(#"{"NotificationId": \#(id(501)), "ElementId": 0, "Text": "\#(word) update", "PublishedDate": "\#(now)"}"#)
            case "course/{id}/plans/all/v1":
                return FixtureResponses.plansPage([#"""
                {"id": \#(id(601)), "title": "\#(word) plan", "courseId": 0, "orderNumber": 1,
                 "elements": [{"id": \#(id(702)), "title": "\#(word) 702.docx", "isResource": true}]}
                """#])
            case "course/{id}/plans/{planId}/v2": return #"{"id": \#(id(601)), "fields": null}"#
            case "courses/{id}/topics/v1": return page(#"{"TopicId": \#(id(901)), "TopicName": "\#(word) topic"}"#)
            case "courses/{id}/resources/v1", "courses/{id}/folders/{id}/resources/v1": return #"{"Resources": \#(page(file(702)))}"#
            case "courses/{id}/resources/search/v1": return #"{"Resources": \#(page(file(799)))}"#
            case "courses/{id}/bulletins/v1":
                return page(#"{"LightBulletinId": \#(id(401)), "Text": "\#(word) announcement", "PublishedDate": "\#(now)"}"#)
            case "calendar/events/v1", "courses/{id}/calendarevents/v1":
                return page(#"{"EventId": \#(id(51)), "EventTitle": "\#(word) event", "FromDate": "\#(now)", "ToDate": "\#(now)"}"#)
            case "instantmessages/messagethreads/unread/count/v1": return "\(id(5))"
            case "instantmessages/messagethreads/v4":
                return #"""
                {"Threads": {"EntityArray": [{"InstantMessageThreadId": \#(id(300)), "Name": "\#(word) thread", "SortIndex": 1}]}, "HasMore": false}
                """#
            default: return page("")
            }
        }
    }

    private struct State {
        var account = Account.first
        var holding: Set<Bool> = []
        var onlyRoute: String?
        var requestCount = 0
        var askedForFirstAfterTheSwitch: [String] = []
        var held: [(route: String, isFirst: Bool, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var heldRoutes: [String] { state.withLock { $0.held.map(\.route) } }

    var requestCount: Int { state.withLock { $0.requestCount } }

    /// The routes asked for something of the first account while the second one was signed in.
    var askedForFirstAfterTheSwitch: [String] { state.withLock { $0.askedForFirstAfterTheSwitch } }

    func answer(as account: Account) { state.withLock { $0.account = account } }

    /// Holds the account's reads until `release`: all of them, or those of one route.
    func holdReads(of account: Account, only route: String? = nil) {
        state.withLock {
            $0.holding.insert(account == .first)
            $0.onlyRoute = route
        }
    }

    func holdFile(of resource: Resource) async {
        await hold("file", isFirst: Account.first.ids.contains(resource.elementId))
    }

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        let asked = ([request.path] + request.query.compactMap(\.value)).joined(separator: " ")
        let account = state.withLock { state in
            state.requestCount += 1
            if state.account == .second, Account.first.isNamed(in: asked) {
                state.askedForFirstAfterTheSwitch.append(request.routeTemplate)
            }
            return state.account
        }
        await hold(request.routeTemplate, isFirst: account == .first)
        return .json(account.body(for: request))
    }

    /// Answers the reads held for `account`, or for both, and holds no more of them.
    func release(_ account: Account? = nil) {
        let released = state.withLockUnchecked { state in
            let wanted: (Bool) -> Bool = { isFirst in account.map { ($0 == .first) == isFirst } ?? true }
            state.holding = state.holding.filter { !wanted($0) }
            defer { state.held.removeAll { wanted($0.isFirst) } }
            return state.held.filter { wanted($0.isFirst) }.map(\.continuation)
        }
        released.forEach { $0.resume() }
    }

    private func hold(_ route: String, isFirst: Bool) async {
        await withCheckedContinuation { continuation in
            let goesOn = state.withLockUnchecked { state in
                guard state.holding.contains(isFirst), state.onlyRoute.map({ $0 == route }) ?? true else { return true }
                state.held.append((route, isFirst, continuation))
                return false
            }
            if goesOn { continuation.resume() }
        }
    }
}
