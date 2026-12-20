import AppKit

/// Composites over PDFKit's tiles without changing the document or drawing on the tile worker queue.
final class PDFFindMarkOverlay: NSView {
    /// How the marks meet the page under them.
    enum Blend: Equatable {
        /// Light pages: multiplying keeps the page's dark text dark on top of the mark.
        case multiply
        /// Dark pages: a translucent tint keeps the page's light text readable.
        case tint(NSColor)
        /// Dark pages, Find: the mark shows its exact light-page colour with the text dark on it.
        /// The page is turned back to light under the mark (difference with white, then a dodge
        /// that lifts the dark paper to white) and multiplied by the mark's colour, all by Core
        /// Animation when it composites, so the tiles stay as they are.
        case markOnDarkPage
    }

    private let shape = CAShapeLayer()
    private let invert = CAShapeLayer()
    private let lift = CAShapeLayer()
    let fill: NSColor
    /// The rectangles last shown, in this view's coordinates.
    private(set) var rects: [CGRect] = []
    /// How they were last shown.
    private(set) var blend: Blend = .multiply

    init(color: NSColor) {
        fill = color
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.compositingFilter = "multiplyBlendMode"
        shape.fillColor = color.cgColor
        invert.fillColor = CGColor(gray: 1, alpha: 1)
        invert.compositingFilter = "differenceBlendMode"
        // The dark paper (#1E1E1E) inverts to 0.88; dodging by its own value brings it back to white.
        lift.fillColor = CGColor(gray: 30.0 / 255, alpha: 1)
        lift.compositingFilter = "colorDodgeBlendMode"
        for layer in [invert, lift] { layer.isHidden = true }
        layer?.addSublayer(invert)
        layer?.addSublayer(lift)
        layer?.addSublayer(shape)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ rects: [CGRect], blend: Blend = .multiply) {
        self.rects = rects
        self.blend = blend
        let path = Self.path(for: rects)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch blend {
        case .multiply:
            layer?.compositingFilter = "multiplyBlendMode"
            shape.compositingFilter = nil
            shape.fillColor = fill.cgColor
        case let .tint(color):
            layer?.compositingFilter = nil
            shape.compositingFilter = nil
            shape.fillColor = color.cgColor
        case .markOnDarkPage:
            layer?.compositingFilter = nil
            shape.compositingFilter = "multiplyBlendMode"
            shape.fillColor = fill.cgColor
        }
        invert.isHidden = blend != .markOnDarkPage
        lift.isHidden = blend != .markOnDarkPage
        for layer in [invert, lift, shape] {
            layer.frame = bounds
            layer.path = path
        }
        CATransaction.commit()
    }

    /// Draws marks of `path` into a bitmap of the pages under them as Core Animation composites
    /// them on screen (focus mode's title fade draws the pages and marks under the title again).
    func draw(_ path: CGPath, in context: CGContext) {
        func paint(_ colour: CGColor, _ mode: CGBlendMode) {
            context.setBlendMode(mode)
            context.setFillColor(colour)
            context.addPath(path)
            context.fillPath()
        }
        context.saveGState()
        defer { context.restoreGState() }
        switch blend {
        case .multiply:
            paint(fill.cgColor, .multiply)
        case let .tint(color):
            paint(color.cgColor, .normal)
        case .markOnDarkPage:
            paint(invert.fillColor ?? .white, .difference)
            paint(lift.fillColor ?? .black, .colorDodge)
            paint(fill.cgColor, .multiply)
        }
    }

    /// The marks' shape around rectangles in any one view's coordinates.
    static func path(for rects: [CGRect]) -> CGPath {
        let path = CGMutablePath()
        for rect in rects {
            path.addRoundedRect(in: rect.insetBy(dx: -1, dy: 0), cornerWidth: 2, cornerHeight: 2)
        }
        return path
    }
}
