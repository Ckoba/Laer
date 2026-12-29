import XCTest

/// Walks every screen on the stress fixtures in light and dark mode and keeps a screenshot of
/// each in the result bundle, for checking layout by eye. Asserts only that each screen opens.
@MainActor
final class LaerScreenshotUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = true
    }

    func testScreensLight() { walk(appearance: "Light") }
    func testScreensDark() { walk(appearance: "Dark") }
    func testSmallestWindowLight() { smallestWindow(appearance: "Light") }
    func testSmallestWindowDark() { smallestWindow(appearance: "Dark") }

    func testReadmeShowcase() {
        for (appearance, name) in [("Light", "screenshot-light"), ("Dark", "screenshot-dark")] {
            let app = XCUIApplication()
            app.launchArguments += [
                "-ApplePersistenceIgnoreState", "YES", "-LaerUITestReset", "YES",
                "-LaerFixtureMode", "YES", "-LaerFixtureShowcase", "YES",
                "-LaerUITestAppearance", appearance,
                "-LaerUITestWindowSize", "1200x780",
            ]
            app.launch()
            let any = app.descendants(matching: .any)
            XCTAssertTrue(any["sidebar.course.21"].waitForExistence(timeout: 15), "Showcase course did not show")
            settle(2)
            shot(app, name)
            app.terminate()
        }
    }

    private func walk(appearance: String) {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES", "-LaerUITestReset", "YES",
            "-LaerFixtureMode", "YES", "-LaerFixtureStress", "YES", "-LaerUITestAppearance", appearance,
            // The window comes back at the size the last run left it, and the dark walk ends at the
            // smallest; a set size keeps each walk independent of the one before.
            "-LaerUITestWindowSize", "1180x760",
        ]
        app.launch()
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["sidebar.course.14"].waitForExistence(timeout: 15), "The stress course did not show")
        settle()
        shot(app, "\(appearance) 01 Home")

        app.menuBars.menuBarItems["Go"].click()
        click(app.menuBars.menuItems["Assignments"].firstMatch)
        click(any["tab.All courses"].firstMatch)
        shot(app, "\(appearance) 02 Upcoming")

        click(any["rail.calendar"])
        shot(app, "\(appearance) 03 Calendar")

        click(any["rail.messages"])
        click(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'very long name'")).firstMatch)
        shot(app, "\(appearance) 04 Messages")

        click(any["sidebar.course.14"])
        shot(app, "\(appearance) 05 Course plans")
        // Over the plans: the window's first scroll view is the sidebar.
        let file = any["course.file.LearningToolElement-7001"].firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10), "The plan's first file did not show")
        let before = file.frame
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: before.midX - app.windows.firstMatch.frame.minX, dy: app.windows.firstMatch.frame.height * 0.6))
            .scroll(byDeltaX: 0, deltaY: -1200)
        settle()
        XCTAssertFalse(file.exists && file.frame == before, "The plans did not scroll")
        shot(app, "\(appearance) 06 Course plans scrolled")

        click(any["tab.Updates"])
        shot(app, "\(appearance) 07 Course updates")
        click(any["tab.Files"])
        shot(app, "\(appearance) 08 Course materials")

        any["sidebar.course.14"].hover()
        click(any["sidebar.expand.14"])
        shot(app, "\(appearance) 09 Sidebar expanded")

        click(any["rail.archive"])
        shot(app, "\(appearance) 10 Archive")
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey("k", modifierFlags: .command)
        let field = app.textFields["Search"].firstMatch
        guard field.waitForExistence(timeout: 5) else {
            XCTFail("Search field missing from the command palette")
            return
        }
        field.typeText("zzzzqqq")
        settle()
        shot(app, "\(appearance) 11 Palette no results")
        field.typeKey(.escape, modifierFlags: [])

        click(any["sidebar.course.12"])
        click(any["course.file.LearningToolElement-702"].firstMatch)
        settle(2)
        shot(app, "\(appearance) 12 File open")
    }

    /// The smallest window, with a file open. Launched at that size: macOS ignores a simulated drag of a window's corner.
    private func smallestWindow(appearance: String) {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES", "-LaerUITestReset", "YES",
            "-LaerFixtureMode", "YES", "-LaerFixtureStress", "YES", "-LaerFixtureOpenReader", "YES",
            "-LaerUITestAppearance", appearance, "-LaerUITestWindowSize", "400x300",
        ]
        app.launch()
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["viewer.pdf"].firstMatch.waitForExistence(timeout: 15), "The file did not open")
        settle(1.5)
        XCTAssertLessThan(app.windows.firstMatch.frame.width, 700, "The window is not at its smallest")
        shot(app, "\(appearance) 13 Minimum window with file")

        // Keyboard focus ring.
        app.typeKey(.tab, modifierFlags: [])
        app.typeKey(.tab, modifierFlags: [])
        shot(app, "\(appearance) 14 Focus ring")
    }

    private func click(_ element: XCUIElement) {
        guard element.waitForExistence(timeout: 10) else {
            XCTFail("Missing: \(element)")
            return
        }
        element.click()
        settle()
    }

    private func settle(_ seconds: TimeInterval = 1) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
