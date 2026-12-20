import AppKit
import PDFKit

/// Which links inside a reader PDF Laer hands to the system. PDFKit's default opens any URL a document
/// carries, so one click on a link could start another app through its URL scheme or open a local `file:`
/// path. Only web and mail links leave the reader; links within the document are handled by PDFKit itself.
@MainActor
final class ReaderPDFLinkPolicy: NSObject, @preconcurrency PDFViewDelegate {
    static func opensExternally(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https": url.host() != nil && url.user() == nil && url.password() == nil
        case "mailto": true
        default: false
        }
    }

    static func open(_ url: URL) {
        guard opensExternally(url) else { return }
        NSWorkspace.shared.open(url)
    }

    func pdfViewWillClick(onLink sender: PDFView, with url: URL) { Self.open(url) }
}
