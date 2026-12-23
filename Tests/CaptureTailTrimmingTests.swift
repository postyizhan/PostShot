// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import PostShot

private final class TailTrimTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval
    init(_ initial: TimeInterval = 10.0) { value = initial }
    var now: TimeInterval { lock.lock(); defer { lock.unlock() }; return value }
    func advance(by delta: TimeInterval) { lock.lock(); value += delta; lock.unlock() }
}

/// Deterministic regression tests covering all three layers of trailing App Switcher / Control
/// Center frame elimination: timestamp rollback, dense-pool signature trimming, and full-res
/// non-scroll tail skipping with pre-outlier pool rescue.
final class CaptureTailTrimmingTests: XCTestCase {

    // MARK: - 1. Dense-Pool Signature Tail Trimming

    func testSelectPrimaryIndicesTrimsTrailingAppSwitcherFrames() {
        let w = 128, winH = 256, topBar = 32, botBar = 32
        let scrollBody = makeTexturedGray(width: w, height: 1400, seed: 42)
        let store = CaptureFrameStore()
        defer { store.reset() }

        // 10 genuine QQ-like scrolling frames with consistent fixed top/bottom chrome.
        for i in 0..<10 {
            let frame = composeWithChrome(
                bodySource: scrollBody, startRow: i * 80, width: w, height: winH,
                topBar: topBar, botBar: botBar, topFill: 238, botFill: 242
            )
            XCTAssertNotNil(store.append(encodePNG(frame), timestamp: TimeInterval(i)))
        }
        // 6 distinct App Switcher / PostShot transition frames with completely different chrome.
        for j in 0..<6 {
            let offApp = makeTexturedGray(width: w, height: winH, seed: UInt64(9000 + j * 131))
            let darkChrome = composeWithChrome(
                bodySource: offApp, startRow: 0, width: w, height: winH,
                topBar: topBar, botBar: botBar, topFill: UInt8(35 + j * 25), botFill: UInt8(30 + j * 28)
            )
            XCTAssertNotNil(store.append(encodePNG(darkChrome), timestamp: TimeInterval(10 + j)))
        }

        let chosen = store.selectPrimaryIndices()
        XCTAssertFalse(chosen.isEmpty)
        XCTAssertTrue(chosen.allSatisfy { $0 < 10 }, "All 6 trailing off-app frames must be excluded, got \(chosen)")
        XCTAssertEqual(chosen.last, 9, "True last scrolling frame (index 9) must be preserved")
    }

    func testTrimTrailingTransitionPreservesBorderlessFullScreenScroll() {
        // Dense borderless vertical scroll whose luminance smoothly shifts from bright (0.9) to dark (0.15).
        let grid = 64
        let totalRows = 220
        var strip = [Float](repeating: 0, count: grid * totalRows)
        for y in 0..<totalRows {
            let grad = 0.90 - 0.75 * (Float(y) / Float(totalRows - 1))
            for x in 0..<grid {
                let pattern = ((x * 7 + y * 13) % 11 == 0) ? Float(0.08) : Float(-0.04)
                strip[y * grid + x] = max(0, min(1, grad + pattern))
            }
        }
        var signatures: [[Float]] = []
        for i in 0..<12 {
            let startRow = i * 8
            let startIdx = startRow * grid
            signatures.append(Array(strip[startIdx..<(startIdx + grid * grid)]))
        }

        let kept = CaptureFrameStore.trimmedSessionEndCount(signatures: signatures, gridSize: grid)
        XCTAssertEqual(kept, signatures.count, "Smooth borderless full-screen scroll must never be trimmed")
    }

    func testTrimmedSessionEndCountPreservesHalfRowHighContrastScroll() {
        let grid = 64
        let strip = makeHighContrastStrip(width: grid, height: 140)
        var sigs: [[Float]] = []
        for i in 0..<10 {
            sigs.append(sampleBilinear(strip: strip, width: grid, height: grid, startRow: Float(i) * 4.5))
        }
        XCTAssertEqual(CaptureFrameStore.trimmedSessionEndCount(signatures: sigs, gridSize: grid), sigs.count)
    }

    func testTrimmedSessionEndCountPreservesFastFlickOver18Rows() {
        let grid = 64
        let strip = makeHighContrastStrip(width: grid, height: 260)
        var sigs: [[Float]] = []
        for i in 0..<8 {
            sigs.append(sampleBilinear(strip: strip, width: grid, height: grid, startRow: Float(i * 22)))
        }
        XCTAssertEqual(CaptureFrameStore.trimmedSessionEndCount(signatures: sigs, gridSize: grid), sigs.count)
    }

    func testTrimmedSessionEndCountShortFourFrameSequenceTrimsViaLowerMedian() {
        let grid = 64
        let realBody = makeHighContrastStrip(width: grid, height: 120)
        let real0 = makeChromeSignature(body: realBody, startRow: 0, grid: grid, chrome: 0.35)
        let real1 = makeChromeSignature(body: realBody, startRow: 20, grid: grid, chrome: 0.35)
        let out0 = [Float](repeating: 0.85, count: grid * grid)
        let out1 = [Float](repeating: 0.92, count: grid * grid)
        let kept = CaptureFrameStore.trimmedSessionEndCount(signatures: [real0, real1, out0, out1], gridSize: grid)
        XCTAssertEqual(kept, 2)
    }

    func testTrimmedSessionEndCountHandles240FramesQuickly() {
        let grid = 64
        let strip = makeHighContrastStrip(width: grid, height: 320)
        var sigs: [[Float]] = (0..<236).map { i in
            makeChromeSignature(body: strip, startRow: i % 180, grid: grid, chrome: 0.30)
        }
        for j in 0..<4 { sigs.append([Float](repeating: 0.85 + Float(j) * 0.03, count: grid * grid)) }
        let start = CFAbsoluteTimeGetCurrent()
        let kept = CaptureFrameStore.trimmedSessionEndCount(signatures: sigs, gridSize: grid)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertEqual(kept, 236)
        XCTAssertLessThan(elapsed, 0.5, "trimmedSessionEndCount(N=240) took \(elapsed)s")
    }

    // MARK: - 2. Timestamp Tail Rollback (Store & Server)

    func testFrameStoreTrimTailByTimestampRemovesRecentReturnFrames() {
        let store = CaptureFrameStore()
        defer { store.reset() }
        let frameData = encodePNG(makeTexturedGray(width: 32, height: 64, seed: 7))

        let times: [TimeInterval] = [10.0, 10.5, 11.0, 11.7, 11.9]
        for t in times {
            XCTAssertNotNil(store.append(frameData, timestamp: t))
        }
        XCTAssertEqual(store.count, 5)

        let remaining = store.trimTail(since: 11.65)
        XCTAssertEqual(remaining, 3)
        XCTAssertEqual(store.count, 3)
        XCTAssertNotNil(store.loadCGImage(at: 2))
        XCTAssertNil(store.loadCGImage(at: 3))
        XCTAssertNil(store.loadCGImage(at: 4))
    }

    @MainActor
    func testFrameBridgeServerReturnToForegroundRollsBackRecentTailFrames() {
        let suiteName = "com.postshot.test.tailtrim.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let clock = TailTrimTestClock(10.0)
        let server = FrameBridgeServer(
            defaults: defaults, isHostForeground: false, clock: { clock.now }
        )
        defer { server.stop() }
        server.waitForAppSwitch = true
        server.extraDelaySeconds = 0

        let started = server.gateBox.startBroadcast(at: clock.now)
        server.frameStore.reset(sessionID: started.sessionID)
        server.handleEvent(.started(sessionID: started.sessionID, readyAt: started.readyAt))
        XCTAssertEqual(server.capturePhase, .recording)

        let frameData = encodePNG(makeTexturedGray(width: 32, height: 64, seed: 99))
        for t: TimeInterval in [10.5, 11.0, 11.8, 11.95] {
            let saved = server.frameStore.append(frameData, timestamp: t)!
            server.handleEvent(.frameStored(sessionID: started.sessionID, index: saved.index, thumbnail: saved.thumbnail))
        }
        XCTAssertEqual(server.frameCount, 4)

        // Returning to PostShot at t = 12.0 rolls back the 0.35s return animation tail (cutoff = 11.65).
        clock.advance(by: 2.0)
        server.handleForegroundChange(true)
        XCTAssertEqual(server.capturePhase, .pausedInForeground)
        XCTAssertEqual(server.frameStore.count, 2)
        XCTAssertEqual(server.frameCount, 2)
        XCTAssertEqual(server.previews.map(\.poolIndex), [0, 1])
    }

    // MARK: - 3. Full-Resolution Non-Scroll Trailing Outlier Skipping

    func testStitchEngineSkipsLongTrailingAppSwitcherRunAndRescuesLastRealFrame() {
        let w = 64, winH = 360
        let source = makeTexturedGray(width: w, height: 1800, seed: 707)
        let store = CaptureFrameStore()
        defer { store.reset() }

        // Real frames at pool 0..4 advancing by 150px each (pool[4] is startRow=600, bottom=960).
        for i in 0...4 {
            let img = crop(source, startRow: i * 150, height: winH)
            XCTAssertNotNil(store.append(encodePNG(img), timestamp: TimeInterval(i)))
        }
        // Append 6 unrelated App Switcher transition frames (pool 5..10).
        for j in 0..<6 {
            let cc = makeTexturedGray(width: w, height: winH, seed: UInt64(5000 + j * 97))
            XCTAssertNotNil(store.append(encodePNG(cc), timestamp: TimeInterval(5 + j)))
        }

        // Sparse list misses pool[3] right before the 6 trailing transition frames.
        let sparseIndices = [0, 1, 2, 5, 6, 7, 8, 9, 10]
        let sparseImages = sparseIndices.compactMap { store.loadCGImage(at: $0) }
        var options = StitchEngine.Options()
        options.backfill = FrameBackfillSource(poolIndices: sparseIndices, loadFrame: { store.loadCGImage(at: $0) })

        switch StitchEngine().stitchWithReportSync(images: sparseImages, options: options) {
        case .success(let report):
            XCTAssertEqual(report.skippedIndices, [3, 4, 5, 6, 7, 8])
            XCTAssertGreaterThanOrEqual(report.backfilledCount, 1, "Must rescue pool[3..4] before App Switcher")
            XCTAssertEqual(report.image.height, 960, accuracy: 6, "0..960 real scroll span must be preserved")
        case .failure(let error):
            XCTFail("Expected long trailing App Switcher run to be skipped cleanly, got \(error)")
        }
    }

    func testStitchEngineStillReportsUnsafeSeamWhenFastScrollGapPrecedesRealScrollingSection() {
        let w = 64, winH = 360
        let source = makeTexturedGray(width: w, height: 3200, seed: 808)
        let store = CaptureFrameStore()
        defer { store.reset() }

        // Section A: rows 0, 150, 300.
        let sectionA = (0..<3).map { crop(source, startRow: $0 * 150, height: winH) }
        // Fast-scroll gap: jump far down to startRow = 1200 (zero overlap with Section A).
        // Section B: 5 genuine scrolling frames advancing forward by 150px each.
        let sectionB = (0..<5).map { crop(source, startRow: 1200 + $0 * 150, height: winH) }
        let all = sectionA + sectionB
        for (i, img) in all.enumerated() {
            XCTAssertNotNil(store.append(encodePNG(img), timestamp: TimeInterval(i)))
        }

        let indices = Array(0..<all.count)
        var options = StitchEngine.Options()
        options.backfill = FrameBackfillSource(poolIndices: indices, loadFrame: { store.loadCGImage(at: $0) })

        switch StitchEngine().stitchWithReportSync(images: all, options: options) {
        case .success(let report):
            XCTFail("Must NOT silently discard a real scrolling second half (skipped=\(report.skippedIndices))")
        case .failure(.unsafeSeam(let seam)):
            XCTAssertEqual(seam.topIndex, 2)
            XCTAssertEqual(seam.bottomIndex, 3)
        case .failure(let other):
            XCTFail("Expected .unsafeSeam across fast-scroll gap, got \(other)")
        }
    }

    func testReversedRecordingSkipsFiveTrailingAppSwitcherFramesAndRescuesTop() {
        let w = 64, winH = 360, source = makeTexturedGray(width: w, height: 1800, seed: 919)
        let store = CaptureFrameStore()
        defer { store.reset() }
        // Reversed scroll: pool 0 is bottom (startRow=600) scrolling up to pool 4 top (startRow=0).
        for i in 0...4 {
            let img = crop(source, startRow: (4 - i) * 150, height: winH)
            XCTAssertNotNil(store.append(encodePNG(img), timestamp: TimeInterval(i)))
        }
        for j in 0..<5 {
            let cc = makeTexturedGray(width: w, height: winH, seed: UInt64(6000 + j * 113))
            XCTAssertNotNil(store.append(encodePNG(cc), timestamp: TimeInterval(5 + j)))
        }
        // Sparse list omits pool[3] so rescueLeadingPool must pull it back in after skipping 5 off-app frames.
        let sparseIndices = [0, 1, 2, 5, 6, 7, 8, 9]
        let sparseImages = sparseIndices.compactMap { store.loadCGImage(at: $0) }
        var options = StitchEngine.Options()
        options.backfill = FrameBackfillSource(poolIndices: sparseIndices, loadFrame: { store.loadCGImage(at: $0) })

        switch StitchEngine().stitchWithReportSync(images: sparseImages, options: options) {
        case .success(let report):
            XCTAssertEqual(report.orderAdjustment, .reversed)
            XCTAssertEqual(report.skippedIndices.count, 5)
            XCTAssertGreaterThanOrEqual(report.backfilledCount, 1)
            XCTAssertEqual(report.image.height, 960, accuracy: 6)
        case .failure(let error):
            XCTFail("Expected reversed recording with 5 trailing App Switcher frames to succeed, got \(error)")
        }
    }

    func testFastScrollGapBeforeSlowSecondSectionReturnsUnsafeSeam() {
        assertGapReturnsUnsafeSeam(sectionBStarts: (0..<5).map { 1200 + $0 * 10 })
    }

    func testFastScrollGapBeforeReversedSecondSectionReturnsUnsafeSeam() {
        // 6 forward frames beat 5 reversed frames (travel 280 <= 360 so zig-zag stays false),
        // exercising isTrailingNonScrollRun's bidirectional guard across the fast-scroll gap.
        let sectionA = (0..<6).map { $0 * 120 }
        let sectionB = (0..<5).map { 1800 - $0 * 70 }
        assertGapReturnsUnsafeSeam(sectionAStarts: sectionA, sectionBStarts: sectionB)
    }

    func testZeroMaxSkippedOutliersWithTrailingOutlierReturnsUnsafeSeam() {
        let w = 64, winH = 360, source = makeTexturedGray(width: w, height: 1200, seed: 404)
        var frames = (0..<3).map { crop(source, startRow: $0 * 150, height: winH) }
        frames.append(makeTexturedGray(width: w, height: winH, seed: 8888))
        var options = StitchEngine.Options()
        options.maxSkippedOutliers = 0
        switch StitchEngine().stitchWithReportSync(images: frames, options: options) {
        case .success: XCTFail("Expected .unsafeSeam when maxSkippedOutliers == 0")
        case .failure(.unsafeSeam): break
        case .failure(let other): XCTFail("Expected .unsafeSeam, got \(other)")
        }
    }

    // MARK: - Helpers

    private func assertGapReturnsUnsafeSeam(sectionAStarts: [Int] = [0, 150, 300], sectionBStarts: [Int]) {
        let w = 64, winH = 360, source = makeTexturedGray(width: w, height: 2400, seed: 515)
        let frames = (sectionAStarts + sectionBStarts).map { crop(source, startRow: $0, height: winH) }
        switch StitchEngine().stitchWithReportSync(images: frames, options: StitchEngine.Options()) {
        case .success(let r): XCTFail("Expected .unsafeSeam across gap, skipped=\(r.skippedIndices)")
        case .failure(.unsafeSeam(let seam)):
            XCTAssertEqual(seam.topIndex, sectionAStarts.count - 1)
            XCTAssertEqual(seam.bottomIndex, sectionAStarts.count)
        case .failure(let other): XCTFail("Expected .unsafeSeam, got \(other)")
        }
    }

    private func makeHighContrastStrip(width: Int, height: Int) -> [Float] {
        var out = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width { out[y * width + x] = (((y * 5 + x * 3) ^ (y * 11)) % 7) < 3 ? 0.90 : 0.08 }
        }
        return out
    }

    private func sampleBilinear(strip: [Float], width: Int, height: Int, startRow: Float) -> [Float] {
        let r0 = Int(floor(startRow)), frac = startRow - Float(r0)
        var out = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let aBase = (r0 + y) * width, bBase = (r0 + y + 1) * width
            for x in 0..<width { out[y * width + x] = strip[aBase + x] * (1 - frac) + strip[bBase + x] * frac }
        }
        return out
    }

    private func makeChromeSignature(body: [Float], startRow: Int, grid: Int, chrome: Float) -> [Float] {
        var out = [Float](repeating: chrome, count: grid * grid)
        let top = grid * 10 / 64, bot = grid * 54 / 64
        for y in top..<bot {
            for x in 0..<grid { out[y * grid + x] = body[(startRow + y) * grid + x] }
        }
        return out
    }

    private func makeTexturedGray(width: Int, height: Int, seed: UInt64) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height)
        var state = seed &+ 0x9E3779B97F4A7C15
        for y in 0..<height {
            let rowBase = UInt8((y &* 41) & 0xFF)
            for x in 0..<width {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                pixels[y * width + x] = rowBase &+ UInt8((state >> 33) & 0x3F)
            }
        }
        return makeGrayImage(width: width, height: height, pixels: pixels)
    }

    private func composeWithChrome(
        bodySource: CGImage, startRow: Int, width: Int, height: Int,
        topBar: Int, botBar: Int, topFill: UInt8, botFill: UInt8
    ) -> CGImage {
        let bodyPx = grayPixels(crop(bodySource, startRow: startRow, height: height - topBar - botBar))
        var out = [UInt8](repeating: topFill, count: width * height)
        for i in ((height - botBar) * width)..<(width * height) { out[i] = botFill }
        out.replaceSubrange((topBar * width)..<(topBar * width + bodyPx.count), with: bodyPx)
        return makeGrayImage(width: width, height: height, pixels: out)
    }

    private func makeGrayImage(width: Int, height: Int, pixels: [UInt8]) -> CGImage {
        var copy = pixels
        return copy.withUnsafeMutableBytes { ptr in
            CGContext(
                data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            )!.makeImage()!
        }
    }

    private func grayPixels(_ image: CGImage) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: image.width * image.height)
        out.withUnsafeMutableBytes { ptr in
            let ctx = CGContext(
                data: ptr.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            )!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return out
    }

    private func crop(_ image: CGImage, startRow: Int, height: Int) -> CGImage {
        image.cropping(to: CGRect(x: 0, y: startRow, width: image.width, height: height))!
    }

    private func encodePNG(_ image: CGImage) -> Data {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }
}
