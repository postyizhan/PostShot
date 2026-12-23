// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import CoreGraphics
import PhotosUI
import SwiftUI

extension StitchViewModel {
    func recompositeOutput(remapMarkup: Bool = true) {
        guard images.count >= 2, !isFullStitchInFlight else { return }
        guard let chain = cachedChain else {
            guard !isStitching else { return }
            stitch()
            return
        }
        activeCancelFlag?.withLock { $0 = true }
        activeCancelFlag = nil
        stitchGeneration &+= 1
        let expectedGen = stitchGeneration
        let targetTop = effectiveOutputTopCrop
        let targetBottom = effectiveOutputBottomCrop
        errorMessage = nil
        isShowingError = false
        isStitching = true
        engine.recomposite(
            chain: chain,
            outputTopFraction: targetTop,
            outputBottomFraction: targetBottom,
            removeScrollIndicator: removeScrollIndicator
        ) { [weak self] outcome in
            Task { @MainActor in
                guard let self, self.stitchGeneration == expectedGen else { return }
                self.isStitching = false
                self.handleRecompositeOutcome(
                    outcome,
                    fallbackChain: chain,
                    appliedOutputTop: targetTop,
                    remapMarkup: remapMarkup
                )
            }
        }
    }

    private func handleRecompositeOutcome(
        _ outcome: Result<StitchReport, StitchEngine.StitchError>,
        fallbackChain: StitchGraphResolver.ResolvedChain,
        appliedOutputTop: Float,
        remapMarkup: Bool
    ) {
        switch outcome {
        case .success(let report):
            let nextChain = report.resolvedChain ?? fallbackChain
            let oldHeight = result?.image.height ?? 0
            let newHeight = report.image.height
            let oldTopPixels = lastComposedTopPixels
            let newTopPixels = Self.composedTopPixels(for: nextChain, topFraction: appliedOutputTop)
            let deltaTopPixels = oldTopPixels - newTopPixels
            if remapMarkup, oldHeight > 0, newHeight > 0, (oldHeight != newHeight || deltaTopPixels != 0) {
                lastOutputCropDelta = (oldHeight: oldHeight, newHeight: newHeight, deltaTopPixels: deltaTopPixels)
                markup.remapVertically(oldHeight: oldHeight, newHeight: newHeight, deltaTopPixels: deltaTopPixels)
                markupRemapGeneration &+= 1
            }
            lastComposedTopPixels = newTopPixels
            cachedChain = nextChain
            let ids = Self.stitchedAssetIDs(for: report.segmentSpans, in: images)
            result = StitchResult(
                image: report.image,
                sourceAssetIdentifiers: ids,
                segmentSpans: report.segmentSpans
            )
        case .failure(.cancelled):
            break
        case .failure(let error):
            present(error: describe(error))
        }
    }

    func resetOutputCropToAutoDetected() async {
        guard images.count >= 2, !isFullStitchInFlight else { return }
        if cachedChain != nil {
            topCropFraction = alignmentTopCrop
            bottomCropFraction = alignmentBottomCrop
            headerMode = .none
            keepFooter = false
            recompositeOutput()
        } else {
            await suggestFixedBarCropAsync()
            guard !Task.isCancelled, images.count >= 2, !isFullStitchInFlight else { return }
            headerMode = .none
            keepFooter = false
            stitch()
        }
    }

    func makeEditSnapshot() -> EditRestoreSnapshot {
        EditRestoreSnapshot(
            images: images,
            result: result,
            cachedChain: cachedChain,
            alignmentTopCrop: alignmentTopCrop,
            alignmentBottomCrop: alignmentBottomCrop,
            topCropFraction: topCropFraction,
            bottomCropFraction: bottomCropFraction,
            headerMode: headerMode,
            keepFooter: keepFooter,
            stitchNotice: stitchNotice,
            lastComposedTopPixels: lastComposedTopPixels
        )
    }

    func restoreEditSnapshot(_ snapshot: EditRestoreSnapshot) {
        cancelInFlightStitch()
        if images.map(\.id) != snapshot.images.map(\.id) {
            images = snapshot.images
        }
        alignmentTopCrop = snapshot.alignmentTopCrop
        alignmentBottomCrop = snapshot.alignmentBottomCrop
        topCropFraction = snapshot.topCropFraction
        bottomCropFraction = snapshot.bottomCropFraction
        headerMode = snapshot.headerMode
        keepFooter = snapshot.keepFooter
        result = snapshot.result
        cachedChain = snapshot.cachedChain
        stitchNotice = snapshot.stitchNotice
        lastComposedTopPixels = snapshot.lastComposedTopPixels
        failedSeam = nil
        errorMessage = nil
        isShowingError = false
    }

    func handleStitchOutcome(
        _ outcome: Result<StitchReport, StitchEngine.StitchError>,
        appliedOutputTop: Float
    ) {
        switch outcome {
        case .success(let report):
            stitchNotice = formatNotice(report: report)
            let shouldReorder = report.orderAdjustment != .none
                && report.resolvedOrder.count == images.count
                && Set(report.resolvedOrder).count == images.count
            let orderedImages = shouldReorder ? report.resolvedOrder.map { images[$0] } : images
            let ids = Self.stitchedAssetIDs(for: report.segmentSpans, in: orderedImages)
            if let chain = report.resolvedChain {
                lastComposedTopPixels = Self.composedTopPixels(for: chain, topFraction: appliedOutputTop)
            } else {
                lastComposedTopPixels = 0
            }
            // Set result before mutating images so StitchEditorView.handleImagesChanged avoids a redundant re-stitch.
            result = StitchResult(
                image: report.image,
                sourceAssetIdentifiers: ids,
                segmentSpans: report.segmentSpans
            )
            if shouldReorder { images = orderedImages }
            cachedChain = report.resolvedChain
        case .failure(.cancelled):
            break
        case .failure(let error):
            cachedChain = nil
            result = nil
            if case .unsafeSeam(let seam) = error {
                failedSeam = seam
                errorMessage = describe(error)
            } else {
                present(error: describe(error))
            }
        }
    }

    // MARK: - Segment Editing & Seam Recovery

    /// Replaces the frame at `index` with a newly picked `PhotosPickerItem` and re-stitches.
    @discardableResult
    func replaceFrame(at index: Int, with item: PhotosPickerItem) async -> Bool {
        guard images.indices.contains(index), !isFullStitchInFlight else { return false }
        let expectedGen = stitchGeneration
        do {
            guard let decoded = try await decodePickerItem(item) else {
                guard stitchGeneration == expectedGen else { return false }
                present(error: "无法读取所选图片。")
                return false
            }
            guard stitchGeneration == expectedGen, !isFullStitchInFlight, images.indices.contains(index) else {
                return false
            }
            images[index] = decoded
            clearAnnotationsForStructuralChange()
            stitchNotice = nil
            if images.count >= 2 { stitch() }
            return true
        } catch {
            guard stitchGeneration == expectedGen else { return false }
            present(error: "替换图片失败：\(error.localizedDescription)")
            return false
        }
    }

    /// Removes the frame at `index` while keeping at least 2 frames, then re-stitches.
    @discardableResult
    func removeFrameInEditor(at index: Int) -> Bool {
        guard images.count > 2, images.indices.contains(index), !isFullStitchInFlight else { return false }
        images.remove(at: index)
        clearAnnotationsForStructuralChange()
        stitchNotice = nil
        stitch()
        return true
    }

    func removeFrameAndRetry(at index: Int) {
        guard images.indices.contains(index), !isFullStitchInFlight else { return }
        images.remove(at: index)
        clearAnnotationsForStructuralChange()
        refreshAutoCropAndStitchIfReady()
    }

    func trimLeadingFramesAndRetry(from startIndex: Int) {
        guard startIndex > 0, startIndex < images.count, !isFullStitchInFlight else { return }
        images = Array(images[startIndex...])
        clearAnnotationsForStructuralChange()
        refreshAutoCropAndStitchIfReady()
    }

    func trimTrailingFramesAndRetry(keepingUpTo endIndex: Int) {
        guard endIndex >= 0, endIndex < images.count - 1, !isFullStitchInFlight else { return }
        images = Array(images[0...endIndex])
        clearAnnotationsForStructuralChange()
        refreshAutoCropAndStitchIfReady()
    }

    func swapPairAndRetry() {
        guard images.count == 2, !isFullStitchInFlight else { return }
        images.swapAt(0, 1)
        clearAnnotationsForStructuralChange()
        refreshAutoCropAndStitchIfReady()
    }

    func reverseOrder() {
        guard images.count >= 2, !isFullStitchInFlight else { return }
        images.reverse()
    }

    func reverseAllAndRetry() {
        guard images.count >= 2, !isFullStitchInFlight else { return }
        images.reverse()
        clearAnnotationsForStructuralChange()
        refreshAutoCropAndStitchIfReady()
    }

    private func clearAnnotationsForStructuralChange() {
        guard markup.hasActiveAnnotations else { return }
        markup.clearAnnotations()
        annotationsClearedGeneration &+= 1
    }

    // MARK: - Coordinate & Metadata Helpers

    static func stitchedAssetIDs(for spans: [SegmentSpan], in sourceImages: [SelectedImage]) -> [String] {
        Array(Set(spans.compactMap(\.sourceIndex).compactMap { idx in
            sourceImages.indices.contains(idx) ? sourceImages[idx].assetIdentifier : nil
        }))
    }

    static func composedTopPixels(
        for chain: StitchGraphResolver.ResolvedChain,
        topFraction: Float
    ) -> Int {
        guard let raw = chain.firstRawImage, raw.height > 0 else { return 0 }
        let clampedTop = topFraction.isFinite ? max(0, min(topFraction, 0.45)) : 0
        let safeTop: Float
        if chain.baseSegments.count <= 1 {
            safeTop = clampedTop
        } else {
            let alignBottom = chain.alignmentBottomCrop.isFinite
                ? max(0, min(chain.alignmentBottomCrop, 0.49)) : 0
            let minCanonicalHeight = max(1, chain.baseSegments[1].overlap + 4)
            let canonicalWidth = chain.canonicalWidth > 0
                ? chain.canonicalWidth : (chain.baseSegments.first?.image.width ?? raw.width)
            let minRawHeight: Int
            if raw.width > 0, canonicalWidth > 0, raw.width != canonicalWidth {
                minRawHeight = Int((Float(minCanonicalHeight) * Float(raw.width) / Float(canonicalWidth)).rounded(.up))
            } else {
                minRawHeight = minCanonicalHeight
            }
            let oppositePixels = Int((Float(raw.height) * alignBottom).rounded(.down))
            let maxEdgePixels = max(0, raw.height - oppositePixels - minRawHeight)
            let maxFraction = Float(maxEdgePixels) / Float(raw.height)
            safeTop = min(clampedTop, max(0, maxFraction))
        }
        let rawTopPixels = Int((Float(raw.height) * safeTop).rounded(.down))
        let canonicalWidth = chain.canonicalWidth > 0 ? chain.canonicalWidth : raw.width
        if raw.width > 0, canonicalWidth > 0, raw.width != canonicalWidth {
            return Int((CGFloat(rawTopPixels) * CGFloat(canonicalWidth) / CGFloat(raw.width)).rounded())
        }
        return rawTopPixels
    }
}
