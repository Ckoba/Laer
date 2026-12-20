import AppKit
import Foundation
import ObjectiveC
import PDFKit
import Testing

/// On demand (`TEST_RUNNER_LAER_PDFKIT_PROBE=1`): lists PDFKit's own selectors about page backgrounds,
/// paper and dark rendering. Dark pages keep PDFKit's white paper layer dark through KVO on its private
/// layers (`LaerPDFView.watchPaper`); this probe looks for the one setting PDFKit reads in
/// `-[PDFPageView _updateBackgroundColor]`, so a single fix can replace the watchers. Prints class and
/// selector names only; it reads no document.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LAER_PDFKIT_PROBE"] == "1"))
struct PDFKitPaperProbeTests {
    static let terms = ["background", "dark", "paper", "appearance", "pagecolor", "pageshadow"]

    @Test func listPDFKitPaperSelectors() throws {
        let image = try #require(class_getImageName(PDFView.self))
        var count: UInt32 = 0
        let names = try #require(objc_copyClassNamesForImage(image, &count))
        defer { free(names) }
        var report: [String] = []
        for index in 0..<Int(count) {
            let name = String(cString: names[index])
            guard let type = NSClassFromString(name) else { continue }
            let selectors = Self.selectors(of: type, prefix: "-") + Self.selectors(of: object_getClass(type), prefix: "+")
            let matches = selectors.filter { selector in Self.terms.contains { selector.lowercased().contains($0) } }
            if !matches.isEmpty { report.append("\(name): \(matches.sorted().joined(separator: " "))") }
        }
        print("PDFKit paper probe (\(ProcessInfo.processInfo.operatingSystemVersionString)):")
        report.sorted().forEach { print("  \($0)") }
        #expect(!report.isEmpty)
    }

    private static func selectors(of type: AnyClass?, prefix: String) -> [String] {
        guard let type else { return [] }
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(type, &count) else { return [] }
        defer { free(methods) }
        return (0..<Int(count)).map { prefix + NSStringFromSelector(method_getName(methods[$0])) }
    }
}
