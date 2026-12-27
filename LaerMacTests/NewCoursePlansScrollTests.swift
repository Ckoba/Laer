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
            await MainActor.run { NewCoursePlanPositions.drawsRest = false }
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
        // Plans far from the window take a new width a moment after the others. The three passes begin once they have it.
        still = total == last && NewCourseRenders.positions?.isCatchingUp != true ? still + 1 : 0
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
            // Without these two the list may never have seen the change, and nothing redrawn would prove nothing.
            @MainActor func showsDateOrder() -> Bool {
                AccessibilityTree.first(in: host) {
                    AccessibilityTree.label(of: $0) == "Date" && $0.isAccessibilitySelected?() == true
                } != nil
            }
            @MainActor func showsPins() -> Bool {
                AccessibilityTree.first(in: host) { AccessibilityTree.label(of: $0) == "Pinned" } != nil
            }
            // A setting redraws the list and no file row on screen.
            try #require(!showsDateOrder() && !showsPins())
            var before = Self.plansBuilt()
            NewCourseRenders.reset()
            UserDefaults.standard.set("date", forKey: "coursePlansOverviewOrder")
            await waitUntil { host.layoutSubtreeIfNeeded(); return showsDateOrder() }
            try #require(showsDateOrder(), "the overview never took the new order")
            try await settle()
            Self.expectNoFileRowRedrawn(heldBefore: before)
            #expect(NewCourseRenders.counts[.openLabel, default: 0] == 0, "\(NewCourseRenders.counts)")

            // Pinning redraws the pin alone: no plan the list held, nor a file row in them. The pinned group pushes
            // the list down, so plans above come into view and are built, their file rows drawn for the first time.
            before = Self.plansBuilt()
            try #require(before.contains(1_040), "plan 1040 is not built: \(before.sorted())")
            NewCourseRenders.reset()
            UserDefaults.standard.set("1040", forKey: key)
            await waitUntil { host.layoutSubtreeIfNeeded(); return showsPins() }
            try #require(showsPins(), "the list never showed the pinned plan")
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

    /// Page Down, Page Up, Space, Home and End scroll the list, a page at a time below what covers its top.
    @Test func theScrollKeysMoveTheListAPageAtATime() async throws {
        try await withTestModel(transport: LongCourse.transport(allFuture: true)) { model in
            let (_, window) = try await hostLandedPlans(model: model)
            defer { window.contentView = nil }
            let list = try #require(NewCourseRenders.positions?.scrollView as? NewCoursePlansScrollView), clip = list.contentView
            @MainActor func press(_ key: KeyEquivalent, shift: Bool = false, until arrived: @MainActor () -> Bool) async throws {
                #expect(list.scroll(with: key, shift: shift))
                for _ in 0..<1_000 where list.isGliding { try await Task.sleep(for: .milliseconds(5)) }
                #expect(arrived(), "\(key.character.unicodeScalars.first?.value ?? 0) left the list at \(clip.bounds.minY)")
            }
            let height = clip.bounds.height, end = try #require(list.documentView).frame.height - height
            try await press(.home) { clip.bounds.minY < 0.5 }
            try await press(.pageDown) { clip.bounds.minY > height / 2 }
            let page = clip.bounds.minY
            #expect(page < height, "a page skips nothing")
            try await press(.space) { clip.bounds.minY > page + height / 2 }
            try await press(.space, shift: true) { abs(clip.bounds.minY - page) < 1 }
            // Twice in a row is two whole pages, though the first is still on its way.
            #expect(list.scroll(with: .pageDown, shift: false))
            try await press(.pageDown) { abs(clip.bounds.minY - 3 * page) < 1 }
            try await press(.end) { abs(clip.bounds.minY - end) < 1 }
            try await press(.pageUp) { clip.bounds.minY < end - height / 2 }
            #expect(!list.scroll(with: "a", shift: false))
        }
    }

    /// At each step the whole list used to be laid out again, and at each new plan an open overview scrolled to a row that
    /// was already in view. Both took most of a scroll's frame.
    @Test(arguments: NewCourseOverviewOrder.allCases)
    func aScrollLeavesTheListAndAnOverviewThatShowsTheMarkAlone(order: NewCourseOverviewOrder) async throws {
        UserDefaults.standard.set(order.rawValue, forKey: "coursePlansOverviewOrder")
        defer { UserDefaults.standard.removeObject(forKey: "coursePlansOverviewOrder") }
        try await withTestModel(transport: LongCourse.transport(longNotes: true)) { model in
            let (host, window) = try await hostLandedPlans(model: model)
            defer { window.contentView = nil }
            let positions = try #require(NewCourseRenders.positions)
            let clip = try #require(positions.scrollView?.contentView), start = clip.bounds.minY
            @MainActor func scroll(from: Int, to: Int) async throws {
                for step in from...to {
                    clip.scroll(to: CGPoint(x: 0, y: start + CGFloat(step) * 20))
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(1))
                    host.layoutSubtreeIfNeeded()
                }
            }
            positions.liveScroll(true)
            NewCourseRenders.reset()
            try await scroll(from: 1, to: 60)
            #expect(NewCourseRenders.counts[.currentMark, default: 0] >= 3, "\(NewCourseRenders.counts)")
            #expect(NewCourseRenders.counts[.list, default: 0] == 0, "\(NewCourseRenders.counts)")
            #expect(NewCourseRenders.counts[.overviewScroll, default: 0] == 0, "\(NewCourseRenders.counts)")

            @MainActor func overview(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView, scroll !== positions.scrollView, scroll.frame.width < 400 { return scroll }
                return view.subviews.lazy.compactMap(overview).first
            }
            // A mark that leaves the overview brings it along only once the list has come to rest, and then once.
            let list = try #require(overview(host)), place = list.contentView.bounds.minY
            for step in 61...250 {
                try await scroll(from: step, to: step)
                try #require(list.contentView.bounds.minY == place, "the overview moved at step \(step) of the scroll")
            }
            #expect(NewCourseRenders.counts[.overviewScroll, default: 0] == 0, "\(NewCourseRenders.counts)")
            let mark = try #require(positions.current)
            positions.liveScroll(false)
            let panel = window.convertToScreen(list.convert(list.bounds, to: nil))
            @MainActor func marked() -> CGRect? {
                AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "course.overview.plan.\(mark)" }?.accessibilityFrame?()
            }
            await waitUntil { host.layoutSubtreeIfNeeded(); return marked().map(panel.contains) == true }
            let row = try #require(marked(), "the overview lost plan \(mark)")
            #expect(panel.contains(row), "plan \(mark) at \(row), outside \(panel)")
            #expect(NewCourseRenders.counts[.overviewScroll, default: 0] == 1, "\(NewCourseRenders.counts)")

            // Nor does it move while a jump glides to its plan, which it then shows.
            let glides = try #require(positions.scrollView as? NewCoursePlansScrollView), left = list.contentView.bounds.minY
            let target = try #require(positions.tops.min { $0.value < $1.value }?.key)
            positions.mark(target)
            positions.jump(to: NewCoursePlansTracker.planMarker(target), isRow: true, plan: target, glide: .default)
            try #require(glides.isGliding)
            while glides.isGliding {
                #expect(list.contentView.bounds.minY == left, "the overview moved during the glide")
                try await Task.sleep(for: .milliseconds(5))
                host.layoutSubtreeIfNeeded()
            }
            @MainActor func shown() -> Bool {
                let row = AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "course.overview.plan.\(target)" }
                return (row?.accessibilityFrame?()).map(panel.contains) == true
            }
            await waitUntil { host.layoutSubtreeIfNeeded(); return shown() }
            #expect(shown() && positions.current == target, "the overview does not show plan \(target)")
            try await quietRenders(in: host)
            try await scroll(from: 250, to: 250)

            positions.liveScroll(true)

            // What a scroll put off is done once it rests, and plans that grow meanwhile do not wait for that.
            let height = try #require(positions.scrollView?.documentView).frame.height
            positions.setDescriptions(true)
            host.layoutSubtreeIfNeeded()
            #expect(try #require(positions.scrollView?.documentView).frame.height > height + 1_000)
            try await quietRenders(in: host)
            try await scroll(from: 250, to: 252)
            NewCourseRenders.reset()
            positions.liveScroll(false)
            try await quietRenders(in: host)
            #expect(NewCourseRenders.counts[.list, default: 0] > 0, "\(NewCourseRenders.counts)")
        }
    }

    /// The next topic's heading comes up whole, pushes the last one out and is the pinned one from then on. It used to go
    /// under the cover below the head and be gone until it reached its place, so for a while no topic was named.
    /// Looked at in the picture of the list: beside the course's name in a wide pane, under the controls in a narrow one.
    @Test(arguments: [1180, 620] as [CGFloat], [false, true])
    func aHeadingIsNeverCutWhileItTakesThePinnedPlace(width: CGFloat, isFolded: Bool) async throws {
        try await withTestModel(transport: LongCourse.transport()) { model in
            // The topic before it folded: its heading passes through, and is held only while the next pushes it on.
            let folds = CoursePreference.foldedTopics.key(courseId: LongCourse.courseId, account: model.accountKey)
            defer { UserDefaults.standard.removeObject(forKey: folds) }
            if isFolded { UserDefaults.standard.set("t504", forKey: folds) }
            let (host, window) = try await hostLandedPlans(model: model, width: width)
            defer { window.contentView = nil }
            window.appearance = NSAppearance(named: .darkAqua)
            try await quietRenders(in: host)
            let positions = try #require(NewCourseRenders.positions)
            let list = try #require(positions.scrollView as? NewCoursePlansScrollView), clip = list.contentView
            let pin = list.chrome.pinTop, height = NewCourseMetrics.topicHeaderHeight
            #expect((width > 1000) == (list.chrome.place == .head))
            try #require(list.isFlipped)
            // A topic with others before and after it, both headings by their places in the list.
            let marker = try #require(positions.headerTops.sorted { $0.value < $1.value }.dropFirst(4).first?.key)
            let content = try #require(positions.headerTops[marker]) + clip.bounds.minY + list.chrome.inset

            /// The marks of a heading whose top is this far below the list's.
            @MainActor func ink(at top: CGFloat) throws -> Int {
                let area = CGRect(x: 0, y: top, width: list.bounds.width - 20, height: height)
                let picture = try #require(list.bitmapImageRepForCachingDisplay(in: area))
                list.cacheDisplay(in: area, to: picture)
                // Light words in the dark look, over the cover's canvas or over none: the list by itself has no ground.
                var marks = 0
                for y in 0..<picture.pixelsHigh { for x in 0..<picture.pixelsWide {
                    if let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.brightnessComponent * color.alphaComponent > 0.5 { marks += 1 }
                } }
                return marks
            }
            /// Scrolls until the topic's heading would sit at `top` if nothing held it.
            @MainActor func scroll(to top: CGFloat) async {
                clip.scroll(to: CGPoint(x: 0, y: content - top))
                for _ in 0..<3 { host.layoutSubtreeIfNeeded(); await Task.yield() }
            }
            await scroll(to: pin + 160)
            let whole = try ink(at: pin + 160)
            try #require(whole > 100)
            // Down through the change, then back up through it.
            let places = Array(stride(from: pin + 80, through: pin - 40, by: -4))
            for top in places + places.reversed() {
                await scroll(to: top)
                let marks = try ink(at: max(top, pin))
                #expect(marks > whole * 9 / 10, "\(Int(top - pin)) pt before its place, \(marks) of the heading's \(whole) marks show")
            }

            // Still on its way up over the cover, it takes the click.
            await scroll(to: pin + NewCoursePlansChrome.push / 2)
            let middle = CGPoint(x: list.bounds.midX, y: pin + NewCoursePlansChrome.push / 2 + height / 2)
            let hit = try #require(list.hitTest(list.convert(middle, to: list.superview)))
            #expect(!hit.isDescendant(of: clip), "a click on the heading reaches what the cover hides")
        }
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

    private func hostLandedPlans(model: AppModel, width: CGFloat = 1180, waitsForLanding: Bool = true) async throws -> (NSHostingView<some View>, NSWindow) {
        await model.refreshCourses()
        let course = try #require(model.courses.first { $0.courseId == LongCourse.courseId })
        await model.loadPlans(courseId: course.courseId)
        await model.loadTopics(courseId: course.courseId)
        #expect(model.plans[course.courseId]?.count == LongCourse.topicCount * LongCourse.plansPerTopic)
        model.navigation.selectCourseTab(.plans, courseId: course.courseId)
        let size = CGSize(width: width, height: 760)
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
