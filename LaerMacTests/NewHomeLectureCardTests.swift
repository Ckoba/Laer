import AppKit
import Foundation
import LaerCore
import SwiftUI
import Testing
@testable import Laer

@MainActor
@Suite struct NewHomeLectureCardTests {
    @Test func newMaterialMarkClearsAfterOpeningTheLastFile() async throws {
        let plan = try JSONDecoder().decode(PlanPreview.self, from: Data(
            #"{"id":7,"title":"Tidal pools","elements":[{"id":702,"title":"Field guide.pdf","type":"LearningToolElement","isResource":true},{"id":704,"title":"Worksheet.pdf","type":"LearningToolElement","isResource":true}]}"#.utf8
        ))
        let lecture = NewHomeLecture(courseTitle: "Ecology", courseId: 12, plan: plan, event: nil, room: nil)
        try await withTestModel { model in
            let rows = lecture.fileRows(in: model.navigation)
            for remaining in [2, 1, 0] {
                try await withCard(lecture, model: model) { host in
                    let labels = AccessibilityTree.elements(in: host).flatMap { element in
                        [AccessibilityTree.label(of: element), element.accessibilityValue?() as Any? as? String].compactMap { $0 }
                    }
                    let count = remaining == 0 ? nil : remaining == 1 ? "1 new file" : "\(remaining) new files"
                    #expect(labels.contains { $0.contains("new file") } == (count != nil))
                    if let count { #expect(labels.contains { $0.contains(count) }) }
                }
                if remaining > 0 {
                    if case .opened = await model.open(rows[2 - remaining].resource) {
                        model.reader.item = nil
                    } else {
                        Issue.record("The fixture file did not open")
                    }
                }
            }
        }
    }

    /// An invented reading list: one citation whose PDF is attached, one with none, and the slides.
    private static func readingLecture() throws -> NewHomeLecture {
        var plan = try JSONDecoder().decode(PlanPreview.self, from: Data(#"""
            {"id":7,"title":"Tidal pools","elements":[
                {"id":702,"title":"Slides 7.pptx","type":"LearningToolElement","isResource":true},
                {"id":704,"title":"Skua 2014 Who owns the beach.pdf","type":"LearningToolElement","isResource":true}]}
            """#.utf8))
        plan.columns = [.init(heading: "Literature", text: "Readings:\nSkua, R. (2014). Who owns the beach? Shore Review, pp. 3-9\nHeron (2020), ch. 13 (T 18 pp)")]
        return NewHomeLecture(courseTitle: "Ecology", courseId: 12, plan: plan, event: nil, room: nil)
    }

    @Test func aReadingAndItsAttachedFileAreOneRowThatOpensTheFile() async throws {
        let lecture = try Self.readingLecture()
        try await withTestModel { model in
            try await withCard(lecture, model: model) { host in
                let names = AccessibilityTree.elements(in: host).filter { $0.accessibilityRole?() == .button }
                    .compactMap { AccessibilityTree.label(of: $0) }
                #expect(names.count { $0.contains("Skua") } == 1, "\(names)")
                // The citation is what is clicked, not a second row with the file's name.
                #expect(names.contains { $0.contains("Shore Review") }, "\(names)")
                #expect(names.contains { $0.contains("Slides 7") })
                let reading = try #require(AccessibilityTree.first(in: host) {
                    $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0)?.contains("Skua") == true
                })
                #expect(reading.accessibilityPerformPress?() == true)
            }
            for _ in 0..<40 where model.reader.item == nil { try await Task.sleep(for: .milliseconds(50)) }
            #expect(model.reader.item?.id == "LearningToolElement-704")
        }
    }

    @Test func aReadingSaysItsPagesQuietlyAndTheTotalOnItsOwn() throws {
        let readings = try Self.readingLecture().materials(site: nil).readings
        let line = NewCoursePlanLine(try #require(readings.last), icon: nil)
        #expect(line.words == "Heron (2020), ch.\u{A0}13")
        #expect(line.total == "Total 18 pp.")
        let tokens = NewUITokens(scheme: .light)
        let inks = line.styled(ink: .red, quiet: .blue, tokens: tokens).runs.map(\.foregroundColor)
        #expect(inks == [.red, .blue])
    }

    /// The icon before a link's name says it is one; a second mark after the name said it twice.
    @Test func aLinkCarriesNoSecondLinkMark() async throws {
        struct Row: View {
            let element: PlanPreview.Element
            @FocusState private var focus: String?
            var body: some View {
                NewHomeLectureFile(element: element, resource: Resource(planElement: element, courseId: 12), focusedFile: $focus, isPiece: true) {}
            }
        }
        try await withTestModel { model in
            @MainActor func width(_ title: String, _ type: String) throws -> CGFloat {
                let element = try JSONDecoder().decode(PlanPreview.Element.self, from: Data(#"{"id":9,"title":"\#(title)","type":"\#(type)"}"#.utf8))
                let row = Row(element: element).fixedSize().environment(model).environment(model.navigation)
                return NSHostingView(rootView: row).fittingSize.width
            }
            let link = try width("Questions", "WebLink"), file = try width("Questions.pdf", "LearningToolElement")
            #expect(link == file)
        }
    }

    @Test func theKeyboardReturnsToTheReadingThatOpenedTheFile() {
        let opened = NewHomeLectureMaterials.Opened(row: "reading/a", resource: "a")
        #expect(NewHomeLectureMaterials.focus(afterClosing: "a", opened: opened, rows: ["a", "b"]) == "reading/a")
        #expect(NewHomeLectureMaterials.focus(afterClosing: "b", opened: opened, rows: ["a", "b"]) == "b")
        #expect(NewHomeLectureMaterials.focus(afterClosing: nil, opened: nil, rows: ["a"]) == nil)
    }

    @Test func lectureTitleOpensThatLecturesPlan() async throws {
        try await withTestModel { model in
            await model.courses.refresh()
            await model.content.loadPlans(courseId: 11)
            let plan = try #require(model.content.plans[11]?.first)
            let lecture = NewHomeLecture(courseTitle: "Ecology", courseId: 11, plan: plan, event: nil, room: nil)
            model.navigation.show(.messages)
            try await withCard(lecture, model: model) { host in
                let link = try #require(Self.link(named: "Open plan: \(lecture.title)", in: host))
                #expect(link.accessibilityPerformPress?() == true)
            }
            #expect(model.selection == .course(11))
            #expect(model.navigation.tab(for: 11) == .plans)
            #expect(model.navigation.openedPlanId(in: 11) == plan.planId)
        }
    }

    @Test func courseNameOpensThatCoursesPlansTab() async throws {
        try await withTestModel { model in
            await model.courses.refresh()
            await model.content.loadPlans(courseId: 11)
            let plan = try #require(model.content.plans[11]?.first)
            let lecture = NewHomeLecture(courseTitle: "Ecology", courseId: 11, plan: plan, event: nil, room: "204")
            // A plan already open in that course, and another tab last used, must not survive the click.
            model.navigation.open(plan, courseId: 11)
            model.navigation.selectCourseTab(.updates, courseId: 11)
            model.navigation.show(.messages)
            try await withCard(lecture, model: model) { host in
                let link = try #require(Self.link(named: "Open plans for Ecology", in: host))
                #expect(link.accessibilityPerformPress?() == true)
            }
            #expect(model.selection == .course(11))
            #expect(model.navigation.tab(for: 11) == .plans)
            #expect(model.navigation.openedPlanId(in: 11) == nil)
        }
    }

    /// The room was cut to "N…4" on a card with half its line empty.
    @Test func roomIsWholeWhenTheLineHasSpace() async throws {
        try await withTestModel { model in
            await model.courses.refresh()
            await model.content.loadPlans(courseId: 11)
            let plan = try #require(model.content.plans[11]?.first)
            let room = "Northport C4"
            let lecture = NewHomeLecture(courseTitle: "Political Economy", courseId: 11, plan: plan, event: nil, room: room)
            try await withCard(lecture, model: model) { host in
                @MainActor func text(of element: AnyObject) -> String? {
                    [AccessibilityTree.label(of: element), element.accessibilityValue?() as Any? as? String]
                        .compactMap { $0 }.first { $0.contains(room) }
                }
                let line = try #require(AccessibilityTree.first(in: host) { text(of: $0) != nil })
                let text = try #require(text(of: line))
                let font = NSFont.systemFont(ofSize: 14)
                let words = (text as NSString).size(withAttributes: [.font: font]).width
                #expect(try #require(line.accessibilityFrame?()).width >= words, "\(text)")
            }
        }
    }

    @Test func timeAndRoomStayPlainText() async throws {
        try await withTestModel { model in
            await model.courses.refresh()
            await model.content.loadPlans(courseId: 11)
            let plan = try #require(model.content.plans[11]?.first)
            let lecture = NewHomeLecture(courseTitle: "Ecology", courseId: 11, plan: plan, event: nil, room: "Lab 204")
            try await withCard(lecture, model: model) { host in
                let names = AccessibilityTree.elements(in: host)
                    .filter { $0.accessibilityRole?() == .button }
                    .compactMap { AccessibilityTree.label(of: $0) }
                #expect(names.contains("Open plan: \(lecture.title)"))
                #expect(!names.contains { $0.contains("Lab 204") })
            }
        }
    }

    @Test func eventOnlyTitleOpensTheEvent() async throws {
        try await withTestModel { model in
            let lecture = NewHomeLecture(
                courseTitle: "Ecology", courseId: 11, plan: nil,
                event: CalendarEvent(eventId: 3, title: "Field trip", courseId: 11), room: nil
            )
            model.navigation.show(.messages)
            try await withCard(lecture, model: model) { host in
                let link = try #require(Self.link(named: "Open lecture: Field trip", in: host))
                #expect(link.accessibilityPerformPress?() == true)
            }
            for _ in 0..<40 where model.selection == .messages {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(model.selection == .calendar)
            #expect(model.navigation.searchTarget?.id == "event-3")
        }
    }

    @Test func titleAndCourseAreLinksOnlyWhenTheyHaveSomewhereToGo() async throws {
        try await withTestModel { model in
            await model.courses.refresh()
            await model.content.loadPlans(courseId: 11)
            let plan = try #require(model.content.plans[11]?.first)
            let eventOnly = NewHomeLecture(
                courseTitle: "Ecology", courseId: 11, plan: nil,
                event: CalendarEvent(eventId: 3, title: "Field trip", courseId: 11), room: nil
            )
            let noCourse = NewHomeLecture(
                courseTitle: "Personal", courseId: nil, plan: plan,
                event: CalendarEvent(eventId: 4, title: "Personal", courseId: nil), room: nil
            )
            try await withCard(eventOnly, model: model) { host in
                #expect(Self.link(named: "Open plan: Field trip", in: host) == nil)
                #expect(Self.link(named: "Open plans for Ecology", in: host) != nil)
            }
            try await withCard(noCourse, model: model) { host in
                #expect(Self.link(named: "Open plans for Personal", in: host) == nil)
                #expect(Self.link(named: "Open plan: \(noCourse.title)", in: host) == nil)
            }
            // A course that is not in the person's list has no page to open.
            #expect(!model.courses.all.contains { $0.courseId == 999 })
            let unlisted = NewHomeLecture(
                courseTitle: "Archived", courseId: 999, plan: nil,
                event: CalendarEvent(eventId: 5, title: "Old seminar", courseId: 999), room: nil
            )
            try await withCard(unlisted, model: model) { host in
                #expect(Self.link(named: "Open plans for Archived", in: host) == nil)
            }
        }
    }

    // Owner rule (7 December 2026): the lecture description and the Brief summary are never cut short.
    // The card keeps its fixed size, so a long text scrolls inside it and the files below stay reachable.

    private static let sentence = "Compare how the tide changes the plants, fish and birds that share a shoreline. "

    private func lecture(description: String, files: Bool = true) throws -> NewHomeLecture {
        let record: [String: Any] = [
            "id": 7, "title": "Tidal pools", "displayDescription": description,
            "elements": files ? [["id": 8, "title": "Handout.pdf", "isResource": true]] : [],
        ]
        let plan = try JSONDecoder().decode(PlanPreview.self, from: JSONSerialization.data(withJSONObject: record))
        return NewHomeLecture(courseTitle: "Ecology", courseId: 12, plan: plan, event: nil, room: nil)
    }

    /// Height of everything the card can show, as its scroll view lays it out.
    private func scrollableHeight(
        _ lecture: NewHomeLecture, model: AppModel, expanded: Bool = false
    ) async throws -> CGFloat {
        var height: CGFloat = 0
        try await withCard(lecture, model: model, briefInitiallyExpanded: expanded) { host in
            let scroll = try #require(host.views(NSScrollView.self).first)
            height = scroll.documentView?.frame.height ?? 0
        }
        return height
    }

    private func textHeight(_ text: String, width: CGFloat) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: NewUITokens.nativeFont(.content)]
        return ceil((text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes
        ).height)
    }

    @Test func longDescriptionIsShownWholeAndScrollsInsideTheFixedCard() async throws {
        let long = String(repeating: Self.sentence, count: 24).trimmingCharacters(in: .whitespaces)
        try await withTestModel { model in
            let short = try await scrollableHeight(lecture(description: "Bring a coastal example."), model: model)
            let whole = try await scrollableHeight(lecture(description: long), model: model)
            let width = min(NewUITokens.proseMeasure, 640 - 40)
            let needed = textHeight(long, width: width) - textHeight("Bring a coastal example.", width: width)
            #expect(needed > 6 * 17, "the fixture must be long enough to need far more than 3 lines")
            #expect(whole - short >= needed * 0.9, "the description is cut: grew \(whole - short) of \(needed)")
            try await withCard(lecture(description: long), model: model) { host in
                let scroll = try #require(host.views(NSScrollView.self).first)
                #expect(scroll.frame.height == NewUITokens.lectureHeight, "the card must keep its fixed size")
                #expect((scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height)
                #expect(AccessibilityTree.first(in: host) { AccessibilityTree.label(of: $0) == "Open plan: Tidal pools" } != nil)
            }
        }
    }

    @Test func filesStayAfterALongDescription() async throws {
        let long = String(repeating: Self.sentence, count: 24)
        try await withTestModel { model in
            let without = try await scrollableHeight(lecture(description: long, files: false), model: model)
            let with = try await scrollableHeight(lecture(description: long), model: model)
            #expect(with > without, "the file row is no longer part of the scrollable card")
        }
    }

    @Test func longBriefSummaryIsShownWholeWhileCollapsed() async throws {
        let long = String(repeating: "Both readings track how estuaries change with the tide. ", count: 16)
        try await withTestModel { model in
            model.briefs.isEnabled = true
            func brief(_ summary: String) -> GeneratedBrief {
                GeneratedBrief(
                    planId: 7, courseId: 12, lectureTitle: "Tidal pools", sourceKey: "fixture",
                    readingTitles: ["Worksheet"], language: "en", generatedAt: Date(),
                    summary: summary, keyQuestions: [], concepts: []
                )
            }
            let card = try lecture(description: "Bring a coastal example.")
            await model.briefs.record(brief("Short."))
            let short = try await scrollableHeight(card, model: model)
            await model.briefs.record(brief(long))
            let whole = try await scrollableHeight(card, model: model)
            let width = min(NewUITokens.proseMeasure, 640 - 40 - 32)
            let needed = textHeight(long, width: width) - textHeight("Short.", width: width)
            #expect(needed > 6 * 17)
            #expect(whole - short >= needed * 0.9, "the Brief summary is cut: grew \(whole - short) of \(needed)")
        }
    }

    // MARK: Brief disclosure reveal

    private func briefFixture(files: Int, concepts: Int, model: AppModel) async throws -> NewHomeLecture {
        let elements = (1...files).map { #"{"id":\#($0),"title":"Reading \#($0).pdf","isResource":true}"# }.joined(separator: ",")
        let plan = try JSONDecoder().decode(PlanPreview.self, from: Data(
            #"{"id":7,"title":"Tidal pools","elements":[\#(elements)]}"#.utf8
        ))
        model.briefs.isEnabled = true
        await model.briefs.record(GeneratedBrief(
            planId: 7, courseId: 12, lectureTitle: "Tidal pools", sourceKey: "fixture",
            readingTitles: ["Worksheet"], language: "en", generatedAt: Date(),
            summary: "Both readings track how estuaries change with the tide.", keyQuestions: ["What would you measure first?"],
            concepts: (1...concepts).map { BriefConcept(term: "Term \($0)", definition: "A definition that explains term \($0) in one line.") }
        ))
        return NewHomeLecture(courseTitle: "Ecology", courseId: 12, plan: plan, event: nil, room: nil)
    }

    private func briefButton(in host: NSView) throws -> AnyObject {
        try #require(AccessibilityTree.first(in: host) {
            $0.accessibilityRole?() == .button && (AccessibilityTree.label(of: $0)?.hasPrefix("Brief") ?? false)
        })
    }

    private func pressBrief(in host: NSView) throws {
        let button = try briefButton(in: host)
        #expect(button.accessibilityPerformPress?() == true)
    }

    private func settle(_ host: NSView, until condition: () -> Bool) async throws {
        // Ends on the condition; the bound is only for one that never comes, as a busy Mac takes over a second.
        try await host.layOut(400, every: 25, until: condition())
    }

    /// Makes this the app's current event: only a click opens the Brief with motion.
    private func makeCurrent(_ type: NSEvent.EventType, in window: NSWindow) throws {
        let event = try #require(type == .leftMouseUp
            ? NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
            : NSEvent.otherEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                 context: nil, subtype: 0, data1: 0, data2: 0))
        NSApp.postEvent(event, atStart: true)
        _ = try #require(NSApp.nextEvent(matching: .init(type: type), until: .distantPast, inMode: .default, dequeue: true))
        try #require(NewHomeInput.isPointer == (type == .leftMouseUp))
    }

    /// With a click the card grew with the motion, and the scroll went by its closed height: it never moved.
    @Test(arguments: [true, false]) func openingTheBriefOnALongCardScrollsItIntoView(clicked: Bool) async throws {
        try await withTestModel { model in
            let lecture = try await briefFixture(files: 4, concepts: 4, model: model)
            try await withCard(lecture, model: model) { host in
                let scroll = try #require(host.views(NSScrollView.self).first)
                let document = try #require(scroll.documentView)
                let closed = document.frame.height
                #expect(scroll.contentView.bounds.minY == 0, "nothing may scroll on initial display")
                try makeCurrent(clicked ? .leftMouseUp : .applicationDefined, in: try #require(host.window))
                try pressBrief(in: host)
                try await settle(host) {
                    scroll.contentView.bounds.minY > 0 && scroll.contentView.bounds.maxY >= document.frame.height - 1
                }
                let bounds = scroll.contentView.bounds
                #expect(document.frame.height > closed, "the open Brief adds its concepts and questions")
                // The last of the Brief is in view, and the heading was not scrolled away to get there.
                #expect(bounds.maxY >= document.frame.height - 1, "the opened Brief is below the card's edge")
                #expect(bounds.minY > 0)
                let button = try briefButton(in: host)
                let frame = try #require(button.accessibilityFrame?())
                let window = try #require(host.window)
                let heading = scroll.contentView.convert(window.convertFromScreen(frame), from: nil)
                #expect(heading.height > 0 && heading.minY >= bounds.minY && heading.maxY <= bounds.maxY)
            }
        }
    }

    /// Finish the scroll transaction and its geometry update before the next simulated action.
    private func flushScrollLayout(_ host: NSView) async {
        for _ in 0..<2 {
            host.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        host.layoutSubtreeIfNeeded()
    }

    @Test func openingATallBriefLeavesManualScrollingFree() async throws {
        try await withTestModel { model in
            let lecture = try await briefFixture(files: 4, concepts: 18, model: model)
            try await withCard(lecture, model: model) { host in
                let scroll = try #require(host.views(NSScrollView.self).first)
                let clip = scroll.contentView
                try pressBrief(in: host)
                try await settle(host) { clip.bounds.minY > 0 }
                let revealed = clip.bounds.minY
                let document = try #require(scroll.documentView)
                try #require(revealed > 0 && clip.bounds.maxY < document.frame.height)
                await flushScrollLayout(host)
                clip.scroll(to: CGPoint(x: clip.bounds.minX, y: 0))
                #expect(clip.bounds.minY == 0, "could not move clip")
                scroll.reflectScrolledClipView(clip)
                await flushScrollLayout(host)
                #expect(clip.bounds.minY == 0, "Opening Brief must not pull the student back after they scroll to the files")
            }
        }
    }

    @Test func revealMovesOnlyAsFarAsTheOpenedBriefNeeds() {
        let reveal = NewHomeLectureCard.briefReveal
        // 300 pt card, 24 pt inset: the Brief's end must reach 276 or higher.
        #expect(reveal(150, 270, 300, 24) == nil, "already in view")
        #expect(reveal(250, 420, 300, 24) == .bottom, "short enough to show whole")
        #expect(reveal(250, 700, 300, 24) == .top, "taller than the card: its heading leads")
    }

    @Test func aBriefShownOpenOnFirstDisplayDoesNotScroll() async throws {
        try await withTestModel { model in
            let lecture = try await briefFixture(files: 4, concepts: 4, model: model)
            try await withCard(lecture, model: model, briefInitiallyExpanded: true) { host in
                let scroll = try #require(host.views(NSScrollView.self).first)
                #expect(scroll.contentView.bounds.minY == 0, "the card must start at its top")
            }
        }
    }

    @Test func descriptionBlankLinesAndEdgesAreTidied() throws {
        func text(_ source: String) throws -> String? { try lecture(description: source).description }
        #expect(try text("\n\n First part.  \n\n\n\n  Second part.\r\n\r\n\r\n") == "First part.\n\nSecond part.")
        #expect(try text("One line\nnext line") == "One line\nnext line")
        #expect(try text("<p>First part.</p><p></p><p>&nbsp;</p><p>Second part.</p><br><br><br>") == "First part.\nSecond part.")
        #expect(try text("First part.<br><br><br><br>Second part.<br>") == "First part.\n\nSecond part.")
        #expect(try text(" \n\n ") == nil)
    }

    private func withCard(
        _ lecture: NewHomeLecture, model: AppModel, briefInitiallyExpanded: Bool = false,
        body: (NSView) async throws -> Void
    ) async throws {
        let card = NewHomeLectureCard(
            lecture: lecture, now: Date(), empty: (.init(), ""), briefInitiallyExpanded: briefInitiallyExpanded
        )
        let size = CGSize(width: 640, height: 420)
        let host = NSHostingView(rootView: card.frame(width: size.width, height: size.height)
            .environment(model).environment(model.navigation))
        let window = unshownWindow(host, size.width, size.height)
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        try await body(host)
        #expect(!window.isVisible)
    }

    private static func link(named name: String, in host: NSView) -> AnyObject? {
        AccessibilityTree.first(in: host) {
            $0.accessibilityRole?() == .button && AccessibilityTree.label(of: $0) == name
        }
    }
}

@Suite struct PlanTitleNormalisationTests {
    @Test(arguments: [
        ("Session 3 (Tides):\nTidal pools and reefs\n", "Session 3 (Tides):\nTidal pools and reefs"),
        ("\r\n  Tidal pools \r\n\r\n", "Tidal pools"),
        ("Tidal pools\u{00A0}\n\u{2028}", "Tidal pools"),
        ("Session 3:\n\n\nTidal pools", "Session 3:\nTidal pools"),
        ("Session 3: \r\n \r\n  Tidal pools", "Session 3:\nTidal pools"),
        // One intended break and a plain title stay as written, and a blank one is no title.
        ("Session 3:\nTidal pools", "Session 3:\nTidal pools"),
        ("Tidal  pools, part 2", "Tidal  pools, part 2"),
        (" \n\n ", nil),
    ] as [(String, String?)])
    func aTitleLosesItsBlankLinesAndEdges(title: String, name: String?) throws {
        let json = try JSONSerialization.data(withJSONObject: ["id": 1, "title": title])
        #expect(try JSONDecoder().decode(PlanPreview.self, from: json).name == name)
    }

    @Test func lectureCardTitleUsesTheNormalisedName() throws {
        let json = Data(#"{"id":7,"title":"Session 3:\nTidal pools\n\n"}"#.utf8)
        let plan = try JSONDecoder().decode(PlanPreview.self, from: json)
        let lecture = NewHomeLecture(courseTitle: "Ecology", courseId: 12, plan: plan, event: nil, room: nil)
        #expect(lecture.title == "Session 3:\nTidal pools")
    }
}
