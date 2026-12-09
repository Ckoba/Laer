import Foundation
import Testing
@testable import Laer

struct LibrarySearchAddressTests {
    @Test func emptyAddressUsesScholar() throws {
        let address = LibrarySearchAddress("  ")
        let url = try #require(address.url(for: "Soil & water"))
        #expect(address.issue == nil)
        #expect(url == NewHomeLectureFileQuery.scholarURL(title: "Soil & water"))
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
