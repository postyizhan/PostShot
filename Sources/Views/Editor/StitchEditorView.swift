// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// iOS 26 Photos-style 2-layer editor: clean Preview state with neutral Liquid Glass controls,
/// and Unified Edit Mode (`取消` / Undo-Redo / monochrome `完成`, bottom thumb-zone `裁剪 | 标注 | 美化`).
struct StitchEditorView: View {
    enum EditorMode: Equatable { case preview, edit }

    @Bindable var model: StitchViewModel
    var allowReselectPicker: Bool
    var onClose: (() -> Void)?
    var onExportSucceeded: (() -> Void)?

    @Environment(AppSettings.self) var settings
    @Environment(\.dismiss) var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State var mode: EditorMode = .preview
    @State var editTab: EditorPrimaryTab = .crop
    @State var isChromeHidden = false
    @State var cropTab: CropAdjustTab = .top
    @State var activeMarkupTool: EditorTool = .draw
    @State var beautifyMode: BeautifyPresetMode = .original
    @State var selectedIndex: Int = 0
    @State var displayResultImage: UIImage?
    @State var previewSingleIndex: Int?
    @State var pendingPreviewIndex: Int?
    @State var exportResult: StitchResult?
    @State var showFramesSheet = false
    @State var showDiscardConfirm = false
    @State var showUnsavedLeaveConfirm = false
    @State var hasUnexportedEdits = false
    @State var showTextPrompt = false
    @State var pendingStickerText = ""
    @State var editingStickerID: UUID?
    @State var viewportTracker = ZoomViewportTracker()
    @State var markupCancelToken = 0
    @State var displayTask: Task<Void, Never>?
    @State var toastTask: Task<Void, Never>?
    @State var didRunInitialStitch = false
    @State var editSnapshot: EditSessionSnapshot?
    @State var undoStack = EditorUndoStack()
    @State var isDraggingCrop = false
    @State var lastComposedOutputCrop: OutputCropParams?
    @State var framesSnapshot: [UUID]?
    @State var isCopyingImage = false
    @State var toastMessage: String?
    @State var toastIsError = false
    @State var toastSystemImage: String?
    @State var redactController = EditorRedactController()

    init(
        model: StitchViewModel,
        allowReselectPicker: Bool = false,
        onClose: (() -> Void)? = nil,
        onExportSucceeded: (() -> Void)? = nil
    ) {
        self._model = Bindable(wrappedValue: model)
        self.allowReselectPicker = allowReselectPicker
        self.onClose = onClose
        self.onExportSucceeded = onExportSucceeded
    }

    var isDrawingToolActive: Bool {
        mode == .edit && editTab == .markup
            && (activeMarkupTool == .draw || (activeMarkupTool == .redact && model.markup.redactMode == .manual))
    }

    var body: some View {
        applyPresentations(to: coreEditorStage)
            .sensoryFeedback(.selection, trigger: mode) { _, _ in settings.hapticsEnabled }
            .sensoryFeedback(.selection, trigger: editTab) { _, _ in settings.hapticsEnabled }
            .sensoryFeedback(.selection, trigger: beautifyMode) { _, _ in settings.hapticsEnabled }
    }

    private var coreEditorStage: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            centerStage
        }
        .overlay(alignment: .top) { topFloatingBar }
        .overlay(alignment: .top) { toastOverlay }
        .overlay(alignment: .bottom) { bottomFloatingBar }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .interactiveDismissDisabled(mode == .edit || hasUnsavedLeaveGuard)
        .background(NavigationInteractiveDismissBlocker(isDisabled: mode == .edit || hasUnsavedLeaveGuard))
        .modifier(observerModifier)
        .onChange(of: model.annotationsClearedGeneration) {
            showToast("已重新拼接，旧标注已清空", isError: false, systemImage: "info.circle.fill")
        }
        .task { await runInitialSetup() }
        .onDisappear {
            displayTask?.cancel()
            toastTask?.cancel()
            redactController.cancelAll()
        }
    }

    private var observerModifier: EditorObserverModifier {
        EditorObserverModifier(
            isEditMode: mode == .edit,
            editTab: editTab,
            cropTab: cropTab,
            activeMarkupTool: activeMarkupTool,
            model: model,
            onEditModeChanged: { if $0 { isChromeHidden = false } },
            onCropDirtyCheck: { recompositeIfOutputCropDirty(remapMarkup: true) },
            onResultChanged: handleResultChange,
            onImagesChanged: handleImagesChanged,
            onStitchingFinished: handleStitchingFinished,
            onMarkupRemapped: handleMarkupRemapped,
            onRecordUndo: commitUndoSnapshot,
            onAutoRedactContextChanged: {
                if mode == .edit, editTab == .markup, activeMarkupTool == .redact, model.markup.redactMode == .auto {
                    runAutoRedactScan(force: false)
                }
            }
        )
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let toastMessage {
            let icon = toastSystemImage ?? (toastIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
            let tint: Color = toastIsError ? .orange : (toastSystemImage == nil ? DesignTokens.success : .primary)
            AppleToastBanner(message: toastMessage, systemImage: icon, tint: tint)
                .padding(.top, 64)
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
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
                            handlePreviewBack()
                        }
                        Spacer(minLength: 8)
                        PreviewMoreMenu(model: model) {
                            framesSnapshot = model.images.map(\.id)
                            showFramesSheet = true
                        }
                    }
                }
            } else {
                EditTopBar(
                    hasEdits: hasEditsInSession,
                    canUndo: undoStack.canUndo,
                    canRedo: undoStack.canRedo,
                    showDiscardConfirm: $showDiscardConfirm,
                    onCancel: handleEditCancel,
                    onConfirmDiscard: { exitEditMode(applyChanges: false) },
                    onUndo: performUndo,
                    onRedo: performRedo,
                    onDone: { exitEditMode(applyChanges: true) }
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .opacity(chromeHidden ? 0 : 1)
        .allowsHitTesting(!chromeHidden)
    }

    // MARK: - Center Stage

    private var isCropStageActive: Bool { mode == .edit && editTab == .crop }

    private var cropStageTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 1.04).combined(with: .opacity)
    }

    private var resultStageTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.94).combined(with: .opacity)
    }

    @ViewBuilder
    private var centerStage: some View {
        ZStack {
            if isCropStageActive {
                VisualCropCanvasView(
                    model: model,
                    cropTab: $cropTab,
                    displayResultImage: displayResultImage,
                    markup: model.markup,
                    hapticsEnabled: settings.hapticsEnabled,
                    onPreviewSingle: { previewSingleIndex = $0 },
                    onOpenFrames: {
                        framesSnapshot = model.images.map(\.id)
                        showFramesSheet = true
                    },
                    onBeginCropDrag: { isDraggingCrop = true },
                    onEndCropDrag: {
                        isDraggingCrop = false
                        commitUndoSnapshot()
                    }
                )
                .transition(cropStageTransition)
            } else if let seam = model.failedSeam {
                SeamFailureRecoveryView(seam: seam, model: model) {
                    framesSnapshot = model.images.map(\.id)
                    showFramesSheet = true
                }
                .transition(.opacity)
            } else if let displayResultImage {
                resultPreviewStage(image: displayResultImage)
                    .transition(resultStageTransition)
            } else if model.isStitching || model.result != nil {
                VStack(spacing: 14) {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(DesignTokens.ink)
                        .frame(width: 200)
                    Text("正在拼接… \(Int((model.progress * 100).rounded()))%")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 22)
                .porcelainCardStyle(cornerRadius: 20)
                .transition(.opacity)
            } else {
                ContentUnavailableView(
                    "需要至少 2 张截图",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("返回重新选择至少 2 张截图即可自动拼接。")
                )
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .appleAnimation(AppleMotion.smooth, value: isCropStageActive)
    }

    private func resultPreviewStage(image: UIImage) -> some View {
        let topBarSpace: CGFloat = mode == .edit ? (verticalSizeClass == .compact ? 56 : 64) : 60
        let bottomDockSpace: CGFloat = mode == .edit
            ? (verticalSizeClass == .compact ? 140 : 168)
            : (verticalSizeClass == .compact ? 72 : 84)
        return GeometryReader { geo in
            ZoomableScrollView(
                contentID: model.result?.id,
                isDrawingActive: isDrawingToolActive,
                isDoubleTapZoomEnabled: !isDrawingToolActive,
                viewportTracker: viewportTracker,
                onScrollOrZoomBegan: { markupCancelToken &+= 1 },
                onSingleTap: mode == .preview ? {
                    withAnimation(AppleMotion.animation(AppleMotion.gentle, reduceMotion: reduceMotion)) {
                        isChromeHidden.toggle()
                    }
                } : nil
            ) {
                beautifiedResultImage(image)
                    .padding(.horizontal, 16)
                    .padding(.top, geo.safeAreaInsets.top + topBarSpace)
                    .padding(.bottom, geo.safeAreaInsets.bottom + bottomDockSpace)
            }
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                if mode == .preview, let notice = model.stitchNotice, !isChromeHidden {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(notice)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .liquidGlass(in: Capsule())
                    .padding(.top, geo.safeAreaInsets.top + 60)
                    .allowsHitTesting(false)
                }
            }
        }
    }

    private func beautifiedResultImage(_ image: UIImage) -> some View {
        let isMarkupInteractive = (mode == .edit && editTab == .markup)
        return Image(uiImage: image).resizable().scaledToFit()
            .overlay {
                EditorMarkupOverlay(
                    activeTool: isMarkupInteractive ? activeMarkupTool : nil,
                    isInteractive: isMarkupInteractive,
                    cancelToken: markupCancelToken,
                    mosaicPreviewImage: redactController.mosaicPreviewImage,
                    blurPreviewImage: redactController.blurPreviewImage,
                    markup: $model.markup,
                    onTapSticker: {
                        editingStickerID = $0.id
                        pendingStickerText = $0.text
                        showTextPrompt = true
                    },
                    onStrokeCommitted: commitUndoSnapshot,
                    onStickerCommitted: commitUndoSnapshot
                )
            }
            .editorCanvasBeautify(model.markup)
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
                    onShare: { exportResult = model.result },
                    onCopy: { Task { await copyRenderedResult() } },
                    onEnterEdit: enterEditMode
                )
            } else {
                EditorEditBottomDock(
                    model: model,
                    editTab: $editTab,
                    cropTab: $cropTab,
                    activeMarkupTool: $activeMarkupTool,
                    beautifyMode: $beautifyMode,
                    markup: $model.markup,
                    isScanningRedact: redactController.isScanningRedact,
                    modifiedTabs: modifiedEditTabs,
                    onAddTextSticker: {
                        editingStickerID = nil
                        pendingStickerText = ""
                        showTextPrompt = true
                    },
                    onRescanAutoRedact: { runAutoRedactScan(force: true) }
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .opacity(chromeHidden ? 0 : 1)
        .allowsHitTesting(!chromeHidden)
    }
}
