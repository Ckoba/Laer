import Foundation
import Testing
@testable import Laer

struct LibrarySearchAddressTests {
    /// The student's own address wins over the school's, and a school with neither has no search.
    @Test func theAddressComesFromTheStudentThenTheSchool() {
        let schools = ["7": "https://library.example/find?q={query}"]
        func url(_ customerId: Int, own: String = "") -> String? {
            LibrarySearchAddress.address(customerId: customerId, own: own, schools: schools)?.url(for: "Søer & hav")?.absoluteString
        }
        #expect(url(7) == "https://library.example/find?q=S%C3%B8er%20%26%20hav")
        #expect(url(7, own: "https://other.example/{query}") == "https://other.example/S%C3%B8er%20%26%20hav")
        #expect(url(8) == nil)
    }

    /// A pasted search shows where the words go by the word the student searched for.
    @Test func aPastedSearchBecomesTheAddress() {
        let pasted = LibrarySearchAddress("https://gravity.example/search?vid=1&query=any,contains,Gravity&tab=all#/q/gravity")
        #expect(pasted.issue == nil)
        #expect(pasted.url(for: "tidal pools")?.absoluteString
            == "https://gravity.example/search?vid=1&query=any,contains,tidal%20pools&tab=all#/q/tidal%20pools")
    }

    /// What browsers show unescaped still opens, and what was escaped stays as it was.
    @Test func aPastedAddressMayHoldSignsThatNeedEscaping() {
        let pasted = LibrarySearchAddress("https://library.example/søg?q=gravity&filter[]=a|b&kind=c%2Fd")
        #expect(pasted.url(for: "tide")?.absoluteString == "https://library.example/s%C3%B8g?q=tide&filter%5B%5D=a%7Cb&kind=c%2Fd")
        #expect(pasted.url(for: "") == nil)
    }

    /// One wrong line in the list would leave a school without its search, or with a broken one.
    @Test func everySchoolInTheListHasAnAddressThatOpens() {
        #expect(!LibrarySearchAddress.schools.isEmpty)
        for (school, address) in LibrarySearchAddress.schools {
            #expect(Int(school) != nil && address.contains(LibrarySearchAddress.placeholder), "\(school)")
            #expect(LibrarySearchAddress(address).url(for: "Søer & hav") != nil, "\(school)")
        }
    }

    @Test func customAddressEncodesTitleAsOneValue() throws {
        let address = LibrarySearchAddress(" https://example.itslearning.com/search?title={query}&format=book ")
        let url = try #require(address.url(for: "Æ + / # & %"))
        #expect(address.issue == nil)
        #expect(url.absoluteString == "https://example.itslearning.com/search?title=%C3%86%20%2B%20%2F%20%23%20%26%20%25&format=book")
    }

    @Test func pathPlaceholderKeepsTitleInOneSegment() throws {
        let address = LibrarySearchAddress("https://example.itslearning.com/catalog/{query}")
        let url = try #require(address.url(for: "Soil/water"))
        #expect(url.absoluteString == "https://example.itslearning.com/catalog/Soil%2Fwater")
    }

    @Test(arguments: [
        "example.itslearning.com/search?q={query}",
        "http://example.itslearning.com/search?q={query}",
        "https://example.itslearning.com/search",
        "https://{query}.example.itslearning.com/search",
        "https://example.itslearning.com@other.example/search?q={query}",
        "https:///search?q={query}",
        "https://example.itslearning.com/search?q={query}&value=space here"
    ])
    func invalidAddressCannotOpen(raw: String) {
        let address = LibrarySearchAddress(raw)
        #expect(address.issue != nil)
        #expect(address.url(for: "Soil & water") == nil)
    }
}
