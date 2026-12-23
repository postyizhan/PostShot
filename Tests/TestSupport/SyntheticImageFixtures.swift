// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Deterministic synthetic image builders and pixel inspection helpers shared by unit tests.
enum SyntheticImageFixtures {

    static func makeGrayImage(width: Int, height: Int, pixels: [UInt8]) -> CGImage {
        var copy = pixels
        return makeGrayCGImage(pixels: &copy, width: width, height: height)
    }

    static func makeGrayCGImage(pixels: inout [UInt8], width: Int, height: Int) -> CGImage {
        pixels.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ), let image = ctx.makeImage() else {
                preconditionFailure("Failed to construct grayscale CGImage (\(width)x\(height))")
            }
            return image
        }
    }

    static func grayPixels(_ image: CGImage) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: image.width * image.height)
        out.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                preconditionFailure("Failed to allocate grayscale readback context")
            }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return out
    }

    static func crop(_ image: CGImage, startRow: Int, height: Int) -> CGImage {
        guard let cropped = image.cropping(to: CGRect(x: 0, y: startRow, width: image.width, height: height)) else {
            preconditionFailure("Failed to crop CGImage at row \(startRow), height \(height)")
        }
        return cropped
    }

    static func encodePNG(_ image: CGImage, file: StaticString = #filePath, line: UInt = #line) -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            preconditionFailure("Failed to create PNG image destination")
        }
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest), file: file, line: line)
        return data as Data
    }

    static func makeRGBAImage(pixels: inout [UInt8], width: Int, height: Int) -> CGImage {
        pixels.withUnsafeMutableBytes { ptr in
            guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                    data: ptr.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ),
                  let image = ctx.makeImage() else {
                preconditionFailure("Failed to construct sRGB RGBA CGImage (\(width)x\(height))")
            }
            return image
        }
    }

    static func makeSolidRGBAImage(
        width: Int,
        height: Int,
        r: UInt8 = 255,
        g: UInt8 = 255,
        b: UInt8 = 255,
        a: UInt8 = 255
    ) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for idx in stride(from: 0, to: pixels.count, by: 4) {
            pixels[idx] = r
            pixels[idx + 1] = g
            pixels[idx + 2] = b
            pixels[idx + 3] = a
        }
        return makeRGBAImage(pixels: &pixels, width: width, height: height)
    }

    static func pixelRGBA(_ image: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        precondition((0..<image.width).contains(x) && (0..<image.height).contains(y))
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { ptr in
            guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: ptr.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                      bytesPerRow: 4, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                preconditionFailure("Failed to allocate sRGB readback context")
            }
            ctx.draw(image, in: CGRect(x: -x, y: y + 1 - image.height, width: image.width, height: image.height))
        }
        return (pixel[0], pixel[1], pixel[2], pixel[3])
    }
}
