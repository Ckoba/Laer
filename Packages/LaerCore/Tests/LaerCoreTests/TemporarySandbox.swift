import Foundation
import Testing

/// One folder under the system temporary directory that holds every temporary root a test run creates, so cleanup
/// is a single removal instead of one `defer` per call site (a forgotten `defer` once left thousands of folders).
final class TemporarySandbox: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()

    init(prefix: String = "LaerCoreTests") {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    }

    /// A fresh, empty directory inside the sandbox.
    func makeRoot() throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        let root = url.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Shared by every test in this process; removed again when the process exits (a killed run is swept by `just clean-caches`).
let processTemporarySandbox: TemporarySandbox = {
    let sandbox = TemporarySandbox()
    processSandboxURL = sandbox.url
    atexit { if let url = processSandboxURL { try? FileManager.default.removeItem(at: url) } }
    return sandbox
}()

nonisolated(unsafe) private var processSandboxURL: URL?
