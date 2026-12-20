import Foundation
import SwiftUI
import AppKit
import Testing
@testable import Laer

/// Pointer-driven changes animate; keyboard changes and Reduce Motion snap (docs/ui-redesign.md, "Motion and polish").
@MainActor
struct MotionSpecTests {
    @Test func segmentPillSlidesOnlyForAPointerChangeWithMotionOn() {
        #expect(SegmentSlide.slides(pointer: true, reduceMotion: false))
        #expect(!SegmentSlide.slides(pointer: false, reduceMotion: false))
        #expect(!SegmentSlide.slides(pointer: true, reduceMotion: true))
        #expect(!SegmentSlide.slides(pointer: false, reduceMotion: true))
    }

    @Test func periodSlideRunsOnlyForAPointerChangeWithMotionOn() {
        #expect(PeriodSlide.transaction(.schedule, pointer: true, reduceMotion: false).pageSlide == .schedule)
        #expect(PeriodSlide.transaction(.lecture, pointer: true, reduceMotion: false).pageSlide == .lecture)
        #expect(PeriodSlide.transaction(.schedule, pointer: false, reduceMotion: false).pageSlide == nil)
        #expect(PeriodSlide.transaction(.lecture, pointer: true, reduceMotion: true).pageSlide == nil)
        // Whatever the change, nothing else in it animates.
        #expect(PeriodSlide.transaction(.schedule, pointer: true, reduceMotion: false).animation == nil)
        #expect(PeriodSlide.transaction(.schedule, pointer: true, reduceMotion: false).disablesAnimations)
        #expect(Transaction().pageSlide == nil)
    }

    @Test func periodSlideFollowsTheDirectionOfTravel() {
        let week = Date(timeIntervalSince1970: 1_800_000_000)
        let earlier = week.addingTimeInterval(-7 * 86_400)
        let direction = PeriodSlideDirection()
        let first = direction.show(week, at: week)
        let second = direction.show(earlier, at: earlier)
        #expect(second != first)
        #expect(!direction.exitsForward(first) && !direction.entersForward(second))
        // Redrawing the same period keeps its identity.
        #expect(direction.show(earlier, at: earlier) == second)
        // Today, several weeks ahead, slides forward.
        let today = week.addingTimeInterval(21 * 86_400)
        let third = direction.show(today, at: today)
        #expect(direction.exitsForward(second) && direction.entersForward(third))
    }

    @Test func aPageAlreadyLeavingKeepsItsWayOut() {
        let week = Date(timeIntervalSince1970: 1_800_000_000)
        let next = week.addingTimeInterval(7 * 86_400)
        let after = next.addingTimeInterval(7 * 86_400)
        let direction = PeriodSlideDirection()
        let first = direction.show(week, at: week)
        let second = direction.show(next, at: next)
        _ = direction.show(after, at: after)
        // ‹ while the first two weeks are still sliding out to the leading side.
        _ = direction.show(next, at: next)
        #expect(direction.exitsForward(first))
        #expect(direction.exitsForward(second) && direction.entersForward(second))
    }

    @Test func switchingBetweenDayAndWeekKeepsTheGridsIdentity() {
        let week = Date(timeIntervalSince1970: 1_800_000_000)
        let tuesday = week.addingTimeInterval(86_400)
        let direction = PeriodSlideDirection()
        let shown = direction.show(tuesday, at: tuesday, group: NewCalendarMode.day)
        // ⌃⌘2 from Day: the same grid updates in place, so a focused event keeps its button.
        #expect(direction.show(week, at: week, group: NewCalendarMode.week) == shown)
        // The next week in the Week view is a new page.
        let next = week.addingTimeInterval(7 * 86_400)
        #expect(direction.show(next, at: next, group: NewCalendarMode.week) != shown)
    }

    @Test func lectureCardSlidesTowardTheChosenPlansTime() {
        let monday = Date(timeIntervalSince1970: 1_800_000_000)
        let direction = PeriodSlideDirection()
        direction.show("plan/1", at: monday.addingTimeInterval(3_600))
        let second = direction.show("plan/2", at: monday)
        #expect(!direction.entersForward(second))
        let third = direction.show("plan/3", at: monday.addingTimeInterval(2 * 86_400))
        #expect(direction.entersForward(third))
        // A plan with no time keeps the last direction and compares later plans with the last known time.
        let fourth = direction.show("plan/4", at: nil)
        #expect(direction.entersForward(fourth))
        let fifth = direction.show("plan/5", at: monday.addingTimeInterval(86_400))
        #expect(!direction.entersForward(fifth))
    }

    // MARK: - Wiring in the real Calendar view

    /// Every slide request a change below it carried, as the views saw it.
    @MainActor private final class TransactionProbe {
        var segment = 0
        var schedule = 0
        func clear() { segment = 0; schedule = 0 }
    }

    private struct CalendarHost: View {
        @State var position: NewCalendarPosition
        let now: Date
        let probe: TransactionProbe
        let seen: (NewCalendarPosition) -> Void

        var body: some View {
            NewCalendarView(position: $position, fixedNow: now)
                .transaction { transaction in
                    if transaction.slidesSegment { probe.segment += 1 }
                    if transaction.pageSlide == .schedule { probe.schedule += 1 }
                }
                .onChange(of: position.mode, initial: true) { seen(position) }
                .onChange(of: position.date, initial: true) { seen(position) }
        }
    }

    @Test func calendarClicksSlideAndItsShortcutsSnap() async throws {
        let now = Date()
        let probe = TransactionProbe()
        var shown = NewCalendarPosition()
        try await withTestModel { model in
            let size = CGSize(width: 1180, height: 860)
            let host = NSHostingView(rootView: CalendarHost(
                position: .init(date: now, selection: .none), now: now, probe: probe, seen: { shown = $0 }
            ).frame(width: size.width, height: size.height).environment(model).environment(model.navigation))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            try await settle(host)

            // Keyboard: ⌘→ moves a week and ⌃⌘3 shows the month, both at once.
            let start = shown.date
            probe.clear()
            #expect(host.performKeyEquivalent(with: try key("\u{F703}", code: 124, modifiers: [.command, .numericPad, .function], in: window)))
            try await settle(host)
            #expect(shown.date != start)
            #expect(host.performKeyEquivalent(with: try key("3", code: 20, modifiers: [.control, .command], in: window)))
            try await settle(host)
            #expect(shown.mode == .month)
            #expect(probe.segment == 0 && probe.schedule == 0)

            // Clicking the segment that is already chosen asks for nothing a later change could use.
            try click(try button("Month", in: host), in: window)
            try await settle(host)
            #expect(probe.segment == 0)

            // Pointer: clicking Week slides the pill; clicking › slides the grid.
            try click(try button("Week", in: host), in: window)
            try await settle(host)
            #expect(shown.mode == .week)
            #expect(probe.segment > 0)
            let week = shown.date
            try click(try button("Next week", in: host), in: window)
            try await settle(host)
            #expect(shown.date != week)
            #expect(probe.schedule > 0)
        }
    }

    private func settle(_ host: NSView) async throws {
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func button(_ label: String, in host: NSView) throws -> AnyObject {
        try #require(AccessibilityTree.first(in: host) {
            $0.accessibilityRole?() == .button && (AccessibilityTree.label(of: $0) == label
                || (AccessibilityTree.title(of: $0) ?? "") == label)
        }, "No \(label) button")
    }

    /// Presses `element` while a mouse-up is the app's current event, as it is when a click runs a
    /// button's action. (A test window is never key, so it ignores a synthetic first click.)
    private func click(_ element: AnyObject, in window: NSWindow) throws {
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        NSApp.postEvent(event, atStart: true)
        _ = try #require(NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true))
        try #require(NewHomeInput.isPointer)
        #expect(element.accessibilityPerformPress?() == true)
    }

    private func key(
        _ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags, in window: NSWindow
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ))
    }
}
