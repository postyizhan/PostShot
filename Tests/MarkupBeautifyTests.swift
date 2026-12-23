// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import SwiftUI
import XCTest
@testable import PostShot

final class MarkupBeautifyTests: XCTestCase {
    func testBeautifyFrameDrawsVisibleBorderPixels() throws {
        let base = SyntheticImageFixtures.makeSolidRGBAImage(width: 360, height: 400)
        var markup = EditorMarkupState()
        markup.beautifyFrame = true

        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        let topBorder = SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 0)
        let leftBorder = SyntheticImageFixtures.pixelRGBA(output, x: 0, y: 200)
        let interior = SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 200)

        XCTAssertLessThan(topBorder.r, 240)
        XCTAssertLessThan(leftBorder.r, 240)
        XCTAssertEqual(interior.r, 255)
        XCTAssertEqual(interior.g, 255)
        XCTAssertEqual(interior.b, 255)
    }

    func testCornerRadiusWithoutShadowClipsCornersTransparent() throws {
        let base = SyntheticImageFixtures.makeSolidRGBAImage(width: 360, height: 360, r: 30, g: 100, b: 220)
        var markup = EditorMarkupState()
        markup.beautifyCornerRadius = 20

        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        XCTAssertEqual(output.width, 360)
        XCTAssertEqual(output.height, 360)

        let corner = SyntheticImageFixtures.pixelRGBA(output, x: 0, y: 0)
        XCTAssertEqual(corner.a, 0)

        let center = SyntheticImageFixtures.pixelRGBA(output, x: 180, y: 180)
        XCTAssertEqual(center.a, 255)
        XCTAssertEqual(center.r, 30)
        XCTAssertEqual(center.g, 100)
        XCTAssertEqual(center.b, 220)
    }

    func testBeautifyShadowExpandsDimensionsWithTransparentPaddingAndClipsCorners() throws {
        let base = SyntheticImageFixtures.makeSolidRGBAImage(width: 360, height: 360, r: 30, g: 100, b: 220)
        var markup = EditorMarkupState()
        markup.beautifyCornerRadius = 20
        markup.beautifyShadow = true

        let expectedPad = max(24, Int((CGFloat(base.width) * 0.04).rounded()))
        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        XCTAssertEqual(output.width, 360 + expectedPad * 2)
        XCTAssertEqual(output.height, 360 + expectedPad * 2)
        XCTAssertEqual(SyntheticImageFixtures.pixelRGBA(output, x: 0, y: 0).a, 0)
        XCTAssertLessThan(SyntheticImageFixtures.pixelRGBA(output, x: expectedPad, y: expectedPad).a, 255)
        let center = SyntheticImageFixtures.pixelRGBA(output, x: output.width / 2, y: output.height / 2)
        XCTAssertEqual(center.r, 30)
        XCTAssertEqual(center.g, 100)
        XCTAssertEqual(center.b, 220)
        XCTAssertEqual(center.a, 255)
        let jpegData = try ImageExporter.export(output, as: .jpeg(quality: 0.9))
        let jpegImg = try XCTUnwrap(UIImage(data: jpegData)?.cgImage)
        let jpegCorner = SyntheticImageFixtures.pixelRGBA(jpegImg, x: 0, y: 0)
        XCTAssertGreaterThanOrEqual(min(jpegCorner.r, min(jpegCorner.g, jpegCorner.b)), 245)
    }

    func testBeautifyShadowCastsBelowCardAndRenderOrThrowSucceeds() throws {
        let base = SyntheticImageFixtures.makeSolidRGBAImage(width: 360, height: 360, r: 30, g: 100, b: 220)
        var markup = EditorMarkupState()
        markup.beautifyCornerRadius = 12
        markup.beautifyShadow = true

        let expectedPad = max(24, Int((CGFloat(base.width) * 0.04).rounded()))
        let output = try MarkupExportRenderer.renderOrThrow(baseImage: base, markup: markup)
        let topPadPixel = SyntheticImageFixtures.pixelRGBA(output, x: output.width / 2, y: expectedPad - 4)
        let bottomPadPixel = SyntheticImageFixtures.pixelRGBA(output, x: output.width / 2, y: output.height - expectedPad + 4)
        XCTAssertGreaterThan(bottomPadPixel.a, topPadPixel.a, "Shadow should fall below the card on transparent padding")
    }

    func testResolvedShadowBackgroundAdaptsToDarkAndLightImages() throws {
        let darkBase = SyntheticImageFixtures.makeSolidRGBAImage(width: 120, height: 120, r: 20, g: 22, b: 24)
        let midtoneBase = SyntheticImageFixtures.makeSolidRGBAImage(width: 120, height: 120, r: 30, g: 100, b: 220)
        let lightBase = SyntheticImageFixtures.makeSolidRGBAImage(width: 120, height: 120, r: 245, g: 245, b: 245)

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

        var darkMarkup = EditorMarkupState()
        darkMarkup.beautifyShadow = true
        darkMarkup.beautifyBackground = .dark
        var lightMarkup = EditorMarkupState()
        lightMarkup.beautifyShadow = true
        lightMarkup.beautifyBackground = .light
        let darkOut = try MarkupExportRenderer.renderOrThrow(baseImage: darkBase, markup: darkMarkup)
        let lightOut = try MarkupExportRenderer.renderOrThrow(baseImage: lightBase, markup: lightMarkup)
        XCTAssertEqual(SyntheticImageFixtures.pixelRGBA(darkOut, x: 0, y: 0).a, 0)
        let pad = max(24, Int((CGFloat(darkBase.width) * 0.04).rounded()))
        let darkShadow = SyntheticImageFixtures.pixelRGBA(darkOut, x: darkOut.width / 2, y: darkOut.height - pad + 4)
        let lightShadow = SyntheticImageFixtures.pixelRGBA(lightOut, x: lightOut.width / 2, y: lightOut.height - pad + 4)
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
