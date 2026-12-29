import LaerCore
import SwiftUI

/// A course's gradebook columns with the signed-in person's results where the site shows them.
struct GradesView: View {
    @Environment(AppModel.self) private var model
    @State private var record: CollectionLoader<AssessmentRecord>
    @State private var results: CollectionLoader<PersonAssessments>
    @State private var hasLoaded = false

    init(course: Course) {
        let courseId = course.courseId
        _record = State(initialValue: CollectionLoader(.grades(courseId: courseId)))
        _results = State(initialValue: CollectionLoader(.gradeResults(courseId: courseId)))
    }

    var body: some View {
        let items = (record.records.first?.items ?? []) + (record.records.first?.finalItems ?? [])
        PageScroll(spacing: 0, lazy: true) {
            FreshnessLine(state: freshness)
            if items.isEmpty {
                EmptyState(state: record.state, empty: "Nothing is graded in this course yet")
            } else if results.state.lastSuccess == nil {
                // Until the results have been read, no item can be called graded or not.
                EmptyState(state: HomeContent.displayState(results.state, hasLoaded: hasLoaded), empty: "")
            }
            ForEach(items) { item in
                HStack(alignment: .firstTextBaseline, spacing: Space.s12) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text(item.title ?? "Untitled")
                            .font(item.isFinal == true ? Type.t13.weight(.semibold) : Type.t13)
                            .foregroundStyle(Color.text)
                            .lineLimit(2)
                        if let deadline = StudyDates.usable(item.deadline) {
                            Text(deadline.formatted(date: .abbreviated, time: .omitted))
                                .font(Type.t11)
                                .foregroundStyle(Color.textMuted)
                        }
                    }
                    Spacer(minLength: Space.s8)
                    if results.state.lastSuccess != nil {
                        Text(resultText(for: item))
                            .font(Type.t13)
                            .foregroundStyle(Color.text)
                            .monospacedDigit()
                    }
                }
                .plainRow()
                .accessibilityElement(children: .combine)
            }
        }
        .dividedRows()
        .task {
            await record.load(using: model)
            await results.load(using: model)
            hasLoaded = true
        }
        .courseRefresh {
            await record.refresh(using: model)
            await results.refresh(using: model)
        }
    }

    /// The columns' own state, or a failed read of saved results.
    private var freshness: CollectionState {
        if case .failed = results.state.phase, results.state.lastSuccess != nil { return results.state }
        return record.state
    }

    /// A score, a scale value, exempt, or "Not graded". Unknown is never shown as zero.
    private func resultText(for item: GradeItem) -> String {
        guard let result = myResults[item.gradeBookItemId], result.assessmentVisible != false else { return "Not graded" }
        if result.isExempt == true { return "Exempt" }
        if let scaleItem = result.overwrittenAssessmentItemId, let title = scaleTitles[scaleItem] { return title }
        if let score = result.overwrittenScore ?? result.score {
            let value = score.formatted(.number.precision(.fractionLength(0...2)))
            if let max = item.maxScore { return "\(value) / \(max.formatted(.number.precision(.fractionLength(0...2))))" }
            return value
        }
        return "Not graded"
    }

    private var myResults: [Int: PersonAssessments.Result] {
        guard case .ready(let person) = model.authState,
              let row = results.records.first(where: { $0.personId == person.personId })
        else { return [:] }
        return Dictionary((row.results ?? []).map { ($0.gradeBookItemId, $0) }) { first, _ in first }
    }

    private var scaleTitles: [Int: String] {
        var titles: [Int: String] = [:]
        for scale in record.records.first?.scales ?? [] {
            for value in scale.values ?? [] { titles[value.assessmentItemId] = value.title }
        }
        return titles
    }
}
