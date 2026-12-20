import AppKit
import Foundation
import LaerCore
import SwiftUI
import Testing
@testable import Laer

/// Headless: how a task row (Course → Updates, Go > Assignments) lays out its "Overdue · date · status" line.
@MainActor
struct NewTaskRowLayoutTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func task() throws -> StudyTask {
        let due = ISO8601DateFormatter().string(from: now.addingTimeInterval(-86_400))
        let json = #"{"TaskId": 1, "Title": "Lab report: enzyme activity", "LocationId": 11, "ElementId": 1, "Deadline": "\#(due)", "Status": "In progress"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(StudyTask.self, from: Data(json.utf8))
    }

    /// The text elements of the row, with their frames in the window's coordinates.
    private func texts(width: CGFloat, course: Bool) async throws -> [(label: String, frame: CGRect)] {
        var found: [(label: String, frame: CGRect)] = []
        try await withTestModel { model in
            let row = NewTaskRowLabel(
                row: NewCourseTasks.Row(task: try task(), now: now), now: now,
                course: course ? NewTaskRowLabel.Course(id: 11, title: "Biology B") : nil
            )
            let size = CGSize(width: width, height: 200)
            let host = NSHostingView(rootView: row.environment(model).frame(width: size.width, height: size.height, alignment: .topLeading))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }
            for _ in 0..<100 where !found.contains(where: { $0.label.contains("Overdue") }) {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
                found = AccessibilityTree.elements(in: host).compactMap { element in
                    guard let value: Any = element.accessibilityValue?(), let label = value as? String, !label.isEmpty,
                          let frame = element.accessibilityFrame?(), !frame.isEmpty else { return nil }
                    return (label, window.convertFromScreen(frame))
                }
            }
        }
        return found
    }

    /// Finder-like: where the row is wide the status line sits at the row's right edge, not beside the title.
    @Test func `a wide row puts its status line at the right edge`() async throws {
        let width: CGFloat = 1_200
        let line = try #require(try await texts(width: width, course: true).first { $0.label.hasPrefix("Overdue") }, "no status line")
        #expect(abs(line.frame.maxX - (width - Space.rowInset)) <= 1, "the status line ends at \(line.frame.maxX) in a \(width) pt row")
    }

    /// Beside the reader the line breaks between its parts ("Overdue · date", then the state), never inside one.
    @Test(arguments: [CGFloat(200), 240], [true, false])
    func `a narrow row breaks its status line between whole parts`(width: CGFloat, withCourse: Bool) async throws {
        let all = try await texts(width: width, course: withCourse)
        let due = try #require(all.first { $0.label.hasPrefix("Overdue") && !$0.label.contains("Not submitted") },
                               "the date shares a text with the state at \(width): \(all.map(\.label))")
        let state = try #require(all.first { $0.label == "Not submitted" }, "no state line at \(width)")
        #expect(due.frame.height < 20, "the date line wraps inside itself at \(width): \(due.frame.height) pt tall")
        #expect(state.frame.height < 20, "the state wraps inside itself at \(width): \(state.frame.height) pt tall")
    }
}
