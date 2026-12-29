import XCTest

/// Thin smoke checks wired strictly by stable accessibility identifiers.
/// Behavioral and state coverage lives in `LaerMacTests` and `LaerCoreTests`.
/// Each launch sets its window size: a window otherwise comes back at the size the last run left, and a narrow one folds
/// the sidebar.
@MainActor
final class LaerSmokeUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testFirstRunAsksForInstitution() {
        let app = XCUIApplication()
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-LaerUITestReset", "YES"]
        app.launch()
        XCTAssertTrue(app.textFields["redesigned-institution-search"].waitForExistence(timeout: 10))
    }

    func testHomeScheduleOpensEachLecturesOwnPlan() {
        let nodes = launchScheduledLectureFixtures().descendants(matching: .any)

        let monday = lecture(room: 71, in: nodes)
        XCTAssertTrue(monday.waitForExistence(timeout: 10), "Monday lecture should appear")
        XCTAssertTrue(monday.label.contains("Monday lecture · Room 71"), "The event names the kind and room (\(monday.label))")
        for (room, plan, day) in [(71, 611, "Monday"), (72, 612, "Thursday")] {
            let event = lecture(room: room, in: nodes)
            XCTAssertTrue(event.waitForExistence(timeout: 10), "\(day) lecture should appear")
            event.click()
            // The lecture card's title opens the plan.
            openPlan(plan, with: nodes["Open plan: \(day) plan"].firstMatch, named: day, in: nodes)
            nodes["topbar.back"].firstMatch.click()
        }
    }

    func testCalendarOpensTheLecturesOwnPlan() {
        let app = launchScheduledLectureFixtures()
        let nodes = app.descendants(matching: .any)
        let calendar = nodes["rail.calendar"].firstMatch
        XCTAssertTrue(calendar.waitForExistence(timeout: 10))
        calendar.click()
        XCTAssertTrue(nodes["screen.calendar"].firstMatch.waitForExistence(timeout: 5))
        let event = lecture(room: 72, in: nodes)
        XCTAssertTrue(event.waitForExistence(timeout: 10), "Thursday lecture should appear")
        event.click()
        openPlan(612, with: app.popovers.buttons["Open plan"].firstMatch, named: "Thursday", in: nodes)
    }

    /// Decision 0018: Back from a search result reopens the palette with the same query, tab and results.
    func testBackFromASearchResultReopensThePalette() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES",
            "-LaerUITestReset", "YES",
            "-LaerFixtureMode", "YES",
            "-LaerUITestWindowSize", "1180x760",
        ]
        app.launch()
        let nodes = app.descendants(matching: .any)
        XCTAssertTrue(nodes["sidebar.course.12"].firstMatch.waitForExistence(timeout: 15))

        app.typeKey("k", modifierFlags: .command)
        let field = app.textFields["Search"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "search field")
        field.typeText("Course two")
        let result = nodes["search.result.course-12"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10), "result before opening")
        result.click()
        XCTAssertTrue(nodes["course.plan.601"].firstMatch.waitForExistence(timeout: 10), "course opened")
        XCTAssertFalse(nodes["palette"].firstMatch.exists)

        XCTAssertTrue(nodes["topbar.back"].firstMatch.isEnabled, "Back enabled")
        nodes["topbar.back"].firstMatch.click()
        XCTAssertTrue(nodes["palette"].firstMatch.waitForExistence(timeout: 5), "palette after Back")
        XCTAssertEqual(app.textFields["Search"].firstMatch.value as? String, "Course two")
        XCTAssertTrue(nodes["search.result.course-12"].firstMatch.waitForExistence(timeout: 5), "result after Back")
        XCTAssertTrue(nodes["search.tab.all"].firstMatch.isSelected, "All tab")
    }

    func testBackKeepsTheOpenedSearchRowInView() throws {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES",
            "-LaerUITestReset", "YES",
            "-LaerFixtureMode", "YES",
            "-LaerUITestWindowSize", "1180x760",
            "-LaerFixtureStress", "YES",
        ]
        app.launch()
        let nodes = app.descendants(matching: .any)
        XCTAssertTrue(nodes["sidebar.course.12"].firstMatch.waitForExistence(timeout: 15))

        app.typeKey("k", modifierFlags: .command)
        let field = app.textFields["Search"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        nodes["search.tab.message"].firstMatch.click()
        field.typeText("Conversation")
        let palette = nodes["palette"].firstMatch
        let results = palette.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "search.result.thread-"))
        XCTAssertTrue(results.firstMatch.waitForExistence(timeout: 10), "Fixture conversations should be indexed")
        let firstID = results.firstMatch.identifier
        for _ in 0..<12 { app.typeKey(.downArrow, modifierFlags: []) }
        let selected = try XCTUnwrap(results.allElementsBoundByIndex.first(where: \.isSelected))
        let selectedID = selected.identifier
        XCTAssertNotEqual(selectedID, firstID, "Arrow keys should reach a later row")
        XCTAssertTrue(selected.isHittable, "The later row should be in view before opening")

        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(nodes["screen.messages"].firstMatch.waitForExistence(timeout: 5))
        nodes["topbar.back"].firstMatch.click()
        XCTAssertTrue(palette.waitForExistence(timeout: 5))
        let restored = results[selectedID]
        XCTAssertTrue(restored.wait(for: \.isHittable, toEqual: true, timeout: 5), "Back should scroll the opened row into view")
        XCTAssertTrue(restored.isSelected, "Back should select the opened row")
    }

    private func launchScheduledLectureFixtures() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES",
            "-LaerUITestReset", "YES",
            "-LaerFixtureMode", "YES",
            "-LaerFixtureScheduledLectures", "YES",
            "-LaerUITestWindowSize", "1180x760",
            // Hosted CI displays are 1024pt wide; the narrowest sidebar leaves Home's schedule the most room.
            "-sidebarWidth", "180",
        ]
        app.launch()
        return app
    }

    /// Schedule events have no identifier of their own: their label ends with the room and the time.
    private func lecture(room: Int, in nodes: XCUIElementQuery) -> XCUIElement {
        nodes.matching(NSPredicate(format: "label CONTAINS %@", " · Room \(room) · ")).firstMatch
    }

    private func openPlan(_ planId: Int, with opener: XCUIElement, named day: String, in nodes: XCUIElementQuery) {
        XCTAssertTrue(opener.waitForExistence(timeout: 5), "\(day) lecture should offer its plan")
        opener.click()
        XCTAssertTrue(nodes["course.plan.\(planId)"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(nodes["course.plan.\(planId)"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 5),
                      "\(day) lecture should open on its own plan")
        // The two lectures are too far apart for one window: a list that opened anywhere else would show the other, or neither.
        XCTAssertFalse(nodes["course.plan.\(planId == 611 ? 612 : 611)"].firstMatch.isHittable)
    }

    func testRefreshedPageAttachmentCanPlayIndependently() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES",
            "-LaerUITestReset", "YES",
            "-LaerFixtureMode", "YES",
            "-LaerUITestWindowSize", "1180x760",
            "-LaerFixturePageMediaRefresh", "YES",
            "-AppleLocale", "en_US",
            "-AppleLanguages", "(en)",
        ]
        app.launch()
        let nodes = app.descendants(matching: .any)
        let course = nodes["sidebar.course.12"].firstMatch
        XCTAssertTrue(course.waitForExistence(timeout: 15))
        course.click()
        let files = nodes["tab.Files"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        files.click()
        let page = nodes["course.file.LearningToolElement-703"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        page.click()

        let play = nodes["course-media.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertTrue(play.label.contains("First clip.mp4"))
        play.click()
        XCTAssertTrue(play.waitForNonExistence(timeout: 5))
        let player = nodes["course-media.player"].firstMatch
        func loadedClip(_ duration: String) -> XCUIElement {
            player.staticTexts.matching(NSPredicate(format: "label == %@ AND value == %@", "duration", duration)).firstMatch
        }
        let first = loadedClip("00:02")
        XCTAssertTrue(first.waitForExistence(timeout: 10), "The two-second clip should load in the player")

        app.typeKey("r", modifierFlags: .command)
        let updatedHeader = nodes.matching(identifier: "material.page.header")
            .matching(NSPredicate(format: "value == %@", "Second page")).firstMatch
        XCTAssertTrue(updatedHeader.waitForExistence(timeout: 10), "The revised page arrived")
        XCTAssertTrue(play.waitForExistence(timeout: 5), "The new attachment offers its own Play button")
        XCTAssertTrue(play.label.contains("Second clip.mp4"))
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))
        play.click()
        XCTAssertTrue(loadedClip("00:04").waitForExistence(timeout: 10), "The four-second clip should load in the player")
        let advanced = player.staticTexts.matching(NSPredicate(
            format: "label == %@ AND value MATCHES %@", "elapsed time", "00:0[1-4]"
        )).firstMatch
        XCTAssertTrue(advanced.waitForExistence(timeout: 10), "The second clip's playback time should advance")
    }

    func testNotificationSwitchPreservesAssignmentDrafts() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES",
            "-LaerUITestReset", "YES",
            "-LaerFixtureMode", "YES",
            "-LaerUITestWindowSize", "1180x760",
            "-LaerFixtureAssignmentDrafts", "YES",
        ]
        app.launch()
        let nodes = app.descendants(matching: .any)
        XCTAssertTrue(nodes["sidebar.course.12"].firstMatch.waitForExistence(timeout: 15))
        openAssignments(in: app)

        let bell = nodes["topbar.notifications"].firstMatch
        let text = nodes["Answer text"].firstMatch
        func openAssignment(_ title: String, element: Int) {
            bell.click()
            let row = app.popovers.buttons[title].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            // The bell keeps the row opened last time open.
            if !row.isSelected { row.click() }
            let open = app.popovers.buttons["Open"].firstMatch
            XCTAssertTrue(open.waitForExistence(timeout: 5))
            open.click()
            XCTAssertTrue(nodes["assignment.header.\(element)"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(text.waitForExistence(timeout: 5))
        }

        let first = nodes["assignment.task.801"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        first.click()
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.click()
        text.typeText("First draft")
        XCTAssertEqual(text.value as? String, "First draft")

        openAssignment("Second assignment", element: 71)
        XCTAssertNotEqual(text.value as? String, "First draft")
        text.click()
        text.typeText("Second draft")

        openAssignment("First assignment", element: 70)
        XCTAssertEqual(text.value as? String, "First draft")
        openAssignment("Second assignment", element: 71)
        XCTAssertEqual(text.value as? String, "Second draft")
    }

    func testCoreShellAndReaderSmoke() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES",
            "-LaerUITestReset", "YES",
            "-LaerFixtureMode", "YES",
            "-LaerUITestWindowSize", "1180x760",
        ]
        app.launch()

        let nodes = app.descendants(matching: .any)

        let activeCourse = nodes["sidebar.course.12"].firstMatch
        XCTAssertTrue(activeCourse.waitForExistence(timeout: 15))

        let sidebarToggle = nodes["topbar.sidebar"].firstMatch
        XCTAssertTrue(sidebarToggle.waitForExistence(timeout: 5))
        sidebarToggle.click()
        XCTAssertTrue(nodes["rail.course.12"].firstMatch.waitForExistence(timeout: 5))
        sidebarToggle.click()
        XCTAssertTrue(activeCourse.waitForExistence(timeout: 5))

        activeCourse.click()
        XCTAssertTrue(nodes["course.plan.601"].firstMatch.waitForExistence(timeout: 10))

        for (control, destination) in [
            ("tab.Updates", "course.updates.filter.all"),
            ("tab.Files", "course.folder.Folder-701"),
            ("rail.messages", "screen.messages"),
            ("rail.calendar", "screen.calendar"),
        ] {
            let button = nodes[control].firstMatch
            XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 5), control)
            button.click()
            XCTAssertTrue(nodes[destination].firstMatch.waitForExistence(timeout: 5), destination)
        }
        openAssignments(in: app)

        app.typeKey("k", modifierFlags: .command)
        let palette = nodes["palette"].firstMatch
        XCTAssertTrue(palette.waitForExistence(timeout: 5))
        palette.textFields["Search"].firstMatch.click()
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(palette.waitForNonExistence(timeout: 5), "Escape closes the palette before sidebar navigation")

        activeCourse.click()
        let filesTab = nodes["tab.Files"].firstMatch
        XCTAssertTrue(filesTab.wait(for: \.isHittable, toEqual: true, timeout: 5), "Files tab after reopening the course")
        if !filesTab.isSelected { filesTab.click() }
        let folder = nodes["course.folder.Folder-701"].firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        folder.click()
        let reading = nodes["course.file.LearningToolElement-704"].firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 10))
        reading.click()
        XCTAssertTrue(nodes["viewer.pdf"].firstMatch.waitForExistence(timeout: 10))
    }

    /// Assignments has no place in the sidebar; the Go menu opens it.
    private func openAssignments(in app: XCUIApplication) {
        app.menuBars.menuBarItems["Go"].click()
        app.menuBars.menuItems["Assignments"].firstMatch.click()
        XCTAssertTrue(app.descendants(matching: .any)["screen.assignments"].firstMatch.waitForExistence(timeout: 5))
    }
}
