#if DEBUG
import Foundation
import LaerCore

/// Native HTTP reads using an in-memory cookie jar that belongs to this transport.
/// Only the route probe uses it, to compare native reads with WebKit's.
final class URLSessionTransport: ReadTransport, @unchecked Sendable {
    private let baseURL: URL
    private let session: URLSession
    private let cookieStorage: HTTPCookieStorage

    init(baseURL: URL, cookies: [HTTPCookie]) {
        self.baseURL = baseURL
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let storage = configuration.httpCookieStorage ?? HTTPCookieStorage()
        cookies.forEach { storage.setCookie($0) }
        cookieStorage = storage
        session = URLSession(configuration: configuration, delegate: SameOriginRedirects(), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    func send(_ request: ReadRequest) async throws -> ReadResponse {
        guard let url = URL(string: request.relativeURLString, relativeTo: baseURL)?.absoluteURL else {
            throw APIError.unexpectedStatus(0)
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else { throw APIError.notJSON }
            return ReadResponse(
                status: http.statusCode,
                contentType: http.value(forHTTPHeaderField: "Content-Type") ?? "",
                retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init),
                finalURL: http.url,
                body: data
            )
        } catch let error as URLError where error.isConnectivityFailure {
            throw APIError.offline
        }
    }

    /// Session cookies as they stand now, including any the server rotated.
    var currentCookies: [HTTPCookie] {
        cookieStorage.cookies ?? []
    }
}

/// An API read that redirects off its origin is a login redirect, so it is returned rather than followed.
private final class SameOriginRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let source = task.originalRequest?.url, let target = request.url,
              source.scheme?.lowercased() == "https", target.scheme?.lowercased() == "https",
              let sourceHost = source.host()?.lowercased(), sourceHost == target.host()?.lowercased(),
              (source.port ?? 443) == (target.port ?? 443) else { return nil }
        return request
    }
}
#endif
