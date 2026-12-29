import Foundation

/// Text as people type it when they search: without case, accents or letters a keyboard may lack.
public enum TextFold {
    /// Letters that diacritic folding keeps whole, so "o" finds "ø" and "ae" finds "æ".
    static let letters: [Character: String] = [
        "ø": "o", "æ": "ae", "œ": "oe", "ß": "ss", "ł": "l", "đ": "d", "þ": "th",
    ]

    public static func fold(_ text: String) -> String {
        spellingOutLetters(in: text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil))
    }

    /// `folded` is already in lower case and without accents.
    static func spellingOutLetters(in folded: String) -> String {
        guard !folded.utf8.allSatisfy({ $0 < 0x80 }), folded.contains(where: { letters[$0] != nil }) else { return folded }
        return folded.reduce(into: "") { $0 += letters[$1] ?? String($1) }
    }
}
