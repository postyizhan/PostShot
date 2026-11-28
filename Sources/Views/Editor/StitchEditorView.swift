// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// iOS 26 Photos-style 2-layer editor: clean Preview state with neutral Liquid Glass controls,
/// and Unified Edit Mode (`取消` / Undo-Redo / monochrome `完成`, bottom thumb-zone `裁剪 | 标注 | 美化`).
struct StitchEditorView: View {
    private enum EditorMode: Equatable { case preview, edit }

    @ObservedObject var model: StitchViewModel
    var allowReselectPicker: Bool = false
    var onClose: (() -> Void)? = nil
    var onExportSucceeded: (() -> Void)? = nil

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @State private var mode: EditorMode = .preview
    @State private var editTab: EditorPrimaryTab = .crop
    @State private var isChromeHidden = false
    @State private var cropTab: CropAdjustTab = .top
    @State private var activeMarkupTool: EditorTool? = .draw
    @State private var markup = EditorMarkupState()
    @State private var selectedIndex: Int = 0
    @State private var displayResultImage: UIImage?
    @State private var previewSingleIndex: Int?
    @State private var pendingPreviewIndex: Int?
    @State private var showExportSheet = false
    @State private var showFramesSheet = false
    @State private var showDiscardConfirm = false
    @State private var showTextPrompt = false
    @State private var pendingStickerText = ""
    @State private var editingStickerID: UUID?
    @State private var viewportTracker = ZoomViewportTracker()
    @State private var markupCancelToken = 0
    @State private var displayTask: Task<Void, Never>?
    @State private var toastTask: Task<Void, Never>?
    @State private var didRunInitialStitch = false
    @State private var editSnapshot: EditSessionSnapshot?
    @State private var undoStack = EditorUndoStack()
    @State private var isApplyingUndoRedo = false
    @State private var isDraggingCrop = false
    @State private var lastComposedOutputCrop: OutputCropParams?
    @State private var framesSnapshot: [UUID]?
    @State private var isCopyingImage = false
    @State private var toastMessage: String?
    @State private var toastIsError = false

    private var isDrawingToolActive: Bool {
        mode == .edit && editTab == .markup
            && (activeMarkupTool == .draw || (activeMarkupTool == .redact && markup.redactMode == .manual))
    }

    var body: some View {
        ZStack { Color(.systemBackground).ignoresSafeArea(); centerStage }
            .overlay(alignment: .top) { topFloatingBar }
            .overlay(alignment: .top) { toastOverlay }
            .overlay(alignment: .bottom) { bottomFloatingBar }
            .toolbar(.hidden, for: .navigationBar).toolbar(.hidden, for: .tabBar)
            .modifier(EditorObserverModifier(
                isEditMode: mode == .edit, editTab: editTab, cropTab: cropTab, model: model, markup: markup,
                onEditModeChanged: { if $0 { isChromeHidden = false } },
                onCropDirtyCheck: recompositeIfOutputCropDirty, onResultChanged: handleResultChange,
                onImagesChanged: handleImagesChanged, onStitchingFinished: handleStitchingFinished,
                onRecordUndo: recordUndoIfNeeded
            ))
            .task { await runInitialSetup() }
            .onDisappear { displayTask?.cancel(); toastTask?.cancel() }
            .sheet(isPresented: $showFramesSheet, onDismiss: handleFramesSheetDismiss) {
                SourceFramesSheet(model: model, selectedIndex: $selectedIndex, allowReselectPicker: allowReselectPicker) {
                    pendingPreviewIndex = $0; showFramesSheet = false
                }
            }
            .sheet(item: previewItemBinding) { SingleImagePreviewView(initialIndex: $0.index, images: model.images, onDelete: handleDeleteImage(at:)) }
            .sheet(isPresented: $showExportSheet) { exportSheetContent }
            .alert("拼接失败", isPresented: $model.isShowingError, presenting: model.errorMessage) { _ in Button("好", role: .cancel) {} } message: { Text($0) }
            .alert(editingStickerID == nil ? "添加文字贴纸" : "编辑文字贴纸", isPresented: $showTextPrompt) {
                TextField("输入贴纸文字", text: $pendingStickerText)
                Button("取消", role: .cancel) { pendingStickerText = ""; editingStickerID = nil }
                Button(editingStickerID == nil ? "添加" : "保存") { commitSticker() }
            } message: { Text(editingStickerID == nil ? "添加后可在画布上拖动位置" : "修改文字并应用当前文字样式") }
            .confirmationDialog("放弃本次编辑？", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
                Button("放弃修改", role: .destructive) { exitEditMode(applyChanges: false) }
                Button("继续编辑", role: .cancel) {}
            }
    }

    @ViewBuilder
    private var exportSheetContent: some View {
        if let r = model.result {
            ExportSheetView(image: r.image, sourceAssetIdentifiers: r.sourceAssetIdentifiers,
                            markup: markup, onExportSucceeded: onExportSucceeded).environmentObject(settings)
        }
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let toastMessage {
            AppleToastBanner(message: toastMessage,
                             systemImage: toastIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill",
                             tint: toastIsError ? .orange : DesignTokens.success)
                .padding(.top, 64).transition(.move(edge: .top).combined(with: .opacity)).allowsHitTesting(false)
        }
    }

    // MARK: - Top Floating Bar

    private var topFloatingBar: some View {
        let chromeHidden = mode == .preview && isChromeHidden
        let subtitle = model.result.map { "\($0.image.width) × \($0.image.height) px" } ?? "\(model.images.count) 张截图"
        return Group {
            if mode == .preview {
                ZStack {
                    PreviewTitleCapsule(subtitle: subtitle)
                    HStack(spacing: 10) {
                        AdaptiveGlassCircleButton(systemImage: "chevron.left", accessibilityLabel: "返回") {
                            if let onClose { onClose() } else { dismiss() }
                        }
                        Spacer(minLength: 8)
                        PreviewMoreMenu(model: model) { framesSnapshot = model.images.map(\.id); showFramesSheet = true }
                    }
                }
            } else {
                EditTopBar(
                    hasEdits: hasEditsInSession, canUndo: undoStack.canUndo, canRedo: undoStack.canRedo,
                    onCancel: handleEditCancel, onUndo: performUndo, onRedo: performRedo,
                    onDone: { exitEditMode(applyChanges: true) }
                )
            }
        }
        .padding(.horizontal, 16).padding(.top, 6).opacity(chromeHidden ? 0 : 1).allowsHitTesting(!chromeHidden)
    }

    // MARK: - Center Stage

    @ViewBuilder
    private var centerStage: some View {
        Group {
            if mode == .edit && editTab == .crop {
                VisualCropCanvasView(
                    model: model, cropTab: $cropTab, displayResultImage: displayResultImage, markup: markup,
                    hapticsEnabled: settings.hapticsEnabled, onPreviewSingle: { previewSingleIndex = $0 },
                    onOpenFrames: { framesSnapshot = model.images.map(\.id); showFramesSheet = true },
                    onBeginCropDrag: { isDraggingCrop = true },
                    onEndCropDrag: { isDraggingCrop = false; recordUndoIfNeeded() }
                )
            } else if let seam = model.failedSeam {
                SeamFailureRecoveryView(seam: seam, model: model) { framesSnapshot = model.images.map(\.id); showFramesSheet = true }
            } else if model.isStitching || (model.result != nil && displayResultImage == nil) {
                VStack(spacing: 14) {
                    ProgressView(value: model.progress).progressViewStyle(.linear).tint(DesignTokens.ink).frame(width: 200)
                    Text("正在拼接… \(Int((model.progress * 100).rounded()))%").font(.subheadline.weight(.medium)).monospacedDigit()
                }
                .padding(.horizontal, 24).padding(.vertical, 22).porcelainCardStyle(cornerRadius: 20)
            } else if let displayResultImage {
                resultPreviewStage(image: displayResultImage)
            } else {
                AppleEmptyStateView(systemImage: "photo.on.rectangle.angled", title: "需要至少 2 张截图", subtitle: "返回重新选择至少 2 张截图即可自动拼接。")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultPreviewStage(image: UIImage) -> some View {
        let topPad: CGFloat = mode == .edit ? 68 : 64
        let bottomPad: CGFloat = mode == .edit ? 165 : 84
        return ZoomableScrollView(
            isDrawingActive: isDrawingToolActive, isDoubleTapZoomEnabled: !isDrawingToolActive,
            viewportTracker: viewportTracker, onScrollOrZoomBegan: { markupCancelToken &+= 1 },
            onSingleTap: mode == .preview ? { withAnimation(AppleMotion.gentle) { isChromeHidden.toggle() } } : nil
        ) {
            beautifiedResultImage(image).padding(.horizontal, 16).padding(.top, topPad).padding(.bottom, bottomPad)
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            if mode == .preview, let notice = model.stitchNotice, !isChromeHidden {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill").font(.caption.weight(.semibold)).foregroundStyle(.primary)
                    Text(notice).font(.caption.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                }
                .padding(.horizontal, 12).padding(.vertical, 6).liquidGlass(in: Capsule()).padding(.top, 64).allowsHitTesting(false)
            }
        }
    }

    private func beautifiedResultImage(_ image: UIImage) -> some View {
        let isMarkupInteractive = (mode == .edit && editTab == .markup)
        return Image(uiImage: image).resizable().scaledToFit()
            .overlay {
                EditorMarkupOverlay(
                    activeTool: isMarkupInteractive ? activeMarkupTool : nil,
                    isInteractive: isMarkupInteractive, cancelToken: markupCancelToken, markup: $markup,
                    onTapSticker: { editingStickerID = $0.id; pendingStickerText = $0.text; showTextPrompt = true }
                )
            }
            .editorCanvasBeautify(markup)
    }

    // MARK: - Bottom Floating Bar

    private var bottomFloatingBar: some View {
        let chromeHidden = mode == .preview && isChromeHidden
        return Group {
            if mode == .preview {
                PreviewBottomBar(
                    canExport: model.result != nil && !model.isStitching,
                    canEdit: model.result != nil && !model.isStitching,
                    isCopying: isCopyingImage,
                    onShare: { showExportSheet = true },
                    onCopy: { Task { await copyRenderedResult() } },
                    onEnterEdit: enterEditMode
                )
            } else {
                EditorEditBottomDock(
                    model: model, editTab: $editTab, cropTab: $cropTab,
                    activeMarkupTool: $activeMarkupTool, markup: $markup,
                    isDrawingToolActive: isDrawingToolActive, modifiedTabs: modifiedEditTabs,
                    onAddTextSticker: { editingStickerID = nil; pendingStickerText = ""; showTextPrompt = true }
                )
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 8).opacity(chromeHidden ? 0 : 1).allowsHitTesting(!chromeHidden)
    }
}

// MARK: - State & Actions

private extension StitchEditorView {
    var previewItemBinding: Binding<PreviewIndexBox?> {
        Binding(get: { previewSingleIndex.map(PreviewIndexBox.init(index:)) }, set: { previewSingleIndex = $0?.index })
    }
    var currentCropState: EditorCropState {
        EditorCropState(topCropFraction: model.topCropFraction, bottomCropFraction: model.bottomCropFraction,
                        headerMode: model.headerMode, keepFooter: model.keepFooter)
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
        editSnapshot = EditSessionSnapshot(restore: model.makeEditSnapshot(), cropState: initial.crop,
                                           imageIDs: model.images.map(\.id), markup: initial.markup)
        undoStack.reset(to: initial)
        lastComposedOutputCrop = currentOutputCrop
        editTab = .crop; cropTab = .top; isChromeHidden = false
        withAnimation(AppleMotion.snappy) { mode = .edit }
    }

    func handleEditCancel() {
        if hasEditsInSession { showDiscardConfirm = true } else { exitEditMode(applyChanges: false) }
    }

    func exitEditMode(applyChanges: Bool) {
        if !applyChanges, let snap = editSnapshot {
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

    func showToast(_ message: String, isError: Bool) {
        toastTask?.cancel()
        withAnimation(AppleMotion.snappy) { toastMessage = message; toastIsError = isError }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(AppleMotion.gentle) { toastMessage = nil }
        }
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
        guard newID != nil, let cgImage = model.result?.image else { displayResultImage = nil; return }
        displayTask = Task {
            let rendered = await EditorDisplayImageRenderer.makeDisplayImage(for: cgImage)
            if !Task.isCancelled { displayResultImage = rendered }
        }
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
