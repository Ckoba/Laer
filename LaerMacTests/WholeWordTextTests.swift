import AppKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct WholeWordTextTests {
    private let font = NSFont.systemFont(ofSize: 13)
    private func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }

    @Test func textThatFitsStaysAsItIs() {
        #expect(WholeWordText.cut("Two short words", font: font, width: 400) == "Two short words")
        #expect(WholeWordText.cut("", font: font, width: 400) == "")
    }

    @Test(arguments: [1, 2]) func cutTextEndsOnAWholeWordAndFits(lines: Int) {
        let text = "What are the moral limits to markets - and what does the example chapter say about them in the end of it all?"
        let words = text.split(separator: " ").map(String.init)
        for room in stride(from: CGFloat(120), through: 300, by: 7) {
            let cut = WholeWordText.cut(text, font: font, width: room, lines: lines)
            guard cut != text else { continue }
            #expect(cut.hasSuffix("…"))
            let kept = cut.dropLast().split(separator: " ").map(String.init)
            #expect(kept == Array(words.prefix(kept.count)), "\(cut)")
            #expect(kept.last != "-")
            #expect(lines > 1 || width(cut) <= room)
        }
    }

    @Test func aFullStopBeforeTheCutGoes() {
        let text = "Changes to the plan etc. and a good deal more", room = width("Changes to the plan etc.…") + 4
        #expect(WholeWordText.cut(text, font: font, width: room) == "Changes to the plan etc…")
    }

    @Test func aWordWiderThanTheLineIsStillCut() {
        let cut = WholeWordText.cut(String(repeating: "m", count: 200), font: font, width: 100)
        #expect(cut.hasSuffix("…") && cut.count > 3 && width(cut) <= 100)
    }

    /// A name takes its own width where there is room for it, and else the room; what it draws ends on a whole word.
    @Test func aNameIsCutToTheRoomItIsGiven() async throws {
        let name = "Principles and practice of ecology", lead = "·  "
        let whole = WholeWordText.whole(lead + name, font: font)
        for (room, isCut) in [(whole + 40, false), (whole, false), (whole - 2, true), (120, true), (60, true)] {
            var shown: [String] = []
            let host = NSHostingView(rootView: HStack(spacing: 0) {
                WholeWordName(name: name, native: font, lead: lead) { cut in
                    let _ = shown.append(cut)
                    Text(verbatim: lead + cut)
                }
                Spacer(minLength: 0)
            }.font(.system(size: 13)).frame(width: room, height: 20))
            host.frame = CGRect(x: 0, y: 0, width: room, height: 20)
            for _ in 0..<50 where shown.isEmpty {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(5))
            }
            let last = try #require(shown.last)
            #expect((last != name) == isCut, "\(room): \(last)")
            #expect(width(lead + last) <= room)
            guard isCut else { continue }
            // Under its first word's width the word itself is cut.
            let kept = last.dropLast().split(separator: " ")
            #expect(last.hasSuffix("…") && !kept.isEmpty, "\(room): \(last)")
            if room > 100 { #expect(kept == Array(name.split(separator: " ").prefix(kept.count)), "\(last)") }
        }
        let alone = NSHostingView(rootView: WholeWordName(name: name, native: font) { Text(verbatim: $0) }.font(.system(size: 13)))
        let text = NSHostingView(rootView: Text(verbatim: name).font(.system(size: 13)))
        #expect(alone.fittingSize.height == text.fittingSize.height && abs(alone.fittingSize.width - text.fittingSize.width) <= 2)
    }

    /// One short word of a long name could be another course's, so a long word that would leave half the line empty is cut.
    @Test @MainActor func aNameThatWouldLeaveItsLineHalfEmptyKeepsSomeLettersMore() {
        let name = "Marine photosynthesis in estuaries"
        let short = NSAttributedString(string: "Marine photosynth…", attributes: [.font: font]).size().width + 3
        let cut = WholeWordText.fit(name, font: font, width: short)
        #expect(cut.hasPrefix("Marine photo") && cut.hasSuffix("…"))
        #expect(NSAttributedString(string: cut, attributes: [.font: font]).size().width <= short)
        #expect(WholeWordText.fit("Marine ecology in estuaries", font: font, width: short) == "Marine ecology in…")
    }

    /// Only the start of a long post is measured, and what is shown is the same.
    @Test func aLongTextIsCutAsAShortOne() {
        let words = String(repeating: "lecture notes ", count: 40)
        #expect(WholeWordText.cut(words, font: font, width: 300, lines: 2)
            == WholeWordText.cut(String(repeating: words, count: 20), font: font, width: 300, lines: 2))
    }
}
