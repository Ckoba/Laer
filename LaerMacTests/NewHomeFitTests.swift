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

    @Test(arguments: [airFullScreen, standardFullScreen, pro16FullScreen])
    func wholeTeachingDayFitsInFullScreenWithoutScrolling(size: CGSize) async throws {
        try await withHome(size: size) { host in
            let overflowing = overflowingScrolls(in: host)
            #expect(overflowing.isEmpty, "Home scrolls vertically at \(Int(size.width))×\(Int(size.height)) (viewport of content): \(overflowing)")
        }
    }

    private func overflowingScrolls(in host: NSView) -> [String] {
        host.views(NSScrollView.self).filter {
            ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 0.5
        }.map { "\($0.contentView.bounds.height) of \($0.documentView?.frame.height ?? 0)" }
    }

    /// Around New Year the month label takes a row of its own, 24 pt more than in other weeks.
    @Test(.enabled(if: weekCrossesNewYear)) func wholeTeachingDayFitsInTheNewYearWeek() async throws {
        try await withHome(size: Self.standardFullScreen, now: Self.newYearWeek) { host in
            let overflowing = overflowingScrolls(in: host)
            #expect(overflowing.isEmpty, "Home scrolls vertically: \(overflowing)")
        }
    }

    @Test(arguments: [
        (space: 900.0, need: 414.0, card: 300.0, schedule: 600.0),
        (space: 714.0, need: 414.0, card: 300.0, schedule: 414.0),
        (space: 614.0, need: 414.0, card: 250.0, schedule: 364.0),
        (space: 500.0, need: 414.0, card: 240.0, schedule: 260.0),
        (space: 100.0, need: 414.0, card: 240.0, schedule: 0.0),
        (space: 500.0, need: 0.0, card: 300.0, schedule: 200.0),
    ])
    func columnSplitKeepsTheCardWholeUntilTheDayStopsFittingThenSharesTheShortfall(
        space: Double, need: Double, card: Double, schedule: Double
    ) {
        let split = NewHomeColumnHeights.split(space: space, scheduleNeed: need)
        #expect(split == NewHomeColumnHeights.Split(card: card, schedule: schedule))
    }

    private func withHome(size: CGSize, now: Date = ordinaryDay, _ body: (NSView) throws -> Void) async throws {
        let (preferences, suite) = try makeTestDefaults("NewHomeFit")
        defer { discardTestDefaults(preferences, suite: suite) }
        try await withTestModel(transport: TeachingDayTransport(weekends: true, now: now)) { model in
            await model.refreshAll()
            model.navigation.show(.home)
            let host = NSHostingView(rootView: MainView(fixedNow: now)
                .environment(model).environment(model.navigation).environment(Updater())
                .defaultAppStorage(preferences)
                // How wide a month label is, and so whether it needs its own row, follows the language.
                .environment(\.locale, Locale(identifier: "en_US"))
                .frame(width: size.width, height: size.height))
            let window = unshownWindow(host, size.width, size.height, .borderless, deferred: true)
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(600))
            host.layoutSubtreeIfNeeded()
            try body(host)
        }
    }
}
