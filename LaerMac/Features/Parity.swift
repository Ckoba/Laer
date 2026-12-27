import CryptoKit
import LaerCore
import Observation
import SwiftUI

/// Which parity screens are in navigation.
enum ParityGate {
    static let messages = true
    static let pages = true
    static let courseCalendar = true
    /// The route passes, but people found the list of no use. The screen and route stay for later, unreachable.
    static let participants = false
    /// `calendar/events/v1` passes with `fromDate`, which the client always sends.
    static let personalCalendar = true
    /// `assignments/{id}/v1` passes for CustomActivity tasks; 403 means the task is not an assignment.
    static let assignments = true
    static let notifications = true
    static let bulletins = true
    /// Assessment routes are role- and site-dependent. When on, the Grades tab still appears
    /// only after a quiet probe succeeds; a refusal shows nothing. See `GradesAvailability`.
    static let grades = true
    /// Writes need `AppModel.write`, which a bearer or fixture transport backs. Each one is a single user action.
    static let writes = true
}

/// The account and store a collection read started with.
struct CollectionSession: Equatable {
    let store: SnapshotStore?
    private let personId: Int?
    private let authGeneration: Int

    @MainActor init(_ model: AppModel) {
        store = model.snapshots
        if case .ready(let person) = model.authState {
            personId = person.personId
        } else {
            personId = nil
        }
        authGeneration = model.authGeneration
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store && lhs.personId == rhs.personId
            && lhs.authGeneration == rhs.authGeneration
    }

    @MainActor func matches(_ model: AppModel) -> Bool { self == Self(model) }

    @MainActor func isCurrent(_ model: AppModel) -> Bool { !Task.isCancelled && matches(model) }
}

/// One cached collection for a feature screen: snapshot first, then a refresh when stale.
/// A failed refresh keeps what is on screen.
@MainActor
@Observable
final class CollectionLoader<Record: Codable & Sendable> {
    private(set) var records: [Record] = []
    private(set) var state = CollectionState()
    /// The last refresh's error, for screens that treat a specific error as an answer.
    private(set) var lastError: Error?

    /// The latest `load` or `refresh` read all of it from the site, so what is not in `records` is gone. False when
    /// what shows is an earlier copy, which says nothing about what was posted since.
    private(set) var hasReadAll = false

    private let collection: SnapshotCollection<Record>

    init(_ collection: SnapshotCollection<Record>) {
        self.collection = collection
    }

    @ObservationIgnored private var session: CollectionSession?
    @ObservationIgnored private var requestID: UUID?

    private func scope(to model: AppModel) -> CollectionSession {
        let current = CollectionSession(model)
        if session != current {
            session = current
            requestID = nil
            records = []
            state = CollectionState()
            lastError = nil
        }
        return current
    }

    /// `mark` names a moment, such as a write: a read with it never joins one that began before that moment.
    func load(using model: AppModel, since mark: UUID? = nil, needsRefresh: ([Record]) -> Bool = { _ in false }) async {
        hasReadAll = false
        guard !Task.isCancelled else { return }
        let session = await restore(using: model)
        guard session.isCurrent(model) else { return }
        guard needsRefresh(records) || SnapshotFreshness.isDue(lastSuccess: state.lastSuccess, includingBoundary: true) else { return }
        await refresh(using: model, since: mark)
    }

    /// Shows the saved records while nothing newer is on screen, without reading the website.
    @discardableResult
    func restore(using model: AppModel) async -> CollectionSession {
        let session = scope(to: model)
        if state.lastSuccess == nil, requestID == nil,
           let snapshot = await session.store?.saved(collection) {
            guard session.isCurrent(model), requestID == nil else { return session }
            if state.lastSuccess == nil {
                records = snapshot.records
                state.lastSuccess = snapshot.lastSuccess
                state.isIncomplete = snapshot.coverage == .incomplete
            }
        }
        return session
    }

    func refresh(using model: AppModel, since mark: UUID? = nil) async {
        hasReadAll = false
        guard !Task.isCancelled else { return }
        let session = scope(to: model)
        let request = UUID()
        requestID = request
        state.phase = .loading
        defer {
            if requestID == request {
                requestID = nil
                if session.matches(model), state.phase == .loading { state.phase = .idle }
            }
        }
        do {
            let submit = model.submitMarks[collection.key]
            let result = try await model.fetch(collection, since: mark ?? submit)
            guard session.isCurrent(model), requestID == request else { return }
            // An answer was sent meanwhile, so this read is older than what the site holds now.
            guard model.submitMarks[collection.key] == submit else { return await refresh(using: model) }
            let committed = await session.store?.commit(result, to: collection, at: Date())
            guard session.isCurrent(model), requestID == request else { return }
            lastError = nil
            // A partial read the store refused leaves the saved copy in place; show it if nothing is on screen yet.
            let shown = state.lastSuccess == nil ? await session.store?.saved(collection) : nil
            guard session.isCurrent(model), requestID == request, let saved = committed ?? shown else { return }
            records = saved.records
            state = CollectionState(saved)
            hasReadAll = committed != nil && result.isComplete
        } catch is CancellationError {
            return
        } catch RefreshError.staleGeneration {
            return
        } catch {
            guard session.isCurrent(model), requestID == request else { return }
            lastError = error
            state.phase = .failed(model.message(for: error))
        }
    }
}

// MARK: - Rich text

/// One derived value per screen, recomputed only when its inputs change. Not observed: reading
/// it never causes a redraw. Hold it in `@State` so it lives as long as the screen.
@MainActor
final class Memo<Key: Equatable, Value> {
    private var key: Key?
    private var value: Value?

    func value(for key: Key, _ compute: () -> Value) -> Value {
        if let value, self.key == key { return value }
        let result = compute()
        self.key = key
        value = result
        return result
    }
}

/// The minute now, so groupings that depend on the time refresh at most once a minute.
@MainActor
func currentMinute() -> Date {
    Date(timeIntervalSinceReferenceDate: (Date().timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
}

/// Parsed course text shared by the full body and row previews.
@MainActor
enum RichTextCache {
    @MainActor
    @Observable
    fileprivate final class Entry {
        var content: ParsedRichText?
        @ObservationIgnored var parse: Task<ParsedRichText, Never>?
        var inline: AttributedString?
        @ObservationIgnored var isPreparingInline = false
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 600
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    private static let hexDigits = Array("0123456789abcdef".utf8)

    static func key(for html: String) -> String {
        let digest = SHA256.hash(data: Data(html.utf8))
        return String(unsafeUninitializedCapacity: SHA256.Digest.byteCount * 2) { bytes in
            var index = 0
            for byte in digest {
                bytes[index] = hexDigits[Int(byte >> 4)]
                bytes[index + 1] = hexDigits[Int(byte & 0x0f)]
                index += 2
            }
            return index
        }
    }

    private static func entry(for html: String, key: String) -> Entry? {
        guard !html.isEmpty else { return nil }
        if let hit = cache.object(forKey: key as NSString) { return hit }
        let entry = Entry()
        let parse = Task.detached(priority: .userInitiated) { ParsedRichText(html: html) }
        entry.parse = parse
        cache.setObject(entry, forKey: key as NSString, cost: 1024 + 4 * html.utf8.count)
        Task {
            entry.content = await parse.value
            entry.parse = nil
        }
        return entry
    }

    static func cachedBlocks(key: String) -> [RichBlock]? {
        cache.object(forKey: key as NSString)?.content?.blocks
    }

    static func loadBlocks(_ html: String, key: String) async -> [RichBlock] {
        guard let entry = entry(for: html, key: key) else { return [] }
        if let content = entry.content { return content.blocks }
        return await entry.parse?.value.blocks ?? []
    }

    /// One line for a row's preview, with breaks and paragraphs collapsed to spaces.
    static func preview(_ html: String) -> String {
        entry(for: html, key: key(for: html))?.content?.preview ?? ""
    }

    /// Formatted preview for a row that needs to keep its own click target.
    static func inline(_ html: String) -> AttributedString {
        guard let entry = entry(for: html, key: key(for: html)) else { return AttributedString() }
        if let inline = entry.inline { return inline }
        guard let content = entry.content else { return AttributedString() }
        if !entry.isPreparingInline {
            entry.isPreparingInline = true
            let format = Task.detached(priority: .userInitiated) { content.inlinePreview() }
            Task { entry.inline = await format.value }
        }
        return AttributedString()
    }
}

/// The blocks a body found read already, kept so it does not go empty when the shared cache lets go of them.
/// Not observed: nothing is redrawn for it.
@MainActor
private final class CachedText {
    private var held: (key: String, blocks: [RichBlock])?

    func blocks(key: String) -> [RichBlock]? {
        if let held, held.key == key { return held.blocks }
        guard let blocks = RichTextCache.cachedBlocks(key: key) else { return nil }
        held = (key, blocks)
        return blocks
    }
}

/// A body of course text: one selectable, read-only text view, so ⌘A, a drag and Copy cover every
/// paragraph, list and heading in it. Links open through the app's own link handling.
struct RichTextView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    private enum Content {
        case html(String)
        case blocks([RichBlock])
    }

    private let content: Content
    private var courseID: Int?
    private var mediaBase: URL?
    private var mediaWebsite: URL?
    private var openSiteViewer: (() -> Void)?
    private var refreshSignedLink: ((String) async -> String?)?
    @State private var parsed: (key: String, blocks: [RichBlock])?
    @State private var cached = CachedText()
    @State private var linkRefreshFailed = false
    var tone: RichTextTone = .page
    var hugsWidth = false

    init(html: String, tone: RichTextTone = .page, hugsWidth: Bool = false,
         mediaBase: URL? = nil, mediaWebsite: URL? = nil, openSiteViewer: (() -> Void)? = nil,
         refreshSignedLink: ((String) async -> String?)? = nil) {
        content = .html(html)
        self.tone = tone
        self.hugsWidth = hugsWidth
        self.mediaBase = mediaBase
        self.mediaWebsite = mediaWebsite
        self.openSiteViewer = openSiteViewer
        self.refreshSignedLink = refreshSignedLink
    }

    init(blocks: [RichBlock], tone: RichTextTone = .page, courseID: Int? = nil) {
        content = .blocks(blocks)
        self.tone = tone
        self.courseID = courseID
    }

    var body: some View {
        switch content {
        case .blocks(let blocks):
            rendered(blocks)
        case .html(let html):
            let key = RichTextCache.key(for: html)
            let read = parsed?.key == key ? parsed?.blocks : cached.blocks(key: key)
            rendered(read ?? [])
                // Nothing is loaded, and nothing redrawn, for a text that is read already: a list builds many of these.
                .task(id: read == nil ? key : nil) {
                    guard read == nil else { return }
                    let blocks = await RichTextCache.loadBlocks(html, key: key)
                    guard !Task.isCancelled else { return }
                    parsed = (key, blocks)
                }
        }
    }

    @ViewBuilder private func rendered(_ blocks: [RichBlock]) -> some View {
        CourseRichTextBody(blocks: blocks, tone: tone, hugsWidth: hugsWidth, site: model.site?.baseURL,
                           mediaBase: mediaBase, mediaWebsite: mediaWebsite, openSiteViewer: openSiteViewer,
                           refreshSignedLink: refreshSignedLink, open: openLink)
        if linkRefreshFailed {
            ErrorLine("The link couldn’t be refreshed.")
        }
    }

    private func openLink(_ link: String) {
        linkRefreshFailed = false
        if let refreshSignedLink, ContentBlock.hasSignedLink(link) {
            let selection = model.selection
            let session = CollectionSession(model)
            Task {
                let refreshed = await refreshSignedLink(link)
                guard session.isCurrent(model), model.selection == selection else { return }
                if let refreshed {
                    openResolvedLink(refreshed)
                } else {
                    linkRefreshFailed = true
                }
            }
        } else {
            openResolvedLink(link)
        }
    }

    private func openResolvedLink(_ link: String) {
        if let url = resolve(link), !navigation.openSiteLink(url, courseId: courseID) { NSWorkspace.shared.open(url) }
    }

    private func resolve(_ link: String) -> URL? {
        if link.lowercased().hasPrefix("mailto:") { return URL(string: link) }
        if let mediaBase, let url = URL(string: link, relativeTo: mediaBase)?.absoluteURL,
           url.scheme == "https" || url.scheme == "http" { return url }
        return model.absoluteURL(link)
    }
}

// MARK: - Shared rows

/// Whether this site lets the signed-in person read the gradebook. Learned from one quiet read per
/// launch; a refusal (403 or 404) hides the Grades tab and is never shown as an error.
@MainActor
@Observable
final class GradesAvailability {
    static let shared = GradesAvailability()

    /// Keyed by person and course, so one account's answer never applies to another.
    private var known: [String: Bool] = [:]
    private var probing: Set<String> = []

    func isAvailable(courseId: Int, model: AppModel) -> Bool {
        guard let key = Self.key(courseId, model) else { return false }
        return known[key] == true
    }

    func probe(courseId: Int, using model: AppModel) async {
        guard ParityGate.grades, let key = Self.key(courseId, model), known[key] == nil, !probing.contains(key) else { return }
        let session = CollectionSession(model)
        probing.insert(key)
        defer { probing.remove(key) }
        do {
            let record = try await model.fetch(key: "grades-probe-\(courseId)") { try await $0.assessmentRecord(courseId: courseId) }
            guard session.isCurrent(model) else { return }
            known[key] = !((record.items ?? []).isEmpty && (record.finalItems ?? []).isEmpty)
        } catch APIError.forbidden, APIError.notFound {
            guard session.isCurrent(model) else { return }
            known[key] = false
        } catch {
            // Offline or a passing failure: try again on the next visit.
        }
    }

    private static func key(_ courseId: Int, _ model: AppModel) -> String? {
        model.accountKey.map { "\($0)-\(courseId)" }
    }
}
