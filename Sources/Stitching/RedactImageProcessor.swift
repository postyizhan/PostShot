// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import CoreImage
import Foundation
import os

/// Lazily computed pixelated and Gaussian-blurred image layers for non-destructive redaction rendering.
struct RedactedLayerCache: Sendable {
    private let storage: LazyLayerBox

    var pixelated: CGImage? { storage.pixelated() }
    var blurred: CGImage? { storage.blurred() }

    init(baseImage: CGImage) {
        self.storage = LazyLayerBox(baseImage: baseImage)
    }
}

private final class LazyLayerBox: Sendable {
    private struct State: @unchecked Sendable {
        var pixelatedLoaded = false
        var pixelated: CGImage?
        var blurredLoaded = false
        var blurred: CGImage?
    }

    private let baseImage: CGImage
    private let lock = OSAllocatedUnfairLock(initialState: State())

    init(baseImage: CGImage) {
        self.baseImage = baseImage
    }

    func pixelated() -> CGImage? {
        let existing: (loaded: Bool, image: CGImage?) = lock.withLock {
            ($0.pixelatedLoaded, $0.pixelated)
        }
        if existing.loaded { return existing.image }
        let computed = RedactImageProcessor.makePixelatedImage(from: baseImage)
        lock.withLock {
            $0.pixelated = computed
            $0.pixelatedLoaded = true
        }
        return computed
    }

    func blurred() -> CGImage? {
        let existing: (loaded: Bool, image: CGImage?) = lock.withLock {
            ($0.blurredLoaded, $0.blurred)
        }
        if existing.loaded { return existing.image }
        let computed = RedactImageProcessor.makeBlurredImage(from: baseImage)
        lock.withLock {
            $0.blurred = computed
            $0.blurredLoaded = true
        }
        return computed
    }
}

/// CoreImage-backed true pixelation mosaic, Gaussian blur, and stroke clip path builder.
enum RedactImageProcessor {

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Generates a true pixelated mosaic `CGImage` using `CIPixellate`, tiled safely for tall images.
    static func makePixelatedImage(from baseImage: CGImage, blockScale: CGFloat? = nil) -> CGImage? {
        let fullRect = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        return makePixelatedPatch(from: baseImage, rect: fullRect, blockScale: blockScale)?.image
    }

    /// Generates a true Gaussian-blurred `CGImage` clamped to extent, tiled safely for tall images.
    static func makeBlurredImage(from baseImage: CGImage, radius: CGFloat? = nil) -> CGImage? {
        let fullRect = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        return makeBlurredPatch(from: baseImage, rect: fullRect, radius: radius)?.image
    }

    /// Renders a local pixelated patch for `rect` (top-down pixel coords of `baseImage`).
    /// Blocks are aligned to the full image origin so adjacent patches join seamlessly.
    static func makePixelatedPatch(
        from baseImage: CGImage,
        rect: CGRect,
        blockScale: CGFloat? = nil
    ) -> (image: CGImage, rect: CGRect)? {
        guard baseImage.width > 0, baseImage.height > 0 else { return nil }
        let scale = max(2, blockScale ?? max(8, CGFloat(baseImage.width) * 0.024))
        let imageBounds = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        let target = rect.intersection(imageBounds).integral
        guard !target.isNull, target.width > 0, target.height > 0 else { return nil }
        let pad = ceil(scale)
        let fullH = CGFloat(baseImage.height)
        return renderTiledPatch(
            from: baseImage,
            target: target,
            padding: pad
        ) { input, paddedRect in
            let centerX = -paddedRect.minX
            let centerY = -(fullH - paddedRect.maxY)
            return input
                .clampedToExtent()
                .applyingFilter("CIPixellate", parameters: [
                    kCIInputScaleKey: scale,
                    kCIInputCenterKey: CIVector(x: centerX, y: centerY)
                ])
        }
    }

    /// Renders a local Gaussian-blurred patch for `rect` (top-down pixel coords of `baseImage`).
    static func makeBlurredPatch(
        from baseImage: CGImage,
        rect: CGRect,
        radius: CGFloat? = nil
    ) -> (image: CGImage, rect: CGRect)? {
        guard baseImage.width > 0, baseImage.height > 0 else { return nil }
        let blurRadius = max(1, radius ?? max(10, CGFloat(baseImage.width) * 0.025))
        let imageBounds = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        let target = rect.intersection(imageBounds).integral
        guard !target.isNull, target.width > 0, target.height > 0 else { return nil }
        let pad = ceil(blurRadius * 3)
        return renderTiledPatch(
            from: baseImage,
            target: target,
            padding: pad
        ) { input, _ in
            input
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [
                    kCIInputRadiusKey: blurRadius
                ])
        }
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

    // MARK: - Strip-safe tiling

    private static func renderTiledPatch(
        from baseImage: CGImage,
        target: CGRect,
        padding: CGFloat,
        filter: (CIImage, CGRect) -> CIImage
    ) -> (image: CGImage, rect: CGRect)? {
        let maxTile = min(4096, max(512, Int(ciContext.outputImageMaximumSize().height)))
        let targetW = Int(target.width)
        let targetH = Int(target.height)
        guard targetW > 0, targetH > 0 else { return nil }

        if targetH <= maxTile {
            guard let single = renderStrip(
                from: baseImage,
                stripRect: target,
                padding: padding,
                filter: filter
            ) else { return nil }
            return (single, target)
        }

        let (bytes, overflow) = Int64(targetW).multipliedReportingOverflow(by: Int64(targetH) * 4)
        guard !overflow, bytes > 0 else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let startY = Int(target.minY)
        let endY = Int(target.maxY)
        var y = startY
        while y < endY {
            let stripH = min(maxTile, endY - y)
            let stripRect = CGRect(x: target.minX, y: CGFloat(y), width: target.width, height: CGFloat(stripH))
            let rendered = autoreleasepool { () -> CGImage? in
                renderStrip(from: baseImage, stripRect: stripRect, padding: padding, filter: filter)
            }
            guard let stripImage = rendered else { return nil }
            let destY = target.maxY - stripRect.maxY
            ctx.draw(stripImage, in: CGRect(x: 0, y: destY, width: stripRect.width, height: stripRect.height))
            y += stripH
        }
        guard let output = ctx.makeImage() else { return nil }
        return (output, target)
    }

    private static func renderStrip(
        from baseImage: CGImage,
        stripRect: CGRect,
        padding: CGFloat,
        filter: (CIImage, CGRect) -> CIImage
    ) -> CGImage? {
        let imageBounds = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        let paddedRect = stripRect.insetBy(dx: -padding, dy: -padding).intersection(imageBounds).integral
        guard !paddedRect.isNull, paddedRect.width > 0, paddedRect.height > 0,
              let cropped = baseImage.cropping(to: paddedRect) else { return nil }
        let input = CIImage(cgImage: cropped)
        let innerExtent = CGRect(
            x: stripRect.minX - paddedRect.minX,
            y: paddedRect.maxY - stripRect.maxY,
            width: stripRect.width,
            height: stripRect.height
        )
        let filtered = filter(input, paddedRect).cropped(to: innerExtent)
        return ciContext.createCGImage(filtered, from: innerExtent)
    }
}
