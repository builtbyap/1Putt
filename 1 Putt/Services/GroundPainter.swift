import CoreGraphics
import Foundation
import Metal
import simd

/// Paints a hole's ground with the grass and sand of the driving range. The colors, noise
/// and 10-yard mowing bands are the shader in `RangeWeb/src/RangeGround.jsx`. The range runs
/// it every frame around a straight fairway; here it follows the mapped outlines and runs once
/// per hole. The kernel is compiled from source at run time, so the project needs no Metal files.
nonisolated enum GroundPainter {
    struct Image: Sendable {
        /// sRGB with an unused fourth byte. The top row is the far end of the hole.
        var pixels: [UInt8]
        var width: Int
        var height: Int
    }

    enum Failure: Error {
        case noDevice
        case tooLarge
        case failed
    }

    static let metersPerPixel = 0.25
    static let maxPixels = 4096

    // sRGB. The first seven are the range's.
    static let fairwayLight = 0x6FA64A
    static let fairwayDark = 0x4A7D2E
    static let firstCut = 0x528733
    static let rough = 0x355E27
    static let dry = 0x9A9A55
    static let sand = 0xD9CEB0
    // The range has no greens or tee boxes. These continue its palette.
    static let green = 0x7FBA56
    static let tee = 0x68A046
    /// Average rough, for the plain ground past the picture.
    static let distantRough = 0x335B25

    /// Shadow length for each meter of height, across and along the hole. `Round3DScene` puts
    /// the sun where these come from.
    static let shadowSlope = SIMD2(0.31, -0.16)
    /// Light left in the middle of a tree's shadow.
    static let shadeLight = 0.5
    static let slopeShading: Float = 0.45

    /// Surface ids written by `surfaces`. Rough is ground that is none of the others.
    enum Surface: UInt8 {
        case rough = 0
        case fairway = 1
        case green = 2
        case tee = 3
        case sand = 4
        case water = 5
        /// Mapped soil, when a hole has it. The current importer has no soil outline.
        case soil = 6
    }

    static func paint(layout: HoleLayout, trees: [HoleLayout.Tree] = [], terrain: BunkerTerrain, bounds: CGRect) throws -> Image {
        let longest = Double(max(bounds.width, bounds.height))
        let scale = max(metersPerPixel, longest / Double(maxPixels))
        let width = Int(Double(bounds.width) / scale), height = Int(Double(bounds.height) / scale)
        guard width > 0, height > 0 else { throw Failure.tooLarge }

        let kinds: [Feature.Kind: UInt32] = [.fairway: 0, .green: 1, .tee: 2, .bunker: 3]
        var edges: [SIMD4<Float>] = []
        var areas: [Area] = []
        for area in layout.areas {
            guard let kind = kinds[area.kind] else { continue }
            let first = edges.count
            var previous = area.polygon[area.polygon.count - 1]
            for corner in area.polygon {
                edges.append(SIMD4(Float(previous.x), Float(previous.y), Float(corner.x), Float(corner.y)))
                previous = corner
            }
            areas.append(Area(
                bounds: SIMD4(Float(area.bounds.minX), Float(area.bounds.minY), Float(area.bounds.maxX), Float(area.bounds.maxY)),
                kind: kind, first: UInt32(first), count: UInt32(edges.count - first)
            ))
        }
        let shade = shade(trees: trees, terrain: terrain, bounds: bounds)
        let setup = Setup(
            bounds: SIMD4(Float(bounds.minX), Float(bounds.minY), Float(bounds.width), Float(bounds.height)),
            width: UInt32(width), height: UInt32(height), areaCount: UInt32(areas.count), shadeWidth: UInt32(shade.width),
            colors: (
                linear(fairwayLight), linear(fairwayDark), linear(firstCut), linear(rough), linear(dry),
                linear(sand), linear(green), linear(tee), linear(distantRough)
            )
        )
        // Metal doesn't accept empty buffers.
        if areas.isEmpty { areas.append(Area(bounds: .zero, kind: 0, first: 0, count: 0)) }
        if edges.isEmpty { edges.append(.zero) }
        return try run("ground", width: width, height: height) { encoder, device in
            withUnsafeBytes(of: setup) { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
            encoder.setBuffer(device.makeBuffer(bytes: areas, length: areas.count * MemoryLayout<Area>.stride), offset: 0, index: 2)
            encoder.setBuffer(device.makeBuffer(bytes: edges, length: edges.count * MemoryLayout<SIMD4<Float>>.stride), offset: 0, index: 3)
            encoder.setBuffer(device.makeBuffer(bytes: shade.light, length: shade.light.count * 4), offset: 0, index: 4)
        }
    }

    /// Paint-map weights, aligned with `paint`.
    /// R is the fairway weight, G the first-cut weight, B marks green, sand and water,
    /// and A is how far the stripes have faded in from the fairway edge.
    static func surfaces(layout: HoleLayout, bounds: CGRect, course: CGRect) throws -> Image {
        let longest = Double(max(bounds.width, bounds.height))
        let scale = max(metersPerPixel, longest / Double(maxPixels))
        let width = Int(Double(bounds.width) / scale), height = Int(Double(bounds.height) / scale)
        guard width > 0, height > 0 else { throw Failure.tooLarge }

        let kinds: [Feature.Kind: UInt32] = [.fairway: 0, .green: 1, .tee: 2, .bunker: 3, .water: 4]
        var edges: [SIMD4<Float>] = []
        var areas: [Area] = []
        for area in layout.areas {
            guard let kind = kinds[area.kind], area.polygon.count >= 3 else { continue }
            let first = edges.count
            var previous = area.polygon[area.polygon.count - 1]
            for corner in area.polygon {
                edges.append(SIMD4(Float(previous.x), Float(previous.y), Float(corner.x), Float(corner.y)))
                previous = corner
            }
            areas.append(Area(
                bounds: SIMD4(Float(area.bounds.minX), Float(area.bounds.minY), Float(area.bounds.maxX), Float(area.bounds.maxY)),
                kind: kind, first: UInt32(first), count: UInt32(edges.count - first)
            ))
        }
        struct SurfaceSetup {
            var bounds: SIMD4<Float>
            var course: SIMD4<Float>
            var width: UInt32
            var height: UInt32
            var areaCount: UInt32
            var unused: UInt32 = 0
        }
        let setup = SurfaceSetup(
            bounds: SIMD4(Float(bounds.minX), Float(bounds.minY), Float(bounds.width), Float(bounds.height)),
            course: SIMD4(Float(course.minX), Float(course.minY), Float(course.maxX), Float(course.maxY)),
            width: UInt32(width), height: UInt32(height), areaCount: UInt32(areas.count)
        )
        if areas.isEmpty { areas.append(Area(bounds: .zero, kind: 0, first: 0, count: 0)) }
        if edges.isEmpty { edges.append(.zero) }
        return try run("surfaces", width: width, height: height) { encoder, device in
            withUnsafeBytes(of: setup) { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
            encoder.setBuffer(device.makeBuffer(bytes: areas, length: areas.count * MemoryLayout<Area>.stride), offset: 0, index: 2)
            encoder.setBuffer(device.makeBuffer(bytes: edges, length: edges.count * MemoryLayout<SIMD4<Float>>.stride), offset: 0, index: 3)
        }
    }

    /// White on the mapped green, black everywhere else. Same size as `surfaces`.
    static func greenMask(layout: HoleLayout, bounds: CGRect, width: Int, height: Int) -> Image {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let greens = layout.areas.filter { $0.kind == .green }
        for y in 0..<height {
            let z = bounds.minY + (Double(y) + 0.5) / Double(height) * bounds.height
            for x in 0..<width {
                let point = CGPoint(
                    x: bounds.minX + (Double(x) + 0.5) / Double(width) * bounds.width,
                    y: z
                )
                guard greens.contains(where: { $0.contains(point) }) else { continue }
                let index = (y * width + x) * 4
                pixels[index] = 255
                pixels[index + 1] = 255
                pixels[index + 2] = 255
                pixels[index + 3] = 255
            }
        }
        return Image(pixels: pixels, width: width, height: height)
    }

    /// Stripe direction per pixel, world x in red and world z in green, stored as 0.5 + 0.5 * direction.
    static func directions(layout: HoleLayout, bounds: CGRect, width: Int, height: Int) -> Image {
        let line = layout.mowingLine()
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for row in 0..<height {
            let z = bounds.minY + (Double(row) + 0.5) / Double(height) * bounds.height
            for column in 0..<width {
                let x = bounds.minX + (Double(column) + 0.5) / Double(width) * bounds.width
                let direction = direction(at: SIMD2(x, z), along: line, fallback: layout.pin - layout.tee)
                let i = (row * width + column) * 4
                pixels[i] = UInt8(min(max((direction.x * 0.5 + 0.5) * 255, 0), 255))
                pixels[i + 1] = UInt8(min(max((direction.y * 0.5 + 0.5) * 255, 0), 255))
                pixels[i + 2] = 0
                pixels[i + 3] = 255
            }
        }
        return Image(pixels: pixels, width: width, height: height)
    }

    private static func direction(at point: SIMD2<Double>, along line: [SIMD2<Double>], fallback: SIMD2<Double>) -> SIMD2<Double> {
        guard line.count >= 2 else {
            let length = simd_length(fallback)
            return length > 1e-6 ? fallback / length : SIMD2(0, -1)
        }
        var best = Double.infinity
        var chosen = line[1] - line[0]
        for index in 0..<(line.count - 1) {
            let a = line[index], b = line[index + 1]
            let gap = CourseGeometry.distance(
                CGPoint(x: point.x, y: point.y),
                toSegment: CGPoint(x: a.x, y: a.y),
                CGPoint(x: b.x, y: b.y)
            )
            if gap < best {
                best = gap
                chosen = b - a
            }
        }
        let length = simd_length(chosen)
        return length > 1e-6 ? chosen / length : SIMD2(0, -1)
    }

    /// Fine blades for close up, as a gray tile that repeats. Mid gray leaves the color as is.
    static func bladeTile(size: Int = 512) throws -> Image {
        try run("blades", width: size, height: size) { encoder, _ in
            var size = UInt32(size)
            encoder.setBytes(&size, length: 4, index: 1)
        }
    }

    /// Light left on the ground under the trees, one value per meter. A pine is a cone, so its
    /// shadow narrows from the crown's width at the trunk to a point.
    static func shade(trees: [HoleLayout.Tree], terrain: BunkerTerrain, bounds: CGRect) -> (light: [Float], width: Int) {
        let width = Int(bounds.width.rounded(.up)) + 2, height = Int(bounds.height.rounded(.up)) + 2
        var light = [Float](repeating: 1, count: width * height)
        for tree in trees {
            let tall = tree.heightMeters ?? TreeScatter.usualHeightMeters
            let radius = (tree.crownMeters ?? TreeScatter.crownMeters(height: tall)) / 2 * 0.85
            let base = tree.position - SIMD2(Double(bounds.minX), Double(bounds.minY))
            let line = shadowSlope * tall
            let low = simd_min(base, base + line) - radius - 1, high = simd_max(base, base + line) + radius + 1
            guard high.x > 0, high.y > 0, low.x < Double(width - 1), low.y < Double(height - 1) else { continue }
            for row in max(0, Int(low.y))...min(height - 1, Int(high.y)) {
                for column in max(0, Int(low.x))...min(width - 1, Int(high.x)) {
                    let offset = SIMD2(Double(column), Double(row)) - base
                    let along = min(max(simd_dot(offset, line) / simd_length_squared(line), 0), 1)
                    let inside = radius * (1 - along) - simd_distance(offset, line * along)
                    let cover = min(max(inside / 1.6 + 0.5, 0), 1)
                    // Crowds of trees get darker, but never black.
                    light[row * width + column] = max(light[row * width + column] * Float(1 - cover * (1 - shadeLight)), 0.35)
                }
            }
        }
        // The sun is too high to model a bunker's shape, so its faces are shaded more strongly here.
        let sunward = SIMD2<Float>(simd_normalize(shadowSlope))
        for bunker in terrain.bunkers {
            let area = bunker.bounds.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            guard area.maxX > 0, area.maxY > 0, area.minX < Double(width - 1), area.minY < Double(height - 1) else { continue }
            for row in max(0, Int(area.minY))...min(height - 1, Int(area.maxY) + 1) {
                for column in max(0, Int(area.minX))...min(width - 1, Int(area.maxX) + 1) {
                    let x = Float(bounds.minX) + Float(column), z = Float(bounds.minY) + Float(row)
                    guard terrain.height(atX: x, z: z) < 0 else { continue }
                    // Ground that climbs away from the sun faces it.
                    let climb = SIMD2(
                        terrain.height(atX: x + 0.5, z: z) - terrain.height(atX: x - 0.5, z: z),
                        terrain.height(atX: x, z: z + 0.5) - terrain.height(atX: x, z: z - 0.5)
                    )
                    light[row * width + column] *= min(max(1 + slopeShading * simd_dot(climb, sunward), 0.6), 1.25)
                }
            }
        }
        return (light, width)
    }

    // MARK: - Metal

    // Both match the structs in `source`.
    private struct Area {
        var bounds: SIMD4<Float>
        var kind: UInt32
        var first: UInt32
        var count: UInt32
        var unused: UInt32 = 0
    }

    private struct Setup {
        var bounds: SIMD4<Float>
        var width: UInt32
        var height: UInt32
        var areaCount: UInt32
        var shadeWidth: UInt32
        var colors: (
            SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
            SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>
        )
    }

    private struct Kernels: @unchecked Sendable {
        var device: any MTLDevice
        var queue: any MTLCommandQueue
        var library: any MTLLibrary
    }

    private static let kernels: Result<Kernels, any Error> = Result {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw Failure.noDevice }
        return Kernels(device: device, queue: queue, library: try device.makeLibrary(source: source, options: nil))
    }

    private static func run(
        _ name: String, width: Int, height: Int, inputs: (any MTLComputeCommandEncoder, any MTLDevice) -> Void
    ) throws -> Image {
        let kernels = try kernels.get()
        let length = width * height * 4
        guard let function = kernels.library.makeFunction(name: name),
              let output = kernels.device.makeBuffer(length: length, options: .storageModeShared),
              let commands = kernels.queue.makeCommandBuffer(),
              let encoder = commands.makeComputeCommandEncoder() else { throw Failure.failed }
        let pipeline = try kernels.device.makeComputePipelineState(function: function)
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(output, offset: 0, index: 0)
        inputs(encoder, kernels.device)
        let across = pipeline.threadExecutionWidth
        let group = MTLSize(width: across, height: pipeline.maxTotalThreadsPerThreadgroup / across, depth: 1)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: group)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { throw commands.error ?? Failure.failed }
        let pixels = [UInt8](UnsafeRawBufferPointer(start: output.contents(), count: length))
        return Image(pixels: pixels, width: width, height: height)
    }

    private static func linear(_ hex: Int) -> SIMD4<Float> {
        func channel(_ shift: Int) -> Float {
            let value = Float((hex >> shift) & 255) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return SIMD4(channel(16), channel(8), channel(0), 1)
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Area { float4 bounds; uint kind; uint first; uint count; uint unused; };
    struct Setup {
        float4 bounds; uint width; uint height; uint areaCount; uint shadeWidth;
        float4 fairwayLight; float4 fairwayDark; float4 firstCut; float4 rough; float4 dry;
        float4 sand; float4 green; float4 tee; float4 distantRough;
    };

    // The range's noise.
    static float hash21(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }
    static float vnoise(float2 p) {
        float2 i = floor(p), f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        return mix(mix(hash21(i), hash21(i + float2(1, 0)), u.x),
                   mix(hash21(i + float2(0, 1)), hash21(i + float2(1, 1)), u.x), u.y);
    }
    static float fbm3(float2 p) {
        float v = 0.0, a = 0.5;
        for (int i = 0; i < 4; i++) { v += a * vnoise(p); p *= 2.03; a *= 0.5; }
        return v;
    }
    static uchar4 encode(float3 c) {
        c = saturate(c);
        float3 s = select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
        return uchar4(uchar3(s * 255.0 + 0.5), 255);
    }

    kernel void ground(device uchar4 *out [[buffer(0)]],
                       constant Setup &s [[buffer(1)]],
                       const device Area *areas [[buffer(2)]],
                       const device float4 *edges [[buffer(3)]],
                       const device float *shade [[buffer(4)]],
                       uint2 at [[thread_position_in_grid]]) {
        const float yard = 0.9144;
        float2 inPicture = (float2(at) + 0.5) / float2(s.width, s.height) * s.bounds.zw;
        float2 meters = s.bounds.xy + inPicture;

        // Yards outside each kind of area, negative inside: fairway, green, tee, bunker.
        float away[4] = { 99, 99, 99, 99 };
        for (uint i = 0; i < s.areaCount; i++) {
            Area area = areas[i];
            // Nothing below looks further than this from an outline.
            if (any(meters < area.bounds.xy - 14.0) || any(meters > area.bounds.zw + 14.0)) continue;
            float best = INFINITY;
            bool inside = false;
            for (uint j = area.first; j < area.first + area.count; j++) {
                float2 a = edges[j].xy, b = edges[j].zw, line = b - a, to = meters - a;
                float2 off = to - line * saturate(dot(to, line) / max(dot(line, line), 1e-9));
                best = min(best, dot(off, off));
                if ((a.y > meters.y) != (b.y > meters.y)
                    && meters.x < line.x * (meters.y - a.y) / line.y + a.x) inside = !inside;
            }
            float signedYards = sqrt(best) / yard * (inside ? -1.0 : 1.0);
            away[area.kind] = min(away[area.kind], signedYards);
        }
        float fairway = away[0], green = away[1], tee = away[2], bunker = away[3];

        float2 p = meters / yard;
        float wave = abs(fract(-p.y / 20.0) - 0.5) * 2.0;
        float3 color = mix(s.fairwayDark.rgb, s.fairwayLight.rgb, smoothstep(0.42, 0.58, wave));

        // Fairway, then first cut, then rough. The range's fairway is 110 yards wide with
        // edges that wander by yards; mapped ones are narrow, so they wander less.
        float edge = (fbm3(p * 0.12) - 0.5) * 6.0;
        color = mix(color, s.firstCut.rgb, smoothstep(-0.4, 0.8, fairway + edge * 0.15));
        color = mix(color, s.rough.rgb * (0.8 + 0.4 * fbm3(p * 0.2)), smoothstep(2.5, 6.5, fairway + edge * 0.5));
        color = mix(color, s.tee.rgb, 1.0 - smoothstep(-0.3, 0.3, tee));

        float patches = 0.9 + 0.2 * fbm3(p * 0.06);
        color *= patches;
        // Dry spots show fully on the fairway, as on the range, and faintly in the rough.
        float dryness = smoothstep(0.55, 0.8, fbm3(p * 0.015 + 7.0)) * 0.3;
        color = mix(color, s.dry.rgb, dryness * (1.0 - 0.6 * smoothstep(0.0, 6.0, fairway)));

        // Greens are watered and cut every day: a fringe, then even grass.
        color = mix(color, s.firstCut.rgb, 1.0 - smoothstep(0.8, 1.6, green));
        color = mix(color, s.green.rgb * (0.94 + 0.06 * patches), 1.0 - smoothstep(-0.2, 0.3, green));

        // A shaded lip around the sand, as on the range.
        color = mix(color, color * 0.6, (1.0 - smoothstep(0.15, 0.8, bunker)) * 0.6);
        // Slightly darker than the range's sand, so sunlit slopes keep their shape.
        float3 sand = s.sand.rgb * (0.78 + 0.14 * vnoise(p * 3.0));
        color = mix(color, sand, 1.0 - smoothstep(-0.15, 0.15, bunker));

        // Tree shadows, stored once per meter.
        uint2 cell = uint2(inPicture);
        float2 part = fract(inPicture);
        const device float *light = shade + cell.y * s.shadeWidth + cell.x;
        color *= mix(mix(light[0], light[1], part.x), mix(light[s.shadeWidth], light[s.shadeWidth + 1], part.x), part.y);

        // Meet the plain ground around the picture.
        float2 inset = min(inPicture, s.bounds.zw - inPicture);
        color = mix(s.distantRough.rgb, color, smoothstep(2.0, 30.0, min(inset.x, inset.y)));
        out[at.y * s.width + at.x] = encode(color);
    }

    struct SurfaceSetup {
        float4 bounds; float4 course; uint width; uint height; uint areaCount; uint unused;
    };

    static float2 areaDistance(float2 meters, Area area, const device float4 *edges, thread bool &inside) {
        float best = INFINITY;
        inside = false;
        for (uint j = area.first; j < area.first + area.count; j++) {
            float2 a = edges[j].xy, b = edges[j].zw, line = b - a, to = meters - a;
            float2 off = to - line * saturate(dot(to, line) / max(dot(line, line), 1e-9));
            best = min(best, dot(off, off));
            if ((a.y > meters.y) != (b.y > meters.y)
                && meters.x < line.x * (meters.y - a.y) / line.y + a.x) inside = !inside;
        }
        return float2(sqrt(best), inside ? 1.0 : 0.0);
    }

    kernel void surfaces(device uchar4 *out [[buffer(0)]],
                         constant SurfaceSetup &s [[buffer(1)]],
                         const device Area *areas [[buffer(2)]],
                         const device float4 *edges [[buffer(3)]],
                         uint2 at [[thread_position_in_grid]]) {
        float2 inPicture = (float2(at) + 0.5) / float2(s.width, s.height) * s.bounds.zw;
        float2 meters = s.bounds.xy + inPicture;
        float away[5] = { 99, 99, 99, 99, 99 };
        bool hit[5] = { false, false, false, false, false };
        for (uint i = 0; i < s.areaCount; i++) {
            Area area = areas[i];
            if (any(meters < area.bounds.xy - 2.0) || any(meters > area.bounds.zw + 2.0)) continue;
            bool inside = false;
            float gap = areaDistance(meters, area, edges, inside).x;
            away[area.kind] = min(away[area.kind], gap);
            if (inside) hit[area.kind] = true;
        }
        bool fairway = hit[0], green = hit[1], tee = hit[2], bunker = hit[3], water = hit[4];
        float fairwayWeight = (fairway || tee) ? 1.0 : saturate(1.0 - away[0] / 1.5);
        float collar = min(away[0], away[1]);
        float firstCut = (!fairway && !tee && !green && !bunker && !water && collar < 1.5) ? 1.0 : 0.0;
        float painted = (green || bunker || water) ? 1.0 : 0.0;
        float stripe = fairway ? saturate(away[0] / 1.5) : 0.0;
        out[at.y * s.width + at.x] = uchar4(
            uchar(fairwayWeight * 255.0 + 0.5),
            uchar(firstCut * 255.0 + 0.5),
            uchar(painted * 255.0 + 0.5),
            uchar(stripe * 255.0 + 0.5)
        );
    }

    // Value noise that repeats after `cells`.
    static float tiled(float2 at, uint cells) {
        float2 p = at * float(cells), i = floor(p), f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f), j = fmod(i + 1.0, float(cells));
        return mix(mix(hash21(i + 0.5), hash21(float2(j.x, i.y) + 0.5), u.x),
                   mix(hash21(float2(i.x, j.y) + 0.5), hash21(j + 0.5), u.x), u.y);
    }

    // The range's close-up grain, over three meters: 1/5 yard and 1/19 yard, then blades.
    kernel void blades(device uchar4 *out [[buffer(0)]],
                       constant uint &size [[buffer(1)]],
                       uint2 at [[thread_position_in_grid]]) {
        float2 p = (float2(at) + 0.5) / float(size);
        float grain = (tiled(p, 16) - 0.5) * 0.22 + (tiled(p, 62) - 0.5) * 0.24 + (tiled(p, 170) - 0.5) * 0.22;
        out[at.y * size + at.x] = uchar4(uchar3(uchar(saturate(0.5 * (1.0 + grain)) * 255.0)), 255);
    }
    """
}
