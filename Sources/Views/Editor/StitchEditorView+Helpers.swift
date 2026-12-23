// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Presentations

extension StitchEditorView {
    func applyPresentations<V: View>(to content: V) -> some View {
        content
            .sheet(isPresented: $showFramesSheet, onDismiss: handleFramesSheetDismiss) { framesSheetContent }
            .sheet(item: previewItemBinding) {
                SingleImagePreviewView(
                    initialIndex: $0.index,
                    images: model.images,
                    onDelete: handleDeleteImage(at:)
                )
            }
            .sheet(item: $exportResult) { exportSheetContent(for: $0) }
            .alert("拼接失败", isPresented: $model.isShowingError, presenting: model.errorMessage) { _ in
                Button("好", role: .cancel) {}
            } message: { Text($0) }
            .alert(editingStickerID == nil ? "添加文字贴纸" : "编辑文字贴纸", isPresented: $showTextPrompt) {
                stickerPromptActions
            } message: {
                Text(editingStickerID == nil ? "添加后可在画布上拖动位置" : "修改文字并应用当前文字样式")
            }
            .confirmationDialog(
                "有尚未导出的编辑",
                isPresented: $showUnsavedLeaveConfirm,
                titleVisibility: .visible
            ) {
                Button("放弃并退出", role: .destructive) { closeEditor() }
                Button("继续编辑", role: .cancel) {}
            } message: {
                Text("返回将丢失本次未导出的裁剪、标注或美化修改。")
            }
    }

    var framesSheetContent: some View {
        SourceFramesSheet(
            model: model,
            selectedIndex: $selectedIndex,
            allowReselectPicker: allowReselectPicker
        ) {
            pendingPreviewIndex = $0
            showFramesSheet = false
        }
    }

    func exportSheetContent(for result: StitchResult) -> some View {
        ExportSheetView(
            image: result.image,
            sourceAssetIdentifiers: result.sourceAssetIdentifiers,
            markup: model.markup,
            onExportSucceeded: {
                hasUnexportedEdits = false
                onExportSucceeded?()
            }
        )
        .environment(settings)
    }

    @ViewBuilder
    var stickerPromptActions: some View {
        TextField("输入贴纸文字", text: $pendingStickerText)
        Button("取消", role: .cancel) {
            pendingStickerText = ""
            editingStickerID = nil
        }
        Button(editingStickerID == nil ? "添加" : "保存") { commitSticker() }
    }
}

// MARK: - State & Actions

extension StitchEditorView {
    var previewItemBinding: Binding<PreviewIndexBox?> {
        Binding(
            get: { previewSingleIndex.map(PreviewIndexBox.init(index:)) },
            set: { previewSingleIndex = $0?.index }
        )
    }

    var hasUnsavedLeaveGuard: Bool {
        !allowReselectPicker && hasUnexportedEdits
    }

    var currentCropState: EditorCropState {
        EditorCropState(
            topCropFraction: model.topCropFraction,
            bottomCropFraction: model.bottomCropFraction,
            headerMode: model.headerMode,
            keepFooter: model.keepFooter
        )
    }

    var currentEditorSnapshot: EditorStateSnapshot {
        EditorStateSnapshot(crop: currentCropState, markup: model.markup)
    }

    var currentOutputCrop: OutputCropParams {
        OutputCropParams(top: model.effectiveOutputTopCrop, bottom: model.effectiveOutputBottomCrop)
    }

    var hasCropEditsInSession: Bool {
        guard let snap = editSnapshot else { return false }
        return currentCropState != snap.cropState || model.images.map(\.id) != snap.imageIDs
    }

    var hasEditsInSession: Bool {
        guard let snap = editSnapshot else { return false }
        return hasCropEditsInSession
            || model.markup.hasMarkupChanges(comparedTo: snap.markup)
            || model.markup.hasBeautifyChanges(comparedTo: snap.markup)
    }

    var modifiedEditTabs: Set<EditorPrimaryTab> {
        guard let snap = editSnapshot else { return [] }
        var tabs: Set<EditorPrimaryTab> = []
        if hasCropEditsInSession { tabs.insert(.crop) }
        if model.markup.hasMarkupChanges(comparedTo: snap.markup) { tabs.insert(.markup) }
        if model.markup.hasBeautifyChanges(comparedTo: snap.markup) { tabs.insert(.beautify) }
        return tabs
    }

    func runInitialSetup() async {
        model.removeScrollIndicator = settings.removeScrollIndicatorByDefault
        guard !didRunInitialStitch else { return }
        didRunInitialStitch = true
        if model.result == nil && !model.markup.hasActiveAnnotations {
            model.markup.applyBeautify(settings.beautifyPreferences)
        }
        if let existing = model.result, displayResultImage == nil {
            handleResultChange(existing.id)
        } else if model.images.count >= 2 && model.result == nil && model.failedSeam == nil && !model.isStitching {
            if model.alignmentTopCrop == 0 && model.alignmentBottomCrop == 0
                && model.topCropFraction == 0 && model.bottomCropFraction == 0 {
                await model.suggestFixedBarCropAsync()
            }
            model.stitch()
        }
    }

    func handlePreviewBack() {
        if hasUnsavedLeaveGuard {
            showUnsavedLeaveConfirm = true
        } else {
            closeEditor()
        }
    }

    func closeEditor() {
        if let onClose { onClose() } else { dismiss() }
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
        editTab = .crop
        cropTab = .top
        isChromeHidden = false
        beautifyMode = BeautifyPresetMode.matching(model.markup.beautifyPreferences)
        redactController.preparePreviewLayersIfNeeded(for: displayResultImage)
        withAnimation(AppleMotion.snappy) { mode = .edit }
    }

    func handleEditCancel() {
        if hasEditsInSession {
            showDiscardConfirm = true
        } else {
            exitEditMode(applyChanges: false)
        }
    }

    func exitEditMode(applyChanges: Bool) {
        let hadChanges = applyChanges && hasEditsInSession
        if applyChanges {
            settings.beautifyPreferences = model.markup.beautifyPreferences
            if hadChanges { hasUnexportedEdits = true }
        } else if let snap = editSnapshot {
            model.restoreEditSnapshot(snap.restore)
            model.markup = snap.markup
        }
        let needsRecomposite = applyChanges && model.failedSeam == nil
            && (lastComposedOutputCrop != currentOutputCrop || model.result == nil)
        editSnapshot = nil
        lastComposedOutputCrop = nil
        isDraggingCrop = false
        withAnimation(AppleMotion.snappy) { mode = .preview }
        if needsRecomposite, model.images.count >= 2, (model.cachedChain != nil || !model.isStitching) {
            model.recompositeOutput(remapMarkup: true)
        }
    }

    func commitUndoSnapshot() {
        guard mode == .edit, !isDraggingCrop else { return }
        undoStack.record(currentEditorSnapshot)
    }

    func handleMarkupRemapped() {
        guard mode == .edit else { return }
        undoStack.replaceCurrent(with: currentEditorSnapshot)
    }

    func performUndo() {
        if let snap = undoStack.undo() { applyUndoRedoSnapshot(snap) }
    }

    func performRedo() {
        if let snap = undoStack.redo() { applyUndoRedoSnapshot(snap) }
    }

    func applyUndoRedoSnapshot(_ snap: EditorStateSnapshot) {
        model.topCropFraction = snap.crop.topCropFraction
        model.bottomCropFraction = snap.crop.bottomCropFraction
        model.headerMode = snap.crop.headerMode
        model.keepFooter = snap.crop.keepFooter
        model.markup = snap.markup
        if beautifyMode != .custom {
            beautifyMode = BeautifyPresetMode.matching(snap.markup.beautifyPreferences)
        }
        if editTab != .crop || cropTab == .segments {
            recompositeIfOutputCropDirty(remapMarkup: false)
        }
    }

    func copyRenderedResult() async {
        guard let cgImage = model.result?.image, !isCopyingImage else { return }
        isCopyingImage = true
        defer { isCopyingImage = false }
        let currentMarkup = model.markup
        let feedback = FeedbackManager(hapticsEnabled: settings.hapticsEnabled)
        do {
            let pngData = try await Task.detached(priority: .userInitiated) {
                let rendered = try MarkupExportRenderer.renderOrThrow(baseImage: cgImage, markup: currentMarkup)
                return try ImageExporter.export(rendered, as: .png)
            }.value
            UIPasteboard.general.setData(pngData, forPasteboardType: UTType.png.identifier)
            feedback.success()
            showToast("已拷贝到剪贴板", isError: false)
        } catch {
            feedback.error()
            showToast("拷贝失败：\(error.localizedDescription)", isError: true)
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
            withAnimation(AppleMotion.gentle) {
                toastMessage = nil
                toastSystemImage = nil
            }
        }
    }

    func recompositeIfOutputCropDirty(remapMarkup: Bool) {
        guard let last = lastComposedOutputCrop, last != currentOutputCrop,
              model.images.count >= 2, (model.cachedChain != nil || !model.isStitching) else { return }
        lastComposedOutputCrop = currentOutputCrop
        model.recompositeOutput(remapMarkup: remapMarkup)
    }

    func handleFramesSheetDismiss() {
        let snap = framesSnapshot
        framesSnapshot = nil
        if let snap, snap != model.images.map(\.id), model.images.count >= 2, !model.isStitching {
            clearAnnotationsForStructuralChangeIfNeeded()
            model.stitch()
        }
        if let idx = pendingPreviewIndex {
            pendingPreviewIndex = nil
            previewSingleIndex = idx
        }
    }

    func handleImagesChanged() {
        selectedIndex = min(selectedIndex, max(0, model.images.count - 1))
        if model.images.count < 2 {
            model.result = nil
            return
        }
        if mode != .edit, !showFramesSheet, model.result == nil, !model.isStitching, model.failedSeam == nil {
            model.stitch()
        }
    }

    func handleStitchingFinished(_ stitching: Bool) {
        guard !stitching else { return }
        let feedback = FeedbackManager(hapticsEnabled: settings.hapticsEnabled)
        if model.result != nil {
            feedback.success()
        } else if model.failedSeam != nil || model.isShowingError {
            feedback.error()
        }
    }

    func handleResultChange(_ newID: UUID?) {
        displayTask?.cancel()
        redactController.resetForNewResult()
        guard newID != nil, let cgImage = model.result?.image else {
            displayResultImage = nil
            return
        }
        displayTask = Task {
            let rendered = await EditorDisplayImageRenderer.makeDisplayImage(for: cgImage)
            guard !Task.isCancelled else { return }
            displayResultImage = rendered
            if mode == .edit {
                redactController.preparePreviewLayersIfNeeded(for: rendered)
                if editTab == .markup, activeMarkupTool == .redact, model.markup.redactMode == .auto {
                    runAutoRedactScan(force: false)
                }
            }
        }
    }

    func runAutoRedactScan(force: Bool) {
        redactController.triggerAutoScan(
            for: model.result,
            existingRegions: model.markup.autoRedactRegions,
            force: force,
            currentTargets: { model.markup.autoRedactTargets },
            applyRegions: { regions in
                model.markup.autoRedactRegions = regions
                if let warning = redactController.lastScanWarning {
                    showToast(warning, isError: true)
                }
                if mode == .edit {
                    undoStack.replaceCurrent(with: currentEditorSnapshot)
                }
            }
        )
    }

    func handleDeleteImage(at idx: Int) {
        guard model.images.indices.contains(idx) else { return }
        model.cancelInFlightStitch()
        model.images.remove(at: idx)
        clearAnnotationsForStructuralChangeIfNeeded()
        selectedIndex = min(selectedIndex, max(0, model.images.count - 1))
        if model.images.isEmpty { previewSingleIndex = nil }
        if model.images.count >= 2 { model.stitch() }
    }

    func clearAnnotationsForStructuralChangeIfNeeded() {
        guard model.markup.hasActiveAnnotations else { return }
        model.markup.clearAnnotations()
        showToast("已重新拼接，旧标注已清空", isError: false, systemImage: "info.circle.fill")
    }

    func commitSticker() {
        let trimmed = pendingStickerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetID = editingStickerID
        pendingStickerText = ""
        editingStickerID = nil
        guard !trimmed.isEmpty else { return }
        if let targetID {
            model.markup.updateSticker(
                id: targetID,
                text: trimmed,
                color: model.markup.textColor,
                hasBackground: model.markup.textHasBackground
            )
        } else {
            model.markup.addSticker(text: trimmed, normalizedCenter: viewportTracker.normalizedCenter)
        }
        activeMarkupTool = .text
        commitUndoSnapshot()
    }
}
