import CoreGraphics
import Foundation
import Metal
import RealityKit
import UIKit
import simd

/// The driving range's pine, drawn many times. Trees are grouped in squares of ground, and
/// each square switches between three levels of detail as the camera moves.
final class PineForest {
    private static let cellMeters = 48.0
    private static let nearMeters: Float = 35
    private static let middleMeters: Float = 130
    /// Size of the model, in its own units.
    private static let modelHeight = 7.14
    private static let modelWidth = 6.4

    private struct Parts {
        var bark: MeshResource
        var needles: MeshResource
        var trunk: MeshResource
        var card: MeshResource
        var barkMaterial: any Material
        var needleMaterial: any Material
        var cardMaterial: any Material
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
    private static var parts: Parts?

    init(trees: [HoleLayout.Tree], seed: String, terrain: TerrainProvider) async throws {
        guard !trees.isEmpty else { return }
        let parts = try await Self.loadParts()
        var random = SeededRandom(text: seed + "-size")
        var groups: [SIMD2<Int>: [Tree]] = [:]
        for tree in trees {
            let height = tree.heightMeters ?? TreeScatter.usualHeightMeters
            let width = TreeScatter.crownMeters(height: height)
            let turn = simd_quatf(angle: Float.random(in: 0..<(2 * .pi), using: &random), axis: SIMD3(0, 1, 0))
            let x = Float(tree.position.x), z = Float(tree.position.y)
            let scale = SIMD3(Float(width / Self.modelWidth), Float(height / Self.modelHeight), Float(width / Self.modelWidth))
            let transform = Transform(scale: scale, rotation: turn, translation: SIMD3(x, terrain.height(atX: x, z: z), z))
            let key = SIMD2(
                Int((tree.position.x / Self.cellMeters).rounded(.down)),
                Int((tree.position.y / Self.cellMeters).rounded(.down))
            )
            groups[key, default: []].append(
                Tree(position: SIMD2(x, z), crownRadius: Float(width / 2), transform: transform.matrix)
            )
        }
        for group in groups.values { cells.append(try Self.cell(group, parts: parts)) }
        for cell in cells { for level in cell.levels { root.addChild(level) } }
    }

    private static func cell(_ trees: [Tree], parts: Parts) throws -> Cell {
        let data = try LowLevelInstanceData(instanceCount: trees.count)
        data.withMutableTransforms { transforms in
            for index in trees.indices { transforms[index] = trees[index].transform }
        }
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for tree in trees {
            let top = tree.transform.columns.1.y * Float(modelHeight)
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
        near.addChild(try drawn(parts.bark, parts.barkMaterial))
        near.addChild(try drawn(parts.needles, parts.needleMaterial))
        middle.addChild(try drawn(parts.trunk, parts.barkMaterial))
        middle.addChild(try drawn(parts.needles, parts.needleMaterial))
        let levels = [near, middle, try drawn(parts.card, parts.cardMaterial)]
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
            // Cards vanish from straight above, so the hole view uses the real crowns.
            let level = overhead ? 1 : distance < Self.nearMeters ? 0 : distance < Self.middleMeters ? 1 : 2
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

    private static func loadParts() async throws -> Parts {
        if let parts { return parts }
        let model = try await Entity(named: "Pine", in: .main)
        guard let bark = mesh("bark", in: model), let needles = mesh("needles", in: model) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var barkMaterial = surface(try await texture("PineBark"), tint: .white)
        barkMaterial.roughness = 1.0
        // The range's average needle tint.
        let tint = UIColor(red: 0.72, green: 0.86, blue: 0.70, alpha: 1)
        let loaded = Parts(
            bark: bark, needles: needles,
            trunk: try await MeshResource(from: [trunk()]), card: try await MeshResource(from: [card()]),
            barkMaterial: barkMaterial,
            needleMaterial: cutout(try await texture("PineNeedles"), mask: try await texture("PineNeedlesMask", semantic: .raw), tint: tint),
            cardMaterial: cutout(try await texture("PineCard"), mask: try await texture("PineCardMask", semantic: .raw), tint: tint)
        )
        parts = loaded
        return loaded
    }

    private static func mesh(_ name: String, in entity: Entity) -> MeshResource? {
        if entity.name == name, let mesh = firstMesh(in: entity) { return mesh }
        for child in entity.children { if let mesh = mesh(name, in: child) { return mesh } }
        return nil
    }

    private static func firstMesh(in entity: Entity) -> MeshResource? {
        if let mesh = entity.components[ModelComponent.self]?.mesh { return mesh }
        for child in entity.children { if let mesh = firstMesh(in: child) { return mesh } }
        return nil
    }

    private static func texture(_ name: String, semantic: TextureResource.Semantic = .color) async throws -> TextureResource {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try await TextureResource(contentsOf: url, options: .init(semantic: semantic))
    }

    private static func surface(_ texture: TextureResource, tint: UIColor) -> PhysicallyBasedMaterial {
        let sampler = MTLSamplerDescriptor()
        sampler.sAddressMode = .repeat
        sampler.tAddressMode = .repeat
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        sampler.mipFilter = .linear
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: tint, texture: .init(texture, sampler: .init(sampler)))
        material.roughness = 0.95
        material.metallic = 0.0
        material.specular = 0.1
        return material
    }

    private static func cutout(_ texture: TextureResource, mask: TextureResource, tint: UIColor) -> PhysicallyBasedMaterial {
        var material = surface(texture, tint: tint)
        material.blending = .transparent(opacity: .init(scale: 1, texture: .init(mask)))
        material.opacityThreshold = 0.4
        material.faceCulling = .none
        return material
    }

    /// A plain six-sided trunk for the middle distance.
    private static func trunk() -> MeshDescriptor {
        var mesh = MeshData()
        let sides = 6
        for side in 0...sides {
            let angle = Float(side) / Float(sides) * 2 * .pi
            let normal = SIMD3(cos(angle), 0, sin(angle))
            let u = Float(side) / Float(sides)
            mesh.addVertex(normal * 0.16 + SIMD3(0, -0.24, 0), normal: normal, uv: SIMD2(u, 0))
            mesh.addVertex(normal * 0.04 + SIMD3(0, 6.2, 0), normal: normal, uv: SIMD2(u, 3))
        }
        for side in 0..<UInt32(sides) {
            let a = side * 2
            mesh.indices += [a, a + 1, a + 2, a + 2, a + 1, a + 3]
        }
        return mesh.descriptor(named: "trunk")!
    }

    /// Two crossed pictures of the tree for the far distance.
    private static func card() -> MeshDescriptor {
        var mesh = MeshData()
        // Lit from above like the ground, so both pictures match from every side.
        let up = SIMD3<Float>(0, 1, 0)
        for across in [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 0, 1)] {
            let first = UInt32(mesh.positions.count)
            for (side, height, u, v) in [(-3.2, -0.25, 0, 0), (3.2, -0.25, 1, 0), (-3.2, 7.25, 0, 1), (3.2, 7.25, 1, 1)] as [(Float, Float, Float, Float)] {
                mesh.addVertex(across * side + up * height, normal: up, uv: SIMD2(u, v))
            }
            mesh.indices += [first, first + 1, first + 2, first + 2, first + 1, first + 3]
        }
        return mesh.descriptor(named: "card")!
    }
}
