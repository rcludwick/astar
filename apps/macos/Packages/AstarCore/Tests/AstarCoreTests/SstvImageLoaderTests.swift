// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import AstarCore

/// Images built in memory, one pixel at a time.
enum TestImage {
    typealias Pixel = [UInt8]
    static let red: Pixel = [255, 0, 0, 255]
    static let blue: Pixel = [0, 0, 255, 255]
    static let clear: Pixel = [0, 0, 0, 0]

    /// An encoded image. `pixel` gives premultiplied RGBA, with (0, 0) at the
    /// top left.
    static func encoded(
        _ type: UTType = .png, width: Int, height: Int, orientation: Int? = nil,
        pixel: (_ x: Int, _ y: Int) -> Pixel
    ) throws -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height { for x in 0..<width { bytes += pixel(x, y) } }
        let image = try XCTUnwrap(
            CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData)), decode: nil,
                shouldInterpolate: false, intent: .defaultIntent))
        let out = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 1.0]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return out as Data
    }
}

final class SstvImageLoaderTests: XCTestCase {
    private func pixel(_ image: SstvSourceImage, _ x: Int, _ y: Int) -> [UInt8] {
        let start = (y * image.width + x) * 4
        return Array(image.rgba[start..<start + 4])
    }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("astar-image-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func testAPngLoadsWithItsPixelsInPlace() throws {
        let data = try TestImage.encoded(width: 4, height: 2) { x, y in
            x == 0 && y == 0 ? TestImage.red : TestImage.blue
        }
        let image = try SstvImageLoader.load(url: file("corner.png", data))
        XCTAssertEqual(image.name, "corner.png")
        XCTAssertEqual([image.width, image.height], [4, 2])
        XCTAssertEqual(image.rgba.count, 4 * 2 * 4)
        for y in 0..<2 {
            for x in 0..<4 {
                XCTAssertEqual(
                    pixel(image, x, y), x == 0 && y == 0 ? TestImage.red : TestImage.blue,
                    "\(x),\(y)")
            }
        }
        XCTAssertEqual(try SstvImageLoader.load(data: data, name: "corner.png"), image)
    }

    /// Orientation 6: the camera was turned, and the stored image's top left
    /// is the upright picture's top right.
    func testATurnedTiffLoadsUpright() throws {
        let data = try TestImage.encoded(.tiff, width: 4, height: 2, orientation: 6) { x, y in
            x == 0 && y == 0 ? TestImage.red : TestImage.blue
        }
        let image = try SstvImageLoader.load(data: data, name: "turned.tiff")
        XCTAssertEqual([image.width, image.height], [2, 4])
        for y in 0..<4 {
            for x in 0..<2 {
                XCTAssertEqual(
                    pixel(image, x, y), x == 1 && y == 0 ? TestImage.red : TestImage.blue,
                    "\(x),\(y)")
            }
        }
    }

    /// The same for a JPEG, in blocks large enough to survive its compression.
    func testATurnedJpegLoadsUpright() throws {
        let data = try TestImage.encoded(.jpeg, width: 128, height: 64, orientation: 6) { x, y in
            x < 32 && y < 32 ? TestImage.red : TestImage.blue
        }
        let image = try SstvImageLoader.load(data: data, name: "turned.jpg")
        XCTAssertEqual([image.width, image.height], [64, 128])
        let corner = pixel(image, 48, 16)
        XCTAssertGreaterThan(corner[0], 200)
        XCTAssertLessThan(corner[2], 60)
        for (x, y) in [(16, 16), (16, 112), (48, 112)] {
            XCTAssertLessThan(pixel(image, x, y)[0], 60, "\(x),\(y)")
            XCTAssertGreaterThan(pixel(image, x, y)[2], 200, "\(x),\(y)")
        }
    }

    func testTransparencyLoadsAsWhite() throws {
        let data = try TestImage.encoded(width: 3, height: 3) { _, _ in TestImage.clear }
        let image = try SstvImageLoader.load(data: data, name: "clear.png")
        XCTAssertEqual(image.rgba, Data(repeating: 255, count: 3 * 3 * 4))
    }

    func testALargeImageIsShrunkToTheLongestSideAndKeepsItsShape() throws {
        // Drawn by Core Graphics: 27 million pixels one by one take too long.
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 9000, height: 3000, bitsPerComponent: 8, bytesPerRow: 0,
                space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let out = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let image = try SstvImageLoader.load(data: out as Data, name: "wide.png")
        XCTAssertEqual(SstvImageLoader.maxSide, 4096)
        XCTAssertEqual(image.width, 4096)
        XCTAssertEqual(Double(image.height), 4096.0 / 3, accuracy: 1)
        XCTAssertEqual(image.rgba.count, image.width * image.height * 4)
    }

    func testASmallImageIsNotEnlarged() throws {
        let data = try TestImage.encoded(width: 10, height: 10) { _, _ in TestImage.red }
        let image = try SstvImageLoader.load(data: data, name: "small.png")
        XCTAssertEqual([image.width, image.height], [10, 10])
    }

    func testWhatIsNotAnImageIsNamedInTheError() throws {
        let text = Data("not an image".utf8)
        let expected = SstvImageError(message: "astar can’t read notes.txt as an image.")
        XCTAssertThrowsError(try SstvImageLoader.load(url: file("notes.txt", text))) {
            XCTAssertEqual($0 as? SstvImageError, expected)
        }
        XCTAssertThrowsError(try SstvImageLoader.load(data: text, name: "notes.txt")) {
            XCTAssertEqual($0 as? SstvImageError, expected)
        }
        XCTAssertThrowsError(
            try SstvImageLoader.load(url: URL(fileURLWithPath: "/nonexistent/notes.txt"))
        ) {
            XCTAssertEqual($0 as? SstvImageError, expected)
        }
    }

    /// A link dropped from a browser is not a file, and nothing is fetched.
    func testOnlyFilesAreRead() throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:9/beach.jpg"))
        XCTAssertThrowsError(try SstvImageLoader.load(url: url)) {
            XCTAssertEqual(
                $0 as? SstvImageError,
                SstvImageError(message: "astar can’t read beach.jpg as an image."))
        }
    }
}
