import AppKit
import LaerCore
import LaerFixtures
import Testing
@testable import Laer

@MainActor
struct NewMenuBarTests {
    @Test func lecturesUseNativeItemsAndShowReadingsAtTheRightLevel() async throws {
        let now = Date()
        let start = now.addingTimeInterval(30 * 60)
        let second = start.addingTimeInterval(2 * 3600)
        let third = second.addingTimeInterval(2 * 3600)
        let plans = [
            FixturePlans.plan(id: 601, title: "Map reading", start: start, stop: start.addingTimeInterval(3600),
                              resources: [(41, "Maps.pdf")]),
            FixturePlans.plan(id: 602, title: "Field notes", start: second, stop: second.addingTimeInterval(3600),
                              resources: [(42, "Notes.pdf")]),
            FixturePlans.plan(id: 603, title: "Survey", start: third, stop: third.addingTimeInterval(3600))
        ]
        let calendarResponse = """
        {"EventId":81,"CourseId":12,"LocationFriendlyName":"B2.14",
        "FromDate":"\(start.ISO8601Format())","ToDate":"\(start.addingTimeInterval(3600).ISO8601Format())"}
        """
        let transport = specTransport { request in
            switch request.routeTemplate {
            case "course/{id}/plans/all/v1":
                .json(FixtureResponses.plansPage(request.path.contains("/12/") ? plans : []))
            case "calendar/events/v1":
                .json(FixtureResponses.page(calendarResponse, count: 1))
            default: nil
            }
        }

        try await withTestModel(transport: transport) { model in
            await model.courses.refresh()
            await model.content.loadActivePlans()
            model.account?.school.links = [StudyLink(title: "Library", address: "https://example.itslearning.com")]
            let menuBar = NewMenuBar(model: model)
            await menuBar.refreshRooms(now: now)
            let menu = NSMenu()
            menuBar.populate(menu, now: now)
            let groups = menu.items.split(whereSeparator: \.isSeparatorItem).map(Array.init)
            try #require(groups.map(\.count) == [2, 2, 1, 2])
            let next = groups[0][0]
            #expect(next.title.contains("B2.14"))
            #expect(next.toolTip == model.content.upcomingLectures(now: now).first?.course.shortTitle)
            #expect(next.submenu == nil)
            #expect(groups[0][1].title == "Maps")
            #expect(groups[0][1].indentationLevel == 1)
            #expect(groups[1][0].submenu?.items.filter { !$0.isSeparatorItem }.map(\.title) == ["Notes", "Show in Laer"])
            #expect(groups[1][1].submenu == nil)
            #expect(groups[2][0].submenu?.items.map(\.title) == ["Library"])
            #expect(groups[3].map(\.title) == ["Open Laer", "Quit Laer"])
            #expect(groups[3][1].keyEquivalent == "q")

            let action = try #require(next.action)
            #expect(NSApp.sendAction(action, to: next.target, from: next))
            #expect(model.selection == .course(12))
            #expect(model.navigation.openedPlanId(in: 12) == 601)
        }
    }

    @Test func signedOutMenuOffersSignInAndAppActions() async throws {
        try await withTestModel { model in
            await model.signOut()
            let menuBar = NewMenuBar(model: model)
            let menu = NSMenu()
            menuBar.populate(menu, now: .now)
            #expect(menu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["Sign In…", "Open Laer", "Quit Laer"])
        }
    }
}
