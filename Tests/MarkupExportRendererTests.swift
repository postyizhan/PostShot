// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import SwiftUI
import XCTest
@testable import PostShot

/// Validates `MarkupExportRenderer` fast-path, strokes, stickers, and redaction.
final class MarkupExportRendererTests: XCTestCase {

    // MARK: - Synthetic Helpers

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
        return SyntheticImageFixtures.makeRGBAImage(pixels: &pixels, width: width, height: height)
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
        return SyntheticImageFixtures.makeRGBAImage(pixels: &pixels, width: width, height: height)
    }

    // MARK: - Tests

    func testFastPathReturnsUnchangedImageWhenNothingEnabled() throws {
        let base = SyntheticImageFixtures.makeSolidRGBAImage(width: 360, height: 480, r: 20, g: 120, b: 220)
        let markup = EditorMarkupState()

        XCTAssertFalse(MarkupExportRenderer.needsRendering(for: markup))
        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        XCTAssertEqual(output.width, base.width)
        XCTAssertEqual(output.height, base.height)
        XCTAssertTrue(output === base)
    }

    func testOrientationPreservedInTopDownRender() throws {
        let base = makeTopBottomBandedImage(width: 360, height: 400)
        var markup = EditorMarkupState()
        markup.beautifyFrame = true

        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        let topPixel = SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 80)
        let bottomPixel = SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 320)

        XCTAssertGreaterThan(topPixel.r, 240)
        XCTAssertLessThan(topPixel.b, 15)
        XCTAssertLessThan(bottomPixel.r, 15)
        XCTAssertGreaterThan(bottomPixel.b, 240)
    }

    func testHighlighterBrushBlendsTranslucentColor() throws {
        let base = SyntheticImageFixtures.makeSolidRGBAImage(width: 360, height: 480)
        var markup = EditorMarkupState()
        markup.appendStroke(MarkupStroke(
            points: [CGPoint(x: 0.2, y: 0.5), CGPoint(x: 0.8, y: 0.5)],
            color: .yellow,
            lineWidthFraction: 18.0 / 360.0,
            opacity: 0.4,
            brushStyle: .highlighter
        ))

        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        let onStroke = SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 240)
        XCTAssertGreaterThan(onStroke.r, 200)
        XCTAssertGreaterThan(onStroke.g, 180)
        XCTAssertLessThan(onStroke.b, 220)
        XCTAssertGreaterThan(onStroke.b, 80, "Translucent highlighter should preserve underlying white")
        XCTAssertEqual(SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 40).b, 255)
    }

    func testAutoRedactBlurAndSolidStyles() throws {
        let base = makeTexturedBandedImage(width: 360, height: 480, stripeWidth: 2)
        let region = AutoRedactRegion(
            category: .phone,
            normalizedRect: CGRect(x: 0.25, y: 0.15, width: 0.5, height: 0.15),
            isEnabled: true,
            matchedText: "13812345678"
        )

        var blurMarkup = EditorMarkupState()
        blurMarkup.autoRedactStyle = .blur
        blurMarkup.autoRedactRegions = [region]
        let blurOut = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: blurMarkup)
        let blurPixel = SyntheticImageFixtures.pixelRGBA(blurOut, x: 180, y: 108)
        XCTAssertGreaterThan(blurPixel.r, 40)
        XCTAssertLessThan(blurPixel.r, 220)
        XCTAssertLessThan(blurPixel.b, 20)

        var solidMarkup = EditorMarkupState()
        solidMarkup.autoRedactStyle = .solid
        solidMarkup.autoRedactRegions = [region]
        let solidOut = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: solidMarkup)
        let solidPixel = SyntheticImageFixtures.pixelRGBA(solidOut, x: 180, y: 108)
        XCTAssertLessThan(solidPixel.r, 40)
        XCTAssertLessThan(solidPixel.g, 40)
        XCTAssertLessThan(solidPixel.b, 40)
    }

    func testTextStickerWithoutBackgroundOmitsPillBackdrop() throws {
        let base = SyntheticImageFixtures.makeSolidRGBAImage(width: 360, height: 480)
        var markup = EditorMarkupState()
        markup.textColor = .black
        markup.textHasBackground = false
        markup.addSticker(text: "HI", normalizedCenter: CGPoint(x: 0.5, y: 0.5))

        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        var darkPixels = 0
        for y in 225...255 {
            for x in 160...200 where SyntheticImageFixtures.pixelRGBA(output, x: x, y: y).r < 200 {
                darkPixels += 1
            }
        }
        XCTAssertGreaterThan(darkPixels, 10)
        let aboveGlyph = SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 222)
        XCTAssertEqual(aboveGlyph.r, 255)
        XCTAssertEqual(aboveGlyph.g, 255)
        XCTAssertEqual(aboveGlyph.b, 255)
    }

    func testRenderOrThrowRejectsCanvasTooLarge() throws {
        let width = 9000, height = 8000, bytesPerRow = width / 8
        let data = Data(count: bytesPerRow * height)
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let huge = try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 1, bitsPerPixel: 1,
            bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        var markup = EditorMarkupState()
        markup.beautifyFrame = true

        XCTAssertThrowsError(try MarkupExportRenderer.renderOrThrow(baseImage: huge, markup: markup)) { error in
            guard case MarkupExportRenderer.RenderError.canvasTooLarge = error else {
                XCTFail("Expected .canvasTooLarge, got \(error)")
                return
            }
        }
    }

    func testRedPenStrokeMutatesPixelsAlongStrokePath() throws {
        let base = SyntheticImageFixtures.makeSolidRGBAImage(width: 360, height: 480)
        var markup = EditorMarkupState()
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

        let onStroke = SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 240)
        XCTAssertGreaterThan(onStroke.r, 200)
        XCTAssertLessThan(onStroke.g, 80)
        XCTAssertLessThan(onStroke.b, 80)

        let offStroke = SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 40)
        XCTAssertEqual(offStroke.r, 255)
        XCTAssertEqual(offStroke.g, 255)
        XCTAssertEqual(offStroke.b, 255)
    }

    func testArrowRectAndSolidRedactStrokesRenderExpectedPixels() throws {
        let base = SyntheticImageFixtures.makeSolidRGBAImage(width: 360, height: 480)
        var markup = EditorMarkupState()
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
        let arrowPixel = SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 96)
        XCTAssertGreaterThan(arrowPixel.b, 180)
        XCTAssertLessThan(arrowPixel.r, 80)

        let rectTopEdge = SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 192)
        XCTAssertGreaterThan(rectTopEdge.g, 150)
        XCTAssertLessThan(rectTopEdge.r, 100)

        let solidPixel = SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 384)
        XCTAssertLessThan(solidPixel.r, 40)
        XCTAssertLessThan(solidPixel.g, 40)
        XCTAssertLessThan(solidPixel.b, 40)
    }

    func testTrueMosaicBlurAndAutoRedactRegionsOnTexturedBase() throws {
        let base = makeTexturedBandedImage(width: 360, height: 480, stripeWidth: 2)
        let markup = mixedRedactionMarkup()
        XCTAssertTrue(MarkupExportRenderer.needsRendering(for: markup))
        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)

        // Orientation preserved: top untouched area stays red-striped, bottom untouched area stays blue-striped.
        let topUntouched = SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 40)
        XCTAssertGreaterThan(topUntouched.r, 230)
        XCTAssertLessThan(topUntouched.b, 20)

        let bottomUntouched = SyntheticImageFixtures.pixelRGBA(output, x: 268, y: 360) // inside disabled autoRedactRegion -> unchanged bright blue stripe
        XCTAssertGreaterThan(bottomUntouched.b, 230)
        XCTAssertLessThan(bottomUntouched.r, 20)
        let bottomUntouchedDark = SyntheticImageFixtures.pixelRGBA(output, x: 270, y: 360)
        XCTAssertLessThan(bottomUntouchedDark.b, 20)

        // Mosaic stroke & enabled auto-redact region in top half smooth red stripes into mid-red (and stay top-down).
        let mosaicStrokePixel = SyntheticImageFixtures.pixelRGBA(output, x: 108, y: 120)
        XCTAssertGreaterThan(mosaicStrokePixel.r, 40)
        XCTAssertLessThan(mosaicStrokePixel.r, 220)
        XCTAssertLessThan(mosaicStrokePixel.b, 20)

        let autoRedactBright = SyntheticImageFixtures.pixelRGBA(output, x: 268, y: 120)
        let autoRedactDark = SyntheticImageFixtures.pixelRGBA(output, x: 270, y: 120)
        XCTAssertGreaterThan(autoRedactBright.r, 40)
        XCTAssertLessThan(autoRedactBright.r, 220)
        XCTAssertGreaterThan(autoRedactDark.r, 40)
        XCTAssertLessThan(autoRedactDark.r, 220)
        XCTAssertLessThan(autoRedactBright.b, 20)

        // Blur stroke in bottom half smooths blue stripes into mid-blue.
        let blurStrokePixel = SyntheticImageFixtures.pixelRGBA(output, x: 108, y: 360)
        XCTAssertGreaterThan(blurStrokePixel.b, 40)
        XCTAssertLessThan(blurStrokePixel.b, 220)
        XCTAssertLessThan(blurStrokePixel.r, 20)
    }

    private func mixedRedactionMarkup() -> EditorMarkupState {
        var markup = EditorMarkupState()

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
        return markup
    }

    func testTextStickerRendersVisiblePixelsAroundCenter() throws {
        let base = SyntheticImageFixtures.makeSolidRGBAImage(width: 360, height: 480)
        var markup = EditorMarkupState()
        markup.textColor = .white
        markup.textHasBackground = true
        markup.addSticker(text: "TEST", normalizedCenter: CGPoint(x: 0.5, y: 0.5))

        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        var mutatedCount = 0
        for y in 225...255 {
            for x in 160...200 {
                let p = SyntheticImageFixtures.pixelRGBA(output, x: x, y: y)
                if p.r < 240 || p.g < 240 || p.b < 240 {
                    mutatedCount += 1
                }
            }
        }
        XCTAssertGreaterThan(mutatedCount, 50)

        let corner = SyntheticImageFixtures.pixelRGBA(output, x: 10, y: 10)
        XCTAssertEqual(corner.r, 255)
        XCTAssertEqual(corner.g, 255)
        XCTAssertEqual(corner.b, 255)
    }
}
