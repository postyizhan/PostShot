// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import NaturalLanguage
import Photos
import Testing
@testable import PostShot

@Suite struct RedactionAndEngineRegressionTests {
    @Test(arguments: [
        ("378282246310005", AutoRedactCategory.bankCard), ("340000000000009", .bankCard),
        ("6222 **** **** 1234", .bankCard), ("6222＊＊＊＊1234", .bankCard),
        ("110***********002X", .idCard), ("110101**********2X", .idCard),
        ("110101********002X", .idCard), ("1101011990****002X", .idCard),
        ("+8613812345678", .phone), ("010-12345678", .phone), ("138＊＊＊＊5678", .phone),
        ("１３８１２３４５６７８", .phone), ("＋８６１３８１２３４５６７８", .phone),
        ("¥-128.50", .amount), ("HK$ +1,234.56", .amount), ("RMB 2.5万元", .amount), ("12亿元", .amount)
    ])
    func sensitiveRangeCoversCompleteValue(value: String, expected: AutoRedactCategory) throws {
        let line = "项目：\(value)；"
        let matches = AutoRedactTextClassifier.classifySensitiveMatches(in: line)
        let match = try #require(matches.first { $0.category == expected })
        #expect(match.substring == value)
        #expect(String(line[match.range]) == value)
    }

    @Test(arguments: ["378282246310006", "９１３８１２３４５６７８", "９13812345678", "13812345678９"])
    func invalidCheckDigitOrLongerNumberIsNotAPaymentOrPhone(value: String) {
        let matches = AutoRedactTextClassifier.classifySensitiveMatches(in: value)
        #expect(!matches.contains { $0.category == .phone || $0.category == .bankCard })
    }

    @Test func nameTaggerCanBeReusedAcrossUnrelatedLines() {
        let tagger = NLTagger(tagSchemes: [.nameType])
        for name in ["Anne-Marie Smith", "John O'Neil", "J. Smith", "阿依·古丽", "张三"] {
            let line = "姓名 \(name)"
            let matches = PersonalNameDetector.detectNames(in: line, excluding: [], tagger: tagger)
            #expect(matches.map(\.substring) == [name])
            #expect(tagger.string == line)
            let occupied = [line.startIndex..<line.endIndex]
            #expect(PersonalNameDetector.detectNames(in: line, excluding: occupied, tagger: tagger).isEmpty)
        }
    }

    @Test func strokePathHandlesTapsNegativeWidthsAndEmptyInput() {
        let point = CGPoint(x: 12, y: 16)
        #expect(RedactImageProcessor.strokePath(for: [], lineWidth: 10).isEmpty)
        let dot = RedactImageProcessor.strokePath(for: [point], lineWidth: -1)
        #expect(dot.contains(point))
        #expect(dot.boundingBoxOfPath.width >= 1)
        let line = RedactImageProcessor.strokePath(for: [point, CGPoint(x: 60, y: 16)], lineWidth: 8)
        #expect(line.contains(CGPoint(x: 30, y: 19)))
        #expect(!line.contains(CGPoint(x: 30, y: 21)))
    }

    @Test func patchesBelowTextureLimitBoundaryPreserveLocalGeometry() throws {
        let width = 120, height = 17_000
        var pixels = [UInt8](repeating: 0, count: width * height)
        for i in stride(from: 0, to: pixels.count, by: 2) { pixels[i] = 255 }
        let image = SyntheticImageFixtures.makeGrayCGImage(pixels: &pixels, width: width, height: height)
        let rect = CGRect(x: 20, y: 16_900, width: 80, height: 160)
        let mosaic = try #require(RedactImageProcessor.makePixelatedPatch(from: image, rect: rect))
        let blur = try #require(RedactImageProcessor.makeBlurredPatch(from: image, rect: rect))
        for patch in [mosaic, blur] {
            #expect(patch.rect == CGRect(x: 20, y: 16_900, width: 80, height: 100))
            #expect(patch.image.width == 80 && patch.image.height == 100)
            let left = SyntheticImageFixtures.pixelRGBA(patch.image, x: 40, y: 50)
            let right = SyntheticImageFixtures.pixelRGBA(patch.image, x: 41, y: 50)
            #expect(abs(Int(left.r) - Int(right.r)) < 20)
            #expect(left.a == 255)
        }
        #expect(RedactImageProcessor.makeBlurredPatch(from: image, rect: .zero) == nil)
    }

    @Test func paginatedPDFDrawsDifferentSourceSlices() throws {
        var pixels = [UInt8](repeating: 0, count: 100 * 3_000)
        pixels[240_000...] = ArraySlice(repeating: 255, count: 60_000)
        let image = SyntheticImageFixtures.makeGrayCGImage(pixels: &pixels, width: 100, height: 3_000)
        let data = try ImageExporter.export(image, as: .pdf)
        let provider = try #require(CGDataProvider(data: data as CFData))
        let pdf = try #require(CGPDFDocument(provider))
        try #require(pdf.numberOfPages == 2)
        for number in 1...2 {
            let page = try #require(pdf.page(at: number))
            let context = try #require(CGContext(data: nil, width: 20, height: 100, bitsPerComponent: 8,
                                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
            let box = page.getBoxRect(.mediaBox)
            context.scaleBy(x: 20 / box.width, y: 100 / box.height)
            context.drawPDFPage(page)
            let rendered = try #require(context.makeImage())
            let center = SyntheticImageFixtures.grayPixels(rendered)[50 * 20 + 10]
            #expect(number == 1 ? center < 10 : center > 245)
        }
    }

    @Test func exportAndPhotoErrorsAreActionableWithoutPhotoAccess() async throws {
        typealias ExportError = ImageExporter.ImageExporterError
        typealias SaveError = PhotoSaver.PhotoSaverError
        let failure = NSError(domain: "PostShotTests", code: 1)
        #expect(ExportError.encodingFailed.localizedDescription.contains("编码失败"))
        #expect(ExportError.fileWriteFailed(failure).localizedDescription.contains("存储空间"))
        #expect(SaveError.authorizationDenied.localizedDescription.contains("相册访问权限"))
        #expect(SaveError.unsupportedFormat.localizedDescription.contains("不支持"))
        #expect(SaveError.deleteCancelled.localizedDescription.contains("取消删除"))
        let deleted = try await PhotoSaver.deleteOriginalAssets(identifiers: ["", ""])
        #expect(deleted == 0)
    }

    @Test func cancellationRequiresMatchingErrorDomainAndCode() {
        for (domain, code) in [(PHPhotosError.errorDomain, PHPhotosError.userCancelled.rawValue),
                               (NSCocoaErrorDomain, NSUserCancelledError)] {
            #expect(PhotoSaver.isDeleteCancellation(NSError(domain: domain, code: code)))
            #expect(!PhotoSaver.isDeleteCancellation(NSError(domain: "unrelated", code: code)))
            #expect(!PhotoSaver.isDeleteCancellation(NSError(domain: domain, code: -99)))
        }
    }

    @Test(arguments: [Float.nan, .infinity, -.infinity, -1])
    func invalidBandsAndCorrelationsFailConservatively(value: Float) {
        var config = FixedBarDetector.Config()
        config.maxBandFraction = value
        #expect(FixedBarDetector.clampedMaxBandFraction(config) == 0)
        let invalid: [Float] = value.isFinite ? [1, 1, 1] : [0, value, 1]
        #expect(OverlapDetector.normalizedCorrelation(invalid, [0, 1, 2]) == -1)
        #expect(OverlapDetector.normalizedCorrelation([0, 1, 2], invalid) == -1)
    }

    @Test func highConfidenceSmallScrollIsNotADuplicate() {
        var state: UInt64 = 42
        var pixels = (0..<(64 * 404)).map { _ -> UInt8 in
            state = state &* 6364136223846793005 &+ 1
            return UInt8(truncatingIfNeeded: state >> 32)
        }
        let image = SyntheticImageFixtures.makeGrayCGImage(pixels: &pixels, width: 64, height: 404)
        let top = SyntheticImageFixtures.crop(image, startRow: 0, height: 400)
        let bottom = SyntheticImageFixtures.crop(image, startRow: 4, height: 400)
        let match = OverlapDetector.detect(top: top, bottom: bottom)
        #expect(match.status == .matched)
        #expect(match.overlap == 396 && match.bestScore > 0.99)
    }

    @Test func emptyGraphHasNoImages() {
        let result = StitchGraphResolver.resolve(images: [], options: .init(),
                                                 canonicalSize: PixelSize(width: 64, height: 100),
                                                 progress: { _ in Issue.record("No work expected") })
        guard case .failure(.noImages) = result else {
            Issue.record("Empty input should not produce a chain")
            return
        }
    }

    @Test func inconsistentScrollbarGeometryLeavesPixelsAlone() throws {
        let space = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(data: nil, width: 64, height: 100, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: space,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 100))
        let base = try #require(ctx.makeImage())
        for height in [100, 101] {
            ScrollIndicatorRemover.clean(context: ctx, segments: [.init(image: base, overlap: 0)],
                                         scaledHeights: height == 100 ? [] : [100], overlaps: [0],
                                         totalHeight: height, colorSpace: space,
                                         protectedTopRows: 0, protectedBottomRows: 0)
        }
        let output = try #require(ctx.makeImage())
        #expect(SyntheticImageFixtures.grayPixels(base) == SyntheticImageFixtures.grayPixels(output))
    }
}
