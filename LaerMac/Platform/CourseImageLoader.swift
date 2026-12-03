import AppKit
import CryptoKit
import ImageIO
import LaerCore
import UniformTypeIdentifiers

/// Only the institution's HTTPS origin can load automatically. Other sources keep their link.
enum CourseImageSource {
    static func inlineURL(_ source: String, base: URL, site: URL) -> URL? {
        guard let url = URL(string: source, relativeTo: base)?.absoluteURL,
              url.host() != nil, url.user() == nil, url.password() == nil,
              ItslearningHosts.sameOrigin(url, site) else { return nil }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return components?.url
    }
}

@MainActor
final class CourseImageLoader {
    static let shared = CourseImageLoader()

    private let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private let failures: NSCache<NSString, NSDate> = {
        let cache = NSCache<NSString, NSDate>()
        cache.countLimit = 256
        return cache
    }()
    private var inflight: [String: Task<NSImage?, Never>] = [:]

    static func accountKey(_ model: AppModel) -> String? {
        guard let site = model.site, case .ready(let person) = model.authState else { return nil }
        return "\(site.customerId)|\(person.personId)|\(model.usesIsolatedStorage)"
    }

    func cachedImage(_ url: URL, account: String) -> NSImage? {
        images.object(forKey: cacheKey(url, account: account) as NSString)
    }

    func image(_ url: URL, account: String, model: AppModel) async -> NSImage? {
        guard Self.accountKey(model) == account, let site = model.site?.baseURL,
              CourseImageSource.inlineURL(url.absoluteString, base: site, site: site) == url else { return nil }
        let key = cacheKey(url, account: account)
        if let image = images.object(forKey: key as NSString) { return image }
        if let failure = failures.object(forKey: key as NSString), failure.timeIntervalSinceNow > -60 { return nil }
        if let task = inflight[key] { return await task.value }

        let session = CollectionSession(model)
        let disk = model.hasVerifiedIdentity && !model.usesIsolatedStorage ? CourseImageDiskCache.shared : nil
        let task = Task<NSImage?, Never> {
            defer { if !Task.isCancelled { inflight[key] = nil } }
            var decoded: DecodedCourseImage?
            if let bytes = await disk?.read(key) {
                decoded = await Self.decode(bytes)
            }
            if decoded == nil, session.isCurrent(model) {
                decoded = await Self.fetch(url, model: model, account: session)
                if let decoded, session.isCurrent(model) { await disk?.write(decoded.data, key: key) }
            }
            guard session.isCurrent(model) else { return nil }
            guard let decoded else {
                failures.setObject(Date() as NSDate, forKey: key as NSString)
                return nil
            }
            let image = NSImage(cgImage: decoded.bitmap, size: decoded.intrinsicSize)
            images.setObject(image, forKey: key as NSString, cost: decoded.bitmap.bytesPerRow * decoded.bitmap.height)
            return image
        }
        inflight[key] = task
        return await task.value
    }

    func reset() {
        for task in inflight.values { task.cancel() }
        inflight.removeAll()
        images.removeAllObjects()
        failures.removeAllObjects()
    }

    private func cacheKey(_ url: URL, account: String) -> String {
        SHA256.hash(data: Data("\(account)|\(url.absoluteString)".utf8)).description
    }

    private static func fetch(_ url: URL, model: AppModel, account: CollectionSession) async -> DecodedCourseImage? {
        let session = model.webSession
        let network = model.hostedNetwork
        let cookies = await session?.allCookies() ?? []
        guard account.isCurrent(model), session === model.webSession else { return nil }
        if let image = await download(url, cookies: cookies, network: network) { return image }
        if let authorization = await model.avatarAuthorization(for: url), account.isCurrent(model),
           let image = await download(url, authorization: authorization, network: network) { return image }

        // OAuth startup warms the same website session used for file access.
        await model.waitForFileSession()
        let warmedCookies = await session?.allCookies() ?? []
        guard account.isCurrent(model), session === model.webSession,
              let refreshedHeader = CookieScope.header(for: url, cookies: warmedCookies),
              refreshedHeader != CookieScope.header(for: url, cookies: cookies) else { return nil }
        return await download(url, cookies: warmedCookies, network: network)
    }

    nonisolated static func accepts(_ response: HTTPURLResponse) -> Bool {
        let mime = response.mimeType?.lowercased() ?? ""
        return response.statusCode == 200 && mime.hasPrefix("image/") && mime.count > "image/".count
            && response.expectedContentLength <= maxBytes
    }

    private nonisolated static let maxBytes = 16 * 1024 * 1024

    private nonisolated static func download(
        _ url: URL, cookies: [HTTPCookie] = [], authorization: String? = nil, network: HostedNetwork
    ) async -> DecodedCourseImage? {
        guard let data = await HostedFetch.picture(
            url, cookies: cookies, authorization: authorization, scope: .sameOrigin,
            maxBytes: maxBytes, network: network, accepts: accepts
        ) else { return nil }
        return await decode(data)
    }

    // Decode away from the UI actor. Keep the oriented intrinsic size even if the bitmap is downsampled.
    private nonisolated static func decode(_ data: Data) async -> DecodedCourseImage? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source), UTType(identifier as String)?.conforms(to: .image) == true,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let size = (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2880,
        ]
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return DecodedCourseImage(data: data, bitmap: bitmap, intrinsicSize: size)
    }
}

private struct DecodedCourseImage: Sendable {
    let data: Data
    let bitmap: CGImage
    let intrinsicSize: CGSize
}

/// Stores only decoded-valid source bytes. Paths carry hashes, with the account part of the key.
actor CourseImageDiskCache {
    static let shared = CourseImageDiskCache()
    private let byteLimit = 96 * 1024 * 1024

    private var folder: URL {
        get throws {
            try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appending(path: "CourseImages", directoryHint: .isDirectory)
        }
    }

    func read(_ key: String) -> Data? {
        guard !Task.isCancelled, let folder = try? folder else { return nil }
        return try? Data(contentsOf: folder.appending(path: key))
    }

    func write(_ data: Data, key: String) {
        guard !Task.isCancelled, let folder = try? folder else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appending(path: key), options: .atomic)
        } catch {
            return
        }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) else { return }
        let files = entries.compactMap { url -> (URL, Int, Date)? in
            guard let values = try? url.resourceValues(forKeys: keys), let size = values.fileSize else { return nil }
            return (url, size, values.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(0) { $0 + $1.1 }
        for (url, size, _) in files.sorted(by: { $0.2 < $1.2 }) where total > byteLimit {
            if (try? FileManager.default.removeItem(at: url)) != nil { total -= size }
        }
    }

    func clear() throws {
        let folder = try folder
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }
}
