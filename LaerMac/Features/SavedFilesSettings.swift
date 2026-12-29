import LaerCore
import SwiftUI

struct SavedFilesSettings<Location: View>: View {
    @ViewBuilder let location: () -> Location
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @State private var storage: SavedFileStorage?
    @State private var confirmation: Removal?
    @State private var removing = false
    @State private var removalFailed = false

    private enum Target: Equatable { case all, course(Int?) }

    private struct Removal {
        let target: Target
        let files: AccountFiles
        let assets: [LocalAsset]
    }

    private struct Refresh: Equatable {
        let files: ObjectIdentifier?
        let revision: Int?
        let courses: [Course]
    }

    private var colors: SettingsColors { SettingsColors(scheme: scheme) }

    var body: some View {
        VStack(spacing: 0) {
            SettingsGroup {
                SettingsRow(title: String(localized: "Saved files")) {
                    if let storage {
                        removalControls(.all, assets: storage.assets, bytes: storage.bytes)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                SettingsRule()
                location()
            }
            if let storage, !storage.groups.isEmpty {
                let badges = SidebarCourseInitials.make(for: model.account?.courses.all ?? [], locale: locale)
                SettingsGroup {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(storage.groups) { group in
                            if group.id != storage.groups.first?.id { SettingsRule() }
                            HStack(spacing: Space.s12) {
                                if let id = group.id, let badge = badges[id] {
                                    SidebarCourseBadgeView(badge: badge, courseID: id)
                                }
                                SettingsRowText(title: group.title)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                removalControls(.course(group.id), assets: group.assets, bytes: group.bytes)
                            }
                            .padding(.horizontal, SettingsMetrics.inset)
                            .padding(.vertical, Space.s6)
                            .frame(minHeight: SettingsMetrics.rowHeight)
                        }
                    }
                }
                .frame(height: min(CGFloat(storage.groups.count) * (SettingsMetrics.rowHeight + 0.5), 5 * SettingsMetrics.rowHeight))
                .clipShape(RoundedRectangle(cornerRadius: Radius.popover, style: .continuous))
                }
                .padding(.top, Space.section)
            }
            if removalFailed {
                ErrorLine("Some saved files couldn’t be removed.")
            }
        }
        .task(id: Refresh(files: (model.account?.files).map(ObjectIdentifier.init),
                          revision: model.account?.files.storageRevision, courses: model.account?.courses.all ?? [])) {
            let files = model.account?.files
            let current = await files?.storage() ?? SavedFileStorage()
            guard !Task.isCancelled, files === model.account?.files else { return }
            storage = current
        }
        .onChange(of: (model.account?.files).map(ObjectIdentifier.init)) {
            storage = nil
            confirmation = nil
            removalFailed = false
        }
    }

    private func removalControls(_ target: Target, assets: [LocalAsset], bytes: Int64) -> some View {
        let request = confirmation.flatMap { $0.target == target ? $0 : nil }
        // Overlaid, so the outgoing and incoming controls crossfade in place instead of side by side.
        return ZStack(alignment: .trailing) {
            HStack(spacing: Space.s8) {
                if let request {
                    SettingsTextButton(title: "Cancel") { changeConfirmation(nil) }
                    // Remove takes Remove…'s place, so the second click of a double-click lands on it.
                    ArmedAction { remove(request) } content: { action in
                        SettingsTextButton(title: "Remove", destructive: true, action: action)
                    }
                } else {
                    Text(assets.isEmpty ? String(localized: "None") : SavedFileStorage.size(bytes))
                        .font(.system(size: TypeScale.control))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(bytes)))
                        .foregroundStyle(colors.ui.muted)
                    SettingsTextButton(title: "Remove…") {
                        guard let files = model.account?.files else { return }
                        removalFailed = false
                        changeConfirmation(Removal(target: target, files: files, assets: assets))
                    }
                    .accessibilityLabel(target == .all ? "Remove all saved files" : "Remove course’s saved files")
                    .disabled(assets.isEmpty || removing)
                }
            }
            .id(request != nil)
            .transition(.opacity)
        }
    }

    private func changeConfirmation(_ next: Removal?) {
        NewHomeInput.animate(confirmationAnimation) { confirmation = next }
    }

    private var confirmationAnimation: Animation? {
        NewHomeInput.pointerAnimation(Motion.crossfade, pointer: NewHomeInput.isPointer, reduceMotion: reduceMotion)
    }

    private func remove(_ request: Removal) {
        let animation = confirmationAnimation
        NewHomeInput.animate(animation) { confirmation = nil }
        removing = true
        Task {
            let removed = await request.files.removeSavedFiles(request.assets)
            let current = await request.files.storage()
            if !request.files.isClosed {
                removalFailed = !removed
                NewHomeInput.animate(animation) { storage = current }
            }
            removing = false
        }
    }
}

/// A confirming button that appears under the pointer, where the button that asked for it was.
/// It ignores activation for a moment after it appears, so a double-click can't confirm a removal.
struct ArmedAction<Content: View>: View {
    static var delay: Duration { .milliseconds(300) }

    @State private var armed = false
    let action: () -> Void
    @ViewBuilder let content: (@escaping () -> Void) -> Content
    /// Waits before the button accepts activation. Tests replace it.
    var pause: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    var body: some View {
        content { if armed { action() } }
            .task {
                await pause(Self.delay)
                guard !Task.isCancelled else { return }
                armed = true
            }
    }
}
