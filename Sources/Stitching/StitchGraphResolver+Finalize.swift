// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation

extension StitchGraphResolver {

    struct ResolvedChain: Sendable {
        let segments: [ImageCompositor.Segment]
        let baseSegments: [ImageCompositor.Segment]
        let skippedIndices: [Int]
        let backfilledCount: Int
        let preservedTopRows: Int
        let preservedBottomRows: Int
        let orderAdjustment: OrderAdjustment
        let resolvedOrder: [Int]
        let backtrackSkippedCount: Int
        let firstRawImage: CGImage?
        let lastRawImage: CGImage?
        let alignmentTopCrop: Float
        let alignmentBottomCrop: Float
        let canonicalWidth: Int

        init(
            segments: [ImageCompositor.Segment],
            skippedIndices: [Int],
            backfilledCount: Int,
            preservedTopRows: Int,
            preservedBottomRows: Int,
            orderAdjustment: OrderAdjustment,
            resolvedOrder: [Int],
            backtrackSkippedCount: Int,
            baseSegments: [ImageCompositor.Segment]? = nil,
            firstRawImage: CGImage? = nil,
            lastRawImage: CGImage? = nil,
            alignmentTopCrop: Float = 0,
            alignmentBottomCrop: Float = 0,
            canonicalWidth: Int = 0
        ) {
            self.segments = segments
            self.baseSegments = baseSegments ?? segments
            self.skippedIndices = skippedIndices
            self.backfilledCount = backfilledCount
            self.preservedTopRows = preservedTopRows
            self.preservedBottomRows = preservedBottomRows
            self.orderAdjustment = orderAdjustment
            self.resolvedOrder = resolvedOrder
            self.backtrackSkippedCount = backtrackSkippedCount
            self.firstRawImage = firstRawImage
            self.lastRawImage = lastRawImage
            self.alignmentTopCrop = alignmentTopCrop
            self.alignmentBottomCrop = alignmentBottomCrop
            self.canonicalWidth = canonicalWidth
        }

        func withOrder(_ adjustment: OrderAdjustment, resolvedOrder: [Int]) -> ResolvedChain {
            ResolvedChain(
                segments: segments,
                skippedIndices: skippedIndices,
                backfilledCount: backfilledCount,
                preservedTopRows: preservedTopRows,
                preservedBottomRows: preservedBottomRows,
                orderAdjustment: adjustment,
                resolvedOrder: resolvedOrder,
                backtrackSkippedCount: backtrackSkippedCount,
                baseSegments: baseSegments,
                firstRawImage: firstRawImage,
                lastRawImage: lastRawImage,
                alignmentTopCrop: alignmentTopCrop,
                alignmentBottomCrop: alignmentBottomCrop,
                canonicalWidth: canonicalWidth
            )
        }
    }

    static func finalizeChain(
        kept: [KeptNode],
        skipped: [Int],
        backfilled: Int,
        ctx: Context,
        orderAdjustment: OrderAdjustment,
        resolvedOrder: [Int],
        backtrackSkippedCount: Int
    ) -> ResolvedChain {
        let firstTop: Float
        switch ctx.options.headerMode {
        case .full:
            firstTop = 0
        case .navBarOnly:
            firstTop = min(ctx.options.topCropFraction, FixedBarDetector.recordingStatusBandFloor)
        case .none:
            firstTop = ctx.options.topCropFraction
        }
        let lastBottom: Float = ctx.options.keepFooter ? 0 : ctx.options.bottomCropFraction
        let baseSegments = kept.map {
            ImageCompositor.Segment(image: $0.node.image, overlap: $0.overlap, sourceIndex: $0.node.sourceIndex)
        }
        guard !kept.isEmpty else {
            return ResolvedChain(
                segments: baseSegments,
                skippedIndices: skipped,
                backfilledCount: backfilled,
                preservedTopRows: 0,
                preservedBottomRows: 0,
                orderAdjustment: orderAdjustment,
                resolvedOrder: resolvedOrder,
                backtrackSkippedCount: backtrackSkippedCount,
                baseSegments: baseSegments,
                alignmentTopCrop: ctx.options.topCropFraction,
                alignmentBottomCrop: ctx.options.bottomCropFraction,
                canonicalWidth: ctx.canonicalSize.width
            )
        }
        let recropped = applyEdgeRecrops(
            baseSegments: baseSegments,
            kept: kept,
            firstTop: firstTop,
            lastBottom: lastBottom,
            ctx: ctx
        )
        let topRows = extraPreservedRows(
            rawImage: kept[0].node.rawImage,
            baseCrop: ctx.options.topCropFraction,
            keptCrop: recropped.appliedFirstTop,
            canonicalWidth: ctx.canonicalSize.width
        )
        let bottomRows = extraPreservedRows(
            rawImage: kept[kept.count - 1].node.rawImage,
            baseCrop: ctx.options.bottomCropFraction,
            keptCrop: recropped.appliedLastBottom,
            canonicalWidth: ctx.canonicalSize.width
        )
        return ResolvedChain(
            segments: recropped.segments,
            skippedIndices: skipped,
            backfilledCount: backfilled,
            preservedTopRows: topRows,
            preservedBottomRows: bottomRows,
            orderAdjustment: orderAdjustment,
            resolvedOrder: resolvedOrder,
            backtrackSkippedCount: backtrackSkippedCount,
            baseSegments: baseSegments,
            firstRawImage: kept.first?.node.rawImage,
            lastRawImage: kept.last?.node.rawImage,
            alignmentTopCrop: ctx.options.topCropFraction,
            alignmentBottomCrop: ctx.options.bottomCropFraction,
            canonicalWidth: ctx.canonicalSize.width
        )
    }

    private static func applyEdgeRecrops(
        baseSegments: [ImageCompositor.Segment],
        kept: [KeptNode],
        firstTop: Float,
        lastBottom: Float,
        ctx: Context
    ) -> (segments: [ImageCompositor.Segment], appliedFirstTop: Float, appliedLastBottom: Float) {
        var segments = baseSegments
        let alignTop = ctx.options.topCropFraction
        let alignBottom = ctx.options.bottomCropFraction
        let single = kept.count == 1
        let firstBottom = single ? lastBottom : alignBottom
        var appliedFirstTop = alignTop
        var appliedLastBottom = alignBottom

        if firstTop != alignTop || firstBottom != alignBottom,
           let recropped = try? ImageNormalizer.crop(
               kept[0].node.rawImage, topFraction: firstTop, bottomFraction: firstBottom
           ) {
            segments[0] = ImageCompositor.Segment(image: recropped, overlap: 0, sourceIndex: kept[0].node.sourceIndex)
            appliedFirstTop = firstTop
            if single { appliedLastBottom = firstBottom }
        }
        if !single, lastBottom != alignBottom,
           let recropped = try? ImageNormalizer.crop(
               kept[kept.count - 1].node.rawImage, topFraction: alignTop, bottomFraction: lastBottom
           ) {
            let lastIdx = kept.count - 1
            segments[lastIdx] = ImageCompositor.Segment(
                image: recropped, overlap: kept[lastIdx].overlap, sourceIndex: kept[lastIdx].node.sourceIndex
            )
            appliedLastBottom = lastBottom
        }
        return (segments, appliedFirstTop, appliedLastBottom)
    }

    static func extraPreservedRows(
        rawImage: CGImage, baseCrop: Float, keptCrop: Float, canonicalWidth: Int
    ) -> Int {
        let clampedBase = baseCrop.isFinite ? max(0, min(baseCrop, 0.49)) : 0
        let clampedKept = keptCrop.isFinite ? max(0, min(keptCrop, 0.49)) : 0
        let basePixels = Int((Float(rawImage.height) * clampedBase).rounded(.down))
        let keptPixels = Int((Float(rawImage.height) * clampedKept).rounded(.down))
        let delta = max(0, basePixels - keptPixels)
        guard rawImage.width > 0, canonicalWidth > 0, rawImage.width != canonicalWidth else {
            return delta
        }
        return Int((Float(delta) * Float(canonicalWidth) / Float(rawImage.width)).rounded())
    }
}
