import SwiftUI

/// The New tab's search field: it opens the command palette when clicked.
struct SearchFieldButton: View {
    let action: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
        NewHomeButton(shaped: true, radius: Radius.m, action: action) {
            HStack(spacing: Space.s6) {
                Image(systemName: Symbol.search)
                    .font(.system(size: GlyphSize.micro, weight: .medium))
                    .accessibilityHidden(true)
                Text("Search")
                    .font(Type.captionEmphasis)
                    .lineLimit(1)
                Spacer(minLength: Space.s8)
                if let keys = model.shortcuts.binding(for: .search)?.glyphs {
                    Text(keys)
                        .font(Type.t11)
                        .foregroundStyle(Color.textFaint)
                }
            }
            .foregroundStyle(Color.textMuted)
            .padding(.horizontal, Space.s8 + Space.s2)
            .frame(height: Size.control)
        }
        .background(shape.fill(Color.hover))
        .help(model.shortcuts.hint("Search", .search))
        .accessibilityLabel("Search")
        .accessibilityIdentifier("newTab.search")
    }
}
