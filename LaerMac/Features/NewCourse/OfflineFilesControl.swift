import LaerCore
import SwiftUI

struct OfflineFilesControl: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var showsPlan = false
    @State private var removal: Removal?
    @State private var removalFailed = false
    @FocusState private var focused: Action?

    private enum Action: Hashable { case save, remove }

    let scope: OfflineFileScope
    var folderHovered = false
    /// Set to this control's scope by the folder's menu, for whoever does not find the button that shows on hover.
    /// One binding for every row, which SwiftUI can compare, so hovering one folder does not redraw them all.
    var saveRequest: Binding<OfflineFileScope?>?

    private struct Removal: Identifiable {
        let id = UUID()
        let store: DownloadStore
        let assets: [LocalAsset]
    }

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        let _ = NewCourseRenders.note(.offlineControl)
        let progress = model.offlineFileSaves.progress
        let saving = progress != nil
        HStack(spacing: Space.s4) {
            if let progress, progress.scope == scope {
                ProgressReadout(saves: model.offlineFileSaves, total: progress.total)
                NewHomeButton {
                    model.offlineFileSaves.stop(scope)
                } label: {
                    Text("Stop").padding(.horizontal, Space.s6).frame(minHeight: Size.controlSmall)
                }
                .accessibilityLabel("Stop saving files")
            } else {
                let record = model.offlineFileSaves.record(for: scope)
                let assets = model.offlineFileSaves.savedCopies(for: scope, using: model)
                let saved = record?.isReady(with: assets) == true
                let hasNewFiles = saved && model.offlineFileSaves.hasNewFiles(in: scope, using: model)
                let ready = saved && !hasNewFiles
                let shown = scope.folderId == nil || folderHovered || focused != nil || showsPlan || removal != nil
                NewHomeButton {
                    showsPlan = true
                } label: {
                    Label {
                        Text(ready ? String(localized: "Offline ready") : hasNewFiles ? String(localized: "Save new files") : scope.saveTitle)
                            .foregroundStyle(ready ? tokens.muted : tokens.text)
                    } icon: {
                        Image(systemName: ready ? Symbol.saved : Symbol.save)
                            .foregroundStyle(ready ? Color.success : tokens.text)
                    }
                    .padding(.horizontal, Space.s6)
                    .frame(minHeight: Size.controlSmall)
                }
                .help(ready ? String(localized: "Check for more files") : scope.saveTitle)
                .focused($focused, equals: .save)
                // Keep the saved status readable during another transfer, but dim unavailable save actions.
                .opacity(shown || ready ? 1 : 0)
                .opacity((saving && !ready) || !isEnabled ? 0.4 : 1)
                .disabled(saving)
                .popover(isPresented: $showsPlan, arrowEdge: .bottom) {
                    OfflineFilesPreview(scope: scope, started: { removalFailed = false }) { showsPlan = false }
                }
                if !assets.isEmpty {
                    NewHomeIcon(symbol: Symbol.trash, title: String(localized: "Remove saved files")) {
                        guard let store = model.downloads else { return }
                        removal = Removal(store: store, assets: assets)
                    }
                    .focused($focused, equals: .remove)
                    .opacity(shown ? 1 : 0)
                    .disabled(saving)
                }
                if removalFailed || (!ready && model.offlineFileSaves.incomplete.contains(scope)) {
                    Image(systemName: Symbol.error)
                        .foregroundStyle(tokens.courseOverdue)
                        .help(removalFailed ? "Some files couldn’t be removed." : "Some files couldn’t be saved.")
                        .accessibilityLabel(removalFailed ? "Some files couldn’t be removed." : "Some files couldn’t be saved.")
                }
            }
        }
        .font(NewUITokens.font(.control, .medium))
        .foregroundStyle(tokens.text)
        .fixedSize(horizontal: true, vertical: false)
        .onChange(of: saveRequest?.wrappedValue == scope) { _, asks in
            guard asks else { return }
            saveRequest?.wrappedValue = nil
            showsPlan = !saving
        }
        .popover(item: $removal, arrowEdge: .bottom) { request in
            VStack(alignment: .leading, spacing: Space.s12) {
                Text("Remove saved files?").font(NewUITokens.font(.subheading, .semibold))
                Text(SavedFileStorage.size(request.assets.reduce(0) { $0 + $1.byteCount }))
                    .font(NewUITokens.font(.control))
                    .foregroundStyle(tokens.muted)
                HStack {
                    Spacer()
                    Button("Cancel") { removal = nil }
                        .keyboardShortcut(.cancelAction)
                    Button("Remove", role: .destructive) {
                        removal = nil
                        Task {
                            let removed = await model.removeSavedFiles(request.assets, in: request.store)
                            if request.store === model.downloads { removalFailed = !removed }
                        }
                    }
                }
            }
            .padding(Space.s16)
            .frame(width: 250)
        }
    }
}

private struct ProgressReadout: View {
    let saves: OfflineFileSaves
    let total: Int

    var body: some View {
        let count = saves.progressSavedCount
        HStack(spacing: Space.s4) {
            ProgressView(value: Double(count), total: Double(total))
                .progressViewStyle(.linear)
                .controlSize(.small)
                .frame(width: 40)
                .accessibilityLabel("Saving files")
            Text("\(count.formatted()) / \(total.formatted())")
                .monospacedDigit()
        }
    }
}

/// What saving a course or folder will do, with Save and Cancel. Nothing is saved before Save.
struct OfflineFilesPreview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var plan: OfflineFilePlan?
    @State private var failed = false

    let scope: OfflineFileScope
    var started: () -> Void = {}
    let close: () -> Void

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s12) {
            Text(scope.saveTitle).font(NewUITokens.font(.subheading, .semibold))
            if let plan {
                if plan.files.isEmpty {
                    Text("No files available to save").foregroundStyle(tokens.muted)
                } else {
                    Text(plan.filesLine)
                    if plan.downloadCount < plan.files.count {
                        Text(plan.downloadLine)
                            .foregroundStyle(tokens.muted)
                    }
                }
                if plan.unread > 0 {
                    Text("Some folders or posts couldn’t be read, so their files aren’t included")
                        .foregroundStyle(tokens.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if plan.skipped > 0 {
                    Text("\(plan.skipped.formatted()) website-only items skipped")
                        .foregroundStyle(tokens.muted)
                }
            } else if failed {
                Text("Couldn’t read the file list").foregroundStyle(tokens.muted)
            } else {
                ProgressView("Checking files…").controlSize(.small)
            }
            HStack {
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let plan else { return }
                    if model.offlineFileSaves.start(plan, using: model) != nil { started() }
                    close()
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan?.files.isEmpty != false || model.offlineFileSaves.progress != nil)
            }
        }
        .padding(Space.s16)
        .frame(width: 300)
        .task {
            // From the sidebar the course's Resources may never have been open. A save writes what is remembered of
            // all the course's saves, so the earlier ones are read first.
            await model.offlineFileSaves.restore(courseId: scope.courseId, using: model)
            do {
                let ready = try await model.prepareOfflineFiles(scope)
                if !Task.isCancelled { plan = ready }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
