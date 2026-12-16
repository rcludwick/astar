// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// An image a person chose, decoded: upright, opaque, sRGB.
public struct SstvSourceImage: Equatable, Sendable {
    /// The file's name, or what stands in for one.
    public let name: String
    public let width: Int
    public let height: Int
    /// `width * height * 4` bytes, rows top to bottom. Every alpha is 255.
    public let rgba: Data

    public init(name: String, width: Int, height: Int, rgba: Data) {
        self.name = name
        self.width = width
        self.height = height
        self.rgba = rgba
    }
}

/// Why an image could not be loaded, as a sentence to show.
public struct SstvImageError: Error, Equatable {
    public let message: String

    public init(message: String) { self.message = message }
}

#if canImport(ImageIO)
    import CoreGraphics
    import ImageIO

    /// Turns an image file into plain pixels. The engine does the rest: it
    /// fits them to the mode's frame and makes the preview.
    ///
    /// Decoding a large photo takes a moment, so call this off the main
    /// thread.
    public enum SstvImageLoader {
        /// The longest side an image keeps. Anything larger is shrunk to it,
        /// which is still several times the largest SSTV picture.
        public static let maxSide = 4096

        public static func load(url: URL) throws -> SstvSourceImage {
            let name = url.lastPathComponent
            // ImageIO would go and fetch any other kind of URL.
            guard url.isFileURL else { throw unreadable(name) }
            return try load(CGImageSourceCreateWithURL(url as CFURL, nil), name: name)
        }

        public static func load(data: Data, name: String) throws -> SstvSourceImage {
            try load(CGImageSourceCreateWithData(data as CFData, nil), name: name)
        }

        private static func unreadable(_ name: String) -> SstvImageError {
            SstvImageError(message: SstvSendText.cannotRead(name))
        }

        private static func load(_ source: CGImageSource?, name: String) throws -> SstvSourceImage {
            // A "thumbnail" made from the whole image is ImageIO's way to
            // decode, shrink and turn it upright in one step. It never
            // enlarges.
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
            ]
            guard let source,
                let image = CGImageSourceCreateThumbnailAtIndex(
                    source, CGImageSourceGetPrimaryImageIndex(source), options as CFDictionary),
                let rgba = opaqueRGBA(image)
            else { throw unreadable(name) }
            return SstvSourceImage(
                name: name, width: image.width, height: image.height, rgba: rgba)
        }

        /// The image's pixels in sRGB, over white where it is transparent.
        private static func opaqueRGBA(_ image: CGImage) -> Data? {
            let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let rowBytes = image.width * 4
            var rgba = Data(count: rowBytes * image.height)
            let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                    let context = CGContext(
                        data: bytes.baseAddress, width: image.width, height: image.height,
                        bitsPerComponent: 8, bytesPerRow: rowBytes, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return false }
                context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                context.fill(frame)
                context.draw(image, in: frame)
                return true
            }
            return drawn ? rgba : nil
        }
    }
#endif
