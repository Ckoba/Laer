import AppKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct NewMessagesTokenTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func messageColorsMeetContrastTargets(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        let surface = try rgb(tokens.updatesCanvas)
        let received = try rgb(tokens.receivedBubble, over: surface)
        let sent = try rgb(tokens.sentBubble)

        expectContrast(try rgb(tokens.text, over: received), received, 4.5, "Text in a received bubble")
        expectContrast(try rgb(tokens.text, over: surface), surface, 4.5, "Text on the Messages canvas")
        expectContrast(try rgb(tokens.muted, over: surface), surface, 4.5, "Secondary text on the Messages canvas")
        expectContrast(try rgb(tokens.sentInk, over: sent), sent, 4.5, "Text in a sent bubble")
        expectContrast(sent, surface, scheme == .dark ? 3 : 4.5, "Sent bubble and send button on the canvas")
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func avatarsMeetContrastTargetsInEveryConversationRowState(scheme: ColorScheme) throws {
        let tokens = NewUITokens(scheme: scheme)
        let surface = try rgb(tokens.updatesCanvas)
        let states: [(String, Color)] = [
            ("resting", .clear), ("hovered", tokens.hover), ("focused", tokens.focus),
            ("pressed", tokens.press), ("selected", tokens.selection), ("focused selection", tokens.focusedSelection),
        ]
        for seed in tokens.coursePalette.indices {
            let avatar = tokens.messageAvatar(for: seed)
            let fill = try rgb(avatar.fill, over: surface)
            expectContrast(try rgb(avatar.ink, over: fill), fill, 4.5, "Avatar initials \(seed + 1)")
            for (state, overlay) in states {
                let row = try rgb(overlay, over: surface)
                expectContrast(try rgb(avatar.fill, over: row), row, 3, "Avatar \(seed + 1) against a \(state) row")
            }
        }
    }

    private func rgb(_ color: Color, over background: [Double]? = nil) throws -> [Double] {
        let value = try #require(NSColor(color).usingColorSpace(.sRGB))
        let channels = [value.redComponent, value.greenComponent, value.blueComponent].map(Double.init)
        let alpha = Double(value.alphaComponent)
        guard let background else { return channels }
        return zip(channels, background).map { $0 * alpha + $1 * (1 - alpha) }
    }

    private func expectContrast(_ a: [Double], _ b: [Double], _ minimum: Double, _ role: String) {
        func luminance(_ channels: [Double]) -> Double {
            let linear = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let first = luminance(a), second = luminance(b)
        let contrast = (max(first, second) + 0.05) / (min(first, second) + 0.05)
        #expect(contrast >= minimum, "\(role) has \(contrast):1 contrast, needs \(minimum):1")
    }
}
