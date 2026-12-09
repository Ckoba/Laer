import LaerCore
import SwiftUI

struct OfflineFilesControl: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var showsPlan = false
    @State private var removal: Removal?
    @State private var removalFailed = false
    @FocusState private var focused: Action?

    private enum Action: Hashable { case save, remove }

    let scope: OfflineFileScope
    var folderHovered = false

    private struct Removal: Identifiable {
        let id = UUID()
        let store: DownloadStore
        let assets: [LocalAsset]
    }

    private var tokens: NewUITokens { NewUITokens(scheme: scheme) }

    var body: some View {
        let record = model.offlineFileSaves.record(for: scope)
        let assets = model.offlineFileSaves.savedCopies(for: scope, using: model)
        let ready = record?.isReady(with: assets) == true
        let shown = scope.folderId == nil || folderHovered || focused != nil || showsPlan || removal != nil
        HStack(spacing: 4) {
            if let progress = model.offlineFileSaves.progress, progress.scope == scope {
                let count = assets.count { !$0.isAutoPrefetched }
                ProgressView(value: Double(count), total: Double(progress.total))
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .frame(width: 40)
                    .accessibilityLabel("Saving files")
                Text("\(count.formatted()) / \(progress.total.formatted())")
                    .monospacedDigit()
                NewHomeButton {
                    model.offlineFileSaves.stop(scope)
                } label: {
                    Text("Stop").padding(.horizontal, 6).frame(minHeight: 24)
                }
                .accessibilityLabel("Stop saving files")
            } else {
                NewHomeButton {
                    showsPlan = true
                } label: {
                    Label {
                        Text(ready ? String(localized: "Offline ready") : scope.saveTitle)
                            .foregroundStyle(ready ? tokens.muted : tokens.text)
                    } icon: {
                        Image(systemName: ready ? Symbol.saved : Symbol.save)
                            .foregroundStyle(ready ? Color.success : tokens.text)
                    }
                    .padding(.horizontal, 6)
                    .frame(minHeight: 24)
                }
                .help(ready ? String(localized: "Check for more files") : scope.saveTitle)
                .focused($focused, equals: .save)
                .opacity(shown || ready ? 1 : 0)
                .disabled(model.offlineFileSaves.progress != nil)
                .popover(isPresented: $showsPlan, arrowEdge: .bottom) {
                    OfflineFilesPreview(scope: scope) { plan in
                        _ = model.offlineFileSaves.start(plan, using: model)
                        showsPlan = false
                    } cancel: {
                        showsPlan = false
                    }
                }
                if !assets.isEmpty {
                    NewHomeIcon(symbol: Symbol.trash, title: String(localized: "Remove saved files")) {
                        guard let store = model.downloads else { return }
                        removal = Removal(store: store, assets: assets)
                    }
                    .focused($focused, equals: .remove)
                    .opacity(shown ? 1 : 0)
                    .disabled(model.offlineFileSaves.progress != nil)
                }
                if removalFailed || (!ready && model.offlineFileSaves.incomplete.contains(scope)) {
                    Image(systemName: Symbol.error)
                        .foregroundStyle(tokens.courseOverdue)
                        .help(removalFailed ? "Some files couldn’t be removed." : "Some files couldn’t be saved.")
                        .accessibilityLabel(removalFailed ? "Some files couldn’t be removed." : "Some files couldn’t be saved.")
                }
            }
        }
        .font(NewUITokens.font(.menu))
        .foregroundStyle(tokens.text)
        .fixedSize(horizontal: true, vertical: false)
        .popover(item: $removal, arrowEdge: .bottom) { request in
            VStack(alignment: .leading, spacing: 12) {
                Text("Remove saved files?").font(.headline)
                Text(SavedFileStorage.size(request.assets.reduce(0) { $0 + $1.byteCount }))
                    .foregroundStyle(.secondary)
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
            .padding(16)
            .frame(width: 250)
        }
    }
}

private struct OfflineFilesPreview: View {
    @Environment(AppModel.self) private var model
    @State private var plan: OfflineFilePlan?
    @State private var failed = false

    let scope: OfflineFileScope
    let save: (OfflineFilePlan) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(scope.saveTitle).font(.headline)
            if let plan {
                if plan.files.isEmpty {
                    Text("No files available to save.").foregroundStyle(.secondary)
                } else {
                    Text("\(plan.files.count.formatted()) files · \(plan.totalSize)")
                    if plan.downloadCount < plan.files.count {
                        Text("\(plan.downloadCount.formatted()) to download · \(plan.downloadSize)")
                            .foregroundStyle(.secondary)
                    }
                }
                if plan.skipped > 0 {
                    Text("\(plan.skipped.formatted()) website-only items skipped")
                        .foregroundStyle(.secondary)
                }
            } else if failed {
                Text("Couldn’t read the file list.").foregroundStyle(.secondary)
            } else {
                ProgressView("Checking files…").controlSize(.small)
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { if let plan { save(plan) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan?.files.isEmpty != false || model.offlineFileSaves.progress != nil)
            }
        }
        .padding(16)
        .frame(width: 300)
        .task {
            do {
                let ready = try await model.prepareOfflineFiles(scope)
                if !Task.isCancelled { plan = ready }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
