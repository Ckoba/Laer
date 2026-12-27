import LaerCore
import SwiftUI

/// The Resources tab: the course's folders as a Finder-style outline. A folder opens in place under a
/// leading chevron; its files sit one icon column further in. Everything the site lists is shown; the
/// person can hide any top-level item, kept on this Mac, and bring them back from the end of the list.
/// Search filters in place and opens the folders that hold matches, and skips hidden items.
struct NewCourseResourcesView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var keyboardNavigation: Bool
    private let keyboardAccess: () -> Bool
    /// Open until the person has opened or closed one themselves.
    private let initiallyOpen: Set<String>
    @State private var searchOverrides: [String: Bool] = [:]
    /// The walk through the folders a search has not read yet, while one runs. Only the walk that set it clears it.
    @State private var searchRead: UUID?
    /// The folders this search has asked for, so one that cannot be read is asked for once; Retry is for the rest.
    @State private var searchedFolders: Set<Int> = []
    @State private var optionsHeight: CGFloat = 0
    @State private var revealsHidden = false
    @State private var sort: NewCourseResourceSort
    @State private var descending = false
    @State private var filter: NewCourseResourceFilter
    /// The saved files still on disk, found when the list of saved files or the choice that uses it changes.
    @State private var savedKeys: Set<String> = []
    @State private var readingCachedFolders = false
    /// The folder whose menu asked to save it.
    @State private var savingFolder: OfflineFileScope?
    @AppStorage private var hiddenStored: String
    @FocusState private var focusedRow: String?
    @State private var cursor = NewCourseListCursor(topInset: NewCourseHead.band + NewCourseHead.fade)

    let course: Course
    let query: String
    let width: CGFloat
    let endSearch: () -> Void

    init(
        course: Course, account: String?, query: String, width: CGFloat, openFolders: Set<String> = [],
        sort: NewCourseResourceSort = .courseOrder, filter: NewCourseResourceFilter = .all,
        keyboardAccess: @escaping () -> Bool = { NSApp.isFullKeyboardAccessEnabled }, endSearch: @escaping () -> Void = {}
    ) {
        self.keyboardAccess = keyboardAccess
        _keyboardNavigation = State(initialValue: keyboardAccess())
        self.endSearch = endSearch
        _sort = State(initialValue: sort)
        _filter = State(initialValue: filter)
        self.course = course
        self.query = query
        self.width = width
        initiallyOpen = openFolders
        _hiddenStored = AppStorage(wrappedValue: "", CoursePreference.hiddenResources.key(courseId: course.courseId, account: account))
    }

    /// One chevron column: 16 pt chevron slot + 4 pt gap so root chevrons align cleanly on the course
    /// name's leading edge (`Space.pageEdge`) while row hover fills bleed `Space.rowInset` to the box line.
    static let chevronSlot: CGFloat = 16
    static let iconColumn: CGFloat = chevronSlot + Space.s4
    static let levelIndent: CGFloat = 20

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
    /// Kept with the window, not this view, which goes with its course.
    private var open: Set<String> {
        get { navigation.openResourceFolders[course.courseId] ?? initiallyOpen }
        nonmutating set { navigation.openResourceFolders[course.courseId] = newValue }
    }
    private var rootKey: String { AppModel.folderKey(courseId: course.courseId, folderId: nil) }
    private var searching: Bool { !NewCourseText.words(query).isEmpty }
    private var filtering: Bool { searching || filter != .all }
    /// What the saved-file set depends on, read without touching the disk: nil when nothing uses it.
    private var savedCandidates: Set<String>? {
        guard sort == .savedFirst || filter == .saved else { return nil }
        return Set(model.savedAssets.values.map(\.id))
    }

    private func scanSaved() {
        guard savedCandidates != nil, let store = model.downloads else { savedKeys = []; return }
        NewCourseRenders.note(.savedScan)
        savedKeys = Set(store.copiesOnDisk(Array(model.savedAssets.values)).map(\.id))
    }

    private var hidden: Set<String> { NewCourseHiddenResources.decode(hiddenStored) }

    /// Every folder's listing that has been read, by the folder's id, walking down from the top. Hidden
    /// top-level folders are left out unless they are shown, so search never reads inside them.
    private func listings(
        hidden: Set<String>
    ) -> (root: [Resource], children: [String: [Resource]], folders: [String: Resource]) {
        let root = model.resources[rootKey] ?? []
        var children: [String: [Resource]] = [:]
        var folders: [String: Resource] = [:]
        var queue = root.filter { $0.isFolder && !hidden.contains($0.id) }
        while let folder = queue.popLast() {
            guard folders[folder.id] == nil else { continue }
            folders[folder.id] = folder
            let key = AppModel.folderKey(courseId: course.courseId, folderId: folder.elementId)
            if let items = model.resources[key] {
                children[folder.id] = items
                queue.append(contentsOf: items.filter(\.isFolder))
            }
        }
        return (root, children, folders)
    }

    var body: some View {
        let hidden = hidden
        let showsHidden = revealsHidden && !filtering
        let known = listings(hidden: showsHidden ? [] : hidden)
        let rows = NewCourseOutline.rows(
            root: known.root, children: known.children, open: open, query: query, searchOverrides: searchOverrides,
            hidden: hidden, revealHidden: showsHidden, sort: sort, descending: descending, filter: filter, saved: savedKeys
        )
        let hiddenCount = NewCourseOutline.hiddenCount(root: known.root, hidden: hidden)
        let unread = filtering ? known.folders.values.filter { failedListing(of: $0) != nil } : []
        let state = model.resourcesState[rootKey] ?? CollectionState()
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    resourceOptions
                        // Nothing was ever read, so there is no listing to sort, filter or save: Retry is the one action.
                        .disabled(known.root.isEmpty && state.lastSuccess == nil && { if case .failed = state.phase { true } else { false } }())
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { optionsHeight = $0 }
                    if rows.isEmpty {
                        // Where every course tab puts its state: lifted past the options row and the narrower top
                        // margin, and out of the rows' bleed. An offset, so nothing around it moves.
                        emptyState(state: state, hasRoot: !known.root.isEmpty)
                            .offset(x: stateShift, y: NewCourseHead.fade - Space.s4 - optionsHeight)
                    }
                    ForEach(rows) { row in
                        outlineRow(row, folders: known.folders)
                            .transition(.opacity)
                    }
                    if !unread.isEmpty { unreadFolders(unread) }
                    if hiddenCount > 0, !filtering {
                        hiddenControl(count: hiddenCount)
                    }
                }
                .padding(.leading, max(NewCourseMetrics.edge(for: width) - Space.rowInset, 0))
                .padding(.trailing, NewCourseMetrics.trailingInset(for: width))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, Space.s48)
            }
            .contentMargins(.top, NewCourseHead.band + Space.s4, for: .scrollContent)
            .modifier(NewCourseFileListKeys(
                cursor: cursor, label: "Resources", items: { Self.items(rows) }, start: { $0.first?.id },
                // A lazy list draws a row only near the window, so one just past its edge is brought there first.
                approach: { item in NewHomeInput.animate(nil) { proxy.scrollTo(item.id) } },
                open: { item, openURL in
                    guard let row = rows.first(where: { $0.id == item.id }), let resource = row.resource else { return }
                    if case .folder(let isOpen) = row.kind {
                        toggle(resource, isOpen: isOpen)
                    } else {
                        NewCourseFile(resource: resource).open(
                            courseId: course.courseId, plan: nil, navigation: navigation, openURL: openURL
                        )
                    }
                }
            ))
            .task(id: navigation.folder(for: course.courseId).opening) {
                let place = navigation.folder(for: course.courseId)
                guard place.opening != nil, let folder = place.path.last else { return }
                await reveal(folder.elementId, opening: place.opening, proxy: proxy)
            }
        }
        // Control-F7 can change keyboard navigation without Laer ever resigning active.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUpdateNotification)) { _ in
            let enabled = keyboardAccess()
            if keyboardNavigation != enabled { keyboardNavigation = enabled }
        }
        .onChange(of: query) { searchOverrides = [:] }
        // With nothing left to show, the next item hidden goes away as the first did.
        .onChange(of: hiddenCount) { if hiddenCount == 0 { revealsHidden = false } }
        .onChange(of: savedCandidates, initial: true) { scanSaved() }
        .onChange(of: model.downloads.map(ObjectIdentifier.init)) { scanSaved() }
        .onChange(of: filter) { searchOverrides = [:] }
        .task(id: CacheReadKey(filter: filter, root: known.root, hidden: hidden)) {
            guard filter != .all else { return }
            await readCachedFolders(root: known.root, hidden: hidden)
        }
        .task { await model.loadFolder(courseId: course.courseId, folderId: nil) }
        .task(id: model.downloads.map(ObjectIdentifier.init)) {
            await model.offlineFileSaves.restore(courseId: course.courseId, using: model)
        }
        .task(id: OpenKey(
            open: searching ? [] : open.sorted(), known: searching ? 0 : known.folders.count, searching: searching,
            // Stays set until the walk is over: a folder that arrives must not start it again and cancel the next read.
            hasUnread: searching && (searchRead != nil || nextUnreadFolder(in: known) != nil)
        )) {
            if searching {
                await readFoldersForSearch()
            } else {
                searchRead = nil
                searchedFolders = []
                await readOpenFolders(known.folders)
            }
        }
        .onChange(of: model.staleChecks) {
            Task {
                await model.loadFolder(courseId: course.courseId, folderId: nil)
                if searching { searchedFolders = [] } else { await readOpenFolders(known.folders) }
            }
        }
        .courseRefresh { [courseId = course.courseId, open] in
            // The open ones, and any whose last read failed, hidden or not: the refresh button says so until it is read.
            let due = listings(hidden: []).folders.filter { id, folder in
                if open.contains(id) { return true }
                let state = model.resourcesState[AppModel.folderKey(courseId: courseId, folderId: folder.elementId)]
                if case .failed = state?.phase { return true }
                return false
            }
            await model.refreshFolder(courseId: courseId, folderId: nil)
            await refresh(Array(due.values))
        }
        .accessibilityIdentifier("course.resources")
    }

    /// How far right the rows' column (which starts a row inset early) must move a centred state to centre it
    /// in the other tabs' column, which has the same trailing edge: half the difference of their leading edges.
    private var stateShift: CGFloat {
        let edge = NewCourseMetrics.edge(for: width)
        return (edge - max(edge - Space.rowInset, 0)) / 2
    }

    /// The rows the arrow keys stop at: not the lines that say a folder is empty or still loading.
    static func items(_ rows: [NewCourseOutlineRow]) -> [NewCourseListItem] {
        rows.compactMap { row in
            switch row.kind {
            case .folder(let isOpen): NewCourseListItem(id: row.id, depth: row.depth, kind: .folder(isOpen: isOpen))
            case .file: NewCourseListItem(id: row.id, depth: row.depth)
            case .empty, .loading: nil
            }
        }
    }

    private var resourceOptions: some View {
        HStack(spacing: Space.s12) {
            Menu {
                // Flat: the choices show at once, never behind a submenu (owner, 9 Dec 2026).
                Picker("Sort", selection: $sort) {
                    ForEach(NewCourseResourceSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                Picker("Direction", selection: $descending) {
                    Text("Ascending").tag(false)
                    Text("Descending").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                optionsLabel(sort.title, symbol: Symbol.sort)
            }
            .help("Sort resources")
            .accessibilityLabel("Sort resources")
            .accessibilityValue(sort.title)
            Menu {
                Picker("Kind", selection: $filter) {
                    ForEach(NewCourseResourceFilter.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                optionsLabel(filter.title, symbol: Symbol.filter)
            }
            .help("Filter resources by kind")
            .accessibilityLabel("Filter resources by kind")
            .accessibilityValue(filter.title)
            Spacer(minLength: Space.s4)
            OfflineFilesControl(scope: .init(courseId: course.courseId))
                .tint(tokens.text)
        }
        .menuStyle(.borderlessButton)
        // A borderless menu takes the accent by default: these are the page's least important controls.
        .tint(tokens.muted)
        .font(NewUITokens.font(.control, .medium))
        .frame(minHeight: Size.control)
        .padding(.leading, Space.rowInset)
        // Save course carries its own inset: its words end where the head's ⋯ does.
        .padding(.trailing, Space.s2)
        .padding(.bottom, Space.s4)
    }

    @ViewBuilder private func optionsLabel(_ title: String, symbol: String) -> some View {
        if width < 400 {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
        } else {
            Label(title, systemImage: symbol)
        }
    }

    private struct CacheReadKey: Equatable {
        let filter: NewCourseResourceFilter
        let root: [Resource]
        let hidden: Set<String>
    }

    /// The kind menu can use closed folders' cached listings without reading the server.
    private func readCachedFolders(root: [Resource], hidden: Set<String>) async {
        readingCachedFolders = true
        defer { readingCachedFolders = false }
        func isShown(_ folder: Resource) -> Bool { !hidden.contains(folder.id) }
        await model.restoreListings(
            courseId: course.courseId, from: root.filter { $0.isFolder && isShown($0) }.map(\.elementId), isWanted: isShown
        )
    }

    private func refresh(_ folders: [Resource]) async {
        for id in Set(folders.map(\.elementId)).sorted() { await model.refreshFolder(courseId: course.courseId, folderId: id) }
    }

    private struct OpenKey: Equatable {
        var open: [String]
        var known: Int
        var searching: Bool
        /// A search typed before the course's list arrived starts once there are folders to look in.
        var hasUnread: Bool
    }

    /// Opens a folder reached from search or a plan where it sits, with the folders around it, and brings it into view.
    private func reveal(_ folder: Int, opening: UUID?, proxy: ScrollViewProxy) async {
        await model.loadFolder(courseId: course.courseId, folderId: nil)
        // The saved listings nearly always know the way. When they don't, folders never read are the likeliest to.
        var path: [Resource]?
        for reading in [FolderReading.none, .unread, .due] where path == nil {
            path = await self.path(to: folder, reading: reading)
        }
        guard let path, let top = path.first, !Task.isCancelled else { return }
        // Shown before, and closed since: coming back to the course does not open it again.
        if navigation.shownFolderOpenings[course.courseId] == opening, !open.isSuperset(of: path.map(\.id)) { return }
        navigation.shownFolderOpenings[course.courseId] = opening
        filter = .all
        endSearch()
        if hidden.contains(top.id) { revealsHidden = true }
        open.formUnion(path.map(\.id))
        await Task.yield()
        NewHomeInput.animate(nil) { proxy.scrollTo(path.map { "/\($0.id)" }.joined(), anchor: .top) }
        await model.loadFolder(courseId: course.courseId, folderId: folder)
    }

    /// Which folders a search for one may ask the site for.
    private enum FolderReading { case none, unread, due }

    /// The folders from the top level down to `folder`, nearest the top first.
    private func path(to folder: Int, reading: FolderReading) async -> [Resource]? {
        var seen: Set<Int> = []
        var queue: [(id: Int?, path: [Resource])] = [(nil, [])]
        while !queue.isEmpty {
            let (id, path) = queue.removeFirst()
            let key = AppModel.folderKey(courseId: course.courseId, folderId: id)
            await model.restoreFolder(courseId: course.courseId, folderId: id)
            if reading == .due || (reading == .unread && model.resources[key] == nil) {
                await model.loadFolder(courseId: course.courseId, folderId: id)
            }
            guard !Task.isCancelled else { return nil }
            for child in model.resources[key] ?? []
            where child.isFolder && seen.insert(child.elementId).inserted {
                if child.elementId == folder { return path + [child] }
                queue.append((child.elementId, path + [child]))
            }
        }
        return nil
    }

    /// Reads the listing of each open folder that is due.
    private func readOpenFolders(_ folders: [String: Resource]) async {
        for folder in open.compactMap({ folders[$0] }).sorted(by: { $0.elementId < $1.elementId }) {
            guard !Task.isCancelled else { return }
            await model.loadFolder(courseId: course.courseId, folderId: folder.elementId)
        }
    }

    /// The first folder with no listing that this search has not asked for.
    private func nextUnreadFolder(
        in known: (root: [Resource], children: [String: [Resource]], folders: [String: Resource])
    ) -> Int? {
        known.folders.values.lazy.filter { known.children[$0.id] == nil && !searchedFolders.contains($0.elementId) }
            .map(\.elementId).min()
    }

    /// Reads every folder not read yet, and those found inside them, so a match deep inside is found.
    private func readFoldersForSearch() async {
        guard nextUnreadFolder(in: listings(hidden: hidden)) != nil else {
            // A walk cancelled as its last folder arrived left its mark.
            searchRead = nil
            return
        }
        let read = UUID()
        searchRead = read
        while let folder = nextUnreadFolder(in: listings(hidden: hidden)) {
            await model.loadFolder(courseId: course.courseId, folderId: folder)
            // Cancelled: whatever comes next sets or clears the mark itself.
            guard !Task.isCancelled else { return }
            searchedFolders.insert(folder)
        }
        if searchRead == read { searchRead = nil }
    }

    /// Under what a search or filter found: folders it could not look in may hold more.
    @ViewBuilder private func unreadFolders(_ folders: [Resource]) -> some View {
        failedFolders(
            folders, text: folders.count == 1 ? String(localized: "1 folder couldn’t be read")
                : String(localized: "\(folders.count.formatted()) folders couldn’t be read"),
            retryIdentifier: "course.folders.retry"
        )
        .padding(.leading, Space.rowInset + Self.iconColumn)
        .frame(minHeight: Size.listRowCompact, alignment: .leading)
        .padding(.top, Space.s8)
    }

    /// Says that folders could not be read, with Retry unless the person has to sign in first.
    private func failedFolders(_ folders: [Resource], text: String, retryIdentifier: String) -> some View {
        HStack(spacing: Space.s8) {
            Text(text)
                .font(NewUITokens.font(.body))
                .foregroundStyle(tokens.muted)
            if !folders.contains(where: { failedListing(of: $0) == AppModel.signedOutMessage }) {
                NewUIEmptyAction(title: "Retry", small: true) { Task { await refresh(folders) } }
                    .accessibilityIdentifier(retryIdentifier)
            }
        }
    }

    /// Resources items the person hid, kept quiet at the end of the list.
    private func hiddenControl(count: Int) -> some View {
        NewHomeButton(radius: Radius.m, itemFocus: ($focusedRow, "hidden-items")) {
            NewHomeInput.animate(nil) { revealsHidden.toggle() }
        } label: {
            Text(revealsHidden ? String(localized: "Hide hidden items") : String(localized: "Show hidden items (\(count))"))
                .font(NewUITokens.font(.body))
                .foregroundStyle(tokens.muted)
                .padding(.leading, Space.rowInset + Self.iconColumn)
                .padding(.trailing, Space.rowInset)
                .padding(.vertical, Space.s2)
                .frame(maxWidth: .infinity, minHeight: Size.listRowCompact, alignment: .leading)
        }
        .padding(.top, Space.s8)
        .accessibilityIdentifier("course.resources.hidden")
    }

    /// The Hide item of a top-level row's menu. Deeper rows cannot be hidden.
    private func hideAction(for row: NewCourseOutlineRow, resource: Resource) -> NewCourseHideAction? {
        guard row.depth == 0 else { return nil }
        let isHidden = row.isHiddenByPerson
        return NewCourseHideAction(isHidden: isHidden) {
            NewHomeInput.animate(nil) {
                hiddenStored = isHidden
                    ? NewCourseHiddenResources.showing(resource.id, in: hiddenStored)
                    : NewCourseHiddenResources.hiding(resource.id, in: hiddenStored)
            }
        }
    }

    @ViewBuilder private func emptyState(state: CollectionState, hasRoot: Bool) -> some View {
        let text = query.trimmingCharacters(in: .whitespaces)
        // Only a list that was read can have no matches; before that, its load (or its failure) shows instead.
        if filtering, hasRoot || state.lastSuccess != nil {
            if searchRead != nil || readingCachedFolders {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 60)
            } else if searching {
                NewCourseTabState(icon: Symbol.search, content: .message("No results for “\(text)”"))
            } else {
                NewCourseTabState(icon: Symbol.folder, content: .message("No matching resources"))
            }
        } else if hasRoot {
            // The root is known, so this is a valid list with nothing shown, never a first load.
            NewCourseTabState(icon: Symbol.folder, content: .message("No resources"))
        } else {
            NewCourseTabState(
                icon: Symbol.folder,
                content: .collection(state, empty: "No resources", failed: "Resources couldn’t be loaded")
            ) { [courseId = course.courseId] in
                await model.refreshFolder(courseId: courseId, folderId: nil)
            }
        }
    }

    @ViewBuilder private func outlineRow(_ row: NewCourseOutlineRow, folders: [String: Resource]) -> some View {
        let indent = CGFloat(row.depth) * Self.levelIndent
        switch row.kind {
        case .folder(let isOpen):
            if let folder = row.resource {
                folderRow(
                    folder, isOpen: isOpen, indent: indent, rowID: row.id, hide: hideAction(for: row, resource: folder),
                    dimmed: row.isHiddenByPerson
                )
            }
        case .file:
            if let resource = row.resource {
                NewCourseFileRow(
                    file: NewCourseFile(resource: resource), courseId: course.courseId,
                    leading: Space.rowInset + Self.iconColumn + indent,
                    hide: hideAction(for: row, resource: resource), keys: (cursor, row.id),
                    deferControls: !voiceOver && !keyboardNavigation
                )
                .opacity(row.isHiddenByPerson ? 0.55 : 1)
            }
        case .empty:
            Text("Empty")
                .font(NewUITokens.font(.body))
                .foregroundStyle(tokens.muted)
                .padding(.leading, Space.rowInset + Self.iconColumn + indent + 26)
                .frame(minHeight: Size.listRowCompact, alignment: .leading)
        case .loading:
            Group {
                if let folder = row.resource, failedListing(of: folder) != nil {
                    // A folder whose listing failed says so in place instead of spinning on.
                    failedFolders([folder], text: String(localized: "Couldn’t be loaded"), retryIdentifier: "course.folder.retry")
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.leading, Space.rowInset + Self.iconColumn + indent + 26)
            .frame(minHeight: Size.listRowCompact, alignment: .leading)
        }
    }

    private func failedListing(of folder: Resource) -> String? {
        let key = AppModel.folderKey(courseId: course.courseId, folderId: folder.elementId)
        guard model.resources[key] == nil, case .failed(let reason)? = model.resourcesState[key]?.phase else { return nil }
        return reason
    }

    private func folderRow(
        _ folder: Resource, isOpen: Bool, indent: CGFloat, rowID: String, hide: NewCourseHideAction?, dimmed: Bool
    ) -> some View {
        let scope = OfflineFileScope(courseId: course.courseId, folderId: folder.elementId)
        return NewCourseFolderRow(scope: scope, isFocused: focusedRow == rowID, saveRequest: $savingFolder) {
            folderDisclosure(folder, isOpen: isOpen, indent: indent, rowID: rowID)
        }
        .opacity(dimmed ? 0.55 : 1)
        .contextMenu {
            Button { savingFolder = scope } label: { Label("Save folder", systemImage: Symbol.save) }
                .disabled(model.offlineFileSaves.progress != nil)
            hide?.menuItem
        }
    }

    private func folderDisclosure(_ folder: Resource, isOpen: Bool, indent: CGFloat, rowID: String) -> some View {
        NewCourseMarkedRow(keys: (cursor, rowID)) { isOn in
            NewHomeButton(keyboardFocused: isOn, radius: Radius.m, itemFocus: ($focusedRow, rowID)) {
                cursor.move(to: rowID, reveals: false)
                toggle(folder, isOpen: isOpen)
            } label: {
                HStack(spacing: 0) {
                    Image(systemName: Symbol.disclosure)
                        .font(.system(size: GlyphSize.micro, weight: .semibold))
                        .foregroundStyle(tokens.muted)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: Self.chevronSlot, height: 20)
                        .accessibilityHidden(true)
                    Image(systemName: Symbol.folderFilled)
                        .font(.system(size: GlyphSize.row))
                        .foregroundStyle(tokens.courseKindColor(.folder))
                        .frame(width: 18, height: 20)
                        .padding(.leading, Space.s4)
                        .accessibilityHidden(true)
                    Text(folder.title)
                        .font(NewUITokens.font(.body, .medium))
                        .foregroundStyle(tokens.text)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .padding(.leading, Space.s8)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.leading, Space.rowInset + indent)
                .padding(.trailing, Space.rowInset)
                .padding(.vertical, Space.s2)
                .frame(maxWidth: .infinity, minHeight: Size.listRowCompact, alignment: .leading)
            }
        }
        .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
        .accessibilityIdentifier("course.folder.\(folder.id)")
    }

    private func toggle(_ folder: Resource, isOpen: Bool) {
        // A pointer click turns the chevron and fades the folder's rows; the keyboard opens in place.
        NewHomeInput.animate(NewCourseMotion.disclosureAnimation(reduceMotion: reduceMotion)) {
            if filtering {
                searchOverrides[folder.id] = !isOpen
            } else if isOpen {
                open.remove(folder.id)
            } else {
                open.insert(folder.id)
            }
        }
    }
}

/// A folder and its save control. The row holds its own hover, so pointing at it redraws the control, not the tab.
private struct NewCourseFolderRow<Folder: View>: View {
    let scope: OfflineFileScope
    let isFocused: Bool
    @Binding var saveRequest: OfflineFileScope?
    @ViewBuilder let folder: Folder
    @StateObject private var hover = NewHoverHolder()

    var body: some View {
        HStack(spacing: 0) {
            folder
            ControlOnHover(scope: scope, isFocused: isFocused, hover: hover.flag, saveRequest: $saveRequest)
        }
        .onHover { hover.flag.isOn = $0 }
    }

    private struct ControlOnHover: View {
        let scope: OfflineFileScope
        let isFocused: Bool
        let hover: NewHoverFlag
        @Binding var saveRequest: OfflineFileScope?

        var body: some View {
            OfflineFilesControl(scope: scope, folderHovered: hover.isOn || isFocused, saveRequest: $saveRequest)
        }
    }
}
