import LaerCore
import SwiftUI

/// A New tab offers search and recently opened files. The classic interface also has destination tiles.
/// A file picked here takes the New tab's place; a button that leads elsewhere closes it.
struct NewTabPage: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(HomeInterface.preferenceKey) private var usesNewUI = HomeInterface.newIsDefault
    @State private var showsAllRecent = false

    private static let recentShown = 3

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s32) {
                VStack(alignment: .leading, spacing: 0) {
                    SearchFieldButton(size: .regular, identifier: "newTab.search") { navigation.openPalette() }
                    recent
                }
                if !usesNewUI { tiles }
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, Space.s24)
            .padding(.vertical, Space.s32)
            .frame(maxWidth: .infinity)
        }
        // The tab sits inside the reader, so it keeps the reader's stage under its chrome.
        .background(Color.stage)
    }

    // MARK: - Recent

    /// The last ten: older ones are kept only for Home's course rows.
    private var allRecent: [RecentFile] { Array(model.recentFiles.prefix(AppModel.recentFileLimit)) }

    private var shownRecent: [RecentFile] {
        showsAllRecent ? allRecent : Array(allRecent.prefix(Self.recentShown))
    }

    private var recent: some View {
        ListGroup(title: "Recent") {
            if allRecent.count > Self.recentShown {
                Button {
                    withMotion(Motion.base, reduceMotion: reduceMotion) { showsAllRecent.toggle() }
                } label: {
                    Text(showsAllRecent ? "Show less" : "Show more")
                        .font(Type.t12)
                        .frame(minHeight: Size.controlSmall)
                }
                .buttonStyle(QuietButtonStyle(outset: Space.s4))
                .focusEffectDisabled()
                .accessibilityIdentifier("newTab.recentMore")
            }
        } content: {
            if model.recentFiles.isEmpty {
                EmptyLine("No recent files")
                    .padding(.horizontal, Space.s8)
            } else {
                ForEach(shownRecent) { file in
                    ListRow(
                        // The redesign names files without their extension, as Home and Course do.
                        title: usesNewUI ? NewMaterialFileRow.displayName(file.resource.title) : file.resource.title,
                        subtitle: courseTitle(file.resource.courseId),
                        action: { Task { await model.open(file.resource) } },
                        leading: {
                            Image(systemName: Symbol.file(fileName: file.resource.title))
                                .symbolRenderingMode(.hierarchical)
                                .font(.system(size: 13))
                                .foregroundStyle(NewUITokens(scheme: scheme).fileKindColor(fileName: file.resource.title))
                        },
                        meta: { Text(file.openedAt, format: .relative(presentation: .named, unitsStyle: .abbreviated)) }
                    )
                }
            }
        }
    }

    private func courseTitle(_ id: Int?) -> String? {
        guard let id else { return nil }
        return model.courses.first { $0.courseId == id }?.shortTitle
    }

    // MARK: - Tiles

    private var tiles: some View {
        let updates = HomeLayout.load().items.first { $0.block == .updates }
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: Space.s8)], spacing: Space.s8) {
            Tile(symbol: Symbol.material, title: "Files", identifier: "newTab.resources") {
                // The palette opens over the New tab, so the file picked there replaces it.
                navigation.openPalette(kind: .material)
            }
            if ParityGate.messages {
                Tile(symbol: Symbol.message, title: "Messages", detail: messagesDetail, identifier: "newTab.messages") {
                    navigation.openFromNewTab(.messages)
                }
            }
            Tile(
                symbol: Symbol.update, title: "Updates", detail: updates.flatMap { updatesDetail(size: $0.size) },
                identifier: "newTab.announcements"
            ) {
                if updates != nil {
                    navigation.requestsHomeUpdates = true
                    navigation.openFromNewTab(.home)
                } else {
                    navigation.openPalette(kind: .announcement)
                }
            }
            Tile(symbol: Symbol.task, title: "Assignments", detail: upcomingDetail, identifier: "newTab.upcoming") {
                navigation.openFromNewTab(.upcoming)
            }
        }
    }

    private var messagesDetail: String? {
        guard let count = model.unreadThreadCount, count > 0 else { return nil }
        return "\(count) unread"
    }

    private func updatesDetail(size: HomeTileSize) -> String? {
        let now = Date()
        guard let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: now) else { return nil }
        let count = model.recentAnnouncements(limit: size.updateLimit).count { entry in
            guard let published = entry.update.published else { return false }
            return published >= weekAgo && published <= now
        }
        return count == 0 ? nil : "\(count) new"
    }

    private var upcomingDetail: String? {
        let now = Date()
        let sections = UpcomingList.sections(
            model.tasks, activeCourseIds: Set(model.activeCourses.map(\.courseId)), now: now, calendar: .current
        )
        guard let next = (sections.today.first ?? sections.thisWeek.first ?? sections.later.first)?.deadline else {
            return nil
        }
        return "Next: \(StudyDates.relative(next, now: now))"
    }
}

/// A destination with room for an optional count or date.
private struct Tile: View {
    let symbol: String
    let title: String
    var detail: String? = nil
    let identifier: String
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.l, style: .continuous)
        Button(action: action) {
            HStack(spacing: Space.s6) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .frame(width: Size.icon, height: Size.icon)
                    .foregroundStyle(Color.textMuted)
                    .accessibilityHidden(true)
                Text(title)
                    .font(Type.t13)
                    .foregroundStyle(Color.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if let detail {
                    Text(detail)
                        .font(Type.t12)
                        .foregroundStyle(Color.textMuted)
                        .monospacedDigit()
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
            }
            .frame(minHeight: Space.s32)
            .padding(.horizontal, Space.s16)
            .padding(.vertical, Space.s8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(shape)
        }
        .buttonStyle(QuietButtonStyle(cornerRadius: Radius.l))
        .focusEffectDisabled()
        // Behind the button's own hover and pressed fills.
        .background(shape.fill(Color.raised))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }
}
