// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

/// Thin Broadcast Extension wrapper forwarding to `BroadcastFrameEncoder` in `Shared/`.
enum FrameEncoder {

    /// Edge length of the square grayscale signature grid.
    static let signatureSize = BroadcastFrameEncoder.signatureSize

    /// Builds a downsampled grayscale signature (values 0...1, row-major) from a pixel buffer.
    static func signature(
        from pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation = .up
    ) -> [Float]? {
        BroadcastFrameEncoder.signature(from: pixelBuffer, orientation: orientation)
    }

    /// Encodes a pixel buffer as high-quality JPEG (`quality = 0.95`) for loopback streaming.
    static func encodedFrame(
        from pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation = .up,
        quality: CGFloat = 0.95
    ) -> Data? {
        BroadcastFrameEncoder.encodedFrame(
            from: pixelBuffer,
            orientation: orientation,
            quality: quality
        )
    }

    /// Maps an optional `RPVideoSampleOrientationKey` raw value to `CGImagePropertyOrientation`.
    static func orientation(from rawValue: UInt32?) -> CGImagePropertyOrientation {
        BroadcastFrameEncoder.orientation(from: rawValue)
    }
}
