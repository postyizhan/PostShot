// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO

/// Shared converter turning broadcast `CVPixelBuffer` frames into either a cheap grayscale
/// signature (for `FrameSelector`) or quality-0.95 JPEG bytes for loopback streaming.
///
/// Memory discipline: both paths render directly through a single software `CIContext` with
/// intermediate caching disabled, avoiding full-resolution intermediate `CGImage`/`CGContext`
/// allocations under ReplayKit's ~50 MB process limit.
enum BroadcastFrameEncoder {

    /// Edge length of the square grayscale signature grid. 64×64 keeps the signature ~4 KB while
    /// preserving enough vertical structure for scroll detection (mirrors PixelBuffer's 64 width).
    static let signatureSize = 64

    /// Reused software CIContext with intermediate caching disabled to keep memory flat.
    private static let sharedContext = CIContext(options: [
        .useSoftwareRenderer: true,
        .workingFormat: CIFormat.RGBA8,
        .cacheIntermediates: false,
        .highQualityDownsample: true,
    ])

    /// Maps an optional `RPVideoSampleOrientationKey` raw value cleanly to `CGImagePropertyOrientation`.
    static func orientation(from rawValue: UInt32?) -> CGImagePropertyOrientation {
        guard let rawValue, let parsed = CGImagePropertyOrientation(rawValue: rawValue) else {
            return .up
        }
        return parsed
    }

    /// Builds a downsampled grayscale signature (values 0...1, row-major) directly from Core Image
    /// into an 8-bit luminance buffer without allocating any intermediate `CGImage` or `CGContext`.
    static func signature(
        from pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation = .up
    ) -> [Float]? {
        let size = signatureSize
        let ciImage = orientedImage(from: pixelBuffer, orientation: orientation)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0,
              extent.origin.x.isFinite, extent.origin.y.isFinite,
              extent.width.isFinite, extent.height.isFinite else { return nil }

        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        let transform = CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y)
            .concatenating(CGAffineTransform(
                scaleX: CGFloat(size) / extent.width,
                y: CGFloat(size) / extent.height
            ))
        let scaled = ciImage
            .clampedToExtent()
            .transformed(by: transform, highQualityDownsample: true)
            .cropped(to: bounds)

        let colorSpace = CGColorSpaceCreateDeviceGray()
        var gray = [UInt8](repeating: 0, count: size * size)
        let rendered: Bool = gray.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress else { return false }
            sharedContext.render(
                scaled,
                toBitmap: base,
                rowBytes: size,
                bounds: bounds,
                format: .L8,
                colorSpace: colorSpace
            )
            return true
        }
        guard rendered else { return nil }
        return gray.map { Float($0) / 255.0 }
    }

    /// Encodes a pixel buffer directly as high-quality JPEG (`quality = 0.95`) via `CIContext`,
    /// avoiding a full-resolution intermediate `CGImage`.
    static func encodedFrame(
        from pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation = .up,
        quality: CGFloat = 0.95
    ) -> Data? {
        guard quality.isFinite else { return nil }
        var image = orientedImage(from: pixelBuffer, orientation: orientation)
        let extent = image.extent
        guard extent.width > 0, extent.height > 0,
              extent.origin.x.isFinite, extent.origin.y.isFinite,
              extent.width.isFinite, extent.height.isFinite else { return nil }

        if extent.origin != .zero {
            image = image.transformed(
                by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y)
            )
        }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let clampedQuality = min(max(quality, 0), 1)
        let options: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(
                rawValue: kCGImageDestinationLossyCompressionQuality as String
            ): clampedQuality
        ]
        return sharedContext.jpegRepresentation(of: image, colorSpace: sRGB, options: options)
    }

    private static func orientedImage(
        from pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation
    ) -> CIImage {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard orientation != .up else { return image }
        return image.oriented(orientation)
    }
}
