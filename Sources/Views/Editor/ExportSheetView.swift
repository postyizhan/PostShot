// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Identifiable payload for presenting the system share sheet via `.sheet(item:)`.
struct ShareSheetItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// Half/large sheet for configuring export format, quality, target album,
/// saving to Photos, sharing, and optionally cleaning up source screenshots.
struct ExportSheetView: View {
    let image: CGImage
    var sourceAssetIdentifiers: [String] = []
    var markup: EditorMarkupState = EditorMarkupState()
    var onExportSucceeded: (() -> Void)? = nil

    @Environment(AppSettings.self) var settings
    @Environment(\.dismiss) private var dismiss

    @State var draft = ExportDraftOptions()
    @State var didInitialize = false
    @State var renderedImage: CGImage?
    @State var isPreparingRender = false
    @State var renderErrorMessage: String?
    @State var renderTask: Task<CGImage, Error>?
    @State var previewThumb: UIImage?
    @State var estimatedByteCount: Int?
    @State var isEstimatingSize = false
    @State var estimateTask: Task<Void, Never>?

    @State var isSaving = false
    @State var isSaved = false
    @State var isExporting = false
    @State var isDeletingOriginals = false
    @State var showDeleteBar = false
    @State var showAlbumPicker = false
    @State var activeShareURL: URL?
    @State var shareItem: ShareSheetItem?
    @State var pdfDocument: PDFExportDocument?
    @State var isShowingPDFExporter = false
    @State var didCleanRecordingCache = false
    @State var hasHandledShareCompletion = false
    @State var toastMessage: String?
    @State var toastIsError = false
    @State var toastTask: Task<Void, Never>?

    var exportImage: CGImage { renderedImage ?? image }

    static func shouldAutoSaveAfterShare(
        saveOnShare: Bool, completed: Bool, alreadySaved: Bool, activityType: UIActivity.ActivityType?
    ) -> Bool {
        saveOnShare && completed && !alreadySaved && activityType != .saveToCameraRoll
    }

    var body: some View {
        NavigationStack { sheetContent }
            .tint(DesignTokens.ink)
            .overlay(alignment: .top) { toastOverlay }
            .sheet(isPresented: $showAlbumPicker) { AlbumPickerSheet(selectedAlbumName: $draft.albumName) }
            .sheet(item: $shareItem, onDismiss: handleShareDismiss) { item in
                ShareSheet(items: [item.url]) { activityType, completed, error in
                    handleShareCompletion(activityType: activityType, completed: completed, error: error)
                }
            }
            .fileExporter(
                isPresented: $isShowingPDFExporter, document: pdfDocument, contentType: .pdf,
                defaultFilename: "PostShot-\(Int(Date().timeIntervalSince1970))",
                onCompletion: handlePDFExportResult
            )
            .onAppear(perform: handleAppear)
            .onDisappear(perform: handleDisappear)
            .onChange(of: draft.format) { handleFormatOrQualityChange() }
            .onChange(of: draft.quality) { handleFormatOrQualityChange() }
            .onChange(of: draft.albumName) { isSaved = false }
            .task { await prepareExportPreview() }
            .presentationDetents([.fraction(0.64), .large])
            .presentationDragIndicator(.visible)
    }

    // MARK: - Sections

    private var sheetContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                headerCard
                optionsCard
                if showDeleteBar && !sourceAssetIdentifiers.isEmpty { deleteOriginalsBar }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .safeAreaInset(edge: .bottom) {
            actionButtons
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)
                .background(Color(.systemGroupedBackground))
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("导出长图").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("关闭") { dismiss() }.font(.body.weight(.medium))
            }
        }
    }

    private var headerCard: some View {
        HStack(spacing: 14) {
            thumbnailView
            VStack(alignment: .leading, spacing: 6) {
                headerTitle
                headerBadges
            }
            Spacer(minLength: 0)
        }
        .padding(14).appleCard()
    }

    @ViewBuilder
    private var headerTitle: some View {
        if let renderErrorMessage {
            Text(renderErrorMessage).font(.caption.weight(.medium)).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        } else if isPreparingRender {
            Text("正在合成渲染…").font(.headline).foregroundStyle(.secondary)
        } else {
            Text("\(exportImage.width) × \(exportImage.height) px").font(.headline).monospacedDigit()
        }
    }

    private var headerBadges: some View {
        HStack(spacing: 8) {
            Text(draft.format.shortName).capsuleLabelStyle()
            if draft.format.supportsQuality {
                Text("\(Int((draft.quality * 100).rounded()))%").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            if isEstimatingSize && estimatedByteCount == nil {
                ProgressView().controlSize(.mini)
            } else if let bytes = estimatedByteCount {
                Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                    .font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(.primary)
                    .opacity(isEstimatingSize ? 0.55 : 1)
            }
        }
    }

    private var thumbnailView: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.tertiarySystemGroupedBackground))
            if let previewThumb {
                Image(uiImage: previewThumb).resizable().scaledToFit().padding(4)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: 56, height: 72)
    }

    private var optionsCard: some View {
        VStack(spacing: 0) {
            formatSection
            if draft.format.supportsQuality {
                Divider().padding(.leading, 14)
                qualitySection
            }
            Divider().padding(.leading, 14)
            destinationSection
        }
        .clipped().appleCard()
        .appleAnimation(AppleMotion.snappy, value: draft.format)
    }

    private var formatSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("导出格式").font(.subheadline.weight(.medium))
            Picker("导出格式", selection: $draft.format) {
                ForEach(ExportFormat.allCases) { Text($0.shortName).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        .padding(14)
    }

    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("清晰度").font(.subheadline.weight(.medium))
                Spacer()
                Text("\(Int((draft.quality * 100).rounded()))%").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: $draft.quality, in: 0.1...1.0, step: 0.05).tint(DesignTokens.ink)
        }
        .padding(14)
    }

    @ViewBuilder
    private var destinationSection: some View {
        if draft.format.supportsPhotoLibrary {
            Button { showAlbumPicker = true } label: {
                HStack {
                    Text("目标相册").font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                    Spacer()
                    Text(draft.albumDisplayName).font(.subheadline).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(14).contentShape(Rectangle())
            }
            .buttonStyle(AppleTactileButtonStyle())
        } else {
            HStack {
                Text("保存位置").font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                Spacer()
                Text("「文件」App").font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(14)
        }
    }

    private var actionButtons: some View {
        let disabled = isSaving || isExporting || isPreparingRender || renderErrorMessage != nil
        let isPDF = !draft.format.supportsPhotoLibrary
        return VStack(spacing: 10) {
            primarySaveButton(isPDF: isPDF).disabled(disabled)
            Button { Task { await shareImage() } } label: {
                HStack(spacing: 8) {
                    if isExporting { ProgressView().controlSize(.small) } else { Image(systemName: "square.and.arrow.up") }
                    Text(isExporting ? "正在准备分享…" : (isPDF ? "分享 PDF" : "分享长图")).contentTransition(.opacity)
                }
            }
            .buttonStyle(AppleSecondaryButtonStyle()).disabled(disabled)
        }
        .appleAnimation(AppleMotion.snappy, value: draft.format)
    }

    @ViewBuilder
    private func primarySaveButton(isPDF: Bool) -> some View {
        if isSaved {
            Button { Task { await performPrimarySave(isPDF: isPDF) } } label: {
                Label("已保存", systemImage: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 15).padding(.horizontal, 20)
                    .background(DesignTokens.success, in: Capsule())
            }
            .buttonStyle(AppleTactileButtonStyle()).transition(.opacity)
        } else {
            let busyText = isPDF ? "正在生成 PDF…" : "正在保存…"
            let idleText = isPDF ? "存储到「文件」" : "保存到相册"
            Button { Task { await performPrimarySave(isPDF: isPDF) } } label: {
                HStack(spacing: 8) {
                    if isSaving { ProgressView().tint(DesignTokens.onInk).controlSize(.small) }
                    else { Image(systemName: "square.and.arrow.down") }
                    Text(isSaving ? busyText : idleText).contentTransition(.opacity)
                }
            }
            .buttonStyle(ApplePrimaryButtonStyle()).transition(.opacity)
        }
    }

    private var deleteOriginalsBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "trash").font(.subheadline).foregroundStyle(.orange)
            Text("清理 \(sourceAssetIdentifiers.count) 张原截图（移入最近删除）")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button { Task { await deleteOriginals() } } label: {
                if isDeletingOriginals { ProgressView().controlSize(.mini) }
                else { Text("清理").font(.caption.weight(.semibold)) }
            }
            .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small).disabled(isDeletingOriginals)
        }
        .padding(12).appleCard(cornerRadius: 14).transition(.move(edge: .top).combined(with: .opacity))
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let toastMessage {
            AppleToastBanner(
                message: toastMessage,
                systemImage: toastIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill",
                tint: toastIsError ? .orange : DesignTokens.success
            )
            .padding(.top, 12).transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
