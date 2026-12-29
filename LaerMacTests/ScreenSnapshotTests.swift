import AppKit
import LaerCore
import LaerFixtures
import os
import PDFKit
import SnapshotTesting
import SwiftUI
import Testing
import XCTest
@testable import Laer

private func closedAssignmentTransport() -> RecordingTransport {
    specTransport { request in
        guard request.routeTemplate == "assignments/{id}/v1", request.path.hasSuffix("/70/v1") else { return nil }
        return .json(#"{"ElementId":70,"Title":"Field notes","IsActive":false}"#)
    }
}

@MainActor
private func retainedAssignmentDraft() -> AssignmentDraft {
    let file = PickedFile(name: "Field-notes.txt", contentType: "text/plain", data: Data("Fixture attachment".utf8))
    let draft = AssignmentDraft(attachments: AttachmentDraft(files: [file]))
    draft.text = "Retained draft text"
    return draft
}

private enum MaterialReaderFixture {
    static let page = Resource(elementId: 841, elementType: "Page", title: "Measuring coastal erosion",
                               url: "/Page/841")
    static let empty = Resource(elementId: 842, elementType: "Page", title: "Field journal",
                                url: "/Page/842")
    static let website = Resource(elementId: 843, elementType: "Note", title: "Survey map",
                                  url: "/Note/843")

    static func transport() -> RecordingTransport {
        specTransport { request in
            switch request.routeTemplate {
            case "pages/{id}/v1": break
            case "tasks/v1":
                return .json(FixtureResponses.page(#"""
                    {"TaskId": 851, "Title": "Tide table", "LocationId": 11, "ElementId": 851, "ElementType": "LearningToolElement",
                     "Deadline": "2026-01-10T22:00:00Z", "Status": "Completed"},
                    {"TaskId": 852, "Title": "Shoreline sketch", "LocationId": 11, "ElementId": 852, "ElementType": "LearningToolElement",
                     "Deadline": "2026-01-12T22:00:00Z", "Status": "NotStarted"},
                    {"TaskId": 853, "Title": "Read the field guide", "LocationId": 12, "ElementId": 853, "ElementType": "CustomActivity", "Status": "NotStarted"}
                    """#, count: 3))
            case "assignments/{id}/v1":
                return .json(#"""
                    {"ElementId": 851, "Title": "Tide table", "Text": "<p>Measure the water at the harbour every hour for a day.</p>",
                     "Deadline": "2026-01-10T22:00:00Z", "Files": [{"FileId": 1, "Name": "Harbour map.pdf"}], "AnswerId": 900}
                    """#)
            case "assignments/{id}/answers/persons/{id}/v1":
                return .json(#"""
                    {"AnswerId": 900, "IsDraft": false, "Submitted": "2026-01-09T10:00:00Z",
                     "Text": "<p>High water came at <b>noon</b> and again just after midnight.</p>", "Files": [{"FileId": 5, "Name": "Harbour depths.pdf", "Size": 2048}]}
                    """#)
            default: return nil
            }
            if request.path.hasSuffix("/841/v1") {
                return .json(#"""
                {"elementId":841,"title":"Measuring coastal erosion","contentBlocks":[
                 {"contentBlockId":1,"title":"Before the survey",
                  "processedText":"<p>Read the field guide and bring your observations to the lab. Compare the shoreline from the same reference points each time.</p><ol><li>Find the high-water mark.</li><li>Record the distance to the marker.</li></ol>",
                  "files":[{"fileId":1,"name":"Shoreline field guide.pdf","url":"/download/guide.pdf","size":48000}]},
                 {"contentBlockId":2,"title":"In the lab",
                  "processedText":"<blockquote>Which observations would tell you that the shore has changed?</blockquote><table><tr><th>Measure</th><th>Unit</th></tr><tr><td>Distance</td><td>Metres</td></tr></table>"}]}
                """#)
            }
            if request.path.hasSuffix("/842/v1") {
                return .json(#"{"elementId":842,"title":"Field journal","contentBlocks":[]}"#)
            }
            return .json("{}", status: 404)
        }
    }

    @MainActor
    static func reader(_ resource: Resource, model: AppModel, preferences: UserDefaults, find: PageTextFind = PageTextFind()) -> some View {
        PageReaderView(resource: resource, find: find) {}
            .environment(model)
            .environment(model.navigation)
            .defaultAppStorage(preferences)
    }
}

@MainActor
struct MaterialReaderSpecTests {
    @Test func openingACoursePageLoadsItFromRedesignedResources() async throws {
        let transport = MaterialReaderFixture.transport()
        try await withTestModel(transport: transport) { model in
            await model.courses.refresh()
            let course = try #require(model.courses.all.first)
            let (preferences, suite) = try makeTestDefaults("MaterialReader")
            defer { discardTestDefaults(preferences, suite: suite) }
            model.navigation.openFilesRow(MaterialReaderFixture.page, courseId: course.id)
            #expect(model.navigation.folder(for: course.id).reading?.id == MaterialReaderFixture.page.id)
            let screen = NewCourseView(course: course)
                .environment(model).environment(model.navigation).defaultAppStorage(preferences)
            let asked = { transport.requests.contains { $0.routeTemplate == "pages/{id}/v1" } }
            _ = try await renderSnapshot(screen, appearance: .aqua, size: CGSize(width: 940, height: 660), ready: asked)
            #expect(asked())
        }
    }

    @Test func redesignedUnsupportedNoteOffersTheWebsiteWithoutStartingSiteView() async throws {
        let transport = MaterialReaderFixture.transport()
        try await withTestModel(transport: transport) { model in
            let (preferences, suite) = try makeTestDefaults("MaterialReader")
            defer { discardTestDefaults(preferences, suite: suite) }
            let reader = MaterialReaderFixture.reader(MaterialReaderFixture.website, model: model, preferences: preferences)
            var lines = ""
            _ = try await renderSnapshot(reader, appearance: .aqua, size: CGSize(width: 720, height: 560),
                                         ready: { transport.requests.contains { $0.routeTemplate == "pages/{id}/v1" } },
                                         prepare: { host in
                                             lines = AccessibilityTree.texts(in: host).joined(separator: " ")
                                             return lines.localizedCaseInsensitiveContains("Open on the website")
                                         })
            #expect(lines.localizedCaseInsensitiveContains("Open on the website"))
            #expect(!lines.localizedCaseInsensitiveContains("website view"))
        }
    }
}

@MainActor
final class AssignmentRecoveryTests: XCTestCase {
    func testClosedAssignmentKeepsRetainedDraftReadable() async throws {
        let (preferences, suite) = try makeTestDefaults("AssignmentRecovery")
        defer { discardTestDefaults(preferences, suite: suite) }
        let transport = closedAssignmentTransport()
        try await withTestModel(transport: transport) { model in
            let draft = retainedAssignmentDraft()
            let prior = try JSONDecoder().decode(Assignment.self, from: Data(#"{"ElementId":70,"IsActive":true}"#.utf8))
            let snapshots = try XCTUnwrap(model.account?.snapshots)
            let collection = SnapshotCollection.assignment(elementId: 70)
            try await snapshots.save([prior], collection: collection.key, coverage: .complete, checkpoint: nil, at: Date())
            let content = AssignmentView(elementId: 70, title: "Field notes", draft: draft) {}
                .environment(model)
                .environment(model.navigation)
                .defaultAppStorage(preferences)
                .background(Color.stage)
            // The saved copy still says the assignment is open until the refresh answers that it is closed, so
            // wait for the closed state to be on screen rather than for a fixed time. Text is read from the
            // accessibility tree, the way VoiceOver reads it, not recognised from pixels.
            var labels: [String] = []
            _ = try await renderSnapshot(content, appearance: .aqua, size: CGSize(width: 720, height: 520),
                                         prepare: { host in
                                             labels = AccessibilityTree.texts(in: host)
                                             return labels.contains { $0.contains("open for submissions") }
                                         })
            XCTAssertTrue(labels.contains { $0.contains("open for submissions") }, labels.joined(separator: " / "))
            XCTAssertTrue(labels.contains("Retained draft text"), labels.joined(separator: " / "))
            XCTAssertTrue(labels.contains { $0.contains("Field-notes.txt") }, labels.joined(separator: " / "))
            // The "Save Copy…" button, which VoiceOver names after the file it saves.
            XCTAssertTrue(labels.contains("Save a copy of Field-notes.txt"), labels.joined(separator: " / "))
            XCTAssertFalse(labels.contains("Submit"))
            XCTAssertTrue(transport.writes.isEmpty)
        }
    }
}

@MainActor
struct ReaderPageDrawerTests {
    /// Rotate lives in the ⋯ menu and the page's context menu; the drawer keeps its side-switch and pin (owner, 8–9 Dec 2026).
    @Test func pagesDrawerOffersSideSwitchAndPinButNoRotateButton() async throws {
        let url = try writeFindFixturePDF()
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = PDFController(fileId: UUID().uuidString)
        await controller.load(url)
        let drawer = ReaderPageDrawer(controller: controller, section: .constant(.pages),
                                      pinned: .constant(false), side: .constant(.trailing), width: 220)
        var labels: [String] = []
        _ = try await renderSnapshot(drawer, appearance: .aqua, size: CGSize(width: 220, height: 400), prepare: { host in
            labels = AccessibilityTree.elements(in: host).compactMap { AccessibilityTree.label(of: $0) }
            return labels.contains("Pin pages drawer") && labels.contains("Move pages to the left")
        })
        #expect(labels.contains("Pin pages drawer"))
        #expect(labels.contains("Move pages to the left"))
        #expect(!labels.contains { $0.localizedCaseInsensitiveContains("rotate") }, "\(labels)")
    }

}

@MainActor
final class ReaderExpansionLayoutTests: XCTestCase {
    func testMaximisingKeepsTheSidebarAndSlidesTheCourseOutLeft() async throws {
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport()) { model in
            let course = NewCourseSnapshotFixtures.courseId
            await model.courses.refresh()
            await model.content.loadPlans(courseId: course)
            await model.content.loadTopics(courseId: course)

            let url = try writeFindFixturePDF()
            defer { try? FileManager.default.removeItem(at: url) }
            model.reader.item = ViewerItem(id: "fixture-sweep", title: "Field notes.pdf", fileURL: url)
            model.reader.drag(to: 500, inWindow: 1180)
            model.reader.isFull = true

            let (preferences, suite) = try makeTestDefaults("LaerWindowSweep")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(true, forKey: "showsSidebar")
            preferences.set(220.0, forKey: "sidebarWidth")
            let size = CGSize(width: 1180, height: 760)

            var splitCourseWidth: CGFloat = 0
            // The PDF view sits inside the reader's padding; measure that gap once at rest.
            var readerInset: CGFloat = 0
            for progress: CGFloat in [0, 0.5, 1] {
                model.navigation.show(.course(course), tab: .plans)
                let window = MainView().environment(model).environment(Updater())
                    .environment(\.readerExpansionSample, progress)
                    .defaultAppStorage(preferences)
                var scrollFrames: [CGRect] = []
                var readerFrame: CGRect?
                var sidebarToggle: String?
                _ = try await renderSnapshot(window, appearance: .aqua, size: size, prepare: { host in
                    let views = Self.descendants(of: host)
                    scrollFrames = views.compactMap { view in
                        guard view is NSScrollView else { return nil }
                        return host.convert(view.bounds, from: view)
                    }
                    readerFrame = views.first { $0 is LaerPDFView }.map { host.convert($0.bounds, from: $0) }
                    sidebarToggle = AccessibilityTree.elements(in: host).lazy.compactMap { element in
                        AccessibilityTree.label(of: element)
                    }.first { $0 == "Hide sidebar" || $0 == "Show sidebar" }
                    return readerFrame != nil && scrollFrames.contains { abs($0.minX) < 1 && $0.height > 100 }
                })
                let sidebar = try XCTUnwrap(scrollFrames.first { abs($0.minX) < 1 && $0.height > 100 })
                let reader = try XCTUnwrap(readerFrame)
                XCTAssertEqual(sidebar.width, 220, accuracy: 1, "Sidebar width at \(progress)")
                XCTAssertEqual(sidebarToggle, "Hide sidebar", "Sidebar stays shown at \(progress)")
                XCTAssertGreaterThanOrEqual(reader.minX, sidebar.maxX - 1, "The reader never covers the sidebar")
                if progress == 1 {
                    XCTAssertEqual(reader.minX - readerInset, sidebar.maxX, accuracy: 1, "The reader fills the course's room")
                    continue
                }
                // The course keeps its split layout and its trailing edge rides the reader's edge.
                let course = try XCTUnwrap(scrollFrames.first {
                    $0.minX < reader.minX && $0.maxX > sidebar.maxX && $0.height > 100 && abs($0.minX) >= 1
                })
                if progress == 0 {
                    readerInset = reader.minX - course.maxX
                    splitCourseWidth = course.width
                } else {
                    XCTAssertEqual(course.width, splitCourseWidth, accuracy: 1, "Course layout width during the slide")
                    XCTAssertEqual(course.maxX, reader.minX - readerInset, accuracy: 1, "Course edge rides the reader's edge")
                    XCTAssertLessThan(course.minX, sidebar.maxX, "The course slides out behind the sidebar's edge")
                }
            }
        }
    }

    private static func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    func testMaximisingKeepsTheCourseAtItsSplitWidth() async throws {
        try await withTestModel { model in
            model.reader.openNewTab()
            // The mounted split and the sweep both use the width already captured for this layout.
            model.reader.share = 480.0 / 920
            let windowWidth: CGFloat = 1140
            for progress: CGFloat in [0, 0.5, 0.9, 1] {
                var detailWidth: CGFloat = -1
                let sweep = ReaderSweepLayout(
                    windowWidth: windowWidth, sidebarWidth: 220, preferredReaderShare: 500 / (windowWidth - 220), progress: progress
                )
                // The logical state changes before the first animation sample.
                model.reader.isFull = true
                let reader = ViewerSplit(sweep: sweep) {
                    Color.clear.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
                }
                .environment(model)
                .environment(model.navigation)
                _ = try await renderSnapshot(
                    reader, appearance: .aqua, size: CGSize(width: windowWidth - 220, height: 640)
                )
                XCTAssertEqual(detailWidth, 420, "Course width at expansion \(progress)")
            }
        }
    }
}

@MainActor
private func expandedCourseUpdate(scheme: ColorScheme) throws -> some View {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let bulletin = try decoder.decode(Bulletin.self, from: Data("""
        {"LightBulletinId":1,"ResourcesCount":2,"PublishedDate":"2026-12-03T08:30:00Z","Text":"<p>Bring your field notes to the workshop.</p>",
         "PublishedBy":{"PersonId":2,"FullName":"Alex Example"}}
        """.utf8))
    return VStack(spacing: 0) {
        NewCourseBulletinRow(bulletin: bulletin, courseID: 1, isLast: true, files: UpdatesFeedLoader(), showsComments: .constant(false),
                             isExpanded: true)
        Spacer(minLength: 0)
    }
    .padding(12)
    .background(NewUITokens(scheme: scheme).canvas)
    .environment(\.colorScheme, scheme)
}

@MainActor
struct CourseUpdateAppearanceTests {
    @Test func expandedUpdateHeaderUsesTheCanvasAtRest() async throws {
        try await withTestModel { model in
            let size = CGSize(width: 420, height: 160)
            let row = try expandedCourseUpdate(scheme: .light).environment(model).environment(model.navigation)
            let bitmap = try await renderSnapshot(row, appearance: .aqua, size: size)
            // The middle of the header is empty. Compare it with the canvas above the row.
            let header = try #require(bitmap.colorAt(x: 440, y: 48))
            let canvas = try #require(bitmap.colorAt(x: 440, y: 12))
            #expect(header == canvas)
        }
    }
}

@MainActor
final class ScreenSnapshotTests: XCTestCase {
    private enum ReferenceRun: String { case record, verify }

    private static let referenceNames = Set(
        ["home-reference", "course-plans-reference", "messages-full", "calendar-week-reference"]
            .flatMap { name in ["\(name)-light", "\(name)-dark"] }
    )
    private static let referenceNow = scheduleCalendar.date(from: DateComponents(year: 2024, month: 3, day: 13, hour: 10))!
    private let referenceRun = ProcessInfo.processInfo.environment["LAER_REFERENCE_SNAPSHOTS"]
        .flatMap(ReferenceRun.init(rawValue:))
    private let size = CGSize(width: 1180, height: 760)
    private var captured = 0
    /// Every screen that could be drawn, so a filter that names none of them is caught.
    private var offered: [String] = []

    /// Controls to picture with the pointer on them, by identifier or name, parted by `;`.
    private let hovers = (ProcessInfo.processInfo.environment["LAER_SNAPSHOTS_HOVER"] ?? "").split(separator: ";").map(String.init)
    /// Comma-separated, case-insensitive name fragments from `just snapshots <filter>`; empty means every screen.
    private let filters: [String] = (ProcessInfo.processInfo.environment["LAER_SNAPSHOTS_FILTER"] ?? "")
        .split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        .filter { !$0.isEmpty }

    func testScreens() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LAER_SNAPSHOTS"] == "1", "Run with just snapshots")

        let standard = UserDefaults.standard
        let originalArguments = standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = originalArguments
        arguments["LaerFixtureMode"] = true
        arguments["LaerFixtureShowcase"] = true
        arguments["LaerUITestReset"] = false
        arguments["LaerIndexArchivedCourses"] = false
        arguments[AppModel.fetchesAheadKey] = false
        arguments[AccountSearch.ocrPreference] = false
        standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let suite = "LaerSnapshots-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previousAppearance = NSApp.appearance
        defer {
            standard.setVolatileDomain(originalArguments, forName: UserDefaults.argumentDomain)
            discardTestDefaults(preferences, suite: suite)
            NSApp.appearance = previousAppearance
        }

        if referenceRun != nil {
            try await captureReferenceScreens(preferences: preferences)
            try await captureMessages(preferences: preferences)
            XCTAssertEqual(captured, Self.referenceNames.count)
            return
        }

        try await withTestModel(transport: closedAssignmentTransport()) { model in
            await model.refreshAll()
            await model.waitForSearchReadyForTesting()
            try await captureArchive()
            try await captureRedesignedEmptyState()
            try await captureSchoolLinks(model: model)
            try await captureRedesignedSettings(model: model, preferences: preferences)
            try await captureScreens(model: model, preferences: preferences)
            try await captureCalendarDetails()
            try await captureCalendarLayouts()
            try await captureTeachingDay(preferences: preferences)
            try await captureNotifications(preferences: preferences)
            try await captureUpdates(preferences: preferences)
            try await captureExpandedCourseUpdate()
            try await captureCourse(preferences: preferences)
            try await captureNarrowPlanTitles(preferences: preferences)
            try await captureLongSidebarName(preferences: preferences)
            try await captureCutNames(preferences: preferences)
            try await captureNarrowPane(preferences: preferences)
            try await captureEmptyCourse(.empty, preferences: preferences)
            try await captureEmptyCourse(.offline, preferences: preferences)
            try await captureCourseFailures(preferences: preferences)
            try await captureOfflineFiles()
            try await captureFoldedTopics()
            try await captureMessages(preferences: preferences)
            try await captureReaderFind(model: model, preferences: preferences)
            try await captureReaderWindow(model: model, preferences: preferences)
            try await capturePersonas(preferences: preferences)
            try await captureMaterialReader(model: model, preferences: preferences)
            try await withTestModel { readerModel in
                try await captureReaderStates(model: readerModel, preferences: preferences)
                try await captureReaderPDFAppearance(model: readerModel, preferences: preferences)
            }
        }
        XCTAssertGreaterThan(captured, 0)
        let unknown = filters.filter { filter in !offered.contains { $0.contains(filter) } }
        XCTAssertEqual(unknown, [], "No screen has this in its name")
    }

    private func captureReferenceScreens(preferences: UserDefaults) async throws {
        let now = Self.referenceNow
        let calendar = Self.scheduleCalendar
        let lecture = calendar.startOfDay(for: now).addingTimeInterval(16 * 3_600)
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "courses/v4":
                return .json(FixtureResponses.page(
                    #"{"CourseId":21,"Title":"Marine Ecology","Url":"/main.aspx?CourseID=21"}"#, count: 1
                ))
            case "calendar/events/v1":
                return .json(TeachingDayTransport.events(around: now, calendar: calendar))
            case "course/{id}/plans/all/v1":
                return .json(FixtureResponses.plansPage([
                    FixturePlans.plan(id: 211, title: "Afternoon lecture", start: lecture,
                                      stop: lecture.addingTimeInterval(7_200), courseId: 21,
                                      description: "Compare how plants adapt to changing tides.", resources: [(607, "Field notes.pdf")]),
                    FixturePlans.plan(id: 212, title: "Reading list", start: nil, stop: nil, courseId: 21, resources: [(608, "Course reader.pdf")])
                ]))
            case "instantmessages/messagethreads/v4":
                return .json(#"{"Threads":{"EntityArray":[],"Total":0},"HasMore":false}"#)
            case "courses/{id}/bulletins/v1":
                return .json(FixtureResponses.page(#"""
                    {"LightBulletinId":1,"Text":"<p>Bring your field notebook to the lecture.</p>",
                     "PublishedDate":"\#(now.addingTimeInterval(-3600).ISO8601Format())",
                     "PublishedBy":{"FullName":"Sam Example"}}
                    """#, count: 1))
            case "tasks/v1", "notifications/v2", "courses/{id}/stream/v1", "courses/{id}/topics/v1":
                return .json(FixtureResponses.page("", count: 0))
            default:
                return nil
            }
        }

        try await withTestModel(transport: transport) { model in
            await model.refreshAll()
            let course = try XCTUnwrap(model.courses.all.first { $0.courseId == 21 })
            await model.content.loadPlans(courseId: course.courseId)
            let activity = NewHomeActivity()
            await activity.load(using: model)
            XCTAssertNil(activity.loadProblem(in: model))
            let request = ScheduleWeeks.Request(weekContaining: now, model: model, calendar: calendar)
            await model.scheduleWeeks.load(request, on: .home, using: model)
            await model.scheduleWeeks.load(request, on: .redesignedCalendar, using: model)
            for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let scheme: ColorScheme = theme == "light" ? .light : .dark
                @MainActor func capture(_ view: some View, _ name: String) async throws {
                    try await attach(view.environment(model).environment(model.navigation)
                        .environment(\.colorScheme, scheme).defaultAppStorage(preferences),
                        named: "\(name)-\(theme)", appearance: appearance, size: size)
                }
                model.navigation.show(.home)
                try await capture(NewHomeView(activity: activity, showUpdates: {}, fixedNow: now), "home-reference")
                model.navigation.show(.course(course.courseId), tab: .plans)
                try await capture(NewCourseView(course: course), "course-plans-reference")
                model.navigation.show(.calendar)
                try await capture(
                    NewCalendarView(position: .constant(.init(mode: .week, date: now)), fixedNow: now),
                    "calendar-week-reference"
                )
            }
        }
    }

    /// The screens the students in `docs/personas.md` go through, on the semester fixture.
    private func capturePersonas(preferences: UserDefaults) async throws {
        guard filters.isEmpty || filters.contains(where: { $0.hasPrefix("persona") }) else { return }
        let standard = UserDefaults.standard
        let outer = standard.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { standard.setVolatileDomain(outer, forName: UserDefaults.argumentDomain) }
        let full = CGSize(width: 1440, height: 900), half = CGSize(width: 735, height: 900)

        for phase in [SemesterFixtures.Phase.teaching, .exams] {
            var arguments = outer
            arguments["LaerFixtureSemester"] = phase.rawValue
            standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            try await withTestModel { model in
                await model.refreshAll()
                for course in model.courses.active { await model.content.loadPlans(courseId: course.courseId) }
                let updater = Updater()
                let navigation = model.navigation
                // In the exams Home resumes the lecture read last, with that file's first page.
                if phase == .exams {
                    let read = [31, 33, 32, 31, 32, 33].enumerated().compactMap { index, courseId -> RecentFile? in
                        let plans = (model.content.plans[courseId] ?? [])
                            .filter { $0.start != nil && ($0.elements?.count ?? 0) > (index == 0 ? 1 : 0) }
                        guard plans.count > index, let element = plans[plans.count - 1 - index].elements?.first else { return nil }
                        return RecentFile(resource: Resource(planElement: element, courseId: courseId),
                                          openedAt: Date(timeIntervalSinceNow: -Double(index * index * 86_400 + 86_400)))
                    }
                    model.files.recent = read
                    if let last = read.first {
                        await model.files.download(last.resource)
                        let file = try XCTUnwrap(model.files.localFileURL(for: last.id))
                        let page = await NewHomeResumeCover.page(2, of: file, fitting: CGSize(width: 240, height: 320), scale: 2)
                        XCTAssertNotNil(page)
                        model.study.log.positions[last.id] = .init(page: 2, pageCount: 4, at: last.openedAt)
                    }
                    let day = Calendar.current
                    for (course, ahead) in [31: 9, 33: 21, 32: 15] {
                        model.study.log.examDays[course] = .init(day.date(byAdding: .day, value: ahead, to: Date())!, calendar: day)
                    }
                }
                for (theme, scheme, appearance) in [
                    ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua),
                ] {
                    @MainActor func capture(_ name: String, _ size: CGSize) async throws {
                        let view = LaerWindowContent(model: model, updater: updater)
                            .environment(model).environment(navigation).environment(updater)
                            .defaultAppStorage(preferences).environment(\.colorScheme, scheme)
                            .frame(width: size.width, height: size.height).background(Color.stage)
                        try await attach(view, named: "persona-\(phase.rawValue)-\(name)-\(theme)", appearance: appearance, size: size)
                    }
                    preferences.set(theme, forKey: Appearance.key)
                    navigation.show(.home)
                    try await capture("home", full)
                    try await capture("home-half", half)
                    for course in [31, 32, 33, 34] {
                        navigation.show(.course(course), tab: .plans)
                        try await capture("plans-\(course)", full)
                    }
                    navigation.show(.course(34), tab: .materials)
                    try await capture("resources-34", full)
                    guard phase == .teaching else { continue }
                    navigation.show(.course(31), tab: .plans)
                    try await capture("plans-half", half)
                    navigation.show(.course(31), tab: .materials)
                    try await capture("resources-31", full)
                    navigation.show(.calendar)
                    try await capture("calendar", full)
                    try await capture("calendar-half", half)
                    navigation.show(.messages)
                    try await capture("messages", full)
                    navigation.show(.updates)
                    try await capture("updates", full)
                }
            }
        }
    }

    private func captureExpandedCourseUpdate() async throws {
        let size = CGSize(width: 420, height: 220)
        let files = RecordingTransport(fallback: NewCourseSnapshotFixtures.transport()) { request in
            guard request.routeTemplate == "courses/bulletins/{id}/elements/v1" else { return nil }
            return .json(FixtureResponses.page("""
                {"ElementId": 77, "ElementType": "LearningToolElement", "Title": "Field notebook template.docx"},
                {"ElementId": 78, "ElementType": "LearningToolElement", "Title": "Workshop programme.pdf"}
                """, count: 2))
        }
        try await withTestModel(transport: files) { model in
            for (theme, scheme, appearance) in [
                ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)
            ] {
                try await attach(expandedCourseUpdate(scheme: scheme).environment(model).environment(model.navigation),
                                 named: "course-updates-expanded-\(theme)", appearance: appearance, size: size)
            }
        }
    }

    /// Folded topic headers with what they hold (Opus Plans audit PC4): a current topic with several kinds,
    /// a past one in the quieter hues, and an open one for comparison.
    private func captureFoldedTopics() async throws {
        guard filters.isEmpty || filters.contains(where: {
            "course-new-topic-folded-light".contains($0) || "course-new-topic-folded-dark".contains($0)
        }) else { return }
        let mixed = NewCourseTopicContents(planCount: 4, kinds: [
            .init(kind: .slides, count: 3), .init(kind: .pdf, count: 6), .init(kind: .document, count: 2)
        ])
        let one = NewCourseTopicContents(planCount: 1, kinds: [.init(kind: .pdf, count: 1)])
        for (theme, scheme, appearance) in [
            ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)
        ] {
            let tokens = NewUITokens(scheme: scheme)
            let dimensions = CGSize(width: 640, height: 150)
            let view = VStack(alignment: .leading, spacing: 18) {
                NewCourseTopicHeading(tokens: tokens, title: "Cell biology", range: "Nov 19 – Dec 3", past: false,
                                      fold: (isOpen: false, foldKey: "t1"), toggle: { _ in }, contents: mixed)
                NewCourseTopicHeading(tokens: tokens, title: "Introduction", range: "Sep 2 – Sep 9", past: true,
                                      fold: (isOpen: false, foldKey: "t2"), toggle: { _ in }, contents: one)
                NewCourseTopicHeading(tokens: tokens, title: "Ecology", range: "Dec 8 – Dec 19", past: false,
                                      fold: (isOpen: true, foldKey: "t3"), toggle: { _ in })
            }
            .padding(.leading, NewCourseTopicHeading.chevronWidth + 12)
            .padding(.vertical, 14)
            .frame(width: dimensions.width, height: dimensions.height, alignment: .topLeading)
            .background(tokens.canvas)
            .environment(\.colorScheme, scheme)
            try await attach(view, named: "course-new-topic-folded-\(theme)", appearance: appearance, size: dimensions)
        }
    }

    private func captureOfflineFiles() async throws {
        guard filters.isEmpty || filters.contains(where: {
            "offline-file-controls-light".contains($0) || "offline-file-controls-dark".contains($0)
        }) else { return }
        try await withTestModel(fileFetcher: { resource, preview in
            if resource.elementId == 704 { try await Task.sleep(for: .seconds(30)) }
            return try await FixtureFiles.fetch(resource, preview)
        }) { model in
            let ready = OfflineFileScope(courseId: 12, folderId: 42)
            let pending = OfflineFileScope(courseId: 12, folderId: 43)
            let saved = Resource(elementId: 702, elementType: "LearningToolElement", title: "Field guide.pdf", courseId: 12)
            let unsaved = Resource(elementId: 704, elementType: "LearningToolElement", title: "Worksheet.pdf", courseId: 12)
            let session = CollectionSession(model)
            let readyPlan = OfflineFilePlan(scope: ready, session: session, candidates: [saved],
                                            canSave: model.files.canSaveOffline)
            let done = try XCTUnwrap(model.files.offline.start(readyPlan, using: model))
            await done.value
            XCTAssertTrue(model.files.offline.record(for: ready)?.isReady(
                with: model.files.offline.savedCopies(for: ready)) == true)
            let pendingPlan = OfflineFilePlan(scope: pending, session: session, candidates: [unsaved],
                                              canSave: model.files.canSaveOffline)
            let transfer = try XCTUnwrap(model.files.offline.start(pendingPlan, using: model))
            defer { model.files.offline.stop(pending) }

            for (theme, scheme, appearance) in [
                ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)
            ] {
                let dimensions = CGSize(width: 420, height: 152)
                let view = VStack(spacing: 4) {
                    HStack {
                        Text("Course resources")
                        Spacer()
                        OfflineFilesControl(scope: .init(courseId: 12))
                    }
                    HStack {
                        Label("Field guides", systemImage: NewCourseFileKind.folder.symbol)
                        Spacer()
                        OfflineFilesControl(scope: ready, folderHovered: true)
                    }
                    HStack {
                        Label("Worksheets", systemImage: NewCourseFileKind.folder.symbol)
                        Spacer()
                        OfflineFilesControl(scope: pending, folderHovered: true)
                    }
                    HStack {
                        Label("Field guide.pdf", systemImage: NewCourseFileKind.pdf.symbol)
                        Spacer()
                        NewFileSaveActions(resource: saved, showsHoverActions: true)
                    }
                }
                .font(NewUITokens.font(.content))
                .padding(12)
                .frame(width: dimensions.width, height: dimensions.height)
                .background(NewUITokens(scheme: scheme).canvas)
                .environment(model)
                .environment(\.colorScheme, scheme)
                try await attach(view, named: "offline-file-controls-\(theme)", appearance: appearance, size: dimensions)
            }
            model.files.offline.stop(pending)
            await transfer.value
        }
    }

    private func captureArchive() async throws {
        guard filters.isEmpty || filters.contains(where: {
            "archive-popover-light".contains($0) || "archive-popover-dark".contains($0)
        }) else { return }
        try await withTestModel(transport: NewArchiveSpecTests.transport()) { model in
            await model.courses.refresh()
            model.courses.starred = [11]
            let themes: [(String, ColorScheme, NSAppearance.Name)] = [
                ("light", .light, .aqua), ("dark", .dark, .darkAqua),
            ]
            for (theme, scheme, appearance) in themes {
                let popover = NewArchivePopover()
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(.regularMaterial)
                    .environment(model).environment(model.navigation)
                    .environment(\.colorScheme, scheme)
                try await attach(popover, named: "archive-popover-\(theme)", appearance: appearance,
                                 size: CGSize(width: 374, height: 340))
            }
        }
    }

    private func captureSchoolLinks(model: AppModel) async throws {
        guard filters.isEmpty || filters.contains(where: {
            "school-links-popover-light".contains($0) || "school-links-popover-dark".contains($0)
        }) else { return }
        let school = try XCTUnwrap(model.account?.school)
        let links = school.links, examPlan = school.examPlan, examPlanAddress = school.examPlanAddress
        let file = model.localDataRoot.appending(path: "SchoolLinksFixture.pdf")
        try readerFindFixture().write(to: file)
        defer {
            school.links = links
            school.examPlan = examPlan
            school.examPlanAddress = examPlanAddress
            try? FileManager.default.removeItem(at: file)
        }
        let address = "https://example.itslearning.com/schedule.pdf"
        school.examPlanAddress = address
        school.links = [
            StudyLink(title: "Student portal", address: "https://example.itslearning.com/portal", symbol: Symbol.schoolLinks),
            StudyLink(title: "Library", address: "https://example.itslearning.com/library", symbol: Symbol.course),
            StudyLink(title: "Digital exams", address: "https://example.itslearning.com/exams", symbol: Symbol.exam),
        ]
        school.examPlan = ExamPlanState(fileURL: file, fetchedAt: Date(timeIntervalSince1970: 1_744_797_600))
        let themes: [(String, ColorScheme, NSAppearance.Name)] = [
            ("light", .light, .aqua), ("dark", .dark, .darkAqua),
        ]
        for (theme, scheme, appearance) in themes {
            let popover = NewSchoolLinksPopover(savedExamAddress: address, edits: .constant(SchoolLinkEdits())) {}
                .frame(maxHeight: .infinity, alignment: .top)
                .background(.regularMaterial)
                .environment(model).environment(\.colorScheme, scheme)
            try await attach(popover, named: "school-links-popover-\(theme)", appearance: appearance,
                             size: CGSize(width: 462, height: 362))
        }
    }

    private func captureRedesignedEmptyState() async throws {
        for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let state = VStack(spacing: Space.s24) {
                NewUIEmptyState(icon: Symbol.link, title: "No school links") {}
                NewUIEmptyState(icon: "tray", title: "No unread conversations") {
                    NewUIEmptyAction(title: "Show all") {}
                }
            }
            .padding(Space.s24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.stage)
            try await attach(state, named: "redesigned-empty-state-\(theme)", appearance: appearance,
                             size: CGSize(width: 350, height: 245))
        }
    }

    /// A folder opened offline, whose listing was never read: the failure in place, with Retry.
    private func captureCourseFailures(preferences: UserDefaults) async throws {
        guard filters.isEmpty || filters.contains(where: {
            "course-new-folder-offline".contains($0) || "course-new-search-unread".contains($0) || "course-new-updates-failed".contains($0)
        }) else { return }
        let size = CGSize(width: 740, height: 420)
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport(.foldersOffline)) { model in
            await model.courses.refresh()
            let course = try XCTUnwrap(model.courses.all.first { $0.courseId == NewCourseSnapshotFixtures.courseId })
            await model.content.loadFolder(courseId: course.courseId, folderId: nil)
            await model.content.loadFolder(courseId: course.courseId, folderId: 102)
            for (theme, scheme, appearance) in [("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)] {
                // The second is a search that found one file, and says it could not look inside the folders.
                for (name, query, openFolders) in [
                    ("course-new-folder-offline", "", ["Folder-102"] as Set<String>), ("course-new-search-unread", "syllabus", [])
                ] {
                    let view = NewCourseResourcesView(course: course, account: model.accountKey, query: query, width: size.width,
                                                      openFolders: openFolders)
                        .environment(model)
                        .environment(model.navigation)
                        .environment(\.colorScheme, scheme)
                        .environment(\.locale, Locale(identifier: "en_US"))
                        .defaultAppStorage(preferences)
                        .frame(width: size.width, height: size.height)
                        .background(NewUITokens(scheme: scheme).canvas)
                    try await attach(view, named: "\(name)-\(theme)", appearance: appearance, size: size)
                }
            }
        }
        // Updates that failed their first read above tasks that loaded: the failure and its Retry stay in view.
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport(.updatesOffline)) { model in
            await model.courses.refresh()
            let course = try XCTUnwrap(model.courses.all.first { $0.courseId == NewCourseSnapshotFixtures.courseId })
            await model.tasks.load()
            model.navigation.selectCourseTab(.updates, courseId: course.courseId)
            for (theme, scheme, appearance) in [("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)] {
                let view = NewCourseView(course: course)
                    .environment(model)
                    .environment(model.navigation)
                    .environment(\.colorScheme, scheme)
                    .environment(\.locale, Locale(identifier: "en_US"))
                    .defaultAppStorage(preferences)
                    .frame(width: size.width, height: size.height)
                try await attach(view, named: "course-new-updates-failed-\(theme)", appearance: appearance, size: size)
            }
        }
    }

    private func captureEmptyCourse(_ content: NewCourseSnapshotFixtures.Content, preferences: UserDefaults) async throws {
        let state = content == .offline ? "offline" : "empty"
        let tabs: [(String, CourseTab)] = [("plans", .plans), ("resources", .materials), ("updates", .updates),
                                           ("calendar", .calendar)]
        guard filters.isEmpty || tabs.contains(where: { tab in
            filters.contains { "course-new-\(state)-\(tab.0)-light".contains($0) || "course-new-\(state)-\(tab.0)-dark".contains($0) }
        }) else { return }
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport(content)) { model in
            await model.courses.refresh()
            let course = try XCTUnwrap(model.courses.all.first { $0.courseId == NewCourseSnapshotFixtures.courseId })
            let id = course.courseId
            await model.content.loadPlans(courseId: id)
            await model.content.loadTopics(courseId: id)
            await model.tasks.load()
            await model.content.loadFolder(courseId: id, folderId: nil)
            let size = CGSize(width: 740, height: 420)
            for (theme, scheme, appearance) in [("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)] {
                for (name, tab) in tabs {
                    model.navigation.selectCourseTab(tab, courseId: id)
                    let view = NewCourseView(course: course)
                        .environment(model)
                        .environment(model.navigation)
                        .environment(\.colorScheme, scheme)
                        .environment(\.locale, Locale(identifier: "en_US"))
                        .defaultAppStorage(preferences)
                        .frame(width: size.width, height: size.height)
                    try await attach(view, named: "course-new-\(state)-\(name)-\(theme)", appearance: appearance, size: size)
                }
            }
        }
    }

    /// The redesigned Course in light and dark at full and narrow widths.
    private func captureCourse(preferences: UserDefaults) async throws {
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport()) { model in
            await model.courses.refresh()
            let course = try XCTUnwrap(model.courses.all.first { $0.courseId == NewCourseSnapshotFixtures.courseId })
            let id = course.courseId
            await model.content.loadPlans(courseId: id)
            await model.content.loadTopics(courseId: id)
            await model.tasks.load()
            await model.content.loadFolder(courseId: id, folderId: nil)
            for folder in [101, 102, 111, 112, 113] { await model.content.loadFolder(courseId: id, folderId: folder) }
            let url = try writeFindFixturePDF()
            defer { try? FileManager.default.removeItem(at: url) }

            let full = CGSize(width: 1180, height: 760), half = CGSize(width: 740, height: 760)
            let resourcesReady = { model.content.resources[AppModel.folderKey(courseId: id, folderId: 113)] != nil }
            for (theme, scheme, appearance) in [("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)] {
                preferences.set(theme, forKey: Appearance.key)
                @MainActor func capture(
                    _ name: String, tab: CourseTab, size: CGSize, query: String = "",
                    open: Set<String> = [], showTasks: Bool = false,
                    folded: Set<String> = [], railHover: Int? = nil, pinned: Set<Int> = [], done: Set<Int> = [], descriptions: Bool = false,
                    ready: (() -> Bool)? = nil, prepare: ((NSView) -> Bool)? = nil
                ) async throws {
                    let pinsKey = CoursePreference.pinnedPlans.key(courseId: id, account: model.accountKey)
                    preferences.set(NewCoursePins.encode(pinned), forKey: pinsKey)
                    defer { preferences.removeObject(forKey: pinsKey) }
                    let doneKey = CoursePreference.donePlans.key(courseId: id, account: model.accountKey)
                    preferences.set(NewCoursePins.encode(done), forKey: doneKey)
                    defer { preferences.removeObject(forKey: doneKey) }
                    NewCourseRail.forcedHover = railHover
                    defer { NewCourseRail.forcedHover = nil }
                    let foldedKey = CoursePreference.foldedTopics.key(courseId: id, account: model.accountKey)
                    preferences.set(NewCourseCollapsedTopics.encode(folded), forKey: foldedKey)
                    defer { preferences.removeObject(forKey: foldedKey) }
                    model.navigation.selectCourseTab(tab, courseId: id)
                    let view = NewCourseView(
                        course: course, initialQuery: query, initialOpenFolders: open,
                        initialUpdatesShowTasks: showTasks, initialDescriptionsExpanded: descriptions
                    )
                        .environment(model)
                        .environment(model.navigation)
                        .environment(\.colorScheme, scheme)
                        .environment(\.locale, Locale(identifier: "en_US"))
                        .defaultAppStorage(preferences)
                        .frame(width: size.width, height: size.height)
                    try await attach(view, named: "course-new-\(name)-\(theme)", appearance: appearance, size: size,
                                     ready: ready, prepare: prepare)
                }
                try await capture("updates", tab: .updates, size: full)
                // Lists run to the window's right edge, so a wide window has no empty third.
                try await capture("updates-wide", tab: .updates, size: CGSize(width: 1440, height: 900))
                try await capture("tasks-half", tab: .updates, size: half, showTasks: true)
                try await capture("plans", tab: .plans, size: full)
                /// Scrolls the landed list by `distance` once, or with `topic` so the last topic header near the top is
                /// 150 pt above it, then waits for the list to settle there.
                @MainActor func scrolled(by distance: CGFloat = 0, topic: Bool = false) -> (NSView) -> Bool {
                    var scrolled = false
                    return { host in
                        guard let positions = NewCourseRenders.positions,
                              let scrollView = positions.scrollView,
                              scrollView.isDescendant(of: host),
                              !positions.tops.isEmpty,
                              !positions.awaitsLanding,
                              positions.pendingJump == nil
                        else { return false }
                        if !scrolled {
                            scrolled = true
                            positions.personScrolled()
                            let clip = scrollView.contentView
                            let header = positions.headerTops.values.filter { $0 <= 300 }.max() ?? 0
                            let by = topic ? header + 150 + distance : distance
                            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: max(clip.bounds.minY + by, 0)))
                            scrollView.reflectScrolledClipView(clip)
                            return false
                        }
                        return true
                    }
                }
                try await capture("plans-scrolled", tab: .plans, size: full, prepare: scrolled(by: -140))
                // Further up, in the middle of a topic: its heading is pinned in the head's row.
                try await capture("plans-topic-head", tab: .plans, size: full, prepare: scrolled(topic: true))
                try await capture("calendar", tab: .calendar, size: full)
                try await capture("plans-half", tab: .plans, size: half)
                // At half width the plans' lines run past a pinned heading's words; none may show beside them.
                try await capture("plans-half-topic-head", tab: .plans, size: half, prepare: scrolled(by: 451, topic: true))
                try await capture("plans-descriptions", tab: .plans, size: full, descriptions: true)
                try await capture("plans-half-descriptions", tab: .plans, size: half, descriptions: true)
                // The last topic folded shut: its header and date span stay.
                try await capture("plans-folded", tab: .plans, size: CGSize(width: 1180, height: 1500), folded: ["t4"])
                try await capture("plans-narrow", tab: .plans, size: CGSize(width: 500, height: 760))
                // A pinned plan and a done one: the pin and the tick stay beside the title, each in its own place.
                try await capture("plans-pinned", tab: .plans, size: full, pinned: [23], done: [22, 23])
                try await capture("plans-rail-hover", tab: .plans, size: full, railHover: 23)
                try await capture("plans-rail-hover-files", tab: .plans, size: full, railHover: 31)
                // The full column stands in the middle; the topic pins under the head until the course's name fits beside it.
                try await capture("plans-wide", tab: .plans, size: CGSize(width: 1500, height: 900), prepare: scrolled(topic: true))
                NewHoverFlag.made = { $0.isOn = true }
                try await capture("plans-search", tab: .plans, size: full, query: "evans")
                NewHoverFlag.made = nil
                try await capture("plans-search-none", tab: .plans, size: full, query: "photosynthesis")
                // The narrowest head searching: the field sits beside the course name.
                try await capture("plans-search-compact", tab: .plans, size: CGSize(width: 340, height: 760), query: "evans")
                try await capture("resources", tab: .materials, size: full)
                try await capture("resources-open", tab: .materials, size: full, open: NewCourseSnapshotFixtures.openFolders, ready: resourcesReady)
                try await capture("resources-wide", tab: .materials, size: CGSize(width: 1440, height: 900),
                                  open: NewCourseSnapshotFixtures.openFolders, ready: resourcesReady)
                try await capture("resources-half", tab: .materials, size: half, open: NewCourseSnapshotFixtures.openFolders, ready: resourcesReady)
                // Narrow enough that the longer names wrap.
                try await capture("resources-wrapped", tab: .materials, size: CGSize(width: 340, height: 760),
                                  open: NewCourseSnapshotFixtures.openFolders, ready: resourcesReady)
                try await capture("resources-search", tab: .materials, size: full, query: "krug", ready: resourcesReady)
                try await capture("resources-search-none", tab: .materials, size: full, query: "photosynthesis", ready: resourcesReady)

                // The reader open beside the course, as the real window shows it.
                model.navigation.show(.course(id), tab: .plans)
                model.reader.item = ViewerItem(id: "fixture-tides", title: "Tides.pdf", fileURL: url)
                defer { model.reader.close() }
                let readerStates: [(String, CGFloat, CGFloat?)] = [
                    ("split", 1180, nil), ("half", 740, nil), ("minimum", 640, nil), ("sweep", 1180, 0.98), ("full", 1180, 1),
                ]
                for (state, width, sample) in readerStates {
                    model.reader.isFull = sample != nil
                    try await attach(MainView().environment(model).environment(Updater()).environment(\.colorScheme, scheme)
                        .environment(\.readerExpansionSample, sample)
                        .environment(\.locale, Locale(identifier: "en_US")).defaultAppStorage(preferences),
                                     named: "course-new-plans-reader-\(state)-\(theme)", appearance: appearance,
                                     size: CGSize(width: width, height: 760))
                }
            }
        }
    }

    /// An open course whose name is cut: the words end before the disclosure chevron.
    private func captureLongSidebarName(preferences: UserDefaults) async throws {
        guard filters.isEmpty || filters.contains(where: { "sidebar-long-name".contains($0) || $0.contains("sidebar-long") }) else { return }
        let model = await AppModel.forTesting(transport: specTransport { request in
            guard request.routeTemplate == "courses/v4" else { return nil }
            return .json(FixtureResponses.page(
                #"{"CourseId": 51, "Title": "Comparative coastal ecology and marine management", "Url": "/main.aspx?CourseID=51"}"#,
                count: 1))
        })
        await model.courses.refresh()
        model.navigation.expandedCourses.insert(51)
        model.navigation.show(.course(51), tab: .plans)
        for (theme, scheme, appearance) in [("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)] {
            preferences.set(theme, forKey: Appearance.key)
            try await attach(MainView().environment(model).environment(Updater()).environment(\.colorScheme, scheme)
                .environment(\.locale, Locale(identifier: "en_US")).defaultAppStorage(preferences),
                             named: "sidebar-long-name-\(theme)", appearance: appearance, size: CGSize(width: 900, height: 560))
        }
        await model.cleanupForTesting()
    }

    /// The narrowest Plans column beside the reader with a next plan and topic whose words are long: the words
    /// stay whole when they can fit, even with the pin beside the title.
    private func captureNarrowPlanTitles(preferences: UserDefaults) async throws {
        guard filters.isEmpty || filters.contains(where: { "course-new-plans-reader-longwords".contains($0) || $0.contains("longwords") }) else { return }
        try await withTestModel(transport: NewCourseSnapshotFixtures.transport(longWords: true)) { model in
            await model.courses.refresh()
            let course = try XCTUnwrap(model.courses.all.first { $0.courseId == NewCourseSnapshotFixtures.courseId })
            let id = course.courseId
            await model.content.loadPlans(courseId: id)
            await model.content.loadTopics(courseId: id)
            await model.content.loadFolder(courseId: id, folderId: nil)
            let url = try writeFindFixturePDF()
            defer { try? FileManager.default.removeItem(at: url) }
            model.navigation.show(.course(id), tab: .plans)
            model.reader.item = ViewerItem(id: "fixture-tides", title: "Tides.pdf", fileURL: url)
            defer { model.reader.close() }
            for (theme, scheme, appearance) in [("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)] {
                preferences.set(theme, forKey: Appearance.key)
                try await attach(MainView().environment(model).environment(Updater()).environment(\.colorScheme, scheme)
                    .environment(\.locale, Locale(identifier: "en_US")).defaultAppStorage(preferences),
                                 named: "course-new-plans-reader-longwords-720-\(theme)", appearance: appearance,
                                 size: CGSize(width: 720, height: 1100))
            }
        }
    }

    /// Plans in the least width a file beside it leaves, and in a little more.
    private func captureNarrowPane(preferences: UserDefaults) async throws {
        guard filters.isEmpty || filters.contains(where: { "course-new-plans-pane".contains($0) || $0.contains("plans-pane") }) else { return }
        try await withTestModel(transport: NewCourseSnapshotFixtures.narrowTransport()) { model in
            await model.courses.refresh()
            let course = try XCTUnwrap(model.courses.all.first)
            await model.content.loadPlans(courseId: course.courseId)
            model.navigation.show(.course(course.courseId), tab: .plans)
            for (theme, scheme, appearance) in [("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)] {
                preferences.set(theme, forKey: Appearance.key)
                for width in [200.0, 340] {
                    let size = CGSize(width: width, height: 1_000)
                    try await attach(NewCourseView(course: course).environment(model).environment(model.navigation).environment(\.colorScheme, scheme)
                        .environment(\.locale, Locale(identifier: "en_US")).defaultAppStorage(preferences).frame(width: size.width, height: size.height),
                                     named: "course-new-plans-pane-\(Int(width))-\(theme)", appearance: appearance, size: size)
                }
            }
        }
    }

    /// Plans beside a file, where the course's name and the topics after the time are cut.
    private func captureCutNames(preferences: UserDefaults) async throws {
        guard filters.isEmpty || filters.contains(where: { "course-new-plans-reader-names".contains($0) || $0.contains("reader-names") }) else { return }
        try await withTestModel(transport: NewCourseSnapshotFixtures.namesTransport()) { model in
            await model.courses.refresh()
            await model.content.loadPlans(courseId: NewCourseSnapshotFixtures.courseId)
            let url = try writeFindFixturePDF()
            defer { try? FileManager.default.removeItem(at: url) }
            model.navigation.show(.course(NewCourseSnapshotFixtures.courseId), tab: .plans)
            model.reader.item = ViewerItem(id: "fixture-tides", title: "Tides.pdf", fileURL: url)
            defer { model.reader.close() }
            for (theme, scheme, appearance) in [("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)] {
                preferences.set(theme, forKey: Appearance.key)
                for width in [980.0, 1_180] {
                    try await attach(MainView().environment(model).environment(Updater()).environment(\.colorScheme, scheme)
                        .environment(\.locale, Locale(identifier: "en_US")).defaultAppStorage(preferences),
                                     named: "course-new-plans-reader-names-\(Int(width))-\(theme)", appearance: appearance,
                                     size: CGSize(width: width, height: 760))
                }
            }
        }
    }

    private func captureMaterialReader(model: AppModel, preferences: UserDefaults) async throws {
        try await withTestModel(transport: MaterialReaderFixture.transport()) { materialModel in
            for (theme, scheme, appearance) in [
                ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua),
            ] {
                for (state, resource, width) in [
                    ("page", MaterialReaderFixture.page, 900.0), ("wide", MaterialReaderFixture.page, 1400.0), ("half", MaterialReaderFixture.page, 424.0),
                    ("empty", MaterialReaderFixture.empty, 640.0), ("website", MaterialReaderFixture.website, 640.0),
                ] {
                    let reader = MaterialReaderFixture.reader(resource, model: materialModel, preferences: preferences)
                        .environment(\.colorScheme, scheme)
                    try await attach(reader, named: "material-reader-\(state)-\(theme)", appearance: appearance,
                                     size: CGSize(width: width, height: 650))
                }
                let find = PageTextFind()
                find.open()
                find.search("observations")
                let page = MaterialReaderFixture.reader(
                    MaterialReaderFixture.page, model: materialModel, preferences: preferences, find: find
                )
                .environment(\.colorScheme, scheme)
                try await attach(page, named: "material-reader-find-\(theme)", appearance: appearance,
                                 size: CGSize(width: 900, height: 650), ready: { find.matchCount == 2 })
                let assignment = AssignmentView(elementId: 70, title: "Field notes", draft: retainedAssignmentDraft()) {}
                    .environment(model)
                    .environment(model.navigation)
                    .defaultAppStorage(preferences)
                    .environment(\.colorScheme, scheme)
                try await attach(assignment, named: "material-reader-assignment-\(theme)", appearance: appearance,
                                 size: CGSize(width: 640, height: 650))
                await materialModel.tasks.load()
                let answered = AssignmentView(elementId: 851, title: "Tide table", draft: AssignmentDraft()) {}
                    .environment(materialModel).environment(materialModel.navigation)
                    .defaultAppStorage(preferences).environment(\.colorScheme, scheme)
                try await attach(answered, named: "material-reader-own-answer-\(theme)", appearance: appearance,
                                 size: CGSize(width: 640, height: 650))
                let list = UpcomingView()
                    .environment(materialModel).environment(materialModel.navigation)
                    .defaultAppStorage(preferences).environment(\.colorScheme, scheme)
                try await attach(list, named: "material-reader-tasks-done-\(theme)", appearance: appearance,
                                 size: CGSize(width: 900, height: 480))
            }
        }
    }

    private func captureReaderWindow(model: AppModel, preferences: UserDefaults) async throws {
        let url = try writeFindFixturePDF()
        model.reader.item = ViewerItem(id: "fixture-estuary", title: "Estuary.pdf", fileURL: url)
        model.reader.item = ViewerItem(id: "fixture-tides", title: "Tides.pdf", fileURL: url)
        defer {
            model.reader.close()
            try? FileManager.default.removeItem(at: url)
        }
        defer { model.reader.setFocused(false) }
        for (layout, width, full) in [("split", 1180.0, false), ("half", 640.0, false), ("full", 1180.0, true), ("full-half", 640.0, true), ("focus", 1180.0, false)] {
            model.reader.isFull = full
            model.reader.setFocused(layout == "focus")
            for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                try await attach(MainView().environment(model).environment(Updater()).defaultAppStorage(preferences),
                                 named: "reader-window-\(layout)-\(theme)", appearance: appearance,
                                 size: CGSize(width: width, height: 760))
            }
        }
        model.reader.setFocused(false)
        let previousShare = model.reader.share
        defer { model.reader.share = previousShare }
        model.reader.isFull = false
        model.reader.drag(to: 500, inWindow: 1180)
        for index in 1...5 {
            model.reader.item = ViewerItem(id: "fixture-reading-\(index)", title: "Reading \(index).pdf", fileURL: url)
        }
        model.reader.item = ViewerItem(id: "fixture-syllabus", title: "Syllabus.pdf", fileURL: url)
        for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            try await attach(MainView().environment(model).environment(Updater()).defaultAppStorage(preferences),
                             named: "reader-window-overflow-\(theme)", appearance: appearance,
                             size: CGSize(width: 1180, height: 760))
        }
    }

    private func captureReaderFind(model: AppModel, preferences: UserDefaults) async throws {
        let url = try writeFindFixturePDF()
        defer { try? FileManager.default.removeItem(at: url) }
        let scan = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        try ReaderScanFixture.spreads(pages: 2).write(to: scan)
        defer { try? FileManager.default.removeItem(at: scan) }
        let previous = model.reader.item
        defer {
            if let item = model.reader.item { model.reader.closeTab(item) }
            model.reader.item = previous
        }
        let size = CGSize(width: 680, height: 760)
        defer {
            preferences.removeObject(forKey: LaerScenePreferences.showsReaderControlsKey)
        }
        let states: [(name: String, query: String?, showsControls: Bool)] = [
            ("closed", nil, true), ("matches", "tide", true), ("no-results", "quartz", true), ("no-text", "professional", true),
            ("hidden-closed", nil, false), ("hidden-matches", "tide", false),
        ]
        for (theme, scheme, appearance) in [
            ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)
        ] {
            for (state, query, showsControls) in states {
                preferences.set(showsControls, forKey: LaerScenePreferences.showsReaderControlsKey)
                let item = state == "no-text" ? ViewerItem(id: "fixture-find-scan", title: "Estuary reading.pdf", fileURL: scan)
                    : ViewerItem(id: "fixture-find", title: "Estuary field notes.pdf", fileURL: url)
                if model.reader.item != item {
                    model.reader.close()
                    model.reader.item = item
                }
                let find = ReaderFind()
                if let query {
                    find.open(in: nil)
                    find.search(query, in: nil)
                }
                let reader = FileViewerHost(find: find)
                    .environment(model)
                    .defaultAppStorage(preferences)
                    .environment(\.colorScheme, scheme)
                    .background(Color.stage)
                let expectedCount = query.map { $0 == "tide" ? "1 of 3" : state == "no-text" ? "No searchable text" : "No results" }
                try await attach(reader, named: "reader-find-redesigned-\(state)-\(theme)", appearance: appearance, size: size,
                                 ready: { find.countText == expectedCount })
            }
        }
    }

    private func captureReaderStates(model: AppModel, preferences: UserDefaults) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let groupedPDF = directory.appending(component: "Field notes.pdf")
        let handout = directory.appending(component: "Handout.txt")
        let slides = directory.appending(component: "Coastal survey.pptx")
        let slideID = "fixture-slides-\(UUID())"
        let slideCache = model.office.cacheDirectory(for: slideID, source: slides)
        let website = try XCTUnwrap(URL(string: "https://example.itslearning.com/resource"))
        let oldRecent = model.files.recent
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            model.reader.close()
            model.files.recent = oldRecent
            preferences.removeObject(forKey: ReaderPagesSide.preferenceKey)
            try? FileManager.default.removeItem(at: directory)
            model.office.invalidate(slideID)
        }

        let document = try XCTUnwrap(PDFDocument(data: readerFindFixture(pages: 5)))
        let root = PDFOutline()
        for (page, title) in ["Overview", "Sampling locations and access", "Tidal measurements", "Results", "Notes"].enumerated() {
            let item = PDFOutline()
            item.label = title
            item.destination = PDFDestination(page: try XCTUnwrap(document.page(at: page)), at: CGPoint(x: 0, y: 680))
            root.insertChild(item, at: page)
        }
        document.outlineRoot = root
        XCTAssertTrue(document.write(to: groupedPDF))
        try Data("Coastal survey handout\n\nBring a notebook to the field session.".utf8).write(to: handout)
        try Data().write(to: slides)
        try FileManager.default.createDirectory(at: slideCache, withIntermediateDirectories: true)
        try readerFindFixture(pages: 3, landscape: true).write(to: slideCache.appending(component: slides.lastPathComponent + ".pdf"))
        XCTAssertNotNil(model.office.cachedPDF(for: slides, id: slideID))

        let pdf = ViewerItem(id: "fixture-drawer", title: "Field notes.pdf", fileURL: groupedPDF)
        let marked = ViewerItem(id: "fixture-marked-pdf", title: "Field notes.pdf", fileURL: groupedPDF)
        let account = try XCTUnwrap(model.account?.snapshots.accountDirectory)
        var markup = try ReaderMarkup(store: ReaderMarkupStore(accountDirectory: account, fileID: marked.id))
        let page = try XCTUnwrap(document.page(at: 0))
        let line = try XCTUnwrap(page.selection(for: NSRange(location: 0, length: 10))).bounds(for: page)
        try markup.add([.highlight(page: 0, lines: [line], color: .yellow),
                        .note(page: 0, at: CGPoint(x: 475, y: 505), text: "Check the second reading.")])
        let web = ViewerItem(id: "fixture-website", title: "Coastal survey field guide", fileURL: nil, websiteURL: website)
        let download = ViewerItem(id: "fixture-loading", title: "Field notes.pdf", fileURL: nil,
                                  openingID: UUID(), firstPDFPage: readerFindFixture(pages: 1))
        let original = ViewerItem(id: "fixture-original", title: "Handout.txt", fileURL: handout)
        let slideDeck = ViewerItem(id: slideID, title: "Coastal survey.pptx", fileURL: slides)
        let citedDeckURL = directory.appending(component: "Lecture slides.pdf")
        try readerFindFixture(pages: 2, landscape: true,
                              slideCitations: ["Lind (2021, p. 2)", "Dahl (2017, p. 3)"]).write(to: citedDeckURL)
        let reading = Resource(elementId: 90032, elementType: "LearningToolElement",
                               title: "Lind, 2021 — Salt Marsh Tides.pdf", courseId: 4)
        let citedDeck = ViewerItem(id: "fixture-cited-slides", title: "Lecture slides.pdf", fileURL: citedDeckURL,
                                   courseId: 4, planReadings: [reading])
        let damagedURL = directory.appending(component: "Tide tables.pdf")
        try Data("%PDF-1.7 cut short".utf8).write(to: damagedURL)
        let damagedFile = Resource(elementId: 932, elementType: "LearningToolElement", title: "Tide tables.pdf", courseId: 21)
        let damaged = ViewerItem(id: damagedFile.id, title: damagedFile.title, fileURL: damagedURL)
        let unknownURL = directory.appending(component: "Tide survey")
        try Data("synthetic".utf8).write(to: unknownURL)
        let unknown = ViewerItem(id: "fixture-unknown-type", title: "Tide survey", fileURL: unknownURL)
        let states: [(String, ViewerItem, ReaderDrawerSection?)] = [
            ("pages", pdf, .pages), ("pages-left", pdf, .pages), ("outline", pdf, .outline), ("markup", marked, nil), ("quote", pdf, nil), ("loading", download, nil),
            ("website", web, nil), ("slides", slideDeck, nil), ("quicklook", original, nil), ("newtab", .newTab(), nil),
            ("cited-slides", citedDeck, nil), ("paired-half", citedDeck, nil), ("paired-wide", citedDeck, nil),
            ("damaged", damaged, nil), ("unknown-type", unknown, nil)
        ]
        for (state, item, drawer) in states {
            preferences.set((state == "pages-left" ? ReaderPagesSide.leading : .trailing).rawValue,
                            forKey: ReaderPagesSide.preferenceKey)
            model.reader.close()
            model.reader.item = item
            if state == "paired-half" || state == "paired-wide" {
                model.reader.showCitedReading(ViewerItem(id: reading.id, title: reading.title, fileURL: groupedPDF,
                                                  startPage: 1, courseId: reading.courseId))
            }
            if state == "damaged" { model.files.recent = [RecentFile(resource: damagedFile, openedAt: .now)] }
            if state == "newtab" {
                model.files.recent = [
                    RecentFile(resource: Resource(elementId: 930, elementType: "LearningToolElement",
                                                   title: "Coastal survey field notes.pdf", courseId: 21, url: "/resource"),
                               openedAt: .now.addingTimeInterval(-3600)),
                    RecentFile(resource: Resource(elementId: 931, elementType: "LearningToolElement",
                                                   title: "Coastal survey.pptx", courseId: 21, url: "/resource"),
                               openedAt: .now.addingTimeInterval(-7200))
                ]
            }
            let width: CGFloat = state == "paired-wide" ? 1140 : 680
            let prepare: ((NSView) -> Bool)? = if state == "quote" {
                { self.selectQuote(in: $0) }
            } else {
                nil
            }
            for (theme, scheme, appearance) in [
                ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)
            ] {
                let reader = FileViewerHost(initialDrawer: drawer, initialMarkup: state == "markup")
                    .environment(model)
                    .environment(model.navigation)
                    .defaultAppStorage(preferences)
                    .environment(\.colorScheme, scheme)
                    .background(Color.stage)
                try await attach(reader, named: "reader-state-\(state)-\(theme)", appearance: appearance,
                                 size: CGSize(width: width, height: 760),
                                 prepare: prepare)
            }
        }
    }

    private func captureReaderPDFAppearance(model: AppModel, preferences: UserDefaults) async throws {
        guard filters.isEmpty || filters.contains(where: {
            "reader-pdf-appearance".contains($0) || $0.hasPrefix("reader-pdf-appearance-")
        }) else { return }
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        let fixture = try XCTUnwrap(PDFDocument(data: readerPageAppearanceFixture()))
        let heading = try XCTUnwrap(fixture.page(at: 0))
        let annotation = PDFAnnotation(bounds: CGRect(x: 38, y: 441, width: 176, height: 16),
                                       forType: .highlight, withProperties: nil)
        annotation.color = .systemYellow
        annotation.quadrilateralPoints = [
            NSValue(point: CGPoint(x: 0, y: 16)), NSValue(point: CGPoint(x: 176, y: 16)),
            NSValue(point: .zero), NSValue(point: CGPoint(x: 176, y: 0)),
        ]
        heading.addAnnotation(annotation)
        XCTAssertTrue(fixture.write(to: url))
        defer {
            model.reader.close()
            preferences.removeObject(forKey: ReaderPageAppearance.key)
            try? FileManager.default.removeItem(at: url)
        }

        for (page, state) in ["reading", "scan", "dark-slide", "coloured-slide"].enumerated() {
            for (theme, scheme, appearance) in [
                ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)
            ] {
                model.reader.close()
                model.reader.item = ViewerItem(id: "fixture-pdf-appearance", title: "Coastal survey.pdf",
                                              fileURL: url, startPage: page)
                let reader = FileViewerHost(initialDrawer: page == 0 ? .pages : nil)
                    .environment(model)
                    .environment(model.navigation)
                    .defaultAppStorage(preferences)
                    .environment(\.colorScheme, scheme)
                    .background(Color.stage)
                try await attach(reader, named: "reader-pdf-appearance-\(state)-\(theme)", appearance: appearance,
                                 size: CGSize(width: 710, height: 690),
                                 prepare: { root in
                    @MainActor func loaded(_ view: NSView) -> Bool {
                        if let pdf = view as? LaerPDFView {
                            guard pdf.document?.pageCount == fixture.pageCount,
                                  pdf.usesDarkPages == (scheme == .dark) else { return false }
                            if scheme == .dark {
                                return (pdf.document?.page(at: page) as? LaerPDFPage)?.holdsMap == true
                            }
                            return true
                        }
                        return view.subviews.contains(where: loaded)
                    }
                    return loaded(root)
                })
            }
        }
    }

    private func selectQuote(in host: NSView) -> Bool {
        func pdf(in view: NSView) -> LaerPDFView? {
            (view as? LaerPDFView) ?? view.subviews.lazy.compactMap { pdf(in: $0) }.first
        }
        guard let view = pdf(in: host), let page = view.document?.page(at: 0) else { return false }
        if view.currentSelection?.string != nil { return true }
        guard let selection = page.selection(for: NSRange(location: 0, length: 38)) else { return false }
        view.setCurrentSelection(selection, animate: false)
        return false
    }

    private func captureRedesignedSettings(model: AppModel, preferences: UserDefaults) async throws {
        var site = FixtureTransport.site
        site.title = "North Coast Institute for Marine Science, Environmental Policy, and Restoration of Coastal and Freshwater Habitats"
        let root = FileManager.default.temporaryDirectory.appending(path: "LaerSettings-\(UUID().uuidString)")
        let longAccount = AppModel(
            site: site, transport: FixtureTransport(), storageRoot: root, hostedNetwork: FixtureNetwork.session,
            courseFileFetch: FixtureFiles.fetch, restoreInjectedSession: {}
        )
        let signedOut = await AppModel.forTesting()
        await signedOut.signOut()
        await longAccount.startIsolatedSession(person: Person(
            personId: 7, fullName: "Sage Marlowe Ellington Juniper Ashford Northfield Valerian Greenwood Alder Hawthorne Fernwood"
        ))
        do {
            if filters.isEmpty || filters.contains(where: {
                "settings-redesigned-files-saved-light".contains($0) || "settings-redesigned-files-saved-dark".contains($0)
            }) {
                await longAccount.courses.refresh()
                let courseIDs = longAccount.courses.all.prefix(2).map(\.courseId)
                for (id, courseID) in zip([702, 704], courseIDs) {
                    await longAccount.files.download(Resource(elementId: id, elementType: "LearningToolElement",
                                                        title: "Field guide.pdf", courseId: courseID))
                }
                let storage = await longAccount.files.storage()
                XCTAssertEqual(storage.groups.compactMap(\.id).count, 2)
            }
            try await captureSettingsPanes(model, longAccount: longAccount, signedOut: signedOut, preferences: preferences)
        } catch {
            await longAccount.cleanupForTesting()
            await signedOut.cleanupForTesting()
            throw error
        }
        await longAccount.cleanupForTesting()
        await signedOut.cleanupForTesting()
    }

    private func captureSettingsPanes(
        _ model: AppModel, longAccount: AppModel, signedOut: AppModel, preferences: UserDefaults
    ) async throws {
        let defaults = UserDefaults.standard
        let originalArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = originalArguments
        arguments[AccountSearch.ocrPreference] = true
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        defer {
            defaults.setVolatileDomain(originalArguments, forName: UserDefaults.argumentDomain)
        }

        for (theme, scheme, appearance) in [
            ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)
        ] {
            preferences.set(theme, forKey: Appearance.key)
            func capture(
                _ state: String, _ pane: RedesignedSettingsView.Pane, height: CGFloat, using account: AppModel
            ) async throws {
                let dimensions = CGSize(width: 560, height: height)
                let view = SettingsView(initialPane: pane)
                    .environment(account)
                    .defaultAppStorage(preferences)
                    .environment(\.colorScheme, scheme)
                    .frame(width: dimensions.width, height: dimensions.height, alignment: .top)
                    .background(SettingsColors(scheme: scheme).canvas)
                try await attach(view, named: "settings-redesigned-\(state)-\(theme)", appearance: appearance, size: dimensions)
            }

            try await capture("general", .general, height: model.briefs.isAvailable ? 284 : 215, using: model)
            try await capture("files", .files, height: 240, using: model)
            try await capture("files-saved", .files, height: 330, using: longAccount)
            try await capture("search", .search, height: 450, using: model)
            try await capture("keyboard", .keyboard, height: 516, using: model)
            try await captureKeyboardStates(scheme: scheme, appearance: appearance, theme: theme, preferences: preferences)
            try await capture("account", .account, height: 267, using: model)
            try await capture("account-long", .account, height: 289, using: longAccount)
            try await capture("signed-out", .account, height: 207, using: signedOut)
        }
    }

    /// Settings ▸ Keyboard with the pointer on a row, while a shortcut is recorded, in a clash, refused as a system key, and after Keep Both.
    private func captureKeyboardStates(
        scheme: ColorScheme, appearance: NSAppearance.Name, theme: String, preferences: UserDefaults
    ) async throws {
        func capture(
            _ state: String, revealing revealed: ShortcutCommand? = nil, _ setUp: (ShortcutEditor) -> Void = { _ in }
        ) async throws {
            let editor = ShortcutEditor(store: ShortcutStore(defaults: nil))
            setUp(editor)
            let size = CGSize(width: 560, height: 480)
            let view = KeyboardShortcutsPane(editor: editor, revealing: revealed)
                .padding(Space.pageEdge)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(SettingsColors(scheme: scheme).canvas)
                .foregroundStyle(SettingsColors(scheme: scheme).ui.text)
                .font(.system(size: TypeScale.body))
                .environment(\.colorScheme, scheme)
                .defaultAppStorage(preferences)
            try await attach(view, named: "settings-redesigned-keyboard-\(state)-\(theme)", appearance: appearance, size: size)
        }
        // The pointer on a row shows that row's Clear; the other rows show none.
        try await capture("hover", revealing: .newTab)
        try await capture("recording") { $0.begin(.assignments) }
        try await capture("conflict") {
            $0.begin(.assignments)
            $0.receive(.record(ShortcutCommand.home.defaultBinding!))
        }
        try await capture("conflict-no-swap") {
            $0.begin(.closeTab)
            $0.receive(.record(ShortcutCommand.newTab.defaultBinding!))
        }
        try await capture("system") {
            $0.begin(.assignments)
            $0.receive(.record(ShortcutBinding("q", [.command])))
        }
        try await capture("shared") {
            $0.store.assign(ShortcutCommand.find.defaultBinding!, to: .newTab, resolving: .keepBoth)
        }
    }

    private func captureUpdates(preferences: UserDefaults) async throws {
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "courses/v4":
                return .json(FixtureResponses.page(#"""
                {"CourseId": 11, "Title": "Marine Ecology"},
                {"CourseId": 12, "Title": "Data Visualization"},
                {"CourseId": 13, "Title": "Climate Science"},
                {"CourseId": 14, "Title": "Scientific Writing"}
                """#, count: 4))
            case "courses/{id}/bulletins/v1":
                if request.path.contains("/11/") {
                    return .json(FixtureResponses.page(#"""
                    {"LightBulletinId": 71, "Pinned": true, "PublishedDate": "2026-12-03T08:30:00Z", "ResourcesCount": 1,
                     "PublishedBy": {"FullName": "Alex Example"},
                     "AttachedImages": [{"PreviewFileUrl": "https://example.itslearning.com/fixture-course-image.png"}],
                     "Text": "<h2>Equipment for the shoreline survey</h2><p>Meet at the <strong>north pier</strong>. The field station will supply sample bags and gloves.</p><p>Pack a notebook and a spare layer. We will compare observations back in the lab.</p>"},
                    {"LightBulletinId": 70, "PublishedDate": "2026-12-01T10:00:00Z",
                     "PublishedBy": {"FullName": "Alex Example"},
                     "Text": "<h2>Notes from the tide pool survey</h2><p>Write down one observation for each of the zones we sampled.</p><blockquote>Where did the species change most sharply?</blockquote>"}
                    """#, count: 2))
                }
                if request.path.contains("/12/") {
                    return .json(FixtureResponses.page(#"""
                    {"LightBulletinId": 83, "PublishedDate": "2026-12-03T16:30:00Z",
                     "PublishedBy": {"FullName": "Robin Example"},
                     "Text": "<h2>Bring your chart drafts</h2><p>Print one copy of each version so we can mark them up in pairs.</p><ul><li>Include the units on both axes.</li><li>Keep the original data handy.</li></ul>"}
                    """#, count: 1))
                }
                if request.path.contains("/13/") {
                    return .json(FixtureResponses.page(#"""
                    {"LightBulletinId": 92, "PublishedDate": "2026-12-03T15:00:00Z",
                     "PublishedBy": {"FullName": "Jamie Example"},
                     "Text": "<h2>Extra practice with station data</h2><p>The practice set covers temperature records from three different elevations. Bring your questions on Friday.</p><p><a href=\"https://example.itslearning.com/practice\">Read the practice set</a></p>"}
                    """#, count: 1))
                }
                return .json(FixtureResponses.page("", count: 0))
            case "courses/bulletins/{id}/elements/v1":
                return .json(FixtureResponses.page(#"""
                {"ElementId": 721, "ElementType": "LearningToolElement", "Title": "Equipment list.pdf",
                 "Url": "https://example.itslearning.com/learningtoolelement/viewlearningtoolelement.aspx?ElementId=721"}
                """#, count: 1))
            default:
                return nil
            }
        }
        try await withTestModel(transport: transport) { model in
            await model.courses.refresh()
            model.courses.starred = [11, 12, 14]
            let courses = model.courses.active
            let loader = UpdatesFeedLoader()
            await loader.load(using: model)
            let now = try Date("2026-12-03T19:00:00Z", strategy: .iso8601)
            let locale = Locale(identifier: "en_GB")
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = locale
            calendar.timeZone = .gmt
            let updater = Updater()
            for (theme, scheme, appearance) in [
                ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)
            ] {
                preferences.set(theme, forKey: Appearance.key)
                for (state, width, courseID) in [
                    ("feed", 1180.0, nil), ("half", 670.0, nil), ("filtered", 1180.0, 11),
                    ("empty", 1180.0, 14), ("menu", 1180.0, nil), ("failed", 1180.0, nil), ("failed-empty", 670.0, 14)
                ] {
                    let size = CGSize(width: width, height: 760)
                    var feed = loader.content(in: model, courseID: courseID)
                    XCTAssertEqual(feed.status, .current)
                    let expectedBulletins = switch courseID {
                    case 11: [71, 70]
                    case 14: [Int]()
                    default: [83, 71, 70]
                    }
                    XCTAssertEqual(feed.posts.map(\.bulletin.id), expectedBulletins)
                    if state == "failed" {
                        feed = UpdatesFeed(posts: feed.posts, status: .failed, failedCourses: [courses[1], courses[2]])
                    } else if state == "failed-empty" {
                        feed = UpdatesFeed(posts: [], status: .failed, failedCourses: [courses[2]])
                    }
                    let view = UpdatesFeedView(feed: feed, courses: courses, courseID: .constant(courseID),
                                               now: now, calendar: calendar, loader: loader)
                        .overlay(alignment: .topTrailing) {
                            if state == "menu" {
                                UpdatesCourseOptions(courses: courses, courseID: courseID, select: { _ in })
                                    .clipShape(.rect(cornerRadius: 12, style: .continuous))
                                    .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
                                    .padding(.top, 70)
                                    .padding(.trailing, (width - 632) / 2 + 2)
                            }
                        }
                        .environment(model)
                        .environment(model.navigation)
                        .environment(\.colorScheme, scheme)
                        .environment(\.locale, locale)
                        .frame(width: size.width, height: size.height)
                    try await attach(view, named: "updates-\(state)-\(theme)", appearance: appearance, size: size)
                }
                model.navigation.show(.updates)
                let windowSize = CGSize(width: 720, height: 760)
                let window = LaerWindowContent(model: model, updater: updater)
                    .environment(\.colorScheme, scheme)
                    .defaultAppStorage(preferences)
                    .frame(width: windowSize.width, height: windowSize.height)
                try await attach(window, named: "updates-window-\(theme)", appearance: appearance, size: windowSize)
            }
        }
    }

    /// The redesigned Messages page from hand-written conversations: made-up people, example host.
    private func captureMessages(preferences: UserDefaults) async throws {
        let now = referenceRun == nil ? Date() : Self.referenceNow
        func ago(_ days: Int, _ hour: Int, _ minute: Int) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            let day = calendar.date(byAdding: .day, value: -days, to: now) ?? now
            let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
            return date.formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false)
                .timeSeparator(.colon).timeZone(separator: .omitted))
        }
        func person(_ id: Int, _ name: String) -> String { #"{"PersonId": \#(id), "FullName": "\#(name)"}"# }
        func message(_ id: Int, _ by: Int?, _ name: String?, _ text: String?, _ at: String, file: String? = nil,
                     link: String? = nil, system: Bool = false, deleted: Bool = false, edited: Bool = false,
                     starred: Bool = false) -> String {
            var fields = [#""MessageId": \#(id)"#, #""Created": "\#(at)""#, #""CanDelete": true"#]
            if let by { fields.append(#""CreatedBy": \#(by)"#) }
            if let name { fields.append(#""CreatedByName": "\#(name)""#) }
            if let text { fields.append(#""Text": "\#(text)""#) }
            if let file { fields.append(#""AttachmentName": "\#(file)", "AttachmentUrl": "https://example.itslearning.com/file/\#(id)""#) }
            if let link { fields.append(#""LinkTitle": "\#(link)", "Link": "https://example.itslearning.com/link/\#(id)""#) }
            if system { fields.append(#""IsSystemMessage": true"#) }
            if deleted { fields.append(#""IsDeleted": true"#) }
            if edited { fields.append(#""IsEdited": true"#) }
            if starred { fields.append(#""IsStarred": true"#) }
            return "{\(fields.joined(separator: ", "))}"
        }
        let me = 1001
        let myName = "Alex Example"
        let group = [person(me, myName), person(2, "Maja Holm"), person(3, "Jonas Lind"), person(4, "Sara Ek"), person(5, "Ida Berg")]
        // The newest message can already appear from the thread preview before the transcript loads.
        let earlierText = "Change of plan for this week."
        let groupMessages = [
            message(112, 2, "Maja Holm", "We meet Thursday after the lecture instead of Wednesday. Bring §§ 3–4.", ago(0, 7, 2)),
            message(111, 2, "Maja Holm", earlierText, ago(0, 7, 1)),
            message(110, 3, "Jonas Lind", nil, ago(1, 17, 5), deleted: true),
            message(109, 3, "Jonas Lind", "The library also has it as an e-book:", ago(1, 16, 40), link: "Fairness and public rules, e-book", edited: true),
            message(108, me, myName, "I’ll bring printed copies for the two of you who asked.", ago(1, 16, 16)),
            message(107, me, myName, "That’s it, thanks Ida.", ago(1, 16, 15)),
            message(106, 5, "Ida Berg", "This one?", ago(1, 16, 10), file: "Seminar_notes_3-4.pdf"),
            message(105, 4, "Sara Ek", "Has anyone found the second reading? The link in the plan goes nowhere for me.", ago(1, 16, 2)),
            message(104, 2, "Maja Holm", "As an assignment, please. Messages are for questions.", ago(6, 10, 24), starred: true),
        ]
        // Newest first, as the site returns them.
        let threads = [
            #"{"InstantMessageThreadId": 3, "SortIndex": 950, "LastReadInstantMessageId": 300, "Participants": [\#(person(me, myName)), \#(person(5, "Ida Berg")), \#(person(3, "Jonas Lind")), \#(person(7, "Tove Bakke"))], "LastMessage": \#(message(310, 3, "Jonas Lind", nil, ago(0, 9, 20), file: "regression_output.png"))}"#,
            #"{"InstantMessageThreadId": 1, "Name": "Seminar group 3", "SortIndex": 900, "LastReadInstantMessageId": 110, "Participants": [\#(group.joined(separator: ","))], "LastMessage": \#(groupMessages[0])}"#,
            #"{"InstantMessageThreadId": 2, "SortIndex": 800, "LastReadInstantMessageId": 202, "Participants": [\#(person(me, myName)), \#(person(6, "Lars Vinter"))], "LastMessage": \#(message(202, me, myName, "Thanks. Is question 4 meant to use the fixed effects model from lecture 9, or can we choose?", ago(1, 21, 14)))}"#,
            #"{"InstantMessageThreadId": 4, "SortIndex": 700, "LastReadInstantMessageId": 402, "Participants": [\#(person(me, myName)), \#(person(8, "Nils Aronsen"))], "LastMessage": \#(message(402, 8, "Nils Aronsen", nil, ago(1, 11, 48), file: "notes_week47.docx"))}"#,
            #"{"InstantMessageThreadId": 5, "Name": "Methods workshop for the autumn cohort, evening section (online and on campus)", "SortIndex": 600, "LastReadInstantMessageId": 702, "Participants": [\#(group.joined(separator: ","))], "LastMessage": \#(message(702, 4, "Sara Ek", "Slides and recordings for all four workshop evenings are now in the shared folder. The last evening moves one week because of the holiday.", ago(4, 18, 31)))}"#,
            #"{"InstantMessageThreadId": 6, "SortIndex": 500, "LastReadInstantMessageId": 801, "Participants": [\#(person(me, myName)), \#(person(9, "Omar Haddad"))], "LastMessage": \#(message(803, 9, "Omar Haddad", nil, ago(2, 22, 41), deleted: true))}"#,
            #"{"InstantMessageThreadId": 7, "Name": "Reading circle", "SortIndex": 400, "LastReadInstantMessageId": 1002, "Participants": [\#(person(me, myName)), \#(person(5, "Ida Berg")), \#(person(7, "Tove Bakke"))], "LastMessage": \#(message(1002, nil, nil, "Jonas Lind left the conversation", ago(9, 9, 0), system: true))}"#,
            #"{"InstantMessageThreadId": 8, "SortIndex": 300, "LastReadInstantMessageId": 1101, "Participants": [\#(person(me, myName)), \#(person(7, "Tove Bakke"))], "LastMessage": \#(message(1101, 7, "Tove Bakke", nil, ago(2, 13, 15), link: "Group room 3, Thursday morning"))}"#,
        ]
        let transcript = referenceRun == nil ? groupMessages : Array(groupMessages.prefix(3))
        func transport(threads: [String], messages: [String]) -> RecordingTransport {
            specTransport { request in
                switch request.routeTemplate {
                case "instantmessages/messagethreads/v4":
                    return .json(#"{"Threads": \#(FixtureResponses.page(threads.joined(separator: ","), count: threads.count)), "HasMore": false}"#)
                case "instantmessages/messagethreads/unread/count/v1":
                    return .json(threads.isEmpty ? "0" : "2")
                case "instantmessages/messagethreads/{id}/messages/v3":
                    let items = messages.joined(separator: ",")
                    return .json(#"{"HasMore": false, "Messages": \#(FixtureResponses.page(items, count: messages.count))}"#)
                default:
                    return nil
                }
            }
        }
        let updater = Updater()
        for (state, threadList, selected, width) in [
            ("full", threads, 1 as Int?, 1440.0), ("list-only", threads, nil, 1440.0),
            ("half-list", threads, nil, 760.0), ("half-conversation", threads, 1, 760.0),
            ("draft", threads, 1, 1440.0), ("half-draft", threads, 1, 760.0),
            // An unsent new message waiting in the list while a conversation is read.
            ("waiting", threads, 1, 1440.0),
            ("empty", [], nil, 1440.0),
            // Increase Contrast and Reduce Transparency over Messages' glass list controls and composer.
            ("contrast", threads, 1, 1440.0), ("solid", threads, 1, 1440.0),
        ] where referenceRun == nil || state == "full" {
            try await withTestModel(transport: transport(threads: threadList, messages: transcript)) { model in
                await model.refreshAll()
                NewUIAccessibility.shared.increaseContrast = state == "contrast"
                NewUIAccessibility.shared.reduceTransparency = state == "solid"
                defer {
                    NewUIAccessibility.shared.increaseContrast = false
                    NewUIAccessibility.shared.reduceTransparency = false
                }
                if state == "waiting" {
                    model.drafts.newMessage.add(Recipient(recipientId: 2, label: "Maja Holm"))
                    model.drafts.newMessage.text = "Could we meet before the seminar?"
                }
                if state.hasSuffix("draft") {
                    model.drafts.setRedesignedReplyDraft("I’ll bring the printed figures.", threadId: 1)
                }
                for (theme, scheme, appearance) in [
                    ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)
                ] {
                    preferences.set(theme, forKey: Appearance.key)
                    model.navigation.show(.messages)
                    model.navigation.selectThread(selected)
                    let size = CGSize(width: width, height: 900)
                    var polls = 0
                    let window = LaerWindowContent(model: model, updater: updater)
                        .environment(\.colorScheme, scheme)
                        .defaultAppStorage(preferences)
                        .frame(width: size.width, height: size.height)
                    try await attach(window, named: "messages-\(state)-\(theme)", appearance: appearance, size: size,
                                     // The transcript scrolls to its end after its messages appear.
                                     ready: { polls += 1; return polls > 14 },
                                     prepare: { host in
                                         let texts = AccessibilityTree.texts(in: host)
                                         if selected != nil { return texts.contains(earlierText) }
                                         if threadList.isEmpty { return texts.contains("No messages") }
                                         return texts.contains { $0.contains("Seminar group 3") }
                                     })
                }
            }
        }
        guard referenceRun == nil else { return }
        let longText = (1...24).map { "Field notes, entry \($0)" }.joined(separator: "<br>")
        let newest = message(113, me, myName, longText, ago(0, 7, 3))
        _ = await RichTextCache.loadBlocks(longText, key: RichTextCache.key(for: longText))
        try await withTestModel(transport: transport(threads: threads, messages: [newest] + groupMessages)) { model in
            let thread = MessageFixture.thread(1, with: [myName, "Maja Holm"],
                last: MessageFixture.message(113, by: me, name: myName, text: longText, at: ago(0, 7, 3)))
            let size = CGSize(width: 720, height: 620)
            for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let conversation = NewConversationView(drafts: model.drafts, thread: thread, me: me, back: nil, onChange: { _ in })
                    .environment(model)
                    .environment(model.navigation)
                    .background(ScheduleSnapshotCanvas())
                    .frame(width: size.width, height: size.height)
                try await attach(conversation, named: "messages-bottom-620-\(theme)",
                                 appearance: appearance, size: size, prepare: scrollMessagesToBottom)
            }
        }
        // A conversation that opens on one long received message: nothing scrolls under the header, so it is opaque.
        let lone = message(114, 2, "Maja Holm", String(repeating: "Please read the seminar plan before Thursday. ", count: 9),
                           ago(0, 8, 0), starred: true)
        try await withTestModel(transport: transport(threads: threads, messages: [lone])) { model in
            let thread = MessageFixture.thread(2, with: [myName, "Maja Holm"],
                last: MessageFixture.message(114, by: 2, name: "Maja Holm", text: "Please read", at: ago(0, 8, 0)))
            let size = CGSize(width: 900, height: 720)
            for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let conversation = NewConversationView(drafts: model.drafts, thread: thread, me: me, back: nil, onChange: { _ in })
                    .environment(model)
                    .environment(model.navigation)
                    .background(ScheduleSnapshotCanvas())
                    .frame(width: size.width, height: size.height)
                try await attach(conversation, named: "messages-lone-\(theme)", appearance: appearance, size: size)
            }
        }
        // Beside a document at half screen, reading and with a reply under way.
        try await withTestModel(transport: transport(threads: threads, messages: groupMessages)) { model in
            await model.refreshAll()
            model.navigation.show(.messages)
            model.navigation.selectThread(1)
            let size = CGSize(width: 230, height: 760)
            for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                for draft in ["", "Can somebody send me the example text?"] {
                    model.drafts.setRedesignedReplyDraft(draft, threadId: 1)
                    let page = NewMessagesView()
                        .environment(model)
                        .environment(model.navigation)
                        .frame(width: size.width, height: size.height)
                    try await attach(page, named: "messages-narrow\(draft.isEmpty ? "" : "-draft")-\(theme)", appearance: appearance,
                                     size: size, prepare: scrollMessagesToBottom)
                }
            }
        }
        try await withTestModel(transport: transport(threads: threads, messages: groupMessages)) { model in
            for (theme, scheme, appearance) in [
                ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)
            ] {
                let size = CGSize(width: 900, height: 720)
                let tokens = NewUITokens(scheme: scheme)
                let pane = NewMessagesNewConversation(draft: NewMessageDraft(), back: nil, onClose: {}, onSent: { _, _ in })
                    .padding(24)
                    .frame(width: size.width, height: size.height)
                    .background(tokens.canvas)
                    .environment(model)
                    .environment(model.navigation)
                    .environment(\.colorScheme, scheme)
                    .defaultAppStorage(preferences)
                try await attach(pane, named: "messages-new-\(theme)", appearance: appearance, size: size)
            }
        }
    }

    private func scrollMessagesToBottom(_ view: NSView) -> Bool {
        func scrollView(in view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }
        guard let scroll = scrollView(in: view), let document = scroll.documentView else { return false }
        let clip = scroll.contentView
        let target = CGRect(origin: CGPoint(x: clip.bounds.minX, y: document.frame.maxY), size: clip.bounds.size)
        let bottom = clip.constrainBoundsRect(target).minY
        guard bottom > 0 else { return false }
        if abs(clip.bounds.minY - bottom) < 1 { return true }
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: bottom))
        scroll.reflectScrolledClipView(clip)
        return false
    }

    /// The filter bar is nearly solid: what passes under it may tint it a little, and its icons sit on its own fill.
    func testNotificationFilterBarIsDrawnOnItsFloatingSurface() async throws {
        try await withTestModel { model in
            // Without its items the list is only as wide as its spinner, and so is the bar.
            await model.refreshAll()
            let activity = NewHomeActivity()
            await activity.load(using: model)
            let size = CGSize(width: 340, height: 240)
            for (scheme, appearance) in [
                (ColorScheme.light, NSAppearance.Name.aqua), (.dark, .darkAqua)
            ] {
                for inPopover in [false, true] {
                    let tokens = NewUITokens(scheme: scheme)
                    // A backdrop no surface uses, so the bar's own fill is told apart from what is behind it.
                    let content = NewHomeNotifications(
                        activity: activity, now: Date(), inPopover: inPopover, showUpdates: {}
                    )
                    .environment(model)
                    .environment(\.colorScheme, scheme)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .background(Color(red: 1, green: 0, blue: 0))
                    let bitmap = try await renderSnapshot(content, appearance: appearance, size: size)
                    let inside = try XCTUnwrap(bitmap.colorAt(x: 260, y: inPopover ? 44 : 24)?.usingColorSpace(.sRGB))
                    let fill = try XCTUnwrap(NSColor(inPopover ? tokens.floatingPopoverFill : tokens.floatingFill).usingColorSpace(.sRGB))
                    for (channel, drawn, own) in [("red", inside.redComponent, fill.redComponent),
                                                  ("green", inside.greenComponent, fill.greenComponent),
                                                  ("blue", inside.blueComponent, fill.blueComponent)] {
                        // The fill is nine tenths of what is drawn, so the rest moves a channel by a tenth at most.
                        XCTAssertEqual(drawn, own, accuracy: 0.11, "\(channel), \(scheme), popover: \(inPopover)")
                    }
                }
            }
        }
    }

    /// Home on a full-screen 13-inch MacBook Air with a teaching day from 08:00 to a lecture ending at 18:00.
    private func captureTeachingDay(preferences: UserDefaults) async throws {
        try await withTestModel(transport: TeachingDayTransport()) { model in
            await model.refreshAll()
            model.navigation.show(.home)
            // Full screen, and a window the owner made shorter, where the card and the schedule both give up height.
            let full = NewHomeFitTests.airFullScreen
            for (name, size) in [("home-air13", full), ("home-air13-short", CGSize(width: full.width, height: 680))] {
                for (theme, scheme, appearance) in [("light", ColorScheme.light, NSAppearance.Name.aqua),
                                                    ("dark", .dark, .darkAqua)] {
                    preferences.set(theme, forKey: Appearance.key)
                    let content = MainView()
                        .environment(model).environment(model.navigation).environment(Updater())
                        .defaultAppStorage(preferences)
                        .environment(\.colorScheme, scheme)
                        .frame(width: size.width, height: size.height)
                        .background(Color.stage)
                    try await attach(content, named: "\(name)-\(theme)", appearance: appearance, size: size)
                }
            }
        }
    }

    private func captureNotifications(preferences: UserDefaults) async throws {
        let tasksFail = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            if request.routeTemplate == "tasks/v1", tasksFail.withLock({ $0 }) { return .json("{}", status: 500) }
            switch request.routeTemplate {
            case "courses/{id}/stream/v1":
                guard request.path.contains("/21/") else {
                    return .json(#"{"EntityArray": [], "Total": 0}"#)
                }
                return .json(#"""
                {"EntityArray": [
                {"NotificationId": 2101, "Text": "Lab moves to room 204", "PublishedDate": "2026-12-03T11:10:00Z", "Url": "/note/2101",
                 "LightBulletin": {"Text": "Bring your notes from the first field session. We will compare the samples before the demonstration."}},
                {"NotificationId": 2102, "Text": "New fieldwork guide", "PublishedDate": "2026-12-03T10:20:00Z",
                 "LightBulletin": {"Text": "Read the section on recording water levels."}},
                {"NotificationId": 2103, "Text": "Seminar signup opens today", "PublishedDate": "2026-12-03T09:10:00Z",
                 "LightBulletin": {"Text": "Choose a topic for next week’s seminar."}}
                ], "Total": 3}
                """#)
            case "notifications/v2":
                return .json(FixtureResponses.page(#"""
                {"NotificationId": 1, "Text": "Lab moves to room 204", "PublishedDate": "2026-12-03T11:10:00Z",
                 "IsRead": false, "Url": "/note/2101"},
                {"NotificationId": 2, "Text": "Registration opens next week", "PublishedDate": "2026-12-02T10:00:00Z",
                 "IsRead": true, "PublishedBy": {"FullName": "Robin Example"}}
                """#, count: 2))
            case "tasks/v1":
                return .json(FixtureResponses.page(#"""
                {"TaskId": 901, "Title": "Problem set 5", "LocationId": 21,
                 "ElementId": 70, "ElementType": "LearningToolElement", "Deadline": "2026-12-28T22:59:00Z",
                 "Status": "Not submitted", "Url": "/assignment/70"},
                {"TaskId": 902, "Title": "Field log 2", "LocationId": 21,
                 "ElementId": 71, "ElementType": "LearningToolElement", "Deadline": "2026-12-02T22:59:00Z",
                 "Status": "Not submitted", "Url": "/assignment/71"}
                """#, count: 2))
            case "assignments/{id}/v1":
                return .json(#"""
                {"ElementId": 70, "Title": "Problem set 5",
                 "Text": "<p>Hand in one PDF per group using the attached dataset.</p>",
                 "Files": [{"FileId": 1, "Name": "Problem set.pdf"}, {"FileId": 2, "Name": "Sampling data.csv"},
                           {"FileId": 3, "Name": "Worked example.pdf"}]}
                """#)
            case "instantmessages/messagethreads/v4":
                return .json(#"""
                {"Threads": {"EntityArray": [
                  {"InstantMessageThreadId": 300, "Name": "Fieldwork group", "SortIndex": 900, "LastReadInstantMessageId": 10,
                   "LastMessage": {"MessageId": 12, "Text": "Here is the revised sampling plan. Can everyone check their section before we meet?",
                    "CreatedBy": 2, "CreatedByName": "Sam Example", "Created": "2026-12-03T11:30:00Z",
                    "AttachmentName": "Revised sampling plan.pdf", "AttachmentUrl": "/file/11"}}
                ], "Total": 1}, "HasMore": false}
                """#)
            default: return nil
            }
        }
        try await withTestModel(transport: transport) { model in
            let firstSeen = try Date("2026-12-03T11:20:00Z", strategy: .iso8601)
            model.tasks.recordFirstSeen([901, 902], at: firstSeen)
            await model.refreshAll()
            let activity = NewHomeActivity()
            await activity.load(using: model)
            let items = activity.items(in: model)
            let message = try XCTUnwrap(items.first { $0.attachment != nil })
            // The overdue "Field log 2" shows the overdue red in the list and the popover; the expanded states
            // open the one with attachments.
            let assignment = try XCTUnwrap(items.first { $0.kind == .task && $0.title == "Problem set 5" })
            let stacks = NewHomeNotification.stacks(items)
            let assignmentStack = try XCTUnwrap(stacks.first { $0.items.contains { $0.id == assignment.id } })
            let stack = try XCTUnwrap(stacks.first { $0.items.count > 1 })
            let now = try Date("2026-12-03T12:00:00Z", strategy: .iso8601)

            for (theme, scheme, appearance) in [
                ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)
            ] {
                @MainActor func capture(_ state: String, popover: Bool = false, stateActivity: NewHomeActivity? = nil) async throws {
                    let size = CGSize(width: popover ? 340 : 328, height: popover ? 480 : 560)
                    let view = NewHomeNotifications(activity: stateActivity ?? activity, now: now, inPopover: popover, showUpdates: {})
                        .environment(model)
                        .environment(\.colorScheme, scheme)
                        .background(popover ? NewHomeBell.popoverSurface(scheme) : NewUITokens(scheme: scheme).canvas)
                        .frame(width: size.width, height: size.height, alignment: .top)
                        .background(NewUITokens(scheme: scheme).canvas)
                    try await attach(view, named: "home-notifications-\(state)-\(theme)", appearance: appearance, size: size)
                }

                try await capture("list")
                // The assignment is behind the first task in its stack. Selection alone leaves it hidden.
                activity.openStacks = [assignmentStack.id]
                activity.selectedID = assignment.id
                try await capture("expanded-attachment")
                activity.openStacks = []
                activity.selectedID = message.id
                try await capture("expanded-message-attachment")
                if filters.isEmpty || filters.contains(where: "home-notifications-attachment-reader-\(theme)".contains),
                   let attachment = message.attachment, case .message(let threadId) = message.destination {
                    _ = await model.files.openMessageAttachment(attachment, threadId: threadId, fromNotification: true)
                    XCTAssertNotNil(model.reader.item?.fileURL)
                    defer {
                        model.reader.close()
                    }
                    let reader = FileViewerHost()
                        .environment(model).defaultAppStorage(preferences).environment(\.colorScheme, scheme)
                    try await attach(reader, named: "home-notifications-attachment-reader-\(theme)", appearance: appearance,
                                     size: CGSize(width: 720, height: 650))
                }
                activity.selectedID = nil
                activity.openStacks = [stack.id]
                try await capture("stack-open")
                activity.openStacks = []
                activity.filter = .message
                try await capture("filter")
                activity.filter = nil
                activity.searchIsOpen = true
                try await capture("search")
                activity.searchIsOpen = false
                try await capture("popover", popover: true)
                activity.openStacks = [stack.id]
                try await capture("popover-stack", popover: true)
                activity.openStacks = []
                activity.settle([message.id], using: model)
                try await capture("popover-undo", popover: true)
                activity.undo(using: model)
                activity.settle(Set(items.map(\.id)), using: model)
                let empty = NewHomeActivity()
                await empty.load(using: model)
                try await capture("empty", stateActivity: empty)
                activity.undo(using: model)
                tasksFail.withLock { $0 = true }
                await model.tasks.refresh()
                try await capture("failed")
                tasksFail.withLock { $0 = false }
                await model.tasks.refresh()
            }
        }
    }

    private func captureScreens(model: AppModel, preferences: UserDefaults) async throws {
        let course = try XCTUnwrap(model.courses.all.first { $0.courseId == 21 })
        let courseId = course.courseId
        await model.content.loadPlans(courseId: courseId)
        await model.content.loadTopics(courseId: courseId)
        await model.content.loadFolder(courseId: courseId, folderId: nil)
        await model.content.loadUpdates(courseId: courseId)
        let folder = AppModel.folderKey(courseId: courseId, folderId: nil)
        let files = try XCTUnwrap(model.content.resources[folder])
        XCTAssertFalse(files.isEmpty)
        await model.content.loadActivePlans()
        let priorBriefs = model.briefs.isEnabled
        var fixtureBriefs: [GeneratedBrief] = []
        for lecture in model.content.upcomingLectures(limit: 24) {
            fixtureBriefs.append(GeneratedBrief(
                planId: lecture.plan.id, courseId: lecture.course.id, lectureTitle: lecture.plan.name,
                sourceKey: "snapshot", readingTitles: ["Lab guide", "Workshop notes"], language: "en",
                generatedAt: Date(), summary: "The readings compare how cells release energy from sugars. Review what happens before and after the reaction, then explain which parts of the process are shared.",
                keyQuestions: ["How can the products of the reaction be measured?"],
                concepts: [BriefConcept(term: "Catalyst", definition: "A substance that increases a reaction’s rate.")]
            ))
        }
        defer { model.briefs.isEnabled = priorBriefs }

        let navigation = model.navigation
        let updater = Updater()
        let readerFile = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("pdf")
        let page = NSView(frame: CGRect(x: 0, y: 0, width: 360, height: 480))
        let pageTitle = NSTextField(labelWithString: "Field notes")
        pageTitle.frame.origin = CGPoint(x: 32, y: 400)
        page.addSubview(pageTitle)
        try page.dataWithPDF(inside: page.bounds).write(to: readerFile)
        defer { try? FileManager.default.removeItem(at: readerFile) }
        let themes: [(String, ColorScheme, NSAppearance.Name)] = [
            ("light", .light, .aqua), ("dark", .dark, .darkAqua),
        ]
        for (theme, scheme, appearance) in themes {
            model.briefs.isEnabled = false
            preferences.set(theme, forKey: Appearance.key)
            func capture(
                _ name: String, _ view: some View, at captureSize: CGSize? = nil, ready: (() -> Bool)? = nil,
                prepare: ((NSView) -> Bool)? = nil
            ) async throws {
                let captureSize = captureSize ?? size
                let content = view
                    .environment(model)
                    .environment(navigation)
                    .environment(updater)
                    .defaultAppStorage(preferences)
                    .environment(\.colorScheme, scheme)
                    .frame(width: captureSize.width, height: captureSize.height)
                    .background(Color.stage)
                try await attach(content, named: "\(name)-\(theme)", appearance: appearance, size: captureSize,
                                 ready: ready, prepare: prepare)
            }

            let availableUpdate = Updater()
            availableUpdate.found(
                version: "2.0", notes: "- Find readings in Search.\n- Keep the reader beside Calendar.", format: "markdown"
            ) { _ in }
            try await capture(
                "app-update-available", UpdateProgressView().environment(availableUpdate),
                at: CGSize(width: 344, height: 165)
            )
            try await capture(
                "app-update-current", UpdateProgressView(), at: CGSize(width: 344, height: 112)
            )

            // The strip's feature chips: off, on, and on but locked (briefs already on), full and icon-only.
            struct ChipStates: View {
                @State var off = false
                @State var on = true
                var body: some View {
                    HStack(spacing: 6) {
                        StripFeatureChip(feature: .fetchAhead, isOn: $off, compact: false)
                        StripFeatureChip(feature: .briefs, isOn: $on, compact: false)
                        StripFeatureChip(feature: .briefs, isOn: $on, compact: false).disabled(true)
                        StripFeatureChip(feature: .fetchAhead, isOn: $off, compact: true)
                        StripFeatureChip(feature: .briefs, isOn: $on, compact: true)
                    }
                    .padding(5)
                    .floatingSurface(in: Capsule())
                    .padding(24)
                }
            }
            try await capture("onboarding-welcome-3-chips", ChipStates(), at: CGSize(width: 620, height: 90))

            navigation.show(.home)
            // Each welcome version over the fixture Home, as a new user sees it.
            for moment in Onboarding.allMoments {
                model.onboarding.show(moment, isPreview: true)
                try await capture("onboarding-\(moment.slug)", ZStack {
                    MainView().modifier(OnboardingBackdrop())
                    OnboardingLayer(suspended: false)
                })
            }
            model.onboarding.finish()
            for brief in fixtureBriefs where model.briefs.generated[brief.planId] == nil {
                await model.briefs.record(brief)
            }
            model.briefs.isEnabled = true
            try await capture("home-redesigned", MainView(), at: CGSize(width: 1440, height: 900))
            // The same Home under Increase Contrast, then under Reduce Transparency.
            let accessibility = NewUIAccessibility.shared
            do {
                let previous = accessibility.increaseContrast
                defer { accessibility.increaseContrast = previous }
                accessibility.increaseContrast = true
                try await capture("home-redesigned-contrast", MainView(), at: CGSize(width: 1440, height: 900))
            }
            do {
                let previous = accessibility.reduceTransparency
                defer { accessibility.reduceTransparency = previous }
                accessibility.reduceTransparency = true
                try await capture("home-redesigned-solid", MainView(), at: CGSize(width: 1440, height: 900))
            }
            // The source list with a course open on one of its tabs: the tree guide, the indent and the selected tab.
            let openCourse = try XCTUnwrap(model.courses.active.first)
            navigation.expandedCourses.insert(openCourse.courseId)
            navigation.show(.course(openCourse.courseId), tab: .plans)
            try await capture("sidebar-course-open", MainView(), at: CGSize(width: 1440, height: 900))
            navigation.expandedCourses.remove(openCourse.courseId)
            navigation.show(.home)
            try await capture("home-redesigned-default", LaerWindowContent(model: model, updater: updater))
            try await capture("home-redesigned-half", LaerWindowContent(model: model, updater: updater),
                              at: CGSize(width: 760, height: 900))
            model.reader.item = ViewerItem(id: "fixture-reading", title: "Field notes.pdf", fileURL: readerFile)
            try await capture("home-redesigned-reader", LaerWindowContent(model: model, updater: updater),
                              at: CGSize(width: 1440, height: 900))
            try await capture("home-redesigned-half-reader", LaerWindowContent(model: model, updater: updater),
                              at: CGSize(width: 760, height: 900))
            model.setSessionNoticeForTesting("Your session has ended.")
            try await capture("home-redesigned-half-reader-session", LaerWindowContent(model: model, updater: updater),
                              at: CGSize(width: 760, height: 900))
            model.setSessionNoticeForTesting(nil)
            model.reader.close()
            navigation.show(.course(9001))
            try await capture("missing-course", MainView())
            navigation.show(.home)
            let activity = NewHomeActivity()
            await activity.load(using: model)
            let notification = try XCTUnwrap(activity.items(in: model).first { $0.kind == .message })
            activity.select(notification, using: model)
            try await capture("home-redesigned-detail", NewHomeView(activity: activity, showUpdates: {}),
                              at: CGSize(width: 1180, height: 840))
            try await captureLectureCards(model: model) { name, view, size, expand in
                // Press the disclosure in the mounted card so the open image includes its scroll position.
                var pressed = false
                let reveal: (NSView) -> Bool = { host in
                    func scroller(_ view: NSView) -> NSScrollView? {
                        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scroller($0) }.first
                    }
                    if !pressed {
                        guard let button = AccessibilityTree.first(in: host, where: {
                            $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0)?.hasPrefix("Brief") == true
                        }) else { return false }
                        pressed = button.accessibilityPerformPress?() == true
                        return false
                    }
                    return (scroller(host)?.contentView.bounds.minY ?? 0) > 0
                }
                try await capture(name, view, at: size, prepare: expand ? reveal : nil)
            }
            for (name, width, events) in [
                ("home-week-wide", 720.0, Self.scheduleEvents),
                ("home-week-half", 620.0, Self.scheduleEvents),
                ("home-week-short-events", 460.0, Self.scheduleEvents + Self.shortScheduleEvents),
                ("home-week-long-names", 720.0, Self.longNameEvents),
                ("home-week-empty", 720.0, []),
            ] {
                let canvas = CGSize(width: width, height: 240)
                try await capture(name, scheduleSnapshot(events: events, width: canvas.width, height: canvas.height),
                                  at: canvas)
            }
            // Over a saved week, and with nothing saved.
            for (name, events) in [("home-week-failed", Self.scheduleEvents), ("home-week-failed-empty", [])] {
                try await capture(name, scheduleSnapshot(events: events, width: 720, height: 300, failure: "The request timed out."),
                                  at: CGSize(width: 720, height: 300))
            }
            let monthBoundary = Self.scheduleDate(30, 10)
            let monthBoundaryEvents = [
                Self.event(1, "Marine Ecology", 102, monthBoundary,
                           monthBoundary.addingTimeInterval(7200), room: "Lab 210")
            ]
            // A locale with longer weekday and month words and a 24-hour clock, at the width beside the reader.
            try await capture("home-week-locale-narrow", scheduleSnapshot(
                events: Self.scheduleEvents + Self.shortScheduleEvents, width: 460, height: 240,
                locale: Locale(identifier: "nb_NO")
            ), at: CGSize(width: 460, height: 240))
            // The narrow column's day list at its narrowest: a day, a first load, a failed read, an empty day and
            // no data with the controls gone; in a locale with long names, on the day the same height.
            try await capture("home-companion-agenda", companionAgendaStates(width: 250, locale: Locale(identifier: "fi_FI")),
                              at: CGSize(width: 250, height: 5 * 190))
            for (name, width) in [("home-week-two-months", 720.0), ("home-week-two-months-narrow", 460.0)] {
                let canvas = CGSize(width: width, height: 240)
                try await capture(name, scheduleSnapshot(events: monthBoundaryEvents, width: width,
                                                         height: canvas.height, now: monthBoundary), at: canvas)
            }
            await model.briefs.setEnabled(false)

            navigation.show(.calendar)
            // Each shell capture mounts a new window with its own history.
            navigation.resetWindow()
            try await capture("calendar-redesigned-week", MainView(), at: CGSize(width: 1440, height: 900))
            try await capture("calendar-redesigned-half", MainView(), at: CGSize(width: 760, height: 860))
            // The smallest window: a narrowed weekend's all-day chips fall back to their marker, never "St…".
            try await capture("calendar-redesigned-minimum", MainView(), at: CGSize(width: 640, height: 520))
            let calendarNow = Date()
            let week = WeekSchedule.defaultWeek(now: calendarNow)
            let day = Calendar.current.date(byAdding: .day, value: 1, to: week) ?? week
            try await capture(
                "calendar-redesigned-day",
                NewCalendarView(position: .constant(.init(mode: .day, date: day)), fixedNow: calendarNow),
                at: CGSize(width: 1180, height: 860)
            )
            // The month loads one week at a time. Both widths need the complete schedule.
            let month = NewCalendarPosition(mode: .month, date: day)
            let monthRequests = month.weeks(now: calendarNow, calendar: .current).map {
                ScheduleWeeks.Request(weekContaining: $0, model: model, calendar: .current)
            }
            // The widest window names each lecture beside its time.
            for (name, width, height) in [("calendar-redesigned-month", 1180.0, 860.0),
                                          ("calendar-redesigned-month-wide", 1440.0, 900.0),
                                          ("calendar-redesigned-month-half", 710.0, 860.0)] {
                try await capture(
                    name, NewCalendarView(position: .constant(month), fixedNow: calendarNow),
                    at: CGSize(width: width, height: height),
                    ready: { monthRequests.allSatisfy { model.scheduleWeeks.week($0, on: .redesignedCalendar).hasResult } }
                )
            }

            // Go > Assignments is separate from a single assignment.
            navigation.show(.upcoming)
            await model.tasks.load()
            try await capture("assignments-list", MainView(), at: CGSize(width: 1180, height: 760))
            // On a wide window the rows run to the right edge like the Course lists, with the date beside the title.
            try await capture("assignments-list-wide", MainView(), at: CGSize(width: 1440, height: 900))
            try await capture("assignments-list-minimum", MainView(), at: CGSize(width: 640, height: 650))
            // Every screen shares Home's 640 pt minimum, also with a file open beside it.
            model.reader.item = ViewerItem(id: "fixture-reading", title: "Field notes.pdf", fileURL: readerFile)
            try await capture("assignments-list-minimum-reader", LaerWindowContent(model: model, updater: updater),
                              at: CGSize(width: 640, height: 650))
            navigation.show(.calendar)
            try await capture("calendar-redesigned-minimum-reader", LaerWindowContent(model: model, updater: updater),
                              at: CGSize(width: 640, height: 520))
            model.reader.close()

            try await capture("course-rich-text", PageScroll {
                RichTextView(html: """
                    <h2>Field survey</h2>
                    <p>Compare the totals from the four sampling sites.</p>
                    <img src="/fixture-course-image.png" alt="Bar chart comparing four sampling sites">
                    <p>Use the chart to explain the differences between sites.</p>
                    """)
                    .frame(maxWidth: Size.readingMax, alignment: .leading)
            })

            try await capture(
                "assignment-closed-draft",
                AssignmentView(elementId: 70, title: "Field notes", draft: retainedAssignmentDraft()) {}
            )

            navigation.show(.home)
            model.files.recent = files.filter { $0.title.hasSuffix(".pdf") }.map { RecentFile(resource: $0, openedAt: Date()) }
            model.reader.openNewTab()
            model.reader.isFull = true
            navigation.resetWindow()
            try await capture("new-tab", MainView())
            if let tab = model.reader.tabs.first(where: \.isNewTab) { model.reader.closeTab(tab) }
            model.reader.isFull = false

            // A query that matches several kinds shows the best match, the sections and their subtitles.
            await model.waitForSearchReadyForTesting()
            var query = SearchReturnState(
                text: "Biology", scope: .everywhere, kind: nil, fileType: nil, selectedID: nil, visibleCount: 60,
                localHits: [], onlineHits: [], onlineSummary: nil, expandedDocuments: []
            )
            // Seeded, as the redesigned palette's captures are, so the picture never races the debounced lookup.
            query.localHits = await model.search.find("Biology", scope: .everywhere, kinds: [], fileExtension: nil)

            // Seed matching states through the fixture index before hosting them, so image capture
            // does not race the palette's initial debounced lookup.
            func state(_ text: String, scope: SearchSession.Scope = .everywhere, kind: SearchKind? = nil) -> SearchReturnState {
                SearchReturnState(
                    text: text, scope: scope, kind: kind, fileType: nil, selectedID: nil, visibleCount: 60,
                    localHits: [], onlineHits: [], onlineSummary: nil, expandedDocuments: []
                )
            }
            var scoped = state("Biology", scope: .course(21))
            scoped.localHits = await model.search.find("Biology", scope: .course(21), kinds: [], fileExtension: nil)
            var fileResults = state("Biology", kind: .material)
            fileResults.localHits = await model.search.find("Biology", scope: .everywhere, kinds: [.material], fileExtension: nil)
            let half = CGSize(width: 760, height: 900)
            try await capture("palette-redesigned-empty", MainView().overlay { CommandPalette(restoring: nil) },
                              at: CGSize(width: 1440, height: 900))
            try await capture("palette-redesigned-results", MainView().overlay { CommandPalette(restoring: query) },
                              at: CGSize(width: 1440, height: 900))
            try await capture("palette-redesigned-course", MainView().overlay { CommandPalette(restoring: scoped) },
                              at: CGSize(width: 1440, height: 900))
            try await capture("palette-redesigned-files", MainView().overlay { CommandPalette(restoring: fileResults) },
                              at: CGSize(width: 1440, height: 900))
            // The empty state needs the real debounced lookup to finish after the view mounts.
            var missPolls = 0
            try await capture("palette-redesigned-none", MainView().overlay {
                CommandPalette(restoring: state("Zzyzx", scope: .course(21)))
            }, at: CGSize(width: 1440, height: 900), ready: {
                missPolls += 1
                return missPolls > 4 && !model.search.isIndexing
            })
            var online = state("Reading", scope: .course(21), kind: .material)
            online.onlineOverride = true
            online.onlineHits = [SearchHit(id: "fixture-online-reading", kind: .material, title: "Reading list.pdf",
                                           detail: "Biology B / Week 47", courseId: 21)]
            try await capture("palette-redesigned-online", MainView().overlay { CommandPalette(restoring: online) },
                              at: half)
            // A saved PDF and a slide hit, including an excerpt from recognised text.
            let markerPDF = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: markerPDF) }
            try FileManager.default.copyItem(at: readerFile, to: markerPDF)
            let downloads = try XCTUnwrap(model.account?.files.store)
            let pdf = try await downloads.commit(stagedFile: markerPDF, resourceKey: "doc-pdf",
                                                 suggestedName: "Lecture notes.pdf", contentType: "application/pdf", at: .now)
            model.files.saved[pdf.id] = pdf
            func page(_ number: Int, _ excerpt: String, ext: String, title: String, recognised: Bool = false) -> SearchHit {
                var hit = SearchHit(id: "doc-\(ext)-\(number)", kind: .material, title: title,
                                    detail: "Biology B / Week 47", courseId: 21, fileExtension: ext,
                                    date: Date(timeIntervalSince1970: 1_730_000_000))
                hit.document = SearchDocumentPosition(resourceKey: "doc-\(ext)", version: ext == "pdf" ? pdf.relativePath : "v1",
                                                      page: number, recognizedText: recognised)
                hit.excerpt = excerpt
                hit.matchedText = "enzyme"
                return hit
            }
            var excerpts = state("enzyme", kind: .material)
            excerpts.localHits = [
                page(3, "…the enzyme binds its substrate at the active site, lowering the activation energy…",
                     ext: "pdf", title: "Lecture notes.pdf", recognised: true),
                page(4, "…each enzyme works best at one temperature and acidity…", ext: "pdf", title: "Lecture notes.pdf"),
                page(12, "Enzyme activity: reaction rate against temperature", ext: "pptx", title: "Slides.pptx"),
            ]
            try await capture("palette-redesigned-excerpts", MainView().overlay { CommandPalette(restoring: excerpts) },
                              at: CGSize(width: 1440, height: 900))
            try await capture("palette-redesigned-half",MainView().overlay { CommandPalette(restoring: query) }, at: half)
            var overflow = state("Reading", kind: .material)
            overflow.localHits = (1...24).map { number in
                SearchHit(id: "fixture-reading-\(number)", kind: .material, title: "Reading \(number).pdf",
                          detail: "Biology B / Week \(number)", courseId: 21)
            }
            try await capture("palette-redesigned-overflow", MainView().overlay { CommandPalette(restoring: overflow) },
                              at: half)
            overflow.selectedID = overflow.localHits.last?.id
            try await capture("palette-redesigned-end", MainView().overlay { CommandPalette(restoring: overflow) },
                              at: half)
        }

        await model.signOut()
        XCTAssertEqual(model.authState, .signingIn)
        for (theme, scheme, appearance) in themes {
            preferences.set(theme, forKey: Appearance.key)
            try await attach(
                RootView()
                    .environment(model)
                    .defaultAppStorage(preferences)
                    .environment(\.colorScheme, scheme)
                    .frame(width: size.width, height: size.height),
                named: "sign-in-\(theme)", appearance: appearance, size: size
            )
            try await captureSignInStates(theme: theme, scheme: scheme, appearance: appearance)
        }
    }

    private func captureSignInStates(theme: String, scheme: ColorScheme, appearance: NSAppearance.Name) async throws {
        let host = URL(string: "https://example.itslearning.com")!
        let primary = Site(shortName: "example", title: "Example College", baseURL: host, customerId: 1)
        let long = Site(shortName: "institute", title: "Example Institute of Environmental Science and Applied Geology",
                        baseURL: host, customerId: 2)
        let sites = [primary, long, Site(shortName: "academy", title: "Example Academy",
                                        baseURL: host, customerId: 3)]

        func capture(_ state: String, _ stage: SignInOverlay.Stage, query: String = "", lookupFails: Bool = false,
                     at captureSize: CGSize? = nil) async throws {
            let captureSize = captureSize ?? CGSize(width: 1440, height: 880)
            var search = NewSignInSearch()
            search.edit(query)
            if lookupFails, let request = search.startLookup() { _ = search.finishLookup(request, result: .failure(.unavailable)) }
            try await attach(
                SignInOverlay(search: .constant(search), stage: stage)
                    .environment(\.colorScheme, scheme)
                    .frame(width: captureSize.width, height: captureSize.height),
                named: "signin-v2-\(state)-\(theme)", appearance: appearance, size: captureSize
            )
        }

        let directory = SignInOverlay.Stage.search(directory: .available, sites: sites)
        let punctuated = Site(shortName: "field", title: "St.Example Academy", baseURL: host, customerId: 4)
        try await capture(
            "punctuated", .search(directory: .available, sites: [punctuated]), query: "St.Example"
        )
        try await capture("loading", .search(directory: .loading, sites: []))
        try await capture("idle", directory)
        try await capture("typing", directory, query: "Ex")
        try await capture("pasted", directory, query: "https://example.itslearning.com/home")
        try await capture("no-match", directory, query: "Fieldwork")
        try await capture("chosen", .chosen(primary, notice: nil))
        try await capture("long", .chosen(long, notice: nil))
        try await capture("waiting", .waiting(primary, canCancel: true))
        try await capture("verifying", .waiting(primary, canCancel: false))
        try await capture("signed-in", .signedIn(primary))
        try await capture("failed", .chosen(primary, notice: "Sign-in couldn’t be completed. Try again."))
        try await capture("expired", .chosen(primary, notice: "Your session has ended."))
        try await capture("offline", .search(directory: .unavailable, sites: []))
        try await capture("half", directory, at: CGSize(width: 760, height: 820))
        try await capture("half-results", directory, query: "Ex", at: CGSize(width: 760, height: 560))
        try await capture("half-lookup-failed", directory, query: "Ex", lookupFails: true, at: CGSize(width: 760, height: 560))
    }

    private func captureCalendarDetails() async throws {
        try await withTestModel(transport: CalendarDetailsFixture.transport()) { model in
            await model.courses.refresh()
            await model.content.loadPlans(courseId: CalendarDetailsFixture.courseID)
            let event = try XCTUnwrap(CalendarDetailsFixture.block(room: "Lab 204"))
            XCTAssertEqual(NewCalendarEventPresentation(event, model: model).plan?.id, CalendarDetailsFixture.planID)
            let size = CGSize(width: 330, height: 408)
            for (theme, scheme, appearance) in [
                ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)
            ] {
                let content = NewCalendarInspector(
                    event: event, task: nil, now: event.start.addingTimeInterval(-1980), findTask: { _ in },
                    showsEventActions: true, maxHeight: 384
                )
                .frame(width: 306)
                .padding(12)
                .background(NewHomeBell.popoverSurface(scheme))
                .environment(model)
                .environment(model.navigation)
                .environment(\.calendar, CalendarDetailsFixture.calendar)
                .environment(\.locale, CalendarDetailsFixture.locale)
                .environment(\.colorScheme, scheme)
                try await attach(content, named: "calendar-event-popover-\(theme)", appearance: appearance, size: size)
                for (name, exam) in [("unset", nil), ("set", event.start.addingTimeInterval(9 * 24 * 3600))] as [(String, Date?)] {
                    let popover = NewHomeDeskDatePopover(course: Course(courseId: 12, title: "Marine Ecology"), exam: exam, now: event.start) { _ in }
                        .background(NewHomeBell.popoverSurface(scheme))
                        .environment(\.calendar, CalendarDetailsFixture.calendar)
                        .environment(\.locale, CalendarDetailsFixture.locale)
                        .environment(\.colorScheme, scheme)
                    try await attach(popover, named: "exam-date-popover-\(name)-\(theme)", appearance: appearance,
                                     size: CGSize(width: 200, height: 340))
                }
                var personal = CalendarEvent(eventId: 8, title: "Dentist", fromDate: event.start,
                                             toDate: event.start.addingTimeInterval(3600))
                personal.eventType = "Personal"
                let personalBlock = try XCTUnwrap(WeekSchedule.days(
                    events: [personal], weekContaining: event.start, calendar: CalendarDetailsFixture.calendar
                ).flatMap(\.blocks).first)
                let inspector = NewCalendarInspector(
                    event: personalBlock, task: nil, now: event.start.addingTimeInterval(-1980), findTask: { _ in }
                )
                .frame(width: 306, height: 200)
                .padding(12)
                .background(NewUITokens(scheme: scheme).canvas)
                .environment(model)
                .environment(model.navigation)
                .environment(\.calendar, CalendarDetailsFixture.calendar)
                .environment(\.locale, CalendarDetailsFixture.locale)
                .environment(\.colorScheme, scheme)
                try await attach(inspector, named: "calendar-personal-inspector-\(theme)", appearance: appearance,
                                 size: CGSize(width: 330, height: 224))
            }
        }
    }

    private func captureLectureCards(
        model: AppModel, capture: (String, LectureCardSnapshot, CGSize?, Bool) async throws -> Void
    ) async throws {
        let start = try Date("2026-03-10T10:15:00Z", strategy: .iso8601)
        let end = start.addingTimeInterval(2 * 3600)
        let upcoming = start.addingTimeInterval(-33 * 60)
        let event = CalendarEvent(eventId: 7, fromDate: start, toDate: end, courseId: 6)
        let success = CollectionState(lastSuccess: upcoming)
        let decoder = JSONDecoder()
        let plan = try decoder.decode(PlanPreview.self, from: Data("""
            {
                "id": 607,
                "title": "Lecture 6: Life at the shoreline — tides, wetlands and estuaries",
                "displayDescription": "How does the changing tide affect the plants, fish and birds that share a shoreline? Compare two estuaries and consider what would happen if the tide stopped reaching their marshes. Bring one example from a coast you know.",
                "elements": [
                    {"id": 1, "title": "ME slides lecture 6.pptx"},
                    {"id": 2, "title": "Field methods in tidal marshes ch. 4.pdf"},
                    {"id": 3, "title": "Wetlands_and_the_changing_tide.pdf", "isHomework": true},
                    {"id": 4, "title": "Seminar group material", "isFolder": true}
                ]
            }
            """.utf8))
        var writingPlan = plan
        writingPlan.planId = 608
        var longPlan = plan
        longPlan.name = "Lecture 6: Life at the shoreline — the plants and animals of wetlands across the changing seasons, their adaptation to tides, and what the return of migratory birds tells us about salt marsh restoration"
        longPlan.elements?[2].title = "Wetlands_and_the_changing_tide_Comparative_methods_for_monitoring_shoreline_plants_estuary_water_quality_and_migratory_bird_habitats_extended_edition_with_notes_and_discussion_questions_for_the_restoration_workshop_Appendix_A.pdf"
        // itslearning sends a two-line title with a trailing newline; it must not leave an empty line under it.
        let twoLinePlan = try decoder.decode(PlanPreview.self, from: Data("""
            {"id": 609, "title": "Session 6 (Tides):\\nLife at the shoreline, tides and estuaries\\n", "elements": [{"id": 1, "title": "ME slides lecture 6.pptx"}]}
            """.utf8))
        let twoLine = NewHomeLecture(courseTitle: "Marine Ecology", courseId: 6, plan: twoLinePlan, event: event, room: "204")
        // A long description must show whole, with a stray run of blank lines tidied; the card scrolls to its files.
        let paragraph = "How does the changing tide affect the plants, fish and birds that share a shoreline? Compare two estuaries and consider what would happen if the tide stopped reaching their marshes."
        let longDescription = (1...4).map { "Part \($0). \(paragraph)" }.joined(separator: "<br><br><br><br>")
        var longDescriptionPlan = plan
        longDescriptionPlan.planId = 610
        longDescriptionPlan.planDescription = "<p>\(longDescription)</p><p></p>"
        let longDescriptionLecture = NewHomeLecture(
            courseTitle: "Marine Ecology", courseId: 6, plan: longDescriptionPlan, event: event, room: "204"
        )
        let lecture = NewHomeLecture(courseTitle: "Marine Ecology", courseId: 6, plan: plan, event: event, room: "204")
        let long = NewHomeLecture(
            courseTitle: "Marine Ecology and the Conservation of Coastal Wetlands and Estuaries",
            courseId: 6, plan: longPlan, event: event, room: "North Research Building, Laboratory 204"
        )
        let writing = NewHomeLecture(courseTitle: lecture.courseTitle, courseId: 6, plan: writingPlan, event: event, room: "204")
        model.briefs.setWorking(writingPlan.id)
        defer { model.briefs.setWorking(nil) }
        await model.briefs.record(GeneratedBrief(
            planId: plan.id, courseId: 6, lectureTitle: plan.name,
            sourceKey: "snapshot", readingTitles: ["Field methods in tidal marshes", "Wetlands and the changing tide"],
            language: "en", generatedAt: upcoming,
            summary: "Both readings track how estuaries change with the tide. The first traces the different plant communities found along the shore, from the salt-tolerant grasses to the trees beyond the tide line. The second follows the same area over several seasons. Read together, they show how water, sediment and vegetation shape each other, and how restoring a tidal channel can change all three.",
            keyQuestions: ["What would you measure first after a channel is restored?", "How does the season affect your observations?"],
            concepts: [
                BriefConcept(term: "Estuary", definition: "The part of a river where freshwater and seawater meet."),
                BriefConcept(term: "Salt marsh", definition: "A coastal wetland flooded and drained by the tide."),
                BriefConcept(term: "Tidal range", definition: "The difference in height between low and high tide."),
                BriefConcept(term: "Sediment", definition: "Loose particles that settle as water slows down.")
            ]
        ))
        let cases: [(name: String, lecture: NewHomeLecture?, now: Date, expanded: Bool)] = [
            ("brief-closed", lecture, upcoming, false),
            ("brief-open", lecture, upcoming, true),
            ("writing", writing, upcoming, false),
            ("no-brief", lecture, upcoming, false),
            ("under-way", lecture, start, false),
            ("long-title", long, upcoming, false),
            ("two-line-title", twoLine, upcoming, false),
            ("long-description", longDescriptionLecture, upcoming, false),
            ("no-lecture", nil, upcoming, false),
        ]
        for (widthLabel, width) in [("wide", 812.0), ("half", 742.0)] {
            for item in cases {
                model.briefs.isEnabled = item.name != "no-brief"
                let card = NewHomeLectureCard(
                    lecture: item.lecture, now: item.now, empty: (success, "No upcoming lectures")
                )
                try await capture("home-lecture-\(item.name)-\(widthLabel)", LectureCardSnapshot(card: card, width: width),
                                  CGSize(width: width, height: item.expanded ? 820 : 660), item.expanded)
            }
        }
    }

    private struct LectureCardSnapshot: View {
        let card: NewHomeLectureCard
        let width: CGFloat
        @Environment(\.colorScheme) private var scheme

        private var calendar: Calendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            return calendar
        }

        var body: some View {
            VStack(alignment: .leading, spacing: NewUITokens.spacing) {
                card
                if card.lecture == nil {
                    let start = WeekSchedule.defaultWeek(now: card.now, calendar: calendar)
                    let days = WeekSchedule.days(events: [], weekContaining: start, calendar: calendar)
                    let week = ScheduleWeek(start: start, days: days, state: card.empty.state, hasResult: true)
                    NewHomeSchedule(
                        week: week, scale: NewHomeScheduleScale(days: days, calendar: calendar),
                        now: card.now, selected: nil, width: width - 48, availableHeight: 400,
                        todayScroll: 0, select: { _ in }
                    )
                }
            }
            .environment(\.calendar, calendar)
            .environment(\.locale, Locale(identifier: "en_US"))
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(NewUITokens(scheme: scheme).canvas)
        }
    }

    private static let scheduleLocale = Locale(identifier: "en_US")

    private static var scheduleCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = scheduleLocale
        calendar.timeZone = .gmt
        calendar.firstWeekday = 2
        return calendar
    }

    private static func scheduleDate(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        scheduleCalendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
    }

    private static func event(
        _ id: Int, _ title: String, _ course: Int, _ start: Date, _ end: Date, room: String
    ) -> CalendarEvent {
        var event = CalendarEvent(eventId: id, title: title, fromDate: start, toDate: end, courseId: course)
        event.locationTitle = room
        return event
    }

    private static var scheduleEvents: [CalendarEvent] {
        [
            event(1, "Marine Ecology", 102, scheduleDate(9, 8, 15), scheduleDate(9, 10), room: "Lab 210"),
            event(2, "Design Methods", 103, scheduleDate(10, 9), scheduleDate(10, 10, 45), room: "Studio 24"),
            event(3, "Applied Mathematics", 100, scheduleDate(11, 10, 15), scheduleDate(11, 12, 30), room: "North Research Building 314"),
            event(4, "Public Policy", 101, scheduleDate(12, 9), scheduleDate(12, 11), room: "Seminar 12"),
            event(5, "Design Methods", 103, scheduleDate(13, 11), scheduleDate(13, 12, 30), room: "Studio 24"),
        ]
    }

    /// Names too long for their blocks, on one line and on two.
    private static var longNameEvents: [CalendarEvent] {
        [
            event(1, "Principles and Practice of Ecology", 102, scheduleDate(9, 8, 15), scheduleDate(9, 9, 45), room: "Lab 210"),
            event(2, "Comparative Coastal Ecology and Management", 103, scheduleDate(10, 9), scheduleDate(10, 12), room: "Studio 24"),
            event(3, "Principles and Practice of Ecology", 102, scheduleDate(11, 10, 15), scheduleDate(11, 11, 15), room: "Lab 210"),
            event(4, "Electroencephalography", 101, scheduleDate(12, 9), scheduleDate(12, 10, 15), room: "Seminar 12"),
            event(5, "Design Methods", 104, scheduleDate(13, 10), scheduleDate(13, 13), room: "Studio 24"),
        ]
    }

    private static var shortScheduleEvents: [CalendarEvent] {
        [
            event(6, "Music Theory", 104, scheduleDate(11, 10, 30), scheduleDate(11, 10, 40), room: "Studio 105"),
            event(7, "Marine Ecology", 102, scheduleDate(13, 10, 30), scheduleDate(13, 11, 40), room: "North Research Building 210"),
        ]
    }

    private func scheduleSnapshot(
        events: [CalendarEvent], width: CGFloat, height: CGFloat, now: Date = scheduleDate(11, 10, 38),
        locale: Locale = scheduleLocale, failure: String? = nil
    ) -> some View {
        var calendar = Self.scheduleCalendar
        calendar.locale = locale
        let days = WeekSchedule.days(events: events, weekContaining: now, calendar: calendar)
        let week = ScheduleWeek(start: ScheduleWeek.start(of: now, calendar: calendar), days: days,
                                state: failure.map { CollectionState(phase: .failed($0)) } ?? CollectionState(lastSuccess: now),
                                hasResult: failure == nil || !events.isEmpty)
        return NewHomeSchedule(
            week: week, scale: NewHomeScheduleScale(days: days, calendar: calendar),
            now: now, selected: days.flatMap(\.blocks).first { $0.event.eventId == 3 },
            width: width, availableHeight: height - 20, todayScroll: 0, select: { _ in },
            weekControls: .init(previous: {}, today: {}, next: {}), retry: {}
        )
        .frame(width: width, height: height, alignment: .topLeading)
        .background { ScheduleSnapshotCanvas() }
        .environment(\.calendar, calendar)
        .environment(\.locale, locale)
    }

    private func companionAgendaStates(width: CGFloat, locale: Locale) -> some View {
        var calendar = Self.scheduleCalendar
        calendar.locale = locale
        let now = Self.scheduleDate(11, 10, 38)
        let day = calendar.startOfDay(for: now)
        let blocks = WeekSchedule.days(events: Self.scheduleEvents, weekContaining: now, calendar: calendar)
            .first { calendar.isDate($0.date, inSameDayAs: day) }?.blocks ?? []
        let loaded = CollectionState(lastSuccess: now)
        func agenda(_ blocks: [ScheduleBlock], _ state: CollectionState, result: Bool = true, controls: Bool = true) -> some View {
            NewHomeCompanionAgenda(
                day: day, blocks: blocks, state: state, hasResult: result, showsControls: controls, isToday: false,
                selectedID: nil, now: now, select: { _ in }, controls: .init(previous: {}, today: {}, next: {}), retry: {}
            )
            .frame(width: width, height: 190, alignment: .top)
        }
        return VStack(spacing: 0) {
            agenda(blocks, loaded)
            agenda([], CollectionState(phase: .loading), result: false)
            agenda([], CollectionState(phase: .failed("The request timed out."), lastSuccess: now))
            agenda([], loaded)
            agenda([], CollectionState(), result: false, controls: false)
        }
        .frame(width: width, height: 5 * 190, alignment: .topLeading)
        .background { ScheduleSnapshotCanvas() }
        .environment(\.calendar, calendar)
        .environment(\.locale, locale)
    }

    private struct ScheduleSnapshotCanvas: View {
        @Environment(\.colorScheme) var scheme
        var body: some View { NewUITokens(scheme: scheme).canvas }
    }

    private func captureCalendarLayouts() async throws {
        let fixture = CalendarDetailsFixture.self
        let date = fixture.start
        let calendar = fixture.calendar
        let themes: [(String, ColorScheme, NSAppearance.Name)] = [
            ("light", .light, .aqua), ("dark", .dark, .darkAqua)
        ]
        try await withTestModel(transport: fixture.transport()) { model in
            await model.courses.refresh()
            await model.content.loadPlans(courseId: fixture.courseID)
            for mode in NewCalendarMode.allCases {
                let position = NewCalendarPosition(mode: mode, date: date, selection: .event(7))
                let requests = position.weeks(now: date, calendar: calendar).map {
                    ScheduleWeeks.Request(weekContaining: $0, model: model, calendar: calendar)
                }
                await model.scheduleWeeks.loadCalendar(requests, using: model)
                for (widthLabel, width) in [("wide", 1180.0), ("half", 710.0)] {
                    let size = CGSize(width: width, height: 760)
                    for (theme, scheme, appearance) in themes {
                        let view = NewCalendarView(position: .constant(position), fixedNow: date)
                            .environment(model)
                            .environment(model.navigation)
                            .environment(\.calendar, calendar)
                            .environment(\.locale, fixture.locale)
                            .environment(\.colorScheme, scheme)
                            .frame(width: size.width, height: size.height)
                        try await attach(view, named: "calendar-layout-\(mode.rawValue)-\(widthLabel)-\(theme)",
                                         appearance: appearance, size: size)
                    }
                }
            }
        }
    }

    private func attach(
        _ content: some View, named name: String, appearance: NSAppearance.Name, size: CGSize,
        ready: (() -> Bool)? = nil, prepare: ((NSView) -> Bool)? = nil
    ) async throws {
        if referenceRun != nil {
            guard Self.referenceNames.contains(name) else { return }
        } else {
            offered.append(name.lowercased())
            guard filters.isEmpty || filters.contains(where: name.lowercased().contains) else { return }
        }
        captured += 1
        let isReference = referenceRun != nil
        let view = content
            .transformEnvironment(\.calendar) { if isReference { $0 = Self.scheduleCalendar } }
            .transformEnvironment(\.locale) { if isReference { $0 = Self.scheduleLocale } }
            .transformEnvironment(\.timeZone) { if isReference { $0 = .gmt } }
        if !hovers.isEmpty { return try await attachHovers(view, named: name, appearance: appearance, size: size, ready: ready, prepare: prepare) }
        let bitmap = try await renderSnapshot(view, appearance: appearance, size: size, ready: ready, prepare: prepare)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]), name)
        if referenceRun == .verify {
            let bundle = Bundle(for: ScreenSnapshotTests.self)
            let directory = try XCTUnwrap(bundle.url(forResource: "ScreenReferences", withExtension: nil))
            let image = try XCTUnwrap(NSImage(data: png), name)
            if let failure = verifySnapshot(
                of: image, as: .image(precision: 0.995, perceptualPrecision: 0.97),
                named: name, record: .never, snapshotDirectory: directory.path, testName: "reference"
            ) {
                XCTFail(failure)
            }
        }
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Instead of the screen, a picture round each control in `LAER_SNAPSHOTS_HOVER` with the pointer on it.
    private func attachHovers(
        _ view: some View, named name: String, appearance: NSAppearance.Name, size: CGSize,
        ready: (() -> Bool)?, prepare: ((NSView) -> Bool)?
    ) async throws {
        _ = try await renderSnapshot(view, appearance: appearance, size: size, ready: ready, prepare: prepare) { [hovers] host in
            for (index, hover) in hovers.enumerated() {
                guard let place = Self.point(at: hover, in: host) else { continue }
                // The hover itself, and what it brings in. Entered once more, as SwiftUI looks for the real pointer meanwhile.
                try await host.layOut(2)
                _ = Self.point(at: hover, in: host)
                host.layoutSubtreeIfNeeded()
                let around = place.insetBy(dx: -48, dy: -32).intersection(host.bounds).integral
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: around))
                host.cacheDisplay(in: around, to: bitmap)
                let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                               uniformTypeIdentifier: "public.png")
                attachment.name = "\(name)-hover-\(index + 1)"
                attachment.lifetime = .keepAlways
                self.add(attachment)
            }
        }
    }

    /// Moves the pointer onto the first control whose identifier or name holds `text` and returns its place from the top left.
    private static func point(at text: String, in host: NSView) -> CGRect? {
        guard let window = host.window else { return nil }
        func place(of element: AnyObject) -> CGRect { element.accessibilityFrame.map { window.convertFromScreen($0()) } ?? .zero }
        guard let element = AccessibilityTree.first(in: host, where: { element in
            [element.accessibilityIdentifier?(), AccessibilityTree.label(of: element), AccessibilityTree.title(of: element)]
                .contains { $0?.localizedCaseInsensitiveContains(text) == true } && host.bounds.contains(place(of: element).insetBy(dx: 1, dy: 1))
                && !place(of: element).isEmpty
        }) else { return nil }
        let place = place(of: element)
        host.enterPointer(at: CGPoint(x: place.midX, y: place.midY))
        return CGRect(x: place.minX, y: host.bounds.height - place.maxY, width: place.width, height: place.height)
    }
}

@MainActor
private func renderSnapshot(
    _ content: some View, appearance: NSAppearance.Name, size: CGSize, ready: (() -> Bool)? = nil,
    prepare: ((NSView) -> Bool)? = nil, settled: ((NSView) async throws -> Void)? = nil
) async throws -> NSBitmapImageRep {
    let bounds = CGRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
    window.appearance = NSAppearance(named: appearance)
    let host = NSHostingView(rootView: content.transaction {
        $0.disablesAnimations = true
        $0.animation = nil
    })
    window.contentView = host
    window.setContentSize(size)
    defer { window.contentView = nil }

    // Layout mounts SwiftUI and starts its fixture-backed .tasks. Let those updates settle before drawing.
    // Every screen drew identically after 50 ms; 100 ms keeps a margin. Drawing is the slower part, and
    // drawing extra frames to detect a settled picture changes the output, so the wait stays fixed.
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    if ready != nil || prepare != nil {
        let isReady = { (ready?() ?? true) && (prepare?(host) ?? true) }
        for _ in 0..<20 where !isReady() {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(isReady(), "Snapshot state did not settle")
    }
    try await settled?(host)
    host.layoutSubtreeIfNeeded()
    XCTAssertFalse(window.isVisible)
    XCTAssertFalse(window.isKeyWindow)

    let bitmap = try XCTUnwrap(NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    bitmap.size = size
    host.cacheDisplay(in: bounds, to: bitmap)
    return bitmap
}
