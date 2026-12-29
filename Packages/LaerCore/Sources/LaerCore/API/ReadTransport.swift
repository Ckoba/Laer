import Foundation

/// A read request against the signed-in site. `routeTemplate` is the only form that may be logged.
public struct ReadRequest: Sendable, Hashable {
    public var path: String {
        didSet { pathIsPercentEncoded = false }
    }
    public var query: [URLQueryItem]
    public var routeTemplate: String
    /// What the route answers with. A page is read only in the website session.
    public var accept: Accept
    private var pathIsPercentEncoded = false

    public enum Accept: Sendable, Hashable {
        /// A REST route's JSON.
        case json
        /// A REST file route's redirect, returned before following it.
        case fileRedirect
        /// One of the institution's own HTML pages, read same-origin in the website session.
        case page
    }

    public init(path: String, query: [URLQueryItem] = [], routeTemplate: String, accept: Accept = .json) {
        self.path = path
        self.query = query
        self.routeTemplate = routeTemplate
        self.accept = accept
    }

    /// For routes with individually escaped path segments.
    init(percentEncodedPath: String, routeTemplate: String) {
        self.init(path: percentEncodedPath, routeTemplate: routeTemplate)
        pathIsPercentEncoded = true
    }

    /// Path and query, relative to the site origin.
    public var relativeURLString: String {
        var components = URLComponents()
        if pathIsPercentEncoded {
            components.percentEncodedPath = path
        } else {
            components.path = path
        }
        components.setRequestQuery(query)
        return components.string ?? path
    }
}

extension URLComponents {
    /// `queryItems` leaves "+" bare, which servers read as a space.
    mutating func setRequestQuery(_ items: [URLQueryItem]) {
        guard !items.isEmpty else { return }
        queryItems = items
        percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }
}

public struct ReadResponse: Sendable {
    public var status: Int
    public var contentType: String
    public var retryAfter: TimeInterval?
    public var finalURL: URL?
    public var redirectLocation: URL?
    public var body: Data

    public init(
        status: Int, contentType: String, retryAfter: TimeInterval? = nil, finalURL: URL? = nil,
        redirectLocation: URL? = nil, body: Data
    ) {
        self.status = status
        self.contentType = contentType
        self.retryAfter = retryAfter
        self.finalURL = finalURL
        self.redirectLocation = redirectLocation
        self.body = body
    }
}

extension ReadResponse {
    /// Seconds to wait from a `Retry-After` header, which holds either seconds or an HTTP date.
    public static func retryAfter(header: String, now: Date = Date()) -> TimeInterval? {
        if let seconds = TimeInterval(header) { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.date(from: header).map { max(0, $0.timeIntervalSince(now)) }
    }
}

/// The one seam between native HTTP, WebKit execution and test fixtures.
public protocol ReadTransport: Sendable {
    func send(_ request: ReadRequest) async throws -> ReadResponse
}

public enum APIError: Error, Equatable, Sendable {
    /// The session is missing or expired, including a login page returned with HTTP 200.
    case signedOut
    case forbidden
    case notFound
    case throttled(retryAfter: TimeInterval?)
    case server(status: Int)
    case unexpectedStatus(Int)
    /// The response was not the JSON the route promises.
    case notJSON
    case schema(String)
    case offline
}

extension ReadResponse {
    /// What a status outside 200 to 399 means, for a read and a write alike.
    var statusError: APIError {
        switch status {
        case 401: .signedOut
        case 403: .forbidden
        case 404: .notFound
        case 429: .throttled(retryAfter: retryAfter)
        case 500..<600: .server(status: status)
        default: .unexpectedStatus(status)
        }
    }

    /// Validates status and content type. HTTP 200 alone is not success.
    public func validatedJSON() throws -> Data {
        switch status {
        case 200..<300: break
        case 300..<400: throw APIError.signedOut
        default: throw statusError
        }
        let type = contentType.lowercased()
        if type.contains("text/html") { throw APIError.signedOut }
        guard type.contains("json") else { throw APIError.notJSON }
        return body
    }
}

extension URLError {
    /// Failed before any request bytes could reach the server.
    public var isPreSendOfflineFailure: Bool {
        switch code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
             .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
            true
        default:
            false
        }
    }

    public var isConnectivityFailure: Bool {
        isPreSendOfflineFailure || code == .networkConnectionLost || code == .timedOut
    }
}
