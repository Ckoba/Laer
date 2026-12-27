import AppKit
import LaerCore
import SwiftUI

/// Sendable text and previews prepared before handing the blocks to AppKit.
struct ParsedRichText: Sendable {
    let blocks: [RichBlock]
    let preview: String

    init(html: String) {
        blocks = RichText.blocks(fromHTML: html)
        preview = RichText.preview(blocks)
    }

    func inlinePreview() -> AttributedString {
        var result = AttributedString()
        for block in blocks {
            let runs: [RichRun]
            switch block {
            case .heading(_, let r), .paragraph(let r), .quote(let r): runs = r
            case .listItem(let ordered, let number, _, let r):
                runs = (number.map { [RichRun(text: ordered ? "\($0). " : "\u{2022} ")] } ?? []) + r
            case .table(let rows): runs = rows.flatMap { $0.flatMap { $0.runs + [RichRun(text: " ")] } }
            case .code(let text): runs = [RichRun(text: text)]
            case .image(_, let alt): runs = alt.map { [RichRun(text: $0)] } ?? []
            case .embed, .media, .rule: runs = []
            }
            guard !runs.isEmpty else { continue }
            if !result.characters.isEmpty { result += AttributedString("\n") }
            for run in runs {
                var part = AttributedString(run.text)
                var intent: InlinePresentationIntent = []
                if run.bold { intent.insert(.stronglyEmphasized) }
                if run.italic { intent.insert(.emphasized) }
                if run.code { intent.insert(.code) }
                if !intent.isEmpty { part.inlinePresentationIntent = intent }
                if run.underline { part.underlineStyle = .single }
                if run.strikethrough { part.strikethroughStyle = .single }
                result += part
            }
        }
        return result
    }
}

/// The surface course text sits on, which decides its colours.
enum RichTextTone: Hashable {
    /// The page or a neutral card.
    case page
    /// The accent fill of a message the signed-in person sent.
    case onAccent
    case updates
    /// The redesigned material reader.
    case reader
    /// White on the fixed blue of a message the signed-in person sent in the redesigned Messages page.
    case sentMessage

    /// Redesigned screens set text at 14 and show no focus ring.
    var usesRedesignedTypography: Bool { self == .updates || self == .reader || self == .sentMessage }
}

enum RichImagePresentation: Equatable {
    case loading
    case inline(NSImage)
    case link
}

/// Course text as one attributed string, so a single text view holds the whole body and selection,
/// ⌘A and copying run across every paragraph, list and heading. Built from `RichText` blocks only:
/// nothing here reads HTML, runs a web view or loads a resource.
@MainActor
enum RichTextLayout {
    static let bodySize: CGFloat = 13
    static let headingSize: CGFloat = 15
    /// The indent per list level, and the column a list marker sits in.
    static let listIndent: CGFloat = 18
    static let markerColumn: CGFloat = 20

    struct Colors {
        var text: NSColor
        var muted: NSColor
        var fill: NSColor
        var rule: NSColor

        init(_ tone: RichTextTone) {
            switch tone {
            case .page, .updates, .reader:
                text = NSColor(Color.text)
                muted = NSColor(Color.textMuted)
                fill = NSColor(Color.raised)
                rule = NSColor(Color.borderStrong)
            case .sentMessage:
                text = .white
                muted = NSColor.white.withAlphaComponent(0.8)
                fill = NSColor.white.withAlphaComponent(0.14)
                rule = NSColor.white.withAlphaComponent(0.45)
            case .onAccent:
                let ink = accentInkIsDark ? NSColor(white: 0.08, alpha: 1) : NSColor.white
                text = ink
                muted = ink.withAlphaComponent(0.8)
                fill = ink.withAlphaComponent(0.14)
                rule = ink.withAlphaComponent(0.45)
            }
        }
    }

    /// True when the person's accent is light enough (yellow, orange, green) that white text on it
    /// would be hard to read, so text on the accent fill turns near-black instead.
    nonisolated static var accentInkIsDark: Bool {
        guard let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return false }
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(accent.redComponent) + 0.7152 * linear(accent.greenComponent) + 0.0722 * linear(accent.blueComponent)
        return luminance > 0.3
    }

    static func attributed(_ blocks: [RichBlock], tone: RichTextTone, images: [String: RichImagePresentation] = [:]) -> NSAttributedString {
        let colors = Colors(tone)
        let bodySize = tone.usesRedesignedTypography ? NewUITokens.TextSize.content.rawValue : Self.bodySize
        let body = NSFont.systemFont(ofSize: bodySize)
        let output = NSMutableAttributedString()
        var quoteBlock: NSTextBlock?
        for (index, block) in blocks.enumerated() {
            let isLast = index == blocks.count - 1
            let next = isLast ? nil : blocks[index + 1]
            if case .quote = block {} else { quoteBlock = nil }
            switch block {
            case .heading(let level, let runs):
                let size: CGFloat = level <= 2 ? headingSize : bodySize
                let style = paragraph(after: block, next: next)
                if index > 0 { style.paragraphSpacingBefore = Space.s4 }
                output.append(text(runs, base: .systemFont(ofSize: size, weight: .semibold), colors: colors, style: style))
            case .paragraph(let runs):
                output.append(text(runs, base: body, colors: colors, style: paragraph(after: block, next: next), images: images))
            case .listItem(let ordered, let number, let depth, let runs):
                let style = paragraph(after: block, next: next)
                let indent = CGFloat(depth) * listIndent
                style.firstLineHeadIndent = indent
                style.headIndent = indent + markerColumn
                style.tabStops = [NSTextTab(textAlignment: .left, location: indent + markerColumn)]
                let marker = number.map { ordered ? "\($0)." : ["\u{2022}", "\u{25E6}", "\u{25AA}"][min(depth, 2)] } ?? ""
                let line = NSMutableAttributedString(string: marker + "\t", attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: bodySize, weight: .regular),
                    .foregroundColor: colors.muted,
                    .paragraphStyle: style,
                ])
                line.append(text(runs, base: body, colors: colors, style: style))
                output.append(line)
            case .quote(let runs):
                // Consecutive quote paragraphs share one block, so the bar runs down all of them.
                let block = quoteBlock ?? {
                    let made = fullWidthBlock()
                    made.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
                    made.setBorderColor(colors.rule, for: .minX)
                    made.setWidth(Space.s12, type: .absoluteValueType, for: .padding, edge: .minX)
                    return made
                }()
                quoteBlock = block
                let style = paragraph(after: .quote(runs), next: next)
                style.textBlocks = [block]
                if case .quote = next {} else if !isLast { block.setWidth(Space.s8, type: .absoluteValueType, for: .margin, edge: .maxY) }
                style.paragraphSpacing = { if case .quote = next { return Space.s8 } else { return 0 } }()
                output.append(text(runs, base: body, colors: colors, style: style, muted: true))
            case .code(let code):
                let block = fullWidthBlock()
                block.backgroundColor = colors.fill
                block.setWidth(Space.s8, type: .absoluteValueType, for: .padding)
                if !isLast { block.setWidth(Space.s8, type: .absoluteValueType, for: .margin, edge: .maxY) }
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                output.append(NSAttributedString(string: code, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                    .foregroundColor: colors.text,
                    .paragraphStyle: style,
                ]))
            case .image(let source, let alt):
                output.append(imageLine(source, alt: alt, presentation: images[source, default: .link], colors: colors,
                                        style: paragraph(after: block, next: next)))
            case .embed(let source):
                output.append(linkLine(title: String(localized: "Embedded content"), source: source, symbol: Symbol.link,
                                       colors: colors, style: paragraph(after: block, next: next)))
            case .media:
                break
            case .table(let rows):
                output.append(table(rows, body: body, colors: colors, images: images, isLast: isLast))
                continue
            case .rule:
                let block = fullWidthBlock()
                block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                block.setBorderColor(colors.rule, for: .maxY)
                block.setWidth(Space.s4, type: .absoluteValueType, for: .margin, edge: .minY)
                if !isLast { block.setWidth(Space.s12, type: .absoluteValueType, for: .margin, edge: .maxY) }
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.minimumLineHeight = 1
                style.maximumLineHeight = 1
                output.append(NSAttributedString(string: "\u{00A0}", attributes: [.font: NSFont.systemFont(ofSize: 1), .paragraphStyle: style]))
            }
            if !isLast {
                // The paragraph break carries its paragraph's style, so the block keeps its spacing.
                var attributes = output.length > 0 ? output.attributes(at: output.length - 1, effectiveRange: nil) : [:]
                attributes[.link] = nil
                attributes[.toolTip] = nil
                attributes[.attachment] = nil
                output.append(NSAttributedString(string: "\n", attributes: attributes))
            }
        }
        return output
    }

    private static var body: NSFont { .systemFont(ofSize: bodySize) }

    /// A text block across the whole width. Without a content width, TextKit lays the text out
    /// but draws none of the block's border, background or margins.
    private static func fullWidthBlock() -> NSTextBlock {
        let block = NSTextBlock()
        block.setContentWidth(100, type: .percentageValueType)
        return block
    }

    /// Space below a block: tight between items of one list, a paragraph's worth elsewhere.
    private static func paragraph(after block: RichBlock, next: RichBlock?) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = Type.bodyLineSpacing
        switch (block, next) {
        case (_, nil): style.paragraphSpacing = 0
        case (.listItem, .listItem?): style.paragraphSpacing = Space.s4
        case (.heading, _): style.paragraphSpacing = Space.s4
        default: style.paragraphSpacing = Space.s8
        }
        return style
    }

    private static func text(
        _ runs: [RichRun], base: NSFont, colors: Colors, style: NSParagraphStyle,
        images: [String: RichImagePresentation] = [:], muted: Bool = false
    ) -> NSAttributedString {
        let output = NSMutableAttributedString()
        for run in runs {
            if let source = run.imageSource {
                output.append(imageLine(source, alt: run.text, presentation: images[source, default: .link], colors: colors, style: style))
                continue
            }
            // A line break inside a block stays inside its paragraph, so it gets no paragraph spacing.
            let string = run.text.replacingOccurrences(of: "\n", with: "\u{2028}")
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font(for: run, base: base),
                .foregroundColor: muted ? colors.muted : colors.text,
                .paragraphStyle: style,
            ]
            if run.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if run.strikethrough { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link {
                attributes[.link] = link
                attributes[.toolTip] = link
            }
            output.append(NSAttributedString(string: string, attributes: attributes))
        }
        return output
    }

    private static func font(for run: RichRun, base: NSFont) -> NSFont {
        if run.code { return .monospacedSystemFont(ofSize: base.pointSize - 1, weight: .regular) }
        var font = base
        if run.bold { font = .systemFont(ofSize: base.pointSize, weight: base.pointSize >= headingSize ? .bold : .semibold) }
        if run.italic {
            font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.italic), size: font.pointSize) ?? font
        }
        return font
    }

    private static func linkLine(title: String, source: String, symbol: String, colors: Colors, style: NSParagraphStyle) -> NSAttributedString {
        let line = NSMutableAttributedString()
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular)) {
            let attachment = NSTextAttachment()
            attachment.image = image
            line.append(NSAttributedString(attachment: attachment))
            line.append(NSAttributedString(string: " "))
        }
        line.append(NSAttributedString(string: title))
        line.addAttributes([
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: colors.muted,
            .paragraphStyle: style,
            .link: source,
            .toolTip: String(localized: "Open on the website"),
        ], range: NSRange(location: 0, length: line.length))
        return line
    }

    private static func imageLine(
        _ source: String, alt: String?, presentation: RichImagePresentation, colors: Colors, style: NSParagraphStyle
    ) -> NSAttributedString {
        let title = alt.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Image")
        let image: NSImage
        var border: NSColor?
        switch presentation {
        case .link:
            return linkLine(title: title, source: source, symbol: Symbol.photo, colors: colors, style: style)
        case .loading:
            guard let placeholder = NSImage(systemSymbolName: Symbol.photo, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: bodySize, weight: .regular))?
                .withSymbolConfiguration(.init(paletteColors: [colors.muted])) else { return NSAttributedString() }
            image = placeholder
        case .inline(let picture):
            image = picture
            border = colors.rule
        }
        let attachment = NSTextAttachment()
        attachment.attachmentCell = RichImageAttachmentCell(image, label: title, border: border)
        let line = NSMutableAttributedString(attachment: attachment)
        line.addAttributes([.paragraphStyle: style, .font: body, .toolTip: title], range: NSRange(location: 0, length: line.length))
        return line
    }

    private static func table(_ rows: [[RichTableCell]], body: NSFont, colors: Colors,
                              images: [String: RichImagePresentation], isLast: Bool) -> NSAttributedString {
        let columns = rows.map(\.count).max() ?? 1
        let table = NSTextTable()
        table.numberOfColumns = columns
        table.collapsesBorders = true
        table.hidesEmptyCells = false
        table.setContentWidth(100, type: .percentageValueType)
        if !isLast { table.setWidth(Space.s8, type: .absoluteValueType, for: .margin, edge: .maxY) }
        let output = NSMutableAttributedString()
        for (rowIndex, row) in rows.enumerated() {
            for column in 0..<columns {
                let cell = column < row.count ? row[column] : RichTableCell(runs: [])
                let block = NSTextTableBlock(table: table, startingRow: rowIndex, rowSpan: 1, startingColumn: column, columnSpan: 1)
                block.setWidth(1, type: .absoluteValueType, for: .border)
                block.setBorderColor(colors.rule)
                block.setWidth(Space.s6, type: .absoluteValueType, for: .padding)
                if cell.isHeader { block.backgroundColor = colors.fill }
                let style = NSMutableParagraphStyle()
                style.lineSpacing = Type.bodyLineSpacing
                style.textBlocks = [block]
                let base: NSFont = cell.isHeader ? .systemFont(ofSize: body.pointSize, weight: .semibold) : body
                output.append(text(cell.runs, base: base, colors: colors, style: style, images: images))
                // Every cell is its own paragraph.
                output.append(NSAttributedString(string: "\n", attributes: [.font: base, .paragraphStyle: style]))
            }
        }
        return output
    }
}

/// One attachment can be measured in both TextKit containers without mutating its intrinsic size.
final class RichImageAttachmentCell: NSTextAttachmentCell {
    private let intrinsicSize: CGSize
    private let label: String
    /// A picture from the post gets rounded corners and this hairline, so a white one on a dark page does not
    /// look pasted on. The placeholder symbol has none.
    private let border: NSColor?

    init(_ image: NSImage, label: String, border: NSColor? = nil) {
        intrinsicSize = image.size
        self.label = label
        self.border = border
        super.init(imageCell: image)
    }

    required init(coder: NSCoder) { fatalError("Use init(_:) for course images") }

    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { label }

    override func cellFrame(
        for textContainer: NSTextContainer, proposedLineFragment lineFragment: NSRect,
        glyphPosition position: NSPoint, characterIndex: Int
    ) -> NSRect {
        let width = max(0, min(intrinsicSize.width, lineFragment.width, Size.readingColumn))
        return NSRect(x: 0, y: 0, width: width, height: intrinsicSize.height * (width / intrinsicSize.width))
    }

    override func draw(withFrame frame: NSRect, in controlView: NSView?) {
        guard let border else {
            image?.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return
        }
        let outline = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: Radius.m, yRadius: Radius.m)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: frame, xRadius: Radius.m, yRadius: Radius.m).addClip()
        image?.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        border.setStroke()
        outline.lineWidth = 1
        outline.stroke()
    }
}

/// A read-only text view that holds a whole body of course text.
final class RichNSTextView: NSTextView {
    /// True where links are tab stops of their own, drawn with the redesign's grey focus fill
    /// instead of a ring around the whole body.
    var focusesLinks = false
    private(set) var focusedLinkRange: NSRange?
    var fold: FoldClick?

    override func mouseDown(with event: NSEvent) {
        press(event, folding: fold) { super.mouseDown(with: $0) }
    }

    /// The link runs in reading order, one range per link.
    private var linkRanges: [NSRange] {
        guard let storage = textStorage else { return [] }
        var ranges: [NSRange] = []
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value != nil { ranges.append(range) }
        }
        return ranges
    }

    func setFocusedLink(_ range: NSRange?) {
        if let old = focusedLinkRange {
            layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: old)
        }
        focusedLinkRange = range
        guard let range, let layoutManager else { return }
        let scheme: ColorScheme = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        layoutManager.addTemporaryAttribute(.backgroundColor, value: NSColor(NewUITokens(scheme: scheme).focus),
                                            forCharacterRange: range)
        scrollRangeToVisible(range)
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        guard focusesLinks else { return true }
        switch window?.keyViewSelectionDirection {
        case .selectingNext: setFocusedLink(linkRanges.first)
        case .selectingPrevious: setFocusedLink(linkRanges.last)
        default: break
        }
        return true
    }

    override func resignFirstResponder() -> Bool {
        setFocusedLink(nil)
        return super.resignFirstResponder()
    }

    /// Moves to the next or previous link, or reports false when the body has none left in that direction.
    private func moveLinkFocus(forward: Bool) -> Bool {
        guard focusesLinks else { return false }
        let ranges = linkRanges
        let next: NSRange?
        if let current = focusedLinkRange, let index = ranges.firstIndex(of: current) {
            next = forward ? ranges.dropFirst(index + 1).first : ranges.prefix(index).last
        } else {
            next = forward ? ranges.first : ranges.last
        }
        guard let next else { return false }
        setFocusedLink(next)
        return true
    }

    override func insertTab(_ sender: Any?) {
        if !moveLinkFocus(forward: true) { window?.selectNextKeyView(self) }
    }

    override func insertBacktab(_ sender: Any?) {
        if !moveLinkFocus(forward: false) { window?.selectPreviousKeyView(self) }
    }

    override func keyDown(with event: NSEvent) {
        let isActivation = event.charactersIgnoringModifiers == " " || event.keyCode == 36 || event.keyCode == 76
        if focusesLinks, isActivation, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let range = focusedLinkRange, let link = textStorage?.attribute(.link, at: range.location, effectiveRange: nil) {
            _ = delegate?.textView?(self, clickedOnLink: link, at: range.location)
            return
        }
        super.keyDown(with: event)
    }

    /// The scroll view around the page scrolls; this view never does.
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }

    override func layout() {
        super.layout()
        // The container is as wide as the view and never clips: SwiftUI has already sized the
        // view to the text's full height.
        if let container = textContainer,
           container.size.width != bounds.width || container.size.height < CGFloat.greatestFiniteMagnitude / 2 {
            container.size = NSSize(width: bounds.width, height: .greatestFiniteMagnitude)
        }
    }

    /// Copies keep the author's formatting but not the theme's colours, so text pasted into a light
    /// document is not white from a dark-mode copy.
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let storage = textStorage else { return super.writeSelection(to: pboard, types: types) }
        let copy = NSMutableAttributedString()
        for range in selectedRanges.map(\.rangeValue) where range.length > 0 {
            if copy.length > 0 { copy.append(NSAttributedString(string: "\n")) }
            copy.append(storage.attributedSubstring(from: range))
        }
        guard copy.length > 0 else { return false }
        let whole = NSRange(location: 0, length: copy.length)
        copy.removeAttribute(.foregroundColor, range: whole)
        copy.removeAttribute(.backgroundColor, range: whole)
        copy.removeAttribute(.toolTip, range: whole)
        copy.mutableString.replaceOccurrences(of: "\u{2028}", with: "\n", options: [], range: whole)
        pboard.declareTypes([.rtf, .string], owner: nil)
        if let rtf = copy.rtf(from: NSRange(location: 0, length: copy.length), documentAttributes: [:]) {
            pboard.setData(rtf, forType: .rtf)
        }
        pboard.setString(copy.string, forType: .string)
        return true
    }
}

/// One `RichNSTextView` sized to its text for the width SwiftUI offers.
struct CourseRichTextBody: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageTextOrder) private var pageTextOrder
    @State private var loaded: [URL: RichImagePresentation] = [:]
    @State private var loadedRequest: ImageRequest?
    @State private var contentMemo = Memo<ContentKey, (sources: [String: URL], parts: [Part])>()
    let blocks: [RichBlock]
    let tone: RichTextTone
    let hugsWidth: Bool
    let site: URL?
    let mediaBase: URL?
    let mediaWebsite: URL?
    let openSiteViewer: (() -> Void)?
    var refreshSignedLink: ((String) async -> String?)? = nil
    let open: (String) -> Void

    private enum Part {
        case text([RichBlock])
        case media(CourseMedia, website: URL?, title: String?)
    }

    private struct ContentKey: Equatable {
        let blocks: [RichBlock]
        let site: URL?
        let mediaBase: URL?
        let mediaWebsite: URL?
    }

    private struct ImageRequest: Equatable {
        let account: String
        let generation: Int
        let urls: Set<URL>
    }

    var body: some View {
        let key = ContentKey(blocks: blocks, site: site, mediaBase: mediaBase, mediaWebsite: mediaWebsite)
        let (sources, parts) = contentMemo.value(for: key) { (imageSources(), self.parts()) }
        if !sources.isEmpty, let account = CourseImageLoader.accountKey(model) {
            let request = ImageRequest(account: account, generation: model.authGeneration, urls: Set(sources.values))
            content(parts, images: presentations(sources, request: request))
                .task(id: request) { await loadImages(request) }
        } else {
            content(parts, images: [:])
        }
    }

    @ViewBuilder
    private func content(_ parts: [Part], images: [String: RichImagePresentation]) -> some View {
        if parts.count == 1, case .text(let text) = parts[0] {
            RichTextBody(blocks: text, tone: tone, hugsWidth: hugsWidth, images: images, open: open)
        } else {
            VStack(alignment: .leading, spacing: Space.s12) {
                ForEach(Array(parts.enumerated()), id: \.offset) { offset, part in
                    switch part {
                    case .text(let text):
                        RichTextBody(blocks: text, tone: tone, hugsWidth: hugsWidth, images: images, open: open)
                            .environment(\.pageTextOrder, pageTextOrder + [offset])
                            .transformEnvironment(\.foldClick) { if offset > 0 { $0 = nil } }
                    case .media(let media, let website, let title):
                        CourseMediaView(media: media, website: website, title: title, openSiteViewer: openSiteViewer,
                                        refreshSignedLink: refreshSignedLink)
                            .id(media)
                    }
                }
            }
        }
    }

    private func imageSources() -> [String: URL] {
        guard let site else { return [:] }
        var sources: [String: URL] = [:]
        for block in blocks {
            let addresses: [String]
            switch block {
            case .image(let source, _): addresses = [source]
            case .paragraph(let runs): addresses = runs.compactMap(\.imageSource)
            case .table(let rows): addresses = rows.flatMap { $0.flatMap { $0.runs.compactMap(\.imageSource) } }
            default: continue
            }
            for source in addresses where !ContentBlock.isRedactedLink(source) {
                sources[source] = CourseImageSource.inlineURL(source, base: mediaBase ?? site, site: site)
            }
        }
        return sources
    }

    private func presentations(_ sources: [String: URL], request: ImageRequest) -> [String: RichImagePresentation] {
        return sources.mapValues { url in
            if loadedRequest == request, let result = loaded[url] { return result }
            if let image = CourseImageLoader.shared.cachedImage(url, account: request.account) { return .inline(image) }
            return .loading
        }
    }

    private func loadImages(_ request: ImageRequest) async {
        loaded = [:]
        loadedRequest = request
        await withTaskGroup(of: (URL, NSImage?).self) { group in
            let model = self.model
            for url in request.urls {
                group.addTask { (url, await CourseImageLoader.shared.image(url, account: request.account, model: model)) }
            }
            for await (url, image) in group {
                guard !Task.isCancelled else { return }
                loaded[url] = image.map(RichImagePresentation.inline) ?? .link
            }
        }
    }

    private func parts() -> [Part] {
        guard let site else { return [.text(blocks)] }
        let base = mediaBase ?? site
        var parts: [Part] = []
        var text: [RichBlock] = []
        for block in blocks {
            let found: (CourseMedia, String?)?
            var title: String?
            switch block {
            case .embed(let source):
                found = (CourseMedia.embedded(source, base: base, site: site), source)
            case .media(let sources, let kind):
                found = (CourseMedia.direct(sources: sources, kind: kind, base: base, site: site), sources.first)
            case .paragraph(let runs) where runs.count == 1:
                // A standalone link to an attached media file is also playable.
                if let run = runs.first, let source = run.link {
                    let link = CourseMedia.embedded(source, base: base, site: site)
                    if case .file = link {
                        found = (link, source)
                        title = run.text
                    } else if let kind = CourseMedia.fileKind(extension: (run.text as NSString).pathExtension) {
                        let direct = CourseMedia.direct(sources: [source], kind: kind, base: base, site: site)
                        if case .file = direct {
                            found = (direct, source)
                            title = run.text
                        } else { found = nil }
                    } else { found = nil }
                } else { found = nil }
            default:
                found = nil
            }
            guard let (media, source) = found else {
                text.append(block)
                continue
            }
            if !text.isEmpty { parts.append(.text(text)); text = [] }
            let link = source.flatMap { source -> URL? in
                guard !source.isEmpty, !ContentBlock.isRedactedLink(source),
                      let url = URL(string: source, relativeTo: base)?.absoluteURL,
                      ["http", "https"].contains(url.scheme) else { return nil }
                return url
            }
            parts.append(.media(media, website: mediaWebsite ?? link, title: title))
        }
        if !text.isEmpty || parts.isEmpty { parts.append(.text(text)) }
        return parts
    }
}

struct RichTextBody: NSViewRepresentable {
    @Environment(\.foldClick) private var foldClick
    @Environment(\.pageTextFind) private var pageTextFind
    @Environment(\.pageTextOrder) private var pageTextOrder
    let blocks: [RichBlock]
    let tone: RichTextTone
    /// True to take only as much width as the longest line, as a message bubble does.
    let hugsWidth: Bool
    var images: [String: RichImagePresentation] = [:]
    let open: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> RichNSTextView {
        let view = RichNSTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.importsGraphics = false
        view.allowsUndo = false
        view.drawsBackground = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainerInset = .zero
        view.isAutomaticLinkDetectionEnabled = false
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.size = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: RichNSTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.open = open
        view.fold = foldClick
        let key = Coordinator.Key(blocks: blocks, images: images, tone: tone, darkInk: tone == .onAccent && RichTextLayout.accentInkIsDark)
        if coordinator.key != key || coordinator.find !== pageTextFind || coordinator.findOrder != pageTextOrder {
            coordinator.updateFind(pageTextFind, order: pageTextOrder, view: view)
        }
        guard coordinator.key != key else { return }
        coordinator.key = key
        let text = RichTextLayout.attributed(blocks, tone: tone, images: images)
        let selection = view.string == text.string ? view.selectedRanges : []
        view.setFocusedLink(nil)
        view.focusesLinks = tone.usesRedesignedTypography
        view.textStorage?.setAttributedString(text)
        if !selection.isEmpty { view.selectedRanges = selection }
        coordinator.measure.setAttributedString(text)
        coordinator.heights = [:]
        let colors = RichTextLayout.Colors(tone)
        // Links read by underline, not hue.
        view.linkTextAttributes = [
            .foregroundColor: colors.text,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        // The system highlight would vanish on the accent fill.
        switch tone {
        case .page:
            view.selectedTextAttributes = [.backgroundColor: NSColor.selectedTextBackgroundColor]
        case .onAccent, .sentMessage:
            view.selectedTextAttributes = [.backgroundColor: colors.text.withAlphaComponent(0.3)]
        case .updates, .reader:
            view.selectedTextAttributes = [.backgroundColor: colors.text.withAlphaComponent(0.18)]
        }
        view.focusRingType = tone.usesRedesignedTypography ? .none : .default
    }

    static func dismantleNSView(_ view: RichNSTextView, coordinator: Coordinator) {
        coordinator.updateFind(nil, order: [], view: view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RichNSTextView, context: Context) -> CGSize? {
        // No width offered (an ideal size): lay out at the reading width and report what that needs.
        let offered = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let width = max(offered ?? Size.readingColumn, 60)
        let used = context.coordinator.size(forWidth: width)
        return CGSize(width: hugsWidth || offered == nil ? min(width, used.width) : width, height: used.height)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private(set) weak var find: PageTextFind?
        private(set) var findOrder: [Int] = []
        private var findUpdate: Task<Void, Never>?

        func updateFind(_ find: PageTextFind?, order: [Int], view: RichNSTextView) {
            findUpdate?.cancel()
            let previous = self.find
            self.find = find
            findOrder = order
            guard previous != nil || find != nil else { return }
            let id = ObjectIdentifier(view)
            findUpdate = Task { [weak view, weak find, weak previous] in
                guard !Task.isCancelled else { return }
                if previous !== find { previous?.removeSection(id) }
                if let view { find?.updateSection(view, order: order) }
            }
        }
        struct Key: Equatable {
            var blocks: [RichBlock]
            var images: [String: RichImagePresentation]
            var tone: RichTextTone
            var darkInk: Bool
        }

        var key: Key?
        var open: (String) -> Void = { _ in }
        var heights: [CGFloat: CGSize] = [:]
        /// A second layout stack for measuring, so asking for a size never disturbs what is on screen.
        let measure = NSTextStorage()
        private let manager = NSLayoutManager()
        private let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))

        override init() {
            super.init()
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            measure.addLayoutManager(manager)
        }

        func size(forWidth width: CGFloat) -> CGSize {
            let rounded = width.rounded(.down)
            if let hit = heights[rounded] { return hit }
            container.size = NSSize(width: rounded, height: .greatestFiniteMagnitude)
            manager.ensureLayout(for: container)
            var used = manager.usedRect(for: container)
            // A trailing newline (after a table) leaves an empty last line; it is not content.
            let extra = manager.extraLineFragmentUsedRect
            if measure.length > 0, !extra.isEmpty { used.size.height -= extra.height }
            let result = CGSize(width: ceil(used.width), height: ceil(max(used.height, 0)))
            heights[rounded] = result
            return result
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let url = link as? URL { open(url.absoluteString) } else if let string = link as? String { open(string) }
            return true
        }
    }
}
