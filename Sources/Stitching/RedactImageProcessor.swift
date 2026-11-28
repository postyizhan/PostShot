// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import CoreImage
import Foundation

/// Precomputed pixelated and Gaussian-blurred image layers for non-destructive redaction rendering.
struct RedactedLayerCache {
    let pixelated: CGImage?
    let blurred: CGImage?

    init(baseImage: CGImage) {
        self.pixelated = RedactImageProcessor.makePixelatedImage(from: baseImage)
        self.blurred = RedactImageProcessor.makeBlurredImage(from: baseImage)
    }
}

/// CoreImage-backed true pixelation mosaic, Gaussian blur, and stroke clip path builder.
enum RedactImageProcessor {

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Generates a true pixelated mosaic `CGImage` using `CIPixellate`.
    static func makePixelatedImage(from baseImage: CGImage, blockScale: CGFloat? = nil) -> CGImage? {
        guard baseImage.width > 0, baseImage.height > 0 else { return nil }
        let input = CIImage(cgImage: baseImage)
        let extent = input.extent
        let scale = max(2, blockScale ?? max(8, CGFloat(baseImage.width) * 0.024))
        let filtered = input
            .clampedToExtent()
            .applyingFilter("CIPixellate", parameters: [
                kCIInputScaleKey: scale,
                kCIInputCenterKey: CIVector(x: 0, y: 0)
            ])
            .cropped(to: extent)
        return ciContext.createCGImage(filtered, from: extent)
    }

    /// Generates a true Gaussian-blurred `CGImage` clamped to extent so edges never leak transparency.
    static func makeBlurredImage(from baseImage: CGImage, radius: CGFloat? = nil) -> CGImage? {
        guard baseImage.width > 0, baseImage.height > 0 else { return nil }
        let input = CIImage(cgImage: baseImage)
        let extent = input.extent
        let blurRadius = max(1, radius ?? max(10, CGFloat(baseImage.width) * 0.025))
        let filtered = input
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [
                kCIInputRadiusKey: blurRadius
            ])
            .cropped(to: extent)
        return ciContext.createCGImage(filtered, from: extent)
    }

    /// Converts freehand stroke centerline points into a closed filled `CGPath` matching rounded stroke geometry.
    static func strokePath(for points: [CGPoint], lineWidth: CGFloat) -> CGPath {
        guard let first = points.first else { return CGMutablePath() }
        let centerline = CGMutablePath()
        centerline.move(to: first)
        if points.count == 1 {
            centerline.addLine(to: CGPoint(x: first.x + 0.5, y: first.y + 0.5))
        } else {
            for point in points.dropFirst() {
                centerline.addLine(to: point)
            }
        }
        return centerline.copy(
            strokingWithWidth: max(1, lineWidth),
            lineCap: .round,
            lineJoin: .round,
            miterLimit: 4
        )
    }
}
