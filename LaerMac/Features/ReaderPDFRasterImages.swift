import CoreGraphics

/// The portions of a page painted by image XObjects. Keeps each image's quadrilateral in page
/// coordinates, including when a slide nests the image inside a Form XObject.
struct ReaderPDFRasterImage {
    let path: CGPath

    /// All of them, up to what one scan may read.
    static func on(_ page: CGPDFPage) -> [Self] {
        guard let operators = ImageScan.operators() else { return [] }
        defer { CGPDFOperatorTableRelease(operators) }
        let scan = ImageScan(operators: operators)
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        scan.read(stream)
        return scan.images
    }
}

/// The transform a scanned page's drawing leaves on when it ends. Many scanners set a scale from their pixels to
/// points and never reset it.
enum ReaderPDFLeftoverTransform {
    /// Nil when nothing is left on, when the page shows text of its own or no picture, or when in doubt: PDFKit then
    /// does as it always does.
    static func on(_ page: CGPDFPage) -> CGAffineTransform? {
        guard let operators = ImageScan.operators(findingText: true) else { return nil }
        defer { CGPDFOperatorTableRelease(operators) }
        let scan = ImageScan(operators: operators)
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        guard scan.read(stream), !scan.limits.isOver, !scan.isInDoubt, !scan.showsText, !scan.images.isEmpty, isCorrectable(scan.transform) else { return nil }
        return scan.transform
    }

    /// Upright scales and shifts, in the range where PDFKit's text was measured to land right. Flips, turns and very
    /// large scales still came out wrong, so those pages stay as they are.
    static func isCorrectable(_ transform: CGAffineTransform) -> Bool {
        let across = transform.a, up = transform.d
        guard transform.b == 0, transform.c == 0, transform.tx.isFinite, transform.ty.isFinite,
              (0.02...4).contains(across), (0.02...4).contains(up),
              max(across, up) <= 1.35 * min(across, up) else { return false }
        return abs(across - 1) > 0.0001 || abs(up - 1) > 0.0001 || abs(transform.tx) > 0.01 || abs(transform.ty) > 0.01
    }
}

private final class ImageScan {
    /// What one page may take, shared by all its forms: forms can show each other, so a small file can ask for billions
    /// of them. Ordinary pages use some tens; a plot can draw every point as a form.
    final class Limits {
        private var forms = 20_000, pictures = 20_000
        /// Something was left out.
        private(set) var isOver = false

        /// Forms are left out once no more pictures are kept, too. A picture the page draws after its last form that is
        /// read still counts.
        func takeForm() -> Bool {
            guard forms > 0, pictures > 0 else { return leaveOut() }
            forms -= 1
            return true
        }

        func takePicture() -> Bool {
            guard pictures > 0 else { return leaveOut() }
            pictures -= 1
            return true
        }

        private func leaveOut() -> Bool {
            isOver = true
            return false
        }
    }

    static let unitSquare = CGRect(x: 0, y: 0, width: 1, height: 1)
    var transform: CGAffineTransform
    var stack: [CGAffineTransform] = []
    var images: [ReaderPDFRasterImage] = []
    /// Known only with operators made for `findingText`.
    var showsText = false
    /// Something the page shows was not read, so it can hold anything.
    var isInDoubt = false
    let limits: Limits
    let depth: Int
    let operators: CGPDFOperatorTableRef

    init(operators: CGPDFOperatorTableRef, transform: CGAffineTransform = .identity, depth: Int = 0, limits: Limits = Limits()) {
        self.operators = operators
        self.transform = transform
        self.depth = depth
        self.limits = limits
    }

    static func operators(findingText: Bool = false) -> CGPDFOperatorTableRef? {
        guard let table = CGPDFOperatorTableCreate() else { return nil }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            let scan = ImageScan.from(info)
            scan.stack.append(scan.transform)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let scan = ImageScan.from(info)
            if let saved = scan.stack.popLast() { scan.transform = saved }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            let scan = ImageScan.from(info)
            if let m = ImageScan.numbers(6, from: scanner) {
                scan.transform = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
                    .concatenating(scan.transform)
            } else {
                scan.isInDoubt = true
            }
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            ImageScan.from(info).object(from: scanner)
        }
        CGPDFOperatorTableSetCallback(table, "EI") { _, info in ImageScan.from(info).addImage() }
        if findingText {
            for name in ["Tj", "TJ", "'", "\""] {
                CGPDFOperatorTableSetCallback(table, name) { _, info in ImageScan.from(info).showsText = true }
            }
        }
        return table
    }

    @discardableResult func read(_ stream: CGPDFContentStreamRef) -> Bool {
        let opaque = Unmanaged.passUnretained(self).toOpaque()
        let scanner = CGPDFScannerCreate(stream, operators, opaque)
        defer { CGPDFScannerRelease(scanner) }
        return withExtendedLifetime(self) { CGPDFScannerScan(scanner) }
    }

    private static func from(_ info: UnsafeMutableRawPointer?) -> ImageScan {
        Unmanaged<ImageScan>.fromOpaque(info!).takeUnretainedValue()
    }

    private static func numbers(_ count: Int, from scanner: CGPDFScannerRef) -> [CGFloat]? {
        var values = [CGFloat](repeating: 0, count: count)
        for index in values.indices.reversed() where !CGPDFScannerPopNumber(scanner, &values[index]) { return nil }
        return values
    }

    private func addImage() {
        var current = transform
        let path = CGPath(rect: Self.unitSquare, transform: &current)
        guard !path.boundingBox.isEmpty, limits.takePicture() else { return }
        images.append(.init(path: path))
    }

    private func object(from scanner: CGPDFScannerRef) {
        var name: UnsafePointer<CChar>?
        let parent = CGPDFScannerGetContentStream(scanner)
        guard CGPDFScannerPopName(scanner, &name), let name,
              let object = CGPDFContentStreamGetResource(parent, "XObject", name) else { return isInDoubt = true }
        var stream: CGPDFStreamRef?
        var subtype: UnsafePointer<CChar>?
        guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
              let dictionary = CGPDFStreamGetDictionary(stream),
              CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else { return isInDoubt = true }

        switch String(cString: subtype) {
        case "Image":
            // A stencil supplies a mask for the current vector ink.
            var stencil = false
            if !CGPDFDictionaryGetBoolean(dictionary, "ImageMask", &stencil) || !stencil { addImage() }
        case "Form" where depth < 16:
            guard limits.takeForm() else { return }
            var resources: CGPDFDictionaryRef?
            CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
            let child = CGPDFContentStreamCreateWithStream(stream, resources ?? dictionary, parent)
            defer { CGPDFContentStreamRelease(child) }
            var childTransform = transform
            if let matrix = Self.array("Matrix", from: dictionary, count: 6) {
                childTransform = CGAffineTransform(a: matrix[0], b: matrix[1], c: matrix[2], d: matrix[3],
                                                   tx: matrix[4], ty: matrix[5]).concatenating(transform)
            }
            let scan = ImageScan(operators: operators, transform: childTransform, depth: depth + 1, limits: limits)
            if !scan.read(child) || scan.isInDoubt { isInDoubt = true }
            images.append(contentsOf: scan.images)
            showsText = showsText || scan.showsText
        default:
            isInDoubt = true
        }
    }

    private static func array(_ key: String, from dictionary: CGPDFDictionaryRef, count: Int) -> [CGFloat]? {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, key, &array), let array, CGPDFArrayGetCount(array) == count else { return nil }
        var values = [CGFloat](repeating: 0, count: count)
        for index in values.indices where !CGPDFArrayGetNumber(array, index, &values[index]) { return nil }
        return values
    }
}
