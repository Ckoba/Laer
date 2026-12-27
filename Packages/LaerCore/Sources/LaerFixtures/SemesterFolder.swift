#if DEBUG
import Foundation
import LaerCore

/// A semester read from a folder on this Mac: `semester.json` with the real files beside it. `SemesterFixtures`
/// serves it through its own routes, so a test copy can hold somebody's own courses without a word of them
/// in the repository. `tools/qa-data.py` makes such a folder and `just qa` opens a copy on it.
/// Dates are ISO 8601. The signed-in person is `me` (1001).
public struct SemesterFolder: Decodable, Sendable {
    public static let fileName = "semester.json"
    public static let me = 1001

    struct Course: Decodable, Sendable {
        let id: Int
        let title: String
        var code: String?
        /// False for a course that sits under Archived.
        var isActive: Bool?
        var updated: Date?
        var topics: [String]?
        var sessions: [Session]?
        /// The Resources tree, as the site orders it.
        var resources: [Item]?
        var posts: [Post]?
        /// Lines of the course stream that are not posts, such as "added a file".
        var updates: [Update]?
        /// Calendar bookings that belong to no session.
        var bookings: [Booking]?
        var people: [Person]?
    }

    struct Session: Decodable, Sendable {
        let id: Int
        var title: String?
        var topic: String?
        var start: Date?
        var end: Date?
        /// The calendar entry's title. Without one, the session has no entry of its own.
        var booking: String?
        var description: String?
        var readings: String?
        /// IDs from the Resources tree.
        var files: [Int]?
    }

    struct Item: Decodable, Sendable {
        let id: Int
        let name: String
        /// Set for a folder.
        var items: [Item]?
        /// The file, relative to the folder. A PDF without one is drawn; anything else opens on the website only.
        var path: String?
        /// The page's text, as HTML, when the item is a page and not a file.
        var text: String?
        var type: String?
    }

    struct Post: Decodable, Sendable {
        let id: Int
        let by: String
        let date: Date
        let text: String
        var isPinned: Bool?
    }

    struct Update: Decodable, Sendable {
        let id: Int
        let by: String
        let date: Date
        let text: String
        var file: Int?
    }

    struct Booking: Decodable, Sendable {
        let id: Int
        let title: String
        let start: Date
        let end: Date
    }

    struct Person: Decodable, Sendable {
        let id: Int
        let name: String
        var role: String?
    }

    struct Conversation: Decodable, Sendable {
        let id: Int
        var name: String?
        let people: [Person]
        /// Oldest first.
        let messages: [Message]
        /// How many of the newest are unread.
        var unread: Int?
    }

    struct Message: Decodable, Sendable {
        let by: Int
        let date: Date
        let text: String
    }

    struct Task: Decodable, Sendable {
        let id: Int
        let title: String
        let course: Int
        let element: Int
        var type: String?
        var status: String?
        var deadline: Date?
        /// The assignment's text, as HTML.
        var text: String?
        /// Whether answers are taken after the deadline. Without it the site says nothing about them.
        var late: Bool?
        var answer: Answer?
    }

    /// What the signed-in person handed in.
    struct Answer: Decodable, Sendable {
        struct File: Decodable, Sendable {
            let id: Int
            let name: String
        }

        let id: Int
        var submitted: Date?
        var isDraft: Bool?
        var text: String?
        var files: [File]?
    }

    struct Notice: Decodable, Sendable {
        let id: Int
        let course: Int
        let by: String
        let date: Date
        let text: String
        var file: Int?
        var isRead: Bool?
    }

    let courses: [Course]
    let conversations: [Conversation]?
    let tasks: [Task]?
    let notifications: [Notice]?

    static func read(_ folder: URL) throws -> SemesterFolder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SemesterFolder.self, from: Data(contentsOf: folder.appending(path: fileName)))
    }
}

extension SemesterFolder.Item {
    /// This item and everything inside it.
    var all: [SemesterFolder.Item] { [self] + (items ?? []).flatMap(\.all) }
}

/// What the person changed in a copy opened on a folder. It is kept beside the copy's data, so a message
/// sent before quitting is still there after. Nothing here leaves the Mac.
public final class SemesterWrites: @unchecked Sendable {
    struct Sent: Codable, Sendable {
        let id: Int
        let thread: Int
        /// The people of a conversation started here; empty in one the folder holds.
        let people: [Int]
        let date: Date
        let text: String
        var attachment: Attachment?
    }

    struct Attachment: Codable, Sendable {
        let id: String
        let name: String
    }

    struct State: Codable, Sendable {
        var sent: [Sent] = []
        var deleted: Set<Int> = []
        var starred: Set<Int> = []
        var attachments: [Attachment] = []
        var readNotices: Set<Int> = []
        var readThreads: [Int: Int] = [:]
        var courseStars: [Int: Bool] = [:]
        var taskStatus: [Int: String] = [:]
    }

    private let lock = NSLock()
    private let folder: URL
    private var stored: State

    public init(folder: URL) {
        self.folder = folder
        stored = (try? JSONDecoder().decode(State.self, from: Data(contentsOf: folder.appending(path: "writes.json")))) ?? State()
    }

    var state: State { lock.withLock { stored } }

    func change(_ body: (inout State) -> Void) {
        lock.withLock {
            body(&stored)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(stored).write(to: folder.appending(path: "writes.json"), options: .atomic)
        }
    }

    func keep(_ data: Data, as attachment: Attachment) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appending(path: attachment.id), options: .atomic)
        change { $0.attachments.append(attachment) }
    }

    static let attachmentPath = "/file/sent/"

    /// The bytes and name of a sent attachment, by the path its message names.
    public func attachment(at path: String) -> (data: Data, name: String)? {
        guard path.hasPrefix(Self.attachmentPath), let kept = state.attachments.first(where: { path == Self.attachmentPath + $0.id }),
              let data = try? Data(contentsOf: folder.appending(path: kept.id)) else { return nil }
        return (data, kept.name)
    }
}

extension SemesterFixtures {
    /// The routes a folder answers differently from the invented semester; nil leaves a read to the shared ones.
    func body(for request: ReadRequest, in folder: SemesterFolder, course: Course?) -> String? {
        let state = writes?.state ?? .init()
        func number(after name: String) -> Int? {
            let parts = request.path.split(separator: "/")
            return parts.firstIndex(of: Substring(name)).flatMap { $0 + 1 < parts.count ? Int(parts[$0 + 1]) : nil }
        }
        switch request.routeTemplate {
        case "pages/{id}/v1":
            let file = number(after: "pages").flatMap { files[$0] }
            guard let file, let text = file.page else { return "{}" }
            return json(["elementId": file.id, "title": file.name, "layout": "OneColumn", "isActive": true,
                         "contentBlocks": [["contentBlockId": 1, "type": "Text", "order": 1, "processedText": text] as [String: Any]]])
        case "courses/{id}/participants/v3":
            return page((course?.folder?.people ?? []).map { ["PersonId": $0.id, "FullName": $0.name, "Role": $0.role ?? "Student"] })
        case "tasks/v1":
            return page((folder.tasks ?? []).map { task -> [String: Any] in
                let status: String = state.taskStatus[task.element] ?? task.status ?? "NotStarted"
                let place: String = folder.courses.first { $0.id == task.course }?.title ?? ""
                var item: [String: Any] = [
                    "TaskId": task.id, "Title": task.title, "LocationId": task.course, "ElementId": task.element,
                    "LocationTitle": place, "ElementType": task.type ?? "LearningToolElement", "Status": status]
                item["Deadline"] = task.deadline.map(stamp)
                return item
            })
        case "assignments/{id}/v1":
            guard let task = folder.tasks?.first(where: { $0.element == number(after: "assignments") }), let text = task.text else { return nil }
            var item: [String: Any] = ["ElementId": task.element, "Title": task.title, "Text": text, "SubmissionType": "Individual"]
            item["Deadline"] = task.deadline.map(stamp)
            item["IsSubmissionAfterDeadlineAllowed"] = task.late
            item["AnswerId"] = task.answer?.id
            return json(item)
        case "assignments/{id}/answers/persons/{id}/v1":
            guard let answer = folder.tasks?.first(where: { $0.element == number(after: "assignments") })?.answer else { return nil }
            var item: [String: Any] = ["AnswerId": answer.id, "IsDraft": answer.isDraft ?? false,
                                       "Files": (answer.files ?? []).map { ["FileId": $0.id, "Name": $0.name] as [String: Any] }]
            item["Submitted"] = answer.submitted.map(stamp)
            item["Text"] = answer.text
            return json(item)
        case "notifications/v2":
            return page((folder.notifications ?? []).map { notice -> [String: Any] in
                let host = "https://example.itslearning.com"
                let link = notice.file.map { "LearningToolElement/ViewLearningToolElement.aspx?LearningToolElementId=\($0)" }
                    ?? "Course/Course.aspx?CourseId=\(notice.course)"
                return ["NotificationId": notice.id, "Text": notice.text, "PublishedDate": stamp(notice.date), "PublishedBy": ["FullName": notice.by],
                        "IsRead": isRead(notice, state), "Url": "\(host)/ContentArea/ContentArea.aspx?LocationID=\(notice.course)&LocationType=1",
                        "ContentUrl": "\(host)/\(link)"]
            })
        case "notifications/unread/count/v1":
            return String((folder.notifications ?? []).filter { !isRead($0, state) }.count)
        case "instantmessages/messagethreads/unread/count/v1":
            return String(threads(folder, state).filter(\.isUnread).count)
        case "instantmessages/messagethreads/v4":
            let threads = threads(folder, state).map(json)
            return json(["Threads": ["EntityArray": threads, "Total": threads.count] as [String: Any], "HasMore": false])
        case "instantmessages/messagethreads/{id}/messages/v3":
            let thread = threads(folder, state).first { $0.id == number(after: "messagethreads") }
            let before = request.query.first { $0.name == "fromId" }?.value.flatMap(Int.init) ?? .max
            let messages = (thread?.messages ?? []).filter { ($0["MessageId"] as! Int) < before }
            if let thread, let newest = thread.messages.first?["MessageId"] as? Int, state.readThreads[thread.id] != newest {
                writes?.change { $0.readThreads[thread.id] = newest }
            }
            return json(["HasMore": false, "Messages": ["EntityArray": messages, "Total": messages.count] as [String: Any]])
        case "instantmessages/recipients/search/v1":
            let text = request.query.first { $0.name == "searchText" }?.value ?? ""
            let found = people(folder).filter { $0.id != SemesterFolder.me && $0.name.localizedStandardContains(text) }
            return list(found.map { person -> [String: Any] in
                ["Id": person.id, "Label": person.name, "UserName": "person\(person.id)", "TypeName": "Person", "CanReceive": true,
                 "RoleInHierarchyTitle": person.role ?? "Student"]
            })
        default:
            return nil
        }
    }

    /// Keeps one write and answers it as the site would; nil when a canned answer does.
    public func answer(_ request: WriteRequest) -> String? {
        guard let folder, let writes else { return nil }
        let number = request.path.split(separator: "/").compactMap { Int($0) }.first
        let body: [String: Any] = if case .json(let data) = request.body {
            (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        } else { [:] }
        switch request.routeTemplate {
        case "instantmessages/attachment/v1":
            guard case .multipart(let parts) = request.body else { return nil }
            let kept = parts.map { ($0.data, SemesterWrites.Attachment(id: UUID().uuidString, name: $0.fileName)) }
            for (data, attachment) in kept { writes.keep(data, as: attachment) }
            return list(kept.map { ["m_Item1": $0.1.id, "m_Item2": $0.1.name] })
        case "instantmessages/v2":
            let people = (body["ToPersonIds"] as? [Int] ?? []).sorted()
            let files = body["FileIds"] as? [String] ?? []
            let known = threads(folder, writes.state)
            let id = body["InstantMessageThreadId"] as? Int
                ?? known.first { Set($0.people.map(\.id)) == Set(people) && $0.name == nil }?.id
                ?? (known.map(\.id).max() ?? 0) + 1
            let started = !known.contains { $0.id == id }
            writes.change { state in
                let next = 1_000_000 + state.sent.count
                let text = body["Text"] as? String ?? ""
                // One message carries one file, so more files make more messages.
                for offset in 0..<max(1, files.count) {
                    state.sent.append(.init(
                        id: next + offset, thread: id, people: started ? people : [], date: Date(), text: offset == 0 ? text : "",
                        attachment: offset < files.count ? state.attachments.first { $0.id == files[offset] } : nil))
                }
                state.readThreads[id] = state.sent.last?.id
            }
            return threads(folder, writes.state).first { $0.id == id }.map { json(json($0)) }
        case "instantmessages/{id}/v1", "instantmessages/togglemessagestar/{id}/v1":
            guard let number else { return nil }
            writes.change { state in
                if request.method == .delete { state.deleted.insert(number) } else { state.starred.formSymmetricDifference([number]) }
            }
            return threads(folder, writes.state).flatMap(\.messages).first { $0["MessageId"] as? Int == number }.map(json)
        case "courses/{id}/toggleFavorite/v1":
            guard let number, let course = courses.first(where: { $0.id == number }) else { return nil }
            writes.change { $0.courseStars[number] = !($0.courseStars[number] ?? course.isActive) }
            return ""
        case "assignments/{id}/tasks/status/v1", "element/embedded/{id}/tasks/status/v1":
            guard let number, let status = body["TaskStatus"] as? String else { return nil }
            writes.change { $0.taskStatus[number] = status }
            return ""
        case "notifications/v2":
            guard case .json(let data) = request.body,
                  let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
            writes.change { $0.readNotices.formUnion(items.compactMap { $0["NotificationId"] as? Int }) }
            return ""
        default:
            return nil
        }
    }

    private func list(_ items: [[String: Any]]) -> String { "[\(items.map(json).joined(separator: ","))]" }

    private struct Thread {
        let id: Int
        let name: String?
        let people: [SemesterFolder.Person]
        /// Newest first.
        let messages: [[String: Any]]
        let lastRead: Int
        var isUnread: Bool { (messages.first?["MessageId"] as? Int ?? 0) > lastRead }
    }

    private func isRead(_ notice: SemesterFolder.Notice, _ state: SemesterWrites.State) -> Bool {
        notice.isRead == true || state.readNotices.contains(notice.id)
    }

    private func people(_ folder: SemesterFolder) -> [SemesterFolder.Person] {
        let all = folder.courses.flatMap { $0.people ?? [] } + (folder.conversations ?? []).flatMap(\.people)
        var seen: Set<Int> = []
        return all.filter { seen.insert($0.id).inserted }
    }

    /// Conversations with what was sent since, newest first. A message carries its time as the sort index of its thread.
    private func threads(_ folder: SemesterFolder, _ state: SemesterWrites.State) -> [Thread] {
        let known = people(folder)
        func message(_ id: Int, _ by: Int, _ date: Date, _ text: String, _ file: SemesterWrites.Attachment? = nil) -> [String: Any] {
            let gone = state.deleted.contains(id)
            let name: String = by == SemesterFolder.me ? "Alex Example" : known.first { $0.id == by }?.name ?? ""
            var message: [String: Any] = [
                "SortIndex": Int(date.timeIntervalSince1970),
                "MessageId": id, "Text": gone ? "" : text, "CreatedBy": by, "Created": stamp(date), "IsDeleted": gone,
                "CreatedByName": name, "IsStarred": state.starred.contains(id), "CanDelete": by == SemesterFolder.me && !gone]
            if let file, !gone { message["AttachmentName"] = file.name; message["AttachmentUrl"] = SemesterWrites.attachmentPath + file.id }
            return message
        }
        func sent(_ thread: Int) -> [[String: Any]] {
            state.sent.filter { $0.thread == thread }.map { message($0.id, SemesterFolder.me, $0.date, $0.text, $0.attachment) }
        }
        var next = 1_000
        let given = (folder.conversations ?? []).map { talk in
            let messages = talk.messages.map { item in
                next += 1
                return message(next, item.by, item.date, item.text)
            }
            let read = state.readThreads[talk.id] ?? next - (talk.unread ?? 0)
            return Thread(id: talk.id, name: talk.name, people: talk.people, messages: (messages + sent(talk.id)).reversed(), lastRead: read)
        }
        let started = state.sent.filter { !$0.people.isEmpty }.map { first in
            Thread(id: first.thread, name: nil, people: known.filter { first.people.contains($0.id) },
                   messages: sent(first.thread).reversed(), lastRead: .max)
        }
        var seen: Set<Int> = []
        return (given + started).filter { seen.insert($0.id).inserted }
            .sorted { ($0.messages.first?["SortIndex"] as? Int ?? 0) > ($1.messages.first?["SortIndex"] as? Int ?? 0) }
    }

    private func json(_ thread: Thread) -> [String: Any] {
        let people = thread.people.map { ($0.id, $0.name) } + [(SemesterFolder.me, "Alex Example")]
        var item: [String: Any] = [
            "InstantMessageThreadId": thread.id, "LastReadInstantMessageId": thread.lastRead == .max ? 2_000_000 : thread.lastRead,
            "SortIndex": thread.messages.first?["SortIndex"] ?? 0,
            "Participants": people.map { ["PersonId": $0.0, "FullName": $0.1] as [String: Any] },
            "Messages": ["EntityArray": thread.messages, "Total": thread.messages.count] as [String: Any]]
        item["LastMessage"] = thread.messages.first
        item["Name"] = thread.name
        return item
    }
}
#endif
