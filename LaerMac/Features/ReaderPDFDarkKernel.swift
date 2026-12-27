import Metal

/// The per-pixel pass over PDFKit's own light rendering of a tile. It runs once per tile, when
/// PDFKit renders it, so scrolling composites finished tiles at no extra cost.
///
/// Each pixel is read against its local background from the page map (one texel per analysis
/// cell, four nearest cells as candidates). A pixel that matches a background candidate takes that
/// background's dark colour. Any other pixel is treated as a two-colour mix of the background and
/// the strongest nearby pixel (its "core", the full-coverage ink), and is recomposed from their
/// dark colours with the same coverage. That keeps antialiased glyph edges exactly as wide as in
/// light mode and gives each run of text one colour, whatever its weight or size.
///
/// That needs strokes with a full-coverage core. Zoomed far out a stroke is thinner than a pixel and
/// its core is grey, so a page smaller than one pixel per point is drawn and remapped at a multiple of
/// its size and then averaged down (`shrinkPage`).
enum ReaderPDFDarkKernel {
    struct Parameters {
        /// Tile pixel centre to analysis texel, as an affine matrix.
        var matrix: SIMD4<Float>
        var offset: SIMD2<Float>
        var mapSize: SIMD2<Int32>
        /// Inclusive tile indices of pixels fully inside the page.
        var interior: SIMD4<Int32> = .zero
        /// OKLab of the page's paper.
        var paper: SIMD4<Float>
        var noise: Float
        var photoCount: Int32
        var scanCount: Int32
        var spare: Int32 = 0
        /// Up to 4 rectangles of scanned paper in analysis texels: (minX, minY, maxX, maxY). The photos, of which a
        /// page can hold any number, are their own buffer of such rectangles.
        var scans: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    }

    static let maxScans = 4

    enum Role: UInt8 {
        case background = 0, fill = 2, dark = 3
    }

    /// Added to a cell's role where a large title's letters stand.
    static let letteringFlag: UInt8 = 8

    static let source = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct Parameters {
        float4 matrix;
        float2 offset;
        int2 mapSize;
        int4 interior;
        float4 paper;
        float noise;
        int photoCount;
        int scanCount;
        int spare;
        float4 scans[4];
    };

    constant float PAPER_L = 0.2351;   // #1E1E1E
    constant float INK_L = 0.8862;     // #DADADA
    constant float PHOTO_DIM = 0.88;
    constant float BG_SLOPE = 0.5;
    constant float KNEE_LOW = 0.40;    // Backgrounds darker than this keep their authored colour.
    constant float KNEE_HIGH = 0.64;
    // On scanned paper, anything within this share of the paper's lightness is grain, not ink: it
    // turns to paper (the fallback renderer's white point of 78% grey, in OKLab lightness).
    constant float SCAN_FLOOR = 0.2;
    // Map cells around a pixel, nearest first: the four nearest, then two rings.
    constant int2 CELL_ORDER[36] = {
        int2(0, 0), int2(1, 0), int2(0, 1), int2(1, 1), int2(0, -1), int2(1, -1),
        int2(-1, 0), int2(2, 0), int2(-1, 1), int2(2, 1), int2(0, 2), int2(1, 2),
        int2(-1, -1), int2(2, -1), int2(-1, 2), int2(2, 2), int2(0, -2), int2(1, -2),
        int2(-2, 0), int2(3, 0), int2(-2, 1), int2(3, 1), int2(0, 3), int2(1, 3),
        int2(-1, -2), int2(2, -2), int2(-2, -1), int2(3, -1), int2(-2, 2), int2(3, 2),
        int2(-1, 3), int2(2, 3), int2(-2, -2), int2(3, -2), int2(-2, 3), int2(3, 3)
    };

    static float lin(float c) { return c <= 0.04045 ? c / 12.92 : powr((c + 0.055) / 1.055, 2.4); }
    static float enc(float c) { c = clamp(c, 0.0, 1.0); return c <= 0.0031308 ? c * 12.92 : 1.055 * powr(c, 1.0 / 2.4) - 0.055; }
    static float cbrtp(float x) { return x <= 0.0 ? 0.0 : powr(x, 1.0 / 3.0); }

    static float3 toLab(float3 s) {
        float3 l = float3(lin(s.r), lin(s.g), lin(s.b));
        float L = cbrtp(0.4122214708 * l.r + 0.5363325363 * l.g + 0.0514459929 * l.b);
        float M = cbrtp(0.2119034982 * l.r + 0.6806995451 * l.g + 0.1073969566 * l.b);
        float S = cbrtp(0.0883024619 * l.r + 0.2817188376 * l.g + 0.6299787005 * l.b);
        return float3(0.2104542553 * L + 0.7936177850 * M - 0.0040720468 * S,
                      1.9779984951 * L - 2.4285922050 * M + 0.4505937099 * S,
                      0.0259040371 * L + 0.7827717662 * M - 0.8086757660 * S);
    }

    static float3 labToLinear(float3 c) {
        float l = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z;
        float m = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z;
        float s = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z;
        l = l * l * l; m = m * m * m; s = s * s * s;
        return float3(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                      -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                      -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
    }

    static bool inGamut(float3 rgb) { return all(rgb >= -0.0005) && all(rgb <= 1.0005); }

    /// Keeps lightness and hue. Chroma shrinks until the colour fits sRGB, so nothing clips to a
    /// different hue.
    static float3 fromLab(float L, float2 ab) {
        float3 rgb = labToLinear(float3(L, ab));
        if (!inGamut(rgb)) {
            float lo = 0.0, hi = 1.0;
            for (int i = 0; i < 8; i++) {
                float mid = 0.5 * (lo + hi);
                if (inGamut(labToLinear(float3(L, ab * mid)))) lo = mid; else hi = mid;
            }
            rgb = labToLinear(float3(L, ab * lo));
        }
        return float3(enc(rgb.r), enc(rgb.g), enc(rgb.b));
    }

    static float luminance(float3 s) {
        return 0.2126 * lin(s.r) + 0.7152 * lin(s.g) + 0.0722 * lin(s.b);
    }

    /// A colour's depth below the paper counted from the grain floor up (`SCAN_FLOOR` on scanned
    /// paper, 0 elsewhere). `depth` is 0 at the paper and 1 at black.
    static float aboveGrain(float depth, float grain) {
        return grain > 0.0 ? max(0.0, depth - grain) / (1.0 - grain) : depth;
    }

    static float scanFloor(float2 a, constant Parameters& p) {
        for (int i = 0; i < p.scanCount; i++) {
            float4 r = p.scans[i];
            if (a.x >= r.x && a.x < r.z && a.y >= r.y && a.y < r.w) return SCAN_FLOOR;
        }
        return 0.0;
    }

    /// Paper and backgrounds that hold content: lightness falls with the colour's depth below the
    /// paper, so white paper meets #1E1E1E and tinted panels stay distinguishable. The paper's own
    /// tint (beige or grey scans) is removed so every page of a document shares one paper.
    static float3 background(float3 s, constant Parameters& p, float grain) {
        float3 c = toLab(s);
        float relative = min(c.x / max(p.paper.x, 0.05), 1.0);
        // Dark areas keep their colour. A soft knee joins them to the remapped light range, so a
        // gradient from navy to white turns without a ridge.
        float t = smoothstep(KNEE_LOW, KNEE_HIGH, relative);
        if (t <= 0.0) return s;
        float depth = aboveGrain(max(0.0, (1.0 - relative) - p.noise) / (1.0 - p.noise), grain);
        float L = mix(c.x, PAPER_L + BG_SLOPE * depth, t);
        float2 ab = mix(c.yz, (c.yz - p.paper.yz * relative) * 0.85, t);
        return fromLab(L, ab);
    }

    /// Chart bars and shapes that hold no text keep their colour, capped so pastel fills do not glare.
    static float3 figureFill(float3 s) {
        float3 c = toLab(s);
        return fromLab(min(c.x, 0.80), c.yz);
    }

    static float3 roleColour(float3 s, int role, constant Parameters& p, float grain) {
        if (role == 3) return s;
        if (role == 2) return figureFill(s);
        return background(s, p, grain);
    }

    /// Full-coverage ink against its dark background: as far from the background as the ink was
    /// from its light background, at least 4.5:1 for anything that read as text, with its hue.
    static float3 ink(float3 k, float3 b, float3 mappedB, constant Parameters& p, float grain, bool lettering) {
        float3 kl = toLab(k);
        float3 bl = toLab(b);
        float3 ml = toLab(mappedB);
        float d = kl.x < bl.x ? (bl.x - kl.x) / max(bl.x, 0.001) : (kl.x - bl.x) / max(1.0 - bl.x, 0.08);
        if (lettering && d > SCAN_FLOOR + 0.05) grain = 0.0;  // A title is far too large to be grain.
        d = aboveGrain(clamp((d - p.noise) / (1.0 - p.noise), 0.0, 1.0), grain);
        float s = 1.0 - powr(1.0 - d, 2.2);
        // Faint specks just past the floor fade out rather than light up; ink is far past it.
        if (grain > 0.0) s *= smoothstep(0.0, 0.25, d);
        float L = ml.x + s * (INK_L - ml.x);
        if (d > 0.25) {
            float required = 4.6 * (luminance(mappedB) + 0.05) - 0.05;
            float floorL = cbrtp(min(required, 1.0));
            L = max(L, mix(L, floorL, smoothstep(0.25, 0.4, d)));
        }
        // A large title keeps its own brightness, as a coloured shape does.
        if (lettering && kl.x < bl.x) L = max(L, min(kl.x, 0.80));
        // A thin stroke's core is ink blended with the band under it; its tint is the band's, not
        // the ink's, so dark ink takes back the band's share of colour.
        float2 hue = kl.x < bl.x ? kl.yz - bl.yz * (kl.x / max(bl.x, 0.001)) : kl.yz;
        return fromLab(min(L, 0.97), hue);
    }

    struct Candidate { float3 colour; int role; };

    static Candidate cell(texture2d<float, access::read> map, int2 at, int2 size) {
        uint2 q = uint2(clamp(at, int2(0), size - 1));
        float4 v = map.read(q);
        return Candidate{ v.rgb, int(round(v.a * 255.0)) & 7 };
    }

    /// Whether a cell holds, or lies against, a letter of a large title.
    static bool isLettering(texture2d<float, access::read> map, int2 at, int2 size) {
        return (int(round(map.read(uint2(clamp(at, int2(0), size - 1))).a * 255.0)) & 8) != 0;
    }

    /// Each map cell's own dark colour, once per page: most pixels are exactly their cell's colour.
    kernel void mapColours(texture2d<float, access::read> map [[texture(0)]],
                           texture2d<float, access::write> mapped [[texture(1)]],
                           constant Parameters& p [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= map.get_width() || gid.y >= map.get_height()) return;
        float4 v = map.read(gid);
        float grain = scanFloor(float2(gid) + 0.5, p);
        // Alpha 1 when every cell a pixel here may consult holds the same background, so the
        // pixel's search for nearby backgrounds can stop at one.
        bool uniform = true;
        for (int i = 1; i < 36 && uniform; i++) {
            float4 w = map.read(uint2(clamp(int2(gid) + CELL_ORDER[i], int2(0), p.mapSize - 1)));
            float3 d = w.rgb - v.rgb;
            uniform = dot(d, d) < 0.0004 && abs(w.a - v.a) < 0.002;
        }
        mapped.write(float4(roleColour(v.rgb, int(round(v.a * 255.0)) & 7, p, grain), uniform ? 1.0 : 0.0), gid);
    }

    kernel void darkPage(texture2d<float, access::read> source [[texture(0)]],
                         texture2d<float, access::write> target [[texture(1)]],
                         texture2d<float, access::read> map [[texture(2)]],
                         texture2d<float, access::read> mapped [[texture(3)]],
                         constant Parameters& p [[buffer(0)]],
                         constant float4* photos [[buffer(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
        uint width = source.get_width(), height = source.get_height();
        if (gid.x >= width || gid.y >= height) return;
        // Quartz has already blended partial page pixels with the white scratch surface.
        // Extend the interior colour to the edge and let the destination clip apply coverage once.
        int2 sampleAt = clamp(int2(gid), p.interior.xy, p.interior.zw);
        float3 c = source.read(uint2(sampleAt)).rgb;
        float2 g = float2(sampleAt) + 0.5;
        float2 a = float2(p.matrix.x * g.x + p.matrix.z * g.y + p.offset.x,
                          p.matrix.y * g.x + p.matrix.w * g.y + p.offset.y);

        for (int i = 0; i < p.photoCount; i++) {
            float4 r = photos[i];
            if (a.x >= r.x && a.x < r.z && a.y >= r.y && a.y < r.w) {
                target.write(float4(c * PHOTO_DIM, 1.0), gid);
                return;
            }
        }

        float grain = scanFloor(a, p);

        // Backgrounds near the pixel: the four nearest cells, then the ring around them (light
        // backgrounds only, so ink next to a dark bar is not taken for the bar), without repeats.
        int2 base = int2(floor(a - 0.5));
        float tolerance = 0.055 + 2.0 * p.noise;
        float tolerance2 = tolerance * tolerance;
        // Most pixels are background matching one of the four nearest cells: finish them here.
        {
            int nearBest = -1;
            float nearDistance = tolerance2;
            Candidate near[4];
            for (int i = 0; i < 4; i++) {
                near[i] = cell(map, base + CELL_ORDER[i], p.mapSize);
                float3 d = c - near[i].colour;
                float distance = dot(d, d);
                if (distance < nearDistance) { nearDistance = distance; nearBest = i; }
            }
            if (nearBest >= 0) {
                float3 colour = nearDistance < 1e-5
                    ? mapped.read(uint2(clamp(base + CELL_ORDER[nearBest], int2(0), p.mapSize - 1))).rgb
                    : roleColour(c, near[nearBest].role, p, grain);
                target.write(float4(colour, 1.0), gid);
                return;
            }
        }

        Candidate cands[8];
        int n = 0;
        bool uniform = mapped.read(uint2(clamp(base, int2(0), p.mapSize - 1))).a > 0.5;
        if (uniform) cands[n++] = cell(map, base, p.mapSize);
        for (int i = 0; !uniform && i < 36 && n < 8; i++) {
            Candidate candidate = cell(map, base + CELL_ORDER[i], p.mapSize);
            if (i >= 4 && candidate.role == 3) continue;
            bool repeat = false;
            for (int j = 0; j < n; j++) {
                float3 d = cands[j].colour - candidate.colour;
                if (dot(d, d) < 0.0004 && cands[j].role == candidate.role) { repeat = true; break; }
            }
            if (!repeat) cands[n++] = candidate;
        }

        // A thin paper margin around a band can be too narrow to form its own
        // region. Include paper in the same two-cell search radius at the page
        // boundary, independent of how many device pixels it covers at this zoom.
        bool pageEdge = any(min(a, float2(p.mapSize) - a) <= 2.0);
        if (pageEdge && n < 8) cands[n++] = Candidate{float3(1.0), 0};

        int best = -1;
        float bestDistance = tolerance2;
        for (int i = 0; i < n; i++) {
            float3 d = c - cands[i].colour;
            float distance = dot(d, d);
            if (distance < bestDistance) { bestDistance = distance; best = i; }
        }
        if (best >= 0) {
            target.write(float4(roleColour(c, cands[best].role, p, grain), 1.0), gid);
            return;
        }

        // The antialiased edge between two backgrounds (a highlight meeting the paper) is a blend
        // of them, not ink: it becomes the same blend of their dark colours.
        // Dark areas keep the ink path, so text next to a title bar stays text.
        float edgeResidual = tolerance2 * 0.25;
        float3 edge = float3(0.0);
        bool onEdge = false;
        for (int i = 0; i < n; i++) {
            for (int j = i + 1; j < n; j++) {
                float3 span = cands[j].colour - cands[i].colour;
                float length2 = dot(span, span);
                if (length2 < tolerance2) continue;
                if (!pageEdge && (cands[i].role == 3 || cands[j].role == 3)) continue;
                float t = clamp(dot(c - cands[i].colour, span) / length2, 0.0, 1.0);
                float3 d = c - (cands[i].colour + t * span);
                float residual = dot(d, d);
                if (residual < edgeResidual) {
                    edgeResidual = residual;
                    edge = mix(roleColour(cands[i].colour, cands[i].role, p, grain),
                               roleColour(cands[j].colour, cands[j].role, p, grain), t);
                    onEdge = true;
                }
            }
        }
        if (onEdge) {
            target.write(float4(edge, 1.0), gid);
            return;
        }

        Candidate home = cell(map, int2(floor(a)), p.mapSize);
        float3 b = home.colour;

        // The strongest pixel nearby is the stroke's full-coverage colour.
        float3 k = c;
        int2 kOffset = int2(0);
        float strongest = dot(c - b, c - b);
        for (int dy = -2; dy <= 2; dy++) {
            for (int dx = -2; dx <= 2; dx++) {
                int2 q = clamp(sampleAt + int2(dx, dy), p.interior.xy, p.interior.zw);
                float3 s = source.read(uint2(q)).rgb;
                float distance = dot(s - b, s - b);
                if (distance > strongest) { strongest = distance; k = s; kOffset = q - sampleAt; }
            }
        }
        // Near the border of a band the pixel's own cell may be the wrong side: take the nearby
        // background that best explains the pixel as a blend towards the core.
        int homeRole = home.role;
        float3 kb = k - b;
        float coverage = clamp(dot(c - b, kb) / max(dot(kb, kb), 1e-5), 0.0, 1.0);
        float3 miss = c - (b + coverage * kb);
        float bestMiss = dot(miss, miss) - 1e-4;
        for (int i = 0; i < n; i++) {
            float3 bi = cands[i].colour;
            float3 kbi = k - bi;
            float ti = clamp(dot(c - bi, kbi) / max(dot(kbi, kbi), 1e-5), 0.0, 1.0);
            float3 m = c - (bi + ti * kbi);
            if (dot(m, m) < bestMiss) {
                bestMiss = dot(m, m);
                b = bi; kb = kbi; coverage = ti; homeRole = cands[i].role;
            }
        }

        // The core may itself be another background (the edge of a panel or a bar): judge it
        // against the cells around the core.
        float2 ka = a + float2(p.matrix.x * kOffset.x + p.matrix.z * kOffset.y,
                               p.matrix.y * kOffset.x + p.matrix.w * kOffset.y);
        int2 kbase = int2(floor(ka - 0.5));
        int coreRole = -1;
        float coreDistance = tolerance2;
        for (int i = 0; i < 4; i++) {
            float3 d = k - cell(map, kbase + int2(i & 1, i >> 1), p.mapSize).colour;
            float distance = dot(d, d);
            if (distance < coreDistance) {
                coreDistance = distance;
                coreRole = cell(map, kbase + int2(i & 1, i >> 1), p.mapSize).role;
            }
        }
        float3 mappedB = roleColour(b, homeRole, p, grain);
        float3 mappedK;
        if (coreRole >= 0) mappedK = roleColour(k, coreRole, p, grain);
        else if (homeRole == 3) mappedK = k;  // Authored colours on a dark area stay.
        else if (luminance(k) > luminance(b) && (luminance(k) + 0.05) < 1.9 * (luminance(b) + 0.05)) {
            // Lighter than a light band but too faint to be its text: paper showing through, such
            // as the gap between two highlighted lines.
            mappedK = background(k, p, grain);
        }
        else mappedK = ink(k, b, mappedB, p, grain, isLettering(map, int2(floor(a)), p.mapSize));
        target.write(float4(mix(mappedB, mappedK, coverage), 1.0), gid);
    }

    /// A tile drawn dark at a multiple of its size, averaged down to its own pixels.
    kernel void shrinkPage(texture2d<float, access::read> source [[texture(0)]],
                           texture2d<float, access::write> target [[texture(1)]],
                           constant uint& factor [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= target.get_width() || gid.y >= target.get_height()) return;
        float3 sum = float3(0.0);
        for (uint y = 0; y < factor; y++) {
            for (uint x = 0; x < factor; x++) sum += source.read(gid * factor + uint2(x, y)).rgb;
        }
        target.write(float4(sum / float(factor * factor), 1.0), gid);
    }
    """#
}
