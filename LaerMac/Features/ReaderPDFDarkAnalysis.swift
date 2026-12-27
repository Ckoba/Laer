import Accelerate
import CoreGraphics
import Foundation
import simd

/// One look at a whole page, at about one pixel per point, so every tile of the page reads the same
/// backgrounds and nothing differs at tile seams.
///
/// Flat areas grow into regions. A region thick and large enough to sit behind content is a
/// background candidate: the page's paper, a panel that holds text (callout, table header, zebra
/// row), a dark area (title bar, dark slide) or a figure fill (chart bar, shape without text). Every
/// other pixel takes the nearest candidate as its background. Raster images that are mostly texture
/// rather than flat paper are photos.
struct ReaderPDFDarkAnalysis: Sendable {
    let width: Int
    let height: Int
    /// RGBA: background colour (sRGB) and role.
    let map: [UInt8]
    /// Page user space to map pixels: `(user - origin) * scale`, rows from the top.
    let scale: CGFloat
    let origin: CGPoint
    /// OKLab paper colour.
    let paper: SIMD3<Float>
    let noise: Float
    /// Photo rectangles in map pixels, rows from the top.
    let photos: [CGRect]
    /// Scanned paper in map pixels, rows from the top: grain lighter than the floor is paper.
    let scans: [CGRect]
    /// How many pairs of shapes the search for large titles compared: the work it did, for tests.
    var letteringComparisons = 0

    typealias Role = ReaderPDFDarkKernel.Role

    /// The same analysis without its pixels, kept once they are on the GPU.
    var withoutPixels: Self {
        Self(width: width, height: height, map: [], scale: scale, origin: origin, paper: paper, noise: noise, photos: photos,
             scans: scans)
    }

    /// About 1.1 map pixels per point on a letter page and 0.94 on a 16:9 slide, the scales the
    /// region rules are tuned at. A long page (a web page printed as one sheet) would fall far
    /// below that by its length alone, so it gets the same pixel budget by area instead.
    static func scale(for surface: CGSize) -> CGFloat {
        let longest = max(surface.width, surface.height, 1)
        let byLength = min(1.25, 900 / longest)
        let byArea = min(0.9, (620_000 / max(surface.width * surface.height, 1)).squareRoot())
        return min(max(byLength, byArea), 8192 / longest)
    }

    /// Stops between stages, with nil, when a page is closed, detached or replaced mid-load.
    /// - Parameters:
    ///   - pixels: RGBA8 premultiplied light render of `surface` at `scale`, opaque, rows from the top.
    ///   - images: Raster image outlines in the render's user space.
    ///   - scannedDocument: The document is a scan (`ReaderPDFScannedDocument`): a raster covering
    ///     the page is a scan, never a photo, however dense.
    ///   - portrait: The page is stored upright and portrait, as a single scanned sheet is.
    static func analyzeIfActive(pixels: UnsafeBufferPointer<UInt8>, bytesPerRow: Int, width: Int, height: Int,
                                scale: CGFloat, origin: CGPoint, images: [CGRect], scannedDocument: Bool = false,
                                portrait: Bool = false, isCancelled: () -> Bool) -> Self? {
        if isCancelled() { return nil }
        let work = Work(pixels: pixels, bytesPerRow: bytesPerRow, width: width, height: height, scale: Float(scale))
        if isCancelled() { return nil }
        work.measureFlatness()
        if isCancelled() { return nil }
        work.growRegions()
        if isCancelled() { return nil }
        work.findLettering()
        if isCancelled() { return nil }
        work.bridgeInk()
        if isCancelled() { return nil }
        work.measureThickness()
        if isCancelled() { return nil }
        let photoRects = images.map {
            CGRect(x: ($0.minX - origin.x) * scale, y: CGFloat(height) - ($0.maxY - origin.y) * scale,
                   width: $0.width * scale, height: $0.height * scale).integral
        }
        let (photos, scans) = work.selectCandidates(imageRects: photoRects, scannedDocument: scannedDocument,
                                                    portrait: portrait)
        if isCancelled() { return nil }
        work.measureHosting()
        if isCancelled() { return nil }
        let map = work.assignRoles()
        if isCancelled() { return nil }
        return Self(width: width, height: height, map: map, scale: scale, origin: origin,
                    paper: work.paper, noise: work.noise, photos: photos, scans: scans,
                    letteringComparisons: work.letteringComparisons)
    }
}

/// The analysis's working state. Every per-pixel plane is a raw buffer walked with plain loops and
/// scalar maths: arrays, ranges and SIMD types cost about a hundred times more per pixel in an
/// unoptimised (Debug) build, which made one page take seconds there.
private final class Work {
    struct Region {
        var count = 0
        /// Pixels including the ink a joined band holds.
        var closedCount = 0
        var sum = SIMD3<Float>.zero
        var thickness: Float = 0
        var hosted = 0
        var photoCount = 0
        var candidate = false
        /// A letter of a large title: ink, however large, never a background.
        var isLettering = false
        /// Bounds in map pixels: min x, min y, max x, max y.
        var bounds = SIMD4<Int32>(Int32.max, Int32.max, Int32.min, Int32.min)
        mutating func include(_ other: SIMD4<Int32>) {
            bounds = SIMD4(min(bounds.x, other.x), min(bounds.y, other.y), max(bounds.z, other.z), max(bounds.w, other.w))
        }
        func contains(_ other: SIMD4<Int32>) -> Bool {
            bounds.x <= other.x && bounds.y <= other.y && bounds.z >= other.z && bounds.w >= other.w
        }
        var role = ReaderPDFDarkKernel.Role.background
        var lab: SIMD3<Float> { sum / Float(max(count, 1)) }
    }

    let width: Int
    let height: Int
    let count: Int
    let scale: Float
    /// sRGB bytes, three per pixel.
    let rgb: UnsafeMutablePointer<UInt8>
    let l: UnsafeMutablePointer<Float>
    let a: UnsafeMutablePointer<Float>
    let b: UnsafeMutablePointer<Float>
    let flat: UnsafeMutablePointer<Bool>
    let label: UnsafeMutablePointer<Int32>
    /// Flat pixels by region, plus the ink a joined band holds (only for measuring size and thickness).
    let closed: UnsafeMutablePointer<Int32>
    let photoMask: UnsafeMutablePointer<Bool>
    /// Scratch pixel indices for fills and breadth-first walks.
    let stack: UnsafeMutablePointer<Int>
    var regions: [Region] = []
    var letteringComparisons = 0
    /// Each region's `candidate`, by region, for per-pixel lookups.
    var candidate: UnsafeMutablePointer<Bool>?
    var noise: Float = 0.01
    var paper = SIMD3<Float>(1, 0, 0)
    /// Pixels of raster images that are not photos (scans, screenshots).
    var scanArea = 0

    /// Zero-filled (or `byte`-filled) storage for `count` values.
    private static func plane<T>(_ count: Int, byte: Int32 = 0) -> UnsafeMutablePointer<T> {
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: max(count, 1))
        memset(pointer, byte, max(count, 1) * MemoryLayout<T>.stride)
        return pointer
    }

    init(pixels: UnsafeBufferPointer<UInt8>, bytesPerRow: Int, width: Int, height: Int, scale: Float) {
        self.width = width
        self.height = height
        self.scale = scale
        count = width * height
        rgb = Self.plane(count * 3)
        l = Self.plane(count)
        a = Self.plane(count)
        b = Self.plane(count)
        flat = Self.plane(count)
        label = Self.plane(count, byte: -1)
        closed = Self.plane(count, byte: -1)
        photoMask = Self.plane(count)
        stack = Self.plane(count)
        var linear = [Float](repeating: 0, count: 256)
        for value in 0..<256 {
            let c = Float(value) / 255
            linear[value] = c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        guard let source = pixels.baseAddress else { return }
        // A grey scan's grain changes tone at almost every pixel, but only ever between 256 greys.
        let greys = linear.map { OKLab.from(linear: SIMD3($0, $0, $0)) }
        let greyL = greys.map(\.x), greyA = greys.map(\.y), greyB = greys.map(\.z)
        linear.withUnsafeBufferPointer { linear in
            let linear = linear.baseAddress!
            // Pages are mostly runs of one colour: convert each new colour once.
            var last = -1
            var lastL: Float = 0, lastA: Float = 0, lastB: Float = 0
            var y = 0
            while y < height {
                let row = source + y * bytesPerRow
                var x = 0
                while x < width {
                    let s = x * 4
                    let i = y * width + x
                    let r = row[s], g = row[s + 1], bl = row[s + 2]
                    rgb[i * 3] = r
                    rgb[i * 3 + 1] = g
                    rgb[i * 3 + 2] = bl
                    let key = Int(r) << 16 | Int(g) << 8 | Int(bl)
                    if key != last, r == g, g == bl {
                        lastL = greyL[Int(r)]
                        lastA = greyA[Int(r)]
                        lastB = greyB[Int(r)]
                        last = key
                    } else if key != last {
                        let c = OKLab.from(linear: SIMD3(linear[Int(r)], linear[Int(g)], linear[Int(bl)]))
                        lastL = c.x
                        lastA = c.y
                        lastB = c.z
                        last = key
                    }
                    l[i] = lastL
                    a[i] = lastA
                    b[i] = lastB
                    x += 1
                }
                y += 1
            }
        }
    }

    deinit {
        for pointer in [UnsafeMutableRawPointer(rgb), UnsafeMutableRawPointer(l), UnsafeMutableRawPointer(a),
                        UnsafeMutableRawPointer(b), UnsafeMutableRawPointer(flat), UnsafeMutableRawPointer(label),
                        UnsafeMutableRawPointer(closed), UnsafeMutableRawPointer(photoMask), UnsafeMutableRawPointer(stack)] {
            pointer.deallocate()
        }
        candidate?.deallocate()
    }

    /// Flat: the 3x3 neighbourhood varies less than the page's grain allows.
    func measureFlatness() {
        let range: UnsafeMutablePointer<Float> = Self.plane(count)
        let spread: UnsafeMutablePointer<Float> = Self.plane(count)
        let low: UnsafeMutablePointer<Float> = Self.plane(count)
        let high: UnsafeMutablePointer<Float> = Self.plane(count)
        defer { [range, spread, low, high].forEach { $0.deallocate() } }
        range3x3(l, into: range, low: low, high: high)
        range3x3(a, into: spread, low: low, high: high)
        let spreadA = UnsafeMutablePointer<Float>.allocate(capacity: max(count, 1))
        defer { spreadA.deallocate() }
        spreadA.update(from: spread, count: count)
        range3x3(b, into: spread, low: low, high: high)
        var chroma: Float = 1.5
        vDSP_vmax(spreadA, 1, spread, 1, spread, 1, vDSP_Length(count))
        vDSP_vsmul(spread, 1, &chroma, spread, 1, vDSP_Length(count))
        vDSP_vmax(range, 1, spread, 1, range, 1, vDSP_Length(count))
        // The page's grain: the typical variation of its light areas (scans are noisier than vectors).
        var histogram = [Int](repeating: 0, count: 100)
        var light = 0
        histogram.withUnsafeMutableBufferPointer { histogram in
            var i = 0
            while i < count {
                if l[i] > 0.6 {
                    let bin = Int(range[i] * 1000)
                    histogram[bin < 99 ? bin : 99] += 1
                    light += 1
                }
                i += 1
            }
        }
        if light > 64 {
            var seen = 0
            for bin in 0..<100 {
                seen += histogram[bin]
                if seen * 2 >= light {
                    noise = min(0.06, max(0.004, Float(bin) / 1000))
                    break
                }
            }
        }
        let limit = max(0.03, noise * 3)
        var i = 0
        while i < count {
            flat[i] = range[i] < limit
            i += 1
        }
    }

    /// The range (max - min) of each pixel's 3x3 neighbourhood.
    private func range3x3(_ values: UnsafeMutablePointer<Float>, into result: UnsafeMutablePointer<Float>,
                          low: UnsafeMutablePointer<Float>, high: UnsafeMutablePointer<Float>) {
        extremes3x3(values, low: low, high: high)
        vDSP_vsub(low, 1, high, 1, result, 1, vDSP_Length(count))
    }

    /// The least and greatest value of each pixel's 3x3 neighbourhood, within the page.
    private func extremes3x3(_ values: UnsafeMutablePointer<Float>, low: UnsafeMutablePointer<Float>, high: UnsafeMutablePointer<Float>) {
        func buffer(_ plane: UnsafeMutablePointer<Float>) -> vImage_Buffer {
            vImage_Buffer(data: plane, height: vImagePixelCount(height), width: vImagePixelCount(width),
                          rowBytes: width * MemoryLayout<Float>.stride)
        }
        var source = buffer(values), least = buffer(low), greatest = buffer(high)
        vImageMin_PlanarF(&source, &least, nil, 0, 0, 3, 3, vImage_Flags(kvImageNoFlags))
        vImageMax_PlanarF(&source, &greatest, nil, 0, 0, 3, 3, vImage_Flags(kvImageNoFlags))
    }

    /// Connected flat pixels form a region. Gradual changes (gradients, uneven scan lighting)
    /// stay one region; a step between two fills breaks the flatness at the edge.
    func growRegions() {
        var start = 0
        while start < count {
            if flat[start] && label[start] < 0 {
                let id = Int32(regions.count)
                var size = 0
                var sumL: Float = 0, sumA: Float = 0, sumB: Float = 0
                var minX = Int32.max, minY = Int32.max, maxX = Int32.min, maxY = Int32.min
                label[start] = id
                stack[0] = start
                var top = 1
                while top > 0 {
                    top -= 1
                    let i = stack[top]
                    size += 1
                    sumL += l[i]
                    sumA += a[i]
                    sumB += b[i]
                    let x = i % width, y = i / width
                    if Int32(x) < minX { minX = Int32(x) }
                    if Int32(y) < minY { minY = Int32(y) }
                    if Int32(x) > maxX { maxX = Int32(x) }
                    if Int32(y) > maxY { maxY = Int32(y) }
                    if x > 0, flat[i - 1], label[i - 1] < 0 { label[i - 1] = id; stack[top] = i - 1; top += 1 }
                    if x < width - 1, flat[i + 1], label[i + 1] < 0 { label[i + 1] = id; stack[top] = i + 1; top += 1 }
                    if i >= width, flat[i - width], label[i - width] < 0 { label[i - width] = id; stack[top] = i - width; top += 1 }
                    if i + width < count, flat[i + width], label[i + width] < 0 {
                        label[i + width] = id
                        stack[top] = i + width
                        top += 1
                    }
                }
                var region = Region()
                region.count = size
                region.sum = SIMD3(sumL, sumA, sumB)
                region.bounds = SIMD4(minX, minY, maxX, maxY)
                regions.append(region)
            }
            start += 1
        }
    }

    /// A letter-like region: its size, and what its outline and holes look like.
    private struct Glyph {
        /// Its share of its bounds, holes included: about 1 for a rectangle, 0.79 for a disc.
        var solidity: Float
        var holes: Int
        /// Has one or two holes that show what lies around it, as the inside of an "o" or a "B" does.
        var hasCounters: Bool
        /// Drawn lighter than a light or coloured surface, such as white lettering on a coloured bar.
        var isKnockout: Bool
    }

    /// Shapes on shelves by their top edge, each shelf sorted from the left, so that a look around one
    /// shape meets only those near it.
    private struct Shelves {
        private static let depth: Float = 32
        private var shelves: [[(x: Float, item: Int)]]

        init(_ items: [(item: Int, bounds: SIMD4<Int32>)], height: Int) {
            shelves = Array(repeating: [], count: Int(Float(height) / Self.depth) + 1)
            for (item, bounds) in items { shelves[Int(Float(bounds.y) / Self.depth)].append((Float(bounds.x), item)) }
            for i in shelves.indices { shelves[i].sort { $0.x < $1.x } }
        }

        /// Visits the shapes whose top left corner is in this range, and maybe a few more, until `visit` returns true.
        func search(x: ClosedRange<Float>, y: ClosedRange<Float>, visit: (Int) -> Bool) {
            let first = max(0, Int(y.lowerBound / Self.depth)), last = min(shelves.count - 1, Int(y.upperBound / Self.depth))
            guard first <= last else { return }
            for shelf in shelves[first...last] {
                var low = 0, high = shelf.count
                while low < high {
                    let middle = (low + high) / 2
                    if shelf[middle].x < x.lowerBound { low = middle + 1 } else { high = middle }
                }
                while low < shelf.count, shelf[low].x <= x.upperBound {
                    if visit(shelf[low].item) { return }
                    low += 1
                }
            }
        }
    }

    /// More shapes than this are a pattern or a drawing, not a title; a sheet full of 28 pt text has about 900.
    private static let mostLetters = 1500

    /// Letters of a large title are as big and flat as a small panel, and the hole in an "o" looks
    /// like text the panel holds. What tells them apart is the company they keep: letters stand
    /// close together on a line, in one colour and in differing shapes, and some of them have
    /// counters through which the page shows. Badges in a row are all alike, and a panel is a rectangle.
    func findLettering() {
        let least = 9 * scale, most = 260 * scale
        func size(_ r: Int) -> (width: Float, height: Float) {
            // The flat part of a letter ends a pixel inside its edge.
            (Float(regions[r].bounds.z - regions[r].bounds.x + 3), Float(regions[r].bounds.w - regions[r].bounds.y + 3))
        }
        let sized = regions.indices.filter {
            let (width, height) = size($0)
            return regions[$0].count >= 12 && height >= least && height <= most && width <= height * 6
        }
        guard sized.count > 1, sized.count <= Self.mostLetters else { return }
        // Only a region large enough to pass for a background can go wrong, so only those are looked into.
        let enough = 50 * scale * scale
        var glyphs: [Int: Glyph] = [:]
        let state: UnsafeMutablePointer<UInt8> = Self.plane(count)
        defer { state.deallocate() }
        for r in sized where Float(regions[r].count) >= enough { glyphs[r] = glyph(r, state: state) }

        guard glyphs.values.contains(where: { $0.hasCounters && !$0.isKnockout }) else { return }
        let ordered = sized.sorted { regions[$0].bounds.x < regions[$1].bounds.x }
        let shelves = Shelves(ordered.map { ($0, regions[$0].bounds) }, height: self.height)
        /// Each line is walked once, whatever comes of it.
        var visited: Set<Int> = []
        /// Neither a disc nor a solid block, which only belong to a title that other letters make.
        func isLetter(_ r: Int) -> Bool {
            let own = glyphs[r] ?? glyph(r, state: state)
            glyphs[r] = own
            return !isRound(r, own) && (own.holes > 0 || own.solidity < 0.9)
        }
        /// The regions that stand in one line with `start`, if they are not all alike and one of them is surely a letter.
        func word(from start: Int) -> [Int]? {
            let lab = regions[start].lab
            var line = [start], next = 0
            visited.insert(start)
            while next < line.count {
                let own = regions[line[next]].bounds, ownHeight = size(line[next]).height
                next += 1
                // No letter that fits this one's height starts further away: one is at most 2.2 times as high,
                // 6 times as wide as high, and 1.1 times its height apart.
                shelves.search(x: Float(own.x) - 16 * ownHeight...Float(own.z) + 2.5 * ownHeight,
                               y: Float(own.y) - 2.2 * ownHeight...Float(own.w)) { r in
                    letteringComparisons += 1
                    let other = regions[r].bounds
                    guard other.y <= own.w, other.w >= own.y, !visited.contains(r) else { return false }
                    let height = size(r).height
                    let gap = Float(max(other.x - own.z, own.x - other.z))
                    let overlap = Float(min(own.w, other.w) - max(own.y, other.y))
                    guard gap < 1.1 * max(height, ownHeight), overlap > 0.35 * min(height, ownHeight),
                          max(height, ownHeight) < 2.2 * min(height, ownHeight),
                          simd_distance(regions[r].lab, lab) < 0.05 else { return false }
                    // A panel or a badge beside the title is not part of it.
                    if let glyph = glyphs[r], glyph.isKnockout || (glyph.holes > 0 && !glyph.hasCounters) { return false }
                    visited.insert(r)
                    line.append(r)
                    return false
                }
            }
            let (width, height) = size(start)
            let isWord = line.contains {
                let other = size($0)
                return abs(other.width - width) > max(2, 0.08 * width) || abs(other.height - height) > max(2, 0.08 * height)
            }
            return isWord && line.contains(where: isLetter) ? line.filter { !isDisc($0, besides: line, glyphs: glyphs) } : nil
        }
        var titles: [Int] = []
        for start in ordered where !visited.contains(start) {
            guard let glyph = glyphs[start], glyph.hasCounters, !glyph.isKnockout, let line = word(from: start) else { continue }
            for r in line { regions[r].isLettering = true }
            titles.append(start)
        }
        // A line of the same title without any counter, such as "Will Tiny", keeps the title's colour.
        for start in ordered where !visited.contains(start) {
            guard let glyph = glyphs[start], glyph.holes == 0, glyph.solidity < 0.85, !glyph.isKnockout else { continue }
            let height = size(start).height
            guard titles.contains(where: {
                simd_distance(regions[$0].lab, regions[start].lab) < 0.02
                    && max(height, size($0).height) < 1.4 * min(height, size($0).height)
            }), let line = word(from: start) else { continue }
            for r in line { regions[r].isLettering = true }
        }
        // The dot of an "i", a full stop or a loose serif goes with the letter it stands by.
        let letters = ordered.filter { regions[$0].isLettering }.map { (bounds: regions[$0].bounds, height: size($0).height, lab: regions[$0].lab) }
        guard let tallest = letters.map(\.height).max() else { return }
        let letterShelves = Shelves(letters.indices.map { ($0, letters[$0].bounds) }, height: self.height)
        for r in regions.indices where !regions[r].isLettering {
            let own = regions[r].bounds, (wide, tall) = size(r)
            let largest = max(wide, tall)
            guard largest < tallest * 0.45 else { continue }
            let lab = regions[r].lab
            letterShelves.search(x: Float(own.z) - 6.8 * tallest...Float(own.x) + 0.8 * tallest,
                                 y: Float(own.w) - 1.4 * tallest...Float(own.y) + 0.4 * tallest) {
                letteringComparisons += 1
                let letter = letters[$0]
                let room = Int32(letter.height * 0.4), aside = Int32(letter.height * 0.8)
                guard own.y >= letter.bounds.y - room, own.w <= letter.bounds.w + room,
                      own.x >= letter.bounds.x - aside, own.z <= letter.bounds.z + aside,
                      largest < letter.height * 0.45, simd_distance(lab, letter.lab) < 0.05 else { return false }
                regions[r].isLettering = true
                return true
            }
        }
    }

    /// As wide as high, and as full as a circle.
    private func isRound(_ r: Int, _ glyph: Glyph) -> Bool {
        let own = regions[r].bounds
        let width = Float(own.z - own.x), height = Float(own.w - own.y)
        return (0.74...0.84).contains(glyph.solidity) && abs(width - height) < 0.06 * height
    }

    /// A round badge beside a title, unlike a letter "o", stands on no line of the other letters.
    private func isDisc(_ r: Int, besides line: [Int], glyphs: [Int: Glyph]) -> Bool {
        guard let glyph = glyphs[r], glyph.holes > 0, isRound(r, glyph) else { return false }
        let own = regions[r].bounds
        let slack = max(2, 0.08 * Float(own.w - own.y))
        return !line.contains {
            $0 != r && (abs(Float(regions[$0].bounds.w - own.w)) <= slack || abs(Float(regions[$0].bounds.y - own.y)) <= slack)
        }
    }

    /// Looks at one region's bounds: what lies around it, and what its holes show. `state` is zero on entry and on return.
    private func glyph(_ r: Int, state: UnsafeMutablePointer<UInt8>) -> Glyph {
        let own = Int32(r), lab = regions[r].lab, bounds = regions[r].bounds
        let minX = max(0, Int(bounds.x) - 4), minY = max(0, Int(bounds.y) - 4)
        let maxX = min(width - 1, Int(bounds.z) + 4), maxY = min(height - 1, Int(bounds.w) + 4)
        var around: [Int32: Int] = [:]
        var y = minY
        while y <= maxY {
            // Counted in runs: a dictionary look-up for every pixel is slow.
            var x = minX, run = 0, last: Int32 = -1
            while x <= maxX {
                let here = label[y * width + x]
                if here != last {
                    if last >= 0, last != own { around[last, default: 0] += run }
                    last = here
                    run = 0
                }
                run += 1
                x += 1
            }
            if last >= 0, last != own { around[last, default: 0] += run }
            y += 1
        }
        // Beside another letter of the title, the surface is what is not the title's colour.
        guard let surface = around.filter({ simd_distance(regions[Int($0.key)].lab, lab) > 0.08 }).max(by: { $0.value < $1.value })
        else { return Glyph(solidity: 1, holes: 0, hasCounters: false, isKnockout: false) }
        let surfaceLab = regions[Int(surface.key)].lab

        defer {
            var y = minY
            while y <= maxY { memset(state + y * width + minX, 0, maxX - minX + 1); y += 1 }
        }
        let half = simd_distance_squared(lab, surfaceLab) / 4
        /// Hairlines and soft edges are too thin to be flat, but close a letter all the same.
        func isOpen(_ i: Int) -> Bool {
            if state[i] != 0 || label[i] == own { return false }
            if label[i] >= 0 { return true }
            let el = l[i] - lab.x, ea = a[i] - lab.y, eb = b[i] - lab.z
            return el * el + ea * ea + eb * eb > half
        }
        /// Marks what is connected to `start` without crossing the letter.
        func flood(_ start: Int) -> (size: Int, bounds: SIMD4<Int32>, nearest: Float) {
            guard isOpen(start) else { return (0, .zero, 0) }
            state[start] = 1
            stack[0] = start
            var top = 1, size = 0, nearest = Float.infinity
            var left = Int.max, up = Int.max, right = Int.min, down = Int.min
            while top > 0 {
                top -= 1
                let i = stack[top]
                size += 1
                let dl = l[i] - surfaceLab.x, da = a[i] - surfaceLab.y, db = b[i] - surfaceLab.z
                nearest = min(nearest, dl * dl + da * da + db * db)
                let x = i % width, y = i / width
                left = min(left, x); right = max(right, x); up = min(up, y); down = max(down, y)
                if x > minX, isOpen(i - 1) { state[i - 1] = 1; stack[top] = i - 1; top += 1 }
                if x < maxX, isOpen(i + 1) { state[i + 1] = 1; stack[top] = i + 1; top += 1 }
                if y > minY, isOpen(i - width) { state[i - width] = 1; stack[top] = i - width; top += 1 }
                if y < maxY, isOpen(i + width) { state[i + width] = 1; stack[top] = i + width; top += 1 }
            }
            return (size, SIMD4(Int32(left), Int32(up), Int32(right), Int32(down)), nearest.squareRoot())
        }
        for x in minX...maxX { _ = flood(minY * width + x); _ = flood(maxY * width + x) }
        for y in minY...maxY { _ = flood(y * width + minX); _ = flood(y * width + maxX) }
        // How much of its own box the letter fills, holes included. The flat part ends a pixel inside the edge.
        let across = Float(bounds.z - bounds.x + 3), tall = Float(bounds.w - bounds.y + 3)
        var filled = 0, box = 0
        y = max(0, Int(bounds.y) - 1)
        while y <= min(height - 1, Int(bounds.w) + 1) {
            var i = y * width + max(0, Int(bounds.x) - 1)
            let end = y * width + min(width - 1, Int(bounds.z) + 1)
            while i <= end {
                if state[i] == 0 { filled += 1 }
                box += 1
                i += 1
            }
            y += 1
        }
        let solidity = Float(filled) / Float(box)

        var holes: [SIMD4<Int32>] = [], pieces: [SIMD4<Int32>] = []
        var seesThrough = true
        y = Int(bounds.y)
        while y <= Int(bounds.w) {
            var i = y * width + Int(bounds.x)
            let end = y * width + Int(bounds.z)
            while i <= end {
                if isOpen(i) {
                    let isPiece = label[i] >= 0 && simd_distance(regions[Int(label[i])].lab, lab) < 0.05
                    let part = flood(i)
                    if isPiece {
                        pieces.append(part.bounds)
                    } else if part.size >= 6 {
                        holes.append(part.bounds)
                        if part.nearest > 0.12 { seesThrough = false }
                    }
                }
                i += 1
            }
            y += 1
        }
        // The inside of a "0" on a badge, in the badge's colour.
        for hole in holes where pieces.contains(where: {
            $0.x > hole.x && $0.y > hole.y && $0.z < hole.z && $0.w < hole.w
        }) { seesThrough = false }
        // Text stands well inside a pill or badge; a letter's counter reaches near its top or its foot.
        let margin = min(holes.map(\.y).min().map { $0 - bounds.y } ?? 0, holes.map(\.w).max().map { bounds.w - $0 } ?? 0)
        let isShaped = solidity < 0.98 && Float(margin) < 0.3 * tall && across < 1.6 * tall && tall < 5 * across
        return Glyph(solidity: solidity, holes: holes.count, hasCounters: (1...2).contains(holes.count) && seesThrough && isShaped,
                     isKnockout: lab.x > surfaceLab.x && surfaceLab.x >= 0.45)
    }

    /// Text inside a coloured band (a highlight, a tinted table row) cuts its flat colour into
    /// pieces too small to count as a background. Pieces of one light colour are joined across the
    /// darker ink between them, up to 5 pt away, and the joined band is measured with its ink.
    /// Pieces in the paper's colour stay apart, so white lettering on a dark bar stays lettering.
    func bridgeInk() {
        closed.update(from: label, count: count)
        var paperGuess = -1
        for r in regions.indices {
            let c = regions[r].lab
            if c.x > 0.72, (c.y * c.y + c.z * c.z).squareRoot() < 0.06,
               paperGuess < 0 || regions[r].count > regions[paperGuess].count { paperGuess = r }
        }
        let paperLab = paperGuess >= 0 ? regions[paperGuess].lab : SIMD3<Float>(1, 0, 0)
        let similar = 0.03 + 2 * noise
        let eligible = regions.map { region in
            region.count >= 2 && !region.isLettering && region.lab.x >= 0.6 && simd_distance(region.lab, paperLab) > similar
        }
        guard eligible.contains(true) else { return }
        let lightness = regions.map(\.lab.x)

        var parent = Array(Int32(0)..<Int32(regions.count))
        func root(_ r: Int32) -> Int32 {
            var r = r
            while parent[Int(r)] != r {
                parent[Int(r)] = parent[Int(parent[Int(r)])]
                r = parent[Int(r)]
            }
            return r
        }
        func join(_ a: Int32, _ b: Int32) {
            let ra = root(a), rb = root(b)
            guard ra != rb, simd_distance(regions[Int(ra)].lab, regions[Int(rb)].lab) < similar else { return }
            parent[Int(max(ra, rb))] = min(ra, rb)
        }

        let reach = max(1, Int((5 * scale).rounded()))
        let distance: UnsafeMutablePointer<UInt8> = Self.plane(count)
        defer { distance.deallocate() }
        eligible.withUnsafeBufferPointer { eligibleBuffer in
            lightness.withUnsafeBufferPointer { lightnessBuffer in
                let eligible = eligibleBuffer.baseAddress!, lightness = lightnessBuffer.baseAddress!
                let queue = stack
                var tail = 0
                var i = 0
                while i < count {
                    if label[i] >= 0 && eligible[Int(label[i])] { queue[tail] = i; tail += 1 }
                    i += 1
                }
                var head = 0
                while head < tail {
                    let i = queue[head]
                    head += 1
                    let own = closed[i]
                    let x = i % width
                    var k = 0
                    while k < 4 {
                        let n: Int
                        switch k {
                        case 0: n = x > 0 ? i - 1 : -1
                        case 1: n = x < width - 1 ? i + 1 : -1
                        case 2: n = i >= width ? i - width : -1
                        default: n = i + width < count ? i + width : -1
                        }
                        k += 1
                        if n < 0 { continue }
                        let other = closed[n]
                        if other >= 0 {
                            if other != own, eligible[Int(other)] { join(own, other) }
                            continue
                        }
                        // Only the band's own edge and ink darker than it, within reach.
                        guard Int(distance[i]) < reach, l[n] < lightness[Int(own)] + 0.02 else { continue }
                        closed[n] = own
                        distance[n] = distance[i] + 1
                        queue[tail] = n
                        tail += 1
                    }
                }
            }
        }

        var merged = regions
        for r in regions.indices where parent[r] != Int32(r) {
            let top = Int(root(Int32(r)))
            merged[top].count += regions[r].count
            merged[top].sum += regions[r].sum
            merged[top].include(regions[r].bounds)
            merged[r].count = 0
            merged[r].sum = .zero
        }
        regions = merged
        parent.withUnsafeMutableBufferPointer { parentBuffer in
            let parent = parentBuffer.baseAddress!
            for r in 0..<parentBuffer.count {
                var top = Int32(r)
                while parent[Int(top)] != top { top = parent[Int(top)] }
                parent[r] = top
            }
            var i = 0
            while i < count {
                if label[i] >= 0 { label[i] = parent[Int(label[i])] }
                if closed[i] >= 0 { closed[i] = parent[Int(closed[i])] }
                i += 1
            }
        }
    }

    /// Half the width of each region at its widest, in pixels, with chamfer distances.
    func measureThickness() {
        let distance: UnsafeMutablePointer<Float> = Self.plane(count)
        let closedCount: UnsafeMutablePointer<Int> = Self.plane(regions.count)
        let thickness: UnsafeMutablePointer<Float> = Self.plane(regions.count)
        defer { [UnsafeMutableRawPointer(distance), UnsafeMutableRawPointer(closedCount), UnsafeMutableRawPointer(thickness)].forEach { $0.deallocate() } }
        var y = 0
        while y < height {
            var x = 0
            while x < width {
                let i = y * width + x
                let own = closed[i]
                if own < 0 {
                    distance[i] = 0
                } else if x == 0 || y == 0 || x == width - 1 || y == height - 1
                    || closed[i - 1] != own || closed[i + 1] != own || closed[i - width] != own || closed[i + width] != own {
                    distance[i] = 1
                } else {
                    distance[i] = 1e9
                }
                x += 1
            }
            y += 1
        }
        let diagonal: Float = 1.4142
        y = 0
        while y < height {
            var x = 0
            while x < width {
                let i = y * width + x
                if closed[i] >= 0 {
                    var d = distance[i]
                    if x > 0, distance[i - 1] + 1 < d { d = distance[i - 1] + 1 }
                    if y > 0 {
                        if distance[i - width] + 1 < d { d = distance[i - width] + 1 }
                        if x > 0, distance[i - width - 1] + diagonal < d { d = distance[i - width - 1] + diagonal }
                        if x < width - 1, distance[i - width + 1] + diagonal < d { d = distance[i - width + 1] + diagonal }
                    }
                    distance[i] = d
                }
                x += 1
            }
            y += 1
        }
        y = height - 1
        while y >= 0 {
            var x = width - 1
            while x >= 0 {
                let i = y * width + x
                if closed[i] >= 0 {
                    var d = distance[i]
                    if x < width - 1, distance[i + 1] + 1 < d { d = distance[i + 1] + 1 }
                    if y < height - 1 {
                        if distance[i + width] + 1 < d { d = distance[i + width] + 1 }
                        if x < width - 1, distance[i + width + 1] + diagonal < d { d = distance[i + width + 1] + diagonal }
                        if x > 0, distance[i + width - 1] + diagonal < d { d = distance[i + width - 1] + diagonal }
                    }
                    distance[i] = d
                    let r = Int(closed[i])
                    closedCount[r] += 1
                    if d > thickness[r] { thickness[r] = d }
                }
                x -= 1
            }
            y -= 1
        }
        for r in regions.indices {
            regions[r].closedCount += closedCount[r]
            if thickness[r] > regions[r].thickness { regions[r].thickness = thickness[r] }
        }
    }

    /// Decides which regions may sit behind content, which images are photos and which are scanned
    /// paper. A raster covering the page is scanned paper in a scanned document, or on a portrait
    /// page (a single scanned sheet) when it is not a photo. A landscape page covered by one image
    /// in another document is more likely an exported slide, whose faint lines are the author's.
    func selectCandidates(imageRects: [CGRect], scannedDocument: Bool, portrait: Bool) -> ([CGRect], [CGRect]) {
        let pointArea = 1 / (scale * scale)
        let candidate: UnsafeMutablePointer<Bool> = Self.plane(regions.count)
        self.candidate = candidate
        for r in regions.indices {
            let area = Float(regions[r].closedCount) * pointArea
            let thick = regions[r].thickness / scale
            // Dark areas must be clearly larger than any bold glyph to keep their colour. Light
            // areas must be larger than the inside of a big white letter.
            regions[r].candidate = !regions[r].isLettering
                && (regions[r].lab.x < 0.45 ? area >= 1200 && thick >= 7 : area >= 150 && thick >= 2.2)
            candidate[r] = regions[r].candidate
        }
        // A raster image that is mostly one flat light tone (paper) is a scan, screenshot or chart.
        // A photo is texture or a spread of tones, such as a sky.
        var photos: [CGRect] = []
        var scans: [CGRect] = []
        let photoCount: UnsafeMutablePointer<Int> = Self.plane(regions.count)
        defer { photoCount.deallocate() }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        for rect in imageRects {
            let clipped = rect.intersection(bounds).integral.intersection(bounds)
            guard !clipped.isNull, Float(clipped.width * clipped.height) * pointArea >= 900 else { continue }
            var tones = [Int](repeating: 0, count: 101)
            var darkAreas: [Int: Int] = [:]
            var total = 0
            let minX = Int(clipped.minX), maxX = Int(clipped.maxX), minY = Int(clipped.minY), maxY = Int(clipped.maxY)
            let coversPage = clipped.width * clipped.height >= ReaderPDFScannedDocument.pageCover * bounds.width * bounds.height
            if coversPage, scannedDocument {
                scanArea += Int(clipped.width * clipped.height)
                scans.append(clipped)
                continue
            }
            tones.withUnsafeMutableBufferPointer { tones in
                var y = minY
                while y < maxY {
                    var x = minX
                    while x < maxX {
                        total += 1
                        let i = y * width + x
                        let r = label[i]
                        if r >= 0, candidate[Int(r)], l[i] < 0.49 {
                            darkAreas[Int(r), default: 0] += 1
                        } else if r >= 0, candidate[Int(r)], l[i] > 0.6 {
                            let tone = Int(l[i] * 100)
                            tones[tone < 100 ? tone : 100] += 1
                        }
                        x += 1
                    }
                    y += 1
                }
            }
            let paperLike = tones.indices.map { tones[max(0, $0 - 1)...min(100, $0 + 1)].reduce(0, +) }.max() ?? 0
            guard total > 0, Float(paperLike) / Float(total) < 0.3 else {
                scanArea += Int(clipped.width * clipped.height)
                if coversPage, portrait { scans.append(clipped) }
                continue
            }
            // Flat dark artwork (such as a raster footer) belongs to the background map.
            // A rounded photo rectangle would also dim the white paper just outside its clip.
            if let largest = darkAreas.values.max(), largest * 2 > total { continue }
            photos.append(clipped)
            var y = minY
            while y < maxY {
                var x = minX
                while x < maxX {
                    let i = y * width + x
                    photoMask[i] = true
                    if label[i] >= 0 { photoCount[Int(label[i])] += 1 }
                    x += 1
                }
                y += 1
            }
        }
        for r in regions.indices {
            regions[r].photoCount = photoCount[r]
            if regions[r].photoCount * 2 > regions[r].count {
                regions[r].candidate = false
                candidate[r] = false
            }
        }
        return (photos, scans)
    }

    /// The region's most common lightness and its average colour there. A gradient or a shadow
    /// joined to the paper does not tint it.
    private func commonColour(of region: Int32) -> SIMD3<Float> {
        var histogram = [Int](repeating: 0, count: 128)
        histogram.withUnsafeMutableBufferPointer { histogram in
            var i = 0
            while i < count {
                if label[i] == region {
                    let bin = Int(l[i] * 127)
                    histogram[bin < 0 ? 0 : bin > 127 ? 127 : bin] += 1
                }
                i += 1
            }
        }
        let top = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 127
        var sumL: Float = 0, sumA: Float = 0, sumB: Float = 0
        var n: Float = 0
        var i = 0
        while i < count {
            if label[i] == region {
                let bin = Int(l[i] * 127)
                if bin - top <= 1 && top - bin <= 1 {
                    sumL += l[i]
                    sumA += a[i]
                    sumB += b[i]
                    n += 1
                }
            }
            i += 1
        }
        return n > 0 ? SIMD3(sumL, sumA, sumB) / n : regions[Int(region)].lab
    }

    /// A region holds content when some ink lies wholly inside it, such as text in a callout. A
    /// gridline crossing a chart bar also touches the paper, so it does not count.
    func measureHosting() {
        guard let candidate else { return }
        let seen: UnsafeMutablePointer<Bool> = Self.plane(count)
        defer { seen.deallocate() }
        var start = 0
        while start < count {
            defer { start += 1 }
            if seen[start] || photoMask[start] || (label[start] >= 0 && candidate[Int(label[start])]) { continue }
            var size = 0
            var host: Int32 = -1
            var enclosed = true
            seen[start] = true
            stack[0] = start
            var top = 1
            while top > 0 {
                top -= 1
                let i = stack[top]
                size += 1
                let x = i % width, y = i / width
                if x == 0 || y == 0 || x == width - 1 || y == height - 1 { enclosed = false }
                var k = 0
                while k < 4 {
                    let n: Int
                    switch k {
                    case 0: n = x > 0 ? i - 1 : -1
                    case 1: n = x < width - 1 ? i + 1 : -1
                    case 2: n = i >= width ? i - width : -1
                    default: n = i + width < count ? i + width : -1
                    }
                    k += 1
                    if n < 0 { continue }
                    if label[n] >= 0 && candidate[Int(label[n])] {
                        if host < 0 { host = label[n] } else if host != label[n] { enclosed = false }
                    } else if !seen[n] && !photoMask[n] {
                        seen[n] = true
                        stack[top] = n
                        top += 1
                    }
                }
            }
            if enclosed, host >= 0 { regions[Int(host)].hosted += size }
        }

        // Text in a joined band may touch a neighbouring band or the paper. Ink the band took in
        // counts as held when it ends within the band's reach; a gridline across a bar runs on.
        memset(seen, 0, count)
        let lightness = regions.map(\.lab.x)
        lightness.withUnsafeBufferPointer { lightnessBuffer in
            let lightness = lightnessBuffer.baseAddress
            /// A pixel a joined band took in that is clearly darker than the band.
            func isHeldInk(_ i: Int) -> Bool {
                closed[i] >= 0 && closed[i] != label[i] && l[i] < lightness![Int(closed[i])] - 0.15
            }
            var start = 0
            while start < count {
                defer { start += 1 }
                guard !seen[start], isHeldInk(start) else { continue }
                let owner = closed[start]
                var size = 0
                var ends = true
                seen[start] = true
                stack[0] = start
                var top = 1
                while top > 0 {
                    top -= 1
                    let i = stack[top]
                    size += 1
                    let x = i % width
                    var k = 0
                    while k < 4 {
                        let n: Int
                        switch k {
                        case 0: n = x > 0 ? i - 1 : -1
                        case 1: n = x < width - 1 ? i + 1 : -1
                        case 2: n = i >= width ? i - width : -1
                        default: n = i + width < count ? i + width : -1
                        }
                        k += 1
                        if n < 0 { continue }
                        if closed[n] < 0 { ends = false }
                        if closed[n] == owner, !seen[n], isHeldInk(n) {
                            seen[n] = true
                            stack[top] = n
                            top += 1
                        }
                    }
                }
                if ends { regions[Int(owner)].hosted += size }
            }
        }
        measureHeadingText()
    }

    /// Text in a grey table heading may touch the rule under it, and so run on out of the band.
    /// Within the band's own box it still ends, where a gridline goes from one side to another.
    private func measureHeadingText() {
        guard let candidate else { return }
        for r in regions.indices where candidate[r] && regions[r].hosted < 12 {
            let band = regions[r].lab
            guard band.x > 0.8, (band.y * band.y + band.z * band.z).squareRoot() < 0.03 else { continue }
            let box = regions[r].bounds
            let minX = Int(box.x), minY = Int(box.y), maxX = Int(box.z), maxY = Int(box.w)
            // A row of a table, not the sky in a drawing.
            guard maxX - minX >= 3 * (maxY - minY), Float(maxY - minY) <= 40 * scale,
                  regions[r].closedCount * 10 >= (maxX - minX + 1) * (maxY - minY + 1) * 9 else { continue }
            var seen = Set<Int>()
            var held = 0
            var y = minY
            while y <= maxY {
                var x = minX
                while x <= maxX {
                    let start = y * width + x
                    x += 1
                    guard closed[start] == Int32(r), label[start] != Int32(r), l[start] < band.x - 0.15,
                          seen.insert(start).inserted else { continue }
                    var size = 0
                    var left = false, right = false, above = false, below = false
                    stack[0] = start
                    var top = 1
                    while top > 0 {
                        top -= 1
                        let i = stack[top]
                        size += 1
                        let px = i % width, py = i / width
                        if px == minX { left = true }
                        if px == maxX { right = true }
                        if py == minY { above = true }
                        if py == maxY { below = true }
                        for (n, isInside) in [(i - 1, px > minX), (i + 1, px < maxX), (i - width, py > minY), (i + width, py < maxY)]
                        where isInside && closed[n] == Int32(r) && label[n] != Int32(r) && l[n] < band.x - 0.15 {
                            if seen.insert(n).inserted { stack[top] = n; top += 1 }
                        }
                    }
                    if [left, right, above, below].count(where: { $0 }) < 2 { held += size }
                }
                y += 1
            }
            regions[r].hosted += held
        }
    }

    /// The mean colour of each pixel's 3x3 neighbourhood, and whether all of it is on the page and in one region.
    private func meansWithinRegions() -> (mean: UnsafeMutablePointer<UInt8>, inside: UnsafeMutablePointer<Bool>) {
        let mean: UnsafeMutablePointer<UInt8> = Self.plane(count * 3)
        let inside: UnsafeMutablePointer<Bool> = Self.plane(count)
        guard width > 2, height > 2 else { return (mean, inside) }
        let labels: UnsafeMutablePointer<Float> = Self.plane(count)
        let low: UnsafeMutablePointer<Float> = Self.plane(count)
        let high: UnsafeMutablePointer<Float> = Self.plane(count)
        defer { [labels, low, high].forEach { $0.deallocate() } }
        // Page labels stay far below the 2^24 whole numbers a Float holds.
        vDSP_vflt32(label, 1, labels, 1, vDSP_Length(count))
        extremes3x3(labels, low: low, high: high)
        var y = 1
        while y < height - 1 {
            var i = y * width + 1
            let end = i + width - 2
            while i < end {
                inside[i] = low[i] == high[i]
                i += 1
            }
            y += 1
        }
        // Three rows summed, then three columns, then divided, a row at a time.
        let row = width * 3
        let rows: UnsafeMutablePointer<Float> = Self.plane(row)
        let sum: UnsafeMutablePointer<Float> = Self.plane(row)
        let part: UnsafeMutablePointer<Float> = Self.plane(row)
        defer { [rows, sum, part].forEach { $0.deallocate() } }
        var ninth: Float = 9
        y = 1
        while y < height - 1 {
            let start = rgb + y * row
            vDSP_vfltu8(start - row, 1, rows, 1, vDSP_Length(row))
            vDSP_vfltu8(start, 1, part, 1, vDSP_Length(row))
            vDSP_vadd(rows, 1, part, 1, rows, 1, vDSP_Length(row))
            vDSP_vfltu8(start + row, 1, part, 1, vDSP_Length(row))
            vDSP_vadd(rows, 1, part, 1, rows, 1, vDSP_Length(row))
            let inner = vDSP_Length(row - 6)
            vDSP_vadd(rows, 1, rows + 3, 1, sum, 1, inner)
            vDSP_vadd(sum, 1, rows + 6, 1, sum, 1, inner)
            vDSP_vsdiv(sum, 1, &ninth, sum, 1, inner)
            vDSP_vfixru8(sum, 1, mean + y * row + 3, 1, inner)
            y += 1
        }
        return (mean, inside)
    }

    /// Regions too small to be a background that lie against a coloured shape and show the page
    /// behind it, such as the bay of a "C": not ink on the shape, which holds none.
    private func paperInsideFills(backgrounds: [Int]) -> [Bool] {
        var result = [Bool](repeating: false, count: regions.count)
        guard let candidate, regions.contains(where: { $0.candidate && $0.role == .fill }) else { return result }
        var isPaper = result
        for r in regions.indices where !regions[r].candidate && !regions[r].isLettering && regions[r].count >= 4 {
            let c = regions[r].lab
            isPaper[r] = backgrounds.contains {
                simd_distance(regions[$0].lab, c) < 0.04 && regions[$0].contains(regions[r].bounds)
            }
        }
        guard isPaper.contains(true) else { return result }
        /// Beside a panel that holds content, the same colour may be that panel's lettering.
        var besidePanel = result
        let reach = 4
        var i = -1
        while i + 1 < count {
            i += 1
            guard label[i] >= 0, isPaper[Int(label[i])] else { continue }
            let own = Int(label[i]), x = i % width, y = i / width
            for (n, inside) in [(i - reach, x >= reach), (i + reach, x + reach < width),
                                (i - reach * width, y >= reach), (i + reach * width, y + reach < height)] where inside {
                let other = label[n]
                guard other >= 0, candidate[Int(other)] else { continue }
                if regions[Int(other)].role == .fill { result[own] = true }
                else if simd_distance(regions[Int(other)].lab, regions[own].lab) >= 0.04 { besidePanel[own] = true }
            }
        }
        for r in result.indices where besidePanel[r] { result[r] = false }
        return result
    }

    /// Tells the kernel which cells hold a title's letters, with room for their soft edges and thin strokes.
    private func markLettering(in map: UnsafeMutablePointer<UInt8>) {
        for region in regions where region.isLettering {
            let bounds = region.bounds
            // Serifs run out beyond the flat part of a stem, further on a larger letter.
            let reach = max(3, Int(bounds.w - bounds.y) / 8)
            let minX = max(0, Int(bounds.x) - reach), maxX = min(width - 1, Int(bounds.z) + reach)
            let maxY = min(height - 1, Int(bounds.w) + reach)
            var y = max(0, Int(bounds.y) - reach)
            while y <= maxY {
                var x = minX
                while x <= maxX {
                    map[(y * width + x) * 4 + 3] |= ReaderPDFDarkKernel.letteringFlag
                    x += 1
                }
                y += 1
            }
        }
    }

    /// The map's background for every pixel: a candidate's own local colour, or the colour of the
    /// nearest candidate pixel (breadth first).
    func assignRoles() -> [UInt8] {
        guard let candidate else { return [UInt8](repeating: 255, count: count * 4) }
        // Paper: the largest light, nearly neutral candidate.
        var paperRegion = -1
        var paperCount = 0
        for r in regions.indices where regions[r].candidate {
            let c = regions[r].lab
            if c.x > 0.72, (c.y * c.y + c.z * c.z).squareRoot() < 0.06, regions[r].count > paperCount {
                paperCount = regions[r].count
                paperRegion = r
            }
        }
        if paperRegion >= 0 {
            paper = commonColour(of: Int32(paperRegion))
            // A scanned page's tint (beige, grey) is the scanner's, so every page of a document
            // shares one dark paper. A vector page's tint is the author's and stays as a dark tint.
            if scanArea * 2 < count { paper = SIMD3(paper.x, 0, 0) }
        }
        for r in regions.indices where regions[r].candidate {
            let c = regions[r].lab
            let chroma = (c.y * c.y + c.z * c.z).squareRoot()
            if c.x / max(paper.x, 0.05) < 0.49 {
                regions[r].role = .dark
            } else if r == paperRegion || regions[r].hosted >= 12 || regions[r].count * 8 > count
                        || (c.x > 0.93 * paper.x && chroma < 0.04) {
                regions[r].role = .background
            } else {
                regions[r].role = .fill
            }
        }
        // A fill in the colour of a background it lies within is part of it, such as the inside of a
        // large "o". A chart bar in the colour of a table header elsewhere stays a bar.
        let backgrounds = regions.indices.filter { regions[$0].candidate && regions[$0].role == .background }
        for r in regions.indices where regions[r].candidate && regions[r].role == .fill {
            let c = regions[r].lab
            if backgrounds.contains(where: {
                simd_distance(regions[$0].lab, c) < 0.04 && regions[$0].contains(regions[r].bounds)
            }) { regions[r].role = .background }
        }
        let openings = paperInsideFills(backgrounds: backgrounds)
        let roles = regions.map(\.role.rawValue)

        let map: UnsafeMutablePointer<UInt8> = Self.plane(count * 4, byte: 255)
        let source: UnsafeMutablePointer<Int32> = Self.plane(count, byte: -1)
        let held: UnsafeMutablePointer<Int> = Self.plane(count)
        defer { [UnsafeMutableRawPointer(map), UnsafeMutableRawPointer(source), UnsafeMutableRawPointer(held)].forEach { $0.deallocate() } }
        let (mean, inside) = meansWithinRegions()
        defer { mean.deallocate(); inside.deallocate() }
        /// The greens among the backgrounds' colours.
        var hasGreen = [Bool](repeating: false, count: 256)
        let queue = stack
        var tail = 0
        var heldTail = 0
        roles.withUnsafeBufferPointer { roles in
            var i = 0
            while i < count {
                defer { i += 1 }
                let own = label[i]
                guard own >= 0, candidate[Int(own)] || openings[Int(own)] else { continue }
                // Local colour: the mean of the same region's pixels around it.
                if inside[i] {
                    map[i * 4] = mean[i * 3]
                    map[i * 4 + 1] = mean[i * 3 + 1]
                    map[i * 4 + 2] = mean[i * 3 + 2]
                } else {
                    let x = i % width, y = i / width
                    var sumR = 0, sumG = 0, sumB = 0, n = 0
                    var yy = y > 0 ? y - 1 : 0
                    while yy <= (y < height - 1 ? y + 1 : height - 1) {
                        var xx = x > 0 ? x - 1 : 0
                        while xx <= (x < width - 1 ? x + 1 : width - 1) {
                            let j = yy * width + xx
                            if label[j] == own {
                                sumR += Int(rgb[j * 3])
                                sumG += Int(rgb[j * 3 + 1])
                                sumB += Int(rgb[j * 3 + 2])
                                n += 1
                            }
                            xx += 1
                        }
                        yy += 1
                    }
                    map[i * 4] = UInt8((Float(sumR) / Float(n)).rounded())
                    map[i * 4 + 1] = UInt8((Float(sumG) / Float(n)).rounded())
                    map[i * 4 + 2] = UInt8((Float(sumB) / Float(n)).rounded())
                }
                hasGreen[Int(map[i * 4 + 1])] = true
                map[i * 4 + 3] = roles[Int(own)]
                source[i] = Int32(i)
                queue[tail] = i
                tail += 1
                if closed[i] == own {
                    held[heldTail] = i
                    heldTail += 1
                }
            }
        }
        // Ink a joined band holds takes the band's colour first, even where the paper is nearer.
        var head = 0
        while head < heldTail {
            let i = held[head]
            head += 1
            let x = i % width
            let from = Int(source[i])
            var k = 0
            while k < 4 {
                let n: Int
                switch k {
                case 0: n = x > 0 ? i - 1 : -1
                case 1: n = x < width - 1 ? i + 1 : -1
                case 2: n = i >= width ? i - width : -1
                default: n = i + width < count ? i + width : -1
                }
                k += 1
                guard n >= 0, source[n] < 0, closed[n] == label[from] else { continue }
                source[n] = Int32(from)
                map[n * 4] = map[from * 4]
                map[n * 4 + 1] = map[from * 4 + 1]
                map[n * 4 + 2] = map[from * 4 + 2]
                map[n * 4 + 3] = map[from * 4 + 3]
                held[heldTail] = n
                heldTail += 1
                queue[tail] = n
                tail += 1
            }
        }
        // A pixel the same colour as a background close by belongs to it, such as the corner of a
        // highlight next to a glyph, where the paper is nearer by distance.
        let tolerance = (0.055 + 2 * noise) * 255
        let reach = 3
        // Most ink is too far from every background in green alone to look around for one.
        let greens = hasGreen.indices.filter { hasGreen[$0] }
        let nearBackground = (0..<256).map { green in greens.contains { abs(Float($0 - green)) < tolerance } }
        var seeded: [(Int, Int)] = []
        var i = 0
        while i < count {
            defer { i += 1 }
            guard source[i] < 0, nearBackground[Int(rgb[i * 3 + 1])] else { continue }
            let x = i % width, y = i / width
            let ownR = Int(rgb[i * 3]), ownG = Int(rgb[i * 3 + 1]), ownB = Int(rgb[i * 3 + 2])
            var best = -1
            var bestDistance = tolerance * tolerance
            var yy = y > reach ? y - reach : 0
            while yy <= (y + reach < height - 1 ? y + reach : height - 1) {
                var xx = x > reach ? x - reach : 0
                while xx <= (x + reach < width - 1 ? x + reach : width - 1) {
                    let j = yy * width + xx
                    xx += 1
                    let from = source[j]
                    guard from >= 0, label[Int(from)] == label[j] || from == Int32(j) else { continue }
                    let dr = ownR - Int(map[j * 4]), dg = ownG - Int(map[j * 4 + 1]), db = ownB - Int(map[j * 4 + 2])
                    let distance = Float(dr * dr + dg * dg + db * db)
                    if distance < bestDistance { bestDistance = distance; best = j }
                }
                yy += 1
            }
            if best >= 0 { seeded.append((i, best)) }
        }
        for (i, from) in seeded {
            source[i] = Int32(from)
            map[i * 4] = map[from * 4]
            map[i * 4 + 1] = map[from * 4 + 1]
            map[i * 4 + 2] = map[from * 4 + 2]
            map[i * 4 + 3] = map[from * 4 + 3]
            queue[tail] = i
            tail += 1
        }
        head = 0
        while head < tail {
            let i = queue[head]
            head += 1
            let x = i % width
            let from = Int(source[i])
            var k = 0
            while k < 4 {
                let n: Int
                switch k {
                case 0: n = x > 0 ? i - 1 : -1
                case 1: n = x < width - 1 ? i + 1 : -1
                case 2: n = i >= width ? i - width : -1
                default: n = i + width < count ? i + width : -1
                }
                k += 1
                guard n >= 0, source[n] < 0 else { continue }
                source[n] = Int32(from)
                map[n * 4] = map[from * 4]
                map[n * 4 + 1] = map[from * 4 + 1]
                map[n * 4 + 2] = map[from * 4 + 2]
                map[n * 4 + 3] = map[from * 4 + 3]
                queue[tail] = n
                tail += 1
            }
        }
        markLettering(in: map)
        return Array(UnsafeBufferPointer(start: map, count: count * 4))
    }
}

enum OKLab {
    static func from(linear l: SIMD3<Float>) -> SIMD3<Float> {
        let L = cbrt(0.4122214708 * l.x + 0.5363325363 * l.y + 0.0514459929 * l.z)
        let M = cbrt(0.2119034982 * l.x + 0.6806995451 * l.y + 0.1073969566 * l.z)
        let S = cbrt(0.0883024619 * l.x + 0.2817188376 * l.y + 0.6299787005 * l.z)
        return SIMD3(0.2104542553 * L + 0.7936177850 * M - 0.0040720468 * S,
                     1.9779984951 * L - 2.4285922050 * M + 0.4505937099 * S,
                     0.0259040371 * L + 0.7827717662 * M - 0.8086757660 * S)
    }
}
