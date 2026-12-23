// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import Observation
import PhotosUI
import CoreGraphics
import os

/// Wraps a stitched `CGImage` along with source metadata and segment spans.
struct StitchResult: Identifiable {
    let id = UUID()
    let image: CGImage
    /// De-duplicated PHAsset local identifiers of the images that were stitched.
    let sourceAssetIdentifiers: [String]
    /// Normalized top-down vertical spans occupied by each stitched segment.
    let segmentSpans: [SegmentSpan]

    init(image: CGImage, sourceAssetIdentifiers: [String], segmentSpans: [SegmentSpan] = []) {
        self.image = image
        self.sourceAssetIdentifiers = sourceAssetIdentifiers
        self.segmentSpans = segmentSpans
    }
}

/// Owns selection, loading, auto-crop detection, backfill source, markup, and stitching state.
@MainActor
@Observable
final class StitchViewModel {
    struct EditRestoreSnapshot {
        let images: [SelectedImage]
        let result: StitchResult?
        let cachedChain: StitchGraphResolver.ResolvedChain?
        let alignmentTopCrop: Float
        let alignmentBottomCrop: Float
        let topCropFraction: Float
        let bottomCropFraction: Float
        let headerMode: HeaderKeepMode
        let keepFooter: Bool
        let stitchNotice: String?
        let lastComposedTopPixels: Int
    }

    var pickerItems: [PhotosPickerItem] = [] {
        didSet { loadPickedItems() }
    }
    var images: [SelectedImage] = [] {
        didSet {
            stitchGeneration &+= 1
            cachedChain = nil
            failedSeam = nil
        }
    }
    var isStitching = false
    var progress: Double = 0
    var result: StitchResult?
    var markup = EditorMarkupState()

    var alignmentTopCrop: Float = 0
    var alignmentBottomCrop: Float = 0
    var topCropFraction: Float = 0
    var bottomCropFraction: Float = 0
    var headerMode: HeaderKeepMode = .none
    var keepFooter: Bool = false
    var removeScrollIndicator: Bool = true

    var isShowingError = false
    var errorMessage: String?
    var failedSeam: StitchSeam?
    var stitchNotice: String?
    var lastOutputCropDelta: (oldHeight: Int, newHeight: Int, deltaTopPixels: Int)?
    var markupRemapGeneration = 0
    var annotationsClearedGeneration = 0
    @ObservationIgnored var cachedChain: StitchGraphResolver.ResolvedChain?

    var effectiveOutputTopCrop: Float {
        switch headerMode {
        case .none:
            return topCropFraction
        case .navBarOnly:
            return min(alignmentTopCrop, FixedBarDetector.recordingStatusBandFloor)
        case .full:
            return 0
        }
    }

    var effectiveOutputBottomCrop: Float {
        keepFooter ? 0 : bottomCropFraction
    }

    @ObservationIgnored let engine = StitchEngine()
    @ObservationIgnored let autoSuggestCrop: Bool
    @ObservationIgnored var lastSuggestedCrop: (top: Float, bottom: Float)?
    @ObservationIgnored var isRecordingSource = false
    @ObservationIgnored var recordingStore: CaptureFrameStore?
    @ObservationIgnored var stitchGeneration = 0
    @ObservationIgnored var isFullStitchInFlight = false
    @ObservationIgnored var activeCancelFlag: OSAllocatedUnfairLock<Bool>?
    @ObservationIgnored var lastComposedTopPixels = 0
    @ObservationIgnored var loadTask: Task<Void, Never>?
    @ObservationIgnored var cropTask: Task<Void, Never>?

    init(autoSuggestCrop: Bool = false) {
        self.autoSuggestCrop = autoSuggestCrop
    }

    // MARK: - Selection

    func clear() {
        loadTask?.cancel()
        cancelInFlightStitch()
        pickerItems = []
        images = []
        resetSessionState()
        lastSuggestedCrop = nil
        recordingStore = nil
    }

    /// Seeds already-decoded canonical images, preserving their validated order.
    func load(decodedImages: [SelectedImage]) {
        cancelInFlightStitch()
        isRecordingSource = false
        recordingStore = nil
        resetSessionState()
        images = decodedImages
    }

    func notePreExcluded(indices: [Int]) {
        guard !indices.isEmpty else { return }
        let labels = indices.map { String($0 + 1) }.joined(separator: "、")
        stitchNotice = "已自动排除第 \(labels) 张不衔接截图"
    }

    /// Loads sparse primary keyframes from `CaptureFrameStore` while retaining the full disk pool
    /// so `StitchEngine` can backfill intermediate frames on demand.
    func loadFromStore(_ store: CaptureFrameStore) async {
        let indices = await Task.detached(priority: .userInitiated) {
            store.selectPrimaryIndices()
        }.value
        let outcome = await store.loadSelectedImages(at: indices, maxConcurrency: 4)
        isRecordingSource = true
        recordingStore = store
        applyLoadedFrames(outcome.loaded, failedIndices: outcome.failedIndices, prefix: "采集帧")
    }

    func applyLoadedFrames(_ loaded: [SelectedImage], failedIndices: [Int], prefix: String) {
        cancelInFlightStitch()
        resetSessionState()
        guard failedIndices.isEmpty else {
            images = []
            present(error: failedLoadMessage(prefix: prefix, indices: failedIndices))
            return
        }
        images = loaded
    }

    private func resetSessionState() {
        alignmentTopCrop = 0
        alignmentBottomCrop = 0
        topCropFraction = 0
        bottomCropFraction = 0
        headerMode = .none
        keepFooter = false
        markup = EditorMarkupState()
        cachedChain = nil
        result = nil
        failedSeam = nil
        errorMessage = nil
        stitchNotice = nil
        isShowingError = false
        lastSuggestedCrop = nil
        lastComposedTopPixels = 0
        lastOutputCropDelta = nil
    }

    func suggestFixedBarCropAsync() async {
        guard images.count >= 2 else { return }
        let expectedGen = stitchGeneration
        let cgImages = images.map(\.cgImage)
        let floor = minimumTopCrop
        let suggestion = await Task.detached(priority: .userInitiated) {
            FixedBarDetector.detectFractions(cgImages, minimumTopFraction: floor)
        }.value
        guard stitchGeneration == expectedGen else { return }
        applySuggestedCrop(suggestion)
    }

    private var minimumTopCrop: Float {
        isRecordingSource ? FixedBarDetector.recordingStatusBandFloor : 0
    }

    func applyDetectedFixedBarCrop(top: Float, bottom: Float) {
        applySuggestedCrop((top: top, bottom: bottom))
    }

    private func applySuggestedCrop(_ suggestion: (top: Float, bottom: Float)) {
        alignmentTopCrop = suggestion.top
        alignmentBottomCrop = suggestion.bottom
        topCropFraction = suggestion.top
        bottomCropFraction = suggestion.bottom
        lastSuggestedCrop = suggestion
    }

    func refreshAutoCropAndStitchIfReady() {
        guard images.count >= 2 else { return }
        let shouldRefresh = autoSuggestCrop && (lastSuggestedCrop.map {
            abs(topCropFraction - $0.top) < 1e-4 && abs(bottomCropFraction - $0.bottom) < 1e-4
        } ?? true)
        cropTask?.cancel()
        cropTask = Task {
            let expectedGen = stitchGeneration
            if shouldRefresh { await suggestFixedBarCropAsync() }
            guard !Task.isCancelled, stitchGeneration == expectedGen, images.count >= 2 else { return }
            stitch()
        }
    }

    private func loadPickedItems() {
        loadTask?.cancel()
        let items = pickerItems
        guard !items.isEmpty else {
            images = []
            stitchNotice = nil
            return
        }

        loadTask = Task {
            var loaded: [SelectedImage] = []
            var failedIndices: [Int] = []
            for (index, item) in items.enumerated() {
                guard !Task.isCancelled else { return }
                do {
                    if let decoded = try await decodePickerItem(item) {
                        loaded.append(decoded)
                    } else {
                        failedIndices.append(index)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    failedIndices.append(index)
                }
            }
            guard !Task.isCancelled, items == self.pickerItems else { return }
            isRecordingSource = false
            recordingStore = nil
            applyLoadedFrames(loaded, failedIndices: failedIndices, prefix: "所选图片")
            if autoSuggestCrop, failedIndices.isEmpty, loaded.count >= 2 {
                await suggestFixedBarCropAsync()
            }
        }
    }

    func decodePickerItem(_ item: PhotosPickerItem) async throws -> SelectedImage? {
        guard let data = try await item.loadTransferable(type: Data.self) else { return nil }
        let assetID = item.itemIdentifier
        return try await Task.detached(priority: .userInitiated) {
            try ImageDecoder.decode(data, assetIdentifier: assetID)
        }.value
    }

    // MARK: - Stitching

    func stitch() {
        guard images.count >= 2, !isFullStitchInFlight else { return }
        activeCancelFlag?.withLock { $0 = true }
        let cancelFlag = OSAllocatedUnfairLock(initialState: false)
        activeCancelFlag = cancelFlag
        stitchGeneration &+= 1
        let expectedGen = stitchGeneration
        result = nil
        failedSeam = nil
        errorMessage = nil
        isShowingError = false
        isStitching = true
        isFullStitchInFlight = true
        progress = 0

        let options = makeStitchOptions(cancelFlag: cancelFlag)
        let targetTop = effectiveOutputTopCrop
        let cgImages = images.map(\.cgImage)

        engine.stitchWithReport(images: cgImages, options: options) { [weak self] value in
            Task { @MainActor in
                guard let self, self.stitchGeneration == expectedGen else { return }
                self.progress = value
            }
        } completion: { [weak self] outcome in
            Task { @MainActor in
                guard let self, self.stitchGeneration == expectedGen else { return }
                self.isStitching = false
                self.isFullStitchInFlight = false
                self.activeCancelFlag = nil
                self.handleStitchOutcome(outcome, appliedOutputTop: targetTop)
            }
        }
    }

    private func makeStitchOptions(cancelFlag: OSAllocatedUnfairLock<Bool>) -> StitchEngine.Options {
        var options = StitchEngine.Options()
        options.topCropFraction = alignmentTopCrop
        options.bottomCropFraction = alignmentBottomCrop
        options.outputTopFraction = effectiveOutputTopCrop
        options.outputBottomFraction = effectiveOutputBottomCrop
        options.headerMode = headerMode
        options.keepFooter = keepFooter
        options.removeScrollIndicator = removeScrollIndicator
        options.autoDetectScrollDirection = true
        options.allowAutoReorder = !isRecordingSource
        options.maxTrailingOutliers = isRecordingSource ? 12 : nil
        options.preferSparseKeyframes = isRecordingSource
        options.isCancelled = { cancelFlag.withLock { $0 } }
        if let store = recordingStore {
            let indices = images.compactMap(\.poolIndex)
            if indices.count == images.count {
                options.backfill = FrameBackfillSource(
                    poolIndices: indices,
                    loadFrame: { store.loadCGImage(at: $0) }
                )
            }
        }
        return options
    }

    func cancelInFlightStitch() {
        cropTask?.cancel()
        activeCancelFlag?.withLock { $0 = true }
        activeCancelFlag = nil
        stitchGeneration &+= 1
        isStitching = false
        isFullStitchInFlight = false
    }

    // MARK: - Errors

    func present(error: String) {
        errorMessage = error
        isShowingError = true
    }
}
