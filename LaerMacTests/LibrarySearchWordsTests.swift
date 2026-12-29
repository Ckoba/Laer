import Testing
@testable import Laer

struct LibrarySearchWordsTests {
    /// The shapes teachers write, with works that do not exist.
    @Test(arguments: [
        ("Author, A. (2020), Example Book, pp. 1-10", "Author Example Book"),
        ("Tern, B., & Skua, C. D. (2006a). Counting gulls in a storm: a method. Journal of Shore Studies, 14(3), 137-158.",
         "Tern Counting gulls in a storm a method"),
        ("- Ærø, J. & L. Vig. 2002. Søer uden bund: En ‘ny’ måde at måle på, Tidsskrift for Vand 48(1): 1-49; læs s. 1-10 (www.) (9 s.)",
         "Ærø Søer uden bund En ny måde at måle på Tidsskrift for Vand"),
        ("Plover-Finch, G. (2015), ‘The Return of the Tide,’ in Heron, P., eds, The Politics of Water, pp. 157-177. (20)",
         "Plover-Finch The Return of the Tide"),
        ("Plover-Finch, G. (2009), The Slow River: Women’s Work at Sea, ch. 5: ‘Nets,’ Example Press, only pp 77-104. (27)",
         "Plover-Finch The Slow River Women’s Work at Sea"),
        ("Tern-Sand et al. 2019. Harbours and Towns. Example University Press, s.17-33 og 40-49 (vedlagt)", "Tern-Sand Harbours and Towns"),
        ("Skua (2020), ch. 13 (T 18 pp)", "Skua 2020"),
        ("Readings: Skua (2020), Small Boats, ch. 1", "Skua Small Boats"),
        ("Robin Skua: Boats & Harbours, kap. 3", "Robin Skua Boats & Harbours"),
        ("Skua, R.: The Welfare of Boats (2012). Example Press", "Skua The Welfare of Boats Example Press"),
        ("Skua, R. (2014). Who owns the C++ beach? Shore Review, 3", "Skua Who owns the C++ beach"),
        ("Skua, R.: Boats and Harbours (2012). Example Press", "Skua Boats and Harbours Example Press"),
        ("Skua, R. (2021, March 3). Tide report. Shore Review", "Skua Tide report"),
        ("Skua, R. (2020). “Fishers’ views of the tide”. Shore Review.", "Skua Fishers views of the tide"),
        ("Vig, L. (2019): »Søer uden bund«, i: Ærø (red.), Vand, s. 3-9", "Vig Søer uden bund"),
        ("Skua, R. Boats, Fast and Slow (2011). Example Press", "Skua Boats Fast and Slow Example Press"),
        ("Skua: Boats and Harbours (2012). Example Press", "Boats and Harbours Example Press"),
        ("Readings: Tern, B. et al. 1995. Small Boats, World Tides 48(1)", "Tern Small Boats World Tides"),
        ("[2] Agency for Tides (2019/2020). CH4 in the shallows. Example Press", "Agency for Tides CH4 in the shallows"),
        ("Shore Reader", "Shore Reader"),
        ("Skua, R. (1949). 1984.", "Skua 1984"),
        ("Skua, R. 1949. 1984. Example Press", "Skua 1984"),
        ("Skua, R. (1949), ‘1984’, Example Press, s. 3-9", "Skua 1984"),
        ("Skua, R. (2006). »300«. Example Press", "Skua 300"),
        ("Skua (2020). 45.", "Skua 2020"),
        ("Skua (2020). 1137-1158.", "Skua 2020"),
        ("Skua (2020), 1137.", "Skua 2020"),
        ("Skua (2020). S. 1137.", "Skua 2020"),
    ])
    func theFirstAuthorAndTheTitle(reference: String, words: String) {
        #expect(LibrarySearchWords.words(in: reference) == words)
    }
}
