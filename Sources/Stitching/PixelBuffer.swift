// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation

/// Downsampled grayscale row-feature buffer for a single image.
///
/// Each image row is reduced to `sampleWidth` horizontal-edge samples.
/// Comparing these row signatures is fast and suppresses fixed chat wallpapers during vertical scroll.
struct PixelBuffer {

    /// Number of horizontal samples per row.
    static let sampleWidth = 64

    /// Row-major grayscale samples, `height` rows of `sampleWidth` values each, normalized 0...1.
    let rows: [Float]
    let height: Int
    let width: Int

    /// Per-row mean feature value, length == height. Used by the 1D coarse search.
    let rowMeans: [Float]

    init(rows: [Float], height: Int, width: Int) {
        self.rows = rows
        self.height = height
        self.width = width
        guard width > 0, height > 0, width <= Int.max / height,
              rows.count == width * height else {
            self.rowMeans = []
            return
        }
        var means = [Float](repeating: 0, count: height)
        let w = Float(width)
        for y in 0..<height {
            var sum: Float = 0
            let base = y * width
            for x in 0..<width { sum += rows[base + x] }
            means[y] = sum / w
        }
        self.rowMeans = means
    }

    var isStructurallyValid: Bool {
        width > 0 && height > 0 && width <= Int.max / height &&
            rows.count == width * height && rowMeans.count == height
    }

    /// Returns the contiguous grayscale samples for row `y` (length == width).
    func row(_ y: Int) -> ArraySlice<Float> {
        guard isStructurallyValid, y >= 0, y < height else { return [] }
        let base = y * width
        return rows[base..<(base + width)]
    }
}

extension PixelBuffer {

    /// Renders `image` horizontally downsampled to `sampleWidth` raw 8-bit grayscale bytes
    /// in top-down display order.
    static func renderGrayscaleBytes(_ image: CGImage, sampleWidth: Int = PixelBuffer.sampleWidth) -> [UInt8]? {
        let height = image.height
        guard height > 0, sampleWidth > 0, sampleWidth <= Int.max / height else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceGray()
        var pixels = [UInt8](repeating: 0, count: sampleWidth * height)
        let success: Bool = pixels.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: sampleWidth,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: sampleWidth,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: sampleWidth, height: height))
            return true
        }
        return success ? pixels : nil
    }

    /// Builds a `PixelBuffer` from a `CGImage`, downsampling each row to `sampleWidth` samples.
    ///
    /// Draws the image into a `sampleWidth`-wide grayscale context (Core Graphics handles the
    /// horizontal averaging) at full vertical resolution, then reads back luminance.
    static func from(_ image: CGImage, sampleWidth: Int = PixelBuffer.sampleWidth) -> PixelBuffer? {
        let height = image.height
        guard let pixels = renderGrayscaleBytes(image, sampleWidth: sampleWidth) else { return nil }

        // A bitmap context stores its first memory row as the TOP of the image, so reading
        // rows in memory order already yields top-down display order — no flip needed.
        // (The detector compares A's last rows against B's first rows, which only aligns
        // when rows are top-down.)
        //
        // Use horizontal edge energy instead of raw luminance. Chat screenshots often contain
        // a large fixed wallpaper/background layer; raw luminance lets that layer dominate NCC
        // and creates a false near-full-height match. Horizontal edges retain text/bubble borders
        // while strongly reducing smooth wallpaper gradients. The first sample in each row is
        // kept at zero so every row remains a fixed-width comparable vector.
        var rows = [Float](repeating: 0, count: sampleWidth * height)
        for y in 0..<height {
            let base = y * sampleWidth
            for x in 1..<sampleWidth {
                let current = Float(pixels[base + x])
                let previous = Float(pixels[base + x - 1])
                rows[base + x] = abs(current - previous) / 255.0
            }
        }
        return PixelBuffer(rows: rows, height: height, width: sampleWidth)
    }
}
