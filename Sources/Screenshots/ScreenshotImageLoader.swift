// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Photos
import OSLog
import os

/// Loads original screenshot bytes without losing source identity or orientation metadata.
enum ScreenshotImageLoader {

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.postshot.app",
        category: "ScreenshotImageLoader"
    )

    private typealias LoadedImage = (data: Data, orientation: CGImagePropertyOrientation)

    private struct RequestState: Sendable {
        var requestID: PHImageRequestID = PHInvalidImageRequestID
        var isCancelled = false
        var didFinish = false
        var continuation: CheckedContinuation<LoadedImage?, Never>?
    }

    struct Result {
        let sourceIndex: Int
        let sourceID: String
        let data: Data?
        let orientation: CGImagePropertyOrientation?
    }

    /// Returns exactly one result per requested identifier, preserving order and failures.
    static func loadImageData(for ids: [String]) async -> [Result] {
        let assetsByID = fetchAssetsByID(for: ids)
        var results: [Result] = []
        results.reserveCapacity(ids.count)
        for (index, id) in ids.enumerated() {
            if Task.isCancelled {
                results.append(Result(sourceIndex: index, sourceID: id, data: nil, orientation: nil))
                continue
            }
            guard let asset = assetsByID[id] else {
                logger.error("Asset not found for identifier \(id, privacy: .private)")
                results.append(Result(sourceIndex: index, sourceID: id, data: nil, orientation: nil))
                continue
            }
            guard let loaded = await requestData(for: asset) else {
                results.append(Result(sourceIndex: index, sourceID: id, data: nil, orientation: nil))
                continue
            }
            results.append(Result(
                sourceIndex: index,
                sourceID: id,
                data: loaded.data,
                orientation: loaded.orientation
            ))
        }
        return results
    }

    private static func fetchAssetsByID(for ids: [String]) -> [String: PHAsset] {
        guard !ids.isEmpty else { return [:] }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var map: [String: PHAsset] = [:]
        map.reserveCapacity(fetched.count)
        fetched.enumerateObjects { asset, _, _ in
            map[asset.localIdentifier] = asset
        }
        return map
    }

    private static func requestData(for asset: PHAsset) async -> LoadedImage? {
        let state = OSAllocatedUnfairLock(initialState: RequestState())
        let manager = PHImageManager.default()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                startImageRequest(
                    for: asset,
                    manager: manager,
                    state: state,
                    continuation: continuation
                )
            }
        } onCancel: {
            cancelImageRequest(manager: manager, state: state)
        }
    }

    private static func startImageRequest(
        for asset: PHAsset,
        manager: PHImageManager,
        state: OSAllocatedUnfairLock<RequestState>,
        continuation: CheckedContinuation<LoadedImage?, Never>
    ) {
        let alreadyCancelled = state.withLock { current -> Bool in
            if current.isCancelled {
                current.didFinish = true
                return true
            }
            current.continuation = continuation
            return false
        }
        if alreadyCancelled {
            continuation.resume(returning: nil)
            return
        }

        let requestID = manager.requestImageDataAndOrientation(
            for: asset,
            options: originalImageOptions()
        ) { data, _, orientation, info in
            if let isDegraded = info?[PHImageResultIsDegradedKey] as? Bool, isDegraded {
                return
            }
            let payload: LoadedImage? = data.map { ($0, orientation) }
            if payload == nil {
                logRequestFailure(assetID: asset.localIdentifier, info: info)
            }
            let pending = state.withLock { current -> CheckedContinuation<LoadedImage?, Never>? in
                guard !current.didFinish, let cont = current.continuation else { return nil }
                current.didFinish = true
                current.continuation = nil
                return cont
            }
            pending?.resume(returning: payload)
        }

        let shouldCancel = state.withLock { current -> Bool in
            current.requestID = requestID
            return current.isCancelled
        }
        if shouldCancel {
            manager.cancelImageRequest(requestID)
        }
    }

    private static func originalImageOptions() -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.isSynchronous = false
        options.version = .current
        return options
    }

    private static func cancelImageRequest(
        manager: PHImageManager,
        state: OSAllocatedUnfairLock<RequestState>
    ) {
        let (requestID, pending) = state.withLock { current -> (PHImageRequestID?, CheckedContinuation<LoadedImage?, Never>?) in
            current.isCancelled = true
            let id = current.requestID == PHInvalidImageRequestID ? nil : current.requestID
            guard !current.didFinish, let cont = current.continuation else {
                return (id, nil)
            }
            current.didFinish = true
            current.continuation = nil
            return (id, cont)
        }
        if let requestID {
            manager.cancelImageRequest(requestID)
        }
        pending?.resume(returning: nil)
    }

    private static func logRequestFailure(assetID: String, info: [AnyHashable: Any]?) {
        let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
        if cancelled { return }
        if let error = info?[PHImageErrorKey] as? Error {
            logger.error("Failed loading asset \(assetID, privacy: .private): \(error.localizedDescription, privacy: .public)")
        } else {
            logger.error("PHImageManager returned nil data for asset \(assetID, privacy: .private)")
        }
    }
}
