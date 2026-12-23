import AppKit
import LaerCore
import SwiftUI

/// Folder-by-folder browsing. A listing covers its folder, not the whole course. The open folders
/// and page live in `Navigation`, so each one is a history entry and Back returns to it.
struct MaterialsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    let course: Course

    private var path: [Resource] { navigation.folder(for: course.courseId).path }
    private var reading: Resource? { navigation.folder(for: course.courseId).reading }

    private var folderId: Int? { path.last?.elementId }
    private var key: String { AppModel.folderKey(courseId: course.courseId, folderId: folderId) }

    var body: some View {
        Group {
            if let reading {
                PageReaderView(resource: reading) { navigation.closePage(courseId: course.courseId) }
                    .id(reading.id)
            } else {
                list
            }
        }
    }

    @ViewBuilder private var list: some View {
        let items = model.resources[key] ?? []
        let state = model.resourcesState[key] ?? CollectionState()
        PageScroll(spacing: 0, lazy: true) {
            if !path.isEmpty {
                // Back, from the top bar or ⌘[, returns up a folder: each folder is a history entry.
                breadcrumb
                    .padding(.bottom, Space.s8)
            }
            FreshnessLine(state: state)
            if items.isEmpty {
                EmptyState(state: state, empty: "This folder is empty")
            }
            ForEach(items) { resource in
                ResourceRow(resource: resource) {
                    navigation.openFilesRow(resource, courseId: course.courseId)
                }
                .accessibilityIdentifier("materials.resource.\(resource.id)")
                .environment(\.rowDividerHidden, resource.id == items.last?.id)
                // Row text starts at the page's inset, like the title: rows reach 8pt into the gutter,
                // so the hairline and the selected fill share the row's edges as they do in Plans.
                .padding(.horizontal, -Space.s8)
            }
        }
        .dividedRows()
        .accessibilityIdentifier("course.files")
        .task(id: key) { await model.loadFolder(courseId: course.courseId, folderId: folderId) }
        // Refresh reads the folder on screen, however fresh its saved listing is.
        .courseRefresh { [courseId = course.courseId, folderId = self.folderId] in
            await model.refreshFolder(courseId: courseId, folderId: folderId)
        }
        .looksUpFilesAhead(items.filter { !$0.isFolder }, place: key)
    }
}

extension MaterialsView {
    /// "Files › Week 47": each parent is a button that goes back up to that level; the current folder is plain text.
    private var breadcrumb: some View {
        HStack(spacing: Space.s6) {
            crumb("Files", levels: 0)
            ForEach(Array(path.enumerated()), id: \.offset) { index, folder in
                Image(systemName: Symbol.disclosure)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.textMuted)
                    .accessibilityHidden(true)
                if index == path.count - 1 {
                    Text(folder.title)
                        .font(Type.body)
                        .foregroundStyle(Color.text)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    crumb(folder.title, levels: index + 1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func crumb(_ title: String, levels: Int) -> some View {
        Button { navigation.showFolderLevel(levels, courseId: course.courseId) } label: {
            Text(title)
                .font(Type.body)
                .lineLimit(1)
                .contentShape(Rectangle())
        }
        .buttonStyle(CrumbStyle())
        .focusEffectDisabled()
    }
}

private struct CrumbStyle: ButtonStyle {
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isHovering || configuration.isPressed ? Color.text : Color.textMuted)
            .onHover { isHovering = $0 }
    }
}

struct ResourceRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.rowsDivided) private var divided
    @Environment(\.rowDividerHidden) private var dividerHidden
    let resource: Resource
    let open: () -> Void

    /// Items that are not files may be pages; the reader falls back to the website if not.
    private var canRead: Bool {
        ParityGate.pages && FileOpen.Classification(resource).canReadAsPage
    }

    private var isSaved: Bool { model.savedAssets[resource.id] != nil }

    @State private var isHovered = false

    /// A downloadable file, as opposed to a page or link that only opens in the reader or on the website.
    private var isFile: Bool {
        FileOpen.Classification(resource).showsFileActions
    }

    /// A folder glyph for folders, a link glyph for web items, and the shared per-type file glyph
    /// that Home, Plans, Search and the viewer tabs use for everything else.
    private var rowSymbol: String {
        if resource.isFolder { return Symbol.folder }
        return isFile || isSaved ? Symbol.file(extension: (resource.title as NSString).pathExtension) : Symbol.link
    }

    // A button, so Tab reaches every file and Space or Return opens it.
    var body: some View {
        RowButton(selected: model.viewerItem?.id == resource.id, action: open) { content }
            // The shared hairline starts at the icon; this one starts at the title.
            .environment(\.rowDividerHidden, true)
            .background(alignment: .bottom) {
                if divided, !dividerHidden {
                    Rectangle()
                        .fill(Color.border)
                        .frame(height: 1)
                        .padding(.leading, Space.s8 + Size.icon + Space.s6)
                        .padding(.trailing, Space.s8)
                }
            }
            .onHover {
                isHovered = $0
                model.links.pointer(resource, isOver: $0)
            }
            .contextMenu {
                MaterialActions(
                    resource: resource,
                    allowsSaving: isFile && !isWebsiteOnly,
                    openSaved: open,
                    openUnsaved: isWebsiteOnly || canRead ? open : nil
                )
            }
    }

    private var content: some View {
        HStack(spacing: Space.s6) {
            Image(systemName: rowSymbol)
                .font(.system(size: 13, weight: .regular))
                .frame(width: Size.icon, height: Size.icon)
                .foregroundStyle(Color.textMuted)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(resource.title)
                    .font(Type.t13)
                    .foregroundStyle(Color.text)
                    .lineLimit(2)
                if case .failed(let message) = model.downloadStates[resource.id] {
                    ErrorLine(message)
                }
            }
            Spacer(minLength: Space.s8)
            actions
                .frame(width: Size.icon, alignment: .center)
            if resource.isFolder {
                RowTrailing(date: nil, chevron: true)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var actions: some View {
        if resource.isFolder {
            EmptyView()
        } else if model.downloadStates[resource.id] == .downloading {
            Spinner()
        } else if isSaved, model.viewerItem?.id != resource.id {
            // The open row is already marked by its selection.
            SavedMark()
        } else if isFile, isHovered {
            IconButton(Symbol.save, label: "Save") {
                Task {
                    await model.download(resource)
                    if isWebsiteOnly { open() }
                }
            }
        }
    }

    private var isWebsiteOnly: Bool { model.downloadStates[resource.id] == .websiteOnly }
}

/// File actions shared by Files and plan readings.
struct MaterialActions: View {
    @Environment(AppModel.self) private var model
    let resource: Resource
    let allowsSaving: Bool
    let openSaved: () -> Void
    var openUnsaved: (() -> Void)? = nil

    private var originalURL: URL? {
        model.absoluteURL(resource.url) ?? model.absoluteURL(resource.contentUrl)
    }

    @ViewBuilder var body: some View {
        if let asset = model.savedAssets[resource.id] {
            Button("Open", action: openSaved)
            // Only known document and media formats open directly; anything else is shown in Finder.
            if DownloadStore.canOpenDirectlyInDefaultApp(pathExtension: (asset.relativePath as NSString).pathExtension) {
                Button("Open in default app") {
                    Task {
                        if let url = await model.savedFileURL(for: resource, keep: true) { NSWorkspace.shared.open(url) }
                    }
                }
            }
            Button("Show in Finder") {
                Task {
                    if let url = await model.savedFileURL(for: resource, keep: true) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
            }
            Button("Export…") { Task { await export(asset) } }
            Button("Save newer copy") { Task { await model.download(resource, replaceExisting: true) } }
        } else {
            if let openUnsaved { Button("Open", action: openUnsaved) }
            if allowsSaving, FileOpen.Classification(resource).canAcquire {
                Button("Save") { Task { await model.download(resource) } }
            }
        }
        if let url = originalURL {
            Button("Open on the website") { NSWorkspace.shared.open(url) }
        }
        if model.savedAssets[resource.id] != nil {
            Divider()
            Button("Remove saved copy", role: .destructive) { Task { await model.removeSavedFile(resource) } }
        }
    }

    private func export(_ asset: LocalAsset) async {
        guard let source = await model.savedFileURL(for: resource, keep: true) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = asset.displayName
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        await FileExport.copy(source, to: destination)
    }
}
