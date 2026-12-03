import AppKit
import LaerCore
import Testing
@testable import Laer

@MainActor
struct CourseImageTests {
    private let site = URL(string: "https://example.itslearning.com")!

    @Test func onlyTheInstitutionHTTPSOriginLoadsInline() {
        let base = site.appending(path: "pages/example.aspx")
        #expect(CourseImageSource.inlineURL("chart.png#figure", base: base, site: site)
            == site.appending(path: "pages/chart.png"))
        #expect(CourseImageSource.inlineURL("//example.itslearning.com/chart.png", base: base, site: site)
            == site.appending(path: "chart.png"))
        for source in [
            "https://other.itslearning.com/chart.png",
            "https://example.itslearning.com.invalid/chart.png",
            "http://example.itslearning.com/chart.png",
            "https://example.itslearning.com:8443/chart.png",
            "https://student@example.itslearning.com/chart.png",
        ] {
            #expect(CourseImageSource.inlineURL(source, base: base, site: site) == nil)
        }
    }

    @Test func successfulLoginPageResponseIsRejected() throws {
        func response(status: Int, type: String) throws -> HTTPURLResponse {
            try #require(HTTPURLResponse(url: site.appending(path: "chart.png"), statusCode: status,
                                         httpVersion: nil, headerFields: ["Content-Type": type]))
        }
        #expect(!CourseImageLoader.accepts(try response(status: 200, type: "text/html; charset=utf-8")))
        #expect(!CourseImageLoader.accepts(try response(status: 403, type: "image/png")))
        #expect(CourseImageLoader.accepts(try response(status: 200, type: "image/png")))
    }

    @Test func failedImageRestoresTheWebsiteLink() {
        let source = "https://example.itslearning.com/chart.png"
        let blocks: [RichBlock] = [.image(source: source, alt: "Survey chart")]
        let pending = RichTextLayout.attributed(blocks, tone: .page, images: [source: .loading])
        #expect(pending.length == 1)
        #expect(pending.attribute(.link, at: 0, effectiveRange: nil) == nil)

        let failed = RichTextLayout.attributed(blocks, tone: .page, images: [source: .link])
        #expect(failed.string.hasSuffix("Survey chart"))
        #expect(failed.attribute(.link, at: failed.length - 1, effectiveRange: nil) as? String == source)
    }

    @Test func inlineImageFitsTheTextColumnAndCarriesItsAltText() throws {
        let source = "/chart.png"
        let blocks: [RichBlock] = [.image(source: source, alt: "Survey chart")]
        let picture = NSImage(size: CGSize(width: 320, height: 160))
        let text = RichTextLayout.attributed(blocks, tone: .page, images: [source: .inline(picture)])
        let attachment = try #require(text.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        let cell = try #require(attachment.attachmentCell as? RichImageAttachmentCell)
        #expect(cell.accessibilityRole() == .image)
        #expect(cell.accessibilityLabel() == "Survey chart")
        #expect(text.attribute(.link, at: 0, effectiveRange: nil) == nil)

        let layout = RichTextBody.Coordinator()
        layout.measure.setAttributedString(text)
        let narrow = layout.size(forWidth: 100)
        #expect(narrow.width == 100)
        #expect(narrow.height >= 50 && narrow.height < 65)
        let wide = layout.size(forWidth: 600)
        #expect(wide.width == 320)
        #expect(wide.height >= 160 && wide.height < 175)
    }
}
