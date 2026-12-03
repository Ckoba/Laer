import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Vision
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

@MainActor
final class AssignmentRecoveryTests: XCTestCase {
    func testClosedAssignmentKeepsRetainedDraftReadable() async throws {
        let transport = closedAssignmentTransport()
        try await withTestModel(transport: transport) { model in
            let draft = retainedAssignmentDraft()
            let prior = try JSONDecoder().decode(Assignment.self, from: Data(#"{"ElementId":70,"IsActive":true}"#.utf8))
            let snapshots = try XCTUnwrap(model.snapshots)
            let collection = SnapshotCollection.assignment(elementId: 70)
            try await snapshots.save([prior], collection: collection.key, coverage: .complete, checkpoint: nil, at: Date())
            let content = AssignmentView(elementId: 70, title: "Field notes", draft: draft) {}
                .environment(model)
                .environment(model.navigation)
                .background(Color.stage)
            let bitmap = try await renderSnapshot(content, appearance: .aqua, size: CGSize(width: 720, height: 520))
            let image = try XCTUnwrap(bitmap.cgImage)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: image).perform([request])
            let labels = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            XCTAssertTrue(labels.contains { $0.contains("open for submissions") }, labels.joined(separator: " / "))
            XCTAssertTrue(labels.contains("Retained draft text"), labels.joined(separator: " / "))
            XCTAssertTrue(labels.contains { $0.contains("Field-notes.txt") }, labels.joined(separator: " / "))
            XCTAssertTrue(labels.contains { $0.contains("Save Copy") }, labels.joined(separator: " / "))
            XCTAssertFalse(labels.contains("Submit"))
            XCTAssertTrue(transport.writes.isEmpty)
        }
    }
}

@MainActor
final class ScreenSnapshotTests: XCTestCase {
    private let size = CGSize(width: 1180, height: 760)
    private let narrowCourseSize = CGSize(width: 360, height: 560)

    func testScreens() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LAER_SNAPSHOTS"] == "1", "Run with just snapshots")

        let standard = UserDefaults.standard
        let originalArguments = standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = originalArguments
        arguments["LaerFixtureMode"] = true
        arguments["LaerFixtureShowcase"] = true
        arguments["LaerUITestReset"] = false
        arguments["examPlanAddress"] = ""
        arguments["studyLinks"] = try JSONEncoder().encode([StudyLink]())
        arguments["LaerIndexArchivedCourses"] = false
        arguments[AppModel.fetchesAheadKey] = false
        arguments[AppModel.searchOCRPreference] = false
        standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let suite = "LaerSnapshots-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previousAppearance = NSApp.appearance
        defer {
            standard.setVolatileDomain(originalArguments, forName: UserDefaults.argumentDomain)
            preferences.removePersistentDomain(forName: suite)
            NSApp.appearance = previousAppearance
        }

        let model = await AppModel.forTesting(transport: closedAssignmentTransport())
        do {
            await model.refreshAll()
            await model.waitForSearchReadyForTesting()
            try await captureScreens(model: model, preferences: preferences)
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    private func captureScreens(model: AppModel, preferences: UserDefaults) async throws {
        let course = try XCTUnwrap(model.courses.first { $0.courseId == 21 })
        let courseId = course.courseId
        await model.loadPlans(courseId: courseId)
        let plan = try XCTUnwrap(model.plans[courseId]?.first { $0.planId == 211 })
        await model.loadTopics(courseId: courseId)
        await model.loadFolder(courseId: courseId, folderId: nil)
        await model.loadUpdates(courseId: courseId)
        let folder = AppModel.folderKey(courseId: courseId, folderId: nil)
        let files = try XCTUnwrap(model.resources[folder])
        XCTAssertFalse(files.isEmpty)

        let navigation = model.navigation
        let updater = Updater()
        let themes: [(String, ColorScheme, NSAppearance.Name)] = [
            ("light", .light, .aqua), ("dark", .dark, .darkAqua),
        ]
        let defaults = UserDefaults.standard
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)

        func setScheduleSize(_ size: HomeTileSize) throws {
            var layout = HomeLayout.standard
            let index = try XCTUnwrap(layout.items.firstIndex { $0.block == .schedule })
            var schedule = layout.items.remove(at: index)
            schedule.size = size
            // Keep the Schedule tile above the fold even when it spans the whole grid.
            layout.items.insert(schedule, at: 0)
            arguments["homeLayout.fixture"] = try JSONEncoder().encode(layout)
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        }

        for (theme, scheme, appearance) in themes {
            preferences.set(theme, forKey: Appearance.key)
            func capture(_ name: String, _ view: some View, at captureSize: CGSize? = nil) async throws {
                let captureSize = captureSize ?? size
                let content = view
                    .environment(model)
                    .environment(navigation)
                    .environment(updater)
                    .defaultAppStorage(preferences)
                    .environment(\.colorScheme, scheme)
                    .frame(width: captureSize.width, height: captureSize.height)
                    .background(Color.stage)
                try await attach(content, named: "\(name)-\(theme)", appearance: appearance, size: captureSize)
            }

            navigation.show(.home)
            try setScheduleSize(.s1x1)
            try await capture("home-schedule-collapsed", MainView())
            try setScheduleSize(.s4x2)
            try await capture("home-schedule-expanded", MainView())
            // The same tiles out of and in edit mode, with an empty row between them: editing
            // draws outlines around the tiles without moving any of them.
            func arranged(_ block: HomeBlock, _ size: HomeTileSize, _ column: Int, _ row: Int) -> HomeLayout.Item {
                var item = HomeLayout.Item(block: block, size: size)
                item.positions["4"] = HomeGridCell(column: column, row: row)
                return item
            }
            let arrangement = HomeLayout(items: [
                arranged(.due, .s2x1, 0, 0), arranged(.schedule, .s2x1, 2, 0),
                arranged(.plans, .s2x2, 0, 2), arranged(.messages, .s2x1, 2, 2), arranged(.updates, .s2x1, 2, 3),
            ])
            try await capture("home-arrange", HomeView(layout: arrangement))
            try await capture("home-arrange-edit", HomeView(layout: arrangement, isEditing: true))

            navigation.show(.calendar)
            // Each shell capture mounts a new window with its own history.
            navigation.resetWindow()
            try await capture("calendar-week", MainView())

            navigation.show(.course(courseId), tab: .plans)
            preferences.set(true, forKey: PlansView.showsTopicsKey)
            try await capture("course-plans-topics", CourseDetailView(course: course))
            preferences.set(false, forKey: PlansView.showsTopicsKey)
            try await capture("course-plans-list", CourseDetailView(course: course))
            navigation.open(plan, courseId: courseId)
            try await capture("course-single-plan", CourseDetailView(course: course))
            try await capture("course-single-plan-narrow", CourseDetailView(course: course), at: narrowCourseSize)
            navigation.selectCourseTab(.materials, courseId: courseId)
            try await capture("course-files", CourseDetailView(course: course))
            navigation.selectCourseTab(.updates, courseId: courseId)
            try await capture("course-updates", CourseDetailView(course: course))
            try await capture("course-rich-text", PageScroll {
                RichTextView(html: """
                    <h2>Field survey</h2>
                    <p>Compare the totals from the four sampling sites.</p>
                    <img src="/fixture-course-image.png" alt="Bar chart comparing four sampling sites">
                    <p>Use the chart to explain the differences between sites.</p>
                    """)
                    .readingWidth()
            })

            try await capture(
                "assignment-closed-draft",
                AssignmentView(elementId: 70, title: "Field notes", draft: retainedAssignmentDraft()) {}
            )

            navigation.openThread(300)
            try await capture("messages-thread", MessagesView())

            navigation.show(.home)
            model.recentFiles = files.filter { $0.title.hasSuffix(".pdf") }.map { RecentFile(resource: $0, openedAt: Date()) }
            model.openNewTab()
            model.viewerIsFull = true
            navigation.resetWindow()
            try await capture("new-tab", MainView())
            model.closeNewTab()
            model.viewerIsFull = false

            try await capture("settings", SettingsView())
            try await capture("command-palette", MainView().overlay { CommandPalette(restoring: nil) })
            // A query that matches several kinds shows the best match, the sections and their subtitles.
            await model.waitForSearchReadyForTesting()
            let query = SearchReturnState(
                text: "Biology", scope: .everywhere, kind: nil, fileType: nil, selectedID: nil, visibleCount: 60,
                localHits: [], onlineHits: [], onlineSummary: nil, expandedDocuments: []
            )
            try await capture("command-palette-results", MainView().overlay { CommandPalette(restoring: query) })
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
        }
    }

    private func attach(
        _ content: some View, named name: String, appearance: NSAppearance.Name, size: CGSize
    ) async throws {
        let bitmap = try await renderSnapshot(content, appearance: appearance, size: size)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]), name)
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

@MainActor
private func renderSnapshot(
    _ content: some View, appearance: NSAppearance.Name, size: CGSize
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
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(300))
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
