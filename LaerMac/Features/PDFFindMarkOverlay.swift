import AppKit

/// Composites over PDFKit's tiles without changing the document or drawing on the tile worker queue.
final class PDFFindMarkOverlay: NSView {
    private let shape = CAShapeLayer()
    let fill: NSColor
    /// The rectangles last shown, in this view's coordinates.
    private(set) var rects: [CGRect] = []

    init(color: NSColor) {
        fill = color
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        // Multiplying keeps the page's dark text dark on top of the highlight.
        layer?.compositingFilter = "multiplyBlendMode"
        shape.fillColor = color.cgColor
        layer?.addSublayer(shape)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ rects: [CGRect]) {
        self.rects = rects
        let path = CGMutablePath()
        for rect in rects {
            path.addRoundedRect(in: rect.insetBy(dx: -1, dy: 0), cornerWidth: 2, cornerHeight: 2)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        shape.path = path
        CATransaction.commit()
    }
}
