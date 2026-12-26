import CoreGraphics
import Foundation
import ImageIO
import RealityKit
import simd

/// Reads the bundled glTF tiles and models. RealityKit loads USD, so the mesh and its
/// pictures are taken straight from the GLB.
nonisolated enum GLBAsset {
    struct Model: Sendable {
        var positions: [SIMD3<Float>]
        var normals: [SIMD3<Float>]
        var uvs: [SIMD2<Float>]
        var indices: [UInt32]
        var images: [CGImage]
    }

    enum Failure: Error {
        case missing
        case corrupt
    }

    static func load(_ name: String) throws -> Model {
        guard let url = Bundle.main.url(forResource: name, withExtension: "glb") else { throw Failure.missing }
        let data = try Data(contentsOf: url)
        return try parse(data)
    }

    static func image(_ name: String, index: Int) throws -> CGImage {
        let model = try load(name)
        guard model.images.indices.contains(index) else { throw Failure.corrupt }
        return model.images[index]
    }

    /// One mesh of a multi-part model, with the picture its material uses.
    struct Part: Sendable {
        var name: String
        var positions: [SIMD3<Float>]
        var normals: [SIMD3<Float>]
        var uvs: [SIMD2<Float>]
        var indices: [UInt32]
        var image: CGImage
        /// Leaves, moss and fronds are cut out of a picture with holes in it.
        var cutout: Bool
    }

    /// Every mesh in the file, in node order. Trees keep bark, leaves and moss apart.
    static func loadParts(_ name: String) throws -> [Part] {
        guard let url = Bundle.main.url(forResource: name, withExtension: "glb") else { throw Failure.missing }
        return try parseParts(Data(contentsOf: url))
    }

    static func mesh(from model: Model, named name: String) -> MeshDescriptor {
        var descriptor = MeshDescriptor(name: name)
        descriptor.positions = MeshBuffer(model.positions)
        descriptor.normals = MeshBuffer(model.normals)
        descriptor.textureCoordinates = MeshBuffer(model.uvs)
        descriptor.primitives = .triangles(model.indices)
        return descriptor
    }

    private static func parse(_ data: Data) throws -> Model {
        guard data.count > 20 else { throw Failure.corrupt }
        let jsonLength = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self) }
        let jsonStart = 20
        let jsonEnd = jsonStart + Int(jsonLength)
        guard jsonEnd + 8 <= data.count else { throw Failure.corrupt }
        let json = try JSONSerialization.jsonObject(with: data.subdata(in: jsonStart..<jsonEnd)) as? [String: Any]
        guard let json else { throw Failure.corrupt }
        let binLength = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: jsonEnd, as: UInt32.self) }
        let binStart = jsonEnd + 8
        guard binStart + Int(binLength) <= data.count else { throw Failure.corrupt }
        let bin = data.subdata(in: binStart..<(binStart + Int(binLength)))

        guard let meshes = json["meshes"] as? [[String: Any]],
              let primitives = meshes.first?["primitives"] as? [[String: Any]],
              let primitive = primitives.first,
              let attributes = primitive["attributes"] as? [String: Int],
              let accessors = json["accessors"] as? [[String: Any]],
              let views = json["bufferViews"] as? [[String: Any]] else { throw Failure.corrupt }

        func floats(_ accessorIndex: Int, components: Int) throws -> [Float] {
            let accessor = accessors[accessorIndex]
            guard let count = accessor["count"] as? Int,
                  let viewIndex = accessor["bufferView"] as? Int else { throw Failure.corrupt }
            let view = views[viewIndex]
            let start = (view["byteOffset"] as? Int ?? 0) + (accessor["byteOffset"] as? Int ?? 0)
            let length = count * components * 4
            guard start + length <= bin.count else { throw Failure.corrupt }
            return bin.subdata(in: start..<(start + length)).withUnsafeBytes { raw in
                (0..<(count * components)).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) }
            }
        }

        guard let positionIndex = attributes["POSITION"],
              let uvIndex = attributes["TEXCOORD_0"],
              let normalIndex = attributes["NORMAL"],
              let indexAccessor = primitive["indices"] as? Int else { throw Failure.corrupt }

        let positionValues = try floats(positionIndex, components: 3)
        let uvValues = try floats(uvIndex, components: 2)
        let normalValues = try floats(normalIndex, components: 3)
        let positions = stride(from: 0, to: positionValues.count, by: 3).map {
            SIMD3(positionValues[$0], positionValues[$0 + 1], positionValues[$0 + 2])
        }
        let normals = stride(from: 0, to: normalValues.count, by: 3).map {
            SIMD3(normalValues[$0], normalValues[$0 + 1], normalValues[$0 + 2])
        }
        // glTF puts v = 0 at the top of the picture. RealityKit's mesh UVs put it at the bottom.
        let uvs = stride(from: 0, to: uvValues.count, by: 2).map {
            SIMD2(uvValues[$0], 1 - uvValues[$0 + 1])
        }

        let indexInfo = accessors[indexAccessor]
        guard let indexCount = indexInfo["count"] as? Int,
              let indexView = indexInfo["bufferView"] as? Int,
              let component = indexInfo["componentType"] as? Int else { throw Failure.corrupt }
        let view = views[indexView]
        let indexStart = (view["byteOffset"] as? Int ?? 0) + (indexInfo["byteOffset"] as? Int ?? 0)
        var indices: [UInt32] = []
        indices.reserveCapacity(indexCount)
        if component == 5125 {
            guard indexStart + indexCount * 4 <= bin.count else { throw Failure.corrupt }
            indices = bin.subdata(in: indexStart..<(indexStart + indexCount * 4)).withUnsafeBytes { raw in
                (0..<indexCount).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self) }
            }
        } else if component == 5123 {
            guard indexStart + indexCount * 2 <= bin.count else { throw Failure.corrupt }
            indices = bin.subdata(in: indexStart..<(indexStart + indexCount * 2)).withUnsafeBytes { raw in
                (0..<indexCount).map { UInt32(raw.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self)) }
            }
        } else {
            throw Failure.corrupt
        }

        var images: [CGImage] = []
        for image in json["images"] as? [[String: Any]] ?? [] {
            guard let viewIndex = image["bufferView"] as? Int else { throw Failure.corrupt }
            let imageView = views[viewIndex]
            let start = imageView["byteOffset"] as? Int ?? 0
            let length = imageView["byteLength"] as? Int ?? 0
            guard start + length <= bin.count,
                  let source = CGImageSourceCreateWithData(bin.subdata(in: start..<(start + length)) as CFData, nil),
                  let picture = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure.corrupt }
            images.append(picture)
        }
        guard !positions.isEmpty, !indices.isEmpty else { throw Failure.corrupt }
        return Model(positions: positions, normals: normals, uvs: uvs, indices: indices, images: images)
    }

    private static func parseParts(_ data: Data) throws -> [Part] {
        guard data.count > 20 else { throw Failure.corrupt }
        let jsonLength = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self) }
        let jsonStart = 20
        let jsonEnd = jsonStart + Int(jsonLength)
        guard jsonEnd + 8 <= data.count else { throw Failure.corrupt }
        guard let json = try JSONSerialization.jsonObject(with: data.subdata(in: jsonStart..<jsonEnd)) as? [String: Any],
              let meshes = json["meshes"] as? [[String: Any]],
              let nodes = json["nodes"] as? [[String: Any]],
              let accessors = json["accessors"] as? [[String: Any]],
              let views = json["bufferViews"] as? [[String: Any]] else { throw Failure.corrupt }
        let binLength = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: jsonEnd, as: UInt32.self) }
        let binStart = jsonEnd + 8
        guard binStart + Int(binLength) <= data.count else { throw Failure.corrupt }
        let bin = data.subdata(in: binStart..<(binStart + Int(binLength)))
        let materials = json["materials"] as? [[String: Any]] ?? []
        let textures = json["textures"] as? [[String: Any]] ?? []

        var images: [CGImage] = []
        for image in json["images"] as? [[String: Any]] ?? [] {
            guard let viewIndex = image["bufferView"] as? Int else { throw Failure.corrupt }
            let imageView = views[viewIndex]
            let start = imageView["byteOffset"] as? Int ?? 0
            let length = imageView["byteLength"] as? Int ?? 0
            guard start + length <= bin.count,
                  let source = CGImageSourceCreateWithData(bin.subdata(in: start..<(start + length)) as CFData, nil),
                  let picture = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure.corrupt }
            images.append(picture)
        }

        func floats(_ accessorIndex: Int, components: Int) throws -> [Float] {
            let accessor = accessors[accessorIndex]
            guard let count = accessor["count"] as? Int,
                  let viewIndex = accessor["bufferView"] as? Int else { throw Failure.corrupt }
            let view = views[viewIndex]
            let start = (view["byteOffset"] as? Int ?? 0) + (accessor["byteOffset"] as? Int ?? 0)
            let length = count * components * 4
            guard start + length <= bin.count else { throw Failure.corrupt }
            return bin.subdata(in: start..<(start + length)).withUnsafeBytes { raw in
                (0..<(count * components)).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) }
            }
        }

        func indices(_ accessorIndex: Int) throws -> [UInt32] {
            let indexInfo = accessors[accessorIndex]
            guard let indexCount = indexInfo["count"] as? Int,
                  let indexView = indexInfo["bufferView"] as? Int,
                  let component = indexInfo["componentType"] as? Int else { throw Failure.corrupt }
            let view = views[indexView]
            let indexStart = (view["byteOffset"] as? Int ?? 0) + (indexInfo["byteOffset"] as? Int ?? 0)
            if component == 5125 {
                guard indexStart + indexCount * 4 <= bin.count else { throw Failure.corrupt }
                return bin.subdata(in: indexStart..<(indexStart + indexCount * 4)).withUnsafeBytes { raw in
                    (0..<indexCount).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self) }
                }
            }
            if component == 5123 {
                guard indexStart + indexCount * 2 <= bin.count else { throw Failure.corrupt }
                return bin.subdata(in: indexStart..<(indexStart + indexCount * 2)).withUnsafeBytes { raw in
                    (0..<indexCount).map { UInt32(raw.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self)) }
                }
            }
            throw Failure.corrupt
        }

        var parts: [Part] = []
        for node in nodes {
            guard let meshIndex = node["mesh"] as? Int, meshes.indices.contains(meshIndex),
                  let primitives = meshes[meshIndex]["primitives"] as? [[String: Any]] else { continue }
            let nodeName = node["name"] as? String ?? meshes[meshIndex]["name"] as? String ?? "part"
            for primitive in primitives {
                guard let attributes = primitive["attributes"] as? [String: Int],
                      let positionIndex = attributes["POSITION"],
                      let uvIndex = attributes["TEXCOORD_0"],
                      let normalIndex = attributes["NORMAL"],
                      let indexAccessor = primitive["indices"] as? Int else { throw Failure.corrupt }
                let positionValues = try floats(positionIndex, components: 3)
                let uvValues = try floats(uvIndex, components: 2)
                let normalValues = try floats(normalIndex, components: 3)
                let materialIndex = primitive["material"] as? Int ?? 0
                guard materials.indices.contains(materialIndex) else { throw Failure.corrupt }
                let material = materials[materialIndex]
                let pbr = material["pbrMetallicRoughness"] as? [String: Any]
                let textureIndex = (pbr?["baseColorTexture"] as? [String: Any])?["index"] as? Int
                guard let textureIndex, textures.indices.contains(textureIndex),
                      let source = textures[textureIndex]["source"] as? Int,
                      images.indices.contains(source) else { throw Failure.corrupt }
                let alpha = material["alphaMode"] as? String ?? "OPAQUE"
                parts.append(Part(
                    name: nodeName,
                    positions: stride(from: 0, to: positionValues.count, by: 3).map {
                        SIMD3(positionValues[$0], positionValues[$0 + 1], positionValues[$0 + 2])
                    },
                    normals: stride(from: 0, to: normalValues.count, by: 3).map {
                        SIMD3(normalValues[$0], normalValues[$0 + 1], normalValues[$0 + 2])
                    },
                    uvs: stride(from: 0, to: uvValues.count, by: 2).map {
                        SIMD2(uvValues[$0], 1 - uvValues[$0 + 1])
                    },
                    indices: try indices(indexAccessor),
                    image: images[source],
                    cutout: alpha == "MASK" || alpha == "BLEND"
                ))
            }
        }
        guard !parts.isEmpty else { throw Failure.corrupt }
        return parts
    }
}
