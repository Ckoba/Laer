import AppKit
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// Headless wiring: folding and unfolding a topic with its own chevron in a course shaped like one that hung
/// settles on a real lazy list. Which rows a fold leaves is specified in NewCoursePlansRowsTests.
@MainActor
@Suite(.serialized, .serializedCourseRenders)
struct NewCoursePlansFoldTests {
    private static let size = CGSize(width: 1180, height: 760)

    /// Repeated activation of the current topic's own chevron settles on the final state.
    @Test(arguments: [false, true]) func rapidlyTogglingTheCurrentTopicSettles(animated: Bool) async throws {
        NewCourseMotion.forcePointerForTesting = animated
        defer { NewCourseMotion.forcePointerForTesting = false }
        let model = await AppModel.forTesting(transport: ShapedCourse.transport(.full))
        let key = CoursePreference.foldedTopics.key(courseId: ShapedCourse.courseId, account: model.accountKey)
        UserDefaults.standard.set("t601\nt602", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        do {
            let (host, window, course) = try await hostLanded(model, courseId: ShapedCourse.courseId)
            defer { window.contentView = nil }
            let scroll = try #require(Self.scrollView(in: host))
            for _ in 0..<20 where !Self.chevrons(in: host).contains("t603") {
                try await scrollBy(-500, scroll, host)
            }
            let layout = NewCoursePlansLayout.make(
                plans: model.plans[course.courseId] ?? [], topics: model.topics[course.courseId] ?? [], now: Date(),
                zones: .init(school: model.profileTimeZone)
            )
            let section = try #require(layout.sections.first { $0.topicKey == "t603" })
            let top = try #require(NewCourseRenders.positions?.headerTops["section-\(section.id)"])
            try await scrollBy(top - 100, scroll, host)
            // The plan in view follows once the scroll has settled, which takes longer on a busy Mac: wait for it,
            // with a bound only for a list that never does.
            func inTopic() -> Bool {
                NewCourseRenders.positions?.current.flatMap { layout.section(containing: $0)?.topicKey } == "t603"
            }
            for _ in 0..<1_500 where !inTopic() {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(inTopic(), "the plan in view is not in the topic scrolled to")

            let chevron = try chevron("t603", in: host)
            NewCourseRenders.reset()
            for folded in [true, false, true, false] {
                #expect(chevron.accessibilityPerformPress?() == true)
                #expect(NewCourseCollapsedTopics.decode(UserDefaults.standard.string(forKey: key) ?? "").contains("t603") == folded)
            }
            try await waitForFold(of: Set(section.entries.map(\.id)), folded: false, in: host)
            #expect(Self.chevrons(in: host).contains("t603"))
            #expect(NewCourseRenders.counts[.planPosition, default: 0] < 2_000, "\(NewCourseRenders.counts)")
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    /// What is drawn follows what is laid out, for a click, which animates, as for a key: the next topic stands right under
    /// a folded one, nothing lies over anything else once it is open again, and a plan's opened description moves the
    /// plans below it. The places the list worked out were right all along; the views stayed where they had been.
    @Test(arguments: [false, true]) func whatIsDrawnFollowsAFoldAndAnOpenedDescription(animated: Bool) async throws {
        NewCourseMotion.forcePointerForTesting = animated
        defer { NewCourseMotion.forcePointerForTesting = false }
        try await withTestModel(transport: LongCourse.transport(allFuture: true, longNotes: true)) { model in
            let key = CoursePreference.foldedTopics.key(courseId: LongCourse.courseId, account: model.accountKey)
            UserDefaults.standard.removeObject(forKey: key)
            defer { UserDefaults.standard.removeObject(forKey: key) }
            let (host, window, _) = try await hostLanded(model)
            defer { window.contentView = nil }
            let positions = try #require(NewCourseRenders.positions)
            let marker = try #require(positions.headerTops.min { $0.value < $1.value }?.key)
            let topic = try #require(positions.tracker.outline.sections.first { NewCoursePlansTracker.headerMarker(sectionID: $0.id) == marker })
            try expectDrawnInPlace(positions, "before")
            let open = try firstHeadingPicture(positions)
            for folded in [true, false, true, false] {
                positions.heading(marker).act("t501")
                try await waitForFold(of: Set(topic.planIDs), folded: folded, in: host)
                if folded {
                    // A plan on its way out fades as it was drawn, and is let go after.
                    try await settle(host, steps: 1)
                    if positions.motion.isPlaying { #expect(topic.planIDs.contains(where: positions.isDrawn), "the plans went before they had faded") }
                }
                try await waitForMotion(positions, host)
                if folded { #expect(!topic.planIDs.contains(where: positions.isDrawn), "a folded topic's plans are still kept drawn") }
                try expectDrawnInPlace(positions, folded ? "folded" : "unfolded")
                #expect(try (firstHeadingPicture(positions) == open) != folded, "the chevron did not turn")
            }
            let next = try #require(topic.planIDs.dropFirst().first)
            let before = try #require(positions.tops[next])
            let toggle = try #require(AccessibilityTree.first(in: host) {
                $0.accessibilityIdentifier?() == "course.description.\(topic.planIDs[0])"
            }, "no description to open")
            #expect(toggle.accessibilityPerformPress?() == true)
            for _ in 0..<200 where positions.tops[next] == before { try await settle(host, steps: 1) }
            try #require(positions.tops[next] != before, "the description never opened")
            try await waitForMotion(positions, host)
            try expectDrawnInPlace(positions, "with a description open")
        }
    }

    /// Until no animation plays in the list, and it draws no more.
    private func waitForMotion(_ positions: NewCoursePlanPositions, _ host: NSView) async throws {
        for _ in 0..<100 where positions.motion.isPlaying { try await settle(host, steps: 1) }
        #expect(!positions.motion.isPlaying, "the list's animation never ended")
        try await settle(host)
    }

    private func views<V: NSView>(_ view: NSView, _: V.Type) -> [V] {
        ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { views($0, V.self) }
    }

    /// Every heading and every plan near the window has its view where the list has its place.
    private func expectDrawnInPlace(_ positions: NewCoursePlanPositions, _ when: String) throws {
        let document = try #require(positions.scrollView?.documentView)
        func top(_ view: NSView) -> CGFloat { document.convert(view.bounds, from: view).minY }
        // The list's own places start below the head's band.
        func isOff(_ drawn: CGFloat, _ place: CGFloat, _ bleed: CGFloat) -> Bool { abs(drawn + bleed - place - NewCourseHead.band) > 1 }
        let plans = views(document, NewCoursePlanHostView.self).compactMap { view in view.drawnBlock.map { ($0, top(view)) } }
        #expect(!plans.isEmpty, "no plan is drawn \(when)")
        for (block, drawn) in plans {
            let place = try #require(positions.tracker.planMarkerOffsets[block.entry.id], "plan \(block.entry.id) is drawn \(when) and not in the list")
            #expect(!isOff(drawn, place, block.bleed), "\(when), plan \(block.entry.id) is drawn at \(drawn), its place is \(place)")
        }
        let headings = views(document, NewCoursePlansOwnRowView.self).map(top).sorted()
        let places = positions.tracker.headerOffsets.values.sorted()
        #expect(headings.count == places.count)
        for (drawn, place) in zip(headings, places) {
            #expect(!isOff(drawn, place, NewCoursePlansOwnRowView.bleed), "\(when), a heading is drawn at \(drawn), its place is \(place)")
        }
    }

    private func firstHeadingPicture(_ positions: NewCoursePlanPositions) throws -> Data {
        let document = try #require(positions.scrollView?.documentView)
        let view = try #require(views(document, NewCoursePlansOwnRowView.self).min {
            document.convert($0.bounds, from: $0).minY < document.convert($1.bounds, from: $1).minY
        })
        // Only the chevron: folded, the heading also says what it holds.
        let chevron = CGRect(x: 0, y: 0, width: NewCoursePlansOwnRowView.sideReach, height: view.bounds.height)
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: chevron))
        view.cacheDisplay(in: chevron, to: picture)
        return try #require(picture.tiffRepresentation)
    }

    /// Scrolled deep into a topic, its heading pinned at the top, folding it from that heading keeps the header
    /// where it is pinned as its plans fold away, rather than leaving the list wherever the
    /// next topic happens to land. The last topic too, where too little would be left below to scroll there:
    /// the list keeps room at its end instead of dropping the header down the window.
    @Test(arguments: [(false, "t602"), (true, "t602"), (false, "t603"), (true, "t603")])
    func foldingThePinnedTopicKeepsItsHeaderWhereItPins(animated: Bool, topic: String) async throws {
        NewCourseMotion.forcePointerForTesting = animated
        defer { NewCourseMotion.forcePointerForTesting = false }
        let model = await AppModel.forTesting(transport: ShapedCourse.transport(.full))
        let key = CoursePreference.foldedTopics.key(courseId: ShapedCourse.courseId, account: model.accountKey)
        UserDefaults.standard.set("t601", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        do {
            let (host, window, course) = try await hostLanded(model, courseId: ShapedCourse.courseId)
            defer { window.contentView = nil }
            let scroll = try #require(Self.scrollView(in: host))
            let layout = NewCoursePlansLayout.make(
                plans: model.plans[course.courseId] ?? [], topics: model.topics[course.courseId] ?? [], now: Date(),
                zones: .init(school: model.profileTimeZone)
            )
            let marker = "section-\(try #require(layout.sections.first { $0.topicKey == topic }).id)"
            let top = try #require(NewCourseRenders.positions?.headerTops[marker])
            try await scrollBy(top + (topic == "t603" ? 400 : 250), scroll, host)
            let gone = try #require(NewCourseRenders.positions?.headerTops[marker])
            try #require(gone < -100, "the header has not scrolled away: \(gone)")
            // The topic's own heading is pinned at the top of the list: one element, in its pinned place.
            let section = try #require(layout.sections.first { $0.topicKey == topic })
            let pinned = try #require(AccessibilityTree.first(in: host) {
                $0.accessibilityIdentifier?() == "course.topic.\(section.id)"
            }, "no heading for \(topic)")
            #expect(AccessibilityTree.label(of: pinned) == section.name)
            let frame = try #require(pinned.accessibilityFrame?())
            #expect(window.convertFromScreen(frame).maxY >= Self.size.height - NewCourseHead.band - NewCoursePlansChrome.push,
                    "the pinned heading's frame sits at \(window.convertFromScreen(frame))")
            #expect(pinned.accessibilityPerformPress?() == true)
            try await waitForFold(of: try planIDs(ofTopic: topic, in: model), folded: true, in: host)
            try await settle(host)
            for _ in 0..<50 where NewCourseRenders.positions?.pendingJump != nil {
                try await settle(host, steps: 1)
            }
            let folded = try #require(NewCourseRenders.positions?.headerTops[marker])
            #expect(abs(folded - (NewCourseRenders.positions?.headerLine ?? .nan)) <= 0.5, "the folded header sits at \(folded)")
            // Scrolling back up takes any room kept below away with it, and the header moves with the scroll alone.
            let positions = try #require(NewCourseRenders.positions)
            try await scrollBy(-300, scroll, host)
            let up = try #require(positions.headerTops[marker])
            #expect(abs(up - folded - 300) <= 0.5, "the header moved \(up - folded) pt on a 300 pt scroll")
            try await scrollBy(-Self.size.height, scroll, host)
            #expect(positions.endRoom == 0, "\(positions.endRoom) pt of room is left below the list")
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    /// Owner's brief, 21 Dec 2026: the list reaches the canvas's top, and the head's row covers only its name and
    /// controls. A click or a scroll in the row's empty space (between the name and a pinned topic, and between that
    /// topic and the tabs) reaches the list; over the tabs it reaches the tabs.
    @Test(arguments: [false, true]) func theHeadsEmptySpaceBelongsToTheList(overview: Bool) async throws {
        let model = await AppModel.forTesting(transport: ShapedCourse.transport(.full))
        do {
            let (host, window, _) = try await hostLanded(model, courseId: ShapedCourse.courseId, overview: overview)
            defer { window.contentView = nil }
            let scroll = try #require(Self.scrollView(in: host))
            // The scroller's top is the canvas's.
            let top = host.convert(scroll.bounds, from: scroll)
            #expect(abs(top.maxY - Self.size.height) <= 0.5 && top.height >= Self.size.height - 0.5,
                    "the scroller spans \(top) of the \(Self.size.height) pt canvas")
            let tabs = try #require(AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == CourseTab.plans.identifier })
            let tabsX = window.convertFromScreen(try #require(tabs.accessibilityFrame?())).minX
            let row = Self.size.height - NewCourseHead.band / 2
            // With the overview open the list begins at its divider.
            let left = overview ? NewCourseOverview.panelWidth + Space.s12 : Space.pageEdge + NewCourseHead.titleFloor + 40
            // Today and search stand just left of the tabs, so the second point is left of their room.
            for x in [left, tabsX - 320] {
                let hit = try #require(host.hitTest(CGPoint(x: x, y: row)), "nothing at \(x)")
                #expect(hit === scroll || hit.isDescendant(of: scroll), "the head's row at \(x) takes the pointer: \(type(of: hit))")
            }
            let onTabs = try #require(host.hitTest(CGPoint(x: tabsX + 10, y: row)))
            #expect(!onTabs.isDescendant(of: scroll), "the tabs let the pointer through to the list")
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    /// Undated plans above two folded topics, landed in the last topic: folding it settles both with
    /// pointer-click animation and with an instant keyboard toggle, and keeps the Now line visible.
    @Test(arguments: [false, true]) func foldingTheLastOpenTopicUnderUndatedPlansSettles(animated: Bool) async throws {
        NewCourseMotion.forcePointerForTesting = animated
        defer { NewCourseMotion.forcePointerForTesting = false }
        let model = await AppModel.forTesting(transport: ShapedCourse.transport(.full))
        let key = CoursePreference.foldedTopics.key(courseId: ShapedCourse.courseId, account: model.accountKey)
        UserDefaults.standard.set("t601\nt602", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        do {
            let (host, window, _) = try await hostLanded(model, courseId: ShapedCourse.courseId)
            defer { window.contentView = nil }
            let scroll = try #require(Self.scrollView(in: host))
            for _ in 0..<20 where !Self.chevrons(in: host).contains("t603") {
                try await scrollBy(-500, scroll, host)
            }
            let topic = try planIDs(ofTopic: "t603", in: model)
            NewCourseRenders.reset()
            try press("t603", in: host)
            try await waitForFold(of: topic, folded: true, in: host)
            #expect(NewCourseCollapsedTopics.decode(UserDefaults.standard.string(forKey: key) ?? "").contains("t603"))
            // The line sits under the folded topic's header, which may be at the screen's foot: the list holds it
            // once it is scrolled to.
            func holdsNowLine() -> Bool { AccessibilityTree.first(in: host) { AccessibilityTree.label(of: $0) == "Now" } != nil }
            for _ in 0..<10 where !holdsNowLine() {
                try await scrollBy(300, scroll, host)
            }
            #expect(holdsNowLine())
            #expect(NewCourseRenders.counts[.planPosition, default: 0] < 2_000, "\(NewCourseRenders.counts)")
            // Unfolding again settles too.
            try press("t603", in: host)
            try await waitForFold(of: topic, folded: false, in: host)
            #expect(!NewCourseCollapsedTopics.decode(UserDefaults.standard.string(forKey: key) ?? "").contains("t603"))
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    /// Many tall plans above folded topics: folding the last open topic settles, both animated and instant,
    /// with every plan reporting a bounded number of times and the plans above the topic left alone.
    @Test(arguments: [false, true]) func foldingLastOpenTopicUnderManyUnmeasuredTallPlansSettles(animated: Bool) async throws {
        NewCourseMotion.forcePointerForTesting = animated
        defer { NewCourseMotion.forcePointerForTesting = false }
        let model = await AppModel.forTesting(transport: ShapedCourse.transport(.manyUndated))
        let key = CoursePreference.foldedTopics.key(courseId: ShapedCourse.courseId, account: model.accountKey)
        UserDefaults.standard.set("t601\nt602", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        do {
            let (host, window, _) = try await hostLanded(model, courseId: ShapedCourse.courseId)
            defer { window.contentView = nil }
            let scroll = try #require(Self.scrollView(in: host))
            for _ in 0..<40 where !Self.chevrons(in: host).contains("t603") {
                try await scrollBy(-500, scroll, host)
            }
            // Every plan is built at once: the undated plans far above are laid out before the fold (the lazy list
            // left them unbuilt, which is what made this fold hang).
            let undatedIDs = Set(2_000..<2_015)
            let built = Set(NewCourseRenders.positions?.tops.keys.map { $0 } ?? [])
            #expect(undatedIDs.isSubset(of: built), "undated plans not laid out before the fold: \(undatedIDs.subtracting(built).sorted())")
            let topic = try planIDs(ofTopic: "t603", in: model)
            NewCourseRenders.reset()
            try press("t603", in: host)
            try await waitForFold(of: topic, folded: true, in: host)
            #expect(NewCourseCollapsedTopics.decode(UserDefaults.standard.string(forKey: key) ?? "").contains("t603"))
            #expect(NewCourseRenders.counts[.planPosition, default: 0] < 2_000, "\(NewCourseRenders.counts)")
            // Folding a topic below them neither redraws nor moves the plans above it.
            let undatedKeys = Set(undatedIDs.map(String.init))
            let redrawn = undatedKeys.intersection(NewCourseRenders.itemCounts[.plan]?.keys.map { $0 } ?? [])
            let moved = undatedKeys.intersection(NewCourseRenders.itemCounts[.planPosition]?.keys.map { $0 } ?? [])
            #expect(redrawn.isEmpty, "undated plans redrawn by the fold: \(redrawn.sorted())")
            #expect(moved.isEmpty, "undated plans moved by the fold: \(moved.sorted())")
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    /// Owner, 8 Dec 2026: Undated folds with its own chevron, kept per course, and opening one of its plans
    /// from elsewhere opens it again.
    @Test func undatedFoldsWithItsChevronAndOpensForAPlanInIt() async throws {
        let model = await AppModel.forTesting(transport: ShapedCourse.transport(.full))
        let key = CoursePreference.foldedTopics.key(courseId: ShapedCourse.courseId, account: model.accountKey)
        let undated = NewCourseCollapsedTopics.undatedKey
        UserDefaults.standard.set("t601\nt602", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        func stored() -> Set<String> { NewCourseCollapsedTopics.decode(UserDefaults.standard.string(forKey: key) ?? "") }
        do {
            let (host, window, _) = try await hostLanded(model, courseId: ShapedCourse.courseId)
            defer { window.contentView = nil }
            let scroll = try #require(Self.scrollView(in: host))
            for _ in 0..<40 where !Self.chevrons(in: host).contains(undated) {
                try await scrollBy(-500, scroll, host)
            }
            let plan = 2_000
            #expect(NewCourseRenders.positions?.tops[plan] != nil, "the first undated plan is not in the list")
            try press(undated, in: host)
            try await settle(host)
            #expect(stored() == ["t601", "t602", undated])
            for _ in 0..<50 where NewCourseRenders.positions?.tops[plan] != nil { try await settle(host, steps: 1) }
            #expect(NewCourseRenders.positions?.tops[plan] == nil, "folded, Undated still shows its plans")
            #expect(Self.chevrons(in: host).contains(undated), "folded, Undated lost its header")
            // A plan in it opened from elsewhere opens it and lands on the plan.
            let preview = try #require(model.plans[ShapedCourse.courseId]?.first { $0.planId == plan })
            model.navigation.open(preview, courseId: ShapedCourse.courseId)
            for _ in 0..<100 where NewCourseRenders.positions?.current != plan || NewCourseRenders.positions?.pendingJump != nil {
                try await settle(host, steps: 1)
            }
            #expect(!stored().contains(undated), "opening an undated plan left Undated folded")
            #expect(NewCourseRenders.positions?.current == plan)
            #expect(NewCourseRenders.positions?.tops[plan] != nil)
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    // MARK: Hosting

    private func hostLanded(_ model: AppModel, courseId: Int = LongCourse.courseId, overview: Bool = true) async throws -> (NSHostingView<some View>, NSWindow, Course) {
        await model.refreshCourses()
        let course = try #require(model.courses.first { $0.courseId == courseId })
        await model.loadPlans(courseId: course.courseId)
        await model.loadTopics(courseId: course.courseId)
        model.navigation.openPlans(courseId: course.courseId)
        let host = NSHostingView(rootView: NewCourseView(course: course, initialOverviewOpen: overview)
            .environment(model).environment(model.navigation)
            .frame(width: Self.size.width, height: Self.size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        for _ in 0..<40 {
            host.layoutSubtreeIfNeeded()
            if let scroll = Self.scrollView(in: host), scroll.contentView.bounds.minY > 400 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try #require(try await landedPlans(in: host), "the list did not land")
        try await settle(host)
        return (host, window, course)
    }

    private func scrollBy(_ distance: CGFloat, _ scroll: NSScrollView, _ host: NSView) async throws {
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        let start = scroll.contentView.bounds.minY
        for step in 1...30 {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: max(start + distance * CGFloat(step) / 30, 0)))
            scroll.reflectScrolledClipView(scroll.contentView)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(1))
        }
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await settle(host)
    }

    private static func chevrons(in host: NSView) -> [String] {
        AccessibilityTree.elements(in: host).compactMap { $0.accessibilityIdentifier?() }
            .filter { $0.hasPrefix("course.topic.") }.map { String($0.dropFirst("course.topic.".count)) }
    }

    private func chevron(_ topic: String, in host: NSView) throws -> AnyObject {
        try #require(AccessibilityTree.first(in: host) { $0.accessibilityIdentifier?() == "course.topic.\(topic)" },
                     "no chevron for \(topic)")
    }

    private func press(_ topic: String, in host: NSView) throws {
        let button = try chevron(topic, in: host)
        #expect(button.accessibilityPerformPress?() == true)
    }

    /// The ids of a topic's plans.
    private func planIDs(ofTopic key: String, in model: AppModel) throws -> Set<Int> {
        let layout = NewCoursePlansLayout.make(
            plans: model.plans[ShapedCourse.courseId] ?? [], topics: model.topics[ShapedCourse.courseId] ?? [], now: Date(),
            zones: .init(school: model.profileTimeZone)
        )
        return Set(try #require(layout.sections.first { $0.topicKey == key }, "no topic \(key)").entries.map(\.id))
    }

    /// Waits for the list to finish a fold or unfold: the topic's plans have left the list (or are back in it) and no
    /// jump is still being aimed. It ends on that, not after a while, so a slow Mac or a long animation takes as
    /// long as it needs; the bound only stops a list that never settles.
    private func waitForFold(of plans: Set<Int>, folded: Bool, in host: NSView) async throws {
        func done() -> Bool {
            guard let positions = NewCourseRenders.positions, positions.pendingJump == nil else { return false }
            let built = Set(positions.tops.keys).intersection(plans)
            return folded ? built.isEmpty : built == plans
        }
        for _ in 0..<1_500 where !done() {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(done(), "the list never finished \(folded ? "folding" : "unfolding") the topic")
    }

    /// With no step count, waits until the list stops drawing (a fold's animation included) instead of for a while.
    private func settle(_ host: NSView, steps: Int? = nil) async throws {
        guard let steps else { return try await quietRenders(in: host) }
        for _ in 0..<steps {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.documentView.map({ $0.frame.height > 1_000 }) == true { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}

/// A course shaped like a real one that hung: undated plans first, then three topics, the earlier two
/// folded, the last with long notes and today near its end. Synthetic text, host `example.itslearning.com`.
enum ShapedCourse {
    static let courseId = 43
    static let topics: [(id: Int, name: String)] = [(600, "Example intro"), (601, "Example part one"),
                                                    (602, "Example part two"), (603, "Example part three"),
                                                    (604, "Example outro")]

    enum Variant: Sendable { case full, manyUndated }

    static func plans(_ variant: Variant = .full) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = FixtureResponses.profileTimeZone
        let today = calendar.startOfDay(for: Date())
        let line = "Read the <b>example</b> chapter before class and bring two questions about it. "
        var id = 2_000
        var out: [String] = []
        func add(_ topic: Int, day: Double?, hours: Double = 2, files: Int, note: Int) {
            let start = day.map { today.addingTimeInterval($0 * 86_400 + 9 * 3600) }
            out.append(FixturePlans.plan(
                id: id, title: "Session \(id - 1_999): an example heading", start: start,
                stop: start?.addingTimeInterval(hours * 3600), courseId: courseId,
                description: note == 0 ? nil : "<p>" + String(repeating: line, count: note) + "</p>",
                topic: (id: topics[topic].id, name: topics[topic].name),
                resources: (0..<files).map { (id * 100 + $0, "Example reading \(id)-\($0).pdf") }
            ))
            id += 1
        }
        if variant == .manyUndated {
            for i in 0..<15 { add(0, day: nil, files: 6 + i % 4, note: 10) }
        }
        add(0, day: nil, files: 4, note: 12)
        for week in 0..<16 { add(1, day: -300 + Double(week) * 7, files: week % 6, note: 1) }
        add(0, day: nil, files: 0, note: 1)
        add(1, day: nil, files: 8, note: 4)
        add(1, day: -186, files: 7, note: 0)
        for index in 0..<6 { add(2, day: -100 + Double(index) * 3, files: 4, note: 1) }
        add(3, day: -67, files: 0, note: 0)
        add(3, day: -69, files: 3, note: 4)
        for index in 0..<19 { add(3, day: -62 + Double(index) * 3.5, files: index % 7, note: 4 + index % 6) }
        add(3, day: 8, hours: 24, files: 0, note: 0)
        add(2, day: nil, files: 8, note: 0)
        add(2, day: -78, files: 4, note: 1)
        add(2, day: -78, files: 11, note: 1)
        add(4, day: nil, files: 0, note: 0)
        return out
    }

    static func transport(_ variant: Variant = .full) -> RecordingTransport {
        let plans = plans(variant)
        return specTransport { request in
            switch request.routeTemplate {
            case "courses/v4":
                return .json(FixtureResponses.page(
                    #"{"CourseId": 43, "Title": "Example course", "Url": "/main.aspx?CourseID=43"}"#, count: 1))
            case "course/{id}/plans/all/v1":
                return .json(FixtureResponses.plansPage(plans))
            case "courses/{id}/topics/v1":
                return .json(FixtureResponses.page(
                    topics.map { #"{"TopicId": \#($0.id), "TopicName": "\#($0.name)", "FolderId": \#($0.id + 7_000)}"# }
                        .joined(separator: ","), count: topics.count))
            default:
                return nil
            }
        }
    }
}
