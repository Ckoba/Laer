import Foundation
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// What the palette shows for a query: sections, paging, merged results, second lines and the
/// status of the search, without drawing the palette.
@Suite(.serialized)
@MainActor
struct SearchSessionSpecTests {
    private static let courses = [
        Course(courseId: 11, title: "Course one"),
        Course(courseId: 12, title: "Course two"),
    ]

    private func session(
        _ local: [SearchHit], online: [SearchHit] = [], text: String = "query", scope: SearchSession.Scope = .everywhere,
        kind: SearchKind? = nil, visibleCount: Int = SearchSession.pageSize, expanded: Set<String> = [],
        summary: OnlineSearchSummary? = nil
    ) -> SearchSession {
        SearchSession(restoring: SearchReturnState(
            text: text, scope: scope, kind: kind, fileType: nil, selectedID: nil, visibleCount: visibleCount,
            localHits: local, onlineHits: online, onlineSummary: summary, expandedDocuments: expanded
        ))
    }

    private func hit(_ id: String, _ kind: SearchKind, title: String? = nil, detail: String? = nil,
                     courseId: Int? = 11, date: Date? = nil) -> SearchHit {
        SearchHit(id: id, kind: kind, title: title ?? id, detail: detail, courseId: courseId, date: date)
    }

    private func page(_ resourceKey: String, _ page: Int, recognized: Bool? = nil) -> SearchHit {
        var hit = SearchHit(id: "document-\(resourceKey)-\(page)", kind: .material, title: "Reading.pdf",
                            detail: "Course one / Week 1", courseId: 11)
        hit.document = SearchDocumentPosition(resourceKey: resourceKey, version: "v1", page: page, recognizedText: recognized)
        return hit
    }

    /// The real pauses only pace typing; no spec depends on them, so none waits them out.
    private static let noPauses = SearchSession.Pauses(newQuery: .zero, sameQuery: .zero, online: .zero, recount: .zero)

    private func withCoursesLoaded(transport: (any ReadTransport)? = nil, _ body: (AppModel) async throws -> Void) async throws {
        try await withTestModel(transport: transport) { model in
            await model.courses.refresh()
            try await body(model)
        }
    }

    @Test func clearingTheFieldDropsAReturnPressedBeforeResultsArrived() {
        let search = SearchSession()
        search.text = "ab"
        search.opensWhenCurrent = true
        search.text = ""
        #expect(!search.opensWhenCurrent)
        search.text = "cd"
        #expect(!search.opensWhenCurrent)
    }

    // MARK: Sections

    @Test func allShowsTheBestMatchThenAFewRowsOfEachKindInOrder() {
        let hits = [hit("course-11", .course)]
            + (1...6).map { hit("material-\($0)", .material) }
            + [hit("event-1", .event), hit("event-2", .event)]
            + (1...5).map { hit("plan-\($0)", .plan) }
            + [hit("announcement-1", .announcement), hit("task-1", .task), hit("thread-1", .message)]
        let sections = session(hits).sections(courses: Self.courses)

        #expect(sections.map(\.id) == ["best", "material", "plan", "task", "announcement", "message", "event"])
        #expect(sections.map(\.title) == ["Best match", "Files", "Plans", "Assignments", "Updates", "Messages", "Calendar"])
        #expect(sections[0].rows.map(\.id) == ["course-11"])
        // The best match is not repeated, and a kind with its own tab shows four rows and a link to the rest.
        #expect(sections[1].rows.map(\.id) == ["material-1", "material-2", "material-3", "material-4"])
        #expect(sections[1].more == .material)
        #expect(sections[2].rows.count == 4)
        #expect(sections[2].more == .plan)
        #expect(sections[3].more == nil)
        // Calendar entries have no tab, so all of them show and there is no link.
        #expect(sections[6].rows.map(\.id) == ["event-1", "event-2"])
        #expect(sections[6].more == nil)
    }

    @Test func oneKindOrOneTabIsOneUntitledList() {
        let files = (1...6).map { hit("material-\($0)", .material) }
        let single = session(files).sections(courses: Self.courses)
        #expect(single.map(\.id) == ["all"])
        #expect(single[0].title == nil)
        #expect(single[0].rows.count == 6)

        let mixed = files + [hit("plan-1", .plan)]
        let tab = session(mixed, kind: .material).sections(courses: Self.courses)
        #expect(tab.map(\.id) == ["all"])
        #expect(tab[0].rows.count == 7)
    }

    // MARK: Paging

    @Test func aTabShowsAPageAtATimeUpToTheCap() {
        let hits = (1...130).map { hit("material-\($0)", .material) }
        let search = session(hits, kind: .material)
        #expect(search.sections(courses: Self.courses)[0].rows.count == 60)
        #expect(search.paging == .more)

        search.showMore()
        #expect(search.sections(courses: Self.courses)[0].rows.count == 120)
        #expect(search.paging == .more)
        search.showMore()
        #expect(search.sections(courses: Self.courses)[0].rows.count == 130)
        #expect(search.paging == .complete)

        let capped = session((1...501).map { hit("material-\($0)", .material) }, kind: .material, visibleCount: 480)
        capped.showMore()
        #expect(capped.visibleCount == 500)
        #expect(capped.paging == .capped)
        // Under All the tabs hold the rest, so there is no paging.
        #expect(session(hits).paging == .complete)
    }

    @Test func aDocumentsMatchingPagesCountAsOneResultAndFoldUnderItsFirstPage() {
        let hits = [page("doc-a", 0), page("doc-a", 3), hit("material-2", .material), page("doc-a", 5)]
        let search = session(hits, kind: .material, visibleCount: 2)
        var rows = search.sections(courses: Self.courses)[0].rows
        #expect(rows.map(\.id) == ["document-doc-a-0", "material-2"])
        #expect(rows[0].document == SearchSession.DocumentMatches(key: "doc-a", count: 3, isExpanded: false))
        #expect(rows[1].document == nil)
        #expect(search.paging == .complete)

        search.toggleDocument("doc-a")
        rows = search.sections(courses: Self.courses)[0].rows
        #expect(rows.map(\.id) == ["document-doc-a-0", "document-doc-a-3", "material-2", "document-doc-a-5"])
        #expect(rows[0].document?.isExpanded == true)
    }

    @Test func aSavedFileFoundByNameAndByItsTextIsOneResult() {
        let saved = Resource(elementId: 7, elementType: "LearningToolElement", title: "Reading.pdf")
        var file = hit("material-11-7", .material, title: "Reading.pdf")
        file.resource = saved
        let search = session([file, page(saved.id, 0), page(saved.id, 2)], kind: .material)
        var rows = search.sections(courses: Self.courses)[0].rows
        #expect(rows.map(\.id) == ["material-11-7"])
        #expect(rows[0].document == SearchSession.DocumentMatches(key: saved.id, count: 2, isExpanded: false))
        search.toggleDocument(saved.id)
        rows = search.sections(courses: Self.courses)[0].rows
        #expect(rows.map(\.id) == ["material-11-7", "document-\(saved.id)-0", "document-\(saved.id)-2"])

        // When the text ranks higher, its page leads and the plain row goes.
        let textFirst = session([page(saved.id, 2), file], kind: .material)
        rows = textFirst.sections(courses: Self.courses)[0].rows
        #expect(rows.map(\.id) == ["document-\(saved.id)-2"])
        #expect(rows[0].document == nil)
    }

    @Test func aNewQueryStartsAtTheFirstPageWithDocumentsFolded() {
        let search = session([page("doc-a", 0), page("doc-a", 1)], kind: .material, expanded: ["doc-a"])
        search.showMore()
        search.text = "query  "
        #expect(search.visibleCount == 120)
        #expect(search.expandedDocuments == ["doc-a"])

        search.text = "other"
        #expect(search.visibleCount == 60)
        #expect(search.expandedDocuments.isEmpty)
        // The previous results stay until the new ones arrive.
        #expect(search.localHits.count == 2)
        #expect(!search.isCurrent)
    }

    @Test func leavingFilesDropsTheFileType() {
        let search = SearchSession(pauses: Self.noPauses)
        search.kind = .material
        search.fileType = "pdf"
        #expect(search.query.fileType == "pdf")
        search.kind = .plan
        #expect(search.fileType == nil)
    }

    // MARK: Merge

    @Test func onlineResultsFollowLocalOnesAndEachObjectShowsOnce() {
        let local = [hit("material-11-a", .material), hit("plan-1", .plan)]
        var duplicate = hit("material-11-a", .material)
        duplicate.url = "/file/a"
        let online = [duplicate, hit("material-11-b", .material)]
        let search = session(local, online: online)
        #expect(search.allHits.map(\.id) == ["material-11-a", "plan-1", "material-11-b"])
        #expect(search.allHits[0].url == "/file/a")
    }

    // MARK: Second lines

    /// The site's path starts with the course's full title, whose term is written after a comma: that is one
    /// course, not two folders.
    @Test func aPathNamesItsCourseOnceWithoutItsTerm() {
        let course = Course(courseId: 11, title: "Coastal ecology, autumn 26. Northport.")
        let hit = hit("m1", .material, detail: "Coastal ecology, autumn 26. Northport. / Week 1 / Notes", courseId: 11)
        #expect(session([]).subtitle(for: hit, courses: [course]) == "Coastal ecology › Week 1 › Notes")
        let scoped = session([], scope: .course(11))
        #expect(scoped.subtitle(for: hit, courses: [course]) == "Week 1 › Notes")
    }

    /// The shape seen on a real account: the path opens with a separator, and the term's spacing is uneven.
    @Test func aPathOpeningWithASeparatorStillNamesItsCourseOnceWithNoEmptyStep() {
        let course = Course(courseId: 11, title: "Coastal ecology, autumn 26.  Northport.")
        func line(_ path: String) -> String? {
            session([]).subtitle(for: hit("m1", .material, detail: path, courseId: 11), courses: [course])
        }
        #expect(line(" / Coastal ecology, autumn 26.  Northport. / Week 1 / Notes") == "Coastal ecology › Week 1 › Notes")
        #expect(line("/ Coastal ecology, autumn 26. Northport. / Week 1") == "Coastal ecology › Week 1")
        #expect(line(" / Coastal ecology, autumn 26.  Northport.") == "Coastal ecology")
        #expect(line(" / Coastal ecology, autumn 26.  Northport. / ") == "Coastal ecology")
    }

    @Test func eachKindHasItsOwnSecondLine() {
        let date = Date().addingTimeInterval(2 * 86_400)
        let when = StudyDates.relative(date)
        let search = session([])
        func line(_ hit: SearchHit) -> String? { search.subtitle(for: hit, courses: Self.courses) }

        // Calendar: when, then a location that is neither the course nor the title.
        #expect(line(hit("e1", .event, title: "Lab", detail: "Room 4", date: date)) == "\(when) · Room 4")
        #expect(line(hit("e2", .event, title: "Lab", detail: "Course one", date: date)) == when)
        #expect(line(hit("e3", .event, title: "Lab", detail: "lab", date: date)) == when)
        // Assignments: the detail, or the course. The row's trailing column holds the deadline.
        #expect(line(hit("t1", .task, detail: "Course two", courseId: 12, date: date)) == "Course two")
        #expect(line(hit("t2", .task, date: date)) == "Course one")
        // Files: the path with arrows; the page is in the trailing column.
        #expect(line(hit("m1", .material, detail: "Course one / Week 1, Notes")) == "Course one › Week 1 › Notes")
        #expect(line(page("doc-a", 2)) == "Course one › Week 1")
        #expect(line(page("doc-a", 0, recognized: true)) == "Course one › Week 1")
        // Anything else: its detail, or the course.
        #expect(line(hit("p1", .plan, detail: "Course one › Topic")) == "Course one › Topic")
        #expect(line(hit("p2", .plan)) == "Course one")
        // A line that repeats the title says nothing.
        #expect(line(hit("course-11", .course, title: "Course one", detail: "course one")) == nil)
        #expect(line(hit("x", .plan, detail: nil, courseId: nil)) == nil)
    }

    @Test func insideACourseTheCourseIsNotRepeated() {
        let search = session([], scope: .course(11))
        func line(_ hit: SearchHit) -> String? { search.subtitle(for: hit, courses: Self.courses) }
        #expect(line(hit("m1", .material, detail: "Course one / Week 1")) == "Week 1")
        #expect(line(hit("m2", .material, detail: "Course one")) == nil)
        #expect(line(hit("p1", .plan)) == nil)
        #expect(line(hit("e1", .event, title: "Lab", detail: "Course oneway")) == "Course oneway")
        #expect(line(hit("e2", .event, title: "Lab", detail: "Course one · Hall")) == "Hall")
    }

    @Test func anUpdateShowsItsAuthorCourseAndDate() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            let published = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 86_400).rounded(.down))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let bulletins = try decoder.decode([Bulletin].self, from: Data("""
                [{"LightBulletinId": 1, "Text": "<p>Field trip moved to Friday</p>", "PublishedDate": "\(published.ISO8601Format())",
                  "PublishedBy": {"PersonId": 5, "FullName": "Robin Teacher"}},
                 {"LightBulletinId": 2, "Text": "Field trip packing list", "PublishedDate": "\(published.ISO8601Format())"}]
                """.utf8))
            await model.search.indexBulletins(bulletins, courseId: 11, complete: true)
            let course = try #require(model.courses.all.first { $0.courseId == 11 }).shortTitle

            let search = SearchSession(pauses: Self.noPauses)
            search.text = "field trip"
            _ = await search.runLocal(model)
            let rows = search.sections(courses: model.courses.all).flatMap(\.rows)
            let when = StudyDates.relative(published)
            #expect(rows.first { $0.id == "announcement-11-1" }?.subtitle == "Robin Teacher · \(course) · \(when)")
            #expect(rows.first { $0.id == "announcement-11-2" }?.subtitle == "\(course) · \(when)")
            #expect(rows.first { $0.id == "announcement-11-1" }?.hit.title == "Field trip moved to Friday")

            // The author is searchable.
            search.text = "Robin"
            _ = await search.runLocal(model)
            #expect(search.localHits.map(\.id).contains("announcement-11-1"))
        }
    }

    // MARK: Files not searched inside

    private func file(_ id: Int, _ title: String, type: String = "LearningToolElement") -> Resource {
        Resource(elementId: id, elementType: type, title: title)
    }

    private func list(_ files: [Resource], in course: Int, folder: Int? = nil, _ model: AppModel) async {
        let listing = PagedResult(items: files, isComplete: true)
        #expect(await model.search.indexFolder(listing, courseId: course, folderId: folder, context: nil))
    }

    @Test func filesNotSearchedInsideAreCountedOncePerScope() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            try await model.search.index?.removeGroups(prefix: "")
            let search = SearchSession(pauses: Self.noPauses)
            search.text = "query"
            #expect(search.unsearchedCount(model) == 0, "Nothing is said before the listings are read")
            await search.countUnsearched(model, recognizesScans: false)
            #expect(search.unsearchedCount(model) == 0)

            await list([file(9001, "Reading.pdf"), file(9002, "Notes.docx"), file(9003, "Archive.zip"), file(9004, "Map.png"),
                        file(9005, "Week.pdf", type: "Folder"), file(9006, "Page.pdf", type: "Note")], in: 11, model)
            // The same file in another folder, and in another course.
            await list([file(9001, "Reading.pdf")], in: 11, folder: 9005, model)
            await list([file(9001, "Reading.pdf"), file(9007, "Essay.pdf")], in: 12, model)
            await search.countUnsearched(model, recognizesScans: false)
            #expect(search.unsearchedCount(model) == 3)
            #expect(search.unsearchedCourses(model).reduce(into: [:]) { $0[$1.course.courseId] = $1.count } == [11: 2, 12: 2])
            search.scope = .course(11)
            #expect(search.unsearchedCount(model) == 2)

            // A picture is searched inside only with text recognition on.
            await search.countUnsearched(model, recognizesScans: true)
            #expect(search.unsearchedCount(model) == 3)

            search.kind = .message
            #expect(search.unsearchedCount(model) == 0)
            search.kind = nil
            search.text = ""
            #expect(search.unsearchedCount(model) == 0)
        }
    }

    /// Save course skips what the site says is no file, whatever its name, so the count must too or it never reaches zero.
    @Test func aPlansWebsiteItemNamedLikeAFileIsNotCounted() async throws {
        let plan = #"{"id":7,"title":"Session","elements":[{"id":9101,"title":"Handout.pdf","isResource":true},{"id":9102,"title":"Quiz.pdf","isResource":false},{"id":9103,"title":"Notes.pdf","isResource":false}]}"#
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            try await model.search.index?.removeGroups(prefix: "")
            let plans = [try JSONDecoder().decode(PlanPreview.self, from: Data(plan.utf8))]
            #expect(await model.search.indexPlans(PagedResult(items: plans, isComplete: true), courseId: 11))
            let search = SearchSession(pauses: Self.noPauses)
            search.text = "query"
            await search.countUnsearched(model, recognizesScans: false)
            #expect(search.unsearchedCount(model) == 1)
            // Listed among the course's files, it is one, and Save course takes it.
            await list([file(9103, "Notes.pdf")], in: 11, model)
            await search.countUnsearched(model, recognizesScans: false)
            #expect(search.unsearchedCount(model) == 2)
        }
    }

    /// Save course looks through the posts as well, so the count that offers it does too.
    @Test func filesOfACoursesUpdatesAreCounted() async throws {
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "courses/{id}/bulletins/v1" where request.path.contains("/11/"):
                .json(FixtureResponses.page(#"{"LightBulletinId":501,"Text":"Answers","ResourcesCount":2},{"LightBulletinId":502,"Text":"No files"}"#, count: 2))
            case "courses/bulletins/{id}/elements/v1" where request.path.contains("/501/"):
                .json(FixtureResponses.page(#"{"ElementId":9201,"ElementType":"LearningToolElement","Title":"Answers.pdf"},{"ElementId":9202,"ElementType":"LearningToolElement","Title":"Photos.zip"}"#, count: 2))
            default: nil
            }
        }
        try await withCoursesLoaded(transport: transport) { model in
            await model.waitForSearchReadyForTesting()
            model.courses.starred = [11]
            await model.search.changeCoverage()
            try await model.search.index?.removeGroups(prefix: "")
            let search = SearchSession(pauses: Self.noPauses)
            search.text = "query"
            await search.countUnsearched(model, recognizesScans: false)
            #expect(search.unsearchedCount(model) == 1)
            #expect(transport.requests.count { $0.routeTemplate == "courses/bulletins/{id}/elements/v1" } == 1, "only posts with files are read")
        }
    }

    @Test func aSavedFileLeavesTheCountOfFilesNotSearchedInside() async throws {
        try await withTestModel(fileFetcher: FixtureFiles.fetch) { model in
            await model.courses.refresh()
            await model.waitForSearchReadyForTesting()
            try await model.search.index?.removeGroups(prefix: "")
            var syllabus = file(702, "Syllabus.pdf")
            syllabus.courseId = 11
            await list([syllabus], in: 11, model)
            let search = SearchSession(pauses: Self.noPauses)
            search.text = "query"
            search.scope = .course(11)
            await search.countUnsearched(model, recognizesScans: false)
            try #require(search.unsearchedCount(model) == 1)

            let request = search.unsearchedRequest(model, recognizesScans: false)
            await model.files.download(syllabus)
            try #require(model.files.saved[syllabus.id] != nil)
            await model.search.documentWorker?.value
            #expect(search.unsearchedRequest(model, recognizesScans: false) != request, "The palette counts again by itself")
            await search.countUnsearched(model, recognizesScans: false)
            #expect(search.unsearchedCount(model) == 0)

            await model.files.forgetSavedCopy(syllabus.id)
            await search.countUnsearched(model, recognizesScans: false)
            #expect(search.unsearchedCount(model) == 1)
        }
    }

    // MARK: Searching

    @Test func queryEnteredBeforeTheSavedIndexLoadsRunsAgainWhenReady() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            // Simulate startup with the same courses and tasks already saved in SQLite.
            model.search.index = nil
            let search = SearchSession(pauses: Self.noPauses)
            search.text = "Course two"
            let revision = model.search.revision
            let request = search.localRequest(revision: revision)
            _ = await search.runLocal(model)
            try #require(search.localHits.isEmpty)

            await model.search.load()
            #expect(model.search.revision == revision + 1)
            if search.localRequest(revision: model.search.revision) != request {
                _ = await search.runLocal(model)
            }
            #expect(!search.localHits.isEmpty)
        }
    }

    @Test func anEmptyQueryShowsNothingAndAsksForText() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            let search = SearchSession(pauses: Self.noPauses)
            #expect(await search.runLocal(model) == nil)
            #expect(search.emptyText(model) == "Type to search")
            #expect(search.statusLines(model, recognizesScans: false).isEmpty)

            search.text = "Course two"
            _ = await search.runLocal(model)
            #expect(!search.localHits.isEmpty)
            search.text = "   "
            #expect(search.localHits.isEmpty)
            #expect(!search.hasSearched)
            #expect(search.sections(courses: model.courses.all).flatMap(\.rows).isEmpty)
        }
    }

    @Test func aCourseScopeHidesOtherCoursesWhileTheLocalLookupCatchesUp() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            let search = SearchSession(pauses: Self.noPauses)
            search.text = "Course"
            _ = await search.runLocal(model)
            try #require(search.localHits.contains { $0.courseId == 11 })
            try #require(search.localHits.contains { $0.courseId == 12 })

            @MainActor func shownCourses() -> Set<Int> {
                Set(search.sections(courses: model.courses.all)
                    .flatMap(\.rows).compactMap(\.hit.courseId))
            }

            search.scope = .course(12)
            #expect(shownCourses() == [12])
            _ = await search.runLocal(model)
            #expect(shownCourses() == [12])

            search.scope = .everywhere
            _ = await search.runLocal(model)
            #expect(shownCourses().isSuperset(of: [11, 12]))
        }
    }

    @Test func tryOnlineIsOfferedOnlyForAnEligibleLocalMissAndUsesTheCurrentCourse() async throws {
        let transport = RecordingTransport(fallback: FixtureTransport()) { _ in nil }
        try await withCoursesLoaded(transport: transport) { model in
            await model.waitForSearchReadyForTesting()
            let search = SearchSession(pauses: Self.noPauses)
            search.scope = .course(11)
            search.text = "zzzzqqq"
            #expect(!search.offersTryOnline(model, enabled: false))
            _ = await search.runLocal(model)
            try #require(search.localHits.isEmpty)
            #expect(search.offersTryOnline(model, enabled: false))
            #expect(!search.offersTryOnline(model, enabled: true))

            search.setOnlineEnabled(true)
            #expect(search.onlineEnabled(default: false))
            await search.runOnline(model, enabled: search.onlineEnabled(default: false))
            let requests = transport.requests.filter { $0.routeTemplate == "courses/{id}/resources/search/v1" }
            #expect(requests.map(\.path) == ["/restapi/personal/courses/11/resources/search/v1"])
            #expect(requests.first?.query.first { $0.name == "searchText" }?.value == "zzzzqqq")
            #expect(transport.writes.isEmpty)
            let restored = SearchSession(restoring: search.returnState(selecting: nil))
            #expect(restored.onlineEnabled(default: false))

            search.setOnlineEnabled(false)
            #expect(!search.onlineEnabled(default: true))
            #expect(search.onlineSummary == nil)
            search.text = "zz"
            _ = await search.runLocal(model)
            #expect(!search.offersTryOnline(model, enabled: false))
            search.text = "zzzzqqq"
            search.kind = .plan
            _ = await search.runLocal(model)
            #expect(!search.offersTryOnline(model, enabled: false))
            search.kind = nil
            search.text = "Course"
            _ = await search.runLocal(model)
            try #require(!search.localHits.isEmpty)
            #expect(!search.offersTryOnline(model, enabled: false))
        }
    }

    @Test func localResultsArriveForTheCurrentQuery() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            let search = SearchSession(pauses: Self.noPauses)
            search.text = "Course two"
            let arrival = try #require(await search.runLocal(model))
            #expect(arrival.isNewQuery)
            #expect(arrival.firstID == search.localHits.first?.id)
            #expect(search.localHits.contains { $0.id == "course-12" })
            #expect(search.isCurrent)
            #expect(search.hasSearched)

            // The same query again, as after an index write, is not a new query.
            #expect(await search.runLocal(model)?.isNewQuery == false)
        }
    }

    /// Show more is a click, so its longer page comes at once; an index write re-running the same
    /// query still waits, so the list doesn't shuffle as it fills.
    @Test(.timeLimit(.minutes(1))) func showMoreSkipsTheIndexWritePause() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            let hour = SearchSession(pauses: .init(newQuery: .zero, sameQuery: .seconds(3_600), online: .zero))
            hour.text = "Course"
            hour.kind = .course
            _ = try #require(await hour.runLocal(model))
            hour.showMore()
            #expect(await hour.runLocal(model)?.isNewQuery == false)

            let pause = Duration.milliseconds(200)
            let rerun = SearchSession(pauses: .init(newQuery: .zero, sameQuery: pause, online: .zero))
            rerun.text = "Course"
            _ = try #require(await rerun.runLocal(model))
            let start = ContinuousClock.now
            _ = await rerun.runLocal(model)
            #expect(ContinuousClock.now - start >= pause)
        }
    }

    /// The palette starts the lookup again at each index write, and drops the one before.
    @Test func resultsArriveWhileTheIndexIsStillBeingWritten() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            let pause = Duration.milliseconds(200)
            let search = SearchSession(pauses: .init(newQuery: .zero, sameQuery: pause, online: .zero))
            search.text = "Late handout"
            _ = try #require(await search.runLocal(model))
            try #require(search.localHits.isEmpty)
            await list([file(9001, "Late handout.pdf")], in: 11, model)
            for _ in 1...10 where search.localHits.isEmpty {
                let lookup = Task { await search.runLocal(model) }
                try await Task.sleep(for: pause / 2)
                lookup.cancel()
                _ = await lookup.value
            }
            #expect(!search.localHits.isEmpty)
        }
    }

    /// Nothing found says so; the new palette names the query, and a file type alone has no text to quote.
    @Test(arguments: [("zzzzqqq", nil as String?, "No results for “zzzzqqq”"), ("", "xlsx", "No results")])
    func nothingFoundSaysSo(text: String, fileType: String?, quoted: String) async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            let search = SearchSession(pauses: Self.noPauses)
            search.text = text
            // A file type belongs to the Files scope.
            if let fileType {
                search.kind = .material
                search.fileType = fileType
            }
            _ = await search.runLocal(model)
            #expect(search.hasSearched)
            #expect(search.sections(courses: model.courses.all).flatMap(\.rows).isEmpty)
            let partial = model.search.coverageIncomplete ? " in the sources searched" : ""
            #expect(search.emptyText(model) == quoted + partial)
        }
    }

    /// Archived courses are searched only if the person asks for it in Settings, so without that they are not still to come:
    /// not when the crawl ends, and not at the next launch, whatever an earlier version saved about it.
    @Test func theNotFullyIndexedLineGoesOnceIndexingIsDone() async throws {
        let key = "LaerIndexArchivedCourses", defaults = UserDefaults.standard, original = defaults.object(forKey: key)
        defer { if let original { defaults.set(original, forKey: key) } else { defaults.removeObject(forKey: key) } }
        defaults.set(false, forKey: key)
        let line = "Some courses aren't fully indexed yet"
        try await withTestModel { model in
            await model.waitForSearchReadyForTesting()
            await model.courses.refresh()
            model.courses.starred = [12]
            let search = SearchSession()
            search.text = "example"
            model.search.coverageIncomplete = true
            #expect(search.statusLines(model, recognizesScans: false).contains(line))
            await model.search.changeCoverage()
            try #require(model.search.indexedAt != nil && !model.courses.archived.isEmpty)
            #expect(!search.statusLines(model, recognizesScans: false).contains(line))

            struct Coverage: Codable, Sendable { var hasPendingWork: Bool, courses: Set<Int> }
            try await model.account?.snapshots.save([Coverage(hasPendingWork: false, courses: [12])], collection: "search-coverage",
                                            coverage: .incomplete, checkpoint: nil, at: Date())
            await model.search.load()
            #expect(!search.statusLines(model, recognizesScans: false).contains(line))
        }
    }

    @Test func onlineResultsMergeWithLocalOnesWithoutDuplicates() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            await model.content.loadFolder(courseId: 11, folderId: nil)
            let search = SearchSession(pauses: Self.noPauses)
            search.text = "Syllabus"
            _ = await search.runLocal(model)
            #expect(search.localHits.contains { $0.id == "material-11-learningtoolelement-702" })

            await search.runOnline(model, enabled: true)
            #expect(search.onlineHits.contains { $0.id == "material-11-learningtoolelement-702" })
            #expect(search.onlineSummary?.searched == model.courses.all.count)
            #expect(!search.searchingOnline)
            let ids = search.allHits.map(\.id)
            #expect(ids.filter { $0 == "material-11-learningtoolelement-702" }.count == 1)
            #expect(ids.contains("material-11-learningtoolelement-799"))
            // Local results come first.
            #expect(Array(ids.prefix(search.localHits.count)) == search.localHits.map(\.id))

            // Turned off, or a short query, asks nothing and drops the online rows.
            await search.runOnline(model, enabled: false)
            #expect(search.onlineHits.isEmpty)
            #expect(search.onlineSummary == nil)
        }
    }

    @Test func offlineOnlineSearchSaysWhichSourcesWereSearched() async throws {
        let transport = RecordingTransport(fallback: FixtureTransport()) { request in
            if request.routeTemplate == "courses/{id}/resources/search/v1" { throw APIError.offline }
            return nil
        }
        try await withCoursesLoaded(transport: transport) { model in
            await model.waitForSearchReadyForTesting()
            let search = SearchSession(pauses: Self.noPauses)
            search.text = "zzzz offline"
            _ = await search.runLocal(model)
            await search.runOnline(model, enabled: true)

            #expect(search.onlineHits.isEmpty)
            #expect(search.onlineSummary?.error == "You appear to be offline.")
            #expect(search.statusLines(model, recognizesScans: false).contains("itslearning: You appear to be offline."))
            #expect(search.emptyText(model) == "No results for “zzzz offline” in the sources searched")
        }
    }

    @Test func aNewQueryDropsOldOnlineResultsWhileItSearches() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            let search = SearchSession(pauses: Self.noPauses)
            search.text = "Syllabus"
            await search.runOnline(model, enabled: true)
            try #require(search.onlineHits.contains { $0.id == "material-11-learningtoolelement-799" })

            search.text = "Course two"
            _ = await search.runLocal(model)

            #expect(search.localHits.contains { $0.id == "course-12" })
            #expect(search.onlineHits.isEmpty)
            #expect(search.onlineSummary == nil)
        }
    }

    /// The index still holds a file's old text for a moment after a new copy is saved. That text is left out, and
    /// must not use up the page.
    @Test func textOfAnOlderCopyDoesNotHideTheNextPage() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            let index = try #require(model.search.index)
            let old = try JSONDecoder().decode(LocalAsset.self, from: Data(#"""
                {"id": "LearningToolElement-9001", "relativePath": "old.xlsx", "displayName": "A.xlsx", "byteCount": 1, "downloadedAt": 0}
                """#.utf8))
            try await index.replaceDocument(asset: old, resource: nil, pages: [DocumentSearchPage(index: 0, text: "Old text")])
            try await index.update(group: "older-copy-spec", hits: ["B.xlsx", "C.xlsx"].map {
                SearchHit(id: "material-\($0)", kind: .material, title: $0, courseId: 11)
            }, complete: true)
            let search = SearchSession(restoring: SearchReturnState(
                text: "", scope: .everywhere, kind: .material, fileType: "xlsx", selectedID: nil, visibleCount: 1,
                localHits: [], onlineHits: [], onlineSummary: nil, expandedDocuments: []), pauses: Self.noPauses)
            _ = await search.runLocal(model)
            #expect(search.localHits.map(\.title) == ["B.xlsx", "C.xlsx"])
            #expect(search.paging == .more)
        }
    }

    // MARK: History (decision 0018)

    /// Leaving while courses are still being asked keeps what had arrived; Back asks again, or the rest is never searched.
    @Test func backAsksAgainWhenTheOnlineSearchHadNotFinished() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            let restored = SearchSession(restoring: SearchReturnState(
                text: "Syllabus", scope: .everywhere, kind: nil, fileType: nil, selectedID: nil, visibleCount: 60, localHits: [],
                onlineHits: [hit("material-11-first", .material)], onlineSummary: nil, expandedDocuments: []), pauses: Self.noPauses)
            #expect(restored.onlineHits.map(\.id) == ["material-11-first"])
            await restored.runOnline(model, enabled: true)
            #expect(restored.onlineSummary?.searched == model.courses.all.count)
            #expect(restored.onlineHits.contains { $0.id == "material-11-learningtoolelement-799" })
        }
    }

    @Test func backFromAResultRestoresTheSameQueryFiltersResultsAndRow() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            await model.content.loadFolder(courseId: 11, folderId: nil)
            let navigation = model.navigation
            let search = SearchSession(pauses: Self.noPauses)
            search.scope = .course(11)
            search.kind = .material
            search.fileType = "pdf"
            search.text = "Syllabus"
            _ = await search.runLocal(model)
            await search.runOnline(model, enabled: true)
            let shown = search.sections(courses: model.courses.all).flatMap(\.rows)
            let chosen = try #require(shown.first)

            navigation.openPalette()
            navigation.openSearchResult(chosen.hit, from: search.returnState(selecting: chosen.id))
            #expect(!navigation.isPaletteOpen)
            navigation.goBack()
            #expect(navigation.isPaletteOpen)
            let state = try #require(navigation.paletteRestore)
            #expect(state.selectedID == chosen.id)

            let restored = SearchSession(restoring: state, pauses: Self.noPauses)
            #expect(restored.isRestored)
            #expect(restored.text == "Syllabus")
            #expect(restored.scope == .course(11))
            #expect(restored.kind == .material)
            #expect(restored.fileType == "pdf")
            let rows = restored.sections(courses: model.courses.all).flatMap(\.rows)
            #expect(rows.map(\.id) == shown.map(\.id))
            #expect(rows.map(\.subtitle) == shown.map(\.subtitle))
            #expect(restored.onlineSummary?.searched == search.onlineSummary?.searched)

            let refreshed = try #require(await restored.runLocal(model))
            #expect(!refreshed.isNewQuery, "Refreshing restored results should keep the selected row")

            // The restored online results stay instead of being asked for again.
            await restored.runOnline(model, enabled: false)
            #expect(restored.onlineHits.map(\.id) == search.onlineHits.map(\.id))
        }
    }

    @Test func backWithNoSelectedRowDoesNotTreatFirstRefreshAsANewQuery() async throws {
        try await withCoursesLoaded { model in
            await model.waitForSearchReadyForTesting()
            let search = SearchSession(pauses: Self.noPauses)
            search.text = "Course"
            _ = await search.runLocal(model)
            try #require(!search.localHits.isEmpty)

            let restored = SearchSession(restoring: search.returnState(selecting: nil), pauses: Self.noPauses)
            #expect(restored.isCurrent)
            let refreshed = try #require(await restored.runLocal(model))
            #expect(!refreshed.isNewQuery)
        }
    }

    @Test func stationaryPointerUnderRestoredPaletteDoesNotStealSelection() {
        var pointer = PalettePointer()
        let resting = CGPoint(x: 200, y: 180)
        // A row appearing directly under a still pointer on Back seeds the pointer without selecting.
        let initial = pointer.moved(.active(resting))
        #expect(!initial)
        // Another row scrolling under the same still pointer also leaves the selection alone.
        let scrolled = pointer.moved(.active(resting))
        #expect(!scrolled)
        // Actual pointer motion selects the hovered row.
        let moved = pointer.moved(.active(CGPoint(x: 200, y: 184)))
        #expect(moved)
        let ended = pointer.moved(.ended)
        #expect(!ended)

        // Seeding over the scrim lets the very first entry onto a row select it.
        var seeded = PalettePointer()
        seeded.seed(.active(CGPoint(x: 20, y: 20)))
        let entered = seeded.moved(.active(resting))
        #expect(entered)
    }
}
