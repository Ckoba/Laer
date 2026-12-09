import AVKit
import LaerCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct CourseMediaView: View {
    @Environment(AppModel.self) private var model
    let media: CourseMedia
    let website: URL?
    var title: String? = nil
    var openSiteViewer: (() -> Void)? = nil
    var refreshSignedLink: ((String) async -> String?)? = nil

    private enum Playback {
        case local(PlayableMedia, CourseMedia.Kind)
        case provider(URL)
    }

    @State private var requested = false
    @State private var playback: Playback?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            if media == .unavailable {
                fallback("Laer can’t play this type of embedded media.")
            } else if failed {
                fallback("Laer couldn’t load or play this media.")
            } else if requested {
                switch playback {
                case .local(let file, let kind):
                    LocalMediaPlayer(url: file.url, autoplay: true) { failed = true }
                        .frame(height: kind == .audio ? 80 : 300)
                case .provider(let url):
                    ProviderPlayer(url: url) { failed = true }
                        .aspectRatio(16.0 / 9, contentMode: .fit)
                case nil:
                    ProgressView("Loading media…")
                }
            } else {
                TextButton(label, role: .primary) { requested = true }
                    .accessibilityIdentifier("course-media.play")
            }
        }
        .frame(maxWidth: Size.readingMax, alignment: .leading)
        .task(id: requested) {
            guard requested else { return }
            let account = CollectionSession(model)
            let result = await acquirePlayback(account: account)
            guard Self.canPublish(cancelled: Task.isCancelled, current: account.isCurrent(model)) else { return }
            playback = result
            failed = result == nil
        }
        .onDisappear {
            requested = false
            playback = nil
            failed = false
        }
    }

    /// A load cancelled by scrolling away must not leave a failure behind for the next appearance.
    static func canPublish(cancelled: Bool, current: Bool) -> Bool { !cancelled && current }

    private func acquirePlayback(account: CollectionSession) async -> Playback? {
        switch media {
        case .file(let sources, let kind):
            var available: [URL] = []
            for source in sources {
                if let url = await resolve(source) { available.append(url) }
                guard account.isCurrent(model) else { return nil }
            }
            guard let file = await PlayableMedia.acquire(sources: available, kind: kind, using: model) else { return nil }
            return .local(file, kind)
        case .provider(let source):
            guard let url = await resolve(source), CourseMedia.providerAllows(url) else { return nil }
            return .provider(url)
        case .unavailable:
            return nil
        }
    }

    private func resolve(_ url: URL) async -> URL? {
        let link = url.absoluteString
        if let refreshSignedLink, ContentBlock.hasSignedLink(link) {
            guard let renewed = await refreshSignedLink(link) else { return nil }
            return URL(string: renewed)
        }
        return ContentBlock.isRedactedLink(link) ? nil : url
    }

    private var label: String {
        if let title, !title.isEmpty { return String(localized: "Play \(title)") }
        if case .file(_, .audio) = media { return String(localized: "Play audio") }
        return String(localized: "Play video")
    }

    private func fallback(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            EmptyLine(reason)
            if let openSiteViewer {
                TextButton("Open the site view in Laer", role: .primary, action: openSiteViewer)
            } else if let website {
                TextButton("Open on the website", role: .primary) { NSWorkspace.shared.open(website) }
            }
        }
    }
}

/// AVKit plays local files, so it never receives website cookies or signed URLs.
struct LocalMediaPlayer: View {
    let url: URL
    var autoplay = false
    var active = true
    let onFailure: () -> Void
    @State private var player: AVPlayer?
    @State private var status: NSKeyValueObservation?

    var body: some View {
        NativeVideoPlayer(player: player)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("course-media.player")
            .task(id: url) {
                let item = AVPlayerItem(asset: Self.fileAsset(url))
                let player = AVPlayer(playerItem: item)
                status = item.observe(\.status) { item, _ in
                    guard item.status == .failed else { return }
                    Task { @MainActor in
                        if self.player?.currentItem === item { onFailure() }
                    }
                }
                self.player = player
                if autoplay { player.play() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) { notification in
                if let item = notification.object as? AVPlayerItem, player?.currentItem === item { onFailure() }
            }
            .onChange(of: active) { if !active { player?.pause() } }
            .onDisappear {
                status = nil
                player?.pause()
                player = nil
            }
    }

    nonisolated static func fileAsset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)])
    }
}

/// Uses AVKit's AppKit view on macOS, where SwiftUI's VideoPlayer can fail to initialize.
private struct NativeVideoPlayer: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

final class PlayableMedia {
    let url: URL

    init(url: URL) { self.url = url }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    @MainActor
    static func acquire(sources: [URL], kind: CourseMedia.Kind, using model: AppModel) async -> PlayableMedia? {
        guard let files = model.hostedFiles() else { return nil }
        return await acquire(sources: sources, kind: kind, with: files)
    }

    /// The first source that arrives as a playable file of `kind`, staged in its own folder.
    @MainActor
    static func acquire(sources: [URL], kind: CourseMedia.Kind, with files: HostedFiles) async -> PlayableMedia? {
        let staging = FileManager.default.temporaryDirectory.appending(path: FileAcquirer.playbackStagingDirectoryName)
        for source in sources {
            guard files.isCurrent() else { return nil }
            do {
                let directory = staging.appending(path: UUID().uuidString)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var playable: PlayableMedia?
                defer { if playable == nil { try? FileManager.default.removeItem(at: directory) } }

                guard let staged = try await files.stage(source, stagingIn: directory), files.isCurrent() else { continue }
                playable = try await check(staged, source: source, kind: kind)
                guard files.isCurrent() else { return nil }
                if let playable { return playable }
            } catch is CancellationError {
                return nil
            } catch {
                continue
            }
        }
        return nil
    }

    private static func check(_ staged: FileAcquirer.Staged, source: URL, kind: CourseMedia.Kind) async throws -> PlayableMedia? {
        let type = staged.contentType?.split(separator: ";").first.map(String.init) ?? ""
        let responseExtension = UTType(mimeType: type)?.preferredFilenameExtension
        let nameExtension = (staged.suggestedName as NSString?)?.pathExtension
        let extensions = [responseExtension, nameExtension, source.pathExtension]
        let fileExtension = extensions.compactMap { $0 }.first { CourseMedia.fileKind(extension: $0) == kind }
        let url = staged.file.appendingPathExtension(fileExtension ?? (kind == .video ? "mp4" : "m4a"))
        try FileManager.default.moveItem(at: staged.file, to: url)
        let asset = LocalMediaPlayer.fileAsset(url)
        let track: AVMediaType = kind == .video ? .video : .audio
        guard try await asset.load(.isPlayable), try await !asset.loadTracks(withMediaType: track).isEmpty else { return nil }
        return PlayableMedia(url: url)
    }
}

private struct ProviderPlayer: NSViewRepresentable {
    let url: URL
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(url: url, onFailure: onFailure) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        var request = URLRequest(url: url)
        if let bundleID = Bundle.main.bundleIdentifier?.lowercased() {
            request.setValue("https://\(bundleID)/", forHTTPHeaderField: "Referer")
        }
        view.load(request)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.navigationDelegate = nil
        view.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let url: URL
        let onFailure: () -> Void

        init(url: URL, onFailure: @escaping () -> Void) {
            self.url = url
            self.onFailure = onFailure
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let frame = action.targetFrame, let target = action.request.url else { return .cancel }
            if CourseMedia.providerAllows(target), ItslearningHosts.sameOrigin(target, url), target.path == url.path {
                return .allow
            }
            if frame.isMainFrame, action.navigationType == .other { onFailure() }
            return .cancel
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard let http = response.response as? HTTPURLResponse, let target = http.url,
                  CourseMedia.providerAllows(target), ItslearningHosts.sameOrigin(target, url), target.path == url.path,
                  (200..<300).contains(http.statusCode), response.canShowMIMEType else {
                if response.isForMainFrame { onFailure() }
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { onFailure() }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { onFailure() }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFailure() }
    }
}
