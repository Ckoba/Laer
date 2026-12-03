#if DEBUG
import Foundation
import LaerCore

/// The synthetic route bodies as a transport, for tests that read the whole fixture world.
public struct FixtureWorld: ReadTransport {
    private let responses: FixtureResponses
    private let sentMessages: @Sendable () -> [String]
    private let isStarred: @Sendable (Int, Bool) -> Bool

    public init(
        _ responses: FixtureResponses = FixtureResponses(),
        sentMessages: @escaping @Sendable () -> [String] = { [] },
        isStarred: @escaping @Sendable (Int, Bool) -> Bool = { _, initially in initially }
    ) {
        self.responses = responses
        self.sentMessages = sentMessages
        self.isStarred = isStarred
    }

    public func send(_ request: ReadRequest) async throws -> ReadResponse {
        guard let body = responses.readBody(for: request, sentMessages: sentMessages, isStarred: isStarred) else {
            let status = request.routeTemplate == "assignments/{id}/v1" ? 403 : 404
            return ReadResponse(status: status, contentType: "application/json", body: Data("{}".utf8))
        }
        return .json(body)
    }
}

/// Records every read and write a test makes. Reads the test answers itself come back as given;
/// the rest go to `fallback`, or answer 404 when there is none.
public final class RecordingTransport: WriteTransport, @unchecked Sendable {
    public typealias ReadAnswer = @Sendable (ReadRequest) throws -> ReadResponse?

    private let lock = NSLock()
    private var recordedReads: [ReadRequest] = []
    private var recordedWrites: [WriteRequest] = []
    private let answer: ReadAnswer
    private let writeAnswers: [String: ReadResponse]
    private let fallback: (any ReadTransport)?

    /// Answers reads with `answer`, and the reads it returns nil for from `fallback`.
    public init(fallback: (any ReadTransport)?, _ answer: @escaping ReadAnswer) {
        self.answer = answer
        self.fallback = fallback
        self.writeAnswers = [:]
    }

    /// Answers reads from a route-keyed table of JSON bodies. Any other route is 404.
    public init(routes: [String: String]) {
        self.answer = { request in routes[request.routeTemplate].map { .json($0) } }
        self.fallback = nil
        self.writeAnswers = [:]
    }

    /// Answers writes from a route-keyed table. Any other write is 404, and reads go to `reads`.
    public init(writes: [String: ReadResponse], reads: (any ReadTransport)? = nil) {
        self.answer = { _ in nil }
        self.fallback = reads
        self.writeAnswers = writes
    }

    public var requests: [ReadRequest] { lock.withLock { recordedReads } }
    public var writes: [WriteRequest] { lock.withLock { recordedWrites } }

    public func send(_ request: ReadRequest) async throws -> ReadResponse {
        lock.withLock { recordedReads.append(request) }
        if let response = try answer(request) { return response }
        guard let fallback else { return .notFound }
        return try await fallback.send(request)
    }

    public func sendWrite(_ request: WriteRequest) async throws -> ReadResponse {
        lock.withLock { recordedWrites.append(request) }
        return writeAnswers[request.routeTemplate] ?? .notFound
    }
}

extension ReadResponse {
    /// A JSON answer, as the routes send it.
    public static func json(_ body: String, status: Int = 200) -> ReadResponse {
        ReadResponse(status: status, contentType: "application/json; charset=utf-8", body: Data(body.utf8))
    }

    static let notFound = ReadResponse(status: 404, contentType: "application/json", body: Data())
}

#endif
