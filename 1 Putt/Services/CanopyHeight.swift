import Compression
import CoreGraphics
import Foundation

/// A tree found in the canopy map.
nonisolated struct CanopyTree: Equatable, Sendable {
    var location: CourseGeometry.LatLon
    var heightMeters: Double
}

/// A block of canopy heights in whole meters, one byte per map pixel.
nonisolated struct CanopyRaster: Sendable {
    /// Global map pixel of the top-left corner.
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    var values: [UInt8]

    /// The tallest pixel of each `spacing`-meter square, where it is at least `minHeight` tall.
    /// Trees closer than half the spacing are treated as the same crown.
    func treeTops(spacing: Double, minHeight: Int, metersPerPixel: Double) -> [(x: Int, y: Int, height: Int)] {
        let cell = max(1, Int((spacing / metersPerPixel).rounded()))
        let columns = (width + cell - 1) / cell
        let closest = cell * cell / 4
        var above: [(x: Int, y: Int, height: Int)?] = Array(repeating: nil, count: columns)
        var result: [(x: Int, y: Int, height: Int)] = []
        for top in stride(from: 0, to: height, by: cell) {
            var row = above
            var previous: (x: Int, y: Int, height: Int)?
            for column in 0..<columns {
                var best = (x: 0, y: 0, height: 0)
                for py in top..<min(top + cell, height) {
                    for px in (column * cell)..<min((column + 1) * cell, width) {
                        let value = Int(values[py * width + px])
                        if value > best.height { best = (px, py, value) }
                    }
                }
                var found: (x: Int, y: Int, height: Int)?
                if best.height >= minHeight {
                    let neighbors = [previous, above[column], column > 0 ? above[column - 1] : nil,
                                     column + 1 < columns ? above[column + 1] : nil]
                    let crowded = neighbors.contains { other in
                        guard let other else { return false }
                        let dx = other.x - best.x, dy = other.y - best.y
                        return dx * dx + dy * dy < closest
                    }
                    if !crowded { found = best }
                }
                if let found { result.append(found) }
                previous = found
                row[column] = found
            }
            above = row
        }
        return result
    }
}

/// Reads the global 1 m canopy height map by Meta and the World Resources Institute (CC BY 4.0).
/// OpenStreetMap rarely has individual trees, so this is what puts trees where they really stand.
///
/// The map is a set of 65536-pixel TIFF tiles whose rows are compressed one by one, so only
/// the rows that cross a course are downloaded.
nonisolated enum CanopyHeight {
    static let attribution = "Trees © Meta, WRI"
    static let baseURL = URL(string: "https://dataforgood-fb-data.s3.amazonaws.com/forests/v1/alsgedi_global_v6_float/chm/")!
    static let zoom = 9
    static let tileSize = 65_536
    /// One tree per this many meters, the same density as woods from the map.
    static let spacingMeters = 7.75
    /// Lower growth is brush, not trees.
    static let minHeightMeters = 5
    /// Larger areas than this are a mapping mistake, not one golf course.
    static let maxSpanPixels = 6000

    enum Failure: Error {
        case badTile
        case tooLarge
        case http(Int)
    }

    // MARK: - Map math

    /// Global pixel position in the Web Mercator grid.
    static func pixel(_ location: CourseGeometry.LatLon) -> CGPoint {
        let world = Double(tileSize << zoom)
        let sine = sin(location.lat * .pi / 180)
        return CGPoint(
            x: (location.lon + 180) / 360 * world,
            y: (0.5 - log((1 + sine) / (1 - sine)) / (4 * .pi)) * world
        )
    }

    static func location(x: Double, y: Double) -> CourseGeometry.LatLon {
        let world = Double(tileSize << zoom)
        return .init(lat: atan(sinh(.pi * (1 - 2 * y / world))) * 180 / .pi, lon: x / world * 360 - 180)
    }

    static func metersPerPixel(latitude: Double) -> Double {
        2 * .pi * 6_378_137 / Double(tileSize << zoom) * cos(latitude * .pi / 180)
    }

    static func quadkey(tileX: Int, tileY: Int) -> String {
        (0..<zoom).reversed().map { (bit: Int) -> String in
            let right = (tileX >> bit) & 1, down = (tileY >> bit) & 1
            return String(right + 2 * down)
        }.joined()
    }

    // MARK: - Trees

    /// Trees in the box that holds `points`, widened by `margin` meters.
    static func trees(around points: [CourseGeometry.LatLon], margin: Double) async throws -> [CanopyTree] {
        guard let first = points.first else { return [] }
        let scale = metersPerPixel(latitude: first.lat)
        let pixels = points.map(pixel)
        let extra = margin / scale
        let minX = Int((pixels.map(\.x).min() ?? 0) - extra), maxX = Int((pixels.map(\.x).max() ?? 0) + extra)
        let minY = Int((pixels.map(\.y).min() ?? 0) - extra), maxY = Int((pixels.map(\.y).max() ?? 0) + extra)
        guard maxX - minX < maxSpanPixels, maxY - minY < maxSpanPixels else { throw Failure.tooLarge }

        let raster = try await raster(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        return raster.treeTops(spacing: spacingMeters, minHeight: minHeightMeters, metersPerPixel: scale).map { top in
            CanopyTree(
                location: location(x: Double(raster.x + top.x) + 0.5, y: Double(raster.y + top.y) + 0.5),
                heightMeters: Double(top.height)
            )
        }
    }

    /// Downloads a block of the map, which may cross into neighboring tiles.
    static func raster(x: Int, y: Int, width: Int, height: Int) async throws -> CanopyRaster {
        var result = CanopyRaster(x: x, y: y, width: width, height: height, values: Array(repeating: 0, count: width * height))
        for tileY in (y / tileSize)...((y + height - 1) / tileSize) {
            for tileX in (x / tileSize)...((x + width - 1) / tileSize) {
                let left = max(x, tileX * tileSize), right = min(x + width, (tileX + 1) * tileSize)
                let top = max(y, tileY * tileSize), bottom = min(y + height, (tileY + 1) * tileSize)
                let url = baseURL.appendingPathComponent(quadkey(tileX: tileX, tileY: tileY) + ".tif")
                let columns = (left - tileX * tileSize)..<(right - tileX * tileSize)
                let rows = (top - tileY * tileSize)..<(bottom - tileY * tileSize)
                let block = try await tileBlock(url: url, columns: columns, rows: rows)
                for row in 0..<rows.count {
                    let target = (top - y + row) * width + (left - x)
                    let source = row * columns.count
                    result.values.replaceSubrange(target..<(target + columns.count), with: block[source..<(source + columns.count)])
                }
            }
        }
        return result
    }

    private static func tileBlock(url: URL, columns: Range<Int>, rows: Range<Int>) async throws -> [UInt8] {
        let layout = try TileLayout(header: try await bytes(url, from: 0, count: 1024))
        let offsets = try await bytes(url, from: layout.offsetsAt + rows.lowerBound * 8, count: rows.count * 8).littleEndianInts()
        let counts = try await bytes(url, from: layout.countsAt + rows.lowerBound * 8, count: rows.count * 8).littleEndianInts()
        guard let start = offsets.first, let lastOffset = offsets.last, let lastCount = counts.last,
              offsets.count == rows.count, counts.count == rows.count,
              zip(offsets, offsets.dropFirst()).allSatisfy({ $0 < $1 }) else { throw Failure.badTile }

        let packed = try await bytes(url, from: start, count: lastOffset + lastCount - start)
        var block: [UInt8] = []
        block.reserveCapacity(rows.count * columns.count)
        for (offset, count) in zip(offsets, counts) {
            let begin = offset - start
            guard begin + count <= packed.count else { throw Failure.badTile }
            block += try row(from: packed.subdata(in: begin..<(begin + count)), columns: columns)
        }
        return block
    }

    /// Where a tile keeps its row index. Only the one layout the map uses is accepted.
    struct TileLayout: Equatable {
        var offsetsAt: Int
        var countsAt: Int

        init(header: Data) throws {
            let header = Data(header)
            // Little-endian BigTIFF with its first directory inside the header.
            guard header.count >= 24, header.prefix(4) == Data([0x49, 0x49, 43, 0]) else { throw Failure.badTile }
            let directory = header.littleEndian(at: 8, bytes: 8)
            guard directory + 8 <= header.count else { throw Failure.badTile }
            var tags: [Int: Int] = [:]
            for index in 0..<min(header.littleEndian(at: directory, bytes: 8), 64) {
                let entry = directory + 8 + index * 20
                guard entry + 20 <= header.count else { break }
                let short = header.littleEndian(at: entry + 2, bytes: 2) == 3
                tags[header.littleEndian(at: entry, bytes: 2)] = header.littleEndian(at: entry + 12, bytes: short ? 2 : 8)
            }
            // 256/257 size, 258 bits, 259 deflate, 278 rows per strip, 317 difference coding.
            let expected = [256: tileSize, 257: tileSize, 258: 8, 259: 8, 278: 1, 317: 2]
            guard expected.allSatisfy({ tags[$0.key] == $0.value }),
                  let offsets = tags[273], let counts = tags[279] else { throw Failure.badTile }
            offsetsAt = offsets
            countsAt = counts
        }
    }

    /// Unpacks one zlib row and undoes the difference coding: each byte is stored relative to
    /// the one on its left.
    static func row(from packed: Data, columns: Range<Int>, rowLength: Int = tileSize) throws -> [UInt8] {
        // Apple's decoder wants the raw stream, without the two-byte zlib header.
        let stream = packed.dropFirst(2)
        var values = [UInt8](repeating: 0, count: rowLength)
        let written = values.withUnsafeMutableBufferPointer { target in
            stream.withUnsafeBytes { source in
                compression_decode_buffer(
                    target.baseAddress!, rowLength,
                    source.bindMemory(to: UInt8.self).baseAddress!, source.count, nil, COMPRESSION_ZLIB
                )
            }
        }
        guard written == rowLength, columns.upperBound <= rowLength else { throw Failure.badTile }
        return values.withUnsafeBufferPointer { values in
            var sum: UInt8 = 0
            for index in 0..<columns.lowerBound { sum &+= values[index] }
            return columns.map { index in
                sum &+= values[index]
                return sum
            }
        }
    }

    private static func bytes(_ url: URL, from start: Int, count: Int) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue("bytes=\(start)-\(start + count - 1)", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 206 else { throw Failure.http(status) }
        return data
    }
}

private nonisolated extension Data {
    func littleEndian(at offset: Int, bytes: Int) -> Int {
        (0..<bytes).reduce(0) { $0 | Int(self[startIndex + offset + $1]) << (8 * $1) }
    }

    func littleEndianInts() -> [Int] {
        stride(from: 0, to: count - 7, by: 8).map { littleEndian(at: $0, bytes: 8) }
    }
}
