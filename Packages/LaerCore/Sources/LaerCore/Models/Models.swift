import Foundation

/// An itslearning institution, resolved at runtime through the public site lookup.
public struct Site: Codable, Sendable, Hashable {
    public var shortName: String
    public var title: String
    public var baseURL: URL
    public var customerId: Int
    public var isPersonalRestApiEnabled: Bool?

    enum CodingKeys: String, CodingKey {
        case shortName = "ShortName"
        case title = "Title"
        case baseURL = "BaseUrl"
        case customerId = "CustomerId"
        case isPersonalRestApiEnabled = "IsPersonalRestApiEnabled"
    }

    public init(shortName: String, title: String, baseURL: URL, customerId: Int, isPersonalRestApiEnabled: Bool? = nil) {
        self.shortName = shortName
        self.title = title
        self.baseURL = baseURL
        self.customerId = customerId
        self.isPersonalRestApiEnabled = isPersonalRestApiEnabled
    }
}

public struct Person: Codable, Sendable, Hashable {
    public var personId: Int
    public var fullName: String?
    public var timeZoneId: String?
    /// The person's picture, absolute or relative to the site. Absent when they have none.
    public var profileImageUrl: String?

    enum CodingKeys: String, CodingKey {
        case personId = "PersonId"
        case fullName = "FullName"
        case timeZoneId = "TimeZoneId"
        case profileImageUrl = "ProfileImageUrl"
    }

    public init(personId: Int, fullName: String? = nil, timeZoneId: String? = nil, profileImageUrl: String? = nil) {
        self.personId = personId
        self.fullName = fullName
        self.timeZoneId = timeZoneId
        self.profileImageUrl = profileImageUrl
    }
}

public struct Course: Codable, Sendable, Hashable, Identifiable {
    public var courseId: Int
    public var title: String
    public var friendlyName: String?
    public var courseCode: String?
    public var url: String?
    public var lastUpdated: Date?
    public var newNotificationsCount: Int?
    public var newBulletinsCount: Int?

    public var id: Int { courseId }
    public var displayTitle: String {
        if let friendlyName, !friendlyName.isEmpty { return friendlyName }
        return title
    }

    enum CodingKeys: String, CodingKey {
        case courseId = "CourseId"
        case title = "Title"
        case friendlyName = "FriendlyName"
        case courseCode = "CourseCode"
        case url = "Url"
        case lastUpdated = "LastUpdatedUtc"
        case newNotificationsCount = "NewNotificationsCount"
        case newBulletinsCount = "NewBulletinsCount"
    }

    public init(courseId: Int, title: String, friendlyName: String? = nil, courseCode: String? = nil, url: String? = nil, lastUpdated: Date? = nil) {
        self.courseId = courseId
        self.title = title
        self.friendlyName = friendlyName
        self.courseCode = courseCode
        self.url = url
        self.lastUpdated = lastUpdated
    }
}

public struct CourseUpdate: Codable, Sendable, Hashable, Identifiable {
    public struct Author: Codable, Sendable, Hashable {
        public var fullName: String?
        public var profileImageUrl: String?
        public var profileImageUrlSmall: String?
        enum CodingKeys: String, CodingKey {
            case fullName = "FullName"
            case profileImageUrl = "ProfileImageUrl"
            case profileImageUrlSmall = "ProfileImageUrlSmall"
        }

        /// The full-size picture when the site gives one, else the small one.
        public var imageURLString: String? { ProfileImage.firstUsable(profileImageUrl, profileImageUrlSmall) }
    }

    public struct Bulletin: Codable, Sendable, Hashable {
        public var text: String?
        enum CodingKeys: String, CodingKey { case text = "Text" }
    }

    public var notificationId: Int
    public var text: String?
    public var locationTitle: String?
    public var published: Date?
    public var publishedBy: Author?
    public var url: String?
    public var contentUrl: String?
    public var elementId: Int?
    public var elementType: String?
    public var lightBulletin: Bulletin?

    public var id: Int { notificationId }

    /// Native text only. Rich content stays on the website.
    public var displayText: String {
        if let body = lightBulletin?.text, !body.isEmpty { return PlainText.from(body) }
        return PlainText.from(text ?? "")
    }

    enum CodingKeys: String, CodingKey {
        case notificationId = "NotificationId"
        case text = "Text"
        case locationTitle = "LocationTitle"
        case published = "PublishedDate"
        case publishedBy = "PublishedBy"
        case url = "Url"
        case contentUrl = "ContentUrl"
        case elementId = "ElementId"
        case elementType = "ElementType"
        case lightBulletin = "LightBulletin"
    }
}

public struct Resource: Codable, Sendable, Hashable, Identifiable {
    public var elementId: Int
    public var elementType: String
    public var title: String
    public var courseId: Int?
    public var url: String?
    public var contentUrl: String?
    public var path: String?
    public var learningToolId: Int?
    public var learningObjectId: Int?
    public var learningObjectInstanceId: Int?
    public var active: Bool?
    public var isTopicOrPlanFolder: Bool?

    /// An element ID is unique only together with its type.
    public var id: String { "\(elementType)-\(elementId)" }

    public var isFolder: Bool {
        elementType.caseInsensitiveCompare("Folder") == .orderedSame
    }

    enum CodingKeys: String, CodingKey {
        case elementId = "ElementId"
        case elementType = "ElementType"
        case title = "Title"
        case courseId = "CourseId"
        case url = "Url"
        case contentUrl = "ContentUrl"
        case path = "Path"
        case learningToolId = "LearningToolId"
        case learningObjectId = "LearningObjectId"
        case learningObjectInstanceId = "LearningObjectInstanceId"
        case active = "Active"
        case isTopicOrPlanFolder = "IsTopicOrPlanFolder"
    }

    public init(elementId: Int, elementType: String, title: String, courseId: Int? = nil, url: String? = nil, contentUrl: String? = nil, learningObjectId: Int? = nil, learningObjectInstanceId: Int? = nil) {
        self.elementId = elementId
        self.elementType = elementType
        self.title = title
        self.courseId = courseId
        self.url = url
        self.contentUrl = contentUrl
        self.learningObjectId = learningObjectId
        self.learningObjectInstanceId = learningObjectInstanceId
    }
}

public struct StudyTask: Codable, Sendable, Hashable, Identifiable {
    public var taskId: Int
    public var title: String
    public var url: String?
    public var contentUrl: String?
    public var elementId: Int?
    public var elementType: String?
    public var courseId: Int?
    public var courseTitle: String?
    public var status: String?
    public var deadline: Date?
    public var isHomework: Bool?

    public var id: Int { taskId }

    enum CodingKeys: String, CodingKey {
        case taskId = "TaskId"
        case title = "Title"
        case url = "Url"
        case contentUrl = "ContentUrl"
        case elementId = "ElementId"
        case elementType = "ElementType"
        case courseId = "LocationId"
        case courseTitle = "LocationTitle"
        case status = "Status"
        case deadline = "Deadline"
        case isHomework = "Homework"
    }
}

/// A teaching plan from the full plan route. Its fields are camel case, unlike most routes.
public struct PlanPreview: Codable, Sendable, Hashable, Identifiable {
    public struct Topic: Codable, Sendable, Hashable {
        public var id: Int?
        public var name: String?
    }

    public struct Element: Codable, Sendable, Hashable, Identifiable {
        public var id: Int
        public var title: String?
        public var type: String?
        public var typeName: String?
        public var url: String?
        public var isFolder: Bool?
        public var isResource: Bool?
        public var isHomework: Bool?

        /// A course file shown the way a plan's own files are.
        public init(file: Resource) {
            id = file.elementId
            title = file.title
            type = file.elementType
            url = file.url
            isResource = true
        }
    }

    /// One of the plan's own text columns, such as a reading list a teacher keeps in a column named
    /// "Læringselementer". The plans list leaves these out; the plan's own route has them.
    public struct Column: Codable, Sendable, Hashable {
        /// The column's heading as the course names it.
        public var heading: String?
        /// The text as sent: plain text, or HTML when `isPlainText` is false.
        public var text: String?
        public var isPlainText: Bool?
        /// The column kind. 0 is a teacher's text column; the plan's built-in columns have other kinds.
        public var type: Int?

        enum CodingKeys: String, CodingKey {
            case heading = "headingText"
            case text
            case isPlainText
            case type
        }

        public init(heading: String?, text: String?, isPlainText: Bool? = true, type: Int? = 0) {
            self.heading = heading
            self.text = text
            self.isPlainText = isPlainText
            self.type = type
        }

        /// The text as plain lines, tidied for reading.
        public var plainText: String {
            guard let text else { return "" }
            return isPlainText == true ? PlainText.tidiedLines(text) : PlainText.tidied(text)
        }

        /// Columns the plan already shows in its own way: thumbnail, title, description, date, materials.
        static let builtInTypes: Set<Int> = [3, 4, 5, 8, 9, 12, 13]

        /// A column worth showing: a text column, not a built-in one, with words in it.
        var isShown: Bool { !Self.builtInTypes.contains(type ?? 0) && !plainText.isEmpty }
    }

    public var planId: Int
    public var name: String?
    public var planDescription: String?
    public var start: Date?
    public var stop: Date?
    public var courseId: Int?
    public var order: Int?
    public var url: String?
    public var isCurrentPlan: Bool?
    public var topic: Topic?
    public var elements: [Element]?
    /// The plan's own text columns with something in them, in the course's column order. Nil until they are read:
    /// a plan known only from the course's list cannot be called empty.
    public var columns: [Column]?

    public var id: Int { planId }

    /// The description and the plan's text columns as plain text, each column under its heading:
    /// what the plan says to read or do, as one note.
    public var notePlainText: String {
        let description = planDescription.map(PlainText.tidied) ?? ""
        return [description, columnsPlainText].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The teacher's additional fields stay readable even when the description is collapsed.
    public var columnsPlainText: String {
        (columns ?? []).filter(\.isShown).map { column in
            [column.heading.map(PlainText.tidiedLines), column.plainText]
                .compactMap { $0?.isEmpty == false ? $0 : nil }
                .joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        planId = try values.decode(Int.self, forKey: .planId)
        name = try values.decodeIfPresent(String.self, forKey: .name).flatMap(Self.displayTitle)
        planDescription = try values.decodeIfPresent(String.self, forKey: .planDescription)
        start = try values.decodeIfPresent(Date.self, forKey: .start)
        stop = try values.decodeIfPresent(Date.self, forKey: .stop)
        courseId = try values.decodeIfPresent(Int.self, forKey: .courseId)
        order = try values.decodeIfPresent(Int.self, forKey: .order)
        url = try values.decodeIfPresent(String.self, forKey: .url)
        isCurrentPlan = try values.decodeIfPresent(Bool.self, forKey: .isCurrentPlan)
        topic = try values.decodeIfPresent(Topic.self, forKey: .topic)
        elements = try values.decodeIfPresent([Element].self, forKey: .elements)
        columns = try values.decodeIfPresent([Column].self, forKey: .columns)?.filter(\.isShown)
    }

    /// A plan title as it is shown: the words as written, with any intended line break kept as one.
    /// itslearning sends titles with a trailing newline or blank lines, which draw as an empty line.
    static func displayTitle(_ title: String) -> String? {
        let lines = PlainText.trimmedLines(in: title).filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    enum CodingKeys: String, CodingKey {
        case planId = "id"
        case name = "title"
        case planDescription = "displayDescription"
        case start
        case stop
        case courseId
        case order = "orderNumber"
        case url
        case isCurrentPlan
        case topic
        case elements
        case columns = "fields"
    }
}

extension Resource {
    /// A plan's element in the shape the material routes expect.
    public init(planElement element: PlanPreview.Element, courseId: Int?) {
        let types = ["LearningToolElement", "CustomActivity", "Discussion", "LearningPath", "Note", "WebLink"]
        let type = [element.type, element.typeName].compactMap { $0 }.compactMap { name in
            types.first { $0.caseInsensitiveCompare(name) == .orderedSame }
        }.first
        self.init(
            elementId: element.id,
            elementType: element.isFolder == true ? "Folder" : (type ?? "LearningToolElement"),
            title: element.title ?? "Material",
            courseId: courseId,
            url: element.url
        )
    }
}

/// Course text as plain lines, for search, stored text and previews. Reads HTML with the same
/// parser the app draws from, so both agree on what the text says.
public enum PlainText {
    public static func from(_ source: String) -> String {
        guard source.contains("<") || source.contains("&") else {
            return source.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let known = parsed.object(forKey: source as NSString) { return known as String }
        let text = RichText.lines(RichText.blocks(fromHTML: source))
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        parsed.setObject(text as NSString, forKey: source as NSString, cost: source.utf16.count + text.utf16.count)
        return text
    }

    /// Lists of posts ask for the same texts at every redraw. The system empties it when memory is short. `NSCache` is
    /// safe to use from any thread.
    nonisolated(unsafe) private static let parsed: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.totalCostLimit = 4 << 20
        return cache
    }()

    /// Text for reading: edge spaces and breaks trimmed, and any run of blank lines kept as one blank
    /// line, so stray `<br><br><br>` or empty paragraphs from itslearning leave no gaps. One line break stays.
    public static func tidied(_ source: String) -> String {
        tidiedLines(from(source))
    }

    /// Plain text tidied like `tidied(_:)`, without reading it as HTML: an ampersand stays an ampersand.
    public static func tidiedLines(_ text: String) -> String {
        var lines: [String] = []
        for line in trimmedLines(in: text) {
            if line.isEmpty, lines.last?.isEmpty != false { continue }
            lines.append(line)
        }
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    fileprivate static func trimmedLines(in text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}
