import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// Serializes Plans hosting suites across process-wide `NewCourseRenders` and shared defaults keys so
/// parallel Swift Testing runs cannot race with one another.
private actor NewCourseRenderLock {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func withLock(_ function: @Sendable () async throws -> Void) async rethrows {
        await acquire()
        defer { release() }
        try await function()
    }

    private func acquire() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
        } else {
            locked = false
        }
    }
}

private let sharedCourseRenderLock = NewCourseRenderLock()

struct SerializedCourseRendersTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else {
            try await function()
            return
        }
        try await sharedCourseRenderLock.withLock {
            // What the last test left open or shown is remembered, so each starts from the defaults.
            for key in ["coursePlansOverviewOpen", "coursePlansShowDescriptions"] { UserDefaults.standard.removeObject(forKey: key) }
            try await function()
        }
    }
}

extension Trait where Self == SerializedCourseRendersTrait {
    static var serializedCourseRenders: Self { Self() }
}

/// Waits until the Plans list specs read is the one inside `host` (a list an earlier spec let go of can still
/// be drawn), its rows have reported where they sit, it has landed and no jump is still being aimed. Before the
/// first rows report the list has no landing plan to wait for, so that alone would pass at once. It waits on the
/// list, not for a while, so a busy Mac takes as long as it needs. `holdsPlans` false for a list that shows none
/// (a search that matches nothing). Nil if that never happens.
@MainActor func landedPlans(in host: NSView, holdsPlans: Bool = true) async throws -> NewCoursePlanPositions? {
    for _ in 0..<2_000 {
        host.layoutSubtreeIfNeeded()
        if let positions = NewCourseRenders.positions, positions.scrollView?.isDescendant(of: host) == true,
           !holdsPlans || (!positions.tops.isEmpty && positions.tops.keys.contains(where: positions.isDrawn)),
           !positions.awaitsLanding, positions.pendingJump == nil {
            host.layoutSubtreeIfNeeded()
            return positions
        }
        try await Task.sleep(for: .milliseconds(5))
    }
    return nil
}

/// Waits until three layout passes in a row draw and report nothing, so counts taken after it start from a list
/// that has finished landing rather than from a guess at how long landing takes.
@MainActor func quietRenders(in host: NSView, ignoring: Set<NewCourseRenders.Part> = []) async throws {
    var last = -1
    var still = 0
    for _ in 0..<300 {
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        let total = NewCourseRenders.counts.reduce(0) { ignoring.contains($1.key) ? $0 : $0 + $1.value }
        still = total == last ? still + 1 : 0
        if still == 3 { return }
        last = total
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("the Plans list kept drawing: \(NewCourseRenders.counts)")
}

/// Headless: scrolling a long course's Plans list.
@MainActor
@Suite(.serialized, .serializedCourseRenders)
struct NewCoursePlansScrollTests {
    /// As plans pass under the head the overview marks the one in view, and no plan or file row redraws
    /// or is measured again.
    @Test func scrollingPastPlansRedrawsOnlyTheOverview() async throws {
        let model = await AppModel.forTesting(transport: LongCourse.transport())
        do {
            try await checkScrolling(model: model)
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    /// Pinning a plan or changing a setting redraws the list and its plans, but no file row: a row reads
    /// nothing that changed, and none asks the system for the app that opens its file, which the Open
    /// item of the row's menu names only when the menu opens.
    @Test func unrelatedListRedrawsLeaveFileRowsAlone() async throws {
        let model = await AppModel.forTesting(transport: LongCourse.transport())
        let key = CoursePreference.pinnedPlans.key(courseId: LongCourse.courseId, account: model.accountKey)
        do {
            let (host, window) = try await hostLandedPlans(model: model)
            defer { window.contentView = nil }
            func settle() async throws {
                for _ in 0..<5 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(2))
                }
            }
            // A setting redraws the list and no file row on screen.
            var before = Self.plansBuilt()
            NewCourseRenders.reset()
            UserDefaults.standard.set("date", forKey: "coursePlansOverviewOrder")
            try await settle()
            Self.expectNoFileRowRedrawn(heldBefore: before)
            #expect(NewCourseRenders.counts[.openLabel, default: 0] == 0, "\(NewCourseRenders.counts)")

            // Pinning redraws the pin alone: no plan the list held, nor a file row in them. The pinned group pushes
            // the list down, so plans above come into view and are built, their file rows drawn for the first time.
            before = Self.plansBuilt()
            try #require(before.contains(1_040), "plan 1040 is not built: \(before.sorted())")
            NewCourseRenders.reset()
            UserDefaults.standard.set("1040", forKey: key)
            try await settle()
            let redrawn = Set((NewCourseRenders.itemCounts[.plan] ?? [:]).keys.compactMap(Int.init)).intersection(before.intersection(Self.plansBuilt()))
            #expect(redrawn.isEmpty, "redrew \(redrawn.sorted()) of the plans held throughout")
            Self.expectNoFileRowRedrawn(heldBefore: before)
            #expect(NewCourseRenders.counts[.openLabel, default: 0] == 0, "\(NewCourseRenders.counts)")
        } catch {
            UserDefaults.standard.removeObject(forKey: "coursePlansOverviewOrder")
            UserDefaults.standard.removeObject(forKey: key)
            await model.cleanupForTesting()
            throw error
        }
        UserDefaults.standard.removeObject(forKey: "coursePlansOverviewOrder")
        UserDefaults.standard.removeObject(forKey: key)
        await model.cleanupForTesting()
    }

    /// Loading another course's plans, opening a plan in another course and opening a file redraw no plan
    /// in this list, and opening a file redraws at most the file rows it selects and deselects.
    @Test func unrelatedModelChangesLeaveThePlansAlone() async throws {
        let model = await AppModel.forTesting(transport: LongCourse.transport())
        do {
            let (host, window) = try await hostLandedPlans(model: model)
            defer { window.contentView = nil }
            func settle() async throws {
                for _ in 0..<5 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(2))
                }
            }
            NewCourseRenders.reset()
            await model.loadPlans(courseId: 99, force: true)
            await model.loadTopics(courseId: 99, force: true)
            try await settle()
            #expect(NewCourseRenders.counts[.plan, default: 0] == 0, "another course's plans: \(NewCourseRenders.counts)")
            #expect(NewCourseRenders.counts[.file, default: 0] == 0, "another course's plans: \(NewCourseRenders.counts)")

            let other = try #require(model.plans[99]?.first)
            NewCourseRenders.reset()
            model.navigation.open(other, courseId: 99)
            try await settle()
            #expect(NewCourseRenders.counts[.plan, default: 0] == 0, "a plan in another course: \(NewCourseRenders.counts)")
            model.navigation.selectCourseTab(.plans, courseId: LongCourse.courseId)

            let shown = try #require(NewCourseRenders.positions?.tops.keys.sorted().first)
            let element = try #require(model.plans[LongCourse.courseId]?.first { $0.planId == shown }?.elements?.first
                ?? model.plans[LongCourse.courseId]?.first { ($0.elements?.count ?? 0) > 0 && NewCourseRenders.positions?.tops[$0.planId] != nil }?.elements?.first)
            let resource = Resource(planElement: element, courseId: LongCourse.courseId)
            try await settle()
            NewCourseRenders.reset()
            model.viewerItem = ViewerItem(id: resource.id, title: resource.title, fileURL: nil)
            try await settle()
            model.viewerItem = ViewerItem(id: resource.id, title: resource.title, fileURL: URL(fileURLWithPath: "/dev/null"))
            try await settle()
            #expect(NewCourseRenders.counts[.plan, default: 0] == 0, "opening a file: \(NewCourseRenders.counts)")
            #expect(NewCourseRenders.counts[.file, default: 0] <= 2, "opening a file: \(NewCourseRenders.counts)")
            model.viewerItem = nil
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    /// The plans the lazy list holds.
    private static func plansBuilt() -> Set<Int> { Set(NewCourseRenders.positions?.tops.keys.map { $0 } ?? []) }

    /// The plans each file row drawn since the counts were reset belongs to, once per drawing.
    private static func drawnFileRowPlans() -> [Int] {
        (NewCourseRenders.itemCounts[.file] ?? [:]).flatMap { item, count in
            // "<resource> <element> <web>": a file's element id is its plan's index times 100 plus its own.
            Array(repeating: LongCourse.planID(ofElement: Int(item.split(separator: " ")[1]) ?? 0), count: count)
        }
    }

    /// No file row is drawn in a plan the list held throughout. The list may build or measure other plans
    /// meanwhile; their rows are drawn for the first time.
    private static func expectNoFileRowRedrawn(heldBefore before: Set<Int>, sourceLocation: SourceLocation = #_sourceLocation) {
        let held = before.intersection(plansBuilt())
        #expect(!held.isEmpty, "no plan held throughout", sourceLocation: sourceLocation)
        #expect(drawnFileRowPlans().allSatisfy { !held.contains($0) },
                "drew \(NewCourseRenders.itemCounts[.file] ?? [:]) with \(held.sorted()) held", sourceLocation: sourceLocation)
    }

    /// Landing on a plan that sits in a folded topic opens that topic and leaves the others folded.
    @Test func landingInAFoldedTopicOpensIt() async throws {
        let model = await AppModel.forTesting(transport: LongCourse.transport())
        let key = CoursePreference.foldedTopics.key(courseId: LongCourse.courseId, account: model.accountKey)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        do {
            await model.refreshCourses()
            await model.loadPlans(courseId: LongCourse.courseId)
            await model.loadTopics(courseId: LongCourse.courseId)
            let layout = NewCoursePlansLayout.make(
                plans: model.plans[LongCourse.courseId] ?? [], topics: model.topics[LongCourse.courseId] ?? [], now: Date(),
                zones: .init(school: model.profileTimeZone)
            )
            let landing = try #require(layout.landingPlanID)
            let landingTopic = try #require(layout.section(containing: landing)?.foldKey)
            UserDefaults.standard.set(NewCourseCollapsedTopics.encode(layout.foldableKeys()), forKey: key)
            let (host, window) = try await hostLandedPlans(model: model, waitsForLanding: false)
            defer { window.contentView = nil }
            for _ in 0..<40 where NewCourseCollapsedTopics.decode(UserDefaults.standard.string(forKey: key) ?? "").contains(landingTopic) {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
            }
            let left = NewCourseCollapsedTopics.decode(UserDefaults.standard.string(forKey: key) ?? "")
            #expect(!left.contains(landingTopic))
            #expect(left == layout.foldableKeys().subtracting([landingTopic]))
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    private func hostLandedPlans(model: AppModel, waitsForLanding: Bool = true) async throws -> (NSHostingView<some View>, NSWindow) {
        await model.refreshCourses()
        let course = try #require(model.courses.first { $0.courseId == LongCourse.courseId })
        await model.loadPlans(courseId: course.courseId)
        await model.loadTopics(courseId: course.courseId)
        #expect(model.plans[course.courseId]?.count == LongCourse.topicCount * LongCourse.plansPerTopic)
        model.navigation.selectCourseTab(.plans, courseId: course.courseId)
        let size = CGSize(width: 1180, height: 760)
        let host = NSHostingView(rootView: NewCourseView(course: course)
            .environment(model).environment(model.navigation)
            .transaction { $0.disablesAnimations = true }
            .frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        for _ in 0..<40 {
            host.layoutSubtreeIfNeeded()
            if !waitsForLanding { break }
            if let found = Self.scrollView(in: host), found.contentView.bounds.minY > 400 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        if waitsForLanding { _ = try #require(try await landedPlans(in: host), "the list did not land") }
        try await quietRenders(in: host)
        return (host, window)
    }

    private func checkScrolling(model: AppModel) async throws {
        let (host, window) = try await hostLandedPlans(model: model)
        defer { window.contentView = nil }
        let scroll = try #require(Self.scrollView(in: host))
        let start = scroll.contentView.bounds.minY
        try #require(start > 400, "the list did not land")

        NewCourseRenders.reset()
        // 3,000 pt in 20 pt steps passes about a dozen plans.
        for step in 1...150 {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: start + CGFloat(step) * 20))
            scroll.reflectScrolledClipView(scroll.contentView)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(1))
            host.layoutSubtreeIfNeeded()
        }
        #expect(scroll.contentView.bounds.minY == start + 3_000)
        #expect(NewCourseRenders.counts[.currentMark, default: 0] >= 8, "\(NewCourseRenders.counts)")
        // Plans coming into view are drawn once; none already drawn is drawn again. Only the plans the list
        // has built report where they are, a handful per scrolled frame rather than all 80.
        #expect(NewCourseRenders.most(.plan) <= 1, "\(NewCourseRenders.itemCounts[.plan] ?? [:])")
        #expect(NewCourseRenders.most(.file) <= 1, "\(NewCourseRenders.itemCounts[.file] ?? [:])")
        #expect(NewCourseRenders.counts[.planPosition, default: 0] <= 150 * 2 * 12, "\(NewCourseRenders.counts)")
        // The plan in view and the head's topic are worked out once a pass, not once per plan that moved.
        #expect(NewCourseRenders.counts[.settle, default: 0] <= 150 * 2, "\(NewCourseRenders.counts)")
        // 3,000 pt brings about a dozen plans into view, and only those are drawn.
        #expect(NewCourseRenders.counts[.plan, default: 0] <= 16, "\(NewCourseRenders.counts)")
        #expect(!window.isVisible)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.documentView.map({ $0.frame.height > 1_000 }) == true { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}

/// A long synthetic course: ten topics of eight plans three days apart, up to eleven files each, today
/// in the middle. Synthetic text, host `example.itslearning.com`.
enum LongCourse {
    static let courseId = 41
    static let topicCount = 10
    static let plansPerTopic = 8

    /// `allPast` moves every plan before today, so the list lands on the last one; `allFuture` moves every plan after
    /// today, so it opens at the top. `longNotes` gives every
    /// plan a note of about a thousand characters, as some courses write, which makes plans tall.
    /// The plan a file's element belongs to.
    static func planID(ofElement element: Int) -> Int { 1_000 + element / 100 }

    static func plans(allPast: Bool = false, allFuture: Bool = false, longNotes: Bool = false) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = FixtureResponses.profileTimeZone
        let today = calendar.startOfDay(for: Date())
        let total = topicCount * plansPerTopic
        return (0..<total).map { index in
            let topic = index / plansPerTopic + 1
            let offset = allFuture ? index + 1 : index - (allPast ? total + 1 : total / 2)
            let start = today.addingTimeInterval(Double(offset) * 3 * 86_400 + 10.25 * 3600)
            let files = (0..<(index % 12)).map { (index * 100 + $0, "Example reading \(index)-\($0) for the seminar.pdf") }
            let line = "Read the <b>example</b> chapter before class and bring two questions about it. "
            let note = longNotes ? "<p>" + String(repeating: line, count: 12) + "</p>" : index % 3 == 0 ? "<p>\(line)</p>" : nil
            return FixturePlans.plan(
                id: 1_000 + index, title: "Lecture \(index + 1): an example topic in week \(index / 2 + 1)",
                start: start, stop: start.addingTimeInterval(1.75 * 3600), courseId: courseId, description: note,
                topic: (id: 500 + topic, name: "Example topic \(topic)"), resources: files
            )
        }
    }

    static func topics() -> String {
        (1...topicCount).map { #"{"TopicId": \#(500 + $0), "TopicName": "Example topic \#($0)", "FolderId": \#(7_500 + $0)}"# }
            .joined(separator: ",")
    }

    /// `readings`: every plan's own reading list, one citation a line.
    static func transport(
        allPast: Bool = false, allFuture: Bool = false, longNotes: Bool = false, readings: String? = nil
    ) -> RecordingTransport {
        let plans = plans(allPast: allPast, allFuture: allFuture, longNotes: longNotes)
        return specTransport { request in
            switch request.routeTemplate {
            case "courses/v4":
                return .json(FixtureResponses.page(
                    #"{"CourseId": 41, "Title": "Example course", "Url": "/main.aspx?CourseID=41"}"#, count: 1))
            case "course/{id}/plans/all/v1":
                return .json(FixtureResponses.plansPage(plans))
            case "course/{id}/plans/{planId}/v2":
                return readings.map { .json(#"{"fields":[{"headingText":"Readings","text":"\#($0)","isPlainText":true,"type":0}]}"#) }
            case "courses/{id}/topics/v1":
                return .json(FixtureResponses.page(topics(), count: topicCount))
            default:
                return nil
            }
        }
    }
}
