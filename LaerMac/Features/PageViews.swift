import LaerCore
import SwiftUI

/// A course's participants, grouped by role.
struct ParticipantsView: View {
    @Environment(AppModel.self) private var model
    @State private var loader: CollectionLoader<Participant>

    init(course: Course) {
        let courseId = course.courseId
        _loader = State(initialValue: CollectionLoader(.participants(courseId: courseId)))
    }

    var body: some View {
        PageScroll {
            FreshnessLine(state: loader.state)
            if loader.records.isEmpty {
                EmptyState(state: loader.state, empty: "No participants")
            }
            ForEach(groups, id: \.role) { group in
                Text(group.role)
                    .font(Type.t12)
                    .foregroundStyle(Color.textMuted)
                    .padding(.top, Space.s16)
                    .accessibilityAddTraits(.isHeader)
                ForEach(group.people) { person in
                    Text(person.fullName ?? "Unknown name")
                        .font(Type.t13)
                        .foregroundStyle(Color.text)
                        .lineLimit(1)
                        .plainRow()
                }
            }
        }
        .task { await loader.load(using: model) }
        .courseRefresh { await loader.refresh(using: model) }
    }

    private var groups: [(role: String, people: [Participant])] {
        let grouped = Dictionary(grouping: loader.records) { $0.role.flatMap { $0.isEmpty ? nil : $0 } ?? "Other" }
        return grouped.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { role in
            (role, grouped[role]!.sorted { ($0.fullName ?? "").localizedStandardCompare($1.fullName ?? "") == .orderedAscending })
        }
    }
}

/// A material rendered natively from its content blocks. Shown in place of the materials list.
struct PageReaderView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.courseTabActive) private var courseTabActive
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = HomeInterface.newIsDefault
    let resource: Resource
    let onClose: () -> Void
    @State private var loader: CollectionLoader<PageContent>
    @State private var activity: ActivityRead?
    @State private var triedActivity = false
    @State private var showSite = false
    @State private var finishedFirstLoad = false
    @State private var find: PageTextFind
    @State private var findFocusRequest = 0

    init(resource: Resource, find: PageTextFind = PageTextFind(), onClose: @escaping () -> Void) {
        self.resource = resource
        self.onClose = onClose
        _find = State(initialValue: find)
        _loader = State(initialValue: CollectionLoader(.page(for: resource)))
    }

    /// Natively, in the Site view or on the website: decided by `ReaderRoute`.
    private var route: ReaderRoute { ReaderRoute(resource: resource, site: model.site?.baseURL) }

    var body: some View {
        let route = self.route
        let progress = ReaderRoute.Progress(
            siteViewRequested: showSite, hasActivity: activity != nil, triedActivity: triedActivity,
            hasPage: !loader.records.isEmpty, pageError: loader.lastError as? APIError
        )
        let content = route.content(progress)
        let openSiteViewer = usesNewUI ? nil : route.siteView.map { _ in { showSite = true } }
        let title = loader.records.first?.title ?? resource.title
        let headerID = "material.page.header"
        Group {
            if usesNewUI {
                let fallback = websiteFallback(for: content)
                let host = fallback?.host()
                let canFind = content == .page || content == .activity
                NewMaterialReader(title: title, headingID: headerID, website: fallback ?? route.website,
                                  websiteOnly: fallback != nil,
                                  websiteHost: host == model.site?.baseURL.host() ? nil : host,
                                  showsFind: canFind && find.isOpen, onBack: onClose) {
                    taskLine
                    pageContent(content, website: route.website, openSiteViewer: openSiteViewer)
                }
                .environment(\.pageTextFind, canFind ? find : nil)
                .overlay(alignment: .top) {
                    if canFind, find.isOpen {
                        ReaderFindBar(query: find.query, countText: find.countText, canStep: find.matchCount > 0,
                                      focusRequest: findFocusRequest, search: find.search, step: find.step, close: find.close)
                            .frame(maxWidth: Size.readingMax, alignment: .trailing)
                            .padding(.horizontal, NewUITokens.inset)
                            .padding(.top, ReaderChrome.findTop)
                    }
                }
                .findPane(.page)
                .pageFindActions(
                    available: canFind && courseTabActive && !model.viewerIsFull, canStep: find.matchCount > 0,
                    open: {
                        find.open()
                        findFocusRequest += 1
                    }, step: find.step
                )
                .onChange(of: canFind) { _, available in
                    if !available { find.close() }
                }
            } else {
                PageScroll {
                    // Above the title so the title and body keep one leading edge.
                    IconButton(Symbol.back, label: "Back", action: onClose)
                        .padding(.leading, -Space.s6)
                        .padding(.bottom, Space.s4)
                    PageHeader(title: title) {
                        if let website = route.website {
                            IconButton(Symbol.open, label: "Open on the website") { NSWorkspace.shared.open(website) }
                        }
                    }
                    .accessibilityIdentifier(headerID)
                    taskLine
                    pageContent(content, website: route.website, openSiteViewer: openSiteViewer)
                }
            }
        }
        .task(id: resource) {
            await load()
            if !Task.isCancelled { finishedFirstLoad = true }
        }
        .courseRefresh { await load(refresh: true) }
        .onExitCommand {
            if usesNewUI, find.isOpen { find.close() }
            else { onClose() }
        }
    }

    /// A task opened from its course's Resources says when it is due and that it is done, as from Assignments.
    @ViewBuilder private var taskLine: some View {
        if let task = model.tasks.first(where: { $0.elementId == resource.elementId }) {
            let due = StudyDates.usable(task.deadline).map { String(localized: "Due \(StudyDates.relative($0))") }
            let status = task.isFinished ? StudyDates.statusText(task.status) : nil
            let facts = [due, status].compactMap { $0 }
            if !facts.isEmpty {
                Text(facts.joined(separator: " · "))
                    .font(Type.t12)
                    .monospacedDigit()
                    .foregroundStyle(Color.textMuted)
                    .accessibilityIdentifier("material.page.task")
            }
        }
    }

    private func websiteFallback(for content: ReaderRoute.Content) -> URL? {
        switch content {
        case .website(let url), .siteView(let url): url
        case .activity, .page, .loading, .status: nil
        }
    }

    @ViewBuilder private func pageContent(_ content: ReaderRoute.Content, website: URL?, openSiteViewer: (() -> Void)?) -> some View {
        switch content {
        case .siteView(let target):
            SiteMaterialViewer(target: target, resourceID: resource.id)
        case .activity:
            if let activity {
                RichTextView(html: activity.html, tone: usesNewUI ? .reader : .page,
                             mediaBase: activity.url, mediaWebsite: website, openSiteViewer: openSiteViewer)
                    .frame(maxWidth: Size.readingMax, alignment: .leading)
            }
        case .page:
            if let page = loader.records.first {
                FreshnessLine(state: loader.state)
                let blocks = page.orderedBlocks
                if blocks.isEmpty {
                    EmptyLine("This page is empty")
                }
                ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                    ContentBlockView(block: block, page: resource, pageURL: website,
                                     openSiteViewer: openSiteViewer, usesNewUI: usesNewUI)
                        .environment(\.pageTextOrder, [index])
                }
            }
        case .loading:
            Spinner()
        case .website(let url):
            VStack(alignment: .leading, spacing: Space.s8) {
                EmptyLine("This item needs an external website to open.")
                TextButton("Open on the website", role: .primary) { NSWorkspace.shared.open(url) }
            }
            .padding(.vertical, Space.s8)
        case .status:
            if usesNewUI, !finishedFirstLoad, loader.state.lastSuccess == nil, loader.state.phase == .idle {
                Spinner()
            } else {
                EmptyState(state: loader.state, empty: "This page is empty")
            }
        }
    }

    private func load(refresh: Bool = false) async {
        let route = self.route
        if route.readsActivity {
            let account = CollectionSession(model)
            let result = await ActivityRead.load(resource, using: model)
            guard account.isCurrent(model) else { return }
            if let result {
                activity = result
                if route.opensSiteViewFirst(activityHTML: result.html, base: result.url) {
                    showSite = true
                }
            }
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "LaerProbeCustomActivity"), let session = model.webSession {
                await RouteProbe(session: session).runCustomActivity(resource, using: model)
            }
            #endif
            guard account.isCurrent(model) else { return }
            if activity == nil { await loadPage(refresh: refresh) }
            triedActivity = true
        } else {
            await loadPage(refresh: refresh)
        }
    }

    private func loadPage(refresh: Bool) async {
        if refresh {
            await loader.refresh(using: model)
        } else {
            // A saved copy can reopen downloads immediately. A fresh read supplies expiring links
            // for files that still need to be fetched.
            await loader.load(using: model) { pages in
                pages.contains { page in
                    page.contentBlocks?.contains {
                        $0.needsFreshHTML || $0.files?.contains(where: \.needsFreshURL) == true
                    } == true
                }
            }
        }
    }
}

private struct ContentBlockView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageTextOrder) private var pageTextOrder
    let block: ContentBlock
    let page: Resource
    /// Where the page lives, for a file Laer can't fetch itself.
    let pageURL: URL?
    let openSiteViewer: (() -> Void)?
    let usesNewUI: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            if let title = block.title, !title.isEmpty {
                if usesNewUI {
                    RichTextBody(blocks: [.heading(level: 2, runs: [RichRun(text: title)])],
                                 tone: .reader, hugsWidth: false, open: { _ in })
                        .environment(\.pageTextOrder, pageTextOrder + [0])
                        .accessibilityAddTraits(.isHeader)
                } else {
                    Text(title).font(Type.t15).foregroundStyle(Color.text).accessibilityAddTraits(.isHeader)
                }
            }
            if let html = block.html, !html.isEmpty {
                RichTextView(html: html, tone: usesNewUI ? .reader : .page,
                             mediaBase: pageURL, mediaWebsite: pageURL, openSiteViewer: openSiteViewer,
                             refreshSignedLink: { link in
                                 await model.freshPageLink(link, resource: page, blockId: block.id,
                                                           base: pageURL ?? model.site?.baseURL)
                             })
                    .frame(maxWidth: Size.readingMax, alignment: .leading)
                    .environment(\.pageTextOrder, pageTextOrder + [1])
            }
            ForEach(Array((block.files ?? []).enumerated()), id: \.offset) { _, file in
                if let site = model.site?.baseURL, let source = file.url,
                   let kind = CourseMedia.fileKind(extension: (file.name as NSString?)?.pathExtension ?? "", mimeType: file.mimeType) {
                    CourseMediaView(media: CourseMedia.direct(sources: [source], kind: kind, base: pageURL ?? site, site: site),
                                    website: pageURL, title: file.name, openSiteViewer: openSiteViewer)
                        .id(file)
                } else {
                    fileRow(file)
                }
            }
        }
        .padding(.vertical, usesNewUI ? 0 : Space.s8)
    }

    /// A file opens in the reader; one Laer can't fetch opens on the website, with the arrow that says so.
    @ViewBuilder private func fileRow(_ file: ContentFile) -> some View {
        let key = AppModel.contentFileKey(file, blockId: block.id)
        let state = model.downloadStates[key]
        let inLaer = model.canOpenContentFile(file, blockId: block.id) && state != .websiteOnly
        let website = model.absoluteURL(file.url) ?? pageURL
        let open: () -> Void = {
            if inLaer {
                Task { await model.openContentFile(file, blockId: block.id) }
            } else if let website {
                NSWorkspace.shared.open(website)
            }
        }
        if usesNewUI {
            let failure: String? = if case .failed(let message) = state { message } else { nil }
            NewMaterialFileRow(name: file.name ?? "File", size: file.size, saved: model.savedAssets[key] != nil,
                               websiteOnly: !inLaer && website != nil, downloading: state == .downloading,
                               failure: failure, action: open)
                .disabled(!inLaer && website == nil)
        } else {
            classicFileRow(file, state: state, inLaer: inLaer, website: website, open: open)
        }
    }

    private func classicFileRow(
        _ file: ContentFile, state: AppModel.DownloadState?, inLaer: Bool, website: URL?, open: @escaping () -> Void
    ) -> some View {
        RowButton(action: open) {
            HStack(spacing: Space.s8) {
                Image(systemName: Symbol.file(extension: ((file.name ?? "") as NSString).pathExtension))
                    .font(.system(size: 13, weight: .regular))
                    .frame(width: Size.icon)
                    .foregroundStyle(Color.textMuted)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(file.name ?? "File")
                        .font(Type.t13)
                        .foregroundStyle(Color.text)
                        .lineLimit(1)
                    if case .failed(let message) = state {
                        ErrorLine(message)
                    }
                }
                if let size = file.size {
                    Text(size.formatted(.byteCount(style: .file)))
                        .font(Type.t11)
                        .foregroundStyle(Color.textMuted)
                        .monospacedDigit()
                }
                Spacer(minLength: Space.s8)
                if state == .downloading {
                    Spinner()
                } else if !inLaer, website != nil {
                    WebsiteMark()
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(!inLaer && website == nil)
        // The row's own inset is cancelled, so the file starts on the title's and body's edge.
        .padding(.horizontal, -Space.s8)
    }
}
