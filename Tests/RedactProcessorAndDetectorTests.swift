// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import XCTest
@testable import PostShot

/// Unit tests for `AutoRedactDetector` pure classification/geometry helpers and `RedactImageProcessor`.
final class RedactProcessorAndDetectorTests: XCTestCase {

    // MARK: - Synthetic Helpers

    private func makeHighContrastStripedImage(width: Int, height: Int, stripeWidth: Int = 2) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let isDark = ((x / stripeWidth) % 2) == 0
                let v: UInt8 = isDark ? 0 : 255
                let idx = (y * width + x) * 4
                pixels[idx] = v
                pixels[idx + 1] = v
                pixels[idx + 2] = v
                pixels[idx + 3] = 255
            }
        }
        return pixels.withUnsafeMutableBytes { ptr in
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

    // MARK: - AutoRedactDetector Tests

    func testClassifySensitiveTextMatchesPhonesAndAmountsAndRejectsBenignNumbers() {
        XCTAssertEqual(AutoRedactDetector.classifySensitiveText("13812345678"), .phone)
        XCTAssertEqual(AutoRedactDetector.classifySensitiveText("138 1234 5678"), .phone)
        XCTAssertEqual(AutoRedactDetector.classifySensitiveText("138-1234-5678"), .phone)
        XCTAssertEqual(AutoRedactDetector.classifySensitiveText("138****5678"), .phone)
        XCTAssertEqual(AutoRedactDetector.classifySensitiveText("手机号：18600001234"), .phone)

        XCTAssertEqual(AutoRedactDetector.classifySensitiveText("¥128.50"), .amount)
        XCTAssertEqual(AutoRedactDetector.classifySensitiveText("￥99"), .amount)
        XCTAssertEqual(AutoRedactDetector.classifySensitiveText("$49.9"), .amount)
        XCTAssertEqual(AutoRedactDetector.classifySensitiveText("€19.99"), .amount)
        XCTAssertEqual(AutoRedactDetector.classifySensitiveText("3,200元"), .amount)
        XCTAssertEqual(AutoRedactDetector.classifySensitiveText("120.5 港币"), .amount)

        XCTAssertNil(AutoRedactDetector.classifySensitiveText("2026年"))
        XCTAssertNil(AutoRedactDetector.classifySensitiveText("12:30"))
        XCTAssertNil(AutoRedactDetector.classifySensitiveText("v1.0.0"))
        XCTAssertNil(AutoRedactDetector.classifySensitiveText("12345"))
        XCTAssertNil(AutoRedactDetector.classifySensitiveText("1381234567890"))
    }

    func testTopDownNormalizedRectFlipsYAndClamps() {
        let converted = AutoRedactDetector.topDownNormalizedRect(
            fromVisionRect: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1)
        )
        XCTAssertEqual(converted.origin.x, 0.1, accuracy: 1e-6)
        XCTAssertEqual(converted.origin.y, 0.7, accuracy: 1e-6)
        XCTAssertEqual(converted.width, 0.3, accuracy: 1e-6)
        XCTAssertEqual(converted.height, 0.1, accuracy: 1e-6)

        let clamped = AutoRedactDetector.topDownNormalizedRect(
            fromVisionRect: CGRect(x: -0.2, y: -0.1, width: 1.5, height: 1.4)
        )
        XCTAssertEqual(clamped.minX, 0, accuracy: 1e-6)
        XCTAssertEqual(clamped.minY, 0, accuracy: 1e-6)
        XCTAssertEqual(clamped.maxX, 1, accuracy: 1e-6)
        XCTAssertEqual(clamped.maxY, 1, accuracy: 1e-6)
    }

    func testIsAvatarAdjacentNicknameMatchesRightSideLabelAndRejectsNonNicknames() {
        let avatar = CGRect(x: 0.05, y: 0.25, width: 0.10, height: 0.06)
        let adjacentText = CGRect(x: 0.18, y: 0.255, width: 0.18, height: 0.03)
        let leftText = CGRect(x: 0.01, y: 0.255, width: 0.03, height: 0.03)
        let farBelowText = CGRect(x: 0.18, y: 0.65, width: 0.18, height: 0.03)

        // Role-badged group nicknames match reliably.
        XCTAssertTrue(AutoRedactDetector.isAvatarAdjacentNickname(
            textRect: adjacentText, avatarRects: [avatar], text: "LV17 管理员 斑夏"
        ))
        XCTAssertTrue(AutoRedactDetector.isAvatarAdjacentNickname(
            textRect: adjacentText, avatarRects: [avatar], text: "群主 Alice_Chen"
        ))

        // Unbadged text beside an avatar is rejected to avoid false positives on DM bubbles.
        XCTAssertFalse(AutoRedactDetector.isAvatarAdjacentNickname(
            textRect: adjacentText, avatarRects: [avatar], text: "张三"
        ))
        XCTAssertFalse(AutoRedactDetector.isAvatarAdjacentNickname(
            textRect: adjacentText, avatarRects: [], text: "LV17 管理员 斑夏"
        ))
        XCTAssertFalse(AutoRedactDetector.isAvatarAdjacentNickname(
            textRect: leftText, avatarRects: [avatar], text: "LV17 管理员 斑夏"
        ))
        XCTAssertFalse(AutoRedactDetector.isAvatarAdjacentNickname(
            textRect: farBelowText, avatarRects: [avatar], text: "LV17 管理员 斑夏"
        ))
        XCTAssertFalse(AutoRedactDetector.isAvatarAdjacentNickname(
            textRect: adjacentText, avatarRects: [avatar], text: "LV17 123456"
        ))
        XCTAssertFalse(AutoRedactDetector.isAvatarAdjacentNickname(
            textRect: adjacentText, avatarRects: [avatar], text: "LV17 这是一段超过十八个字符的长消息正文内容"
        ))
    }

    func testDetectRegionsRunsCleanlyOnSyntheticImage() async throws {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: 120,
            height: 120,
            bitsPerComponent: 8,
            bytesPerRow: 120 * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
        let blankImage = try XCTUnwrap(ctx.makeImage())

        let regions = await AutoRedactDetector.detectRegions(in: blankImage)
        XCTAssertTrue(regions.isEmpty)
    }

    // MARK: - RedactImageProcessor Tests

    func testPixelateAndBlurSmoothHighContrastStripesWithoutTransparentEdgeLeak() throws {
        let source = makeHighContrastStripedImage(width: 120, height: 120, stripeWidth: 2)

        let pixelated = try XCTUnwrap(RedactImageProcessor.makePixelatedImage(from: source, blockScale: 12))
        XCTAssertEqual(pixelated.width, 120)
        XCTAssertEqual(pixelated.height, 120)

        let pixEdge = pixelRGBA(pixelated, x: 0, y: 0)
        let pixCenterA = pixelRGBA(pixelated, x: 60, y: 60)
        let pixCenterB = pixelRGBA(pixelated, x: 62, y: 60)
        XCTAssertEqual(pixEdge.a, 255)
        XCTAssertEqual(pixCenterA.a, 255)
        XCTAssertGreaterThan(pixCenterA.r, 40)
        XCTAssertLessThan(pixCenterA.r, 220)
        XCTAssertLessThan(abs(Int(pixCenterA.r) - Int(pixCenterB.r)), 30)

        let blurred = try XCTUnwrap(RedactImageProcessor.makeBlurredImage(from: source, radius: 10))
        XCTAssertEqual(blurred.width, 120)
        XCTAssertEqual(blurred.height, 120)

        let blurCorner = pixelRGBA(blurred, x: 0, y: 0)
        let blurBottomEdge = pixelRGBA(blurred, x: 119, y: 119)
        let blurCenterA = pixelRGBA(blurred, x: 60, y: 60)
        let blurCenterB = pixelRGBA(blurred, x: 62, y: 60)
        XCTAssertEqual(blurCorner.a, 255)
        XCTAssertEqual(blurBottomEdge.a, 255)
        XCTAssertEqual(blurCenterA.a, 255)
        XCTAssertGreaterThan(blurCenterA.r, 40)
        XCTAssertLessThan(blurCenterA.r, 220)
        XCTAssertLessThan(abs(Int(blurCenterA.r) - Int(blurCenterB.r)), 20)
    }
}
