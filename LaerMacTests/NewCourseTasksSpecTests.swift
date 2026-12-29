import Foundation
import os
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct NewCourseTasksSpecTests {
    @Test(arguments: [false, true])
    func assignmentsCanRetryAFailedRead(hasSavedTasks: Bool) async throws {
        let offline = OSAllocatedUnfairLock(initialState: false)
        let transport = specTransport { request in
            guard request.routeTemplate == "tasks/v1", offline.withLock({ $0 }) else { return nil }
            throw URLError(.notConnectedToInternet)
        }
        try await withTestModel(transport: transport) { model in
            if hasSavedTasks { await model.tasks.load() }
            offline.withLock { $0 = true }
            await model.tasks.refresh()
            let page = NewMessagesLayoutTests.Hosted(UpcomingView().environment(model).environment(model.navigation), width: 900)
            defer { page.close() }
            try await page.wait("offline warning") { page.element("offline") != nil }
            #expect((page.element("Essay draft") != nil) == hasSavedTasks)
            let retry = try #require(page.button("Retry"))
            offline.withLock { $0 = false }
            try #require(retry.accessibilityPerformPress?() == true)
            try await page.wait("tasks after retry") {
                page.element("Essay draft") != nil && page.button("Retry") == nil && model.tasks.state.phase == .idle
            }
        }
    }

    @Test func `the task filter is available only in the course that has tasks`() async throws {
        let transport = FixtureTransport()
        try await withTestModel(transport: transport) { model in
            await model.tasks.load()
            let withTasks = NewCourseTasks(model.tasks.all, courseID: 11, now: .now, calendar: .current)
            let otherCourse = NewCourseTasks(model.tasks.all, courseID: 999, now: .now, calendar: .current)
            #expect(withTasks.showsFilter)
            #expect(withTasks.rows.map(\.task.title) == ["Essay draft"])
            #expect(!otherCourse.showsFilter)
        }
    }

    @Test func `rows sort by urgency and only unfinished tasks past their deadlines are overdue`() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let transport = specTransport { request in
            guard request.routeTemplate == "tasks/v1" else { return nil }
            let tasks = [
                task(1, "Later", deadline: now.addingTimeInterval(3600)),
                task(2, "Older overdue", deadline: now.addingTimeInterval(-3600)),
                task(3, "At the deadline", deadline: now),
                task(4, "Submitted", deadline: now.addingTimeInterval(-7200), status: "Submitted"),
                task(5, "Recent overdue", deadline: now.addingTimeInterval(-60)),
                task(6, "No deadline", deadline: nil),
                task(7, "Other course", deadline: now, courseID: 12),
                task(8, "No course", deadline: now, courseID: nil),
            ]
            return .json(FixtureResponses.page(tasks.joined(separator: ","), count: tasks.count))
        }
        try await withTestModel(transport: transport) { model in
            await model.tasks.load()
            let content = NewCourseTasks(model.tasks.all, courseID: 11, now: now, calendar: .current)
            #expect(content.rows.map(\.task.taskId) == [5, 2, 3, 1, 4, 6])
            #expect(content.rows.filter(\.isOverdue).map(\.task.taskId) == [5, 2])
            #expect(content.rows.first(where: { $0.task.taskId == 4 })?.status == "Submitted")
        }
    }

    @Test func `a row in the assignments list words a task like the course's own row`() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let transport = specTransport { request in
            guard request.routeTemplate == "tasks/v1" else { return nil }
            let tasks = [
                task(1, "Past", deadline: now.addingTimeInterval(-3600)),
                task(2, "Past and submitted", deadline: now.addingTimeInterval(-3600), status: "Submitted"),
                task(3, "Ahead", deadline: now.addingTimeInterval(3600)),
                task(4, "Open ended", deadline: nil),
            ]
            return .json(FixtureResponses.page(tasks.joined(separator: ","), count: tasks.count))
        }
        try await withTestModel(transport: transport) { model in
            await model.tasks.load()
            let course = NewCourseTasks(model.tasks.all, courseID: 11, now: now, calendar: .current)
            for task in model.tasks.all {
                let row = NewCourseTasks.Row(task: task, now: now)
                let courseRow = try #require(course.rows.first { $0.task.taskId == task.taskId })
                #expect(row.isOverdue == courseRow.isOverdue)
            }
            let overdue = model.tasks.all.filter { NewCourseTasks.Row(task: $0, now: now).isOverdue }
            #expect(overdue.map(\.taskId) == [1])
        }
    }

    /// Go > Assignments: a finished task stands under Done, after the open ones, and nothing calls it overdue.
    @Test
    func `the assignments list puts finished tasks under Done`() async throws {
        let transport = specTransport { request in
            guard request.routeTemplate == "tasks/v1" else { return nil }
            let tasks = [
                task(1, "Harbour report", deadline: .now.addingTimeInterval(-86_400), status: "Completed"),
                task(2, "Tide table", deadline: .now.addingTimeInterval(30 * 86_400)),
            ]
            return .json(FixtureResponses.page(tasks.joined(separator: ","), count: tasks.count))
        }
        let suite = "AssignmentsList-\(UUID())"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { discardTestDefaults(preferences, suite: suite) }
        try await withTestModel(transport: transport) { model in
            await model.tasks.load()
            let list = UpcomingView().environment(model).environment(model.navigation).defaultAppStorage(preferences)
            let page = NewMessagesLayoutTests.Hosted(list, width: 900)
            defer { page.close() }
            try await page.wait("the list") { page.element("Harbour report") != nil && page.element("Tide table") != nil }
            let texts = AccessibilityTree.texts(in: page.host)
            #expect(!texts.contains { $0.contains("Overdue") }, "\(texts)")
            let open = try #require(texts.firstIndex { $0.contains("Tide table") })
            let done = try #require(texts.firstIndex { $0.hasPrefix("Done") }, "\(texts)")
            let finished = try #require(texts.firstIndex { $0.contains("Harbour report") })
            #expect(open < done && done < finished, "\(texts)")
        }
    }

    @Test func `opening a task keeps the course and returns to its updates`() async throws {
        try await withTestModel(transport: FixtureTransport()) { model in
            await model.tasks.load()
            let navigation = model.navigation
            navigation.show(.course(11), tab: .updates)
            let task = try #require(model.tasks.all.first { $0.courseId == 11 })

            navigation.openTask(task)
            #expect(navigation.selection == .course(11))
            #expect(navigation.openTask == task)

            navigation.show(.upcoming)
            #expect(navigation.openTask == nil)

            navigation.goBack()
            #expect(navigation.selection == .course(11))
            #expect(navigation.tab(for: 11) == .updates)
            #expect(navigation.openTask == task)

            navigation.goBack()
            #expect(navigation.selection == .course(11))
            #expect(navigation.openTask == nil)
        }
    }

    nonisolated private func task(_ id: Int, _ title: String, deadline: Date?, status: String = "Not submitted",
                                  courseID: Int? = 11) -> String {
        let due = deadline.map { #""\#(ISO8601DateFormatter().string(from: $0))""# } ?? "null"
        return #"""
        {"TaskId": \#(id), "Title": "\#(title)", "LocationId": \#(courseID.map(String.init) ?? "null"),
         "ElementId": \#(id), "ElementType": "LearningToolElement", "Deadline": \#(due), "Status": "\#(status)"}
        """#
    }
}
