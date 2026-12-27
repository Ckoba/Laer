import Foundation
import LaerCore
import Testing
@testable import Laer

@MainActor
struct NewSignInTests {
    private let school = Site(shortName: "example", title: "Example College",
                              baseURL: URL(string: "https://example.itslearning.com")!, customerId: 1)
    private let institute = Site(shortName: "institute", title: "Example Institute",
                                 baseURL: URL(string: "https://example.itslearning.com")!, customerId: 2)

    @Test func schoolBadgeKeepsALeadingAcronymOtherwiseUsesInitials() {
        let locale = Locale(identifier: "en")
        #expect(NewSignInSearch.badge(for: "EXU Example University", locale: locale) == "EXU")
        #expect(NewSignInSearch.badge(for: "Example College", locale: locale) == "EC")
        #expect(NewSignInSearch.badge(for: "Example Institute of Coastal Science", locale: locale) == "EI")
        #expect(NewSignInSearch.badge(for: "Northfield", locale: locale) == "NO")
        #expect(NewSignInSearch.badge(for: "A Example School", locale: locale) == "AE")
        #expect(NewSignInSearch.badge(for: "ABCDE Example", locale: locale) == "AE")
    }

    @Test func typingRanksMatchesAndArrowsSelectTheNextInstitution() {
        var search = NewSignInSearch()
        search.edit("Example")
        let matches = search.matches(in: [institute, school])
        #expect(matches == [school, institute])
        #expect(search.selectedSite(in: matches) == school)
        let moved = search.move(1, in: matches)
        #expect(moved)
        #expect(search.selectedSite(in: matches) == institute)
        _ = search.move(1, in: matches)
        #expect(search.selectedSite(in: matches) == institute)
        search.edit("College")
        #expect(search.selectedSite(in: search.matches(in: matches)) == school)
        search.choose(school)
        #expect(search.chosenSite == school)
        search.edit("")
        #expect(search.chosenSite == nil)

        var punctuated = school
        punctuated.title = "St. Example College"
        search.edit("St. Example")
        #expect(search.matches(in: [punctuated]) == [punctuated])
    }

    @Test(arguments: ["St.Example", "St/Example", "St:Example", "St@Example"])
    func punctuationCanBePartOfAnInstitutionName(_ name: String) {
        var named = school
        named.title = "\(name) College"
        var search = NewSignInSearch()
        search.edit(name)

        #expect(search.matches(in: [institute, named]) == [named])
    }

    @Test func aPastedAddressCanAlsoMatchAName() {
        var named = institute
        named.title = "Example.itslearning.com Academy"
        named.baseURL = URL(string: "https://other.itslearning.com")!
        var search = NewSignInSearch()
        search.edit("example.itslearning.com")

        #expect(search.matches(in: [named, school]) == [school, named])
    }

    /// Two institutions on one host: a pasted address lists both, and Return opens the one whose short name
    /// is the address's first label rather than whichever the directory lists first.
    @Test func aPastedAddressOffersEveryInstitutionOnThatHost() {
        var search = NewSignInSearch()
        search.edit("https://example.itslearning.com/main.aspx")
        let matches = search.matches(in: [institute, school])

        #expect(matches == [institute, school])
        #expect(search.submission(in: matches) == .choose(school))
    }

    @Test func pastedAddressUsesOnlyItslearningHostToFindAnInstitution() {
        var search = NewSignInSearch()
        for input in ["https://example.itslearning.com/path?value=synthetic",
                      "https://example.itslearning.com:443/main.aspx", "example.itslearning.com:443"] {
            search.edit(input)
            #expect(search.addressHost == "example.itslearning.com", "\(input)")
            #expect(search.shortName == "example")
            #expect(search.matches(in: [school]) == [school])
        }

        for input in ["https://example.itslearning.com.invalid/path", "example@example.itslearning.com",
                      "https://example.itslearning.com@invalid.com", "http://example.itslearning.com",
                      "https://example.itslearning.com:8443/path"] {
            search.edit(input)
            #expect(search.addressHost == nil)
            #expect(search.shortName == nil)
            #expect(search.matches(in: [school]).isEmpty)
        }
    }

    @Test func returnLooksUpAnExactShortNameBeforeTakingTheTopSuggestion() throws {
        let campus = Site(shortName: "example-campus", title: "Example Campus",
                          baseURL: URL(string: "https://example-campus.itslearning.com")!, customerId: 3)
        var search = NewSignInSearch()
        search.edit("example")
        // The directory lists only a longer name: the exact short name is asked for first.
        #expect(search.submission(in: search.matches(in: [campus])) == .lookUp(fallback: campus))
        let started = search.startLookup(fallback: campus)
        let request = try #require(started)
        // When no site has that short name, the suggestion opens as before.
        #expect(search.finishLookup(request, result: .failure(.noMatch)) == campus)
        #expect(search.feedback(matches: [campus], directory: .available) == nil)

        // A failed lookup is an error, not a reason to open another school.
        search.edit("example")
        let startedAgain = search.startLookup(fallback: campus)
        let second = try #require(startedAgain)
        #expect(search.finishLookup(second, result: .failure(.unavailable)) == nil)
        #expect(search.feedback(matches: [campus], directory: .available) == .lookupUnavailable)
        search.edit("example-")
        #expect(search.feedback(matches: [campus], directory: .available) == nil)
    }

    @Test func returnOpensTheListedExactMatchTheArrowedRowOrTheTopNameMatch() {
        let list = [institute, school]
        var search = NewSignInSearch()
        search.edit("EXAMPLE")
        #expect(search.submission(in: list) == .choose(school))

        search.edit("example")
        _ = search.move(1, in: [school, institute])
        #expect(search.submission(in: [school, institute]) == .choose(institute))

        search.edit("Example Institute")
        #expect(search.submission(in: [institute]) == .choose(institute))
        search.edit("")
        #expect(search.submission(in: []) == .nothing)
        search.edit("unknown")
        #expect(search.submission(in: []) == .lookUp(fallback: nil))
    }

    @Test func lookupCompletionCannotApplyAfterClearingAndReenteringTheSameQuery() throws {
        var search = NewSignInSearch()
        search.edit("example")
        let startedOld = search.startLookup()
        let old = try #require(startedOld)
        search.edit("")
        search.edit("example")
        let startedCurrent = search.startLookup()
        let current = try #require(startedCurrent)
        let staleResult = search.finishLookup(old, result: .success(school))
        #expect(staleResult == nil)
        #expect(search.request == current)
        let currentResult = search.finishLookup(current, result: .success(school))
        #expect(currentResult == school)
        #expect(search.request == nil)
    }

    @Test func directLookupDoesNotSubstituteADifferentHostForAPastedAddress() throws {
        var search = NewSignInSearch()
        search.edit("https://example.subdomain.itslearning.com/home")
        let started = search.startLookup()
        let request = try #require(started)
        let resolved = search.finishLookup(request, result: .success(school))
        #expect(resolved == nil)
        #expect(search.feedback(matches: [], directory: .available) == .noMatch)
        #expect(!search.canLookUp)
    }

    @Test func directoryFailureAndSuccessfulEmptyDirectoryGiveDifferentFeedback() throws {
        var search = NewSignInSearch()
        #expect(search.feedback(matches: [], directory: .loading) == nil)
        #expect(search.feedback(matches: [], directory: .unavailable) == .directoryUnavailable)
        search.edit("example")
        #expect(search.feedback(matches: [], directory: .loading) == nil)
        #expect(search.feedback(matches: [], directory: .available) == .noMatch)
        #expect(search.feedback(matches: [], directory: .unavailable) == .directoryUnavailable)

        let started = search.startLookup()
        let request = try #require(started)
        let resolved = search.finishLookup(request, result: .failure(.unavailable))
        #expect(resolved == nil)
        #expect(search.feedback(matches: [], directory: .available) == .lookupUnavailable)
        search.edit("")
        #expect(search.feedback(matches: [], directory: .available) == nil)
    }

    /// The sign-in is the redesigned one in both interfaces, so it is narrow in both, through its check too.
    @Test(arguments: [true, false])
    func signInKeepsTheWindowNarrowInEitherInterface(usesNewUI: Bool) {
        for state in [AppModel.AuthState.choosingSite, .signingIn] {
            #expect(LaerWindowContent.minimumWidth(usesNewUI: usesNewUI, authState: state) == 640)
        }
        let ready = AppModel.AuthState.ready(Person(personId: 1))
        #expect(LaerWindowContent.minimumWidth(
            usesNewUI: usesNewUI, authState: ready, showsSignInCompletion: true
        ) == 640)
    }
}
