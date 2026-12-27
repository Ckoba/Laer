import Foundation
import LaerCore
import LaerFixtures
import os
import Testing
@testable import Laer

/// Message attachments, files on pages and embedded media through the one hosted-file module, against a
/// synthetic network. Nothing leaves the process; hosts are synthetic.
@Suite(.serialized)
@MainActor
struct HostedFilesTests {
    private static let site = URL(string: "https://example.itslearning.com")!
    private static let pdf = Data("%PDF-1.4 synthetic".utf8)
    private static let mp4 = Data([0, 0, 0, 0x18] + Array("ftypmp42".utf8))
    private static let loginPage = Data("<!doctype html><html><title>Sign in</title></html>".utf8)

    init() { StubNetwork.reset() }

    /// The disk write drains the backlog just as the network task is told to pause. Resuming first would leave the
    /// task suspended for good.
    @Test func aDownloadIsNeverResumedBeforeItsPauseTakesEffect() async {
        let backlog = TransferBacklog()
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let drained = DispatchSemaphore(value: 0)
        let size = TransferBacklog.pauseAbove + 1
        backlog.received(size) {
            Thread.detachNewThread {
                backlog.written(size) { calls.withLock { $0.append("resume") } }
                drained.signal()
            }
            Thread.sleep(forTimeInterval: 0.2)
            calls.withLock { $0.append("suspend") }
        }
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                drained.wait()
                continuation.resume()
            }
        }
        #expect(calls.withLock { $0 } == ["suspend", "resume"])
    }

    /// A home folder can sit on a disk whose name has a space or a letter outside ASCII.
    @Test func aPDFArrivesInAFolderWhosePathNeedsEscaping() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(component: "Mine æ filer \(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let address = "https://files.example.com/reading.pdf"
        StubNetwork.route(address, .file(Self.pdf, type: "application/pdf"))
        let staged = try #require(try await PDFPreviewTransfer.fetch(
            URLRequest(url: URL(string: address)!), using: StubNetwork.network.downloads, into: folder,
            redirect: { $0 }, onPage: { _ in }))
        #expect(try Data(contentsOf: staged.file) == Self.pdf)
    }

    // MARK: Message attachments and page files

    @Test func pageAttachmentsWithDifferentQueriesOpenTheirOwnSavedBytes() async throws {
        let files = try JSONDecoder().decode([ContentFile].self, from: Data("""
        [
            {"name":"First.txt","url":"https://example.itslearning.com/file/download.aspx?attachment=synthetic-first"},
            {"name":"Second.txt","url":"https://example.itslearning.com/file/download.aspx?attachment=synthetic-second"}
        ]
        """.utf8))
        let first = Data("First attachment".utf8)
        let second = Data("Second attachment".utf8)
        StubNetwork.route(try #require(files[0].url), .file(first, type: "text/plain"))
        StubNetwork.route(try #require(files[1].url), .file(second, type: "text/plain"))
        let transport = FixtureTransport()
        let person = try await ItslearningClient(transport: transport).person()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let model = AppModel(site: FixtureTransport.site, transport: transport, storageRoot: root,
                             hostedNetwork: StubNetwork.network, courseFileFetch: FixtureFiles.fetch,
                             restoreInjectedSession: {})
        await model.startIsolatedSession(person: person)
        do {
            await model.openContentFile(files[0], blockId: 7)
            let firstURL = try #require(model.viewerItem?.fileURL)
            #expect(try Data(contentsOf: firstURL) == first)

            await model.openContentFile(files[1], blockId: 7)
            let secondURL = try #require(model.viewerItem?.fileURL)
            #expect(try Data(contentsOf: secondURL) == second)
            #expect(firstURL != secondURL)
            #expect(model.viewerTabs.count == 2)
            for tab in model.viewerTabs {
                #expect(!tab.id.contains("attachment="))
                #expect(!tab.id.contains("synthetic-"))
            }

            await model.openContentFile(files[0], blockId: 7)
            #expect(model.viewerItem?.fileURL == firstURL)
            #expect(StubNetwork.requests.count == 2)
        } catch {
            await model.cleanupForTesting()
            throw error
        }
        await model.cleanupForTesting()
    }

    @Test func attachmentOnTheResourceHostArrivesWithOnlyItsOwnCookies() async throws {
        StubNetwork.route("https://resource.itslearning.com/file/7", .file(Self.pdf, type: "application/pdf"))
        let files = hostedFiles(cookies: Self.sessionCookies)
        let staged = try #require(try await files.stage(URL(string: "https://resource.itslearning.com/file/7")!))
        defer { try? FileManager.default.removeItem(at: staged.file) }
        #expect(try Data(contentsOf: staged.file) == Self.pdf)
        #expect(staged.contentType == "application/pdf")
        #expect(StubNetwork.requests.map(\.url.host) == ["resource.itslearning.com"])
        #expect(FixtureCookies.names(in: StubNetwork.requests.first?.cookie) == ["resource"])
        #expect(StubNetwork.requests.first?.authorization == nil)
    }

    /// The cookie store of a fetch on a session host holds that host's cookies and no others.
    @Test func sessionHostFetchesHoldOnlyThatHostsCookies() throws {
        func held(_ address: String) -> [String] {
            let configuration = HostedFetch.cookieStore(for: URL(string: address)!, sessionCookies: Self.sessionCookies,
                                                        network: StubNetwork.network)
            return (configuration?.httpCookieStorage?.cookies ?? []).map(\.name).sorted()
        }
        #expect(held("https://resource.itslearning.com/file/7") == ["resource"])
        #expect(held("https://example.itslearning.com/file/7") == ["shared", "site"])
        #expect(held("https://EXAMPLE.itslearning.com/file/7") == ["shared", "site"])
    }

    @Test func attachmentOnAnotherItslearningHostGoesWithoutCookies() async throws {
        StubNetwork.route("https://files.itslearning.com/file/7", .file(Self.pdf, type: "application/pdf"))
        let staged = try #require(try await hostedFiles(cookies: Self.sessionCookies)
            .stage(URL(string: "https://files.itslearning.com/file/7")!))
        defer { try? FileManager.default.removeItem(at: staged.file) }
        #expect(StubNetwork.requests.map(\.cookie) == [nil])
    }

    @Test func addressesOffItslearningAreNeverFetchedOrSignedIn() async throws {
        var exchanges = 0
        let files = hostedFiles(cookies: Self.sessionCookies, signIn: { _, url in exchanges += 1; return url })
        for address in [
            "http://example.itslearning.com/file", "https://example.itslearning.com.evil.test/file",
            "https://evilitslearning.com/file", "https://user@example.itslearning.com/file",
            "https://127.0.0.1/file", "https://example.itslearning.com:8443/file",
        ] {
            #expect(try await files.stage(URL(string: address)!) == nil, "\(address)")
        }
        #expect(StubNetwork.requests.isEmpty)
        #expect(exchanges == 0)
    }

    /// A page file on the institution's origin answers with the sign-in page; its signed link has the bytes.
    @Test func institutionFileAnsweringWithALoginPageIsSignedInOnceAndRetried() async throws {
        let address = URL(string: "https://example.itslearning.com/File/download.aspx?FileID=3")!
        let signed = URL(string: "https://example.itslearning.com/LoginSSO.aspx?ticket=synthetic")!
        StubNetwork.route(address.absoluteString, .file(Self.loginPage, type: "text/html"))
        StubNetwork.route(signed.absoluteString, .redirect(to: "https://resource.itslearning.com/bytes/3"))
        StubNetwork.route("https://resource.itslearning.com/bytes/3", .file(Self.pdf, type: "application/pdf"))
        var keys: [String] = []
        let files = hostedFiles(cookies: Self.sessionCookies, signIn: { key, url in
            #expect(url == address)
            keys.append(key)
            return signed
        })
        let staged = try #require(try await files.stage(address))
        defer { try? FileManager.default.removeItem(at: staged.file) }
        #expect(try Data(contentsOf: staged.file) == Self.pdf)
        #expect(keys == [HostedFiles.signInKey(address)])
        #expect(!keys[0].contains("FileID"))
        #expect(StubNetwork.requests.map(\.url.host) == ["example.itslearning.com", "example.itslearning.com", "resource.itslearning.com"])
        // Credentials stay with the origin that signed in; the hop to the resource host carries none.
        #expect(StubNetwork.requests[2].cookie == nil)
    }

    @Test func attachmentOffTheOriginIsNotExchangedForASignedLink() async throws {
        StubNetwork.route("https://resource.itslearning.com/file/9", .status(404))
        var exchanges = 0
        let files = hostedFiles(cookies: Self.sessionCookies, signIn: { _, url in exchanges += 1; return url })
        #expect(try await files.stage(URL(string: "https://resource.itslearning.com/file/9")!) == nil)
        #expect(exchanges == 0)
    }

    @Test func aSignedLinkOffItslearningIsRefused() async throws {
        let address = URL(string: "https://example.itslearning.com/file/4")!
        StubNetwork.route(address.absoluteString, .status(403))
        let files = hostedFiles(cookies: Self.sessionCookies, signIn: { _, _ in URL(string: "https://evil.test/file/4")! })
        #expect(try await files.stage(address) == nil)
        #expect(StubNetwork.requests.map(\.url.host) == ["example.itslearning.com"])
    }

    @Test func anAccountChangeDuringTheExchangeStopsTheFetch() async throws {
        let address = URL(string: "https://example.itslearning.com/file/5")!
        StubNetwork.route(address.absoluteString, .status(403))
        StubNetwork.route("https://example.itslearning.com/signed/5", .file(Self.pdf, type: "application/pdf"))
        var current = true
        let files = HostedFiles(site: Self.site, network: StubNetwork.network, cookies: nil, isCurrent: { current },
                                signIn: { _, _ in
                                    current = false
                                    return URL(string: "https://example.itslearning.com/signed/5")!
                                })
        await #expect(throws: CancellationError.self) { try await files.stage(address) }
        #expect(StubNetwork.requests.count == 1)
    }

    @Test(arguments: [false, true])
    func aStaleFetchLeavesNoStagedBytes(staleBeforeRequest: Bool) async throws {
        let address = Self.site.appending(path: "file/6")
        StubNetwork.route(address.absoluteString, .file(Self.pdf, type: "application/pdf"))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let files = HostedFiles(site: Self.site, network: StubNetwork.network, cookies: nil,
                                isCurrent: { !staleBeforeRequest && StubNetwork.requests.isEmpty },
                                signIn: { _, _ in throw CancellationError() })
        await #expect(throws: CancellationError.self) {
            _ = try await files.fetch(address, stagingIn: directory)
        }
        #expect(StubNetwork.requests.count == (staleBeforeRequest ? 0 : 1))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func aSessionChangeWhileReadingCookiesPreventsTheRequest() async throws {
        let address = Self.site.appending(path: "file/6")
        StubNetwork.route(address.absoluteString, .file(Self.pdf, type: "application/pdf"))
        var current = true
        let files = HostedFiles(site: Self.site, network: StubNetwork.network, cookies: {
            current = false
            return Self.sessionCookies
        }, isCurrent: { current }, signIn: { _, _ in throw CancellationError() })

        await #expect(throws: CancellationError.self) {
            if let staged = try await files.fetch(address) {
                try FileManager.default.removeItem(at: staged.file)
            }
        }
        #expect(StubNetwork.requests.isEmpty)
    }

    @Test func redirectsOffItslearningOrToPlainHTTPAreNotFollowed() async throws {
        for (index, target) in ["https://cdn.example.net/7", "http://resource.itslearning.com/7",
                                "https://u:p@resource.itslearning.com/7"].enumerated() {
            StubNetwork.reset()
            let address = "https://resource.itslearning.com/moved/\(index)"
            StubNetwork.route(address, .redirect(to: target))
            StubNetwork.route(target, .file(Self.pdf, type: "application/pdf"))
            #expect(try await hostedFiles(cookies: Self.sessionCookies).stage(URL(string: address)!) == nil, "\(target)")
            #expect(StubNetwork.requests.count == 1, "\(target)")
        }
    }

    // MARK: Course files

    /// The last try for a course file follows only HTTPS redirects without credentials in the address.
    @Test func courseFileFallbackRefusesUnsafeRedirects() async throws {
        for (index, target) in ["http://resource.itslearning.com/c/plain", "https://u:p@resource.itslearning.com/c/user",
                                "https://u@files.example.net/c/user"].enumerated() {
            StubNetwork.reset()
            let address = "https://resource.itslearning.com/c/\(index)"
            StubNetwork.route(address, .redirect(to: target))
            StubNetwork.route(target, .file(Self.pdf, type: "application/pdf"))
            let staged = try await HostedFetch.courseFileWithSessionCookies(
                URL(string: address)!, sessionCookies: Self.sessionCookies, network: StubNetwork.network)
            if let staged { try? FileManager.default.removeItem(at: staged.file) }
            #expect(staged == nil, "\(target)")
            #expect(StubNetwork.requests.count == 1, "\(target)")
        }
    }

    @Test func courseFileFallbackFollowsAnHTTPSFileHost() async throws {
        StubNetwork.route("https://resource.itslearning.com/c/9", .redirect(to: "https://files.example.net/c/9"))
        StubNetwork.route("https://files.example.net/c/9", .file(Self.pdf, type: "application/pdf"))
        let staged = try #require(try await HostedFetch.courseFileWithSessionCookies(
            URL(string: "https://resource.itslearning.com/c/9")!, sessionCookies: Self.sessionCookies, network: StubNetwork.network))
        defer { try? FileManager.default.removeItem(at: staged.file) }
        #expect(try Data(contentsOf: staged.file) == Self.pdf)
        #expect(FixtureCookies.names(in: StubNetwork.requests[0].cookie) == ["resource"])
        #expect(StubNetwork.requests[1].cookie == nil)
    }

    // MARK: Media

    @Test func mediaSignsInOnTheOriginAndStagesInItsOwnFolder() async throws {
        let source = URL(string: "https://example.itslearning.com/media/clip.mp4")!
        let signed = URL(string: "https://resource.itslearning.com/media/clip.mp4?ticket=synthetic")!
        StubNetwork.route(source.absoluteString, .file(Self.loginPage, type: "text/html; charset=utf-8"))
        StubNetwork.route(signed.absoluteString, .file(Self.mp4, type: "video/mp4"))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = hostedFiles(cookies: Self.sessionCookies, signIn: { _, _ in signed })
        let staged = try #require(try await files.stage(source, stagingIn: directory))
        #expect(staged.file.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL)
        #expect(try Data(contentsOf: staged.file) == Self.mp4)
        #expect(StubNetwork.requests.map(\.url) == [source, signed])
    }

    @Test func mediaThatNeverArrivesAsAFileLeavesNothingBehind() async throws {
        let source = URL(string: "https://example.itslearning.com/media/missing.mp4")!
        StubNetwork.route(source.absoluteString, .status(404))
        let files = hostedFiles(cookies: nil, signIn: { _, url in url })
        let before = playbackFolders()
        #expect(await PlayableMedia.acquire(sources: [source], kind: .video, with: files) == nil)
        #expect(playbackFolders() == before)
    }

    // MARK: Pictures

    @Test func picturesSendCookiesAndTokensOnlyToTheirOrigin() async throws {
        let picture = URL(string: "https://example.itslearning.com/img/7.png")!
        StubNetwork.route(picture.absoluteString, .redirect(to: "https://pictures.example.net/7.png"))
        StubNetwork.route("https://pictures.example.net/7.png", .file(Data([0x89, 0x50, 0x4E, 0x47]), type: "image/png"))
        let data = await HostedFetch.picture(
            picture, cookies: Self.sessionCookies, authorization: "Bearer synthetic", scope: .anyHTTPS, maxBytes: 1024,
            network: StubNetwork.network
        ) { $0.statusCode == 200 }
        #expect(data == Data([0x89, 0x50, 0x4E, 0x47]))
        #expect(FixtureCookies.names(in: StubNetwork.requests[0].cookie) == ["site", "shared"])
        #expect(StubNetwork.requests[0].authorization == "Bearer synthetic")
        #expect(StubNetwork.requests[1].cookie == nil)
        #expect(StubNetwork.requests[1].authorization == nil)

        StubNetwork.reset()
        StubNetwork.route(picture.absoluteString, .redirect(to: "https://resource.itslearning.com/7.png"))
        let courseImage = await HostedFetch.picture(
            picture, cookies: Self.sessionCookies, scope: .sameOrigin, maxBytes: 1024, network: StubNetwork.network
        ) { $0.statusCode == 200 }
        #expect(courseImage == nil)
        #expect(StubNetwork.requests.count == 1)
    }

    @Test func picturesOnTheResourceHostDropSharedSessionCookies() async {
        let picture = URL(string: "https://resource.itslearning.com/img/7.png")!
        StubNetwork.route(picture.absoluteString, .file(Data([0x89, 0x50, 0x4E, 0x47]), type: "image/png"))
        let data = await HostedFetch.picture(
            picture, cookies: Self.sessionCookies, scope: .sameOrigin, maxBytes: 1024, network: StubNetwork.network
        ) { $0.statusCode == 200 }
        #expect(data == Data([0x89, 0x50, 0x4E, 0x47]))
        #expect(FixtureCookies.names(in: StubNetwork.requests.first?.cookie) == ["resource"])
    }

    @Test func picturesLargerThanTheLimitAreDropped() async {
        let picture = URL(string: "https://example.itslearning.com/img/big.png")!
        StubNetwork.route(picture.absoluteString, .file(Data(repeating: 1, count: 2048), type: "image/png"))
        let data = await HostedFetch.picture(picture, cookies: [], scope: .anyHTTPS, maxBytes: 1024,
                                             network: StubNetwork.network) { _ in true }
        #expect(data == nil)
        // A body of exactly the limit is still a picture.
        let atLimit = await HostedFetch.picture(picture, cookies: [], scope: .anyHTTPS, maxBytes: 2048,
                                                network: StubNetwork.network) { _ in true }
        #expect(atLimit?.count == 2048)
    }

    @Test func picturesWithoutALengthAreCappedAcrossChunks() async {
        let picture = URL(string: "https://example.itslearning.com/img/streamed.png")!
        let parts = [Data(repeating: 1, count: 600), Data(repeating: 2, count: 600)]
        StubNetwork.route(picture.absoluteString, .chunks(parts, type: "image/png"))
        let over = await HostedFetch.picture(picture, cookies: [], scope: .anyHTTPS, maxBytes: 1024,
                                             network: StubNetwork.network) { _ in true }
        #expect(over == nil)
        let whole = await HostedFetch.picture(picture, cookies: [], scope: .anyHTTPS, maxBytes: 1200,
                                              network: StubNetwork.network) { _ in true }
        #expect(whole == parts[0] + parts[1])
    }

    // MARK: Helpers

    private static let sessionCookies: [HTTPCookie] = [
        FixtureCookies.make("site", domain: "example.itslearning.com"),
        FixtureCookies.make("resource", domain: "resource.itslearning.com"),
        FixtureCookies.make("shared", domain: ".itslearning.com"),
        FixtureCookies.make("idp", domain: "login.example.net"),
        FixtureCookies.make("lookalike", domain: ".itslearning.com.evil.test"),
    ]

    private func hostedFiles(
        cookies: [HTTPCookie]?, signIn: @escaping @MainActor (String, URL) async throws -> URL = { _, _ in throw CancellationError() }
    ) -> HostedFiles {
        var source: (@MainActor () async -> [HTTPCookie])?
        if let cookies { source = { cookies } }
        return HostedFiles(site: Self.site, network: StubNetwork.network, cookies: source, isCurrent: { true }, signIn: signIn)
    }

    private func playbackFolders() -> [String] {
        let folder = FileManager.default.temporaryDirectory.appending(path: FileAcquirer.playbackStagingDirectoryName)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }
}

/// Answers hosted fetches from a table, and records what each request carried.
final class StubNetwork: URLProtocol, @unchecked Sendable {
    enum Answer: Sendable {
        case file(Data, type: String)
        /// A body delivered in several network chunks, without a Content-Length.
        case chunks([Data], type: String)
        case status(Int)
        case redirect(to: String)
    }

    struct Seen: Sendable {
        var url: URL
        var cookie: String?
        var authorization: String?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var routes: [String: Answer] = [:]
    nonisolated(unsafe) private static var seen: [Seen] = []
    static let network = HostedNetwork(protocolClasses: [StubNetwork.self])

    static func reset() { lock.withLock { routes = [:]; seen = [] } }
    static func route(_ address: String, _ answer: Answer) { lock.withLock { routes[address] = answer } }
    static var requests: [Seen] { lock.withLock { seen } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let answer = Self.lock.withLock { () -> Answer? in
            Self.seen.append(Seen(url: url, cookie: request.value(forHTTPHeaderField: "Cookie"),
                                  authorization: request.value(forHTTPHeaderField: "Authorization")))
            return Self.routes[url.absoluteString]
        } ?? .status(404)
        switch answer {
        case .redirect(let target):
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case .status(let code):
            let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("missing".utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .file(let data, let type):
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": type, "Content-Length": String(data.count),
            ])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .chunks(let parts, let type):
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for part in parts { client?.urlProtocol(self, didLoad: part) }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
