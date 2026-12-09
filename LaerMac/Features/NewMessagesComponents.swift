import LaerCore
import SwiftUI

extension NewUITokens {
    /// A received bubble: a grey wash over the Messages canvas.
    var receivedBubble: Color { text.opacity(scheme == .dark ? 0.10 : 0.06) }

    /// What the signed-in person sent, and the Send button. A fixed blue, so white text on it passes
    /// 4.5:1 whatever accent the Mac uses.
    var sentBubble: Color {
        scheme == .dark ? Color(red: 0x2F / 255, green: 0x6F / 255, blue: 0xDB / 255)
                        : Color(red: 0x0B / 255, green: 0x5F / 255, blue: 0xCC / 255)
    }

    var sentInk: Color { .white }

    /// Active unread-filter icon on Messages glass, lifted in dark mode to pass 3:1 over selected glass.
    var unreadFilterBlue: Color {
        scheme == .dark ? Color(red: 0x6A / 255, green: 0xA3 / 255, blue: 0xFF / 255) : sentBubble
    }

    func messageAvatar(for seed: Int) -> (fill: Color, ink: Color) {
        (courseSwatch(at: seed).hue, scheme == .dark ? updatesCanvas : .white)
    }
}

extension View {
    /// A floating control: Liquid Glass where the system has it, else a material.
    @ViewBuilder func newMessagesGlass<S: Shape>(_ shape: S) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }
}

/// The circle beside a conversation: the person, the group's initials or a people glyph.
struct NewMessagesBadge: View {
    @Environment(\.colorScheme) private var scheme
    let badge: NewMessagesText.Badge
    let colorSeed: Int
    var size: CGFloat = 38

    var body: some View {
        let tokens = NewUITokens(scheme: scheme)
        Group {
            switch badge {
            case .person(let name, let imageURL):
                Avatar(name: name, imageURL: imageURL, size: size,
                       colors: tokens.messageAvatar(for: Avatar.tintSeed(name)))
            case .group(let initials):
                circle(tokens) { Text(initials).font(.system(size: size * 0.32, weight: .semibold)) }
            case .people:
                circle(tokens) { Image(systemName: Symbol.people).symbolRenderingMode(.hierarchical).font(.system(size: size * 0.4, weight: .regular)) }
            }
        }
        .accessibilityHidden(true)
    }

    private func circle<Content: View>(_ tokens: NewUITokens, @ViewBuilder _ content: () -> Content) -> some View {
        let colors = tokens.messageAvatar(for: colorSeed)
        return content()
            .foregroundStyle(colors.ink)
            .frame(width: size, height: size)
            .background(colors.fill, in: Circle())
    }
}
