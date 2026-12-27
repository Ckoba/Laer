import XCTest

/// Opt-in display metrics. Run with `just plans-perf` on a Mac with an idle screen.
@MainActor
final class LaerPlansPerformanceUITests: XCTestCase {
    func testTopicsScrolling() {
        measureScrolling(mode: "plans.mode.topics")
    }

    func testFlatPlansScrolling() {
        measureScrolling(mode: "plans.mode.plans")
    }

    private func launchStressApp() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES",
            "-LaerUITestReset", "YES", "-LaerUseNewUI", "NO",
            "-LaerFixtureMode", "YES",
            "-LaerFixtureStress", "YES",
            "-showsMenuBarExtra", "YES",
        ]
        app.launch()
        app.activate()
        return app
    }

    private func scrollAndMeasure(_ element: XCUIElement, app: XCUIApplication, maxTotalCPUSeconds: Double = 6.0) {
        element.hover()
        let pid = UITestMetrics.targetAppPID()
        let cpuBefore = pid.flatMap(UITestMetrics.processCPUTimeSeconds(pid:))
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric, XCTCPUMetric(application: app)], options: options) {
            for _ in 0..<3 { element.scroll(byDeltaX: 0, deltaY: -480) }
            for _ in 0..<3 { element.scroll(byDeltaX: 0, deltaY: 480) }
        }
        if let pid, let cpuBefore, let cpuAfter = UITestMetrics.processCPUTimeSeconds(pid: pid) {
            let cpuSeconds = cpuAfter - cpuBefore
            XCTAssertLessThan(
                cpuSeconds, maxTotalCPUSeconds,
                "3 scroll iterations used \(String(format: "%.2f", cpuSeconds))s CPU time (limit \(maxTotalCPUSeconds)s)"
            )
        } else {
            XCTFail("Could not read target app CPU usage via proc_pidinfo")
        }
    }

    private func measureScrolling(mode: String) {
        let app = launchStressApp()

        let course = app.buttons["sidebar.course.14"].firstMatch
        XCTAssertTrue(course.waitForExistence(timeout: 15))
        course.click()
        let modeButton = app.buttons[mode].firstMatch
        XCTAssertTrue(modeButton.waitForExistence(timeout: 10))
        modeButton.click()

        let plans = app.scrollViews["course.plans"].firstMatch
        XCTAssertTrue(plans.waitForExistence(timeout: 10))
        let firstFile = app.descendants(matching: .any)["plan.resource.7001"].firstMatch
        XCTAssertTrue(firstFile.waitForExistence(timeout: 10))

        scrollAndMeasure(plans, app: app)
    }
}
