import XCTest

/// Thin smoke checks wired strictly by stable accessibility identifiers.
/// Behavioral and state coverage lives in `LaerMacTests` and `LaerCoreTests`.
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

        openLecture(71, expecting: 611, named: "Monday", in: nodes)
        nodes["topbar.back"].firstMatch.click()
        openLecture(72, expecting: 612, named: "Thursday", in: nodes)
    }

    func testExpandedHomeScheduleIsCompact() {
        let app = launchScheduledLectureFixtures()
        let nodes = app.descendants(matching: .any)

        XCTAssertTrue(nodes["calendar.event.71"].firstMatch.waitForExistence(timeout: 10), "Monday lecture should appear")
        let scheduleCard = nodes["home.tile.schedule"].firstMatch
        XCTAssertTrue(scheduleCard.waitForExistence(timeout: 5), "Expanded Schedule card should exist")
        let nextHeading = nodes["home.heading.plans"].firstMatch
        XCTAssertTrue(nextHeading.waitForExistence(timeout: 5), "Next lectures heading should exist")

        let window = app.windows.firstMatch
        XCTAssertTrue(window.exists)
        // The 0.1.62 week strip measured ~99pt for one lecture a day; the full hour grid measured 475pt.
        // 140pt leaves room for the kind-and-room line and nothing like the grid.
        XCTAssertLessThanOrEqual(
            scheduleCard.frame.height, 140,
            "Expanded Schedule card should stay compact (was \(Int(scheduleCard.frame.height))pt)"
        )
        XCTAssertTrue(nextHeading.isHittable, "Next lectures heading should be visible without scrolling")
        XCTAssertLessThanOrEqual(
            nextHeading.frame.maxY, window.frame.maxY,
            "Next lectures heading should sit inside the 760pt window without scrolling"
        )
    }

    /// Owner: "calendar, in schedulecard hometab doesnt show room number, it also doesnt show if
    /// excercise or lecture".
    func testHomeScheduleShowsKindAndRoom() {
        let nodes = launchScheduledLectureFixtures().descendants(matching: .any)
        let monday = nodes["calendar.event.71"].firstMatch
        XCTAssertTrue(monday.waitForExistence(timeout: 10), "Monday lecture should appear")
        XCTAssertTrue(
            monday.label.contains("Monday lecture · Room 71"),
            "Home Schedule block should show the event kind and room (label: \(monday.label))"
        )
    }

    func testCalendarOpensTheLecturesOwnPlan() {
        let nodes = launchScheduledLectureFixtures().descendants(matching: .any)
        let calendar = nodes["rail.calendar"].firstMatch
        XCTAssertTrue(calendar.waitForExistence(timeout: 10))
        calendar.click()
        XCTAssertTrue(nodes["screen.calendar"].firstMatch.waitForExistence(timeout: 5))
        openLecture(72, expecting: 612, named: "Thursday", in: nodes)
    }

    /// Decision 0018: Back from a search result reopens the palette with the same query, tab and results.
    func testBackFromASearchResultReopensThePalette() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES",
            "-LaerUITestReset", "YES",
            "-LaerFixtureMode", "YES",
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
        XCTAssertTrue(nodes["course.plans"].firstMatch.waitForExistence(timeout: 10), "course opened")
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
            // Hosted CI displays are 1024pt wide; the narrowest sidebar keeps Home's week strip (4 columns).
            "-sidebarWidth", "180",
        ]
        app.launch()
        return app
    }

    private func openLecture(_ eventId: Int, expecting planId: Int, named day: String, in nodes: XCUIElementQuery) {
        let event = nodes["calendar.event.\(eventId)"].firstMatch
        XCTAssertTrue(event.waitForExistence(timeout: 10), "\(day) lecture should appear")
        event.click()
        let plan = nodes["search.plan.\(planId)"].firstMatch
        XCTAssertTrue(plan.waitForExistence(timeout: 5), "\(day) lecture should open its single-plan page")
    }

    func testRefreshedPageAttachmentCanPlayIndependently() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES",
            "-LaerUITestReset", "YES",
            "-LaerFixtureMode", "YES",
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
        let page = nodes["materials.resource.LearningToolElement-703"].firstMatch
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
            .matching(NSPredicate(format: "label == %@", "Second page")).firstMatch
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
            "-LaerFixtureAssignmentDrafts", "YES",
        ]
        app.launch()
        let nodes = app.descendants(matching: .any)
        let assignments = nodes["rail.upcoming"].firstMatch
        XCTAssertTrue(assignments.waitForExistence(timeout: 15))
        assignments.click()

        let bell = nodes["topbar.notifications"].firstMatch
        let text = nodes["Answer text"].firstMatch
        func openAssignment(_ notification: Int, element: Int) {
            bell.click()
            let row = nodes["notification.\(notification)"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.click()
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

        openAssignment(2, element: 71)
        XCTAssertNotEqual(text.value as? String, "First draft")
        text.click()
        text.typeText("Second draft")

        openAssignment(1, element: 70)
        XCTAssertEqual(text.value as? String, "First draft")
        openAssignment(2, element: 71)
        XCTAssertEqual(text.value as? String, "Second draft")
    }

    func testCoreShellAndReaderSmoke() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES",
            "-LaerUITestReset", "YES",
            "-LaerFixtureMode", "YES",
            "-viewerPagesLocked", "NO",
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
        XCTAssertTrue(nodes["course.plans"].firstMatch.waitForExistence(timeout: 10))

        for (control, destination) in [
            ("tab.Updates", "course.updates"),
            ("tab.Files", "course.files"),
            ("rail.messages", "screen.messages"),
            ("rail.calendar", "screen.calendar"),
            ("rail.upcoming", "screen.assignments"),
        ] {
            let button = nodes[control].firstMatch
            XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 5), control)
            button.click()
            XCTAssertTrue(nodes[destination].firstMatch.waitForExistence(timeout: 5), destination)
        }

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
        let reading = nodes["materials.resource.LearningToolElement-702"].firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 10))
        reading.click()
        XCTAssertTrue(nodes["viewer.pdf"].firstMatch.waitForExistence(timeout: 10))
    }

    /// Catches runaway main-thread invalidation loops when Plans is open and scrolled with the pointer over the list.
    func testPlansScrollingStaysResponsive() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES",
            "-LaerUITestReset", "YES",
            "-LaerFixtureMode", "YES",
            "-LaerFixtureStress", "YES",
            "-showsMenuBarExtra", "YES",
        ]
        app.launch()
        app.activate()

        let course = app.buttons["sidebar.course.14"].firstMatch
        XCTAssertTrue(course.waitForExistence(timeout: 15))
        course.click()

        let plans = app.scrollViews["course.plans"].firstMatch
        XCTAssertTrue(plans.waitForExistence(timeout: 10))
        let firstFile = app.descendants(matching: .any)["plan.resource.7001"].firstMatch
        XCTAssertTrue(firstFile.waitForExistence(timeout: 10))

        plans.hover()
        let pid = UITestMetrics.targetAppPID()
        let cpuBefore = pid.flatMap(UITestMetrics.processCPUTimeSeconds(pid:))
        let wallStart = ContinuousClock.now
        for _ in 0..<3 { plans.scroll(byDeltaX: 0, deltaY: -480) }
        let wallElapsed = wallStart.duration(to: .now)
        let wallSeconds = Double(wallElapsed.components.seconds) + Double(wallElapsed.components.attoseconds) / 1e18

        if let pid, let cpuBefore, let cpuAfter = UITestMetrics.processCPUTimeSeconds(pid: pid) {
            let cpuSeconds = cpuAfter - cpuBefore
            XCTAssertLessThan(
                cpuSeconds, 1.0,
                "Plans scrolling used \(String(format: "%.2f", cpuSeconds))s CPU time over \(String(format: "%.2f", wallSeconds))s (limit 1.0s)"
            )
        } else {
            XCTFail("Could not read target app CPU usage via proc_pidinfo")
        }
        XCTAssertLessThan(
            wallSeconds, 6.0,
            "Plans scrolling took \(String(format: "%.2f", wallSeconds))s wall time (limit 6.0s)"
        )
    }
}
