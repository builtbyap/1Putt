import CoreGraphics
import Foundation
import ImageIO
import Metal
import RealityKit
import UIKit
import simd

/// Trees drawn many times. Each course uses the species of its area. Trees are grouped in
/// squares of ground, and each square switches between three levels of detail as the camera moves.
final class PineForest {
    private static let cellMeters = 48.0
    private static let nearMeters: Float = 35
    private static let middleMeters: Float = 130

    private struct DrawnPart {
        var near: MeshResource
        var middle: MeshResource
        var material: any Material
    }

    private struct Parts {
        var pieces: [DrawnPart]
        var card: MeshResource
        var cardMaterial: any Material
        var top: MeshResource
        var topMaterial: any Material
        var height: Float
        var radius: Float
        var base: Float
    }

    private struct Tree {
        var position: SIMD2<Float>
        var crownRadius: Float
        var transform: simd_float4x4
    }

    private struct Cell {
        var center: SIMD3<Float>
        var radius: Float
        var levels: [Entity]
        var data: LowLevelInstanceData
        var trees: [Tree]
        var hidden: Set<Int> = []
        var shownLevel = -1
    }

    let root = Entity()
    private var cells: [Cell] = []
    private static var loaded: [String: Parts] = [:]

    init(
        trees: [HoleLayout.Tree], seed: String, terrain: TerrainProvider,
        latitude: Double?, longitude: Double?
    ) async throws {
        guard !trees.isEmpty else { return }
        let moss = CourseTrees.showsSpanishMoss(latitude: latitude, longitude: longitude)
        var random = SeededRandom(text: seed + "-size")
        var groups: [Group: [Tree]] = [:]
        for (index, tree) in trees.enumerated() {
            let kind = CourseTrees.kind(index: index, seed: seed, latitude: latitude, longitude: longitude)
            let parts = try await Self.parts(for: kind, moss: moss)
            let height = tree.heightMeters ?? TreeScatter.usualHeightMeters
            let scale = Float(height) / max(parts.height, 0.1)
            let turn = simd_quatf(angle: Float.random(in: 0..<(2 * .pi), using: &random), axis: SIMD3(0, 1, 0))
            let x = Float(tree.position.x), z = Float(tree.position.y)
            let ground = terrain.height(atX: x, z: z) - parts.base * scale
            let transform = Transform(
                scale: SIMD3(repeating: scale), rotation: turn, translation: SIMD3(x, ground, z)
            )
            let key = Group(
                column: Int((tree.position.x / Self.cellMeters).rounded(.down)),
                row: Int((tree.position.y / Self.cellMeters).rounded(.down)),
                kind: kind
            )
            groups[key, default: []].append(
                Tree(position: SIMD2(x, z), crownRadius: parts.radius * scale, transform: transform.matrix)
            )
        }
        for (group, batch) in groups {
            let parts = try await Self.parts(for: group.kind, moss: moss)
            cells.append(try Self.cell(batch, parts: parts))
        }
        for cell in cells { for level in cell.levels { root.addChild(level) } }
    }

    private struct Group: Hashable {
        var column: Int
        var row: Int
        var kind: TreeKind
    }

    private static func cell(_ trees: [Tree], parts: Parts) throws -> Cell {
        let data = try LowLevelInstanceData(instanceCount: trees.count)
        data.withMutableTransforms { transforms in
            for index in trees.indices { transforms[index] = trees[index].transform }
        }
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for tree in trees {
            let top = tree.transform.columns.1.y * parts.height
            low = simd_min(low, SIMD3(tree.position.x - tree.crownRadius, -2, tree.position.y - tree.crownRadius))
            high = simd_max(high, SIMD3(tree.position.x + tree.crownRadius, top, tree.position.y + tree.crownRadius))
        }
        let bounds = BoundingBox(min: low, max: high)
        func drawn(_ mesh: MeshResource, _ material: any Material) throws -> Entity {
            let entity = Entity()
            entity.components.set(ModelComponent(mesh: mesh, materials: [material]))
            // RealityKit's shadows of instanced meshes come out far too large, so tree shadows
            // are part of the painted ground.
            entity.components.set(DynamicLightShadowComponent(castsShadow: false))
            entity.components.set(try MeshInstancesComponent(mesh: mesh, instances: data, bounds: bounds))
            return entity
        }
        let near = Entity(), middle = Entity()
        for piece in parts.pieces {
            near.addChild(try drawn(piece.near, piece.material))
            middle.addChild(try drawn(piece.middle, piece.material))
        }
        let levels = [near, middle, try drawn(parts.card, parts.cardMaterial), try drawn(parts.top, parts.topMaterial)]
        for level in levels { level.isEnabled = false }
        let size = high - low
        return Cell(
            center: SIMD3((low.x + high.x) / 2, 0, (low.z + high.z) / 2),
            radius: simd_length(SIMD2(size.x, size.z)) / 2, levels: levels, data: data, trees: trees
        )
    }

    /// Picks each square's detail, and hides trees that stand between the camera and `subject`.
    func update(eye: SIMD3<Float>, subject: SIMD3<Float>, overhead: Bool) {
        let from = SIMD2(eye.x, eye.z), to = SIMD2(subject.x, subject.z)
        for index in cells.indices {
            let distance = simd_distance(eye, cells[index].center) - cells[index].radius
            // Leaf cards stand on edge from straight above, so the hole view uses a crown drawn from overhead.
            let level = overhead ? 3 : distance < Self.nearMeters ? 0 : distance < Self.middleMeters ? 1 : 2
            if level != cells[index].shownLevel {
                cells[index].shownLevel = level
                for (number, entity) in cells[index].levels.enumerated() { entity.isEnabled = number == level }
            }
            var hidden: Set<Int> = []
            if !overhead, distance < Self.nearMeters {
                for (number, tree) in cells[index].trees.enumerated()
                where Self.distance(tree.position, from, to) < tree.crownRadius + 0.5 { hidden.insert(number) }
            }
            guard hidden != cells[index].hidden else { continue }
            cells[index].hidden = hidden
            let trees = cells[index].trees
            cells[index].data.withMutableTransforms { transforms in
                for number in trees.indices {
                    transforms[number] = hidden.contains(number)
                        ? Transform(scale: .zero, translation: SIMD3(trees[number].position.x, -5, trees[number].position.y)).matrix
                        : trees[number].transform
                }
            }
        }
    }

    private static func distance(_ point: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        let line = b - a, length = simd_length_squared(line)
        let along = length > 0 ? min(max(simd_dot(point - a, line) / length, 0), 1) : 0
        return simd_distance(point, a + line * along)
    }

    // MARK: - Model

    private static func parts(for kind: TreeKind, moss: Bool) async throws -> Parts {
        let cacheKey = kind.rawValue + (moss ? "-moss" : "")
        if let parts = loaded[cacheKey] { return parts }
        let source = try GLBAsset.loadParts(kind.resourceName).filter { moss || $0.name != "Moss" }
        var pieces: [DrawnPart] = []
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for part in source {
            for point in part.positions {
                low = simd_min(low, point)
                high = simd_max(high, point)
            }
            let texture = try await TextureResource(
                image: part.image,
                options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)
            )
            let material: any Material
            if part.cutout {
                material = cutout(texture, mask: try await maskTexture(part.image))
            } else {
                material = surface(texture)
            }
            let cards = part.cutout && isCardMesh(part.indices)
            pieces.append(DrawnPart(
                near: try await mesh(part, named: part.name, keepEvery: 1),
                middle: try await mesh(part, named: part.name + "-middle", keepEvery: cards ? 3 : 1),
                material: material
            ))
        }
        guard !pieces.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let picture = try impostor(source, low: low, high: high, fromAbove: false)
        let crown = try impostor(source, low: low, high: high, fromAbove: true)
        let cardTexture = try await TextureResource(
            image: picture.color, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)
        )
        let topTexture = try await TextureResource(
            image: crown.color, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)
        )
        let height = max(high.y - min(low.y, 0), 0.1)
        let radius = max(high.x - low.x, high.z - low.z) / 2
        let parts = Parts(
            pieces: pieces,
            card: try await MeshResource(from: [card(width: radius * 2, height: height, base: min(low.y, 0))]),
            cardMaterial: cutout(cardTexture, mask: try await maskTexture(picture.mask)),
            top: try await MeshResource(from: [topCard(radius: radius, y: min(low.y, 0) + height * 0.72)]),
            topMaterial: cutout(topTexture, mask: try await maskTexture(crown.mask)),
            height: height,
            radius: radius,
            base: min(low.y, 0)
        )
        loaded[cacheKey] = parts
        return parts
    }

    private static func mesh(_ part: GLBAsset.Part, named name: String, keepEvery: Int) async throws -> MeshResource {
        var descriptor = MeshDescriptor(name: name)
        descriptor.positions = MeshBuffer(part.positions)
        descriptor.normals = MeshBuffer(part.normals)
        descriptor.textureCoordinates = MeshBuffer(part.uvs)
        descriptor.primitives = .triangles(thinned(part.indices, keepEvery: keepEvery))
        return try await MeshResource(from: [descriptor])
    }

    /// Leaf cards are four separate corners. Fronds and bark share corners, so they stay whole.
    static func isCardMesh(_ indices: [UInt32]) -> Bool {
        guard indices.count >= 12, indices.count.isMultiple(of: 6) else { return false }
        var seen = Set<UInt32>()
        var cursor = 0
        while cursor + 6 <= indices.count {
            let card = Set(indices[cursor..<(cursor + 6)])
            guard card.count == 4, seen.isDisjoint(with: card) else { return false }
            seen.formUnion(card)
            cursor += 6
        }
        return true
    }

    /// Drops whole leaf cards so a distant crown stays light enough to draw.
    static func thinned(_ indices: [UInt32], keepEvery: Int) -> [UInt32] {
        guard keepEvery > 1, isCardMesh(indices) else { return indices }
        var kept: [UInt32] = []
        var card = 0
        var cursor = 0
        while cursor + 6 <= indices.count {
            if card.isMultiple(of: keepEvery) { kept.append(contentsOf: indices[cursor..<(cursor + 6)]) }
            card += 1
            cursor += 6
        }
        return kept.isEmpty ? indices : kept
    }

    private static func surface(_ texture: TextureResource) -> PhysicallyBasedMaterial {
        let sampler = MTLSamplerDescriptor()
        sampler.sAddressMode = .repeat
        sampler.tAddressMode = .repeat
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        sampler.mipFilter = .linear
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: .white, texture: .init(texture, sampler: .init(sampler)))
        material.roughness = 0.95
        material.metallic = 0.0
        material.specular = 0.1
        return material
    }

    private static func cutout(_ texture: TextureResource, mask: TextureResource) -> PhysicallyBasedMaterial {
        var material = surface(texture)
        material.blending = .transparent(opacity: .init(scale: 1, texture: .init(mask)))
        material.opacityThreshold = 0.4
        material.faceCulling = .none
        return material
    }

    /// White on the leaf, black in the holes. The pine cards used this same kind of mask picture.
    static func leafMask(from image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var gray = [UInt8](repeating: 0, count: width * height)
        for index in 0..<(width * height) {
            gray[index] = pixels[index * 4 + 3]
        }
        return gray.withUnsafeMutableBytes { raw -> CGImage? in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return nil }
            return context.makeImage()
        }
    }

    /// RealityKit's cutout reads a mask picture. A gray PNG with no alpha channel is the form that clips.
    private static func maskTexture(_ image: CGImage) async throws -> TextureResource {
        guard let mask = image.bitsPerPixel == 8 ? image : leafMask(from: image) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tree-mask-\(UUID().uuidString).png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, mask, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? FileManager.default.removeItem(at: url) }
        return try await TextureResource(contentsOf: url, options: .init(semantic: .raw))
    }

    private struct Picture {
        var color: CGImage
        var mask: CGImage
    }

    /// A front picture of the whole tree, so a far card keeps the crown instead of a leaf swatch.
    private static func impostor(
        _ parts: [GLBAsset.Part], low: SIMD3<Float>, high: SIMD3<Float>, fromAbove: Bool
    ) throws -> Picture {
        let spanX = max(high.x - low.x, 0.2)
        let spanAcross = fromAbove ? max(high.z - low.z, 0.2) : max(high.y - min(low.y, 0), 0.2)
        let width = 160
        let height = max(48, min(320, Int((Float(width) * spanAcross / spanX).rounded())))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var depth = [Float](repeating: -.greatestFiniteMagnitude, count: width * height)
        for part in parts {
            let picture = rgba(part.image)
            var cursor = 0
            while cursor + 2 < part.indices.count {
                let corners = [part.indices[cursor], part.indices[cursor + 1], part.indices[cursor + 2]].map { index -> (SIMD2<Float>, Float, SIMD2<Float>) in
                    let point = part.positions[Int(index)]
                    let x = (point.x - low.x) / spanX * Float(width - 1)
                    let y = fromAbove
                        ? (point.z - low.z) / spanAcross * Float(height - 1)
                        : (high.y - point.y) / spanAcross * Float(height - 1)
                    let depth = fromAbove ? point.y : point.z
                    return (SIMD2(x, y), depth, part.uvs[Int(index)])
                }
                raster(corners, cutout: part.cutout, picture: picture, width: width, height: height, pixels: &pixels, depth: &depth)
                cursor += 3
            }
        }
        guard let color = image(pixels, width: width, height: height),
              let mask = leafMask(from: color) else { throw CocoaError(.fileReadCorruptFile) }
        return Picture(color: color, mask: mask)
    }

    private static func raster(
        _ corners: [(SIMD2<Float>, Float, SIMD2<Float>)], cutout: Bool, picture: (width: Int, height: Int, pixels: [UInt8]),
        width: Int, height: Int, pixels: inout [UInt8], depth: inout [Float]
    ) {
        let (a, b, c) = (corners[0], corners[1], corners[2])
        let area = edge(a.0, b.0, c.0)
        guard abs(area) > 0.0001 else { return }
        let minX = max(Int(min(a.0.x, b.0.x, c.0.x).rounded(.down)), 0)
        let maxX = min(Int(max(a.0.x, b.0.x, c.0.x).rounded(.up)), width - 1)
        let minY = max(Int(min(a.0.y, b.0.y, c.0.y).rounded(.down)), 0)
        let maxY = min(Int(max(a.0.y, b.0.y, c.0.y).rounded(.up)), height - 1)
        guard minX <= maxX, minY <= maxY else { return }
        for y in minY...maxY {
            for x in minX...maxX {
                let point = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                let w0 = edge(b.0, c.0, point) / area
                let w1 = edge(c.0, a.0, point) / area
                let w2 = edge(a.0, b.0, point) / area
                guard w0 >= -0.001, w1 >= -0.001, w2 >= -0.001 else { continue }
                let z = a.1 * w0 + b.1 * w1 + c.1 * w2
                let slot = y * width + x
                guard z >= depth[slot] else { continue }
                let uv = a.2 * w0 + b.2 * w1 + c.2 * w2
                let sample = sample(picture, u: uv.x, v: uv.y)
                if cutout, sample.3 < 102 { continue }
                depth[slot] = z
                let out = slot * 4
                pixels[out] = sample.0
                pixels[out + 1] = sample.1
                pixels[out + 2] = sample.2
                pixels[out + 3] = 255
            }
        }
    }

    private static func edge(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Float {
        (c.x - a.x) * (b.y - a.y) - (c.y - a.y) * (b.x - a.x)
    }

    private static func sample(_ picture: (width: Int, height: Int, pixels: [UInt8]), u: Float, v: Float) -> (UInt8, UInt8, UInt8, UInt8) {
        let x = min(max(Int((u * Float(picture.width - 1)).rounded()), 0), picture.width - 1)
        // The loader stores v = 1 at the top of the picture, and row 0 is that top.
        let y = min(max(Int(((1 - v) * Float(picture.height - 1)).rounded()), 0), picture.height - 1)
        let index = (y * picture.width + x) * 4
        return (picture.pixels[index], picture.pixels[index + 1], picture.pixels[index + 2], picture.pixels[index + 3])
    }

    private static func rgba(_ image: CGImage) -> (width: Int, height: Int, pixels: [UInt8]) {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { raw in
            let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return (width, height, pixels)
    }

    private static func image(_ pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        var pixels = pixels
        return pixels.withUnsafeMutableBytes { raw -> CGImage? in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return context.makeImage()
        }
    }

    /// A flat crown for the hole view, where upright leaf cards disappear.
    private static func topCard(radius: Float, y: Float) -> MeshDescriptor {
        var mesh = MeshData()
        let up = SIMD3<Float>(0, 1, 0)
        let corners: [(Float, Float, Float, Float)] = [
            (-radius, -radius, 0, 0), (radius, -radius, 1, 0), (-radius, radius, 0, 1), (radius, radius, 1, 1)
        ]
        for (x, z, u, v) in corners {
            mesh.addVertex(SIMD3(x, y, z), normal: up, uv: SIMD2(u, v))
        }
        mesh.indices = [0, 1, 2, 2, 1, 3]
        return mesh.descriptor(named: "top")!
    }

    /// Two crossed pictures of the tree for the far distance.
    private static func card(width: Float, height: Float, base: Float) -> MeshDescriptor {
        var mesh = MeshData()
        let up = SIMD3<Float>(0, 1, 0)
        let half = width / 2
        for across in [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 0, 1)] {
            let first = UInt32(mesh.positions.count)
            let corners: [(Float, Float, Float, Float)] = [
                (-half, base, 0, 0), (half, base, 1, 0), (-half, base + height, 0, 1), (half, base + height, 1, 1)
            ]
            for (side, y, u, v) in corners {
                mesh.addVertex(across * side + SIMD3(0, y, 0), normal: up, uv: SIMD2(u, v))
            }
            mesh.indices += [first, first + 1, first + 2, first + 2, first + 1, first + 3]
        }
        return mesh.descriptor(named: "card")!
    }
}
