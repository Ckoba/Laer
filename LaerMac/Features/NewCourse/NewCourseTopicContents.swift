import SwiftUI

/// What a folded topic holds, shown after its date span so a topic of two slides reads differently from one of
/// twelve readings: the plan count, then a glyph and count for each file kind present (Opus Plans audit PC4;
/// owner, 8 Dec 2026: "put this in the backlog for the next release its a good idea though").
struct NewCourseTopicContents: Equatable {
    struct Count: Equatable {
        var kind: NewCourseFileKind
        var count: Int
    }

    /// The kinds counted, in the order shown. Folders, pages, links and unknown files have no hue of their own
    /// worth a glyph here, so they count only towards the plans.
    nonisolated static let shownKinds: [NewCourseFileKind] = [.slides, .pdf, .document, .sheet, .video]

    var planCount: Int
    var kinds: [Count]

    init(planCount: Int, kinds: [Count]) {
        self.planCount = planCount
        self.kinds = kinds
    }

    init(_ entries: [NewCoursePlanEntry]) {
        planCount = entries.count
        let fileKinds = entries.flatMap(\.elements).map {
            NewCourseFileKind(fileName: $0.title ?? "", isFolder: $0.isFolder ?? false)
        }
        kinds = Self.shownKinds.compactMap { kind in
            let count = fileKinds.count { $0 == kind }
            return count > 0 ? Count(kind: kind, count: count) : nil
        }
    }

    var planText: String {
        planCount == 1 ? String(localized: "1 plan") : String(localized: "\(planCount) plans")
    }

    /// "4 plans, 2 slide decks, 6 PDFs": the whole label for VoiceOver and the header's tooltip.
    var spokenText: String {
        ([planText] + kinds.map { Self.spoken($0) }).joined(separator: ", ")
    }

    private static func spoken(_ item: Count) -> String {
        let n = item.count
        return switch item.kind {
        case .slides: n == 1 ? String(localized: "1 slide deck") : String(localized: "\(n) slide decks")
        case .pdf: n == 1 ? String(localized: "1 PDF") : String(localized: "\(n) PDFs")
        case .document: n == 1 ? String(localized: "1 document") : String(localized: "\(n) documents")
        case .sheet: n == 1 ? String(localized: "1 spreadsheet") : String(localized: "\(n) spreadsheets")
        case .video: n == 1 ? String(localized: "1 video") : String(localized: "\(n) videos")
        default: n == 1 ? String(localized: "1 file") : String(localized: "\(n) files")
        }
    }
}

/// The folded topic's contents at caption size: "4 plans" and each kind's coloured glyph with its count.
struct NewCourseTopicContentsLabel: View {
    let contents: NewCourseTopicContents
    let tokens: NewUITokens
    let past: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
            Text(contents.planText)
            ForEach(contents.kinds, id: \.kind) { item in
                HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                    Image(systemName: item.kind.symbol)
                        .font(.system(size: GlyphSize.micro))
                        .foregroundStyle(tokens.courseKindColor(item.kind, past: past))
                    Text(item.count.formatted())
                }
            }
        }
        .font(NewUITokens.font(.caption))
        .monospacedDigit()
        .foregroundStyle(past ? tokens.coursePastMuted : tokens.muted)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(contents.spokenText)
    }
}
