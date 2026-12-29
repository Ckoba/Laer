import XCTest

/// Opt-in display metrics. Run with `just plans-perf` on a Mac with an idle screen.
@MainActor
final class LaerPlansPerformanceUITests: XCTestCase {
    func testPlansScrolling() {
        let app = launchStressApp()
        let course = app.buttons["sidebar.course.14"].firstMatch
        XCTAssertTrue(course.waitForExistence(timeout: 15))
        course.click()
        let firstFile = app.descendants(matching: .any)["course.file.LearningToolElement-7001"].firstMatch
        XCTAssertTrue(firstFile.waitForExistence(timeout: 10))
        // A fixed point over the list: the rows themselves leave the window as it scrolls.
        let window = app.windows.firstMatch
        let list = window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: firstFile.frame.midX - window.frame.minX, dy: window.frame.height * 0.6))
        scrollAndMeasure(list, app: app)
    }

    private func launchStressApp() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += [
            "-ApplePersistenceIgnoreState", "YES",
            "-LaerUITestReset", "YES",
            "-LaerFixtureMode", "YES",
            "-LaerUITestWindowSize", "1180x760",
            "-LaerFixtureStress", "YES",
            "-showsMenuBarExtra", "YES",
        ]
        app.launch()
        app.activate()
        return app
    }

    private func scrollAndMeasure(_ list: XCUICoordinate, app: XCUIApplication, maxTotalCPUSeconds: Double = 6.0) {
        list.hover()
        let pid = UITestMetrics.targetAppPID()
        let cpuBefore = pid.flatMap(UITestMetrics.processCPUTimeSeconds(pid:))
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric, XCTCPUMetric(application: app)], options: options) {
            for _ in 0..<3 { list.scroll(byDeltaX: 0, deltaY: -480) }
            for _ in 0..<3 { list.scroll(byDeltaX: 0, deltaY: 480) }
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
}
