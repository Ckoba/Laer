import AppKit
import LaerCore
import SwiftUI
import Testing
@testable import Laer

/// How scrolling Plans runs on the display's clock. Off unless asked for: `LAER_PLANS_PROBE=1 just app-test
/// PlansScrollProbeTests`. Prints `[PLANS]` lines. Its window is on screen, all but see-through, and takes no pointer or focus.
///
/// Each frame sends the scroll event a trackpad or a wheel would have sent by then. A late frame is one the main thread
/// was too busy to draw in time; a blank one shows a plan whose text is not filled in yet.
@MainActor
@Suite(.serialized, .serializedCourseRenders, .enabled(if: ProcessInfo.processInfo.environment["LAER_PLANS_PROBE"] != nil))
struct PlansScrollProbeTests {
    enum Hand: String, CaseIterable { case slow, brisk, flick, wheel }

    @MainActor private final class Run: NSObject {
        let scroll: NSScrollView, positions: NewCoursePlanPositions, hand: Hand, up: Bool
        var link: CADisplayLink?, frame = 0, last: CFTimeInterval = 0, gaps: [Double] = [], costs: [Double] = [], moves: [CGFloat] = []
        var blank = 0, builds = 0, period = 0.0, done: CheckedContinuation<Void, Never>?
        init(_ scroll: NSScrollView, _ positions: NewCoursePlanPositions, _ hand: Hand, up: Bool) {
            (self.scroll, self.positions, self.hand, self.up) = (scroll, positions, hand, up)
        }

        func play(frames: Int = 150) async {
            await withCheckedContinuation { done = $0
                self.frames = frames
                link = scroll.displayLink(target: self, selector: #selector(tick)); link?.add(to: .main, forMode: .common)
            }
        }
        var frames = 0

        private func send(_ points: Int32, line: Bool = false, phase: Int64 = 0) {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: line ? .line : .pixel, wheelCount: 1, wheel1: up ? points : -points, wheel2: 0, wheel3: 0) else { return }
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            if let event = NSEvent(cgEvent: event) {
                positions.wheelTurned()
                scroll.scrollWheel(with: event)
            }
        }

        @objc private func tick(_ link: CADisplayLink) {
            if last > 0 { gaps.append((link.timestamp - last) * 1000) }
            last = link.timestamp; period = link.duration * 1000
            let clip = scroll.contentView, before = clip.bounds.minY
            let shown = positions.tops.filter { $0.value < clip.bounds.height && $0.value > -60 }
            if shown.contains(where: { !positions.slot(for: $0.key).isDrawn }) { blank += 1 }
            NewCourseRenders.reset()
            let start = CACurrentMediaTime()
            switch hand {
            case .wheel: if frame % 6 == 0 { send(3, line: true) }
            default:
                let peak: Double = hand == .slow ? 8 : hand == .brisk ? 45 : 220
                let points = hand == .flick ? peak * exp(-Double(frame % 75) / 22) : peak
                send(Int32(max(points, 1)), phase: frame == 0 ? 1 : 2)
            }
            // What the event left to do on the main thread, the position logic's own pass included.
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated {
                self.scroll.window?.contentView?.layoutSubtreeIfNeeded()
                CATransaction.flush()
                self.costs.append((CACurrentMediaTime() - start) * 1000)
                self.moves.append(abs(clip.bounds.minY - before))
                if NewCourseRenders.counts[.plan, default: 0] > 0 { self.builds += 1 }
            } }
            frame += 1
            if frame >= frames {
                if hand != .wheel { send(0, phase: 4) }
                link.invalidate(); done?.resume(); done = nil
            }
        }

        var report: String {
            let sorted = costs.sorted(), late = gaps.filter { $0 > period * 1.5 }
            return String(format: "%@ %@: %.1f ms frames, %ld late (longest %.0f ms), %ld blank, %ld built; cost median %.2f, 95%% %.2f, worst %.1f ms; moved %.0f pt, median %.0f",
                hand.rawValue, up ? "up" : "down", period, late.count, gaps.max() ?? 0, blank, builds, sorted[sorted.count / 2], sorted[sorted.count * 95 / 100],
                sorted.last ?? 0, moves.reduce(0, +), moves.sorted()[moves.count / 2])
        }
    }

    private static func megabytes() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return Int(info.phys_footprint / 1_048_576)
    }

    @Test func list() async throws {
        try await withTestModel(transport: LongCourse.transport(readings: "Example handbook, ch. 4\\nSecond citation, pp. 12-48")) { model in
            await model.courses.refresh()
            let course = try #require(model.courses.all.first)
            await model.content.loadTopics(courseId: course.courseId)
            await model.content.loadPlans(courseId: course.courseId)
            model.navigation.openPlans(courseId: course.courseId)
            let size = CGSize(width: 1180, height: 760)
            let host = NSHostingView(rootView: NewCourseView(course: course).environment(model).environment(model.navigation)
                .frame(width: size.width, height: size.height))
            let origin = try #require(NSScreen.main).visibleFrame.origin
            let window = NSWindow(contentRect: CGRect(origin: origin, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0.02
            window.ignoresMouseEvents = true
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.orderOut(nil); window.contentView = nil }
            let positions = try #require(try await landedPlans(in: host))
            try await quietRenders(in: host)
            let scroll = try #require(positions.scrollView)
            // As someone who opens a course and looks at it a moment before scrolling.
            let before = Self.megabytes()
            NewCoursePlanPositions.drawsRest = true
            defer { NewCoursePlanPositions.drawsRest = false }
            positions.liveScroll(true)
            positions.liveScroll(false)
            for _ in 0..<500 where positions.tops.keys.contains(where: { !positions.slot(for: $0).isDrawn }) { try await Task.sleep(for: .milliseconds(20)) }
            try await Task.sleep(for: .milliseconds(300))
            print("[PLANS] drawn at rest: \(positions.tops.keys.filter { positions.slot(for: $0).isDrawn }.count) plans, \(Self.megabytes() - before) MB")
            let environment = ProcessInfo.processInfo.environment
            let hands = environment["LAER_PLANS_HAND"].flatMap(Hand.init).map { [$0] } ?? Hand.allCases
            let rounds = environment["LAER_PLANS_ROUNDS"].flatMap(Int.init) ?? 1
            for hand in Array(repeating: hands, count: rounds).joined() {
                for up in [true, false] {
                    let run = Run(scroll, positions, hand, up: up)
                    await run.play()
                    print("[PLANS]", run.report)
                    try await Task.sleep(for: .milliseconds(300))
                }
            }
        }
    }
}
