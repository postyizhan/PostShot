// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Prepares a finished recording for the editor in place (keyframe extraction + fixed-bar
/// detection) so the studio can show progress on the shutter instead of a blank loading page.
/// Caches the prepared model per recording session so returning to the editor keeps edits.
@MainActor
final class CaptureSessionLoader: ObservableObject {
    @Published private(set) var isProcessing = false
    @Published private(set) var preparedModel: StitchViewModel?
    @Published var errorMessage: String?

    private var preparedToken: Int?
    private var task: Task<Void, Never>?

    func prepare(store: CaptureFrameStore, token: Int, onReady: @escaping () -> Void) {
        if preparedModel != nil, preparedToken == token {
            onReady()
            return
        }
        guard !isProcessing else { return }
        isProcessing = true
        task = Task { [weak self] in
            let model = StitchViewModel(autoSuggestCrop: true)
            await model.loadFromStore(store)
            await model.suggestFixedBarCropAsync()
            guard let self, !Task.isCancelled else { return }
            self.isProcessing = false
            self.task = nil
            guard !model.images.isEmpty else {
                self.errorMessage = model.errorMessage ?? "采集到的帧无法解码，请重新录制。"
                return
            }
            self.preparedModel = model
            self.preparedToken = token
            onReady()
        }
    }

    func discard() {
        task?.cancel()
        task = nil
        isProcessing = false
        preparedModel = nil
        preparedToken = nil
    }
}
