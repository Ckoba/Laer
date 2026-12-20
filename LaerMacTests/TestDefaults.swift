import Foundation
import Testing

/// A throwaway `UserDefaults` suite for one test.
///
/// `removePersistentDomain(forName:)` clears the keys, but the preferences daemon then writes an empty
/// `<suite>.plist` a moment later, whenever it next flushes, so deleting the file right away does not always stick.
/// Use `makeTestDefaults` / `discardTestDefaults` (never `removePersistentDomain` alone): the registry clears every
/// suite and deletes its file once when the test run ends. A file the daemon writes after that stays empty (42
/// bytes) until the next test run's start sweeps it (`sweepLeftovers`, files over two minutes old), and
/// `just clean-caches` sweeps it after a day. Nothing waits for the daemon.
func makeTestDefaults(_ prefix: String) throws -> (defaults: UserDefaults, suite: String) {
    let suite = "\(prefix)-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    TestDefaultsRegistry.shared.register(suite)
    return (defaults, suite)
}

func discardTestDefaults(_ defaults: UserDefaults, suite: String) {
    defaults.removePersistentDomain(forName: suite)
    TestDefaultsRegistry.shared.register(suite)
}

/// Where `UserDefaults` keeps a suite's file (inside the app container when the test host is sandboxed).
func testDefaultsFile(suite: String) -> URL? {
    preferencesFolder?.appendingPathComponent("\(suite).plist")
}

private var preferencesFolder: URL? {
    FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?.appendingPathComponent("Preferences")
}

final class TestDefaultsRegistry: @unchecked Sendable {
    static let shared: TestDefaultsRegistry = {
        let registry = TestDefaultsRegistry()
        registry.sweepLeftovers()
        atexit { TestDefaultsRegistry.shared.removeAllFiles() }
        return registry
    }()

    private let lock = NSLock()
    private var suites: Set<String> = []

    func register(_ suite: String) {
        lock.lock()
        defer { lock.unlock() }
        suites.insert(suite)
    }

    /// Clears every registered suite and deletes its file once, without waiting for the daemon's later flush.
    func removeAllFiles() {
        lock.lock()
        let names = suites
        lock.unlock()
        for name in names {
            let defaults = UserDefaults(suiteName: name)
            defaults?.removePersistentDomain(forName: name)
            defaults?.synchronize()
            if let file = testDefaultsFile(suite: name) { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Removes empty UUID-named suite files that earlier runs left in the test app's own container.
    func sweepLeftovers(olderThan age: TimeInterval = 120) {
        guard Bundle.main.bundleIdentifier?.hasSuffix(".tests") == true, let folder = preferencesFolder,
              let files = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return }
        let pattern = /.+[-.][0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\.plist/
        for file in files where file.lastPathComponent.wholeMatch(of: pattern) != nil {
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            guard let modified = values?.contentModificationDate, Date.now.timeIntervalSince(modified) > age,
                  (values?.fileSize ?? .max) <= 64 else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}

@Suite struct TestDefaultsTests {
    @Test func sweepingRemovesOnlyOldEmptyUUIDNamedFiles() throws {
        let folder = try #require(testDefaultsFile(suite: "x")?.deletingLastPathComponent())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = folder.appendingPathComponent("LaerSweepSpec-\(UUID().uuidString).plist")
        let fresh = folder.appendingPathComponent("LaerSweepSpec-\(UUID().uuidString).plist")
        let named = folder.appendingPathComponent("LaerSweepSpec-keep.plist")
        defer { for file in [old, fresh, named] { try? FileManager.default.removeItem(at: file) } }
        for file in [old, fresh, named] { try Data("{}".utf8).write(to: file) }
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-3600)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-3600)], ofItemAtPath: named.path)
        TestDefaultsRegistry.shared.sweepLeftovers()
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
        #expect(FileManager.default.fileExists(atPath: named.path))
    }
}
