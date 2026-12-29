import Foundation
import LaerCore
import LaerFixtures
import SwiftUI
import Testing
@testable import Laer

/// People who show together have circles of different colours, and each keeps theirs.
@MainActor
struct PeopleColorsTests {
    private static let colors = NewUITokens(scheme: .light).personPalette.count
    /// Invented names whose hashes all give the same colour.
    private static let clashing: [String] = Array((1...400).lazy.map { "Person Example\($0)" }.filter { Avatar.tintSeed($0) % colors == 0 }.prefix(12))

    private func slot(_ name: String, _ model: AppModel) -> Int { model.personColor(name) % Self.colors }

    @Test func theAuthorsOfACourseHaveDifferentColors() async throws {
        let authors = Array(Self.clashing.prefix(Self.colors))
        let posts = authors.enumerated().map { index, name in
            #"{"LightBulletinId":\#(index + 1),"Text":"Post","PublishedBy":{"FullName":"\#(name)"}}"#
        }
        let transport = specTransport { request in
            guard request.routeTemplate == "courses/{id}/bulletins/v1" else { return nil }
            return .json(FixtureResponses.page(posts.joined(separator: ","), count: posts.count))
        }
        try await withTestModel(transport: transport) { model in
            let loader = CollectionLoader(.bulletins(courseId: 11))
            await loader.refresh(using: model)
            try #require(loader.records.compactMap(\.publishedBy?.fullName) == authors)
            #expect(Set(authors.map { slot($0, model) }).count == Self.colors)
        }
    }

    @Test func aPersonKeepsTheColorWhereverAndWheneverTheyAreMet() async throws {
        try await withTestModel { model in
            let names = Self.clashing, account = try #require(model.account)
            account.people.meet(Array(names.prefix(3)))
            let first = names.prefix(3).map { slot($0, model) }
            #expect(Set(first).count == 3)
            account.people.meet(names.reversed())
            #expect(names.prefix(3).map { slot($0, model) } == first)

            let next = PeopleColors(folder: account.folder, reads: account.reads)
            #expect(names.map(next.color(of:)) == names.map(model.personColor), "after a relaunch")
        }
    }

    /// Whoever comments has a circle too, right under the post.
    @Test func theAuthorsOfCommentsAreMetBeforeTheyShow() async throws {
        let names = ["Alex Example", "Kim Example", "Robin Example", "Sam Example"]
        let comments = try names.enumerated().map { index, name in
            try JSONDecoder().decode(BulletinComment.self, from: Data(
                #"{"Id":\#(index + 1),"CommentText":"Thanks","Author":{"FullName":"\#(name)"}}"#.utf8))
        }
        try await withTestModel { model in
            model.meetPeople(in: comments)
            let count = NewUITokens(scheme: .light).personPalette.count
            #expect(Set(names.map { model.personColor($0) % count }).count == names.count)
        }
    }

    @Test func theOrderOfAListDecidesNothingAndWhoWritesMostDiffers() async throws {
        // Twelve people for seven colours; the last two write nearly everything.
        let names = Self.clashing, busy = Array(names.suffix(2))
        let list = names + busy + busy
        var found: [[Int]] = []
        for order in [list, list.reversed()] {
            try await withTestModel { model in
                try #require(model.account).people.meet(order)
                found.append(names.map { slot($0, model) })
            }
        }
        #expect(found[0] == found[1])
        #expect(found[0][10] != found[0][11])
        #expect(Dictionary(grouping: found[0]) { $0 }.values.allSatisfy { $0.count <= 2 }, "no colour is used up first")
    }

    @Test func drawingAndSearchingSaveNobodyAndNoNameIsSaved() async throws {
        try await withTestModel { model in
            let account = try #require(model.account), file = account.folder.appending(path: "people-colors.json")
            let names = Self.clashing
            _ = names.map(model.personColor)
            account.people.meet(Array(names.prefix(4)), keeping: false)
            #expect(!FileManager.default.fileExists(atPath: file.path))
            let found = slot(names[2], model)
            #expect(Set(names.prefix(4).map { slot($0, model) }).count == 4)

            account.people.meet([names[2]])
            #expect(slot(names[2], model) == found, "who is written to keeps the colour the search showed")
            let saved = try String(contentsOf: file, encoding: .utf8)
            #expect(!saved.contains("Person") && !saved.contains("Example"))
            #expect(saved.components(separatedBy: "color").count == 2, "only the one written to")
        }
    }

    @Test func theSavedListStopsGrowingAndKeepsWhoWasMetLast() async throws {
        try await withTestModel { model in
            let account = try #require(model.account)
            let regular = Self.clashing[1]
            account.people.meet(Array(Self.clashing.prefix(2)))
            let color = slot(regular, model)
            for part in 0..<3 {
                account.people.meet((0..<450).map { "Passer By\(part)x\($0)" })
                account.people.meet([regular])
            }
            account.people.meet(["Someone New"])
            let file = account.folder.appending(path: "people-colors.json")
            #expect(try String(contentsOf: file, encoding: .utf8).components(separatedBy: "color").count - 1 == PeopleColors.limit)
            #expect(PeopleColors(folder: account.folder, reads: account.reads).color(of: regular) == color)
        }
    }

    @Test func theNextAccountStartsAfreshAndRemovingLocalDataRemovesTheColors() async throws {
        try await withTestModel { model in
            let account = try #require(model.account), names = Self.clashing
            account.people.meet(names)
            let file = account.folder.appending(path: "people-colors.json")
            try #require(FileManager.default.fileExists(atPath: file.path))
            await model.installVerifiedIdentityForTesting(Person(personId: 2002))
            #expect(names.map(model.personColor) == names.map { Avatar.tintSeed($0) })
            account.people.meet(["Late Answer"])
            #expect(account.people.color(of: "Late Answer") == Avatar.tintSeed("Late Answer"), "an account that was left learns nobody")

            await model.signOut(removeLocalData: true)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    /// The bell, the list of conversations and a group's messages, each through the list that is read for it.
    @Test func sendersAndConversationPartnersDiffer() async throws {
        let names = Self.clashing
        try await withTestModel { model in
            let me = try #require(model.account?.person.personId)
            func thread(_ id: Int, _ name: String) -> MessageThread {
                MessageThread(threadId: id, participants: [ParityPerson(personId: me, fullName: "Own Name"), ParityPerson(personId: id, fullName: name)])
            }
            model.meetPeople(in: names.prefix(4).enumerated().map { thread($0 + 9000, $1) })
            #expect(Set(names.prefix(4).map { slot($0, model) }).count == 4)
            #expect(model.personColor("Own Name") == Avatar.tintSeed("Own Name"), "no circle of one's own in the list")
        }
    }
}
