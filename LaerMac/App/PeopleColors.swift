import Foundation
import LaerCore
import Observation

/// The colour each person's circle has, everywhere and from one launch to the next. The hash of a name alone gave the two
/// teachers of a course the same one too often.
///
/// People are met where a list of them is read, before it shows, never where a circle is drawn: so neither the order rows
/// are built in nor a scroll decides anything, and drawing saves nothing.
@MainActor
@Observable
final class PeopleColors {
    /// One person as saved: a number made from the name, never the name.
    private struct Kept: Codable {
        let person: Int
        let color: Int
    }

    static let limit = 1000

    /// By the number made from the name.
    private var colors: [Int: Int]
    /// Those saved, the longest not met first. The others were only found by a search and are forgotten at the end.
    @ObservationIgnored private var kept: [Int]
    private let file: URL
    private let reads: AccountReads

    init(folder: URL, reads: AccountReads) {
        self.reads = reads
        file = folder.appending(path: "people-colors.json")
        let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Kept].self, from: $0) } ?? []
        colors = Dictionary(saved.map { ($0.person, $0.color) }, uniquingKeysWith: { first, _ in first })
        kept = saved.map(\.person)
    }

    func color(of name: String?) -> Int {
        let person = Avatar.tintSeed(name)
        return colors[person] ?? person
    }

    /// Gives a colour to those of `names` who have none yet. The names show together, so each gets the one fewest of them
    /// have, then the one fewest people have at all, then the name's own. Who is named most often chooses first: with more
    /// people than colours, those who write most still differ.
    func meet(_ names: [String?], keeping: Bool = true) {
        var mentions: [Int: Int] = [:]
        for case let name? in names where !name.isBlank { mentions[Avatar.tintSeed(name), default: 0] += 1 }
        guard !mentions.isEmpty, !reads.isClosed else { return }
        let count = NewUITokens(scheme: .light).personPalette.count
        var together = Array(repeating: 0, count: count), overall = together
        for person in mentions.keys { if let color = colors[person] { together[color % count] += 1 } }
        for person in kept { if let color = colors[person] { overall[color % count] += 1 } }
        var updated = colors
        for (person, _) in mentions.filter({ colors[$0.key] == nil }).sorted(by: { ($1.value, $0.key) < ($0.value, $1.key) }) {
            let own = person % count
            let color = (0..<count).min {
                (together[$0], overall[$0], $0 == own ? 0 : 1, $0) < (together[$1], overall[$1], $1 == own ? 0 : 1, $1)
            } ?? own
            updated[person] = color
            together[color] += 1
            overall[color] += 1
        }
        if updated.count != colors.count { colors = updated }
        if keeping { keep(Set(mentions.keys)) }
    }

    private func keep(_ people: Set<Int>) {
        let known = kept.count
        kept = kept.filter { !people.contains($0) } + people.sorted()
        // Who was already saved only moves to the end, which is saved with the next new person.
        guard kept.count > known else { return }
        kept.removeFirst(max(0, kept.count - Self.limit))
        let saved = kept.compactMap { person in colors[person].map { Kept(person: person, color: $0) } }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(saved).write(to: file, options: .atomic)
    }

    // MARK: - Lists of people

    /// Whoever has a circle in a list just read.
    func meet<Record>(in records: [Record], me: Int?) {
        switch records {
        case let posts as [Bulletin]:
            meet(posts.map(\.publishedBy?.fullName))
        case let comments as [BulletinComment]:
            meet(comments.map(\.author?.fullName))
        case let notices as [ParityNotification]:
            meet(notices.filter { $0.isAnonymous != true }.map(\.publishedBy?.fullName))
        case let threads as [MessageThread]:
            // The list of conversations and the bell first, then who writes in each conversation.
            meet(threads.flatMap { thread -> [String?] in
                let sender = Self.senders([thread.lastMessage].compactMap { $0 }, me: me)
                guard case .person(let name, _) = NewMessagesText.badge(thread, me: me) else { return sender }
                return sender + [name]
            })
            for thread in threads { meet(Self.senders(thread.recentMessages?.items ?? [], me: me)) }
        default: break
        }
    }

    /// The person's own messages have no circle.
    static func senders(_ messages: [InstantMessage], me: Int?) -> [String?] {
        messages.filter { me == nil || $0.createdBy != me }.map(\.createdByName)
    }
}

extension AppModel {
    /// Which of the palette's colours a person's circle has.
    func personColor(_ name: String?) -> Int { account?.people.color(of: name) ?? Avatar.tintSeed(name) }

    /// Before the list shows, so no circle changes colour on screen.
    func meetPeople<Record>(in records: [Record]) { account?.people.meet(in: records, me: account?.person.personId) }
}
