import Foundation
import RealityKit
import UIKit
import simd

/// Draws the rough tufts. The mesh is loaded once; every tuft is an instance of it.
final class RoughTufts {
    let root = Entity()
    private(set) var shownCount = 0

    private let paint: RoughScatter.PaintMap
    private let terrain: TerrainProvider
    private var mesh: MeshResource?
    private var material: (any Material)?
    private var instances: LowLevelInstanceData?
    private var placed: [RoughScatter.Tuft] = []
    private var scatteredFrom: SIMD2<Float>?
    private var lieSpot: SIMD2<Float>?
    private var generation = 0
    private static var loaded: (mesh: MeshResource, material: any Material)?

    init(paint: GroundPainter.Image, bounds: CGRect, terrain: TerrainProvider) {
        self.paint = RoughScatter.PaintMap(image: paint, bounds: bounds)
        self.terrain = terrain
    }

    /// Rebuilds the field when the ball has come to rest somewhere new, and seats the ball
    /// in the grass while it lies in the rough.
    func update(ball: SIMD3<Float>, camera: SIMD3<Float>, resting: Bool, inRough: Bool) {
        let spot = SIMD2(ball.x, ball.z)
        var dirty = false
        if resting, scatteredFrom.map({ simd_distance($0, spot) > 0.5 }) ?? true {
            placed = RoughScatter.tufts(paint: paint, ball: spot, camera: SIMD2(camera.x, camera.z))
            scatteredFrom = spot
            dirty = true
        }
        let nextLie = resting && inRough ? spot : nil
        if nextLie != lieSpot {
            lieSpot = nextLie
            dirty = true
        }
        if dirty { show() }
    }

    private func show() {
        guard let ball = lieSpot else {
            write(placed, lie: [])
            return
        }
        let kept = placed.filter { simd_distance(SIMD2($0.x, $0.z), ball) >= RoughScatter.lieHideMeters }
        write(kept, lie: RoughScatter.lieRing(around: ball))
    }

    private func write(_ tufts: [RoughScatter.Tuft], lie: [RoughScatter.Tuft]) {
        let all = tufts + lie
        shownCount = all.count
        generation += 1
        let ticket = generation
        guard let mesh, let material else {
            Task { [weak self] in
                guard let self else { return }
                do {
                    let parts = try await Self.load()
                    self.mesh = parts.mesh
                    self.material = parts.material
                    guard self.generation == ticket else { return }
                    self.write(tufts, lie: lie)
                } catch {
                    print("Rough tufts unavailable: \(error)")
                }
            }
            return
        }
        do {
            if instances == nil || root.children.isEmpty {
                let data = try LowLevelInstanceData(instanceCount: RoughScatter.cap + 5)
                instances = data
                let entity = Entity()
                entity.components.set(ModelComponent(mesh: mesh, materials: [material]))
                entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                let bounds = BoundingBox(min: SIMD3(-2000, -40, -2000), max: SIMD3(2000, 80, 2000))
                entity.components.set(try MeshInstancesComponent(mesh: mesh, instances: data, bounds: bounds))
                root.addChild(entity)
            }
            instances?.withMutableTransforms { transforms in
                for index in 0..<transforms.count {
                    if index < all.count {
                        transforms[index] = matrix(all[index])
                    } else {
                        transforms[index] = Transform(scale: .zero, translation: SIMD3(0, -20, 0)).matrix
                    }
                }
            }
        } catch {
            print("Rough tufts unavailable: \(error)")
        }
    }

    private func matrix(_ tuft: RoughScatter.Tuft) -> simd_float4x4 {
        let y = terrain.height(atX: tuft.x, z: tuft.z) - RoughScatter.sinkMeters
        let turn = simd_quatf(angle: tuft.yaw, axis: SIMD3(0, 1, 0))
        return Transform(
            scale: SIMD3(repeating: tuft.scale),
            rotation: turn,
            translation: SIMD3(tuft.x, y, tuft.z)
        ).matrix
    }

    private static func load() async throws -> (mesh: MeshResource, material: any Material) {
        if let loaded { return loaded }
        let model = try GLBAsset.load("rough_tuft_1")
        guard let picture = model.images.first else { throw CocoaError(.fileReadCorruptFile) }
        let mesh = try await MeshResource(from: [GLBAsset.mesh(from: model, named: "rough_tuft")])
        let texture = try await TextureResource(
            image: picture, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)
        )
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: .white, texture: .init(texture))
        material.roughness = 0.9
        material.metallic = 0.0
        loaded = (mesh, material)
        return (mesh, material)
    }
}
