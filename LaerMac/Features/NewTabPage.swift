import LaerCore
import SwiftUI

/// A New tab offers search and recently opened files.
/// A file picked here takes the New tab's place; a button that leads elsewhere closes it.
struct NewTabPage: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsAllRecent = false

    private static let recentShown = 3

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SearchFieldButton { navigation.openPalette() }
                recent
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
    private var allRecent: [RecentFile] { Array((model.account?.files.recent ?? []).prefix(AccountFiles.recentLimit)) }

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
            if allRecent.isEmpty {
                EmptyLine("No recent files")
                    .padding(.horizontal, Space.s8)
            } else {
                ForEach(shownRecent) { file in
                    ListRow(
                        // The redesign names files without their extension, as Home and Course do.
                        title: NewMaterialFileRow.displayName(file.resource.title),
                        subtitle: courseTitle(file.resource.courseId),
                        action: { Task { await model.open(file.resource) } },
                        leading: {
                            Image(systemName: Symbol.file(fileName: file.resource.title))
                                .font(.system(size: 13))
                                .foregroundStyle(NewUITokens(scheme: scheme).fileKindColor(fileName: file.resource.title))
                        },
                        meta: {
                            TimelineView(.everyMinute) { _ in
                                Text(file.openedAt.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                            }
                        }
                    )
                }
            }
        }
    }

    private func courseTitle(_ id: Int?) -> String? {
        guard let id else { return nil }
        return model.account?.courses.all.first { $0.courseId == id }?.shortTitle
    }
}
