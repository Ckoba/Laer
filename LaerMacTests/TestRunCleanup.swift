import XCTest
@testable import Laer

/// Deletes what the test run created (fixture storage, preference files) when the run ends. The host app is ended
/// without running exit handlers, so the end of the test bundle is the dependable place for it.
/// Registered by `LaerMacTestsSetup`, the test bundle's principal class.
final class TestRunCleanup: NSObject, XCTestObservation, @unchecked Sendable {
    static let shared = TestRunCleanup()

    func testBundleDidFinish(_ testBundle: Bundle) {
        TestDefaultsRegistry.shared.removeAllFiles()
        FixtureStorage.removeAll()
    }
}
