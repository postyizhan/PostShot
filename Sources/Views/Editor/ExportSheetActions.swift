// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

extension ExportSheetView {

    // MARK: - Lifecycle

    func handleAppear() {
        loadInitialSettings()
        if !MarkupExportRenderer.needsRendering(for: markup) { scheduleSizeEstimate() }
    }

    func handleDisappear() {
        estimateTask?.cancel()
        renderTask?.cancel()
        toastTask?.cancel()
        cleanupShareFile()
    }

    func handleFormatOrQualityChange() {
        isSaved = false
        scheduleSizeEstimate()
    }

    func loadInitialSettings() {
        guard !didInitialize else { return }
        draft = ExportDraftOptions(settings: settings)
        didInitialize = true
    }

    // MARK: - Save & PDF

    func performPrimarySave(isPDF: Bool) async {
        if isPDF { await savePDFToFiles() } else { await saveToPhotos() }
    }

    func savePDFToFiles() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        await ensureRenderedImage()
        if let renderErrorMessage {
            showToast(renderErrorMessage, isError: true)
            return
        }
        let cgImage = exportImage
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                try ImageExporter.export(cgImage, as: .pdf)
            }.value
            pdfDocument = PDFExportDocument(data: data)
            isShowingPDFExporter = true
        } catch {
            showToast("PDF 生成失败：\(error.localizedDescription)", isError: true)
        }
    }

    func handlePDFExportResult(_ result: Result<URL, Error>) {
        let feedback = FeedbackManager(hapticsEnabled: settings.hapticsEnabled)
        switch result {
        case .success:
            feedback.success()
            withAnimation(AppleMotion.snappy) { isSaved = true }
            let cleaned = handlePostExportCleanup()
            showToast(cleaned ? "已存储 PDF 到「文件」，已清理录屏缓存" : "已存储 PDF 到「文件」")
        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError { return }
            feedback.error()
            showToast("存储失败：\(error.localizedDescription)", isError: true)
        }
    }

    func saveToPhotos() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        await ensureRenderedImage()
        if let renderErrorMessage {
            showToast(renderErrorMessage, isError: true)
            return
        }
        await performPhotoSave(successPrefix: "已保存")
    }

    func performPhotoSave(successPrefix: String) async {
        let feedback = FeedbackManager(hapticsEnabled: settings.hapticsEnabled)
        let format = draft.format.imageFormat(quality: draft.quality)
        do {
            let outcome = try await PhotoSaver.save(exportImage, format: format, albumName: draft.albumName)
            feedback.success()
            withAnimation(AppleMotion.snappy) { isSaved = true }
            showToast(outcome.toastMessage(prefix: successPrefix, cleanedCache: handlePostExportCleanup()))
        } catch PhotoSaver.PhotoSaverError.authorizationDenied {
            feedback.error()
            showToast("没有相册权限，请在设置中开启", isError: true)
        } catch {
            feedback.error()
            showToast("保存失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Share

    func shareImage() async {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        cleanupShareFile()
        await ensureRenderedImage()
        if let renderErrorMessage {
            showToast(renderErrorMessage, isError: true)
            return
        }
        let cgImage = exportImage
        let fmt = draft.format.imageFormat(quality: draft.quality)
        let ext = draft.format.fileExtension
        do {
            let url = try await Task.detached(priority: .userInitiated) {
                try ImageExporter.writeTemporaryFile(try ImageExporter.export(cgImage, as: fmt), fileExtension: ext)
            }.value
            activeShareURL = url
            hasHandledShareCompletion = false
            shareItem = ShareSheetItem(url: url)
        } catch {
            showToast("导出失败：\(error.localizedDescription)", isError: true)
        }
    }

    func handleShareCompletion(activityType: UIActivity.ActivityType?, completed: Bool, error: Error?) {
        guard !hasHandledShareCompletion else { return }
        hasHandledShareCompletion = true
        let feedback = FeedbackManager(hapticsEnabled: settings.hapticsEnabled)
        if let error {
            feedback.error()
            showToast("分享失败：\(error.localizedDescription)", isError: true)
            return
        }
        guard completed else { return }
        if !draft.format.supportsPhotoLibrary {
            feedback.success()
            showToast(handlePostExportCleanup() ? "已导出 PDF，已清理录屏缓存" : "已导出 PDF")
            return
        }
        if activityType == .saveToCameraRoll {
            withAnimation(AppleMotion.snappy) { isSaved = true }
            feedback.success()
            if handlePostExportCleanup() { showToast("已保存到相册，已清理录屏缓存") }
            return
        }
        if Self.shouldAutoSaveAfterShare(
            saveOnShare: settings.saveStitchedOnShare, completed: true,
            alreadySaved: isSaved, activityType: activityType
        ) {
            guard !isSaving else { return }
            isSaving = true
            Task {
                defer { isSaving = false }
                await performPhotoSave(successPrefix: "已分享并保存")
            }
        } else if handlePostExportCleanup() {
            showToast("已分享，已清理录屏缓存")
        }
    }

    func handleShareDismiss() { cleanupShareFile() }

    func cleanupShareFile() {
        guard let url = activeShareURL else { return }
        try? FileManager.default.removeItem(at: url)
        activeShareURL = nil
    }

    // MARK: - Cleanup & Originals

    func handlePostExportCleanup() -> Bool {
        maybeShowDeleteBar()
        guard settings.originalCleanupPolicy == .cleanAfterExport,
              let onExportSucceeded, !didCleanRecordingCache else { return false }
        didCleanRecordingCache = true
        onExportSucceeded()
        return true
    }

    func maybeShowDeleteBar() {
        guard settings.deleteOriginalsAfterExport, !sourceAssetIdentifiers.isEmpty else { return }
        withAnimation(AppleMotion.snappy) { showDeleteBar = true }
    }

    func deleteOriginals() async {
        isDeletingOriginals = true
        defer { isDeletingOriginals = false }
        let feedback = FeedbackManager(hapticsEnabled: settings.hapticsEnabled)
        do {
            let count = try await PhotoSaver.deleteOriginalAssets(identifiers: sourceAssetIdentifiers)
            feedback.success()
            withAnimation(AppleMotion.snappy) { showDeleteBar = false }
            showToast("已移入最近删除（\(count) 张）")
        } catch PhotoSaver.PhotoSaverError.deleteCancelled {
            showToast("已取消清理", isError: true)
        } catch PhotoSaver.PhotoSaverError.authorizationDenied {
            feedback.error()
            showToast("需要相册读写权限", isError: true)
        } catch {
            feedback.error()
            showToast("清理失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Size Estimate, Render & Toast

    func scheduleSizeEstimate() {
        estimateTask?.cancel()
        if MarkupExportRenderer.needsRendering(for: markup), renderedImage == nil {
            isEstimatingSize = renderErrorMessage == nil
            return
        }
        isEstimatingSize = true
        let cgImage = exportImage
        let fmt = draft.format.imageFormat(quality: draft.quality)
        estimateTask = Task {
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled else { return }
            let bytes = await Task.detached(priority: .utility) {
                try? ImageExporter.export(cgImage, as: fmt).count
            }.value
            guard !Task.isCancelled else { return }
            estimatedByteCount = bytes
            isEstimatingSize = false
        }
    }

    func prepareExportPreview() async {
        let baseImage = image
        guard MarkupExportRenderer.needsRendering(for: markup) else {
            previewThumb = await Task.detached(priority: .utility) {
                ImageExporter.makePreviewThumbnail(for: baseImage)
            }.value
            return
        }
        await ensureRenderedImage()
        guard !Task.isCancelled, renderErrorMessage == nil else {
            isEstimatingSize = false
            return
        }
        let target = exportImage
        previewThumb = await Task.detached(priority: .utility) {
            ImageExporter.makePreviewThumbnail(for: target)
        }.value
        scheduleSizeEstimate()
    }

    func ensureRenderedImage() async {
        guard renderedImage == nil, MarkupExportRenderer.needsRendering(for: markup) else { return }
        isPreparingRender = true
        renderErrorMessage = nil
        defer { isPreparingRender = false }
        let task = renderTask ?? Task.detached(priority: .userInitiated) { [image, markup] in
            try MarkupExportRenderer.renderOrThrow(baseImage: image, markup: markup)
        }
        renderTask = task
        do {
            let rendered = try await task.value
            renderTask = nil
            guard !Task.isCancelled else { return }
            renderedImage = rendered
        } catch is CancellationError {
            renderTask = nil
        } catch {
            renderTask = nil
            guard !Task.isCancelled else { return }
            renderErrorMessage = error.localizedDescription
            isEstimatingSize = false
        }
    }

    func showToast(_ message: String, isError: Bool = false) {
        toastTask?.cancel()
        toastIsError = isError
        withAnimation(AppleMotion.snappy) { toastMessage = message }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(AppleMotion.gentle) { toastMessage = nil }
        }
    }
}
