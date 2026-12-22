// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

// MARK: - State & Actions

extension StitchEditorView {
    var previewItemBinding: Binding<PreviewIndexBox?> {
        Binding(get: { previewSingleIndex.map(PreviewIndexBox.init(index:)) }, set: { previewSingleIndex = $0?.index })
    }

    var currentCropState: EditorCropState {
        EditorCropState(
            topCropFraction: model.topCropFraction,
            bottomCropFraction: model.bottomCropFraction,
            headerMode: model.headerMode,
            keepFooter: model.keepFooter
        )
    }

    var currentEditorSnapshot: EditorStateSnapshot { EditorStateSnapshot(crop: currentCropState, markup: markup) }
    var currentOutputCrop: OutputCropParams { OutputCropParams(top: model.effectiveOutputTopCrop, bottom: model.effectiveOutputBottomCrop) }

    var hasCropEditsInSession: Bool {
        guard let snap = editSnapshot else { return false }
        return currentCropState != snap.cropState || model.images.map(\.id) != snap.imageIDs
    }

    var hasEditsInSession: Bool {
        guard let snap = editSnapshot else { return false }
        return hasCropEditsInSession || markup.hasMarkupChanges(comparedTo: snap.markup) || markup.hasBeautifyChanges(comparedTo: snap.markup)
    }

    var modifiedEditTabs: Set<EditorPrimaryTab> {
        guard let snap = editSnapshot else { return [] }
        var tabs: Set<EditorPrimaryTab> = []
        if hasCropEditsInSession { tabs.insert(.crop) }
        if markup.hasMarkupChanges(comparedTo: snap.markup) { tabs.insert(.markup) }
        if markup.hasBeautifyChanges(comparedTo: snap.markup) { tabs.insert(.beautify) }
        return tabs
    }

    func runInitialSetup() async {
        model.removeScrollIndicator = settings.removeScrollIndicatorByDefault
        guard !didRunInitialStitch else { return }
        didRunInitialStitch = true
        markup.applyBeautify(settings.beautifyPreferences)
        if let existing = model.result, displayResultImage == nil { handleResultChange(existing.id) }
        else if model.images.count >= 2 && model.result == nil && model.failedSeam == nil && !model.isStitching {
            if model.alignmentTopCrop == 0 && model.alignmentBottomCrop == 0
                && model.topCropFraction == 0 && model.bottomCropFraction == 0 {
                await model.suggestFixedBarCropAsync()
            }
            model.stitch()
        }
    }

    func enterEditMode() {
        let initial = currentEditorSnapshot
        editSnapshot = EditSessionSnapshot(
            restore: model.makeEditSnapshot(),
            cropState: initial.crop,
            imageIDs: model.images.map(\.id),
            markup: initial.markup
        )
        undoStack.reset(to: initial)
        lastComposedOutputCrop = currentOutputCrop
        editTab = .crop; cropTab = .top; isChromeHidden = false
        didShowDrawHintInSession = false
        beautifyMode = BeautifyPresetMode.matching(markup.beautifyPreferences)
        redactController.preparePreviewLayersIfNeeded(for: displayResultImage)
        withAnimation(AppleMotion.snappy) { mode = .edit }
    }

    func handleEditCancel() {
        if hasEditsInSession { showDiscardConfirm = true } else { exitEditMode(applyChanges: false) }
    }

    func exitEditMode(applyChanges: Bool) {
        if applyChanges {
            settings.beautifyPreferences = markup.beautifyPreferences
        } else if let snap = editSnapshot {
            isApplyingUndoRedo = true; model.restoreEditSnapshot(snap.restore); markup = snap.markup; isApplyingUndoRedo = false
        }
        let needsRecomposite = applyChanges && model.failedSeam == nil && (lastComposedOutputCrop != currentOutputCrop || model.result == nil)
        editSnapshot = nil; lastComposedOutputCrop = nil; isDraggingCrop = false
        withAnimation(AppleMotion.snappy) { mode = .preview }
        if needsRecomposite, model.images.count >= 2, (model.cachedChain != nil || !model.isStitching) { model.recompositeOutput() }
    }

    func recordUndoIfNeeded() {
        guard mode == .edit, !isApplyingUndoRedo, !isDraggingCrop else { return }
        undoStack.record(currentEditorSnapshot)
    }

    func performUndo() { if let snap = undoStack.undo() { applyUndoRedoSnapshot(snap) } }
    func performRedo() { if let snap = undoStack.redo() { applyUndoRedoSnapshot(snap) } }

    func applyUndoRedoSnapshot(_ snap: EditorStateSnapshot) {
        isApplyingUndoRedo = true
        model.topCropFraction = snap.crop.topCropFraction; model.bottomCropFraction = snap.crop.bottomCropFraction
        model.headerMode = snap.crop.headerMode; model.keepFooter = snap.crop.keepFooter; markup = snap.markup
        if beautifyMode != .custom {
            beautifyMode = BeautifyPresetMode.matching(snap.markup.beautifyPreferences)
        }
        Task { @MainActor in
            isApplyingUndoRedo = false
            if editTab != .crop || cropTab == .segments { recompositeIfOutputCropDirty() }
        }
    }

    func copyRenderedResult() async {
        guard let cgImage = model.result?.image, !isCopyingImage else { return }
        isCopyingImage = true; defer { isCopyingImage = false }
        let currentMarkup = markup
        let feedback = FeedbackManager(hapticsEnabled: settings.hapticsEnabled)
        do {
            let rendered = try await Task.detached(priority: .userInitiated) {
                try MarkupExportRenderer.renderOrThrow(baseImage: cgImage, markup: currentMarkup)
            }.value
            UIPasteboard.general.image = UIImage(cgImage: rendered)
            feedback.success(); showToast("已拷贝到剪贴板", isError: false)
        } catch {
            feedback.error(); showToast("拷贝失败：\(error.localizedDescription)", isError: true)
        }
    }

    func showToast(_ message: String, isError: Bool, systemImage: String? = nil) {
        toastTask?.cancel()
        withAnimation(AppleMotion.snappy) {
            toastMessage = message
            toastIsError = isError
            toastSystemImage = systemImage
        }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(AppleMotion.gentle) { toastMessage = nil; toastSystemImage = nil }
        }
    }

    func showDrawHintIfNeeded() {
        guard isDrawingToolActive, !didShowDrawHintInSession else { return }
        didShowDrawHintInSession = true
        showToast("单指标注 · 双指滚动", isError: false, systemImage: "hand.draw")
    }

    func recompositeIfOutputCropDirty() {
        guard let last = lastComposedOutputCrop, last != currentOutputCrop,
              model.images.count >= 2, (model.cachedChain != nil || !model.isStitching) else { return }
        lastComposedOutputCrop = currentOutputCrop; model.recompositeOutput()
    }

    func handleFramesSheetDismiss() {
        let snap = framesSnapshot; framesSnapshot = nil
        if let snap, snap != model.images.map(\.id), model.images.count >= 2, !model.isStitching { model.stitch() }
        if let idx = pendingPreviewIndex { pendingPreviewIndex = nil; previewSingleIndex = idx }
    }

    func handleImagesChanged() {
        selectedIndex = min(selectedIndex, max(0, model.images.count - 1))
        if model.images.count < 2 { model.result = nil; return }
        if mode != .edit, !showFramesSheet, model.result == nil, !model.isStitching, model.failedSeam == nil { model.stitch() }
    }

    func handleStitchingFinished(_ stitching: Bool) {
        guard !stitching else { return }
        let feedback = FeedbackManager(hapticsEnabled: settings.hapticsEnabled)
        if model.result != nil { feedback.success() }
        else if model.failedSeam != nil || model.isShowingError { feedback.error() }
    }

    func handleResultChange(_ newID: UUID?) {
        displayTask?.cancel()
        redactController.resetForNewResult()
        if !markup.autoRedactRegions.isEmpty { markup.autoRedactRegions.removeAll() }
        guard newID != nil, let cgImage = model.result?.image else { displayResultImage = nil; return }
        displayTask = Task {
            let rendered = await EditorDisplayImageRenderer.makeDisplayImage(for: cgImage)
            guard !Task.isCancelled else { return }
            displayResultImage = rendered
            if mode == .edit {
                redactController.preparePreviewLayersIfNeeded(for: rendered)
                if editTab == .markup, activeMarkupTool == .redact, markup.redactMode == .auto {
                    runAutoRedactScan(force: false)
                }
            }
        }
    }

    func runAutoRedactScan(force: Bool) {
        redactController.triggerAutoScan(
            for: model.result,
            existingRegions: markup.autoRedactRegions,
            force: force,
            currentTargets: { markup.autoRedactTargets },
            applyRegions: { markup.autoRedactRegions = $0 }
        )
    }

    func handleDeleteImage(at idx: Int) {
        guard model.images.indices.contains(idx) else { return }
        model.cancelInFlightStitch()
        model.images.remove(at: idx); selectedIndex = min(selectedIndex, max(0, model.images.count - 1))
        if model.images.isEmpty { previewSingleIndex = nil }
        if model.images.count >= 2 { model.stitch() }
    }

    func commitSticker() {
        let trimmed = pendingStickerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetID = editingStickerID; pendingStickerText = ""; editingStickerID = nil
        guard !trimmed.isEmpty else { return }
        if let targetID { markup.updateSticker(id: targetID, text: trimmed, color: markup.textColor, hasBackground: markup.textHasBackground) }
        else { markup.addSticker(text: trimmed, normalizedCenter: viewportTracker.normalizedCenter) }
        activeMarkupTool = .text
    }
}
