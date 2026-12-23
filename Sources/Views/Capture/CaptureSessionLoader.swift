// SPDX-License-Identifier: AGPL-3.0-or-later
import Observation
import SwiftUI

/// Prepares a finished recording for the editor in place (keyframe extraction + fixed-bar
/// detection) so the studio can show progress on the shutter instead of a blank loading page.
/// Caches the prepared model per recording session so returning to the editor keeps edits.
@MainActor
@Observable
final class CaptureSessionLoader {
    private(set) var isProcessing = false
    private(set) var preparedModel: StitchViewModel?
    var errorMessage: String?

    @ObservationIgnored private var preparedToken: Int?
    @ObservationIgnored private var inFlightToken: Int?
    @ObservationIgnored private var task: Task<Void, Never>?

    func prepare(store: CaptureFrameStore, token: Int, onReady: @escaping () -> Void) {
        if preparedModel != nil, preparedToken == token {
            onReady()
            return
        }
        if isProcessing {
            guard inFlightToken != token else { return }
            task?.cancel()
            task = nil
            inFlightToken = nil
        }
        isProcessing = true
        inFlightToken = token
        task = Task { [weak self] in
            let model = StitchViewModel(autoSuggestCrop: true)
            await model.loadFromStore(store)
            await model.suggestFixedBarCropAsync()
            guard let self, !Task.isCancelled else { return }
            self.isProcessing = false
            self.task = nil
            self.inFlightToken = nil
            guard !model.images.isEmpty else {
                self.errorMessage = model.errorMessage ?? "采集到的帧无法解码，请重新录制。"
                return
            }
            self.preparedModel = model
            self.preparedToken = token
            onReady()
        }
    }

    /// Releases the cached view model when the editor is closed and idle so full-resolution
    /// frames do not sit in memory. Re-entering the editor reloads from disk on demand.
    func releasePreparedModel() {
        guard !isProcessing else { return }
        preparedModel = nil
        preparedToken = nil
    }

    func discard() {
        task?.cancel()
        task = nil
        inFlightToken = nil
        isProcessing = false
        preparedModel = nil
        preparedToken = nil
    }
}
