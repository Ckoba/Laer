#if DEBUG
import Foundation
import LaerCore

/// A course whose every lecture is its own topic, with a recurring exercise topic between them, as some
/// courses are organised: 48 plans of uneven height, half of them past. Switched on with
/// `-LaerFixtureManyTopics YES` beside fixture mode, it replaces Course two's plans. Synthetic text only.
public enum ManyTopicsFixtures {
    public static let courseId = 12
    public static let planCount = 48

    /// The plan ids in date order.
    public static func planID(_ index: Int) -> Int { 2_000 + index }

    /// The topic plan `index` sits in: every fourth plan is an exercise class, every other plan a lecture
    /// topic of its own.
    public static func topic(of index: Int) -> (id: Int, name: String) {
        index % 4 == 3 ? (3_000, "Exercise classes") : (3_001 + index, "Lecture topic \(index + 1)")
    }

    public static func plans(now: Date = Date()) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = FixtureResponses.profileTimeZone
        let today = calendar.startOfDay(for: now)
        let line = "Read the example chapter before class and bring two questions about it. "
        return (0..<planCount).map { index in
            let start = today.addingTimeInterval(Double(index - planCount / 2) * 2 * 86_400 + 10.25 * 3600)
            let files = (0..<(index * 7 % 5)).map { (planID(index) * 10 + $0, "Example reading \(index + 1)-\($0 + 1).pdf") }
            let note: String? = switch index % 3 {
            case 0: "<p>" + String(repeating: line, count: 1 + index % 5) + "</p>"
            case 1: nil
            default: "<p>Room change for this session.</p>"
            }
            let topic = topic(of: index)
            return FixturePlans.plan(
                id: planID(index), title: topic.id == 3_000 ? "Exercise \(index / 4 + 1)" : "Lecture \(index + 1): an example subject",
                start: start, stop: start.addingTimeInterval(1.75 * 3600), courseId: courseId, description: note,
                topic: (id: topic.id, name: topic.name), resources: files
            )
        }
    }

    public static func topics() -> String {
        var seen: Set<Int> = []
        let items = (0..<planCount).map(topic(of:)).filter { seen.insert($0.id).inserted }
        return FixtureResponses.page(
            items.map { #"{"TopicId": \#($0.id), "TopicName": "\#($0.name)", "FolderId": \#($0.id + 5_000)}"# }.joined(separator: ","),
            count: items.count
        )
    }

    static func body(for request: ReadRequest) -> String? {
        guard request.path.contains("/\(courseId)/") else { return nil }
        switch request.routeTemplate {
        case "course/{id}/plans/all/v1": return FixtureResponses.plansPage(plans())
        case "courses/{id}/topics/v1": return topics()
        default: return nil
        }
    }
}

#endif
