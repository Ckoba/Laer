import Foundation
import Testing
@testable import LaerCore

@Suite struct UpdateTextTests {
    private func update(_ text: String, author: String? = "Ada Lovelace") -> CourseUpdate {
        CourseUpdate(notificationId: 1, text: text, publishedBy: author.map { CourseUpdate.Author(fullName: $0) })
    }

    @Test(arguments: [
        ("Ada Lovelace updated notes.pdf in Public Policy, spring 26.  City.", "Ada Lovelace updated notes.pdf"),
        ("Ada Lovelace har tilføjet a.pdf og 2 andre elementer i Public Policy, spring 26. City.", "Ada Lovelace har tilføjet a.pdf og 2 andre elementer"),
        ("Ada Lovelace posted in Public Policy", "Ada Lovelace posted"),
        ("Public Policy, spring 26. City mentions the exam moved.", "Public Policy, spring 26. City mentions the exam moved."),
        ("Ada Lovelace updated notes.pdf", "Ada Lovelace updated notes.pdf"),
        ("Public Policy", "Public Policy"),
        ("Ada Lovelace shared new Public Policy.", "Ada Lovelace shared new Public Policy."),
        ("Ada Lovelace updated notes in-Public Policy", "Ada Lovelace updated notes in-Public Policy"),
    ])
    func dropsTrailingCourse(text: String, expected: String) {
        #expect(update(text).text(withoutCourse: ["Public Policy, spring 26. City.", "Public Policy"]) == expected)
    }

    @Test func knowsWhenTheSentenceNamesItsAuthor() {
        #expect(update("Ada Lovelace updated notes.pdf").textNamesAuthor)
        #expect(!update("The exam moved to Friday").textNamesAuthor)
        #expect(!update("Ada Lovelace updated notes.pdf", author: nil).textNamesAuthor)
        #expect(!update("Ada Lovelace-Smith updated notes.pdf").textNamesAuthor)
    }

    @Test func dropsLeadingAuthor() {
        let named = update("Ada Lovelace updated notes.pdf")
        #expect(named.droppingAuthor(from: "Ada  Lovelace updated notes.pdf") == "updated notes.pdf")
        #expect(named.droppingAuthor(from: "The exam moved") == "The exam moved")
        #expect(named.droppingAuthor(from: "Ada Lovelace") == "Ada Lovelace")
    }
}
