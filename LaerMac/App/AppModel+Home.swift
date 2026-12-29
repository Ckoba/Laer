import AppKit
import Foundation
import LaerCore

extension AppModel {
    // MARK: - School links

    func open(_ link: StudyLink) {
        if let url = link.url { NSWorkspace.shared.open(url) }
    }

    static let examPlanTabID = "exam-plan"

    func openExamPlan(page: Int? = nil) {
        guard let file = account?.school.examPlan.fileURL else { return }
        // A tab that shows a newer plan than it was opened with stays as it is.
        let replaced = reader.tabs.first { $0.id == Self.examPlanTabID && $0.openingID != nil }
        reader.item = ViewerItem(id: Self.examPlanTabID, title: "Exam plan", fileURL: file,
                                startPage: page ?? replaced?.startPage, openingID: replaced?.openingID,
                                pageRequest: page == nil ? nil : UUID())
    }

    /// A new exam plan was saved in place of the one that may be open.
    func examPlanReplaced() {
        guard let tab = reader.tabs.first(where: { $0.id == Self.examPlanTabID }) else { return }
        reader.fileReplaced(tab.id, page: viewerPage(for: tab))
    }
}
