// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PostShot

final class PrimaryStrideAndPerfTests: XCTestCase {

    // MARK: - 1. Primary Keyframe Stride Thinning

    func testSelectPrimaryIndicesThinsFortyDenseScrollFrames() throws {
        let width = 120
        let height = 200
        let frameCount = 40
        let step = 16 // exact 8.0% of frame height per step
        let topBar = 25
        let botBar = 25
        let stripHeight = height + (frameCount - 1) * step
        let strip = makeSmoothScrollStrip(width: width, height: stripHeight)

        let store = CaptureFrameStore()
        defer { store.reset() }

        for i in 0..<frameCount {
            let frame = makeFramedWindow(
                strip: strip,
                startRow: i * step,
                width: width,
                height: height,
                topBar: topBar,
                botBar: botBar
            )
            let data = try encodePNG(frame)
            XCTAssertNotNil(store.append(data, timestamp: TimeInterval(i) * 0.1))
        }

        let chosen = store.selectPrimaryIndices()
        XCTAssertLessThanOrEqual(
            chosen.count,
            12,
            "40-frame dense 8% scroll should thin to <= 12 primary keyframes, got \(chosen.count): \(chosen)"
        )
        XCTAssertEqual(chosen.first, 0, "First frame index 0 must be preserved")
        XCTAssertEqual(chosen.last, frameCount - 1, "Last frame index \(frameCount - 1) must be preserved")
        XCTAssertEqual(chosen, chosen.sorted(), "Selected primary indices must stay strictly ordered")
    }

    // MARK: - 2. Bounded-Concurrency Pool Loading

    func testLoadSelectedImagesPreservesOrderAndPoolIndex() async throws {
        let store = CaptureFrameStore()
        defer { store.reset() }

        let lumaValues: [UInt8] = [20, 48, 76, 104, 132, 160, 188, 216]
        for (i, luma) in lumaValues.enumerated() {
            let img = makeSolidGray(width: 64, height: 64, value: luma)
            XCTAssertNotNil(store.append(try encodePNG(img), timestamp: TimeInterval(i)))
        }

        let requested = [6, 1, 7, 0, 3, 5, 2, 4]
        let outcome = await store.loadSelectedImages(at: requested, maxConcurrency: 4)
        XCTAssertTrue(outcome.failedIndices.isEmpty, "Unexpected failures: \(outcome.failedIndices)")
        XCTAssertEqual(outcome.loaded.map(\.poolIndex), requested)

        for (item, expectedPoolIdx) in zip(outcome.loaded, requested) {
            let expectedLuma = Int(lumaValues[expectedPoolIdx])
            let actualLuma = try XCTUnwrap(centerLuminance(of: item.cgImage))
            XCTAssertLessThanOrEqual(abs(actualLuma - expectedLuma), 2)
        }

        let partial = await store.loadSelectedImages(at: [2, 99, 0], maxConcurrency: 4)
        XCTAssertEqual(partial.failedIndices, [1])
        XCTAssertEqual(partial.loaded.map(\.poolIndex), [2, 0])
    }

    // MARK: - 3. Subsampled Parallel Fixed-Bar Detection

    func testFixedBarDetectorHandlesSixteenFramesWithSubsamplingAndParallelExtraction() {
        let width = 128
        let height = 256
        let frameCount = 16
        let topBar = 32
        let botBar = 32
        let step = 48
        let strip = makeSmoothScrollStrip(width: width, height: height + (frameCount - 1) * step)

        let indices = FixedBarDetector.evenSampleIndices(total: frameCount)
        XCTAssertEqual(indices.count, 12)
        XCTAssertEqual(indices.first, 0)
        XCTAssertEqual(indices.last, frameCount - 1)

        let frames = (0..<frameCount).map { i in
            makeFramedWindow(
                strip: strip,
                startRow: i * step,
                width: width,
                height: height,
                topBar: topBar,
                botBar: botBar
            )
        }

        let detected = FixedBarDetector.detectFractions(frames)
        let expected = Float(topBar) / Float(height) + FixedBarDetector.Config().edgeMarginFraction
        XCTAssertEqual(detected.top, expected, accuracy: 0.02, "Unexpected top bar fraction: \(detected.top)")
        XCTAssertEqual(detected.bottom, expected, accuracy: 0.02, "Unexpected bottom bar fraction: \(detected.bottom)")
    }

    // MARK: - 4. Fixed-Wallpaper Chat Primary Thinning

    func testSelectPrimaryIndicesThinsFixedWallpaperChatFrames() throws {
        let width = 128
        let height = 200
        let frameCount = 25
        let step = 20 // 10% of frame height per step (~2.5 screens total)
        let stripHeight = height + (frameCount - 1) * step
        let chatLayer = makeChatScrollStrip(width: width, height: stripHeight)
        let wallpaper = makeAnimeLikeWallpaper(width: width, height: height)

        let store = CaptureFrameStore()
        defer { store.reset() }

        for i in 0..<frameCount {
            let frame = makeFixedWallpaperChatFrame(
                chatLayer: chatLayer, wallpaper: wallpaper,
                startRow: i * step, width: width, height: height,
                topBar: 20, botBar: 20
            )
            XCTAssertNotNil(store.append(try encodePNG(frame), timestamp: TimeInterval(i) * 0.1))
        }

        let chosen = store.selectPrimaryIndices()
        XCTAssertLessThanOrEqual(
            chosen.count, 6,
            "25-frame fixed-wallpaper chat scroll should thin to <= 6 keyframes, got \(chosen.count): \(chosen)"
        )
        XCTAssertEqual(chosen.first, 0, "First frame index 0 must be preserved")
        XCTAssertEqual(chosen.last, frameCount - 1, "Last frame index \(frameCount - 1) must be preserved")
        XCTAssertEqual(chosen, chosen.sorted(), "Selected primary indices must stay strictly ordered")
    }

    // MARK: - 5. Sparse Keyframe Thinning in StitchEngine

    func testStitchEngineThinsOverlappingFixedWallpaperChatFrames() throws {
        let width = 128
        let height = 240
        let frameCount = 12
        let step = 36 // 15% of frame height per step
        let expectedHeight = height + (frameCount - 1) * step
        let chatLayer = makeChatScrollStrip(width: width, height: expectedHeight)
        let wallpaper = makeAnimeLikeWallpaper(width: width, height: height)

        let frames = (0..<frameCount).map { i in
            makeFixedWallpaperChatFrame(
                chatLayer: chatLayer, wallpaper: wallpaper,
                startRow: i * step, width: width, height: height,
                topBar: 0, botBar: 0
            )
        }

        var options = StitchEngine.Options()
        options.preferSparseKeyframes = true
        options.autoDetectScrollDirection = false
        options.removeScrollIndicator = false

        let engine = StitchEngine()
        let report = try engine.stitchWithReportSync(images: frames, options: options).get()
        XCTAssertLessThanOrEqual(
            report.segmentSpans.count, 4,
            "12 overlapping chat frames should thin to <= 4 segments, got \(report.segmentSpans.count)"
        )
        XCTAssertTrue(report.skippedIndices.isEmpty, "Thinned frames must not be recorded as skipped: \(report.skippedIndices)")
        XCTAssertEqual(
            Double(report.image.height), Double(expectedHeight), accuracy: 12,
            "Stitched height \(report.image.height) should match full scroll span \(expectedHeight)"
        )
    }

    // MARK: - Helpers

    private func makeAnimeLikeWallpaper(width: Int, height: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let cx = Float(width) * 0.52
        let cy = Float(height) * 0.42
        for y in 0..<height {
            let fy = Float(y)
            let vertical = 0.85 - 0.55 * (fy / Float(height))
            for x in 0..<width {
                let fx = Float(x)
                let dx = (fx - cx) / Float(width)
                let dy = (fy - cy) / Float(height)
                let halo = exp(-(dx * dx + dy * dy) * 14.0) * 0.55
                let ribbon = sin((fx * 0.055 + fy * 0.032)) * 0.28
                let wave = cos((fx * 0.03 - fy * 0.048)) * 0.16
                let luma = max(0, min(1, vertical + halo + ribbon + wave))
                pixels[y * width + x] = UInt8((luma * 255).rounded())
            }
        }
        return pixels
    }

    private func makeChatScrollStrip(width: Int, height: Int) -> [(luma: UInt8, alpha: Float)] {
        var layer = [(luma: UInt8, alpha: Float)](repeating: (255, 0), count: width * height)
        var y = 6
        var cardIdx = 0
        while y < height - 10 {
            let cardHeight = 22 + ((cardIdx * 7) % 14)
            let gap = 10 + ((cardIdx * 5) % 9)
            let isRight = (cardIdx % 2 == 1)
            let cardW = min(width - 20, 68 + ((cardIdx * 11) % 34))
            let xStart = isRight ? (width - 8 - cardW) : 8
            let xEnd = min(width - 4, xStart + cardW)
            let yEnd = min(height, y + cardHeight)
            for row in y..<yEnd {
                let localY = row - y
                let isTextBand = (localY >= 5 && localY < cardHeight - 5) && ((localY % 6) < 3)
                for x in xStart..<xEnd {
                    let isEdge = (x == xStart || x == xEnd - 1 || localY == 0 || localY == cardHeight - 1)
                    if isEdge {
                        layer[row * width + x] = (235, 0.92)
                    } else if isTextBand && x >= xStart + 6 && x < xEnd - 6 {
                        let wordHash = ((x + cardIdx * 13 + localY * 5) / 4) % 5
                        let lit = wordHash != 2 && (cardIdx % 3 != 0 || ((x / 3) % 2 == 0))
                        layer[row * width + x] = lit ? (248, 0.95) : (26, 0.78)
                    } else {
                        layer[row * width + x] = (24, 0.76)
                    }
                }
            }
            y += cardHeight + gap
            cardIdx += 1
        }
        return layer
    }

    private func makeFixedWallpaperChatFrame(
        chatLayer: [(luma: UInt8, alpha: Float)], wallpaper: [UInt8],
        startRow: Int, width: Int, height: Int, topBar: Int, botBar: Int
    ) -> CGImage {
        var out = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let rowBase = y * width
            if y < topBar || y >= height - botBar {
                let isTop = y < topBar
                for x in 0..<width {
                    out[rowBase + x] = UInt8(((x / 8) % 2 == 0) ? (isTop ? 40 : 60) : (isTop ? 220 : 205))
                }
            } else {
                let srcBase = (startRow + y) * width
                for x in 0..<width {
                    let bg = Float(wallpaper[rowBase + x])
                    let fg = chatLayer[srcBase + x]
                    let blended = bg * (1 - fg.alpha) + Float(fg.luma) * fg.alpha
                    out[rowBase + x] = UInt8(max(0, min(255, Int(blended.rounded()))))
                }
            }
        }
        return makeGrayImage(pixels: out, width: width, height: height)
    }

    private func makeSmoothScrollStrip(width: Int, height: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let fy = Float(y)
            for x in 0..<width {
                let fx = Float(x)
                let wave = 0.5
                    + 0.24 * sin(fy * 0.065 + fx * 0.04)
                    + 0.16 * sin(fy * 0.117 - fx * 0.06)
                    + 0.10 * cos(fy * 0.023 + fx * 0.09)
                pixels[y * width + x] = UInt8(max(0, min(255, Int((wave * 255).rounded()))))
            }
        }
        return pixels
    }

    private func makeFramedWindow(
        strip: [UInt8], startRow: Int, width: Int, height: Int, topBar: Int, botBar: Int
    ) -> CGImage {
        var out = [UInt8](repeating: 240, count: width * height)
        for y in 0..<height {
            let rowBase = y * width
            if y < topBar || y >= height - botBar {
                // Distinct structured fixed chrome so shrinkTop/shrinkBottom keep both bars.
                let isTop = y < topBar
                for x in 0..<width {
                    let stripe = ((x / 8) % 2 == 0) ? (isTop ? 50 : 70) : (isTop ? 225 : 210)
                    out[rowBase + x] = UInt8(stripe)
                }
            } else {
                let srcBase = (startRow + y) * width
                for x in 0..<width {
                    out[rowBase + x] = strip[srcBase + x]
                }
            }
        }
        return makeGrayImage(pixels: out, width: width, height: height)
    }

    private func makeSolidGray(width: Int, height: Int, value: UInt8) -> CGImage {
        makeGrayImage(pixels: [UInt8](repeating: value, count: width * height), width: width, height: height)
    }

    private func makeGrayImage(pixels: [UInt8], width: Int, height: Int) -> CGImage {
        let data = Data(pixels)
        let provider = CGDataProvider(data: data as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }

    private func centerLuminance(of image: CGImage) -> Int? {
        var pixel: [UInt8] = [0]
        let ok: Bool = pixel.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 1,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return ok ? Int(pixel[0]) : nil
    }

    private func encodePNG(_ image: CGImage) throws -> Data {
        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            buffer as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageLoadError.decodeFailed
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ImageLoadError.decodeFailed
        }
        return buffer as Data
    }
}
