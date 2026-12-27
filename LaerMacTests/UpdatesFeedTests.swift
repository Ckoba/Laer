import AppKit
import Foundation
import LaerCore
import LaerFixtures
import Testing
import os
@testable import Laer

@MainActor
struct UpdatesFeedTests {
    @Test(arguments: [RichTextTone.page, .updates])
    func boldBodyTextIsSemibold(tone: RichTextTone) throws {
        let text = RichTextLayout.attributed([.paragraph([RichRun(text: "Bold", bold: true)])], tone: tone)
        let font = try #require(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        let weight = try #require(traits?[.weight] as? CGFloat)
        #expect(abs(weight - NSFont.Weight.semibold.rawValue) < 0.05)
    }

    /// Text of a list item after its nested list lines up with the item but gets no second marker.
    @Test
    func aContinuedListItemHasNoSecondMarker() {
        let text = RichTextLayout.attributed(RichText.blocks(fromHTML: "<ol><li>a<ul><li>b</li></ul>c</li><li>d</li></ol>"), tone: .page)
        #expect(text.string == "1.\ta\n\u{25E6}\tb\n\tc\n2.\td")
        #expect(String(ParsedRichText(html: "<ul><li>a<ol><li>b</li></ol>c</li></ul>").inlinePreview().characters) == "\u{2022} a\n1. b\nc")
    }

    @Test
    func updatesLinksAreTabStopsWithAFocusFillAndOpenFromTheKeyboard() throws {
        final class Recorder: NSObject, NSTextViewDelegate {
            var opened: [String] = []
            func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
                opened.append(link as? String ?? "")
                return true
            }
        }
        let blocks: [RichBlock] = [.paragraph([
            RichRun(text: "Read "), RichRun(text: "first", link: "https://example.itslearning.com/one"),
            RichRun(text: " then "), RichRun(text: "second", link: "https://example.itslearning.com/two"),
        ])]
        let view = RichNSTextView(usingTextLayoutManager: false)
        let recorder = Recorder()
        view.delegate = recorder
        view.focusesLinks = true
        view.textStorage?.setAttributedString(RichTextLayout.attributed(blocks, tone: .updates))
        let layout = try #require(view.layoutManager)
        func fill(at index: Int) -> Bool {
            layout.temporaryAttribute(.backgroundColor, atCharacterIndex: index, effectiveRange: nil) != nil
        }
        let text = view.string as NSString
        let first = text.range(of: "first"), second = text.range(of: "second")

        view.insertTab(nil)
        #expect(view.focusedLinkRange == first)
        #expect(fill(at: first.location) && !fill(at: second.location))
        view.insertTab(nil)
        #expect(view.focusedLinkRange == second)
        #expect(fill(at: second.location) && !fill(at: first.location))
        view.insertBacktab(nil)
        #expect(view.focusedLinkRange == first)

        let space = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        view.keyDown(with: space)
        #expect(recorder.opened == ["https://example.itslearning.com/one"])

        view.setFocusedLink(nil)
        #expect(!fill(at: first.location))
        view.focusesLinks = false
        view.insertTab(nil)
        #expect(view.focusedLinkRange == nil)
    }

    @Test
    func combinesCoursesNewestFirstAndFiltersByCourse() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1" else { return nil }
            if request.path.contains("/11/") {
                return .json(FixtureResponses.page(#"""
                {"LightBulletinId": 4, "Text": "<p>Earlier announcement</p>", "Pinned": true, "PublishedDate": "2026-03-01T10:00:00Z"},
                {"LightBulletinId": 6, "Text": "<p>Later announcement</p>", "PublishedDate": "2026-03-03T10:00:00Z"}
                """#, count: 2))
            }
            if request.path.contains("/12/") {
                return .json(FixtureResponses.page(#"""
                {"LightBulletinId": 4, "Text": "<p>Another course</p>", "PublishedDate": "2026-03-02T10:00:00Z"}
                """#, count: 1))
            }
            return .json(FixtureResponses.page("", count: 0))
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            let feed = UpdatesFeedLoader()
            await feed.load(using: model)
            let all = feed.content(in: model, courseID: nil)
            #expect(all.status == .current)
            #expect(all.posts.map(\.bulletin.id) == [6, 4, 4])
            #expect(all.posts.map(\.course.id) == [11, 12, 11])
            #expect(Set(all.posts.map(\.id)).count == 3)
            #expect(feed.content(in: model, courseID: 11).posts.map(\.bulletin.id) == [6, 4])
            let empty = feed.content(in: model, courseID: 13)
            #expect(empty.posts.isEmpty)
            #expect(empty.status == .current)
        }
    }

    @Test
    func postsWithTheSameOrNoTimeKeepOneOrderWhateverTheCourseOrder() async throws {
        let reversed = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "courses/v4":
                let one = #"{"CourseId": 11, "Title": "Course one"}"#
                let two = #"{"CourseId": 12, "Title": "Course two"}"#
                return .json(FixtureResponses.page(reversed.withLock { $0 } ? "\(two),\(one)" : "\(one),\(two)", count: 2))
            case "courses/{id}/bulletins/v1":
                if request.path.contains("/11/") {
                    return .json(FixtureResponses.page(#"""
                    {"LightBulletinId": 5, "Text": "<p>Same time</p>", "PublishedDate": "2026-03-01T10:00:00Z"},
                    {"LightBulletinId": 3, "Text": "<p>Same time</p>", "PublishedDate": "2026-03-01T10:00:00Z"},
                    {"LightBulletinId": 8, "Text": "<p>No time</p>"}
                    """#, count: 3))
                }
                return .json(FixtureResponses.page(#"""
                {"LightBulletinId": 4, "Text": "<p>Same time</p>", "PublishedDate": "2026-03-01T10:00:00Z"},
                {"LightBulletinId": 8, "Text": "<p>No time</p>"}
                """#, count: 2))
            default: return nil
            }
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            let feed = UpdatesFeedLoader()
            await feed.load(using: model)
            let first = feed.content(in: model, courseID: nil).posts.map(\.id)

            reversed.withLock { $0 = true }
            await model.refreshCourses()
            #expect(model.activeCourses.map(\.id) == [12, 11])
            let second = feed.content(in: model, courseID: nil).posts.map(\.id)
            #expect(second == first)
            // Newer ids first among equal times, then the lower course id; no time sorts last.
            #expect(first.map(\.bulletinID) == [5, 4, 3, 8, 8])
            #expect(first.map(\.courseID) == [11, 12, 11, 11, 12])
        }
    }

    @Test
    func namesFailedCoursesAndRetryReadsOnlyThoseWithoutDroppingSavedPosts() async throws {
        let failing = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1" else { return nil }
            if failing.withLock({ $0 }), !request.path.contains("/13/") { return .json("{}", status: 503) }
            if request.path.contains("/11/") {
                return .json(FixtureResponses.page(#"{"LightBulletinId": 7, "Text": "<p>Saved announcement</p>"}"#, count: 1))
            }
            return .json(FixtureResponses.page("", count: 0))
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            let feed = UpdatesFeedLoader()
            await feed.load(using: model)
            #expect(feed.content(in: model, courseID: nil).failedCourses.isEmpty)

            failing.withLock { $0 = true }
            await feed.load(using: model, refreshing: true)
            let failed = feed.content(in: model, courseID: nil)
            #expect(failed.status == .failed)
            #expect(failed.failedCourses.map(\.id) == [11, 12])
            #expect(failed.posts.map(\.bulletin.id) == [7])
            #expect(feed.content(in: model, courseID: 13).failedCourses.isEmpty)
            #expect(feed.content(in: model, courseID: 12).failedCourses.map(\.id) == [12])

            // Nothing retries by itself; one explicit retry reads only the failed courses, once.
            let before = transport.requests.filter { $0.routeTemplate == "courses/{id}/bulletins/v1" }.count
            failing.withLock { $0 = false }
            await feed.retry(using: model)
            let reads = transport.requests.filter { $0.routeTemplate == "courses/{id}/bulletins/v1" }.dropFirst(before)
            #expect(reads.count == 2)
            #expect(reads.allSatisfy { !$0.path.contains("/13/") })
            let recovered = feed.content(in: model, courseID: nil)
            #expect(recovered.status == .current)
            #expect(recovered.failedCourses.isEmpty)
            #expect(recovered.posts.map(\.bulletin.id) == [7])
        }
    }

    /// A course that joins while the page is open loads the feed again. That read nothing of the failed course, so its
    /// failure and Retry stay, until a newer copy of it arrives.
    @Test
    func aCourseThatJoinsLeavesAnotherCoursesFailureInPlace() async throws {
        let failing = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1" else { return nil }
            if failing.withLock({ $0 }), request.path.contains("/11/") { return .json("{}", status: 503) }
            return .json(FixtureResponses.page(#"{"LightBulletinId": 7, "Text": "<p>Example announcement</p>"}"#, count: 1))
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            model.starredIds = [11, 12]
            let feed = UpdatesFeedLoader()
            await feed.load(using: model)
            failing.withLock { $0 = true }
            await feed.load(using: model, refreshing: true)
            try #require(feed.content(in: model, courseID: nil).failedCourses.map(\.id) == [11])

            model.starredIds = [11, 12, 13]
            await feed.load(using: model)
            let joined = feed.content(in: model, courseID: nil)
            #expect(joined.status == .failed)
            #expect(joined.failedCourses.map(\.id) == [11])
            #expect(Set(joined.posts.map(\.course.id)) == [11, 12, 13])

            // The course's own page reads it.
            failing.withLock { $0 = false }
            await CollectionLoader<Bulletin>(.bulletins(courseId: 11)).refresh(using: model)
            await feed.load(using: model)
            #expect(feed.content(in: model, courseID: nil).status == .current)
        }
    }

    @Test
    func failedRetryKeepsSavedPostsAndStillNamesTheCourse() async throws {
        let failing = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1" else { return nil }
            if failing.withLock({ $0 }) { return .json("{}", status: 503) }
            if request.path.contains("/11/") {
                return .json(FixtureResponses.page(#"{"LightBulletinId": 7, "Text": "<p>Saved announcement</p>"}"#, count: 1))
            }
            return .json(FixtureResponses.page("", count: 0))
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            let feed = UpdatesFeedLoader()
            await feed.load(using: model)
            failing.withLock { $0 = true }
            await feed.load(using: model, refreshing: true)
            await feed.retry(using: model)
            let content = feed.content(in: model, courseID: nil)
            #expect(content.status == .failed)
            #expect(content.failedCourses.map(\.id) == [11, 12, 13])
            #expect(content.posts.map(\.bulletin.id) == [7])
        }
    }

    @Test
    func attachmentsAreNotReadAgainWhenAPostReappearsAfterAFailure() async throws {
        let failing = OSAllocatedUnfairLock(initialState: true)
        let route = "courses/bulletins/{id}/elements/v1"
        let transport = specTransport { request in
            guard request.routeTemplate == route else { return nil }
            if failing.withLock({ $0 }) { return .json("{}", status: 503) }
            return .json(FixtureResponses.page(#"{"ElementId": 721, "ElementType": "LearningToolElement", "Title": "Notes.pdf"}"#, count: 1))
        }
        try await withTestModel(transport: transport) { model in
            let feed = UpdatesFeedLoader()
            func reads() -> Int { transport.requests.filter { $0.routeTemplate == route }.count }
            // A post scrolling in and out of the lazy list asks again each time it appears.
            await feed.loadAttachments(for: 7, using: model)
            let afterFirst = reads()
            #expect(afterFirst > 0)
            for _ in 0..<2 { await feed.loadAttachments(for: 7, using: model) }
            #expect(reads() == afterFirst)
            guard case .failed = feed.attachments(for: 7).state.phase else {
                Issue.record("expected the failure to stay visible")
                return
            }

            failing.withLock { $0 = false }
            await feed.loadAttachments(for: 7, using: model)
            #expect(reads() == afterFirst)
            await feed.retryAttachments(for: 7, using: model)
            let afterRetry = reads()
            #expect(afterRetry == afterFirst + 1)
            #expect(feed.attachments(for: 7).records.map(\.title) == ["Notes.pdf"])

            // Saved attachments are shown, not read again, when the post comes back.
            await feed.loadAttachments(for: 7, using: model)
            #expect(reads() == afterRetry)
        }
    }

    @Test
    func onlyLoadsAndDisplaysUpdatesFromActiveCourses() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1" else { return nil }
            return .json(FixtureResponses.page(#"{"LightBulletinId": 7, "Text": "<p>Example announcement</p>"}"#, count: 1))
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            model.starredIds = [11]

            let feed = UpdatesFeedLoader()
            await feed.load(using: model)
            #expect(feed.content(in: model, courseID: nil).posts.map(\.course.id) == [11])
            #expect(feed.content(in: model, courseID: 12).posts.isEmpty)
            let reads = transport.requests.filter { $0.routeTemplate == "courses/{id}/bulletins/v1" }
            #expect(reads.count == 1)
            #expect(reads.first?.path.contains("/11/") == true)

            model.starredIds = [12]
            #expect(feed.content(in: model, courseID: nil).posts.isEmpty)
            await feed.load(using: model)
            #expect(feed.content(in: model, courseID: nil).posts.map(\.course.id) == [12])
        }
    }

    @Test
    func failedRefreshKeepsSavedAnnouncementsAndDiffersFromEmpty() async throws {
        let failing = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1" else { return nil }
            if failing.withLock({ $0 }) {
                return .json("{}", status: 503)
            }
            if request.path.contains("/11/") {
                return .json(FixtureResponses.page(#"{"LightBulletinId": 7, "Text": "<p>Saved announcement</p>"}"#, count: 1))
            }
            return .json(FixtureResponses.page("", count: 0))
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            let feed = UpdatesFeedLoader()
            await feed.load(using: model)
            #expect(feed.content(in: model, courseID: 13).status == .current)
            failing.withLock { $0 = true }

            let reopened = UpdatesFeedLoader()
            await reopened.load(using: model, refreshing: true)
            let all = reopened.content(in: model, courseID: nil)
            #expect(all.status == .failed)
            #expect(all.posts.map(\.bulletin.id) == [7])
            let failed = reopened.content(in: model, courseID: 13)
            #expect(failed.posts.isEmpty)
            #expect(failed.status == .failed)
            let saved = await model.snapshots?.saved(.bulletins(courseId: 11))
            #expect(saved?.records.map(\.id) == [7])
        }
    }

    /// The page is built once for all saved courses, not once for each, and a later visit starts with them.
    @Test
    func savedCoursesShowTogetherAndStayForTheNextVisit() async throws {
        let post = OSAllocatedUnfairLock(initialState: 7)
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1" else { return nil }
            return .json(FixtureResponses.page(#"{"LightBulletinId": \#(post.withLock { $0 }), "Text": "<p>Example announcement</p>"}"#, count: 1))
        }
        try await withTestModel(transport: transport) { model in
            await model.refreshCourses()
            await UpdatesFeedLoader().load(using: model)

            let feed = UpdatesFeedLoader()
            let shown = ShownCourses(feed, model)
            shown.watch()
            await feed.load(using: model)
            await waitUntil { shown.counts.last == 3 }
            #expect(shown.counts == [0, 3])

            // The page closes and opens again: its posts are there at once, and loading changes nothing it reads.
            // The change handler runs within the change, so none is still to come when the load returns.
            feed.pageClosed()
            let changed = OSAllocatedUnfairLock(initialState: false)
            let reopened = withObservationTracking { feed.content(in: model, courseID: nil) } onChange: {
                changed.withLock { $0 = true }
            }
            #expect(reopened.posts.count == 3)
            await feed.load(using: model)
            #expect(!changed.withLock { $0 })

            // A course's own page read a newer copy meanwhile.
            post.withLock { $0 = 8 }
            let page = CollectionLoader<Bulletin>(.bulletins(courseId: 11))
            await page.refresh(using: model)
            await feed.load(using: model)
            #expect(feed.content(in: model, courseID: 11).posts.map(\.bulletin.id) == [8])
            #expect(feed.content(in: model, courseID: 12).posts.map(\.bulletin.id) == [7])

            // The kept posts end with the session.
            await model.signOut()
            #expect(feed.content(in: model, courseID: nil).posts.isEmpty)
        }
    }

    /// Reads the feed again after each change, as the page does, and keeps how many courses each reading held.
    @MainActor private final class ShownCourses {
        private let feed: UpdatesFeedLoader, model: AppModel
        private(set) var counts: [Int] = []
        init(_ feed: UpdatesFeedLoader, _ model: AppModel) { (self.feed, self.model) = (feed, model) }

        func watch() {
            let content = withObservationTracking { feed.content(in: model, courseID: nil) } onChange: { [weak self] in
                Task { @MainActor in self?.watch() }
            }
            counts.append(Set(content.posts.map(\.course.id)).count)
        }
    }

    @Test
    func timesUseElapsedHoursAndCalendarDayInTheUsersTimeZone() throws {
        let now = try Date("2026-12-03T13:00:00Z", strategy: .iso8601)
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_GB")
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))

        func label(secondsAgo: TimeInterval) -> String {
            UpdatesFeedTime.label(for: now.addingTimeInterval(-secondsAgo), now: now, calendar: calendar)
        }
        #expect(label(secondsAgo: 59 * 60) == "59 minutes ago")
        #expect(label(secondsAgo: 3600) == "1 hour ago")
        #expect(label(secondsAgo: 36_000 - 1) == "9 hours ago")
        #expect(label(secondsAgo: 36_000) == "2 Dec")

        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Copenhagen"))
        #expect(label(secondsAgo: 36_000) == "04:00")
        #expect(label(secondsAgo: 14 * 3600) == "00:00")
        #expect(label(secondsAgo: 14 * 3600 + 1) == "2 Dec")

        calendar.locale = Locale(identifier: "da_DK")
        #expect(label(secondsAgo: 3 * 3600) == "for 3 timer siden")
    }

    @Test
    func updatesIsAHistoryDestination() async throws {
        try await withTestModel { model in
            let navigation = model.navigation
            navigation.show(.updates)
            #expect(model.selection == .updates)
            navigation.goBack()
            #expect(model.selection == .home)
            navigation.goForward()
            #expect(model.selection == .updates)
            navigation.showClassicUpdatesFromFeed()
            #expect(model.selection == .home)
            #expect(navigation.requestsHomeUpdates)
        }
    }

    @Test
    func openingAFileFromUpdatesRequestsReaderFocus() async throws {
        try await withTestModel { model in
            model.navigation.show(.updates)
            model.setReaderFocusOnOpen(true)
            let session = try #require(model.readerFocusForOpen)
            model.showOpenedFile(ViewerItem(id: "file", title: "Fixture", fileURL: nil), focusSession: session)
            let request = try #require(model.readerFocusRequest)
            #expect(model.takeReaderFocusRequest(request))
        }
    }
}
