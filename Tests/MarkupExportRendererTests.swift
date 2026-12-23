// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import SwiftUI
import XCTest
@testable import PostShot

/// Validates `MarkupExportRenderer` fast-path, strokes, text stickers, corner clipping, and shadow padding.
final class MarkupExportRendererTests: XCTestCase {

    // MARK: - Synthetic Helpers

    private func makeSolidImage(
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

    private func makeTopBottomBandedImage(width: Int, height: Int) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let isTop = y < height / 2
            for x in 0..<width {
                let idx = (y * width + x) * 4
                pixels[idx] = isTop ? 255 : 0
                pixels[idx + 1] = 0
                pixels[idx + 2] = isTop ? 0 : 255
                pixels[idx + 3] = 255
            }
        }
        return makeRGBAImage(pixels: &pixels, width: width, height: height)
    }

    private func makeTexturedBandedImage(width: Int, height: Int, stripeWidth: Int = 2) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let isTop = y < height / 2
            for x in 0..<width {
                let isBright = ((x / stripeWidth) % 2) == 0
                let idx = (y * width + x) * 4
                pixels[idx] = isTop ? (isBright ? 255 : 0) : 0
                pixels[idx + 1] = 0
                pixels[idx + 2] = isTop ? 0 : (isBright ? 255 : 0)
                pixels[idx + 3] = 255
            }
        }
        return makeRGBAImage(pixels: &pixels, width: width, height: height)
    }

    private func makeRGBAImage(pixels: inout [UInt8], width: Int, height: Int) -> CGImage {
        pixels.withUnsafeMutableBytes { ptr in
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            return ctx.makeImage()!
        }
    }

    private func pixelRGBA(_ image: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        pixels.withUnsafeMutableBytes { ptr in
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(
                data: ptr.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        let idx = (y * image.width + x) * 4
        return (pixels[idx], pixels[idx + 1], pixels[idx + 2], pixels[idx + 3])
    }

    private func plainMarkupState() -> EditorMarkupState {
        var markup = EditorMarkupState()
        markup.beautifyCornerRadius = 0
        markup.beautifyShadow = false
        markup.beautifyFrame = false
        return markup
    }

    // MARK: - Tests

    func testFastPathReturnsUnchangedImageWhenNothingEnabled() throws {
        let base = makeSolidImage(width: 360, height: 480, r: 20, g: 120, b: 220)
        let markup = plainMarkupState()

        XCTAssertFalse(MarkupExportRenderer.needsRendering(for: markup))
        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        XCTAssertEqual(output.width, base.width)
        XCTAssertEqual(output.height, base.height)
        XCTAssertTrue(output === base)
    }

    func testOrientationPreservedInTopDownRender() throws {
        let base = makeTopBottomBandedImage(width: 360, height: 400)
        var markup = plainMarkupState()
        markup.beautifyFrame = true

        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        let topPixel = pixelRGBA(output, x: 180, y: 80)
        let bottomPixel = pixelRGBA(output, x: 180, y: 320)

        XCTAssertGreaterThan(topPixel.r, 240)
        XCTAssertLessThan(topPixel.b, 15)
        XCTAssertLessThan(bottomPixel.r, 15)
        XCTAssertGreaterThan(bottomPixel.b, 240)
    }

    func testRedPenStrokeMutatesPixelsAlongStrokePath() throws {
        let base = makeSolidImage(width: 360, height: 480)
        var markup = plainMarkupState()
        markup.appendStroke(MarkupStroke(
            points: [CGPoint(x: 0.2, y: 0.5), CGPoint(x: 0.8, y: 0.5)],
            color: .red,
            lineWidthFraction: 10.0 / 360.0,
            opacity: 1.0,
            brushStyle: .pen
        ))

        XCTAssertTrue(MarkupExportRenderer.needsRendering(for: markup))
        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        XCTAssertEqual(output.width, 360)
        XCTAssertEqual(output.height, 480)

        let onStroke = pixelRGBA(output, x: 180, y: 240)
        XCTAssertGreaterThan(onStroke.r, 200)
        XCTAssertLessThan(onStroke.g, 80)
        XCTAssertLessThan(onStroke.b, 80)

        let offStroke = pixelRGBA(output, x: 180, y: 40)
        XCTAssertEqual(offStroke.r, 255)
        XCTAssertEqual(offStroke.g, 255)
        XCTAssertEqual(offStroke.b, 255)
    }

    func testArrowRectAndSolidRedactStrokesRenderExpectedPixels() throws {
        let base = makeSolidImage(width: 360, height: 480)
        var markup = plainMarkupState()
        markup.appendStroke(MarkupStroke(
            points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.2)],
            color: .blue,
            lineWidthFraction: 8.0 / 360.0,
            opacity: 1.0,
            brushStyle: .arrow
        ))
        markup.appendStroke(MarkupStroke(
            points: [CGPoint(x: 0.3, y: 0.4), CGPoint(x: 0.7, y: 0.6)],
            color: .green,
            lineWidthFraction: 8.0 / 360.0,
            opacity: 1.0,
            brushStyle: .rect
        ))
        markup.appendStroke(MarkupStroke(
            points: [CGPoint(x: 0.5, y: 0.8)],
            color: Color(white: 0.10),
            lineWidthFraction: 22.0 / 360.0,
            opacity: 1.0,
            brushStyle: .pen,
            redactStyle: .solid
        ))

        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        let arrowPixel = pixelRGBA(output, x: 180, y: 96)
        XCTAssertGreaterThan(arrowPixel.b, 180)
        XCTAssertLessThan(arrowPixel.r, 80)

        let rectTopEdge = pixelRGBA(output, x: 180, y: 192)
        XCTAssertGreaterThan(rectTopEdge.g, 150)
        XCTAssertLessThan(rectTopEdge.r, 100)

        let solidPixel = pixelRGBA(output, x: 180, y: 384)
        XCTAssertLessThan(solidPixel.r, 40)
        XCTAssertLessThan(solidPixel.g, 40)
        XCTAssertLessThan(solidPixel.b, 40)
    }

    func testTrueMosaicBlurAndAutoRedactRegionsOnTexturedBase() throws {
        let base = makeTexturedBandedImage(width: 360, height: 480, stripeWidth: 2)
        var markup = plainMarkupState()

        // Top half (red stripes): manual mosaic stroke & enabled auto-redact region
        markup.appendStroke(MarkupStroke(
            points: [CGPoint(x: 0.2, y: 0.25), CGPoint(x: 0.4, y: 0.25)],
            color: Color(white: 0.10),
            lineWidthFraction: 24.0 / 360.0,
            opacity: 1.0,
            brushStyle: .pen,
            redactStyle: .mosaic
        ))
        // Bottom half (blue stripes): manual blur stroke
        markup.appendStroke(MarkupStroke(
            points: [CGPoint(x: 0.2, y: 0.75), CGPoint(x: 0.4, y: 0.75)],
            color: Color(white: 0.10),
            lineWidthFraction: 24.0 / 360.0,
            opacity: 1.0,
            brushStyle: .pen,
            redactStyle: .blur
        ))
        markup.autoRedactStyle = .mosaic
        markup.autoRedactRegions = [
            AutoRedactRegion(
                category: .phone,
                normalizedRect: CGRect(x: 0.65, y: 0.20, width: 0.20, height: 0.10),
                isEnabled: true,
                matchedText: "13812345678"
            ),
            AutoRedactRegion(
                category: .amount,
                normalizedRect: CGRect(x: 0.65, y: 0.70, width: 0.20, height: 0.10),
                isEnabled: false,
                matchedText: "¥99"
            )
        ]

        XCTAssertTrue(MarkupExportRenderer.needsRendering(for: markup))
        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)

        // Orientation preserved: top untouched area stays red-striped, bottom untouched area stays blue-striped.
        let topUntouched = pixelRGBA(output, x: 180, y: 40)
        XCTAssertGreaterThan(topUntouched.r, 230)
        XCTAssertLessThan(topUntouched.b, 20)

        let bottomUntouched = pixelRGBA(output, x: 268, y: 360) // inside disabled autoRedactRegion -> unchanged bright blue stripe
        XCTAssertGreaterThan(bottomUntouched.b, 230)
        XCTAssertLessThan(bottomUntouched.r, 20)
        let bottomUntouchedDark = pixelRGBA(output, x: 270, y: 360)
        XCTAssertLessThan(bottomUntouchedDark.b, 20)

        // Mosaic stroke & enabled auto-redact region in top half smooth red stripes into mid-red (and stay top-down).
        let mosaicStrokePixel = pixelRGBA(output, x: 108, y: 120)
        XCTAssertGreaterThan(mosaicStrokePixel.r, 40)
        XCTAssertLessThan(mosaicStrokePixel.r, 220)
        XCTAssertLessThan(mosaicStrokePixel.b, 20)

        let autoRedactBright = pixelRGBA(output, x: 268, y: 120)
        let autoRedactDark = pixelRGBA(output, x: 270, y: 120)
        XCTAssertGreaterThan(autoRedactBright.r, 40)
        XCTAssertLessThan(autoRedactBright.r, 220)
        XCTAssertGreaterThan(autoRedactDark.r, 40)
        XCTAssertLessThan(autoRedactDark.r, 220)
        XCTAssertLessThan(autoRedactBright.b, 20)

        // Blur stroke in bottom half smooths blue stripes into mid-blue.
        let blurStrokePixel = pixelRGBA(output, x: 108, y: 360)
        XCTAssertGreaterThan(blurStrokePixel.b, 40)
        XCTAssertLessThan(blurStrokePixel.b, 220)
        XCTAssertLessThan(blurStrokePixel.r, 20)
    }

    func testTextStickerRendersVisiblePixelsAroundCenter() throws {
        let base = makeSolidImage(width: 360, height: 480)
        var markup = plainMarkupState()
        markup.textColor = .white
        markup.textHasBackground = true
        markup.addSticker(text: "TEST", normalizedCenter: CGPoint(x: 0.5, y: 0.5))

        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        var mutatedCount = 0
        for y in 225...255 {
            for x in 160...200 {
                let p = pixelRGBA(output, x: x, y: y)
                if p.r < 240 || p.g < 240 || p.b < 240 {
                    mutatedCount += 1
                }
            }
        }
        XCTAssertGreaterThan(mutatedCount, 50)

        let corner = pixelRGBA(output, x: 10, y: 10)
        XCTAssertEqual(corner.r, 255)
        XCTAssertEqual(corner.g, 255)
        XCTAssertEqual(corner.b, 255)
    }

    func testCornerRadiusWithoutShadowClipsCornersTransparent() throws {
        let base = makeSolidImage(width: 360, height: 360, r: 30, g: 100, b: 220)
        var markup = plainMarkupState()
        markup.beautifyCornerRadius = 20

        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        XCTAssertEqual(output.width, 360)
        XCTAssertEqual(output.height, 360)

        let corner = pixelRGBA(output, x: 0, y: 0)
        XCTAssertEqual(corner.a, 0)

        let center = pixelRGBA(output, x: 180, y: 180)
        XCTAssertEqual(center.a, 255)
        XCTAssertEqual(center.r, 30)
        XCTAssertEqual(center.g, 100)
        XCTAssertEqual(center.b, 220)
    }

    func testBeautifyShadowExpandsDimensionsWithTransparentPaddingAndClipsCorners() throws {
        let base = makeSolidImage(width: 360, height: 360, r: 30, g: 100, b: 220)
        var markup = plainMarkupState()
        markup.beautifyCornerRadius = 20
        markup.beautifyShadow = true

        let expectedPad = max(24, Int((CGFloat(base.width) * 0.04).rounded()))
        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        XCTAssertEqual(output.width, 360 + expectedPad * 2)
        XCTAssertEqual(output.height, 360 + expectedPad * 2)
        XCTAssertEqual(pixelRGBA(output, x: 0, y: 0).a, 0)
        XCTAssertLessThan(pixelRGBA(output, x: expectedPad, y: expectedPad).a, 255)
        let center = pixelRGBA(output, x: output.width / 2, y: output.height / 2)
        XCTAssertEqual((center.r, center.g, center.b, center.a).0, 30)
        XCTAssertEqual(center.g, 100); XCTAssertEqual(center.b, 220); XCTAssertEqual(center.a, 255)
        let jpegData = try ImageExporter.export(output, as: .jpeg(quality: 0.9))
        let jpegImg = try XCTUnwrap(UIImage(data: jpegData)?.cgImage)
        let jpegCorner = pixelRGBA(jpegImg, x: 0, y: 0)
        XCTAssertGreaterThanOrEqual(min(jpegCorner.r, min(jpegCorner.g, jpegCorner.b)), 245)
    }

    func testBeautifyShadowCastsBelowCardAndRenderOrThrowSucceeds() throws {
        let base = makeSolidImage(width: 360, height: 360, r: 30, g: 100, b: 220)
        var markup = plainMarkupState()
        markup.beautifyCornerRadius = 12
        markup.beautifyShadow = true

        let expectedPad = max(24, Int((CGFloat(base.width) * 0.04).rounded()))
        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        let topPadPixel = pixelRGBA(output, x: output.width / 2, y: expectedPad - 4)
        let bottomPadPixel = pixelRGBA(output, x: output.width / 2, y: output.height - expectedPad + 4)
        XCTAssertGreaterThan(bottomPadPixel.a, topPadPixel.a, "Shadow should fall below the card on transparent padding")
    }

    func testResolvedShadowBackgroundAdaptsToDarkAndLightImages() throws {
        let darkBase = makeSolidImage(width: 120, height: 120, r: 20, g: 22, b: 24)
        let midtoneBase = makeSolidImage(width: 120, height: 120, r: 30, g: 100, b: 220)
        let lightBase = makeSolidImage(width: 120, height: 120, r: 245, g: 245, b: 245)

        let autoDark = MarkupExportRenderer.resolvedShadowBackground(for: darkBase, preference: .auto)
        let forcedDark = MarkupExportRenderer.resolvedShadowBackground(for: lightBase, preference: .dark)
        let autoMidtone = MarkupExportRenderer.resolvedShadowBackground(for: midtoneBase, preference: .auto)
        let autoLight = MarkupExportRenderer.resolvedShadowBackground(for: lightBase, preference: .auto)
        let forcedLight = MarkupExportRenderer.resolvedShadowBackground(for: darkBase, preference: .light)

        XCTAssertEqual(whiteComponent(autoDark), 0.11, accuracy: 0.02)
        XCTAssertEqual(whiteComponent(forcedDark), 0.11, accuracy: 0.02)
        XCTAssertGreaterThan(whiteComponent(autoMidtone), 0.95)
        XCTAssertGreaterThan(whiteComponent(autoLight), 0.95)
        XCTAssertGreaterThan(whiteComponent(forcedLight), 0.95)

        var darkMarkup = plainMarkupState()
        darkMarkup.beautifyShadow = true; darkMarkup.beautifyBackground = .dark
        var lightMarkup = plainMarkupState()
        lightMarkup.beautifyShadow = true; lightMarkup.beautifyBackground = .light
        let darkOut = try MarkupExportRenderer.renderOrThrow(baseImage: darkBase, markup: darkMarkup)
        let lightOut = try MarkupExportRenderer.renderOrThrow(baseImage: lightBase, markup: lightMarkup)
        XCTAssertEqual(pixelRGBA(darkOut, x: 0, y: 0).a, 0)
        let pad = max(24, Int((CGFloat(darkBase.width) * 0.04).rounded()))
        let darkShadow = pixelRGBA(darkOut, x: darkOut.width / 2, y: darkOut.height - pad + 4)
        let lightShadow = pixelRGBA(lightOut, x: lightOut.width / 2, y: lightOut.height - pad + 4)
        XCTAssertGreaterThan(darkShadow.a, lightShadow.a)
    }

    private func whiteComponent(_ color: UIColor) -> CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if color.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        var w: CGFloat = 0
        if color.getWhite(&w, alpha: &a) { return w }
        return -1
    }
}
