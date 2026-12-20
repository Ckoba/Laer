import AppKit
import CoreGraphics
import SwiftUI

/// Which edge of the reader holds the page ticks and Pages/Outline drawer.
enum ReaderPagesSide: String, CaseIterable, Equatable, Sendable {
    case trailing
    case leading

    static let preferenceKey = "redesignedReaderPagesSide"

    var toggled: Self { self == .trailing ? .leading : .trailing }

    var moveLabel: LocalizedStringKey {
        switch self {
        case .trailing: "Move pages to the left"
        case .leading: "Move pages to the right"
        }
    }

    var moveSymbol: String {
        switch self {
        case .trailing: Symbol.moveDrawerLeft
        case .leading: Symbol.moveDrawerRight
        }
    }
}

/// The layout of the page-tick rail. `PageTicks` draws from it and `ReaderPagesHover` sizes the hover target
/// from it, so the target always matches what is drawn, find-match ticks included.
struct PageTicksLayout: Equatable {
    static let maxTicks = 30
    /// The rail's own width and its padding above and below the ticks.
    static let railWidth = Space.s12
    static let railPadding = Space.s8
    static let spacing: CGFloat = 5
    static let regularHeight: CGFloat = 1
    static let currentHeight: CGFloat = 2
    static let matchHeight: CGFloat = 3
    static let regularWidth: CGFloat = 6
    static let currentWidth: CGFloat = 10

    let shown: Int
    /// The tick standing for the current page.
    let current: Int
    /// The ticks standing for pages with a find match.
    let matches: Set<Int>

    init(pageCount: Int, currentPage: Int, matchingPages: Set<Int>) {
        let shown = min(max(pageCount, 0), Self.maxTicks)
        self.shown = shown
        current = pageCount > 0 ? currentPage * shown / pageCount : 0
        matches = Set(matchingPages.map { $0 * shown / max(pageCount, 1) })
    }

    func isMatch(_ tick: Int) -> Bool { matches.contains(tick) }

    func height(of tick: Int) -> CGFloat {
        isMatch(tick) ? Self.matchHeight : (tick == current ? Self.currentHeight : Self.regularHeight)
    }

    func width(of tick: Int) -> CGFloat { tick == current ? Self.currentWidth : Self.regularWidth }

    /// Height of the drawn column of ticks.
    var columnHeight: CGFloat {
        guard shown > 0 else { return 0 }
        return (0..<shown).reduce(CGFloat(shown - 1) * Self.spacing) { $0 + height(of: $1) }
    }
}

/// Decides what the Pages strip does for a pointer stream. The pointer monitor outlives the view
/// values that installed it, so the live state lives here and the view refreshes it on every change.
@MainActor
final class ReaderPagesHover {
    struct Config: Equatable {
        var isCurrent = false
        var isLocked = false
        var showsPages = false
        var topInset: CGFloat = 0
        var frame: CGRect = .zero
        var ticks = PageTicksLayout(pageCount: 0, currentPage: 0, matchingPages: [])
        var side: ReaderPagesSide = .trailing
        var target: ClosedTarget = .ticks
    }

    /// What reveals the closed drawer: the new interface's small area around the ticks, or the classic
    /// interface's strip down the whole edge (it has no toolbar button for Pages).
    enum ClosedTarget: Equatable { case ticks, fullEdge }

    enum Action: Equatable {
        case none
        case open
        case scheduleOpen
        case cancelOpen
        case keepOpen
        case scheduleClose
    }

    /// Tuning constants for the closed hover target and intent detection.
    enum Thresholds {
        /// Margin added around the drawn ticks to form the closed hover target.
        static let targetMargin: CGFloat = 10
        /// Width of the classic interface's closed strip down the trailing edge.
        static let classicEdgeWidth: CGFloat = 26
        /// Minimum vertical height of the closed target so short documents stay easy to hit.
        static let minTargetHeight: CGFloat = 24
        /// Width of the leading resize divider excluded from leading targets.
        static let leadingResizeExclusion = ReaderResizeHandle.width
        /// Width of the keep-open region while the drawer is open.
        static let openRegion: CGFloat = 184
        /// Maximum pointer speed (pt/s) for an immediate open on arrival.
        static let maxImmediateSpeed: CGFloat = 260
        /// Maximum positive acceleration (pt/s²) for an immediate open on arrival.
        static let maxImmediateAcceleration: CGFloat = 400
        /// Dwell time (seconds) inside the target before opening after a fast or accelerating arrival.
        static let dwellDelay: TimeInterval = 0.11
        /// Delay (seconds) before closing after leaving the open drawer and ticks.
        static let closeDelay: TimeInterval = 0.25
        /// Recent pointer history window (seconds) used for velocity and acceleration.
        static let sampleWindow: TimeInterval = 0.08
        /// Minimum delta time (seconds) between samples to avoid jitter spikes.
        static let minSampleDelta: TimeInterval = 0.002
    }

    private struct Sample {
        let point: CGPoint
        let timestamp: TimeInterval
    }

    var config = Config()
    var token: Any?
    weak var lastWindow: NSWindow?

    private var samples: [Sample] = []
    private var openPendingSince: TimeInterval?

    /// The closed hover target around the drawn page ticks, in window top-left coordinates.
    var closedTargetRegion: CGRect {
        guard config.frame.width > 0, config.frame.height > config.topInset else { return .null }
        if config.target == .fullEdge {
            let width = Thresholds.classicEdgeWidth
            return CGRect(x: config.frame.maxX - width, y: config.frame.minY + config.topInset, width: width,
                          height: config.frame.height - config.topInset)
        }
        let columnHeight = config.ticks.columnHeight
        guard columnHeight > 0 else { return .null }

        let topBound = config.frame.minY + config.topInset
        let trackTop = topBound + PageTicksLayout.railPadding
        let trackBottom = config.frame.maxY - PageTicksLayout.railPadding
        guard trackBottom > trackTop else { return .null }

        let trackMidY = (trackTop + trackBottom) / 2
        let targetHeight = max(Thresholds.minTargetHeight, columnHeight + Thresholds.targetMargin * 2)
        let minY = max(topBound, trackMidY - targetHeight / 2)
        let maxY = min(config.frame.maxY, trackMidY + targetHeight / 2)
        guard maxY > minY else { return .null }

        let width = PageTicksLayout.railWidth + Thresholds.targetMargin
        switch config.side {
        case .trailing:
            return CGRect(x: config.frame.maxX - width, y: minY, width: width, height: maxY - minY)
        case .leading:
            return CGRect(x: config.frame.minX + Thresholds.leadingResizeExclusion, y: minY, width: width, height: maxY - minY)
        }
    }

    /// The keep-open region covering the open drawer and ticks, in window top-left coordinates.
    var openTargetRegion: CGRect {
        guard config.frame.width > 0, config.frame.height > config.topInset else { return .null }
        let minY = config.frame.minY + config.topInset
        let height = max(0, config.frame.height - config.topInset)
        switch config.side {
        case .trailing:
            return CGRect(x: config.frame.maxX - Thresholds.openRegion, y: minY, width: Thresholds.openRegion, height: height)
        case .leading:
            return CGRect(x: config.frame.minX + Thresholds.leadingResizeExclusion, y: minY, width: Thresholds.openRegion, height: height)
        }
    }

    /// Evaluates a pointer sample at `point` (window top-left coordinates) and `timestamp` (seconds).
    func action(at point: CGPoint, at timestamp: TimeInterval, isOpen: Bool, closeScheduled: Bool) -> Action {
        guard config.isCurrent, !config.isLocked else {
            return cancelPendingOpenIfNeeded()
        }

        if isOpen {
            openPendingSince = nil
            record(point: point, at: timestamp)
            if openTargetRegion.contains(point) { return .keepOpen }
            return closeScheduled ? .none : .scheduleClose
        }

        // If the drawer is already shown by the toolbar button while `isOpen` is false, leave it alone.
        if config.showsPages {
            openPendingSince = nil
            record(point: point, at: timestamp)
            return .none
        }

        let target = closedTargetRegion
        guard !target.isNull, target.contains(point) else {
            record(point: point, at: timestamp)
            return cancelPendingOpenIfNeeded()
        }

        let motion = motionForArrival(at: point, timestamp: timestamp)
        record(point: point, at: timestamp)

        if let motion, motion.speed <= Thresholds.maxImmediateSpeed,
           (motion.acceleration ?? 0) <= Thresholds.maxImmediateAcceleration {
            openPendingSince = nil
            return .open
        }

        // Fast, accelerating or unmeasured: every such sample restarts the rest timer, so it can only fire
        // once the pointer has stopped (no more samples) or slowed (which opens above), never mid-sweep.
        openPendingSince = timestamp
        return .scheduleOpen
    }

    /// Called when the rest timer expires. Opens only if the pointer is still inside the closed target and
    /// no sample has arrived for the dwell time, i.e. it came to rest. `now` is on the samples' clock.
    func dwellFired(at currentPoint: CGPoint?, now: TimeInterval, isOpen: Bool) -> Action {
        guard openPendingSince != nil else { return .none }
        guard let last = samples.last, now - last.timestamp >= Thresholds.dwellDelay else { return .none }
        openPendingSince = nil
        guard config.isCurrent, !config.isLocked, !isOpen, !config.showsPages,
              let currentPoint, closedTargetRegion.contains(currentPoint) else {
            return .none
        }
        return .open
    }

    /// Called when the pointer leaves the panel or window.
    func pointerExited(isOpen: Bool, closeScheduled: Bool) -> Action {
        let hadPendingOpen = openPendingSince != nil
        reset()
        if isOpen && !closeScheduled { return .scheduleClose }
        return hadPendingOpen ? .cancelOpen : .none
    }

    /// Resets transient pointer tracking (e.g., on tab switch or side switch).
    func reset() {
        samples.removeAll(keepingCapacity: true)
        openPendingSince = nil
    }

    private func cancelPendingOpenIfNeeded() -> Action {
        guard openPendingSince != nil else { return .none }
        openPendingSince = nil
        return .cancelOpen
    }

    private func record(point: CGPoint, at timestamp: TimeInterval) {
        if let last = samples.last, timestamp - last.timestamp < Thresholds.minSampleDelta {
            samples[samples.count - 1] = Sample(point: point, timestamp: timestamp)
            return
        }
        samples.append(Sample(point: point, timestamp: timestamp))
        let cutoff = timestamp - Thresholds.sampleWindow * 2
        if let firstValid = samples.firstIndex(where: { $0.timestamp >= cutoff }), firstValid > 0 {
            samples.removeFirst(firstValid)
        }
        if samples.count > 8 {
            samples.removeFirst(samples.count - 8)
        }
    }

    private func motionForArrival(at point: CGPoint, timestamp: TimeInterval) -> (speed: CGFloat, acceleration: CGFloat?)? {
        guard let prev = samples.last else { return nil }
        let dt1 = timestamp - prev.timestamp
        guard dt1 >= Thresholds.minSampleDelta, dt1 <= Thresholds.sampleWindow else { return nil }

        let v1 = hypot(point.x - prev.point.x, point.y - prev.point.y) / CGFloat(dt1)

        guard samples.count >= 2 else { return (v1, nil) }
        let older = samples[samples.count - 2]
        let dt0 = prev.timestamp - older.timestamp
        guard dt0 >= Thresholds.minSampleDelta, timestamp - older.timestamp <= Thresholds.sampleWindow * 2 else {
            return (v1, nil)
        }
        let v0 = hypot(prev.point.x - older.point.x, prev.point.y - older.point.y) / CGFloat(dt0)
        let dtMid = (dt0 + dt1) / 2
        let acceleration = (v1 - v0) / CGFloat(dtMid)
        return (v1, acceleration)
    }
}
