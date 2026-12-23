import AppKit
import ObjectiveC
import PDFKit
import os
import ScreenCaptureKit
import Testing
@testable import Laer

/// Prints how even the ink of a scanned book is on dark pages against light ones, when its sharp tiles come after a
/// pinch or a scroll, and what a long scan costs in memory. Off unless asked for: `LAER_TILE_PROBE=ink,pinch,scroll,memory
/// just app-test ReaderTileProbeTests`, optionally `LAER_TILE_ONLY=laer-dark`. The pictures it takes are attached to the result bundle.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LAER_TILE_PROBE"] != nil))
struct ReaderTileProbeTests {
    static let size = CGSize(width: 1180, height: 760)

    private func wants(_ part: String, _ name: String = "") -> Bool {
        if let only = ProcessInfo.processInfo.environment["LAER_TILE_ONLY"], !name.isEmpty, only != name { return false }
        return ProcessInfo.processInfo.environment["LAER_TILE_PROBE"]?.split(separator: ",").contains(Substring(part)) == true
    }

    // MARK: Ink

    @Test func ink() throws {
        guard wants("ink") else { return }
        let document = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 2)))
        let page = try #require(document.page(at: 0) as? LaerPDFPage)
        for scale in [0.5, 0.75, 1, 1.25, 1.5, 1.9, 2, 2.5, 3] as [CGFloat] {
            let light = try ReaderScanFixture.render(page, dark: false, scale: scale)
            let clock = ContinuousClock(), start = clock.now
            let dark = try ReaderScanFixture.render(page, dark: true, scale: scale)
            let cost = clock.now - start
            let a = ReaderScanFixture.inkByWord(light), b = ReaderScanFixture.inkByWord(dark)
            print(String(format: "[TILES] ink x%.2f light spread %.3f mean %.1f | dark spread %.3f mean %.1f | dark/light %.3f | %@",
                         scale, ReaderScanFixture.spread(a), ReaderScanFixture.mean(a), ReaderScanFixture.spread(b), ReaderScanFixture.mean(b),
                         ReaderScanFixture.unevenness(dark: b, light: a), "\(cost)"))
            Attachment.record(try #require(NSBitmapImageRep(cgImage: light).representation(using: .png, properties: [:])), named: "ink-light-\(scale).png")
            Attachment.record(try #require(NSBitmapImageRep(cgImage: dark).representation(using: .png, properties: [:])), named: "ink-dark-\(scale).png")
        }
    }

    // MARK: Tiles

    @Test(arguments: ["apple-light", "laer-light", "laer-dark"]) func pinch(_ name: String) async throws {
        guard wants("pinch", name) else { return }
        try await withReader(name, pages: 8) { pdf, window in
            let fit = pdf.scaleFactor
            print("[TILES] \(name) fit x\(fit), screen \(window.backingScaleFactor)")
            for (label, start, steps) in [
                ("in", fit, Array(repeating: 0.06, count: 12)),
                ("in-more", fit * 1.5, Array(repeating: 0.06, count: 12)),
                ("out", fit * 2.5, Array(repeating: -0.05, count: 16)),
                ("out-past-fit", fit * 1.4, Array(repeating: -0.05, count: 20)),
            ] as [(String, CGFloat, [CGFloat])] {
                pdf.scaleFactor = start
                if let page = pdf.document?.page(at: 3) { pdf.go(to: CGRect(x: 300, y: 200, width: 300, height: 250), on: page) }
                try await Task.sleep(for: .milliseconds(1200))
                let film = try await ReaderFilm(window)
                let target = try #require(pdf.hitTest(CGPoint(x: 590, y: 380)))
                TileLog.shared.start(pdf)
                @MainActor func send(_ amount: CGFloat, _ phase: NSEvent.Phase) async throws {
                    target.magnify(with: PinchEvent(amount, phase))
                    window.contentView?.layoutSubtreeIfNeeded()
                    CATransaction.flush()
                    try await Task.sleep(for: .milliseconds(16))
                }
                try await send(0, .began)
                for step in steps { try await send(step, .changed) }
                TileLog.shared.mark()
                try await send(0, .ended)
                try await Task.sleep(for: .milliseconds(1500))
                let shots = try await film.stop()
                TileLog.shared.report("\(name) \(label) → x\(String(format: "%.2f", pdf.scaleFactor))")
                film.report("\(name)-\(label)", shots, from: TileLog.shared.marked)
            }
        }
    }

    @Test(arguments: ["apple-light", "laer-light", "laer-dark"]) func scroll(_ name: String) async throws {
        guard wants("scroll", name) else { return }
        try await withReader(name, pages: 40) { pdf, window in
            try await Task.sleep(for: .milliseconds(800))
            let scroll = try #require(pdf.subviews.lazy.compactMap { $0 as? NSScrollView }.first)
            for (label, step, count) in [("steady", 40.0, 90), ("fling", 220.0, 60)] {
                let film = try await ReaderFilm(window)
                TileLog.shared.start(pdf)
                for _ in 0..<count {
                    let clip = scroll.contentView
                    var origin = clip.bounds.origin
                    origin.y += (pdf.documentView?.isFlipped == true ? 1 : -1) * step / pdf.scaleFactor
                    clip.scroll(to: origin)
                    scroll.reflectScrolledClipView(clip)
                    CATransaction.flush()
                    try await Task.sleep(for: .milliseconds(16))
                    TileLog.shared.sampleCover()
                }
                TileLog.shared.mark()
                for _ in 0..<70 {
                    try await Task.sleep(for: .milliseconds(16))
                    TileLog.shared.sampleCover()
                }
                let shots = try await film.stop()
                TileLog.shared.report("\(name) scroll-\(label)")
                film.report("\(name)-scroll-\(label)", shots, from: TileLog.shared.marked)
            }
        }
    }

    // MARK: Memory

    @Test(arguments: ["apple-light", "laer-light", "laer-dark"]) func memory(_ name: String) async throws {
        guard wants("memory", name) else { return }
        let before = Self.footprint()
        try await withReader(name, pages: 300) { pdf, _ in
            var peak = 0.0
            for number in stride(from: 0, to: 300, by: 6) {
                if let page = pdf.document?.page(at: number) { pdf.go(to: page) }
                try await Task.sleep(for: .milliseconds(150))
                peak = max(peak, Self.footprint())
            }
            try await Task.sleep(for: .seconds(9))
            print(String(format: "[TILES] memory %@ start %.0f peak %.0f settled %.0f MB", name as NSString, before, peak, Self.footprint()))
        }
    }

    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private func withReader(_ name: String, pages: Int, _ body: (PDFView, NSWindow) async throws -> Void) async throws {
        let data = try ReaderScanFixture.spreads(pages: pages)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: name.hasSuffix("dark") ? .darkAqua : .aqua)
        defer { window.orderOut(nil); window.contentView = nil }
        let view: PDFView = name.hasPrefix("apple") ? PDFView(frame: CGRect(origin: .zero, size: Self.size)) : LaerPDFView(frame: CGRect(origin: .zero, size: Self.size))
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        window.contentView = view
        window.center()
        window.orderBack(nil)
        if let laer = view as? LaerPDFView {
            laer.setPageAppearance(name.hasSuffix("dark") ? .dark : .light)
            laer.show(try #require(LaerPDFDocument(data: data)))
        } else {
            view.document = PDFDocument(data: data)
        }
        view.minScaleFactor = 0.25
        view.maxScaleFactor = 6
        try await Task.sleep(for: .seconds(1))
        try await body(view, window)
        ReaderPDFDarkRenderer.setVisible([:])
    }
}

/// When PDFKit hands each tile to its layer.
@MainActor
final class TileLog {
    static let shared = TileLog()
    private struct Entry { let time: CFTimeInterval; let visible: Bool; let frame: CGRect }
    private var entries: [Entry] = []
    private(set) var marked: CFTimeInterval = 0
    private weak var view: PDFView?

    private static let hook: Void = {
        guard let tile = NSClassFromString("PDFPageLayerTile"),
              let method = class_getInstanceMethod(tile, NSSelectorFromString("recievePDFTileSurface:")) else { return }
        typealias Receive = @convention(c) (CALayer, Selector, AnyObject?) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Receive.self)
        let selector = NSSelectorFromString("recievePDFTileSurface:")
        let replacement: @convention(block) (CALayer, AnyObject?) -> Void = { layer, surface in
            original(layer, selector, surface)
            guard Thread.isMainThread else { return }
            nonisolated(unsafe) let layer = layer
            MainActor.assumeIsolated { TileLog.shared.received(layer) }
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }()

    private var covers: [(time: CFTimeInterval, share: Double)] = []

    /// How much of the pages on screen is under sharp tiles now, seen at a hundred points of the window.
    func sampleCover() {
        guard let view, let root = view.layer else { return }
        var tiles: [CGRect] = []
        func visit(_ layer: CALayer) {
            if String(describing: type(of: layer)).hasPrefix("PDFPageLayerTile") {
                if layer.contents != nil { tiles.append(layer.convert(layer.bounds, to: root)) }
                return
            }
            layer.sublayers?.forEach(visit)
        }
        for page in view.documentView?.subviews ?? [] { page.layer.map(visit) }
        var onPage = 0.0, sharp = 0.0
        for row in 0..<10 {
            for column in 0..<10 {
                let point = CGPoint(x: view.bounds.width * (CGFloat(column) + 0.5) / 10, y: view.bounds.height * (CGFloat(row) + 0.5) / 10)
                guard view.page(for: point, nearest: false) != nil else { continue }
                let spot = view.convertToLayer(point)
                onPage += 1
                if tiles.contains(where: { $0.contains(spot) }) { sharp += 1 }
            }
        }
        covers.append((CACurrentMediaTime(), onPage > 0 ? sharp / onPage : 1))
    }

    func start(_ view: PDFView) {
        _ = Self.hook
        covers = []
        self.view = view
        entries = []
        marked = CACurrentMediaTime()
    }

    func mark() { marked = CACurrentMediaTime() }

    private func received(_ layer: CALayer) {
        guard let root = view?.layer else { return }
        let frame = layer.convert(layer.bounds, to: root)
        entries.append(Entry(time: CACurrentMediaTime(), visible: frame.intersects(root.bounds), frame: frame))
    }

    func report(_ label: String) {
        if !covers.isEmpty {
            let during = covers.filter { $0.time < marked }
            let settled = (covers.last { $0.share < 0.99 }?.time ?? marked) - marked
            print(String(format: "[TILES] %@: sharp while scrolling %.0f%%, frames all sharp %.0f%%, all sharp %.0f ms after", label as NSString,
                         during.map(\.share).reduce(0, +) / Double(max(during.count, 1)) * 100,
                         Double(during.filter { $0.share >= 0.99 }.count) / Double(max(during.count, 1)) * 100, max(0, settled * 1000)))
        }
        let after = entries.filter { $0.time >= marked }
        let seen = after.filter(\.visible).map { ($0.time - marked) * 1000 }
        print(String(format: "[TILES] %@: visible %d first %.0f last %.0f spread %.0f ms; during %d; hidden %d last %.0f", label as NSString,
                     seen.count, seen.first ?? 0, seen.last ?? 0, (seen.last ?? 0) - (seen.first ?? 0), entries.count - after.count,
                     after.count - seen.count, ((after.last?.time ?? marked) - marked) * 1000))
    }
}

/// The test's own window as it is composited, frame by frame.
@MainActor
final class ReaderFilm: NSObject, SCStreamOutput {
    struct Shot: @unchecked Sendable { let time: CFTimeInterval; let image: CGImage }
    private var stream: SCStream?
    private nonisolated let shots = OSAllocatedUnfairLock(uncheckedState: [Shot]())
    private nonisolated static let queue = DispatchQueue(label: "ReaderFilm")

    init(_ window: NSWindow) async throws {
        super.init()
        guard #available(macOS 14.4, *) else { return }
        let content = try await SCShareableContent.currentProcess
        let shown = try #require(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: shown)
        let settings = SCStreamConfiguration()
        settings.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
        settings.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
        settings.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        settings.queueDepth = 8
        settings.showsCursor = false
        settings.pixelFormat = kCVPixelFormatType_32BGRA
        settings.colorSpaceName = CGColorSpace.sRGB
        let stream = SCStream(filter: filter, configuration: settings, delegate: nil)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: Self.queue)
        try await stream.startCapture()
        self.stream = stream
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let status = info[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let shown = info[.displayTime] as? UInt64, let pixels = sample.imageBuffer else { return }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels), row = CVPixelBufferGetBytesPerRow(pixels)
        guard let base = CVPixelBufferGetBaseAddress(pixels), let provider = CGDataProvider(data: Data(bytes: base, count: row * height) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
        let shot = Shot(time: CMTimeGetSeconds(CMClockMakeHostTimeFromSystemUnits(shown)), image: image)
        shots.withLockUnchecked { $0.append(shot) }
    }

    func stop() async throws -> [Shot] {
        try await stream?.stopCapture()
        return shots.withLockUnchecked { $0 }
    }

    /// How sharp each of twelve parts of the window is in every frame against the last one, and pictures of the pinch's
    /// end, the first frames that differ and the last.
    func report(_ label: String, _ shots: [Shot], from start: CFTimeInterval) {
        guard let last = shots.last else { print("[TILES] film \(label): no frames"); return }
        let final = Self.pixels(last.image)
        var rows: [(CFTimeInterval, [Int])] = []
        for shot in shots where shot.time >= start - 0.05 {
            rows.append((shot.time, Self.differences(Self.pixels(shot.image), final)))
        }
        var previous: [Int] = []
        var pictures = 0
        for (index, row) in rows.enumerated() where row.1 != previous {
            previous = row.1
            print(String(format: "[TILES] film %@ %6.0f ms off by %@", label as NSString, (row.0 - start) * 1000, row.1.map(String.init).joined(separator: " ")))
            guard pictures < 6, let shot = shots.first(where: { $0.time == rows[index].0 }),
                  let png = NSBitmapImageRep(cgImage: shot.image).representation(using: .png, properties: [:]) else { continue }
            pictures += 1
            Attachment.record(png, named: "\(label)-\(Int((row.0 - start) * 1000))ms.png")
        }
        if let png = NSBitmapImageRep(cgImage: last.image).representation(using: .png, properties: [:]) {
            Attachment.record(png, named: "\(label)-last.png")
        }
    }

    private static func pixels(_ image: CGImage) -> (data: Data, width: Int, height: Int, row: Int) {
        ((image.dataProvider?.data as Data?) ?? Data(), image.width, image.height, image.bytesPerRow)
    }

    /// Mean difference in the green channel (0-255) in a grid of four by three.
    private static func differences(_ a: (data: Data, width: Int, height: Int, row: Int), _ b: (data: Data, width: Int, height: Int, row: Int)) -> [Int] {
        guard a.width == b.width, a.height == b.height, a.row == b.row else { return [] }
        var sums = [Int](repeating: 0, count: 12), counts = sums
        a.data.withUnsafeBytes { a8 in
            b.data.withUnsafeBytes { b8 in
                for y in stride(from: 0, to: a.height, by: 3) {
                    for x in stride(from: 0, to: a.width, by: 3) {
                        let i = y * a.row + x * 4 + 1, cell = y * 3 / a.height * 4 + x * 4 / a.width
                        sums[cell] += abs(Int(a8[i]) - Int(b8[i]))
                        counts[cell] += 1
                    }
                }
            }
        }
        return zip(sums, counts).map { $0 / max($1, 1) }
    }
}
