// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import CoreGraphics
import UIKit
import Photos

/// Saves a stitched `CGImage` to the user's photo album, and optionally moves source
/// originals into the system "Recently Deleted" bin.
enum PhotoSaver {

    enum PhotoSaverError: LocalizedError {
        case authorizationDenied
        case encodingFailed
        case unsupportedFormat
        case saveFailed(Error)
        /// The user cancelled or denied the system delete-confirmation dialog.
        case deleteCancelled

        var errorDescription: String? {
            switch self {
            case .authorizationDenied:
                return "需要相册访问权限才能执行此操作。"
            case .encodingFailed:
                return "图像编码失败，无法保存到相册。"
            case .unsupportedFormat:
                return "当前格式不支持直接保存到相册。"
            case .saveFailed(let error):
                return "保存到相册失败：\(error.localizedDescription)"
            case .deleteCancelled:
                return "已取消删除原图。"
            }
        }
    }

    enum AlbumFallbackReason: Equatable, Sendable {
        case readWritePermissionUnavailable
        case albumOperationFailed
    }

    enum SaveOutcome: Equatable, Sendable {
        case savedToLibrary
        case savedToAlbum(String)
        case savedToLibraryFallback(targetAlbum: String, reason: AlbumFallbackReason)

        func toastMessage(prefix: String = "已保存", cleanedCache: Bool = false) -> String {
            let suffix = cleanedCache ? "，已清理录屏缓存" : ""
            switch self {
            case .savedToLibrary:
                return "\(prefix)到相册\(suffix)"
            case .savedToAlbum(let album):
                return "\(prefix)到「\(album)」\(suffix)"
            case .savedToLibraryFallback(let album, .readWritePermissionUnavailable):
                return "\(prefix)到所有照片（无相册管理权限，未归入「\(album)」）\(suffix)"
            case .savedToLibraryFallback(let album, .albumOperationFailed):
                return "\(prefix)到所有照片（归入「\(album)」失败）\(suffix)"
            }
        }
    }

    static func normalizedAlbumName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    // MARK: - Save

    /// Backward-compatible overload: saves `image` as PNG.
    static func save(_ image: CGImage) async throws {
        _ = try await save(image, format: .png, albumName: nil)
    }

    /// Saves `image` to the photo library or specified album in `format`.
    @discardableResult
    static func save(
        _ image: CGImage,
        format: ImageExporter.ImageFormat = .png,
        albumName: String? = nil
    ) async throws -> SaveOutcome {
        guard let album = normalizedAlbumName(albumName) else {
            try await saveWithAddOnlyAuthorization(image, format: format)
            return .savedToLibrary
        }

        let status = await requestReadWriteAuthorization()
        guard status == .authorized || status == .limited else {
            try await saveWithAddOnlyAuthorization(image, format: format)
            return .savedToLibraryFallback(
                targetAlbum: album,
                reason: .readWritePermissionUnavailable
            )
        }

        let data = try encodeImage(image, format: format)
        do {
            try await performSave(data, toAlbumNamed: album)
            return .savedToAlbum(album)
        } catch {
            try await performSave(data)
            return .savedToLibraryFallback(
                targetAlbum: album,
                reason: .albumOperationFailed
            )
        }
    }

    private static func saveWithAddOnlyAuthorization(
        _ image: CGImage,
        format: ImageExporter.ImageFormat
    ) async throws {
        let status = await requestAddOnlyAuthorization()
        guard status == .authorized || status == .limited else {
            throw PhotoSaverError.authorizationDenied
        }
        let data = try encodeImage(image, format: format)
        try await performSave(data)
    }

    // MARK: - Delete originals

    /// Requests that iOS move the specified photo assets to "Recently Deleted".
    ///
    /// iOS shows its own confirmation alert; if the user cancels, throws `deleteCancelled`.
    /// - Returns: the number of assets successfully requested for deletion.
    static func deleteOriginalAssets(identifiers: [String]) async throws -> Int {
        let filtered = identifiers.filter { !$0.isEmpty }
        guard !filtered.isEmpty else { return 0 }
        let status = await requestReadWriteAuthorization()
        guard status == .authorized || status == .limited else {
            throw PhotoSaverError.authorizationDenied
        }
        return try await performDelete(identifiers: filtered)
    }

    // MARK: - Authorization

    private static func requestAddOnlyAuthorization() async -> PHAuthorizationStatus {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
    }

    private static func requestReadWriteAuthorization() async -> PHAuthorizationStatus {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                continuation.resume(returning: status)
            }
        }
    }

    // MARK: - Encoding

    private static func encodeImage(_ image: CGImage, format: ImageExporter.ImageFormat) throws -> Data {
        if case .pdf = format { throw PhotoSaverError.unsupportedFormat }
        do {
            return try ImageExporter.export(image, as: format)
        } catch {
            throw PhotoSaverError.encodingFailed
        }
    }

    // MARK: - Persistence

    private static func findUserAlbum(named title: String) -> PHAssetCollection? {
        let collections = PHAssetCollection.fetchAssetCollections(
            with: .album,
            subtype: .albumRegular,
            options: nil
        )
        var match: PHAssetCollection?
        collections.enumerateObjects { collection, _, stop in
            if collection.localizedTitle == title {
                match = collection
                stop.pointee = true
            }
        }
        return match
    }

    private static func performSave(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                request.addResource(with: .photo, data: data, options: options)
            } completionHandler: { success, error in
                resumeSaveContinuation(continuation, success: success, error: error)
            }
        }
    }

    private static func performSave(_ data: Data, toAlbumNamed title: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                let assetRequest = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                assetRequest.addResource(with: .photo, data: data, options: options)
                guard let placeholder = assetRequest.placeholderForCreatedAsset else { return }
                if let existingAlbum = findUserAlbum(named: title) {
                    PHAssetCollectionChangeRequest(for: existingAlbum)?
                        .addAssets([placeholder] as NSFastEnumeration)
                } else {
                    let createAlbum = PHAssetCollectionChangeRequest
                        .creationRequestForAssetCollection(withTitle: title)
                    createAlbum.addAssets([placeholder] as NSFastEnumeration)
                }
            } completionHandler: { success, error in
                resumeSaveContinuation(continuation, success: success, error: error)
            }
        }
    }

    private static func resumeSaveContinuation(
        _ continuation: CheckedContinuation<Void, Error>,
        success: Bool,
        error: Error?
    ) {
        if success {
            continuation.resume(returning: ())
        } else if let error {
            continuation.resume(throwing: PhotoSaverError.saveFailed(error))
        } else {
            let fallback = NSError(domain: "com.postshot.photosaver", code: -1)
            continuation.resume(throwing: PhotoSaverError.saveFailed(fallback))
        }
    }

    private static func performDelete(identifiers: [String]) async throws -> Int {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        guard assets.count > 0 else { return 0 }
        return try await withCheckedThrowingContinuation { continuation in
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets)
            } completionHandler: { success, error in
                if success {
                    continuation.resume(returning: assets.count)
                } else if let error {
                    let nsErr = error as NSError
                    let isUserCancelled =
                        (nsErr.domain == PHPhotosError.errorDomain && nsErr.code == PHPhotosError.userCancelled.rawValue)
                        || (nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSUserCancelledError)
                    if isUserCancelled {
                        continuation.resume(throwing: PhotoSaverError.deleteCancelled)
                    } else {
                        continuation.resume(throwing: PhotoSaverError.saveFailed(error))
                    }
                } else {
                    continuation.resume(throwing: PhotoSaverError.deleteCancelled)
                }
            }
        }
    }
}
