import CoreGraphics

/// The portions of a page painted by image XObjects. Keeps each image's quadrilateral in page
/// coordinates, including when a slide nests the image inside a Form XObject.
struct ReaderPDFRasterImage {
    let path: CGPath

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

private final class ImageScan {
    static let unitSquare = CGRect(x: 0, y: 0, width: 1, height: 1)
    var transform: CGAffineTransform
    var stack: [CGAffineTransform] = []
    var images: [ReaderPDFRasterImage] = []
    let depth: Int
    let operators: CGPDFOperatorTableRef

    init(operators: CGPDFOperatorTableRef, transform: CGAffineTransform = .identity, depth: Int = 0) {
        self.operators = operators
        self.transform = transform
        self.depth = depth
    }

    static func operators() -> CGPDFOperatorTableRef? {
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
            }
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            ImageScan.from(info).object(from: scanner)
        }
        CGPDFOperatorTableSetCallback(table, "EI") { _, info in ImageScan.from(info).addImage() }
        return table
    }

    func read(_ stream: CGPDFContentStreamRef) {
        let opaque = Unmanaged.passUnretained(self).toOpaque()
        let scanner = CGPDFScannerCreate(stream, operators, opaque)
        defer { CGPDFScannerRelease(scanner) }
        withExtendedLifetime(self) { _ = CGPDFScannerScan(scanner) }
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
        guard !path.boundingBox.isEmpty else { return }
        images.append(.init(path: path))
    }

    private func object(from scanner: CGPDFScannerRef) {
        var name: UnsafePointer<CChar>?
        let parent = CGPDFScannerGetContentStream(scanner)
        guard CGPDFScannerPopName(scanner, &name), let name,
              let object = CGPDFContentStreamGetResource(parent, "XObject", name) else { return }
        var stream: CGPDFStreamRef?
        var subtype: UnsafePointer<CChar>?
        guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
              let dictionary = CGPDFStreamGetDictionary(stream),
              CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else { return }

        switch String(cString: subtype) {
        case "Image":
            // A stencil supplies a mask for the current vector ink.
            var stencil = false
            if !CGPDFDictionaryGetBoolean(dictionary, "ImageMask", &stencil) || !stencil { addImage() }
        case "Form" where depth < 16:
            var resources: CGPDFDictionaryRef?
            CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
            let child = CGPDFContentStreamCreateWithStream(stream, resources ?? dictionary, parent)
            defer { CGPDFContentStreamRelease(child) }
            var childTransform = transform
            if let matrix = Self.array("Matrix", from: dictionary, count: 6) {
                childTransform = CGAffineTransform(a: matrix[0], b: matrix[1], c: matrix[2], d: matrix[3],
                                                   tx: matrix[4], ty: matrix[5]).concatenating(transform)
            }
            let scan = ImageScan(operators: operators, transform: childTransform, depth: depth + 1)
            scan.read(child)
            images.append(contentsOf: scan.images)
        default:
            break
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
