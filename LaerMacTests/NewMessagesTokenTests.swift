import AppKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct NewMessagesTokenTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func messageColorsMeetContrastTargets(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        let surface = try SRGB(tokens.canvas)
        let received = try SRGB(tokens.receivedBubble).over(surface)
        let sent = try SRGB(tokens.sentBubble)

        expectContrast(try SRGB(tokens.text).over(received), received, 4.5, "Text in a received bubble")
        expectContrast(try SRGB(tokens.sentInk).over(sent), sent, 4.5, "Text in a sent bubble")
        expectContrast(sent, surface, scheme == .dark ? 3 : 4.5, "Sent bubble and send button on the canvas")
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func avatarInitialsMeetContrastTargets(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme, increaseContrast: false, reduceTransparency: false)
        for seed in tokens.personPalette.indices {
            let avatar = tokens.messageAvatar(for: seed), fill = try SRGB(avatar.fill)
            #expect(fill.alpha == 1, "The row under a circle must not change its contrast")
            expectContrast(try SRGB(avatar.ink).over(fill), fill, 4.5, "Avatar initials \(seed + 1)")
        }
    }

    /// The pale circle does not stand 3:1 from its row, so Increase Contrast makes it solid.
    @Test(arguments: [ColorScheme.light, .dark])
    func withIncreasedContrastAvatarsStandOutInEveryConversationRowState(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme, increaseContrast: true, reduceTransparency: false)
        let surface = try SRGB(tokens.canvas)
        let states: [(String, Color)] = [
            ("resting", .clear), ("hovered", tokens.hover), ("focused", tokens.focus),
            ("pressed", tokens.press), ("selected", tokens.selection), ("focused selection", tokens.focusedSelection),
        ]
        for seed in tokens.personPalette.indices {
            let avatar = tokens.messageAvatar(for: seed)
            let fill = try SRGB(avatar.fill).over(surface)
            expectContrast(try SRGB(avatar.ink).over(fill), fill, 4.5, "Avatar initials \(seed + 1)")
            for (state, overlay) in states {
                let row = try SRGB(overlay).over(surface)
                expectContrast(try SRGB(avatar.fill).over(row), row, 3, "Avatar \(seed + 1) against a \(state) row")
            }
        }
    }
}
