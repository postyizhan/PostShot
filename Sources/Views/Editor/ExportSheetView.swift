// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Half/large sheet for configuring export format, quality, target album,
/// saving to Photos, sharing, and optionally cleaning up source screenshots.
struct ExportSheetView: View {
    let image: CGImage
    var sourceAssetIdentifiers: [String] = []
    var markup: EditorMarkupState = EditorMarkupState()
    var onExportSucceeded: (() -> Void)? = nil

    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    @State private var draft = ExportDraftOptions()
    @State private var didInitialize = false
    @State private var renderedImage: CGImage?
    @State private var isPreparingRender = false
    @State private var renderErrorMessage: String?
    @State private var renderTask: Task<CGImage, Error>?
    @State private var previewThumb: UIImage?
    @State private var estimatedByteCount: Int?
    @State private var isEstimatingSize = false
    @State private var estimateTask: Task<Void, Never>?

    private var exportImage: CGImage { renderedImage ?? image }

    @State private var isSaving = false
    @State private var isSaved = false
    @State private var isExporting = false
    @State private var isDeletingOriginals = false
    @State private var showDeleteBar = false
    @State private var showAlbumPicker = false
    @State private var shareURL: URL?
    @State private var isShowingShare = false
    @State private var pdfDocument: PDFExportDocument?
    @State private var isShowingPDFExporter = false
    @State private var didCleanRecordingCache = false
    @State private var hasHandledShareCompletion = false
    @State private var toastMessage: String?
    @State private var toastIsError = false
    @State private var toastTask: Task<Void, Never>?

    static func shouldAutoSaveAfterShare(
        saveOnShare: Bool, completed: Bool, alreadySaved: Bool, activityType: UIActivity.ActivityType?
    ) -> Bool {
        saveOnShare && completed && !alreadySaved && activityType != .saveToCameraRoll
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    headerCard
                    optionsCard
                    if showDeleteBar && !sourceAssetIdentifiers.isEmpty { deleteOriginalsBar }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            .safeAreaInset(edge: .bottom) {
                actionButtons
                    .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)
                    .background(Color(.systemGroupedBackground))
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("导出长图").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("关闭") { dismiss() }.font(.body.weight(.medium)) } }
        }
        .tint(DesignTokens.ink)
        .overlay(alignment: .top) { toastOverlay }
        .sheet(isPresented: $showAlbumPicker) { AlbumPickerSheet(selectedAlbumName: $draft.albumName) }
        .sheet(isPresented: $isShowingShare, onDismiss: handleShareDismiss) {
            if let shareURL {
                ShareSheet(items: [shareURL]) { activityType, completed, error in
                    handleShareCompletion(activityType: activityType, completed: completed, error: error)
                }
            }
        }
        .fileExporter(isPresented: $isShowingPDFExporter, document: pdfDocument, contentType: .pdf,
                      defaultFilename: "PostShot-\(Int(Date().timeIntervalSince1970))", onCompletion: handlePDFExportResult)
        .onAppear { loadInitialSettings(); if !MarkupExportRenderer.needsRendering(for: markup) { scheduleSizeEstimate() } }
        .onDisappear { estimateTask?.cancel(); renderTask?.cancel(); cleanupShareFile() }
        .onChange(of: draft.format) { isSaved = false; scheduleSizeEstimate() }
        .onChange(of: draft.quality) { isSaved = false; scheduleSizeEstimate() }
        .onChange(of: draft.albumName) { isSaved = false }
        .task { await prepareExportPreview() }
        .presentationDetents([.fraction(0.64), .large]).presentationDragIndicator(.visible)
    }

    // MARK: - Sections

    private var headerCard: some View {
        HStack(spacing: 14) {
            thumbnailView
            VStack(alignment: .leading, spacing: 6) {
                if let renderErrorMessage {
                    Text(renderErrorMessage).font(.caption.weight(.medium)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                } else if isPreparingRender {
                    Text("正在合成渲染…").font(.headline).foregroundStyle(.secondary)
                } else {
                    Text("\(exportImage.width) × \(exportImage.height) px").font(.headline).monospacedDigit()
                }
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
            Spacer(minLength: 0)
        }
        .padding(14).appleCard()
    }

    private var thumbnailView: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.tertiarySystemGroupedBackground))
            if let previewThumb { Image(uiImage: previewThumb).resizable().scaledToFit().padding(4) }
            else { ProgressView().controlSize(.small) }
        }
        .frame(width: 56, height: 72)
    }

    private var optionsCard: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("导出格式").font(.subheadline.weight(.medium))
                Picker("导出格式", selection: $draft.format) { ForEach(ExportFormat.allCases) { Text($0.shortName).tag($0) } }
                    .pickerStyle(.segmented)
            }
            .padding(14)
            if draft.format.supportsQuality {
                Divider().padding(.leading, 14)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("清晰度").font(.subheadline.weight(.medium)); Spacer()
                        Text("\(Int((draft.quality * 100).rounded()))%").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Slider(value: $draft.quality, in: 0.1...1.0, step: 0.05).tint(DesignTokens.ink)
                }.padding(14)
            }
            Divider().padding(.leading, 14)
            if draft.format.supportsPhotoLibrary {
                Button { showAlbumPicker = true } label: {
                    HStack {
                        Text("目标相册").font(.subheadline.weight(.medium)).foregroundStyle(.primary); Spacer()
                        Text(draft.albumDisplayName).font(.subheadline).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }.padding(14).contentShape(Rectangle())
                }.buttonStyle(AppleTactileButtonStyle())
            } else {
                HStack {
                    Text("保存位置").font(.subheadline.weight(.medium)).foregroundStyle(.primary); Spacer()
                    Text("「文件」App").font(.subheadline).foregroundStyle(.secondary)
                }.padding(14)
            }
        }.clipped().appleCard().appleAnimation(AppleMotion.snappy, value: draft.format)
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
        }.appleAnimation(AppleMotion.snappy, value: draft.format)
    }

    @ViewBuilder
    private func primarySaveButton(isPDF: Bool) -> some View {
        if isSaved {
            Button { Task { await performPrimarySave(isPDF: isPDF) } } label: {
                Label("已保存", systemImage: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 15).padding(.horizontal, 20)
                    .background(DesignTokens.success, in: Capsule())
            }.buttonStyle(AppleTactileButtonStyle()).transition(.opacity)
        } else {
            let busyText = isPDF ? "正在生成 PDF…" : "正在保存…"
            let idleText = isPDF ? "存储到「文件」" : "保存到相册"
            Button { Task { await performPrimarySave(isPDF: isPDF) } } label: {
                HStack(spacing: 8) {
                    if isSaving { ProgressView().tint(DesignTokens.onInk).controlSize(.small) } else { Image(systemName: "square.and.arrow.down") }
                    Text(isSaving ? busyText : idleText).contentTransition(.opacity)
                }
            }.buttonStyle(ApplePrimaryButtonStyle()).transition(.opacity)
        }
    }

    private var deleteOriginalsBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "trash").font(.subheadline).foregroundStyle(.orange)
            Text("清理 \(sourceAssetIdentifiers.count) 张原截图（移入最近删除）")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button { Task { await deleteOriginals() } } label: {
                if isDeletingOriginals { ProgressView().controlSize(.mini) } else { Text("清理").font(.caption.weight(.semibold)) }
            }
            .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small).disabled(isDeletingOriginals)
        }
        .padding(12).appleCard(cornerRadius: 14).transition(.move(edge: .top).combined(with: .opacity))
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let toastMessage {
            AppleToastBanner(message: toastMessage,
                             systemImage: toastIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill",
                             tint: toastIsError ? .orange : DesignTokens.success)
                .padding(.top, 12).transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    // MARK: - Actions

    private func loadInitialSettings() {
        guard !didInitialize else { return }
        draft = ExportDraftOptions(settings: settings)
        didInitialize = true
    }

    private func performPrimarySave(isPDF: Bool) async { if isPDF { await savePDFToFiles() } else { await saveToPhotos() } }

    private func savePDFToFiles() async {
        isSaving = true; defer { isSaving = false }
        await ensureRenderedImage()
        if let renderErrorMessage { showToast(renderErrorMessage, isError: true); return }
        let cgImage = exportImage
        do {
            let data = try await Task.detached(priority: .userInitiated) { try ImageExporter.export(cgImage, as: .pdf) }.value
            pdfDocument = PDFExportDocument(data: data); isShowingPDFExporter = true
        } catch { showToast("PDF 生成失败：\(error.localizedDescription)", isError: true) }
    }

    private func handlePDFExportResult(_ result: Result<URL, Error>) {
        let feedback = FeedbackManager(hapticsEnabled: settings.hapticsEnabled)
        switch result {
        case .success:
            feedback.success(); withAnimation(AppleMotion.snappy) { isSaved = true }
            showToast(handlePostExportCleanup() ? "已存储 PDF 到「文件」，已清理录屏缓存" : "已存储 PDF 到「文件」")
        case .failure(let error):
            if (error as NSError).domain == NSCocoaErrorDomain && (error as NSError).code == NSUserCancelledError { return }
            feedback.error(); showToast("存储失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func saveToPhotos() async {
        isSaving = true; defer { isSaving = false }
        await ensureRenderedImage()
        if let renderErrorMessage { showToast(renderErrorMessage, isError: true); return }
        await performPhotoSave(successPrefix: "已保存")
    }

    private func performPhotoSave(successPrefix: String) async {
        let feedback = FeedbackManager(hapticsEnabled: settings.hapticsEnabled)
        let format = draft.format.imageFormat(quality: draft.quality)
        do {
            let outcome = try await PhotoSaver.save(exportImage, format: format, albumName: draft.albumName)
            feedback.success()
            withAnimation(AppleMotion.snappy) { isSaved = true }
            showToast(outcome.toastMessage(prefix: successPrefix, cleanedCache: handlePostExportCleanup()))
        } catch PhotoSaver.PhotoSaverError.authorizationDenied {
            feedback.error(); showToast("没有相册权限，请在设置中开启", isError: true)
        } catch {
            feedback.error(); showToast("保存失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func shareImage() async {
        isExporting = true; defer { isExporting = false }
        cleanupShareFile(); await ensureRenderedImage()
        if let renderErrorMessage { showToast(renderErrorMessage, isError: true); return }
        let cgImage = exportImage, fmt = draft.format.imageFormat(quality: draft.quality), ext = draft.format.fileExtension
        do {
            shareURL = try await Task.detached(priority: .userInitiated) {
                try ImageExporter.writeTemporaryFile(try ImageExporter.export(cgImage, as: fmt), fileExtension: ext)
            }.value
            hasHandledShareCompletion = false; isShowingShare = true
        } catch { showToast("导出失败：\(error.localizedDescription)", isError: true) }
    }

    private func handleShareCompletion(activityType: UIActivity.ActivityType?, completed: Bool, error: Error?) {
        guard !hasHandledShareCompletion else { return }
        hasHandledShareCompletion = true
        let feedback = FeedbackManager(hapticsEnabled: settings.hapticsEnabled)
        if let error { feedback.error(); showToast("分享失败：\(error.localizedDescription)", isError: true); return }
        guard completed else { return }
        if !draft.format.supportsPhotoLibrary {
            feedback.success()
            showToast(handlePostExportCleanup() ? "已导出 PDF，已清理录屏缓存" : "已导出 PDF")
            return
        }
        if activityType == .saveToCameraRoll {
            withAnimation(AppleMotion.snappy) { isSaved = true }; feedback.success()
            if handlePostExportCleanup() { showToast("已保存到相册，已清理录屏缓存") }
            return
        }
        if Self.shouldAutoSaveAfterShare(saveOnShare: settings.saveStitchedOnShare, completed: true, alreadySaved: isSaved, activityType: activityType) {
            Task { await performPhotoSave(successPrefix: "已分享并保存") }
        } else if handlePostExportCleanup() {
            showToast("已分享，已清理录屏缓存")
        }
    }

    private func handleShareDismiss() { cleanupShareFile() }

    private func handlePostExportCleanup() -> Bool {
        maybeShowDeleteBar()
        guard settings.originalCleanupPolicy == .cleanAfterExport, let onExportSucceeded, !didCleanRecordingCache else { return false }
        didCleanRecordingCache = true; onExportSucceeded(); return true
    }

    private func maybeShowDeleteBar() {
        guard settings.deleteOriginalsAfterExport, !sourceAssetIdentifiers.isEmpty else { return }
        withAnimation(AppleMotion.snappy) { showDeleteBar = true }
    }

    private func deleteOriginals() async {
        isDeletingOriginals = true; defer { isDeletingOriginals = false }
        let feedback = FeedbackManager(hapticsEnabled: settings.hapticsEnabled)
        do {
            let count = try await PhotoSaver.deleteOriginalAssets(identifiers: sourceAssetIdentifiers)
            feedback.success(); withAnimation(AppleMotion.snappy) { showDeleteBar = false }
            showToast("已移入最近删除（\(count) 张）")
        } catch PhotoSaver.PhotoSaverError.deleteCancelled { showToast("已取消清理", isError: true) }
        catch PhotoSaver.PhotoSaverError.authorizationDenied { feedback.error(); showToast("需要相册读写权限", isError: true) }
        catch { feedback.error(); showToast("清理失败：\(error.localizedDescription)", isError: true) }
    }

    private func scheduleSizeEstimate() {
        estimateTask?.cancel(); isEstimatingSize = true
        if MarkupExportRenderer.needsRendering(for: markup), renderedImage == nil { return }
        let cgImage = exportImage, fmt = draft.format.imageFormat(quality: draft.quality)
        estimateTask = Task {
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled else { return }
            let bytes = await Task.detached(priority: .utility) { try? ImageExporter.export(cgImage, as: fmt).count }.value
            guard !Task.isCancelled else { return }
            estimatedByteCount = bytes; isEstimatingSize = false
        }
    }

    private func prepareExportPreview() async {
        let baseImage = image
        guard MarkupExportRenderer.needsRendering(for: markup) else {
            previewThumb = await Task.detached(priority: .utility) { ImageExporter.makePreviewThumbnail(for: baseImage) }.value
            return
        }
        await ensureRenderedImage()
        guard !Task.isCancelled, renderErrorMessage == nil else { return }
        let target = exportImage
        previewThumb = await Task.detached(priority: .utility) { ImageExporter.makePreviewThumbnail(for: target) }.value
        scheduleSizeEstimate()
    }

    private func ensureRenderedImage() async {
        guard renderedImage == nil, MarkupExportRenderer.needsRendering(for: markup) else { return }
        isPreparingRender = true; renderErrorMessage = nil
        defer { isPreparingRender = false }
        let task = renderTask ?? Task.detached(priority: .userInitiated) { [image, markup] in
            try MarkupExportRenderer.renderOrThrow(baseImage: image, markup: markup)
        }
        renderTask = task
        do {
            let rendered = try await task.value; renderTask = nil
            guard !Task.isCancelled else { return }
            renderedImage = rendered
        } catch is CancellationError { renderTask = nil }
        catch { renderTask = nil; guard !Task.isCancelled else { return }; renderErrorMessage = error.localizedDescription }
    }

    private func cleanupShareFile() {
        if let url = shareURL { try? FileManager.default.removeItem(at: url); shareURL = nil }
    }

    private func showToast(_ message: String, isError: Bool = false) {
        toastTask?.cancel(); toastIsError = isError
        withAnimation(AppleMotion.snappy) { toastMessage = message }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(AppleMotion.gentle) { toastMessage = nil }
        }
    }
}
