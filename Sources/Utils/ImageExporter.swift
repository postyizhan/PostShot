// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import CoreGraphics
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// Exports a stitched `CGImage` (the output of `StitchEngine`) to encoded image `Data`,
/// and writes that data to a temporary file for sharing.
///
/// The SwiftUI share sheet is built in the UI layer; this type only provides the
/// `Data`/`URL` plumbing it consumes.
enum ImageExporter {

    /// Supported export formats.
    enum ImageFormat {
        case png
        case jpeg(quality: CGFloat)
        /// HEIC via ImageIO; throws `encodingFailed` when the HEIC encoder is unavailable.
        case heic(quality: CGFloat)
        /// Seamless PDF document sized to A4 width (595 pt), paginated at 14,400 pt max height.
        case pdf

        /// Human-readable file extension for this format.
        var fileExtension: String {
            switch self {
            case .png:  return "png"
            case .jpeg: return "jpg"
            case .heic: return "heic"
            case .pdf:  return "pdf"
            }
        }
    }

    enum ImageExporterError: LocalizedError {
        /// The `CGImage` could not be encoded into the requested format.
        case encodingFailed
        /// The encoded data could not be written to a temporary file.
        case fileWriteFailed(Error)

        var errorDescription: String? {
            switch self {
            case .encodingFailed:
                return "图像编码失败，请重试。"
            case .fileWriteFailed:
                return "无法写入临时导出文件，请检查存储空间。"
            }
        }
    }

    /// Encodes `image` into `Data` using the requested `format`.
    ///
    /// Throws `ImageExporterError.encodingFailed` when the underlying encoder returns nil
    /// (e.g. an unsupported pixel layout or unavailable codec such as HEIC on simulators).
    static func export(_ image: CGImage, as format: ImageFormat) throws -> Data {
        switch format {
        case .png:               return try exportPNG(image)
        case .jpeg(let quality): return try exportJPEG(image, quality: quality)
        case .heic(let quality): return try exportHEIC(image, quality: quality)
        case .pdf:               return try exportPDF(image)
        }
    }

    /// Downscales `image` so its longest edge does not exceed `targetMax` pixels.
    static func makePreviewThumbnail(for image: CGImage, targetMax: Int = 240) -> UIImage {
        let maxEdge = max(image.width, image.height)
        guard maxEdge > targetMax else { return UIImage(cgImage: image) }
        let ratio = CGFloat(targetMax) / CGFloat(maxEdge)
        let w = max(1, Int((CGFloat(image.width) * ratio).rounded()))
        let h = max(1, Int((CGFloat(image.height) * ratio).rounded()))
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return UIImage(cgImage: image) }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage().map(UIImage.init(cgImage:)) ?? UIImage(cgImage: image)
    }

    /// Writes `data` to a uniquely named file in the system temporary directory and
    /// returns its URL. `fileExtension` is sanitized to ASCII alphanumerics (fallback `"bin"`).
    static func writeTemporaryFile(_ data: Data, fileExtension: String) throws -> URL {
        let sanitized = String(fileExtension.unicodeScalars.filter { scalar in
            let v = scalar.value
            return (48...57).contains(v) || (65...90).contains(v) || (97...122).contains(v)
        })
        let ext = sanitized.isEmpty ? "bin" : sanitized
        let fileName = "PostShot-\(UUID().uuidString).\(ext)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw ImageExporterError.fileWriteFailed(error)
        }
        return url
    }

    // MARK: - Private encoders

    private static func exportPNG(_ image: CGImage) throws -> Data {
        guard let data = UIImage(cgImage: image).pngData() else {
            throw ImageExporterError.encodingFailed
        }
        return data
    }

    private static func exportJPEG(_ image: CGImage, quality: CGFloat) throws -> Data {
        let clamped = max(0, min(quality, 1))
        let flattened = try flattenOverWhiteIfNeeded(image)
        guard let data = UIImage(cgImage: flattened).jpegData(compressionQuality: clamped) else {
            throw ImageExporterError.encodingFailed
        }
        return data
    }

    private static func flattenOverWhiteIfNeeded(_ image: CGImage) throws -> CGImage {
        let info = image.alphaInfo
        guard info != .none, info != .noneSkipFirst, info != .noneSkipLast else { return image }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw ImageExporterError.encodingFailed
        }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        guard let flattened = ctx.makeImage() else {
            throw ImageExporterError.encodingFailed
        }
        return flattened
    }

    private static func exportHEIC(_ image: CGImage, quality: CGFloat) throws -> Data {
        let mutable = NSMutableData()
        let utType: CFString = UTType.heic.identifier as CFString
        guard let dest = CGImageDestinationCreateWithData(mutable, utType, 1, nil) else {
            throw ImageExporterError.encodingFailed
        }
        let clamped = max(0.0, min(Double(quality), 1.0))
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: clamped]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ImageExporterError.encodingFailed
        }
        return mutable as Data
    }

    private static func exportPDF(_ image: CGImage) throws -> Data {
        guard image.width > 0, image.height > 0 else {
            throw ImageExporterError.encodingFailed
        }
        let pageWidth: CGFloat = 595.0
        let maxPageHeight: CGFloat = 14_400.0
        let totalHeight = pageWidth * CGFloat(image.height) / CGFloat(image.width)
        guard totalHeight > 0 else { throw ImageExporterError.encodingFailed }

        let scaleY = CGFloat(image.height) / totalHeight
        let initialBounds = CGRect(x: 0, y: 0, width: pageWidth, height: min(totalHeight, maxPageHeight))
        let renderer = UIGraphicsPDFRenderer(bounds: initialBounds)
        var sliceFailed = false
        let data = renderer.pdfData { ctx in
            var yOffset: CGFloat = 0
            while yOffset + 0.5 < totalHeight {
                let pageHeight = min(maxPageHeight, totalHeight - yOffset)
                let ok = drawPDFPage(
                    image: image,
                    pageWidth: pageWidth,
                    pageHeight: pageHeight,
                    yOffset: yOffset,
                    scaleY: scaleY,
                    in: ctx
                )
                if !ok {
                    sliceFailed = true
                    return
                }
                yOffset += maxPageHeight
            }
        }
        guard !sliceFailed else { throw ImageExporterError.encodingFailed }
        return data
    }

    private static func drawPDFPage(
        image: CGImage,
        pageWidth: CGFloat,
        pageHeight: CGFloat,
        yOffset: CGFloat,
        scaleY: CGFloat,
        in ctx: UIGraphicsPDFRendererContext
    ) -> Bool {
        let pixelY = max(0, min(image.height - 1, Int((yOffset * scaleY).rounded(.down))))
        let pixelEnd = max(pixelY + 1, min(image.height, Int(((yOffset + pageHeight) * scaleY).rounded(.up))))
        let sliceRect = CGRect(x: 0, y: pixelY, width: image.width, height: pixelEnd - pixelY)
        guard let slice = image.cropping(to: sliceRect) else { return false }

        let pageBounds = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        let drawTop = CGFloat(pixelY) / scaleY - yOffset
        let drawHeight = CGFloat(pixelEnd - pixelY) / scaleY
        autoreleasepool {
            ctx.beginPage(withBounds: pageBounds, pageInfo: [:])
            let cgCtx = ctx.cgContext
            cgCtx.saveGState()
            cgCtx.setFillColor(UIColor.white.cgColor)
            cgCtx.fill(pageBounds)
            cgCtx.clip(to: pageBounds)
            UIImage(cgImage: slice).draw(in: CGRect(x: 0, y: drawTop, width: pageWidth, height: drawHeight))
            cgCtx.restoreGState()
        }
        return true
    }
}
