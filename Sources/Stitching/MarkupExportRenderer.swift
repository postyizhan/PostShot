// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation
import SwiftUI
import UIKit

/// Renders non-destructive markup strokes, text stickers, and beautify styling onto a `CGImage`.
enum MarkupExportRenderer {

    enum RenderError: LocalizedError {
        case canvasTooLarge
        case contextCreationFailed

        var errorDescription: String? {
            switch self {
            case .canvasTooLarge:
                return "导出图像尺寸过大，超出渲染内存上限。"
            case .contextCreationFailed:
                return "无法创建图像渲染上下文，请重试。"
            }
        }
    }

    private static let maxBitmapBytes: Int64 = 256 * 1024 * 1024

    /// Returns `true` when any annotation or beautify option would alter the base image.
    static func needsRendering(for markup: EditorMarkupState) -> Bool {
        markup.hasActiveAnnotations
            || markup.beautifyCornerRadius > 0
            || markup.beautifyShadow
            || markup.beautifyFrame
    }

    /// Resolves the padded backdrop color behind shadowed cards, adapting to dark screenshots when `.auto`.
    static func resolvedShadowBackground(
        for baseImage: CGImage,
        preference: EditorMarkupState.BeautifyBackground
    ) -> UIColor {
        switch preference {
        case .light: return .white
        case .dark: return UIColor(white: 0.11, alpha: 1)
        case .auto:
            return cornerAverageLuminance(for: baseImage) < 0.22
                ? UIColor(white: 0.11, alpha: 1)
                : .white
        }
    }

    /// Renders `markup` onto `baseImage`, returning `baseImage` unchanged on fast-path or render failure.
    static func render(baseImage: CGImage, markup: EditorMarkupState) -> CGImage {
        (try? renderOrThrow(baseImage: baseImage, markup: markup)) ?? baseImage
    }

    /// Renders `markup` onto `baseImage`, throwing `RenderError` if canvas allocation or context creation fails.
    static func renderOrThrow(baseImage: CGImage, markup: EditorMarkupState) throws -> CGImage {
        guard needsRendering(for: markup) else { return baseImage }

        let baseW = baseImage.width, baseH = baseImage.height
        guard baseW > 0, baseH > 0 else { throw RenderError.contextCreationFailed }

        let scale = CGFloat(baseW) / EditorMarkupState.referenceWidth
        let pad = markup.beautifyShadow ? max(24, Int((CGFloat(baseW) * 0.04).rounded())) : 0
        let canvasW = baseW + pad * 2, canvasH = baseH + pad * 2
        let (byteCount, overflow) = Int64(canvasW).multipliedReportingOverflow(by: Int64(canvasH) * 4)
        guard canvasW > 0, canvasH > 0, !overflow, byteCount > 0, byteCount <= maxBitmapBytes else {
            throw RenderError.canvasTooLarge
        }
        guard let ctx = makeContext(width: canvasW, height: canvasH) else { throw RenderError.contextCreationFailed }

        let shadowBg = markup.beautifyShadow
            ? resolvedShadowBackground(for: baseImage, preference: markup.beautifyBackground)
            : .white
        let isDarkBg = markup.beautifyShadow && isDarkColor(shadowBg)
        if markup.beautifyShadow {
            ctx.setFillColor(shadowBg.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))
        }
        ctx.translateBy(x: 0, y: CGFloat(canvasH)); ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        let imageRect = CGRect(x: CGFloat(pad), y: CGFloat(pad), width: CGFloat(baseW), height: CGFloat(baseH))
        let radius = EditorMarkupState.scaledCornerRadius(markup.beautifyCornerRadius, for: imageRect.size)
        let roundedPath = UIBezierPath(roundedRect: imageRect, cornerRadius: radius).cgPath
        let redactLayers = makeRedactLayers(from: baseImage, markup: markup)

        drawShadowIfNeeded(markup, roundedPath: roundedPath, scale: scale, backgroundColor: shadowBg, isDarkBackground: isDarkBg, in: ctx)
        ctx.saveGState(); ctx.addPath(roundedPath); ctx.clip()
        UIImage(cgImage: baseImage).draw(in: imageRect)
        drawRedactions(markup, layers: redactLayers, in: imageRect, scale: scale, ctx: ctx)
        for stroke in markup.strokes where stroke.redactStyle == nil {
            drawStroke(stroke, in: imageRect, scale: scale, ctx: ctx)
        }
        for sticker in markup.stickers { drawSticker(sticker, in: imageRect, scale: scale) }
        ctx.restoreGState()

        drawFrameIfNeeded(markup, roundedPath: roundedPath, scale: scale, isDarkBackground: isDarkBg, in: ctx)
        guard let output = ctx.makeImage() else { throw RenderError.contextCreationFailed }
        return output
    }
}

// MARK: - Context & Beautify Helpers

private extension MarkupExportRenderer {

    static func cornerAverageLuminance(for image: CGImage) -> Double {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return 1.0 }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 255, count: 4 * 4)
        let points = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]
        let ok = pixels.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress, width: 4, height: 1,
                bitsPerComponent: 8, bytesPerRow: 16,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 1))
            for (idx, pt) in points.enumerated() {
                if let patch = image.cropping(to: CGRect(x: pt.0, y: pt.1, width: 1, height: 1)) {
                    ctx.draw(patch, in: CGRect(x: idx, y: 0, width: 1, height: 1))
                }
            }
            return true
        }
        guard ok else { return 1.0 }
        var sum = 0.0
        for idx in 0..<4 {
            let base = idx * 4
            let r = Double(pixels[base]), g = Double(pixels[base + 1]), b = Double(pixels[base + 2])
            sum += (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0
        }
        return sum / 4.0
    }

    static func isDarkColor(_ color: UIColor) -> Bool {
        var white: CGFloat = 1
        var red: CGFloat = 1, green: CGFloat = 1, blue: CGFloat = 1, alpha: CGFloat = 1
        if color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            return (0.2126 * red + 0.7152 * green + 0.0722 * blue) < 0.22
        }
        if color.getWhite(&white, alpha: &alpha) {
            return white < 0.22
        }
        return false
    }

    static func makeContext(width: Int, height: Int) -> CGContext? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    static func drawShadowIfNeeded(
        _ markup: EditorMarkupState,
        roundedPath: CGPath,
        scale: CGFloat,
        backgroundColor: UIColor,
        isDarkBackground: Bool,
        in ctx: CGContext
    ) {
        guard markup.beautifyShadow else { return }
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -6 * scale),
            blur: 18 * scale,
            color: UIColor.black.withAlphaComponent(isDarkBackground ? 0.42 : 0.14).cgColor
        )
        ctx.setFillColor(backgroundColor.cgColor)
        ctx.addPath(roundedPath)
        ctx.fillPath()
        ctx.restoreGState()
    }

    static func drawFrameIfNeeded(
        _ markup: EditorMarkupState,
        roundedPath: CGPath,
        scale: CGFloat,
        isDarkBackground: Bool,
        in ctx: CGContext
    ) {
        guard markup.beautifyFrame else { return }
        ctx.saveGState()
        ctx.addPath(roundedPath)
        let strokeColor = isDarkBackground
            ? UIColor.white.withAlphaComponent(0.22)
            : UIColor.black.withAlphaComponent(0.18)
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(max(2, 2 * scale))
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// MARK: - Redact, Stroke & Sticker Drawing

private extension MarkupExportRenderer {

    struct RedactLayers {
        let mosaicImage: UIImage?
        let blurImage: UIImage?
    }

    static func makeRedactLayers(from baseImage: CGImage, markup: EditorMarkupState) -> RedactLayers {
        let hasEnabledAuto = markup.autoRedactRegions.contains(where: \.isEnabled)
        let needsMosaic = (hasEnabledAuto && markup.autoRedactStyle == .mosaic)
            || markup.strokes.contains { $0.redactStyle == .mosaic }
        let needsBlur = (hasEnabledAuto && markup.autoRedactStyle == .blur)
            || markup.strokes.contains { $0.redactStyle == .blur }
        return RedactLayers(
            mosaicImage: needsMosaic ? RedactImageProcessor.makePixelatedImage(from: baseImage).map(UIImage.init(cgImage:)) : nil,
            blurImage: needsBlur ? RedactImageProcessor.makeBlurredImage(from: baseImage).map(UIImage.init(cgImage:)) : nil
        )
    }

    static func drawRedactions(
        _ markup: EditorMarkupState,
        layers: RedactLayers,
        in imageRect: CGRect,
        scale: CGFloat,
        ctx: CGContext
    ) {
        for region in markup.autoRedactRegions where region.isEnabled {
            let r = region.normalizedRect
            let rect = CGRect(
                x: imageRect.minX + r.minX * imageRect.width,
                y: imageRect.minY + r.minY * imageRect.height,
                width: max(2, r.width * imageRect.width),
                height: max(2, r.height * imageRect.height)
            )
            let corner = max(3 * scale, min(rect.width, rect.height) * 0.14)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: corner).cgPath
            drawRedactedPath(path, style: markup.autoRedactStyle, layers: layers, in: imageRect, ctx: ctx)
        }
        for stroke in markup.strokes {
            guard let redactStyle = stroke.redactStyle, !stroke.points.isEmpty else { continue }
            let pts = stroke.points.map {
                CGPoint(x: imageRect.minX + $0.x * imageRect.width, y: imageRect.minY + $0.y * imageRect.height)
            }
            let lineWidth = max(1.5, stroke.lineWidthFraction * max(1, imageRect.width))
            let path = RedactImageProcessor.strokePath(for: pts, lineWidth: lineWidth)
            drawRedactedPath(path, style: redactStyle, layers: layers, in: imageRect, ctx: ctx)
        }
    }

    static func drawRedactedPath(
        _ path: CGPath,
        style: ManualRedactStyle,
        layers: RedactLayers,
        in imageRect: CGRect,
        ctx: CGContext
    ) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        switch style {
        case .mosaic:
            if let mosaicImage = layers.mosaicImage { mosaicImage.draw(in: imageRect) }
            else { UIColor(white: 0.10, alpha: 1).setFill(); ctx.fill(imageRect) }
        case .blur:
            if let blurImage = layers.blurImage { blurImage.draw(in: imageRect) }
            else { UIColor(white: 0.10, alpha: 1).setFill(); ctx.fill(imageRect) }
        case .solid:
            UIColor(white: 0.10, alpha: 1).setFill()
            ctx.fill(imageRect)
        }
        ctx.restoreGState()
    }

    static func drawStroke(_ stroke: MarkupStroke, in imageRect: CGRect, scale: CGFloat, ctx: CGContext) {
        let pts = stroke.points.map {
            CGPoint(x: imageRect.minX + $0.x * imageRect.width, y: imageRect.minY + $0.y * imageRect.height)
        }
        guard !pts.isEmpty else { return }

        let lineWidth = max(1.5, stroke.lineWidthFraction * max(1, imageRect.width))
        let color = UIColor(stroke.color.opacity(stroke.opacity)).cgColor

        switch stroke.brushStyle {
        case .pen, .highlighter:
            drawFreehand(pts, lineWidth: lineWidth, color: color, in: ctx)
        case .arrow:
            drawArrow(pts, lineWidth: lineWidth, color: color, in: ctx)
        case .rect:
            drawRectStroke(pts, lineWidth: lineWidth, scale: scale, color: color, in: ctx)
        }
    }

    static func drawFreehand(_ points: [CGPoint], lineWidth: CGFloat, color: CGColor, in ctx: CGContext) {
        guard let first = points.first else { return }
        let path = CGMutablePath()
        path.move(to: first)
        if points.count == 1 {
            path.addLine(to: CGPoint(x: first.x + 0.5, y: first.y + 0.5))
        } else {
            for point in points.dropFirst() { path.addLine(to: point) }
        }
        strokePath(path, lineWidth: lineWidth, color: color, in: ctx)
    }

    static func drawArrow(_ points: [CGPoint], lineWidth: CGFloat, color: CGColor, in ctx: CGContext) {
        guard let start = points.first else { return }
        let end = points.last ?? start
        let path = CGMutablePath()
        path.move(to: start)
        path.addLine(to: end)

        let angle = atan2(end.y - start.y, end.x - start.x)
        let head = max(12, lineWidth * 3)
        let spread: CGFloat = .pi / 6
        path.move(to: CGPoint(x: end.x - head * cos(angle - spread), y: end.y - head * sin(angle - spread)))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: end.x - head * cos(angle + spread), y: end.y - head * sin(angle + spread)))
        strokePath(path, lineWidth: lineWidth, color: color, in: ctx)
    }

    static func drawRectStroke(
        _ points: [CGPoint],
        lineWidth: CGFloat,
        scale: CGFloat,
        color: CGColor,
        in ctx: CGContext
    ) {
        guard let start = points.first else { return }
        let end = points.last ?? start
        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: max(2, abs(end.x - start.x)),
            height: max(2, abs(end.y - start.y))
        )
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 4 * scale).cgPath
        strokePath(path, lineWidth: lineWidth, color: color, in: ctx)
    }

    static func strokePath(_ path: CGPath, lineWidth: CGFloat, color: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func drawSticker(_ sticker: TextSticker, in imageRect: CGRect, scale: CGFloat) {
        let center = CGPoint(
            x: imageRect.minX + sticker.position.x * imageRect.width,
            y: imageRect.minY + sticker.position.y * imageRect.height
        )
        let fontSize = max(11, sticker.fontSizeFraction * imageRect.width)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor(sticker.color)
        ]
        let nsText = sticker.text as NSString
        let maxSize = CGSize(width: max(1, imageRect.width * 0.92), height: .greatestFiniteMagnitude)
        let measured = nsText.boundingRect(
            with: maxSize,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs,
            context: nil
        ).integral
        let textRect = CGRect(
            x: center.x - measured.width / 2,
            y: center.y - measured.height / 2,
            width: measured.width,
            height: measured.height
        )
        if sticker.hasBackground {
            let pillRect = textRect.insetBy(dx: -12 * scale, dy: -7 * scale)
            let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: 10 * scale)
            UIColor.black.withAlphaComponent(0.68).setFill()
            pillPath.fill()
            UIColor.white.withAlphaComponent(0.2).setStroke()
            pillPath.lineWidth = max(1, scale)
            pillPath.stroke()
        }
        nsText.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs, context: nil)
    }
}
