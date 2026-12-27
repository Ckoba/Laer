import AppKit
import Foundation
import LaerCore
import SwiftUI
import Testing
@testable import Laer

/// Home on a full-screen 13-inch MacBook Air at its default "looks like" resolution. The screen is
/// 1470×956 points; a full-screen window sits below the 32 pt notch, so it gets 1470×924.
@MainActor
@Suite(.serialized) struct NewHomeFitTests {
    nonisolated static let airFullScreen = CGSize(width: 1470, height: 924)
    nonisolated static let standardFullScreen = CGSize(width: 1440, height: 900)
    nonisolated static let pro16FullScreen = CGSize(width: 1728, height: 1117)

    /// Midday on a Wednesday in a week inside one month, so the day the tests run on changes nothing.
    nonisolated static let ordinaryDay = Calendar(identifier: .gregorian)
        .date(from: DateComponents(year: 2026, month: 3, day: 11, hour: 12))!
    /// The week of New Year's Eve, whose "Dec – Jan 2027" label takes a row of its own.
    nonisolated static let newYearWeek = Calendar(identifier: .gregorian)
        .date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12))!
    /// Not where weeks start on a Thursday or Friday, or years elsewhere.
    nonisolated static let weekCrossesNewYear: Bool = {
        guard let week = Calendar.current.dateInterval(of: .weekOfYear, for: newYearWeek) else { return false }
        return !Calendar.current.isDate(week.start, equalTo: week.end.addingTimeInterval(-1), toGranularity: .year)
    }()

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollViews(in: $0) }
    }

    @Test(arguments: [airFullScreen, standardFullScreen, pro16FullScreen])
    func wholeTeachingDayFitsInFullScreenWithoutScrolling(size: CGSize) async throws {
        try await withHome(size: size) { host in
            let overflowing = overflowingScrolls(in: host)
            #expect(overflowing.isEmpty, "Home scrolls vertically at \(Int(size.width))×\(Int(size.height)) (viewport of content): \(overflowing)")
        }
    }

    private func overflowingScrolls(in host: NSView) -> [String] {
        scrollViews(in: host).filter {
            ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 0.5
        }.map { "\($0.contentView.bounds.height) of \($0.documentView?.frame.height ?? 0)" }
    }

    /// Around New Year the label's own row takes 24 pt that Home does not count, so at 1440×900 the day scrolls.
    @Test(.enabled(if: weekCrossesNewYear)) func wholeTeachingDayFitsInTheNewYearWeek() async throws {
        try await withHome(size: Self.standardFullScreen, now: Self.newYearWeek) { host in
            let overflowing = overflowingScrolls(in: host)
            withKnownIssue("The month label's own row is missing from Home's height") {
                #expect(overflowing.isEmpty, "Home scrolls vertically: \(overflowing)")
            }
        }
    }

    /// The lecture card's height and the schedule grid's viewport height, as laid out.
    private func columnHeights(in host: NSView) throws -> (card: CGFloat, grid: CGFloat) {
        let scrolls = scrollViews(in: host)
        // The outer column scroll and the card share the left column's width; the card is the shorter.
        let outer = try #require(scrolls.filter { $0.frame.width > 400 }.max { $0.frame.height < $1.frame.height })
        let card = try #require(scrolls.filter { abs($0.frame.width - outer.frame.width) < 1 && $0 !== outer }
            .min { $0.frame.height < $1.frame.height })
        // The schedule's content sits inset on both sides of the card. Compare the clip width, not the frame: with
        // always-visible (legacy) scrollers, as on a Mac without a trackpad, a grid taller than its viewport adds
        // its scroller to the frame, while the content stays the same width.
        let grid = try #require(scrolls.first {
            abs($0.contentView.frame.width - (card.frame.width - 2 * NewHomeScheduleLayout.inset)) < 1
        })
        return (card.frame.height, grid.frame.height)
    }

    /// A window the owner makes shorter takes height from the card and the schedule alike; at full
    /// screen on a 13-inch Air the card is whole and so is the 08–18 day.
    @Test func shorterWindowsShrinkTheCardAndTheScheduleInEqualMeasure() async throws {
        let full = NewUITokens.lectureHeight
        var wholeDay: CGFloat?
        for height in [Self.airFullScreen.height, 800, 700, 600] {
            try await withHome(size: CGSize(width: Self.airFullScreen.width, height: height)) { host in
                let heights = try columnHeights(in: host)
                if height == Self.airFullScreen.height {
                    #expect(heights.card == full, "the card is whole at 1470×924")
                    wholeDay = heights.grid
                    #expect(heights.grid >= 10 * NewHomeScheduleLayout.hourHeight, "08–18 is cut at 1470×924")
                    return
                }
                let day = try #require(wholeDay)
                #expect(heights.card < full, "the card keeps its height at \(Int(height)) pt")
                #expect(heights.grid < day, "the schedule keeps its height at \(Int(height)) pt")
                #expect(heights.card >= NewHomeColumnHeights.cardMinimum - 0.5)
                if heights.card > NewHomeColumnHeights.cardMinimum + 0.5 {
                    #expect(abs((full - heights.card) - (day - heights.grid)) <= 1,
                            "at \(Int(height)) pt the card gave up \(full - heights.card), the schedule \(day - heights.grid)")
                }
            }
        }
    }

    @Test(arguments: [
        (space: 900.0, need: 414.0, card: 368.0, schedule: 532.0),
        (space: 782.0, need: 414.0, card: 368.0, schedule: 414.0),
        (space: 682.0, need: 414.0, card: 318.0, schedule: 364.0),
        (space: 500.0, need: 414.0, card: 240.0, schedule: 260.0),
        (space: 100.0, need: 414.0, card: 240.0, schedule: 0.0),
        (space: 500.0, need: 0.0, card: 368.0, schedule: 132.0),
    ])
    func columnSplitKeepsTheCardWholeUntilTheDayStopsFittingThenSharesTheShortfall(
        space: Double, need: Double, card: Double, schedule: Double
    ) {
        let split = NewHomeColumnHeights.split(space: space, scheduleNeed: need)
        #expect(split == NewHomeColumnHeights.Split(card: card, schedule: schedule))
    }

    private func withHome(size: CGSize, now: Date = ordinaryDay, _ body: (NSView) throws -> Void) async throws {
        let suite = "NewHomeFit-\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { discardTestDefaults(preferences, suite: suite) }
        preferences.set(true, forKey: HomeInterface.preferenceKey)
        try await withTestModel(transport: TeachingDayTransport(weekends: true, now: now)) { model in
            await model.refreshAll()
            model.navigation.show(.home)
            let host = NSHostingView(rootView: MainView(fixedNow: now)
                .environment(model).environment(model.navigation).environment(Updater())
                .defaultAppStorage(preferences)
                // How wide a month label is, and so whether it needs its own row, follows the language.
                .environment(\.locale, Locale(identifier: "en_US"))
                .frame(width: size.width, height: size.height))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(600))
            host.layoutSubtreeIfNeeded()
            try body(host)
        }
    }
}
