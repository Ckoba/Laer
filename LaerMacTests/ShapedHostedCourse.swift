import AppKit
import Foundation
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// The 52-plan real-shape course (18 topics, 7 undated, uneven notes and files) served as the app reads it.
enum ShapedHostedCourse {
    static let courseId = 44

    static func transport() -> RecordingTransport {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = FixtureResponses.profileTimeZone
        let today = calendar.startOfDay(for: Date())
        let shapes = ShapedPlans.shapes(dated: 45, topics: 18, undated: 7, seed: 1, today: today)
        let plans = shapes.map { shape in
            FixturePlans.plan(
                id: shape.id, title: shape.title, start: shape.start, stop: shape.start?.addingTimeInterval(7_200),
                courseId: courseId, description: shape.note.map { "<p>\($0)</p>" },
                topic: shape.topic.map { (id: $0.id, name: $0.name) },
                resources: shape.files.enumerated().map { (shape.id * 100 + $0.offset, $0.element) }
            )
        }
        let topics = (0..<18).map { #"{"TopicId": \#(700 + $0), "TopicName": "Example topic \#($0 + 1)", "FolderId": \#(7_700 + $0)}"# }
        return specTransport { request in
            switch request.routeTemplate {
            case "courses/v4":
                return .json(FixtureResponses.page(
                    #"{"CourseId": 44, "Title": "Example course", "Url": "/main.aspx?CourseID=44"}"#, count: 1))
            case "course/{id}/plans/all/v1":
                return .json(FixtureResponses.plansPage(plans))
            case "course/{id}/plans/{planId}/v2":
                // Uneven reading lists in about two thirds of the plans, alongside notes and files.
                let id = Int(request.path.split(separator: "/").dropLast().last ?? "") ?? 0
                guard !id.isMultiple(of: 3) else { return .json(#"{"fields":[]}"#) }
                let lines = Array(repeating: "Example author. Example chapter, pages 30–58.", count: id % 13 + 1)
                let reading = lines.joined(separator: #"\n"#)
                return .json(#"{"fields":[{"headingText":"Readings","text":"\#(reading)","isPlainText":true,"type":0}]}"#)
            case "courses/{id}/topics/v1":
                return .json(FixtureResponses.page(topics.joined(separator: ","), count: topics.count))
            default:
                return nil
            }
        }
    }
}
