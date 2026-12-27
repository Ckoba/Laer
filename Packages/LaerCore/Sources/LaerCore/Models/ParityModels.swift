import Foundation

// Read-only models for the parity routes. Shapes follow the public REST help pages.
// Identity fields are required; everything else is optional, because institutions and
// roles see different subsets.

/// A person as the parity routes embed them: identity, display name and where their picture is.
public struct ParityPerson: Codable, Sendable, Hashable {
    public var personId: Int?
    public var fullName: String?
    /// The person's picture, absolute or relative to the site. Absent or empty when they have none.
    public var profileImageUrl: String?
    public var profileImageUrlSmall: String?

    /// The full-size picture when the site gives one, else the small one.
    public var imageURLString: String? { ProfileImage.firstUsable(profileImageUrl, profileImageUrlSmall) }

    enum CodingKeys: String, CodingKey {
        case personId = "PersonId"
        case fullName = "FullName"
        case profileImageUrl = "ProfileImageUrl"
        case profileImageUrlSmall = "ProfileImageUrlSmall"
    }

    public init(personId: Int? = nil, fullName: String? = nil, profileImageUrl: String? = nil, profileImageUrlSmall: String? = nil) {
        self.personId = personId
        self.fullName = fullName
        self.profileImageUrl = profileImageUrl
        self.profileImageUrlSmall = profileImageUrlSmall
    }
}

enum ProfileImage {
    /// The first value that is more than whitespace.
    static func firstUsable(_ values: String?...) -> String? {
        values.lazy.compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

// MARK: - Calendar

/// A personal or course calendar event. The personal route names the ID `EventId`,
/// the course route names it `Id`; both decode here.
public struct CalendarEvent: Codable, Sendable, Hashable, Identifiable {
    public var eventId: Int
    public var title: String?
    public var eventDescription: String?
    public var fromDate: Date?
    public var toDate: Date?
    public var eventType: String?
    public var courseId: Int?
    public var locationTitle: String?
    public var locationFriendlyName: String?

    public var id: Int { eventId }
    public var displayLocation: String? {
        if let locationFriendlyName, !locationFriendlyName.isEmpty { return locationFriendlyName }
        return locationTitle
    }

    enum CodingKeys: String, CodingKey {
        case eventId = "EventId"
        case id = "Id"
        case title = "EventTitle"
        case eventDescription = "Description"
        case fromDate = "FromDate"
        case toDate = "ToDate"
        case eventType = "EventType"
        case locationId = "LocationId"
        case courseId = "CourseId"
        case locationTitle = "LocationTitle"
        case locationFriendlyName = "LocationFriendlyName"
    }

    public init(eventId: Int, title: String? = nil, fromDate: Date? = nil, toDate: Date? = nil, courseId: Int? = nil) {
        self.eventId = eventId
        self.title = title
        self.fromDate = fromDate
        self.toDate = toDate
        self.courseId = courseId
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try c.decodeIfPresent(Int.self, forKey: .eventId) {
            eventId = value
        } else {
            eventId = try c.decode(Int.self, forKey: .id)
        }
        title = try c.decodeIfPresent(String.self, forKey: .title)
        eventDescription = try c.decodeIfPresent(String.self, forKey: .eventDescription)
        fromDate = try c.decodeIfPresent(Date.self, forKey: .fromDate)
        toDate = try c.decodeIfPresent(Date.self, forKey: .toDate)
        eventType = try c.decodeIfPresent(String.self, forKey: .eventType)
        // A course event carries CourseId; a personal course event carries LocationId.
        courseId = try c.decodeIfPresent(Int.self, forKey: .courseId)
        if courseId == nil, eventType?.caseInsensitiveCompare("Course") == .orderedSame {
            courseId = try c.decodeIfPresent(Int.self, forKey: .locationId)
        }
        locationTitle = try c.decodeIfPresent(String.self, forKey: .locationTitle)
        locationFriendlyName = try c.decodeIfPresent(String.self, forKey: .locationFriendlyName)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(eventId, forKey: .eventId)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(eventDescription, forKey: .eventDescription)
        try c.encodeIfPresent(fromDate, forKey: .fromDate)
        try c.encodeIfPresent(toDate, forKey: .toDate)
        try c.encodeIfPresent(eventType, forKey: .eventType)
        try c.encodeIfPresent(courseId, forKey: .courseId)
        try c.encodeIfPresent(locationTitle, forKey: .locationTitle)
        try c.encodeIfPresent(locationFriendlyName, forKey: .locationFriendlyName)
    }
}

// MARK: - Pages

/// A page element. This route uses camelCase keys.
public struct PageContent: Codable, Sendable, Hashable, Identifiable {
    public var elementId: Int
    public var title: String?
    public var layout: String?
    public var contentBlocks: [ContentBlock]?
    public var isActive: Bool?

    public var id: Int { elementId }

    /// Numbered blocks first. Keep site order for ties and for blocks without an order.
    public var orderedBlocks: [ContentBlock] {
        (contentBlocks ?? []).enumerated().sorted { lhs, rhs in
            switch (lhs.element.order, rhs.element.order) {
            case let (a?, b?) where a != b: return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    func carryingDownloadHistory(from old: Self) -> Self {
        guard old.elementId == elementId else { return self }
        let oldBlocks = Dictionary(grouping: old.contentBlocks ?? [], by: \.id)
        var page = self
        page.contentBlocks = contentBlocks?.map { block in
            guard let matches = oldBlocks[block.id], matches.count == 1, let oldBlock = matches.first else { return block }
            let oldFiles = Dictionary(grouping: oldBlock.files ?? [], by: \.downloadIdentifier)
            var updated = block
            updated.files = block.files?.map { file in
                guard let matches = oldFiles[file.downloadIdentifier], matches.count == 1,
                      let oldFile = matches.first else { return file }
                return file.carryingDownloadHistory(from: oldFile)
            }
            return updated
        }
        return page
    }
}

/// One block on a page. Keys follow a recorded live shape; block types other than text may
/// carry more fields, so everything but the ID is optional.
public struct ContentBlock: Codable, Sendable, Hashable, Identifiable {
    public var contentBlockId: Int
    public var type: String?
    public var title: String?
    public var rawText: String?
    /// The site's rendered HTML. Draw it natively; never in the signed-in web view.
    public var processedText: String?
    public var order: Int?
    public var layoutZone: String?
    public var files: [ContentFile]?

    public var id: Int { contentBlockId }
    public var html: String? { processedText ?? rawText }
    public var needsFreshHTML: Bool { html?.contains(SignedQuery.redactedValue) == true }

    public init(contentBlockId: Int, type: String? = nil, title: String? = nil, processedText: String? = nil, order: Int? = nil, files: [ContentFile]? = nil) {
        self.contentBlockId = contentBlockId
        self.type = type
        self.title = title
        self.processedText = processedText
        self.order = order
        self.files = files
    }

    public static func hasSignedLink(_ link: String) -> Bool {
        guard let items = URLComponents(string: link)?.queryItems else { return false }
        return !SignedQuery.credentials(in: items).isEmpty
    }

    public static func isRedactedLink(_ link: String) -> Bool {
        link.contains(SignedQuery.redactedValue)
    }

    /// Only open a destination the fresh page still contains unambiguously.
    public func freshLink(matching link: String, relativeTo base: URL? = nil) -> String? {
        func address(_ value: String) -> String? {
            guard let base else { return value }
            return URL(string: value, relativeTo: base)?.absoluteURL.absoluteString
        }
        guard let html, let link = address(link), let identity = SignedQuery.documentURL(link) else { return nil }
        let matches = Set(RichText.links(in: html).compactMap(address).filter {
            !Self.isRedactedLink($0) && SignedQuery.documentURL($0) == identity
        })
        return matches.count == 1 ? matches.first : nil
    }

    var snapshotBlock: Self {
        var block = self
        block.rawText = rawText.map(SignedQuery.redactHTML)
        block.processedText = processedText.map(SignedQuery.redactHTML)
        return block
    }

    enum CodingKeys: String, CodingKey {
        case contentBlockId, type, title, rawText, processedText, order, layoutZone, files
    }

    public func encode(to encoder: any Encoder) throws {
        let block = snapshotBlock
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(contentBlockId, forKey: .contentBlockId)
        try c.encodeIfPresent(type, forKey: .type)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(block.rawText, forKey: .rawText)
        try c.encodeIfPresent(block.processedText, forKey: .processedText)
        try c.encodeIfPresent(order, forKey: .order)
        try c.encodeIfPresent(layoutZone, forKey: .layoutZone)
        try c.encodeIfPresent(files, forKey: .files)
    }
}

public struct ContentFile: Codable, Sendable, Hashable {
    public var fileId: Int?
    public var name: String?
    public var mimeType: String?
    public var size: Int64?
    public var url: String?

    private var cachedLink: LinkIdentity?
    private var earlierDownloadIdentifier: String?

    /// Positive IDs identify files directly. Older pages sometimes omit the ID or return zero.
    public var downloadIdentifier: String {
        if let fileId, fileId > 0 { return String(fileId) }
        return linkIdentity?.downloadIdentifier ?? name ?? ""
    }

    /// The prior hash of the full URL, used for a file saved before signatures were removed from the key.
    public var previousDownloadIdentifier: String? {
        guard (fileId ?? 0) <= 0 else { return nil }
        return linkIdentity?.previous
    }

    public var previousDownloadIdentifiers: [String] {
        guard (fileId ?? 0) <= 0 else { return [] }
        let candidates = [previousDownloadIdentifier, earlierDownloadIdentifier]
        var seen = Set([downloadIdentifier])
        return candidates.compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    fileprivate func carryingDownloadHistory(from old: Self) -> Self {
        // A re-signed URL can inherit a full-URL hash only when the old page proves
        // the document query matched. Path-only keys have no such proof.
        guard let link = linkIdentity, let path = link.bare, link.stable != path,
              old.linkIdentity?.stable == link.stable, (fileId ?? 0) <= 0, (old.fileId ?? 0) <= 0 else { return self }
        var file = self
        file.earlierDownloadIdentifier = old.earlierDownloadIdentifier ?? old.previousDownloadIdentifier
        return file
    }

    public var needsFreshURL: Bool { url == nil && cachedLink != nil }

    private var linkIdentity: LinkIdentity? { url.map(LinkIdentity.init) ?? cachedLink }

    var snapshotURL: String? {
        guard let url, var components = URLComponents(string: url),
              components.query == nil, components.user == nil, components.password == nil else { return nil }
        components.fragment = nil
        return components.string
    }

    enum CodingKeys: String, CodingKey {
        case fileId, name, mimeType, size, url, cachedLink, earlierDownloadIdentifier
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(fileId, forKey: .fileId)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(mimeType, forKey: .mimeType)
        try c.encodeIfPresent(size, forKey: .size)
        let retainedURL = snapshotURL
        try c.encodeIfPresent(retainedURL, forKey: .url)
        try c.encodeIfPresent(earlierDownloadIdentifier, forKey: .earlierDownloadIdentifier)
        if retainedURL == nil {
            // Keep enough identity to reopen saved bytes, without persisting any query values or credentials.
            try c.encodeIfPresent(linkIdentity, forKey: .cachedLink)
        }
    }

    private struct LinkIdentity: Codable, Sendable, Hashable {
        let stable: String
        let previous: String?
        let bare: String?

        // A path-only manifest entry could have come from any query on that path.
        // Use a separate key even when the current title and URL path match.
        var downloadIdentifier: String {
            stable == bare ? "url:" + stable : stable
        }

        init(_ url: String) {
            guard var components = URLComponents(string: url) else {
                stable = Self.hash(url)
                previous = stable
                bare = nil
                return
            }
            previous = (components.query != nil || components.user != nil || components.password != nil)
                ? Self.hash(url) : nil
            let items = components.queryItems ?? []
            components.query = nil
            components.fragment = nil
            components.user = nil
            components.password = nil
            bare = components.string

            let identity = SignedQuery.documentItems(items)
            if identity.isEmpty {
                stable = bare ?? Self.hash(url)
            } else {
                components.queryItems = identity
                stable = Self.hash(components.string ?? url)
            }
        }

        private static func hash(_ url: String) -> String { "sha256:" + StableHash.hex(url) }
    }
}

private enum SignedQuery {
    static let redactedValue = "laer-redacted-link"
    private static let signatureItems: Set<String> = [
        "signature", "sig", "token", "accesstoken", "access_token", "auth_token",
        "expires", "expiry", "key-pair-id", "policy",
    ]
    private static let azureSignatureItems: Set<String> = [
        "sv", "se", "sp", "sr", "st", "spr", "sip", "srt", "ss", "skoid", "sktid", "skt", "ske", "sks", "skv",
    ]

    // Includes queries in plain text and attributes. A numeric HTML entity can occur
    // inside a query even though a literal "#" ends it.
    private static let htmlQueries = try? NSRegularExpression(pattern: #"(?:\?|&(?:quest|#0*63|#[xX]0*3[fF]);)(?:&#[xX]?[0-9a-fA-F]+;|[^\s"'<>#])+"#)

    static func credentials(in items: [URLQueryItem]) -> Set<Int> {
        let names = Set(items.map { $0.name.lowercased() })
        let azureSignature = names.contains("sig") && names.contains("sv")
        return Set(items.indices.filter { index in
            let name = items[index].name.lowercased()
            return signatureItems.contains(name) || name.hasPrefix("x-amz-") || name.hasPrefix("x-goog-")
                || (azureSignature && azureSignatureItems.contains(name))
        })
    }

    static func documentItems(_ items: [URLQueryItem]) -> [URLQueryItem] {
        let credentials = credentials(in: items)
        return items.indices.filter { !credentials.contains($0) }.map { items[$0] }.sorted { $0.name < $1.name }
    }

    static func documentURL(_ link: String) -> String? {
        guard var url = URLComponents(string: link), url.user == nil, url.password == nil else { return nil }
        let items = documentItems(url.queryItems ?? [])
        url.queryItems = items.isEmpty ? nil : items
        return url.string
    }

    static func redactHTML(_ html: String) -> String {
        guard html.contains("?") || html.contains("&"), let htmlQueries else { return html }
        let output = NSMutableString(string: html)
        for match in htmlQueries.matches(in: html, range: NSRange(html.startIndex..., in: html)).reversed() {
            guard let range = Range(match.range, in: html),
                  var url = URLComponents(string: RichText.Entities.decode(String(html[range]))),
                  let items = url.queryItems, var encoded = url.percentEncodedQueryItems else { continue }
            let credentials = credentials(in: items)
            guard !credentials.isEmpty else { continue }
            for index in credentials {
                encoded[index].value = redactedValue
            }
            url.percentEncodedQueryItems = encoded
            if let query = url.string {
                output.replaceCharacters(in: match.range, with: query.replacingOccurrences(of: "&", with: "&amp;"))
            }
        }
        return output as String
    }
}

// MARK: - Assignments

public struct AssignmentFile: Codable, Sendable, Hashable, Identifiable {
    public var fileId: Int
    public var name: String?
    public var mimeType: String?
    public var size: Int64?
    public var lastModified: Date?

    public var id: Int { fileId }

    enum CodingKeys: String, CodingKey {
        case fileId = "FileId"
        case name = "Name"
        case mimeType = "MimeType"
        case size = "Size"
        case lastModified = "LastModified"
    }
}

public struct Assignment: Codable, Sendable, Hashable, Identifiable {
    public var elementId: Int
    public var title: String?
    public var text: String?
    public var isHomework: Bool?
    public var isMandatory: Bool?
    public var deadline: Date?
    public var maxScore: Double?
    public var isActive: Bool?
    public var activeFrom: Date?
    public var activeTo: Date?
    public var isSubmissionAfterDeadlineAllowed: Bool?
    public var canParticipate: Bool?
    public var canSubmitOrEditAnswer: Bool?
    public var submissionType: String?
    public var files: [AssignmentFile]?
    public var answerId: Int?

    public var id: Int { elementId }

    /// One answer handed in for a group. Any other or missing type says nothing about a group.
    public var isForGroup: Bool { submissionType?.caseInsensitiveCompare("Group") == .orderedSame }

    enum CodingKeys: String, CodingKey {
        case elementId = "ElementId"
        case title = "Title"
        case text = "Text"
        case isHomework = "IsHomework"
        case isMandatory = "IsMandatory"
        case deadline = "Deadline"
        case maxScore = "MaxScore"
        case isActive = "IsActive"
        case activeFrom = "ActiveFrom"
        case activeTo = "ActiveTo"
        case isSubmissionAfterDeadlineAllowed = "IsSubmissionAfterDeadlineAllowed"
        case canParticipate = "CanParticipate"
        case canSubmitOrEditAnswer = "CanSubmitOrEditAnswer"
        case submissionType = "SubmissionType"
        case files = "Files"
        case answerId = "AnswerId"
    }
}

/// The signed-in person's own answer to an assignment.
public struct AssignmentAnswer: Codable, Sendable, Hashable, Identifiable {
    public var answerId: Int
    public var isDraft: Bool?
    public var submitted: Date?
    public var text: String?
    public var files: [AssignmentFile]?

    public var id: Int { answerId }

    enum CodingKeys: String, CodingKey {
        case answerId = "AnswerId"
        case isDraft = "IsDraft"
        case submitted = "Submitted"
        case text = "Text"
        case files = "Files"
    }

    /// A saved copy has lost the signature of a link in its text, so the text is read again.
    public var needsFreshText: Bool { text?.contains(SignedQuery.redactedValue) == true }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(answerId, forKey: .answerId)
        try c.encodeIfPresent(isDraft, forKey: .isDraft)
        try c.encodeIfPresent(submitted, forKey: .submitted)
        try c.encodeIfPresent(text.map(SignedQuery.redactHTML), forKey: .text)
        try c.encodeIfPresent(files, forKey: .files)
    }
}

extension AssignmentAnswer {
    /// No submitted answer has been seen from itslearning yet, so only its ID is required: a field of another shape is
    /// left out, and the rest still shows.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        answerId = try c.decode(Int.self, forKey: .answerId)
        isDraft = try? c.decodeIfPresent(Bool.self, forKey: .isDraft)
        submitted = try? c.decodeIfPresent(Date.self, forKey: .submitted)
        text = try? c.decodeIfPresent(String.self, forKey: .text)
        files = (try? c.decodeIfPresent([LooseFile].self, forKey: .files))?.compactMap(\.file)
    }

    private struct LooseFile: Decodable {
        let file: AssignmentFile?

        init(from decoder: any Decoder) throws {
            guard let c = try? decoder.container(keyedBy: AssignmentFile.CodingKeys.self) else { file = nil; return }
            let id = try? c.decodeIfPresent(Int.self, forKey: .fileId)
            let name = try? c.decodeIfPresent(String.self, forKey: .name)
            // Without an ID the file is still named; it opens on the website.
            file = id == nil && name == nil ? nil : AssignmentFile(
                fileId: id ?? 0, name: name,
                mimeType: try? c.decodeIfPresent(String.self, forKey: .mimeType),
                size: try? c.decodeIfPresent(Int64.self, forKey: .size),
                lastModified: try? c.decodeIfPresent(Date.self, forKey: .lastModified))
        }
    }
}

// MARK: - Topics and participants

public struct Topic: Codable, Sendable, Hashable, Identifiable {
    public var topicId: Int
    public var name: String?
    public var folderId: Int?

    public var id: Int { topicId }

    enum CodingKeys: String, CodingKey {
        case topicId = "TopicId"
        case name = "TopicName"
        case folderId = "FolderId"
    }
}

public struct Participant: Codable, Sendable, Hashable, Identifiable {
    public var personId: Int
    public var fullName: String?
    public var role: String?
    public var roleId: Int?
    public var lastVisited: Date?

    public var id: Int { personId }

    enum CodingKeys: String, CodingKey {
        case personId = "PersonId"
        case fullName = "FullName"
        case role = "Role"
        case roleId = "RoleId"
        case lastVisited = "LastVisited"
    }
}

// MARK: - Messages

public struct InstantMessage: Codable, Sendable, Hashable, Identifiable {
    public var messageId: Int64
    public var threadId: Int?
    public var created: Date?
    public var createdBy: Int?
    public var createdByName: String?
    /// The sender's picture as the message itself names it. Use `MessageThread.senderImageURLString(for:)`.
    public var createdByAvatar: String?
    public var text: String?
    public var attachmentUrl: String?
    public var attachmentName: String?
    public var link: String?
    public var linkTitle: String?
    public var isSystemMessage: Bool?
    public var isDeleted: Bool?
    public var isEdited: Bool?
    public var isStarred: Bool?
    public var canDelete: Bool?

    public var id: Int64 { messageId }

    enum CodingKeys: String, CodingKey {
        case messageId = "MessageId"
        case threadId = "InstantMessageThreadId"
        case created = "Created"
        case createdBy = "CreatedBy"
        case createdByName = "CreatedByName"
        case createdByAvatar = "CreatedByAvatar"
        case text = "Text"
        case attachmentUrl = "AttachmentUrl"
        case attachmentName = "AttachmentName"
        case link = "Link"
        case linkTitle = "LinkTitle"
        case isSystemMessage = "IsSystemMessage"
        case isDeleted = "IsDeleted"
        case isEdited = "IsEdited"
        case isStarred = "IsStarred"
        case canDelete = "CanDelete"
    }
}

public struct MessageThread: Codable, Sendable, Hashable, Identifiable {
    public var threadId: Int
    public var name: String?
    public var created: Date?
    public var lastMessage: InstantMessage?
    /// The newest messages, embedded in the thread listing.
    public var recentMessages: MessageBatch?
    public var participants: [ParityPerson]?
    public var sortIndex: Int64?
    public var lastReadMessageId: Int64?

    /// Unread when the newest message is newer than the last one this person read.
    public var hasUnread: Bool {
        guard let last = lastMessage?.messageId else { return false }
        guard let read = lastReadMessageId else { return true }
        return last > read
    }

    public var id: Int { threadId }

    public init(threadId: Int, participants: [ParityPerson]? = nil) {
        self.threadId = threadId
        self.participants = participants
    }

    /// Where a message's sender's picture is: the message's own avatar field, else the thread's
    /// participant with the sender's person id (or, without an id, the same name).
    public func senderImageURLString(for message: InstantMessage) -> String? {
        if let own = ProfileImage.firstUsable(message.createdByAvatar) { return own }
        let people = participants ?? []
        if let sender = message.createdBy, let match = people.first(where: { $0.personId == sender }) {
            return match.imageURLString
        }
        if message.createdBy == nil, let name = message.createdByName, !name.isEmpty {
            return people.first { $0.fullName == name }?.imageURLString
        }
        return nil
    }

    enum CodingKeys: String, CodingKey {
        case threadId = "InstantMessageThreadId"
        case name = "Name"
        case created = "Created"
        case lastMessage = "LastMessage"
        case recentMessages = "Messages"
        case participants = "Participants"
        case sortIndex = "SortIndex"
        case lastReadMessageId = "LastReadInstantMessageId"
    }
}

public struct ThreadList: Decodable, Sendable {
    public var threads: [MessageThread]
    public var hasMore: Bool

    enum CodingKeys: String, CodingKey {
        case threads = "Threads"
        case hasMore = "HasMore"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        threads = try c.decode(Page<MessageThread>.self, forKey: .threads).items
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
    }
}

public struct MessageList: Decodable, Sendable {
    public var messages: [InstantMessage]
    public var hasMore: Bool

    enum CodingKeys: String, CodingKey {
        case messages = "Messages"
        case hasMore = "HasMore"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messages = try c.decode(Page<InstantMessage>.self, forKey: .messages).items
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
    }
}

/// A list of messages inside another response.
public struct MessageBatch: Codable, Sendable, Hashable {
    public var items: [InstantMessage]?

    enum CodingKeys: String, CodingKey {
        case items = "EntityArray"
    }

    public init(items: [InstantMessage]?) {
        self.items = items
    }
}

// MARK: - Notifications

public struct ParityNotification: Codable, Sendable, Hashable, Identifiable {
    public var notificationId: Int
    public var text: String?
    public var published: Date?
    public var publishedBy: ParityPerson?
    public var type: String?
    public var url: String?
    public var contentUrl: String?
    public var isRead: Bool?
    public var isAnonymous: Bool?

    public var id: Int { notificationId }

    enum CodingKeys: String, CodingKey {
        case notificationId = "NotificationId"
        case text = "Text"
        case published = "PublishedDate"
        case publishedBy = "PublishedBy"
        case type = "Type"
        case url = "Url"
        case contentUrl = "ContentUrl"
        case isRead = "IsRead"
        case isAnonymous = "IsAnonymous"
    }
}

// MARK: - Bulletins

public struct Bulletin: Codable, Sendable, Hashable, Identifiable {
    public struct Image: Codable, Sendable, Hashable {
        public var previewFileUrl: String?
        public var originalFileUrl: String?

        enum CodingKeys: String, CodingKey {
            case previewFileUrl = "PreviewFileUrl"
            case originalFileUrl = "OriginalFileUrl"
        }
    }

    public var bulletinId: Int
    public var text: String?
    public var embedUrl: String?
    public var pinned: Bool?
    public var allowComments: Bool?
    public var resourcesCount: Int?
    public var commentsCount: Int?
    public var attachedImages: [Image]?
    public var activeFrom: Date?
    public var activeTo: Date?
    public var published: Date?
    public var publishedBy: ParityPerson?

    public var id: Int { bulletinId }

    enum CodingKeys: String, CodingKey {
        case bulletinId = "LightBulletinId"
        case text = "Text"
        case embedUrl = "EmbedUrl"
        case pinned = "Pinned"
        case allowComments = "AllowComments"
        case resourcesCount = "ResourcesCount"
        case commentsCount = "CommentsCount"
        case attachedImages = "AttachedImages"
        case activeFrom = "ActiveFromDate"
        case activeTo = "ActiveToDate"
        case published = "PublishedDate"
        case publishedBy = "PublishedBy"
    }
}

public struct BulletinComment: Codable, Sendable, Hashable, Identifiable {
    public var commentId: Int
    public var author: ParityPerson?
    public var text: String?
    public var allowEdit: Bool?
    public var allowDelete: Bool?
    public var created: Date?

    public var id: Int { commentId }

    enum CodingKeys: String, CodingKey {
        case commentId = "Id"
        case author = "Author"
        case text = "CommentText"
        case allowEdit = "AllowEditComment"
        case allowDelete = "AllowDeleteComment"
        case created = "CreatedDateTime"
    }
}

/// A material attached to a bulletin.
public struct BulletinElement: Codable, Sendable, Hashable, Identifiable {
    public var elementId: Int
    public var elementType: String
    public var title: String?
    public var url: String?
    public var contentUrl: String?

    public var id: String { "\(elementType)-\(elementId)" }

    enum CodingKeys: String, CodingKey {
        case elementId = "ElementId"
        case elementType = "ElementType"
        case title = "Title"
        case url = "Url"
        case contentUrl = "ContentUrl"
    }
}

// MARK: - Assessment

/// A gradebook column.
public struct GradeItem: Codable, Sendable, Hashable, Identifiable {
    public var gradeBookItemId: Int
    public var title: String?
    public var weight: Double?
    public var isFinal: Bool?
    public var elementType: String?
    public var elementId: Int?
    public var maxScore: Double?
    public var useScore: Bool?
    public var isAssessmentVisible: Bool?
    public var deadline: Date?

    public var id: Int { gradeBookItemId }

    enum CodingKeys: String, CodingKey {
        case gradeBookItemId = "GradeBookItemId"
        case title = "Title"
        case weight = "Weight"
        case isFinal = "IsFinal"
        case elementType = "ElementType"
        case elementId = "ElementId"
        case maxScore = "MaxScore"
        case useScore = "UseScore"
        case isAssessmentVisible = "IsAssessmentVisible"
        case deadline = "Deadline"
    }
}

public struct AssessmentScale: Codable, Sendable, Hashable, Identifiable {
    public struct Value: Codable, Sendable, Hashable {
        public var assessmentItemId: Int
        public var title: String?
        public var orderPosition: Int?

        enum CodingKeys: String, CodingKey {
            case assessmentItemId = "AssessmentItemId"
            case title = "Title"
            case orderPosition = "OrderPosition"
        }
    }

    public var scaleId: Int
    public var title: String?
    public var values: [Value]?

    public var id: Int { scaleId }

    enum CodingKeys: String, CodingKey {
        case scaleId = "AssessmentScaleId"
        case title = "Title"
        case values = "Values"
    }
}

/// What a course grades: its gradebook columns and scales.
public struct AssessmentRecord: Codable, Sendable, Hashable {
    public var items: [GradeItem]?
    public var finalItems: [GradeItem]?
    public var scales: [AssessmentScale]?
    public var isScoreInUse: Bool?

    enum CodingKeys: String, CodingKey {
        case items = "AssessmentRecordItems"
        case finalItems = "FinalAssessmentRecordItems"
        case scales = "AssessmentScales"
        case isScoreInUse = "IsScoreInUse"
    }
}

/// One person's results in a course's gradebook.
public struct PersonAssessments: Codable, Sendable, Hashable, Identifiable {
    public struct Result: Codable, Sendable, Hashable {
        public var gradeBookItemId: Int
        public var isExempt: Bool?
        public var score: Double?
        public var overwrittenAssessmentItemId: Int?
        public var overwrittenScore: Double?
        public var answerSubmitted: Bool?
        public var assessmentVisible: Bool?

        enum CodingKeys: String, CodingKey {
            case gradeBookItemId = "GradeBookItemId"
            case isExempt = "IsExempt"
            case score = "Score"
            case overwrittenAssessmentItemId = "OverwrittenAssessmentItemId"
            case overwrittenScore = "OverwrittenScore"
            case answerSubmitted = "AnswerSubmitted"
            case assessmentVisible = "AssessmentVisible"
        }
    }

    public var personId: Int
    public var results: [Result]?

    public var id: Int { personId }

    enum CodingKeys: String, CodingKey {
        case personId = "PersonId"
        case results = "PersonAssessments"
    }
}

// MARK: - Course cards

/// A course card from the starred or unstarred listing.
public struct CourseCard: Codable, Sendable, Hashable, Identifiable {
    public var courseId: Int
    public var title: String?
    public var isFavourite: Bool?
    public var isCompleted: Bool?

    public var id: Int { courseId }

    enum CodingKeys: String, CodingKey {
        case courseId = "CourseId"
        case title = "Title"
        case isFavourite = "IsFavouriteCourse"
        case isCompleted = "IsCompletedCourse"
    }
}

// MARK: - Message recipients

/// A result from the recipient search. People carry a user name; groups and courses do not.
public struct Recipient: Codable, Sendable, Hashable, Identifiable {
    public var recipientId: Int
    public var label: String?
    public var shortLabel: String?
    public var userName: String?
    public var typeName: String?
    public var organization: String?
    public var role: String?
    public var canReceive: Bool?

    public var id: Int { recipientId }
    public var isPerson: Bool { !(userName ?? "").isEmpty }

    enum CodingKeys: String, CodingKey {
        case recipientId = "Id"
        case label = "Label"
        case shortLabel = "ShortLabel"
        case userName = "UserName"
        case typeName = "TypeName"
        case organization = "Organization"
        case role = "RoleInHierarchyTitle"
        case canReceive = "CanReceive"
    }

    public init(recipientId: Int, label: String?, userName: String? = nil, canReceive: Bool? = true) {
        self.recipientId = recipientId
        self.label = label
        self.userName = userName
        self.canReceive = canReceive
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // The ID may arrive as a number or a numeric string.
        if let number = try? c.decode(Int.self, forKey: .recipientId) {
            recipientId = number
        } else if let text = try? c.decode(String.self, forKey: .recipientId), let number = Int(text) {
            recipientId = number
        } else {
            throw DecodingError.dataCorruptedError(forKey: .recipientId, in: c, debugDescription: "Recipient ID is not numeric")
        }
        label = try c.decodeIfPresent(String.self, forKey: .label)
        shortLabel = try c.decodeIfPresent(String.self, forKey: .shortLabel)
        userName = try c.decodeIfPresent(String.self, forKey: .userName)
        typeName = try c.decodeIfPresent(String.self, forKey: .typeName)
        organization = try c.decodeIfPresent(String.self, forKey: .organization)
        role = try c.decodeIfPresent(String.self, forKey: .role)
        canReceive = try c.decodeIfPresent(Bool.self, forKey: .canReceive)
    }
}
