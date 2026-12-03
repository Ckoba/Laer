import AppKit
import Darwin

/// Shared target-process CPU measurement for UI responsiveness and performance tests.
enum UITestMetrics {
    @MainActor
    static func targetAppPID() -> pid_t? {
        for bundleID in ["app.laer.Laer.tests", "app.laer.Laer"] {
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).last {
                return running.processIdentifier
            }
        }
        return nil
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
