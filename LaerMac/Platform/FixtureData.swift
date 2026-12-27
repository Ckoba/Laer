#if DEBUG
import AppKit
import Foundation
import LaerCore
import LaerFixtures
import os
import UniformTypeIdentifiers

@MainActor
enum FixtureSession {
    static func launchIfRequested() -> AppModel? {
        let defaults = UserDefaults.standard
        guard isRequested(in: defaults) else { return nil }
        SemesterCopy.beginIfNew()
        if SemesterCopy.semester != nil { WebsiteDown.begin(host: FixtureTransport.site.baseURL.host()) }
        Perf.begin()
        let model = makeModel(signedOut: defaults.bool(forKey: "LaerFixtureSignedOut"))
        Task {
            // `-LaerFixtureSignIn YES` opens at sign-in; Sign in then plays the browser hand-back.
            if defaults.bool(forKey: "LaerFixtureSignIn") {
                await model.startIsolatedSession(person: nil)
                return
            }
            await start(model)
            // The files read last are kept in settings, which a fixture account skips; a filled copy brings them back.
            if SemesterCopy.semester != nil { model.loadRecentFiles(personId: SemesterFolder.me) }
            await model.refreshAll()
            if defaults.bool(forKey: "LaerFixtureOpenReader") { await openReader(in: model) }
        }
        return model
    }

    /// A live copy is always a fixture copy: opened from the Dock or Finder without its launch arguments, or with
    /// fixture mode switched off by an argument or a stored setting.
    static func isRequested(in defaults: UserDefaults) -> Bool {
        LiveCopy.isOn || defaults.bool(forKey: "LaerFixtureMode")
    }

    /// `-LaerFixtureOpenReader YES` opens the fixture syllabus (or the `-LaerFixturePDF` file) in the
    /// reader once the fixture account has loaded, so a live check of the reader starts there.
    static func openReader(in model: AppModel) async {
        let courseId = model.courses.first?.courseId
        if let courseId { model.navigation.show(.course(courseId), tab: .materials) }
        await model.open(Resource(elementId: 702, elementType: "LearningToolElement", title: "Syllabus.pdf", courseId: courseId))
    }

    fileprivate static func makeModel(
        signedOut: Bool, transport: (any ReadTransport)? = nil, fileFetcher: FileOpen.Fetch? = nil,
        quick: Bool = false
    ) -> AppModel {
        let sessionExpired = OSAllocatedUnfairLock(initialState: signedOut)
        let root = quick ? FixtureStorage.newRoot() : SemesterCopy.accountRoot ?? FixtureStorage.newRoot()
        return AppModel(
            site: FixtureTransport.site,
            transport: transport ?? FixtureTransport(
                isSignedOut: { sessionExpired.withLock { $0 } }, searchDelay: quick ? .milliseconds(1) : .milliseconds(900)),
            storageRoot: root, hostedNetwork: FixtureNetwork.session,
            courseFileFetch: fileFetcher ?? FixtureFiles.fetch,
            restoreInjectedSession: { sessionExpired.withLock { $0 = false } },
            retryDelay: quick ? .milliseconds(1) : nil
        )
    }

    fileprivate static func start(_ model: AppModel) async {
        // The cached profile is available even when subsequent fixture reads simulate an expired session.
        let client = ItslearningClient(transport: FixtureWorld())
        var person = try? await client.person()
        if let student = SemesterCopy.student { person?.fullName = student.name }
        await model.startIsolatedSession(person: person)
    }
}

/// A live-check copy filled from a folder on this Mac (`SemesterFolder`). `just qa` puts the folder in this copy's own
/// container, and its presence there is the switch: the copy opens on it with or without launch arguments, and keeps
/// what the person did beside it, so quitting and reopening goes on where they stopped.
enum SemesterCopy {
    private static let root = URL.applicationSupportDirectory.appending(path: "SemesterCopy", directoryHint: .isDirectory)
    private static let state = root.appending(path: "state", directoryHint: .isDirectory)

    static let semester: SemesterFixtures? = {
        let data = root.appending(path: "data", directoryHint: .isDirectory)
        guard LiveCopy.isBuild, FileManager.default.fileExists(atPath: data.path) else { return nil }
        // Unreadable data stops the copy: opening it on something else would pass for the folder's courses.
        do { return try SemesterFixtures(folder: data, writes: SemesterWrites(folder: state)) }
        catch { fatalError("The folder's \(SemesterFolder.fileName) cannot be read: \(error)") }
    }()

    /// Whose Laer this copy passes for (`just qa <folder> student`), so a tester who believes it is a student meets
    /// nothing that says test build. Nil for every other copy.
    static let student: Student? = {
        guard semester != nil, let data = try? Data(contentsOf: root.appending(path: "student.json")) else { return nil }
        return try? JSONDecoder().decode(Student.self, from: data)
    }()

    struct Student: Decodable, Sendable {
        var name: String
        var institution: String
        var host: String

        var site: Site? {
            URL(string: "https://\(host)").map { Site(shortName: "campus", title: institution, baseURL: $0, customerId: 1) }
        }

        /// The invented account's name and addresses, in any answer a fixture gives.
        func dress(_ response: ReadResponse) -> ReadResponse {
            let text = String(decoding: response.body, as: UTF8.self)
                .replacingOccurrences(of: "Alex Example", with: name)
                .replacingOccurrences(of: "example.itslearning.com", with: host)
                .replacingOccurrences(of: "@example.com", with: "@" + host)
            return ReadResponse(status: response.status, contentType: response.contentType, body: Data(text.utf8))
        }
    }

    static var accountRoot: URL? { semester == nil ? nil : state.appending(path: "account", directoryHint: .isDirectory) }

    /// New data starts as a first run: settings an earlier copy left under this bundle ID go.
    static func beginIfNew() {
        guard semester != nil, let id = Bundle.main.bundleIdentifier, !FileManager.default.fileExists(atPath: state.path) else { return }
        UserDefaults.standard.removePersistentDomain(forName: id)
        try? FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    }
}

/// In a copy filled from a folder the website is down. Its own host is made up, and the real courses' files and posts
/// link to the real itslearning, where the browser may be signed in to a real account: such a link says the site is
/// down instead of opening. Other links open as always.
@MainActor
enum WebsiteDown {
    nonisolated(unsafe) private static var host: String?
    nonisolated(unsafe) private static var isOn = false
    static var tell: () -> Void = {
        let alert = NSAlert()
        alert.messageText = "itslearning is not available"
        alert.informativeText = "The website is down for maintenance. Try again later."
        alert.runModal()
    }

    static func begin(host: String?) {
        self.host = host?.lowercased()
        if !isOn { exchange() }
        isOn = true
    }

    /// Gives macOS its own methods back.
    static func end() {
        if isOn { exchange() }
        isOn = false
        host = nil
    }

    private static func exchange() {
        for (original, replacement) in [
            (#selector(NSWorkspace.open(_:) as (NSWorkspace) -> (URL) -> Bool), #selector(NSWorkspace.laerOpen(_:))),
            (#selector(NSWorkspace.open(_:configuration:completionHandler:)), #selector(NSWorkspace.laerOpen(_:configuration:completionHandler:))),
        ] {
            guard let a = class_getInstanceMethod(NSWorkspace.self, original),
                  let b = class_getInstanceMethod(NSWorkspace.self, replacement) else { continue }
            method_exchangeImplementations(a, b)
        }
    }

    nonisolated static func covers(_ url: URL) -> Bool {
        guard let address = url.host()?.lowercased().trimmingCharacters(in: ["."]) else { return false }
        return address == host || address == "itslearning.com" || address.hasSuffix(".itslearning.com")
    }

    nonisolated fileprivate static func stops(_ url: URL) -> Bool {
        guard isOn, covers(url) else { return false }
        Task { @MainActor in tell() }
        return true
    }
}

private extension NSWorkspace {
    // After the exchange, each calls the system's own method under its own name.
    @objc func laerOpen(_ url: URL) -> Bool { WebsiteDown.stops(url) || laerOpen(url) }

    @objc func laerOpen(_ url: URL, configuration: NSWorkspace.OpenConfiguration,
                        completionHandler: (@Sendable (NSRunningApplication?, (any Error)?) -> Void)?) {
        if WebsiteDown.stops(url) { completionHandler?(nil, nil) } else {
            laerOpen(url, configuration: configuration, completionHandler: completionHandler)
        }
    }
}

/// Every fixture model keeps its saved data in a folder of its own. They all sit under one folder per process,
/// which is deleted when the process exits, so tests and live checks leave nothing behind. A hosted test run is
/// ended without running exit handlers, so the test target also calls `removeAll()` when the run finishes
/// (`just clean-caches` sweeps the folder of a process that was killed).
enum FixtureStorage {
    nonisolated(unsafe) private static var folderToRemove: URL?
    private static let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appending(path: "LaerFixture-\(UUID().uuidString)", directoryHint: .isDirectory)
        folderToRemove = url
        atexit { FixtureStorage.removeAll() }
        return url
    }()

    fileprivate static func newRoot() -> URL {
        folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    static func removeAll() {
        if let url = folderToRemove { try? FileManager.default.removeItem(at: url) }
    }
}

extension AppModel {
    static func forTesting(
        signedOut: Bool = false, transport: (any ReadTransport)? = nil, fileFetcher: FileOpen.Fetch? = nil
    ) async -> AppModel {
        // Only waits shrink: failed reads retry as often and online search still takes a moment, but 1 ms.
        let model = FixtureSession.makeModel(
            signedOut: signedOut, transport: transport, fileFetcher: fileFetcher, quick: true)
        await FixtureSession.start(model)
        // A spec's shortcut changes never reach the test host's real preferences.
        model.shortcuts = ShortcutStore(defaults: nil)
        // Nor does this Mac's keyboard decide which keys they show.
        MenuKeys.shared.read = { $0 }
        // Specs and snapshots draw the standard look whatever this Mac's display settings are.
        NewUIAccessibility.shared.increaseContrast = false
        NewUIAccessibility.shared.reduceTransparency = false
        return model
    }
}

/// Synthetic data for UI tests and screenshots, switched on with `-LaerFixtureMode YES`.
/// Every value is invented. The host is example.itslearning.com.
struct FixtureTransport: ReadTransport {
    static let site = SemesterCopy.student?.site ?? FixtureResponses.site
    let writes = FixtureWrites()
    private let pageReads = OSAllocatedUnfairLock(initialState: 0)

    /// Makes account reads answer as a lost session, for the signed-out recovery test.
    let isSignedOut: @Sendable () -> Bool
    /// How long the online course search takes to answer, so the interface can show it searching.
    let searchDelay: Duration

    init(isSignedOut: @escaping @Sendable () -> Bool = { false }, searchDelay: Duration = .milliseconds(900)) {
        self.isSignedOut = isSignedOut
        self.searchDelay = searchDelay
    }

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        let response = try await answer(request)
        return SemesterCopy.student?.dress(response) ?? response
    }

    private func answer(_ request: ReadRequest) async throws -> ReadResponse {
        if request.routeTemplate == "sso/url/v1" {
            // A missing hosted file stays missing when the downloader tries a signed link.
            let unavailable = Self.site.baseURL.appending(path: "file/unavailable")
            return .json(#"{"Url":"\#(unavailable.absoluteString)"}"#)
        }
        if isSignedOut() {
            return ReadResponse(status: 200, contentType: "text/html", body: Data("<html><form></form></html>".utf8))
        }
        if UserDefaults.standard.bool(forKey: "LaerFixtureAssignmentDrafts") {
            switch request.routeTemplate {
            case "tasks/v1":
                return .json(FixtureResponses.page("""
                    {"TaskId":801,"Title":"First assignment","ElementId":70,"ElementType":"LearningToolElement","LocationId":12},
                    {"TaskId":802,"Title":"Second assignment","ElementId":71,"ElementType":"LearningToolElement","LocationId":12}
                    """, count: 2))
            case "notifications/v2":
                return .json(FixtureResponses.page("""
                    {"NotificationId":1,"Text":"First assignment","ContentUrl":"/main.aspx?CourseID=12&ElementID=70&ElementType=131072"},
                    {"NotificationId":2,"Text":"Second assignment","ContentUrl":"/main.aspx?CourseID=12&ElementID=71&ElementType=131072"}
                    """, count: 2))
            case "assignments/{id}/v1":
                let first = request.path.contains("/70/")
                return .json("""
                    {"ElementId":\(first ? 70 : 71),"Title":"\(first ? "First" : "Second") assignment"}
                    """)
            default:
                break
            }
        }
        if request.routeTemplate == "pages/{id}/v1", UserDefaults.standard.bool(forKey: "LaerFixturePageMediaRefresh") {
            let first = pageReads.withLock { count in
                count += 1
                return count == 1
            }
            let revision = first ? "First" : "Second"
            return .json("""
                {"elementId":703,"title":"\(revision) page","contentBlocks":[
                  {"contentBlockId":1,"type":"Text","files":[
                    {"fileId":1,"name":"\(revision) clip.mp4","mimeType":"video/mp4","url":"/file/clip?revision=\(revision)"}
                  ]}
                ]}
                """)
        }
        if request.routeTemplate == "courses/{id}/resources/search/v1" {
            try await Task.sleep(for: searchDelay)
        }
        let world = FixtureWorld(
            responses, sentMessages: { writes.sentMessages },
            isStarred: { writes.isStarred(courseId: $0, initially: $1) })
        return try await world.send(request)
    }

    private var responses: FixtureResponses {
        let defaults = UserDefaults.standard
        return FixtureResponses(
            scheduledLectures: ScheduledLectureFixtures.isOn,
            showcase: defaults.bool(forKey: "LaerFixtureShowcase"),
            stress: defaults.bool(forKey: "LaerFixtureStress"),
            paginatedMessages: defaults.bool(forKey: "LaerFixturePaginatedMessages"),
            manyTopics: defaults.bool(forKey: "LaerFixtureManyTopics"),
            semester: SemesterFixtures.requested
        )
    }
}

extension SemesterFixtures {
    /// The folder this copy was filled from, or the semester chosen with `-LaerFixtureSemester teaching` or `exams`.
    static var requested: SemesterFixtures? {
        SemesterCopy.semester
            ?? UserDefaults.standard.string(forKey: "LaerFixtureSemester").flatMap(Phase.init(rawValue:)).map { SemesterFixtures(phase: $0) }
    }
}

enum ScheduledLectureFixtures {
    static var isOn: Bool {
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: "LaerFixtureMode") && defaults.bool(forKey: "LaerFixtureScheduledLectures")
    }

    static let homeLayout = HomeLayout(items: [
        .init(block: .schedule, size: .s4x2),
        .init(block: .plans),
    ])
}

extension FixtureTransport: WriteTransport {
    /// Answers writes from canned bodies and records them, so UI tests can check what was sent.
    func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
        let response = try await answer(request)
        return SemesterCopy.student?.dress(response) ?? response
    }

    private func answer(_ request: WriteRequest) async throws -> ReadResponse {
        if isSignedOut() {
            return ReadResponse(status: 401, contentType: "text/html", body: Data())
        }
        writes.record(request)
        if let body = SemesterFixtures.requested?.answer(request) {
            return ReadResponse(status: 200, contentType: "application/json", body: Data(body.utf8))
        }
        let body = FixtureResponses.writeBody(for: request)
        return ReadResponse(status: 200, contentType: "application/json", body: Data(body.utf8))
    }
}

/// Writes made through one fixture transport, oldest first. Memory only.
final class FixtureWrites: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [WriteRequest] = []

    func record(_ request: WriteRequest) {
        lock.withLock { requests.append(request) }
    }

    var all: [WriteRequest] { lock.withLock { requests } }

    /// Starred state after the favourite toggles made in this run.
    func isStarred(courseId: Int, initially: Bool) -> Bool {
        let toggles = all.filter { $0.routeTemplate == "courses/{id}/toggleFavorite/v1" && $0.path.contains("/courses/\(courseId)/") }.count
        return toggles % 2 == 0 ? initially : !initially
    }

    var sentMessages: [String] {
        all.filter { $0.routeTemplate == "instantmessages/v2" }.compactMap { request in
            guard case .json(let data) = request.body,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return object["Text"] as? String
        }
    }
}

/// Saved-file bytes for fixture mode, so "open saved material" works without the network.
enum FixtureFiles {
    @MainActor
    static func fetch(_ resource: Resource, _: FileAcquirer.PDFPageReady?) async throws -> FileAcquirer.Staged {
        // `-LaerFixturePDF <name>` serves that file from the app's temporary folder instead, for live
        // checks of the reader on long or unusual documents. `tools/live launch --pdf` copies it there.
        let chosen = UserDefaults.standard.string(forKey: "LaerFixturePDF")
        return try stage(resource, chosenPDF: chosen.map { FileManager.default.temporaryDirectory.appending(path: $0) })
    }

    @MainActor
    static func stage(_ resource: Resource, chosenPDF: URL?) throws -> FileAcquirer.Staged {
        if let file = SemesterFixtures.requested?.files[resource.elementId] {
            return try stage(file)
        }
        guard [702, 704].contains(resource.elementId), SemesterCopy.semester == nil else { throw FileAcquirerError.websiteOnly }
        let staged = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        if let chosenPDF {
            try FileManager.default.copyItem(at: chosenPDF, to: staged)
            return .init(file: staged, suggestedName: "\(resource.title).pdf", contentType: "application/pdf")
        }
        let scannedPage = UserDefaults.standard.bool(forKey: "LaerFixtureScannedPDF") ? 2 : nil
        try pdf(title: resource.title, scannedPage: scannedPage).write(to: staged, options: .atomic)
        return .init(file: staged, suggestedName: "\(resource.title).pdf", contentType: "application/pdf")
    }

    /// The real file of a semester read from a folder, or a drawn one. Pages and files the folder lacks open on the website.
    static func stage(_ file: SemesterFixtures.File) throws -> FileAcquirer.Staged {
        let staged = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        guard let url = file.url else {
            guard file.name.lowercased().hasSuffix(".pdf") else { throw FileAcquirerError.websiteOnly }
            try SemesterFiles.pdf(file).write(to: staged, options: .atomic)
            return .init(file: staged, suggestedName: file.name, contentType: "application/pdf")
        }
        try FileManager.default.copyItem(at: url, to: staged)
        let ext = url.pathExtension
        let name = file.name.lowercased().hasSuffix(".\(ext.lowercased())") ? file.name : "\(file.name).\(ext)"
        return .init(file: staged, suggestedName: name, contentType: UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream")
    }

    /// A made-up reading about a fictional place, one entry per page. Not real course material.
    static let reading = [
        """
        Shared water in the Varden valley. This chapter asks why the farmers of the fictional Varden valley kept a common irrigation system working for three centuries while neighbouring valleys did not. The author argues that durable commons depend less on altruism than on rules that members can monitor cheaply.

        The valley's canal was owned by no single household. Each spring the canal council assigned turns, called water slots, in proportion to land farmed. A slot gave a household the right to open its gate for a fixed number of hours. Because every gate was visible from the main path, anyone walking past could see who was taking water out of turn. The author calls this low-cost monitoring and treats it as the first condition of a stable commons.

        The second condition is graduated sanctions. A first offence brought a small fine paid in labour on the canal. Repeated offences brought larger fines and, in rare cases, the loss of a slot for a season. The chapter stresses that most penalties were mild: the aim was to signal that rules were watched, not to ruin the offender.
        """,
        """
        The third condition is local rule-making. Rules in Varden were changed at an annual meeting where every slot holder could speak. When a drought shortened the season, the meeting cut every slot by the same share rather than letting upstream households take what they could. The author contrasts this with the neighbouring Hollin valley, where a distant landlord set the rules and farmers had no say. In Hollin, people took water at night, monitoring broke down, and the canal silted up within two generations.

        The chapter then turns to conflict resolution. Disputes in Varden went first to two elected canal wardens and only then to the full council. Cheap and fast settlement kept small quarrels from turning into feuds. The author links this to trust: when people expect a fair hearing, they are more willing to follow rules they did not choose.

        Finally the author considers outside pressure. When a regional authority tried to replace the council with a salaried water office, payments rose and monitoring fell, because farmers no longer saw the rules as their own. The council was restored after a decade.
        """,
        """
        In the conclusion the author draws three lessons. First, a commons survives when the people who use it can see, cheaply and often, whether others follow the rules. Second, sanctions should start small and grow with repetition, so that one mistake does not break cooperation. Third, the people bound by the rules must be able to change them; rules imposed from outside invite quiet evasion.

        The author warns against reading Varden as proof that small communities always manage commons well. Varden had stable membership, clear boundaries and a resource that was easy to measure in hours of flow. Where any of these is missing, the same institutions may fail. The chapter ends by asking whether the design principles carry over to resources that are hard to observe, such as groundwater or fish stocks, and suggests that new monitoring technology may matter more than new rules.

        Key terms used in the chapter: common-pool resource, water slot, low-cost monitoring, graduated sanctions, collective-choice arrangements, nested enterprises.
        """,
    ]

    /// A real three-page PDF, so the viewer's pages and thumbnails have something to show.
    static func pdf(title: String, scannedPage: Int? = nil) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        for page in 1...3 {
            context.beginPDFPage(nil)
            if page == scannedPage, let image = scan(size: box.size) {
                context.draw(image, in: box)
                context.endPDFPage()
                continue
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            let text = NSAttributedString(string: "\(title), page \(page)", attributes: [.font: NSFont.systemFont(ofSize: 24)])
            text.draw(at: CGPoint(x: 72, y: 700))
            // Invented reading text, so on-device briefs have something to read in fixture mode.
            let body = NSAttributedString(string: reading[page - 1], attributes: [.font: NSFont.systemFont(ofSize: 10)])
            body.draw(in: CGRect(x: 72, y: 72, width: 468, height: 610))
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private static func scan(size: CGSize) -> CGImage? {
        guard let bitmap = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        bitmap.scaleBy(x: 2, y: 2)
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(origin: .zero, size: size))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        NSAttributedString(string: "Summer field observations", attributes: [
            .font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black,
        ]).draw(at: CGPoint(x: 70, y: size.height - 180))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.makeImage()
    }
}

/// Answers the fixture app's hosted requests without reaching the network.
final class FixtureNetwork: URLProtocol, @unchecked Sendable {
    static let session = HostedNetwork(protocolClasses: [FixtureNetwork.self])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        var data: Data?
        var headers: [String: String] = [:]
        if ItslearningHosts.sameOrigin(url, FixtureTransport.site.baseURL) {
            switch url.path {
            case "/file/11":
                data = FixtureFiles.pdf(title: "Outline")
                headers = ["Content-Type": "application/pdf", "Content-Disposition": "attachment; filename=outline.pdf"]
            case "/file/archive":
                data = Data("PK\u{3}\u{4}synthetic".utf8)
                headers = ["Content-Type": "application/zip", "Content-Disposition": "attachment; filename=archive.zip"]
            case "/file/clip":
                let revision = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "revision" })?.value
                if let clip = revision.flatMap({ Self.clips[$0] }) {
                    data = Data(base64Encoded: clip, options: .ignoreUnknownCharacters)
                    headers = ["Content-Type": "video/mp4"]
                }
            case "/fixture-course-image.png":
                data = Data(base64Encoded: Self.courseImage)
                headers = ["Content-Type": "image/png"]
            case "/fixture-avatars/sam.png", "/fixture-avatars/kim.png":
                data = Self.avatar(for: url)
                headers = ["Content-Type": "image/png"]
            default:
                if let sent = SemesterFixtures.requested?.writes?.attachment(at: url.path) {
                    data = sent.data
                    let type = UTType(filenameExtension: (sent.name as NSString).pathExtension)?.preferredMIMEType
                    headers = ["Content-Type": type ?? "application/octet-stream",
                               "Content-Disposition": "attachment; filename*=UTF-8''\(sent.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "file")"]
                }
            }
        }
        headers["Content-Length"] = String(data?.count ?? 0)
        guard let response = HTTPURLResponse(
            url: url, statusCode: data == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let data { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    // Silent 16×16 H.264 clips, generated from solid colours at 2 fps.
    // Different durations let the smoke test read which clip AVKit actually loaded.
    private static let clips = [
        "First": """
        AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAANgbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAB9AAAQAA
        AQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
        AAAAAgAAAot0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAB9AAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAA
        AAAAAAABAAAAAAAAAAAAAAAAAABAAAAAABAAAAAQAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAAfQAABAAAABAAAAAAID
        bWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAABAAAAAgABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRl
        b0hhbmRsZXIAAAABrm1pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAA
        AQAAAW5zdGJsAAAAvnN0c2QAAAAAAAAAAQAAAK5hdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAABAAEABIAAAASAAAAAAA
        AAABFExhdmM2My4xLjEwMSBsaWJ4MjY0AAAAAAAAAAAAAAAAGP//AAAANGF2Y0MBZAAK/+EAF2dkAAqs2V7ARAAAAwAEAAAD
        ABA8SJZYAQAGaOvjyyLA/fj4AAAAABBwYXNwAAAAAQAAAAEAAAAUYnRydAAAAAAAAAu8AAAAAAAAABhzdHRzAAAAAAAAAAEA
        AAAEAAAgAAAAABRzdHNzAAAAAAAAAAEAAAABAAAAKGN0dHMAAAAAAAAAAwAAAAEAAEAAAAAAAQAAgAAAAAACAAAgAAAAABxz
        dHNjAAAAAAAAAAEAAAABAAAABAAAAAEAAAAkc3RzegAAAAAAAAAAAAAABAAAAssAAAAMAAAADAAAAAwAAAAUc3RjbwAAAAAA
        AAABAAADkAAAAGF1ZHRhAAAAWW1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALGlsc3QAAAAk
        qXRvbwAAABxkYXRhAAAAAQAAAABMYXZmNjMuMS4xMDEAAAAIZnJlZQAAAvdtZGF0AAACrQYF//+p3EXpvebZSLeWLNgg2SPu
        73gyNjQgLSBjb3JlIDE2NSByMzIyMiBiMzU2MDVhIC0gSC4yNjQvTVBFRy00IEFWQyBjb2RlYyAtIENvcHlsZWZ0IDIwMDMt
        MjAyNSAtIGh0dHA6Ly93d3cudmlkZW9sYW4ub3JnL3gyNjQuaHRtbCAtIG9wdGlvbnM6IGNhYmFjPTEgcmVmPTMgZGVibG9j
        az0xOjA6MCBhbmFseXNlPTB4MzoweDExMyBtZT1oZXggc3VibWU9NyBwc3k9MSBwc3lfcmQ9MS4wMDowLjAwIG1peGVkX3Jl
        Zj0xIG1lX3JhbmdlPTE2IGNocm9tYV9tZT0xIHRyZWxsaXM9MSA4eDhkY3Q9MSBjcW09MCBkZWFkem9uZT0yMSwxMSBmYXN0
        X3Bza2lwPTEgY2hyb21hX3FwX29mZnNldD0tMiB0aHJlYWRzPTEgbG9va2FoZWFkX3RocmVhZHM9MSBzbGljZWRfdGhyZWFk
        cz0wIG5yPTAgZGVjaW1hdGU9MSBpbnRlcmxhY2VkPTAgYmx1cmF5X2NvbXBhdD0wIGNvbnN0cmFpbmVkX2ludHJhPTAgYmZy
        YW1lcz0zIGJfcHlyYW1pZD0yIGJfYWRhcHQ9MSBiX2JpYXM9MCBkaXJlY3Q9MSB3ZWlnaHRiPTEgb3Blbl9nb3A9MCB3ZWln
        aHRwPTIga2V5aW50PTI1MCBrZXlpbnRfbWluPTIgc2NlbmVjdXQ9NDAgaW50cmFfcmVmcmVzaD0wIHJjX2xvb2thaGVhZD00
        MCByYz1jcmYgbWJ0cmVlPTEgY3JmPTIzLjAgcWNvbXA9MC42MCBxcG1pbj0wIHFwbWF4PTY5IHFwc3RlcD00IGlwX3JhdGlv
        PTEuNDAgYXE9MToxLjAwAIAAAAAWZYiEABX//uzPfgU2aOYvw/FFc459gQAAAAhBmiNsQS/+4AAAAAhBnkF4gn+cgQAAAAgB
        nmJqQS+hgA==
        """,
        "Second": """
        AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAOQbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAD6AAAQAA
        AQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
        AAAAAgAAArt0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAD6AAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAA
        AAAAAAABAAAAAAAAAAAAAAAAAABAAAAAABAAAAAQAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAA+gAABAAAABAAAAAAIz
        bWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAABAAAABAABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRl
        b0hhbmRsZXIAAAAB3m1pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAA
        AQAAAZ5zdGJsAAAAvnN0c2QAAAAAAAAAAQAAAK5hdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAABAAEABIAAAASAAAAAAA
        AAABFExhdmM2My4xLjEwMSBsaWJ4MjY0AAAAAAAAAAAAAAAAGP//AAAANGF2Y0MBZAAK/+EAF2dkAAqs2V7ARAAAAwAEAAAD
        ABA8SJZYAQAGaOvjyyLA/fj4AAAAABBwYXNwAAAAAQAAAAEAAAAUYnRydAAAAAAAAAZMAAAAAAAAABhzdHRzAAAAAAAAAAEA
        AAAIAAAgAAAAABRzdHNzAAAAAAAAAAEAAAABAAAASGN0dHMAAAAAAAAABwAAAAEAAEAAAAAAAQAAoAAAAAABAABAAAAAAAEA
        AAAAAAAAAQAAIAAAAAABAACAAAAAAAIAACAAAAAAHHN0c2MAAAAAAAAAAQAAAAEAAAAIAAAAAQAAADRzdHN6AAAAAAAAAAAA
        AAAIAAACygAAAAwAAAAMAAAADAAAAAwAAAASAAAADgAAAAwAAAAUc3RjbwAAAAAAAAABAAADwAAAAGF1ZHRhAAAAWW1ldGEA
        AAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALGlsc3QAAAAkqXRvbwAAABxkYXRhAAAAAQAAAABMYXZm
        NjMuMS4xMDEAAAAIZnJlZQAAAy5tZGF0AAACrQYF//+p3EXpvebZSLeWLNgg2SPu73gyNjQgLSBjb3JlIDE2NSByMzIyMiBi
        MzU2MDVhIC0gSC4yNjQvTVBFRy00IEFWQyBjb2RlYyAtIENvcHlsZWZ0IDIwMDMtMjAyNSAtIGh0dHA6Ly93d3cudmlkZW9s
        YW4ub3JnL3gyNjQuaHRtbCAtIG9wdGlvbnM6IGNhYmFjPTEgcmVmPTMgZGVibG9jaz0xOjA6MCBhbmFseXNlPTB4MzoweDEx
        MyBtZT1oZXggc3VibWU9NyBwc3k9MSBwc3lfcmQ9MS4wMDowLjAwIG1peGVkX3JlZj0xIG1lX3JhbmdlPTE2IGNocm9tYV9t
        ZT0xIHRyZWxsaXM9MSA4eDhkY3Q9MSBjcW09MCBkZWFkem9uZT0yMSwxMSBmYXN0X3Bza2lwPTEgY2hyb21hX3FwX29mZnNl
        dD0tMiB0aHJlYWRzPTEgbG9va2FoZWFkX3RocmVhZHM9MSBzbGljZWRfdGhyZWFkcz0wIG5yPTAgZGVjaW1hdGU9MSBpbnRl
        cmxhY2VkPTAgYmx1cmF5X2NvbXBhdD0wIGNvbnN0cmFpbmVkX2ludHJhPTAgYmZyYW1lcz0zIGJfcHlyYW1pZD0yIGJfYWRh
        cHQ9MSBiX2JpYXM9MCBkaXJlY3Q9MSB3ZWlnaHRiPTEgb3Blbl9nb3A9MCB3ZWlnaHRwPTIga2V5aW50PTI1MCBrZXlpbnRf
        bWluPTIgc2NlbmVjdXQ9NDAgaW50cmFfcmVmcmVzaD0wIHJjX2xvb2thaGVhZD00MCByYz1jcmYgbWJ0cmVlPTEgY3JmPTIz
        LjAgcWNvbXA9MC42MCBxcG1pbj0wIHFwbWF4PTY5IHFwc3RlcD00IGlwX3JhdGlvPTEuNDAgYXE9MToxLjAwAIAAAAAVZYiE
        ABb//u5U/gU3Ux6dNVNIZEnvAAAACEGaJGxBX/7wAAAACEGeQniCn5eBAAAACAGeYXRBL6GAAAAACAGeY2pBL6GBAAAADkGa
        Z0moQWiZTAgl//7hAAAACkGehUURLBP/nIEAAAAIAZ6makEvoYE=
        """,
    ]

    private static let courseImage = "iVBORw0KGgoAAAANSUhEUgAAAUAAAABcCAIAAACQkfupAAABtUlEQVR42u3c3c1tUBSG0VWga01IuFEqiTKIBtTgJ5NpjeQp4LzbHJ9zpWz7KilpxU8gASwJYEkASwBLAlgSwJIAlgCWBLAkgCWAb9SPg99RAlgSwBLAAEsASwJYOlPTtQEBLAEMsAQwwAIYYAlggCWAARbAAAMsgH8NeF4m6TvFAH7qX+sNLHkDAyyAAZYABlgCGGABDDDAAhhgCWCAHY08C4AdjWcBMMAAexYAOxqAPQuAHY0ABtjReBYAOxqAPQuAHQ3AngXAjsazABjgCo7GCoABdvpWAAyw0wc4BrCPMKX7DpMVvonlDezdZYX/QgPs9K0AGGArAAbY6VsBMMBO3wqAAXb6ACcA7GissAJgR2MFwABbYQXAjsYKKwB2NFYADLCjsQJggK2wAmBHY4UVADsaKwAG2NFYATDAVlgBsKOxwgqAHY0VAId+E8t3mKzwTSxvYH/1rfAGBtgKKwB2NFZYAbCjsQJggB2NFQADbIUVADsaK6wA2NFYATDAjsYKgAG2worMgCVd7mXAkhK/gSUBLAlgCWBJAEsCWBLAEsCSAJYEsASwX0ECWBLAkgCWqugA0//Npl62axYAAAAASUVORK5CYII="

    /// A plain head-and-shoulders on a flat ground, 96 pixels square.
    private static func avatar(for url: URL) -> Data? {
        let ground: NSColor = url.lastPathComponent.hasPrefix("kim") ? .systemTeal : .systemIndigo
        let side = 96
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        ground.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        NSColor.white.withAlphaComponent(0.85).setFill()
        NSBezierPath(ovalIn: NSRect(x: 33, y: 46, width: 30, height: 30)).fill()
        NSBezierPath(ovalIn: NSRect(x: 14, y: -34, width: 68, height: 72)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}

#endif
