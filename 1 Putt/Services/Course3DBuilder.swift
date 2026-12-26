import CoreGraphics
import Foundation
import RealityKit
import UIKit
import simd

/// One hole, ready to draw.
final class Course3D {
    let root = Entity()
    let forest: PineForest
    let tufts: RoughTufts
    var ground: ModelEntity?
    var groundMaterial: ShaderGraphMaterial?
    var greenSurface: GreenSurface?

    init(forest: PineForest, tufts: RoughTufts) {
        self.forest = forest
        self.tufts = tufts
        root.addChild(forest.root)
        root.addChild(tufts.root)
    }

    func setPaintMapDebug(_ on: Bool) {
        guard var material = groundMaterial, let ground else { return }
        try? material.setParameter(name: "debugPaint", value: .float(on ? 1 : 0))
        groundMaterial = material
        ground.model?.materials = [material]
    }
}

/// Turns a processed hole into RealityKit entities. The ground is painted and shaped off the
/// main thread, resources are created on the main actor, and the holes in play are cached.
final class Course3DBuilder {
    nonisolated static let groundPadding = 70.0
    /// Plain ground past the padding, so high shots see grass all the way to the horizon.
    private nonisolated static let horizonMeters = 1500.0
    private nonisolated static let ringHeight: Float = 0.03
    private nonisolated static let waterHeight: Float = 0.03
    /// Triangle size inside bunkers, and on ground with nothing to shape.
    private nonisolated static let fineCell = 0.5
    private nonisolated static let coarseCell = 16.0

    /// Written once by the background build, then only read on the main actor.
    private nonisolated struct Parts: @unchecked Sendable {
        var bounds = CGRect.zero
        var ground: MeshDescriptor?
        var surround: MeshDescriptor?
        var water: MeshDescriptor?
        var innerRing: MeshDescriptor?
        var outerRing: MeshDescriptor?
        var picture: CGImage?
        var paint: GroundPainter.Image?
        var direction: GroundPainter.Image?
        var greenMask: GroundPainter.Image?
        var trees: [HoleLayout.Tree] = []
    }

    private let courseID: String
    private let latitude: Double?
    private let longitude: Double?
    private var cache: [Int: Course3D] = [:]
    private var building: [Int: Task<Course3D, Error>] = [:]

    init(courseID: String, latitude: Double? = nil, longitude: Double? = nil) {
        self.courseID = courseID
        self.latitude = latitude
        self.longitude = longitude
    }

    func course(for hole: Hole) async throws -> Course3D {
        if let cached = cache[hole.number] { return cached }
        if let running = building[hole.number] { return try await running.value }
        let task = Task { try await build(hole) }
        building[hole.number] = task
        defer { building[hole.number] = nil }
        let course = try await task.value
        cache[hole.number] = course
        return course
    }

    /// Each hole holds a large picture, so finished ones are let go.
    func keepOnly(_ numbers: Set<Int>) {
        cache = cache.filter { numbers.contains($0.key) }
    }

    private func build(_ hole: Hole) async throws -> Course3D {
        let seed = "\(courseID)#\(hole.number)"
        let layout = HoleLayout(hole: hole)
        let terrain = BunkerTerrain(layout: layout)
        let latitude = latitude, longitude = longitude
        let parts = try await Task.detached(priority: .userInitiated) {
            try Self.parts(layout: layout, seed: seed, terrain: terrain, latitude: latitude, longitude: longitude)
        }.value

        let course = Course3D(
            forest: try await PineForest(
                trees: parts.trees, seed: seed, terrain: terrain, latitude: latitude, longitude: longitude
            ),
            tufts: RoughTufts(paint: parts.paint ?? GroundPainter.Image(pixels: [], width: 0, height: 0), bounds: parts.bounds, terrain: terrain)
        )
        let root = course.root
        let paintImage = parts.paint.flatMap { CGImage.rgbaKeepingAlpha($0.pixels, width: $0.width, height: $0.height) }
        let directionImage = parts.direction.flatMap { CGImage.rgba($0.pixels, width: $0.width, height: $0.height) }
        let greenMask = parts.greenMask.flatMap { CGImage.rgbaKeepingAlpha($0.pixels, width: $0.width, height: $0.height) }
        if let ground = parts.ground, let picture = parts.picture, let paintImage, let directionImage {
            let material = try await GroundMaterial.make(
                picture: picture, paint: paintImage, direction: directionImage, bounds: parts.bounds, greenMask: greenMask
            )
            let entity = try await model(ground, material)
            course.ground = entity
            course.groundMaterial = material as? ShaderGraphMaterial
            root.addChild(entity)
        }
        if let surround = parts.surround {
            let hex = GroundPainter.distantRough
            let rough = UIColor(
                red: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1
            )
            root.addChild(try await model(surround, matte(rough)))
        }
        if let water = parts.water { root.addChild(try await model(water, waterMaterial())) }
        if let picture = parts.picture, let paintImage, let directionImage {
            for bunker in try await BunkerModel.entities(
                for: terrain, picture: picture, paint: paintImage, direction: directionImage, bounds: parts.bounds
            ) { root.addChild(bunker) }
        } else {
            for bunker in try await BunkerModel.entities(for: terrain) { root.addChild(bunker) }
        }
        if let green = try await GreenModel.entity(for: layout, terrain: terrain) {
            course.greenSurface = green.1
            root.addChild(green.0)
        }
        let rings = [
            (Self.ring(PuttingRules.innerRadiusMeters, layout: layout, terrain: terrain, green: course.greenSurface), UIColor.white),
            (Self.ring(PuttingRules.outerRadiusMeters, layout: layout, terrain: terrain, green: course.greenSurface), UIColor.systemYellow)
        ]
        for (ring, color) in rings {
            if let ring { root.addChild(try await model(ring, UnlitMaterial(color: color))) }
        }
        root.addChild(flagstick(at: layout.pin, terrain: terrain, green: course.greenSurface))
        for tee in try await TeeBoxModel.entities(for: layout, terrain: terrain) { root.addChild(tee) }
        for marker in teeMarkers(layout, terrain: terrain) { root.addChild(marker) }
        return course
    }

    private func model(_ descriptor: MeshDescriptor, _ material: any Material) async throws -> ModelEntity {
        let entity = ModelEntity(mesh: try await MeshResource(from: [descriptor]), materials: [material])
        // Ground this wide would shade itself.
        entity.components.set(DynamicLightShadowComponent(castsShadow: false))
        return entity
    }

    private func waterMaterial() -> any Material {
        var water = PhysicallyBasedMaterial()
        water.baseColor = .init(tint: UIColor(red: 0.08, green: 0.27, blue: 0.45, alpha: 1))
        water.roughness = 0.08
        water.specular = 1.0
        water.metallic = 0.0
        return water
    }

    private func matte(_ color: UIColor) -> any Material {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: color)
        material.roughness = 0.9
        material.metallic = 0.0
        material.specular = 0.2
        return material
    }

    // MARK: - Props

    private func flagstick(at pin: HoleLayout.Point, terrain: TerrainProvider, green: GreenSurface?) -> Entity {
        let root = Entity()
        let height: Float = 2.1
        let ground = green?.height(atX: Float(pin.x), z: Float(pin.y))
            ?? terrain.height(atX: Float(pin.x), z: Float(pin.y))
        root.position = SIMD3(Float(pin.x), ground, Float(pin.y))

        let pole = ModelEntity(mesh: .generateCylinder(height: height, radius: 0.015), materials: [matte(.white)])
        pole.position.y = height / 2
        let flag = ModelEntity(
            mesh: .generateBox(width: 0.5, height: 0.35, depth: 0.01),
            // Unlit, so the flag stays red when the sun is behind it.
            materials: [UnlitMaterial(color: UIColor(red: 0.85, green: 0.10, blue: 0.16, alpha: 1))]
        )
        flag.position = SIMD3(0.25, height - 0.18, 0)
        let cup = ModelEntity(mesh: .generateCylinder(height: 0.002, radius: 0.054), materials: [UnlitMaterial(color: .black)])
        cup.position.y = 0.005
        root.addChild(pole)
        root.addChild(flag)
        root.addChild(cup)
        return root
    }

    private func teeMarkers(_ layout: HoleLayout, terrain: TerrainProvider) -> [Entity] {
        [-2.5, 2.5].map { offset in
            let marker = ModelEntity(
                mesh: .generateSphere(radius: 0.08),
                materials: [matte(UIColor(red: 0.12, green: 0.30, blue: 0.75, alpha: 1))]
            )
            let x = Float(layout.tee.x + offset), z = Float(layout.tee.y)
            let pad = TeeBoxShape.standingOffset(at: HoleLayout.Point(Double(x), Double(z)), boxes: TeeBoxShape.boxes(for: layout))
            marker.position = SIMD3(x, terrain.height(atX: x, z: z) + pad + 0.08, z)
            return marker
        }
    }

    // MARK: - Vertex data

    private nonisolated static func parts(
        layout: HoleLayout, seed: String, terrain: BunkerTerrain, latitude: Double?, longitude: Double?
    ) throws -> Parts {
        // Whole ground cells, so the picture covers the mesh exactly.
        let padded = layout.holeBounds.insetBy(dx: -groundPadding, dy: -groundPadding)
        let bounds = CGRect(
            x: padded.minX, y: padded.minY,
            width: (padded.width / coarseCell).rounded(.up) * coarseCell,
            height: (padded.height / coarseCell).rounded(.up) * coarseCell
        )
        var result = Parts()
        result.bounds = bounds
        result.ground = groundMesh(bounds, terrain: terrain).descriptor(named: "ground")
        result.surround = surroundMesh(bounds).descriptor(named: "surround")

        var water = MeshData()
        for area in layout.areas where area.kind == .water {
            water.addPolygon(area.polygon, height: waterHeight, terrain: FlatTerrain())
        }
        result.water = water.descriptor(named: "water")
        result.trees = TreeScatter.trees(layout: layout, bounds: bounds, seed: seed).enumerated().map { index, tree in
            let height = tree.heightMeters ?? TreeScatter.usualHeightMeters
            let kind = CourseTrees.kind(index: index, seed: seed, latitude: latitude, longitude: longitude)
            return HoleLayout.Tree(
                position: tree.position, heightMeters: height,
                crownMeters: CourseTrees.crownMeters(kind: kind, height: height)
            )
        }

        let image = try GroundPainter.paint(layout: layout, trees: result.trees, terrain: terrain, bounds: bounds)
        result.picture = CGImage.rgba(image.pixels, width: image.width, height: image.height)
        result.paint = try GroundPainter.surfaces(layout: layout, bounds: bounds, course: layout.holeBounds)
        if let paint = result.paint {
            result.direction = GroundPainter.directions(layout: layout, bounds: bounds, width: paint.width, height: paint.height)
            result.greenMask = GroundPainter.greenMask(layout: layout, bounds: bounds, width: paint.width, height: paint.height)
        }
        return result
    }

    /// One surface for the whole hole: wide squares on level ground, half-meter ones where a
    /// bunker is dug out.
    nonisolated static func groundMesh(_ bounds: CGRect, terrain: BunkerTerrain) -> MeshData {
        var mesh = MeshData()
        var corners: [SIMD2<Int32>: UInt32] = [:]

        /// Corners are counted in fine cells from the top left, so neighbors share them.
        func vertex(_ column: Int, _ row: Int) -> UInt32 {
            let key = SIMD2(Int32(column), Int32(row))
            if let known = corners[key] { return known }
            let x = Float(bounds.minX + Double(column) * fineCell), z = Float(bounds.minY + Double(row) * fineCell)
            let reach: Float = 0.2
            let normal = simd_normalize(SIMD3(
                terrain.height(atX: x - reach, z: z) - terrain.height(atX: x + reach, z: z),
                2 * reach,
                terrain.height(atX: x, z: z - reach) - terrain.height(atX: x, z: z + reach)
            ))
            let index = UInt32(mesh.positions.count)
            mesh.addVertex(
                SIMD3(x, terrain.height(atX: x, z: z), z), normal: normal,
                uv: SIMD2((x - Float(bounds.minX)) / Float(bounds.width), (z - Float(bounds.minY)) / Float(bounds.height))
            )
            corners[key] = index
            return index
        }

        func add(_ column: Int, _ row: Int, _ span: Int) {
            let size = Double(span) * fineCell
            let center = CGPoint(
                x: bounds.minX + (Double(column) + Double(span) / 2) * fineCell,
                y: bounds.minY + (Double(row) + Double(span) / 2) * fineCell
            )
            if span > 1, terrain.isShaped(center: center, size: size) {
                let half = span / 2
                for (right, down) in [(0, 0), (half, 0), (0, half), (half, half)] { add(column + right, row + down, half) }
                return
            }
            let a = vertex(column, row), b = vertex(column + span, row)
            let c = vertex(column, row + span), d = vertex(column + span, row + span)
            mesh.indices += [a, c, b, b, c, d]
        }

        let span = Int(coarseCell / fineCell)
        for row in stride(from: 0, to: Int((bounds.height / fineCell).rounded()), by: span) {
            for column in stride(from: 0, to: Int((bounds.width / fineCell).rounded()), by: span) { add(column, row, span) }
        }
        return mesh
    }

    /// Plain rough from the edge of the picture to the horizon, and a floor under the hole that
    /// shows grass through any hairline gap between ground squares of different sizes.
    private nonisolated static func surroundMesh(_ bounds: CGRect) -> MeshData {
        var mesh = MeshData()
        func quad(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double, _ y: Float) {
            let first = UInt32(mesh.positions.count)
            for (x, z) in [(left, top), (right, top), (left, bottom), (right, bottom)] {
                mesh.addVertex(SIMD3(Float(x), y, Float(z)), normal: SIMD3(0, 1, 0), uv: .zero)
            }
            mesh.indices += [first, first + 2, first + 1, first + 1, first + 2, first + 3]
        }
        let far = horizonMeters
        let left = bounds.minX, right = bounds.maxX, top = bounds.minY, bottom = bounds.maxY
        quad(left - far, top - far, right + far, top, 0)
        quad(left - far, bottom, right + far, bottom + far, 0)
        quad(left - far, top, left, bottom, 0)
        quad(right, top, right + far, bottom, 0)
        quad(left, top, right, bottom, -3.5)
        return mesh
    }

    /// A flat ring around the pin, drawn only where it lies on the green.
    private nonisolated static func ring(
        _ radius: Double, layout: HoleLayout, terrain: TerrainProvider, green: GreenSurface?
    ) -> MeshDescriptor? {
        var mesh = MeshData()
        let segments = 96
        let halfWidth = 0.05
        for segment in 0..<segments {
            let start = Double(segment) / Double(segments) * 2 * .pi
            let end = Double(segment + 1) / Double(segments) * 2 * .pi
            let middle = layout.pin + SIMD2(cos((start + end) / 2), sin((start + end) / 2)) * radius
            guard layout.lie(at: middle) == .green else { continue }
            let first = UInt32(mesh.positions.count)
            for (angle, distance) in [(start, radius - halfWidth), (start, radius + halfWidth), (end, radius - halfWidth), (end, radius + halfWidth)] {
                let point = layout.pin + SIMD2(cos(angle), sin(angle)) * distance
                let x = Float(point.x), z = Float(point.y)
                let surface = green?.height(atX: x, z: z) ?? terrain.height(atX: x, z: z)
                mesh.addVertex(SIMD3(x, surface + ringHeight, z), normal: SIMD3(0, 1, 0))
            }
            mesh.indices += [first + 1, first, first + 3, first, first + 2, first + 3]
        }
        return mesh.descriptor(named: "ring")
    }
}

/// Growing vertex buffers for one merged mesh.
nonisolated struct MeshData {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var uvs: [SIMD2<Float>] = []
    var indices: [UInt32] = []

    mutating func addVertex(_ position: SIMD3<Float>, normal: SIMD3<Float>, uv: SIMD2<Float> = .zero) {
        positions.append(position)
        normals.append(normal)
        uvs.append(uv)
    }

    /// `polygon` holds world x and z. It is triangulated in x and -z so the faces point up.
    mutating func addPolygon(_ polygon: [CGPoint], height: Float, terrain: TerrainProvider) {
        let result = PolygonTriangulator.triangulate(polygon.map { CGPoint(x: $0.x, y: -$0.y) })
        let first = UInt32(positions.count)
        for point in result.points {
            let x = Float(point.x), z = Float(-point.y)
            addVertex(SIMD3(x, terrain.height(atX: x, z: z) + height, z), normal: SIMD3(0, 1, 0))
        }
        indices.append(contentsOf: result.indices.map { first + UInt32($0) })
    }

    func descriptor(named name: String) -> MeshDescriptor? {
        guard !indices.isEmpty else { return nil }
        var descriptor = MeshDescriptor(name: name)
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.textureCoordinates = MeshBuffer(uvs)
        descriptor.primitives = .triangles(indices)
        return descriptor
    }
}

nonisolated extension CGImage {
    static func rgba(_ pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    /// Same pixels, with the fourth byte kept so the paint map's stripe fade survives.
    static func rgbaKeepingAlpha(_ pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}
