import AppKit
import Darwin

/// Shared target-process CPU measurement for UI responsiveness and performance tests.
enum UITestMetrics {
    /// Xcode builds the UI test runner alongside the target. Another checkout can have the same bundle ID.
    @MainActor
    static func targetAppPID() -> pid_t? {
        let appURL = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "Laer.app")
        guard let target = Bundle(url: appURL), let bundleID = target.bundleIdentifier,
              let executable = target.executableURL?.resolvingSymlinksInPath() else { return nil }
        let matches = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter {
            $0.executableURL?.resolvingSymlinksInPath() == executable
        }
        guard matches.count == 1 else { return nil }
        return matches.first?.processIdentifier
    }

    static func processCPUTimeSeconds(pid: pid_t) -> Double? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.stride)
        let bytes = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size)
        guard bytes == size else { return nil }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        guard timebase.denom != 0 else { return nil }
        let totalMach = info.pti_total_user &+ info.pti_total_system
        let nanos = Double(totalMach) * Double(timebase.numer) / Double(timebase.denom)
        return nanos / 1_000_000_000
    }
}
