import LaerCore
import SwiftUI

/// The Resources tab: the course's folders as a Finder-style outline. A folder opens in place under a
/// leading chevron; its files sit one icon column further in. Everything the site lists is shown; the
/// person can hide any top-level item, kept on this Mac, and bring them back from the end of the list.
/// Search filters in place and opens the folders that hold matches, and skips hidden items.
struct NewCourseResourcesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open: Set<String>
    @State private var searchOverrides: [String: Bool] = [:]
    @State private var isReadingForSearch = false
    @State private var revealsHidden = false
    @State private var sort: NewCourseResourceSort
    @State private var descending = false
    @State private var filter: NewCourseResourceFilter
    /// The saved files still on disk, found when the list of saved files or the choice that uses it changes.
    @State private var savedKeys: Set<String> = []
    @State private var readingCachedFolders = false
    @State private var hoveredFolder: String?
    @AppStorage private var hiddenStored: String
    @FocusState private var focusedRow: String?

    let course: Course
    let query: String
    let width: CGFloat

    init(
        course: Course, query: String, width: CGFloat, openFolders: Set<String> = [],
        sort: NewCourseResourceSort = .courseOrder, filter: NewCourseResourceFilter = .all
    ) {
        _sort = State(initialValue: sort)
        _filter = State(initialValue: filter)
        self.course = course
        self.query = query
        self.width = width
        _open = State(initialValue: openFolders)
        _hiddenStored = AppStorage(wrappedValue: "", NewCourseHiddenResources.key(courseId: course.courseId))
    }

    /// One icon column: the chevron slot and its gap, then the icon.
    static let iconColumn: CGFloat = 30
    static let levelIndent: CGFloat = 28

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }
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
        savedKeys = Set(model.savedAssets.values.lazy.filter { store.fileURLIfPresent(for: $0) != nil }.map(\.id))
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
        let state = model.resourcesState[rootKey] ?? CollectionState()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                resourceOptions
                if rows.isEmpty {
                    emptyState(state: state, hasRoot: !known.root.isEmpty)
                }
                ForEach(rows) { row in
                    outlineRow(row, folders: known.folders)
                        .transition(.opacity)
                }
                if hiddenCount > 0, !filtering {
                    hiddenControl(count: hiddenCount)
                }
            }
            .frame(maxWidth: NewCourseMetrics.resourcesMax, alignment: .leading)
            .padding(.leading, max(NewCourseMetrics.edge(for: width) - Self.iconColumn, 0))
            .padding(.trailing, NewCourseMetrics.trailingInset(for: width))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 60)
        }
        .contentMargins(.top, NewCourseHead.band + 4, for: .scrollContent)
        .onChange(of: query) { searchOverrides = [:] }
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
        .task(id: OpenKey(open: open.sorted(), searching: searching, loaded: known.children.count)) {
            await readFolders(known.folders)
        }
        .courseRefresh { [courseId = course.courseId] in
            await model.refreshFolder(courseId: courseId, folderId: nil)
        }
        .accessibilityIdentifier("course.resources")
    }

    private var resourceOptions: some View {
        HStack(spacing: 12) {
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
            Spacer(minLength: 4)
            OfflineFilesControl(scope: .init(courseId: course.courseId))
        }
        .menuStyle(.borderlessButton)
        .font(NewUITokens.font(.menu))
        .frame(minHeight: 28)
        .padding(.leading, Self.iconColumn)
        .padding(.trailing, 10)
        .padding(.bottom, 4)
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
        var seen = hidden
        var pending = root.filter(\.isFolder)
        while let folder = pending.popLast() {
            guard !Task.isCancelled else { return }
            guard seen.insert(folder.id).inserted else { continue }
            await model.restoreFolder(courseId: course.courseId, folderId: folder.elementId)
            let key = AppModel.folderKey(courseId: course.courseId, folderId: folder.elementId)
            pending.append(contentsOf: (model.resources[key] ?? []).filter(\.isFolder))
        }
    }

    private struct OpenKey: Equatable {
        var open: [String]
        var searching: Bool
        var loaded: Int
    }

    /// Reads the listing of each open folder, and while searching every folder, so a match deep inside is found.
    private func readFolders(_ folders: [String: Resource]) async {
        let wanted: [Resource]
        if searching {
            wanted = folders.values.filter { model.resources[AppModel.folderKey(courseId: course.courseId, folderId: $0.elementId)] == nil }
        } else {
            wanted = open.compactMap { folders[$0] }.filter {
                model.resources[AppModel.folderKey(courseId: course.courseId, folderId: $0.elementId)] == nil
            }
        }
        isReadingForSearch = searching && !wanted.isEmpty
        for folder in wanted.sorted(by: { $0.elementId < $1.elementId }) {
            guard !Task.isCancelled else { return }
            await model.loadFolder(courseId: course.courseId, folderId: folder.elementId)
        }
        isReadingForSearch = false
    }

    /// Resources items the person hid, kept quiet at the end of the list.
    private func hiddenControl(count: Int) -> some View {
        NewHomeButton(radius: 8, itemFocus: ($focusedRow, "hidden-items")) {
            NewHomeInput.animate(nil) { revealsHidden.toggle() }
        } label: {
            Text(revealsHidden ? String(localized: "Hide hidden items") : String(localized: "Show hidden items (\(count))"))
                .font(NewUITokens.font(.content))
                .foregroundStyle(tokens.muted)
                .padding(.leading, 10 + Self.iconColumn)
                .padding(.trailing, 10)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        }
        .padding(.top, 8)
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
        Group {
            if filtering {
                if isReadingForSearch || readingCachedFolders {
                    ProgressView().controlSize(.small)
                } else if searching {
                    Text("No results for “\(text)”")
                } else {
                    Text("No matching resources")
                }
            } else if !hasRoot, state.phase == .loading || state.lastSuccess == nil {
                ProgressView().controlSize(.small)
            } else {
                Text("No resources")
            }
        }
        .font(NewUITokens.font(.content))
        .foregroundStyle(tokens.muted)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 80)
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
                    leading: Self.iconColumn + indent,
                    hide: hideAction(for: row, resource: resource)
                )
                .opacity(row.isHiddenByPerson ? 0.55 : 1)
            }
        case .empty:
            Text("Empty")
                .font(NewUITokens.font(.content))
                .foregroundStyle(tokens.muted)
                .padding(.leading, Self.iconColumn + indent + 28)
                .frame(minHeight: 28, alignment: .leading)
        case .loading:
            ProgressView().controlSize(.mini)
                .padding(.leading, Self.iconColumn + indent + 28)
                .frame(minHeight: 28, alignment: .leading)
        }
    }

    private func folderRow(
        _ folder: Resource, isOpen: Bool, indent: CGFloat, rowID: String, hide: NewCourseHideAction?, dimmed: Bool
    ) -> some View {
        HStack(spacing: 0) {
            folderDisclosure(folder, isOpen: isOpen, indent: indent, rowID: rowID)
            OfflineFilesControl(scope: .init(courseId: course.courseId, folderId: folder.elementId),
                                folderHovered: hoveredFolder == rowID || focusedRow == rowID)
        }
        .onHover { over in
            if over { hoveredFolder = rowID }
            else if hoveredFolder == rowID { hoveredFolder = nil }
        }
        .opacity(dimmed ? 0.55 : 1)
        .contextMenu {
            if let hide {
                Button(action: hide.toggle) {
                    Label(hide.isHidden ? "Show Again" : "Hide", systemImage: hide.isHidden ? Symbol.unhide : Symbol.hide)
                }
            }
        }
    }

    private func folderDisclosure(_ folder: Resource, isOpen: Bool, indent: CGFloat, rowID: String) -> some View {
        NewHomeButton(radius: 8, itemFocus: ($focusedRow, rowID)) {
            toggle(folder, isOpen: isOpen)
        } label: {
            HStack(spacing: 0) {
                Image(systemName: Symbol.disclosure)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.muted)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
                Image(systemName: Symbol.folderFilled)
                    .font(.system(size: 15))
                    .foregroundStyle(tokens.courseKindColor(.folder))
                    .frame(width: 18, height: 20)
                    .padding(.leading, 0)
                    .accessibilityHidden(true)
                Text(folder.title)
                    .font(NewUITokens.font(.content, .medium))
                    .foregroundStyle(tokens.text)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .padding(.leading, 10)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.leading, 10 + indent)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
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
