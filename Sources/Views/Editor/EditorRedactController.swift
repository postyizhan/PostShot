// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import Observation
import UIKit

/// Orchestrates off-main-thread CoreImage preview layer precomputation and Vision auto-redaction scans.
@MainActor
@Observable
final class EditorRedactController {
    private(set) var mosaicPreviewImage: UIImage?
    private(set) var blurPreviewImage: UIImage?
    private(set) var isScanningRedact: Bool = false
    private(set) var lastScanWarning: String?

    @ObservationIgnored private var lastPreviewImageID: ObjectIdentifier?
    @ObservationIgnored private var lastScannedResultID: UUID?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var scanTask: Task<Void, Never>?

    func cancelAll() {
        previewTask?.cancel()
        previewTask = nil
        scanTask?.cancel()
        scanTask = nil
        isScanningRedact = false
    }

    func resetForNewResult() {
        cancelAll()
        mosaicPreviewImage = nil
        blurPreviewImage = nil
        lastPreviewImageID = nil
        lastScannedResultID = nil
        lastScanWarning = nil
    }

    /// Precomputes pixelated and blurred preview layers off the main thread for `displayImage`.
    func preparePreviewLayersIfNeeded(for displayImage: UIImage?) {
        guard let displayImage, let cgImage = displayImage.cgImage else {
            previewTask?.cancel()
            mosaicPreviewImage = nil
            blurPreviewImage = nil
            lastPreviewImageID = nil
            return
        }
        let imageID = ObjectIdentifier(displayImage)
        guard lastPreviewImageID != imageID else { return }

        previewTask?.cancel()
        let scale = displayImage.scale
        let orientation = displayImage.imageOrientation

        previewTask = Task {
            let cache = await Task.detached(priority: .userInitiated) {
                RedactedLayerCache(baseImage: cgImage)
            }.value
            guard !Task.isCancelled else { return }
            mosaicPreviewImage = cache.pixelated.map { UIImage(cgImage: $0, scale: scale, orientation: orientation) }
            blurPreviewImage = cache.blurred.map { UIImage(cgImage: $0, scale: scale, orientation: orientation) }
            lastPreviewImageID = imageID
        }
    }

    /// Runs Vision auto-redaction on `result.image` when entering auto mode or manually rescanning.
    func triggerAutoScan(
        for result: StitchResult?,
        existingRegions: [AutoRedactRegion],
        force: Bool,
        currentTargets: @escaping () -> Set<AutoRedactCategory>,
        applyRegions: @escaping ([AutoRedactRegion]) -> Void
    ) {
        guard let result else { return }
        if !force {
            guard !isScanningRedact, lastScannedResultID != result.id, existingRegions.isEmpty else { return }
        }
        scanTask?.cancel()
        isScanningRedact = true
        lastScanWarning = nil
        let targetResultID = result.id
        let cgImage = result.image

        scanTask = Task {
            let scanResult = await AutoRedactDetector.scan(in: cgImage)
            // A replacement scan may already own the loading indicator.
            guard !Task.isCancelled else { return }
            var regions = scanResult.regions
            lastScanWarning = scanResult.failedBandCount > 0 ? "部分区域识别失败，请手动检查" : nil
            let targets = currentTargets()
            for idx in regions.indices {
                regions[idx].isEnabled = targets.contains(regions[idx].category)
            }
            lastScannedResultID = targetResultID
            isScanningRedact = false
            applyRegions(regions)
        }
    }
}
