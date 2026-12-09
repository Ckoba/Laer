import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var pageTextFind: PageTextFind?
    @Entry var pageTextOrder: [Int] = []
}

/// Searches the native text views in a page, including formatted blocks separated by media.
@MainActor
@Observable
final class PageTextFind {
    private struct Section {
        weak var view: NSTextView?
        let order: [Int]
    }

    private struct Match: Equatable {
        let section: ObjectIdentifier
        let range: NSRange
    }

    private(set) var isOpen = false
    private(set) var query = ""
    private var matches: [Match] = []
    private var currentIndex = 0
    @ObservationIgnored private var sections: [ObjectIdentifier: Section] = [:]

    var matchCount: Int { matches.count }
    private var currentMatch: Match? { matches.indices.contains(currentIndex) ? matches[currentIndex] : nil }
    var countText: String? {
        guard isOpen, !query.isEmpty else { return nil }
        return matches.isEmpty ? String(localized: "No Results") : String(localized: "\(currentIndex + 1) of \(matches.count)")
    }

    func open() {
        guard !isOpen else { return }
        isOpen = true
        rebuild(reveal: true)
    }

    func close() {
        let current = currentMatch.flatMap { sections[$0.section]?.view }
        isOpen = false
        rebuild()
        if let current { current.window?.makeFirstResponder(current) }
    }

    func search(_ query: String) {
        self.query = query
        rebuild(reveal: true)
    }

    func step(_ direction: ReaderFind.Direction) {
        guard !matches.isEmpty else { return }
        highlight(matches[currentIndex], current: false)
        let offset = direction == .next ? 1 : -1
        currentIndex = (currentIndex + offset + matches.count) % matches.count
        highlight(matches[currentIndex], current: true)
        revealCurrent()
    }

    func updateSection(_ view: NSTextView, order: [Int]) {
        sections[ObjectIdentifier(view)] = Section(view: view, order: order)
        if isOpen, !query.isEmpty { rebuild() }
    }

    func removeSection(_ id: ObjectIdentifier) {
        sections[id] = nil
        if isOpen, !query.isEmpty { rebuild() }
    }

    private func rebuild(reveal: Bool = false) {
        let previous = currentMatch
        for match in matches {
            guard let view = sections[match.section]?.view, NSMaxRange(match.range) <= (view.textStorage?.length ?? 0)
            else { continue }
            view.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: match.range)
            view.layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: match.range)
        }
        matches = []
        currentIndex = 0
        guard isOpen, !query.isEmpty else { return }

        for (id, section) in sections.sorted(by: { $0.value.order.lexicographicallyPrecedes($1.value.order) }) {
            guard let view = section.view else { continue }
            let text = view.string as NSString
            var start = 0
            while start < text.length {
                let match = text.range(
                    of: query, options: .caseInsensitive, range: NSRange(location: start, length: text.length - start)
                )
                guard match.location != NSNotFound, match.length > 0 else { break }
                matches.append(Match(section: id, range: match))
                start = NSMaxRange(match)
            }
        }
        if !reveal, let previous, let index = matches.firstIndex(of: previous) { currentIndex = index }
        for (index, match) in matches.enumerated() { highlight(match, current: index == currentIndex) }
        if reveal || previous == nil { revealCurrent() }
    }

    /// Built once: matches always use the light find colours, whatever the appearance.
    private static let highlightAttributes: (current: [NSAttributedString.Key: Any], passive: [NSAttributedString.Key: Any]) = {
        let tokens = NewUITokens(scheme: .light)
        let text = NSColor(tokens.text)
        return ([.backgroundColor: NSColor(tokens.findCurrentMatch), .foregroundColor: text],
                [.backgroundColor: NSColor(tokens.findMatch), .foregroundColor: text])
    }()

    private func highlight(_ match: Match, current: Bool) {
        let attributes = current ? Self.highlightAttributes.current : Self.highlightAttributes.passive
        sections[match.section]?.view?.layoutManager?.addTemporaryAttributes(attributes, forCharacterRange: match.range)
    }

    private func revealCurrent() {
        guard let match = currentMatch else { return }
        sections[match.section]?.view?.scrollRangeToVisible(match.range)
    }
}
