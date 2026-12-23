// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation
import ImageIO
import UIKit

/// Disk-backed pool of dense screen-recording frames stored in the host app's `temporaryDirectory`.
///
/// Keeps full-resolution payloads out of heap RAM while retaining tiny 64×64 grayscale signatures
/// in memory so primary sparse keyframes can be chosen immediately and intermediate frames can be
/// loaded on demand whenever `StitchEngine` needs to bridge a fast-scroll gap or trailing outlier.
final class CaptureFrameStore: @unchecked Sendable {

    static let maxFrames = 300
    static let maxTotalBytes: Int64 = 512 * 1024 * 1024

    enum StoreError: Error, LocalizedError {
        case invalidPayload
        case capacityExceeded
        case writeFailed(Error)

        var errorDescription: String? {
            switch self {
            case .invalidPayload: return "录制帧数据无效"
            case .capacityExceeded: return "录制帧缓存已达上限"
            case .writeFailed(let error): return "写入缓存失败：\(error.localizedDescription)"
            }
        }
    }

    struct Entry {
        let index: Int
        let fileURL: URL
        let signature: [Float]
        let timestamp: TimeInterval
        let byteCount: Int64
    }

    private let lock = NSLock()
    private var directoryURL: URL
    private var entries: [Entry] = []
    private var totalBytes: Int64 = 0

    internal var storageDirectoryURL: URL {
        lock.withLock { directoryURL }
    }

    init() {
        directoryURL = Self.makeDirectory()
    }

    deinit {
        try? FileManager.default.removeItem(at: directoryURL)
    }

    var count: Int {
        lock.withLock { entries.count }
    }

    /// Removes orphaned `PostShotCapture-*` temp directories left behind by prior crashed runs.
    static func cleanupOrphanedDirectories(excluding activeURL: URL? = nil, olderThan minAge: TimeInterval = 0) {
        let fm = FileManager.default
        let activePath = activeURL?.standardizedFileURL.path
        let now = Date()
        guard let items = try? fm.contentsOfDirectory(
            at: fm.temporaryDirectory, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey], options: [.skipsHiddenFiles]
        ) else { return }
        for item in items where item.lastPathComponent.hasPrefix("PostShotCapture-") {
            if let activePath, item.standardizedFileURL.path == activePath { continue }
            let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            guard vals?.isDirectory == true else { continue }
            if minAge > 0, let mod = vals?.contentModificationDate, now.timeIntervalSince(mod) < minAge { continue }
            try? fm.removeItem(at: item)
        }
    }

    /// Writes one encoded frame to disk and returns its pool index plus a small UI preview image.
    func append(
        _ data: Data, timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> (index: Int, thumbnail: UIImage)? {
        try? appendThrowing(data, timestamp: timestamp)
    }

    private func canFit(_ payloadBytes: Int64) -> Bool {
        entries.count < Self.maxFrames && totalBytes + payloadBytes <= Self.maxTotalBytes
    }

    /// Writes one encoded frame to disk, enforcing capacity caps and surfacing I/O errors explicitly.
    func appendThrowing(
        _ data: Data, timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) throws -> (index: Int, thumbnail: UIImage) {
        guard !data.isEmpty,
              let thumbCG = Self.makeThumbnailCGImage(from: data, maxPixel: 240),
              let sig = Self.signature(from: thumbCG) else {
            throw StoreError.invalidPayload
        }
        let payloadBytes = Int64(data.count)
        let (idx, dir) = try lock.withLock { () -> (Int, URL) in
            guard canFit(payloadBytes) else { throw StoreError.capacityExceeded }
            return (entries.count, directoryURL)
        }
        let fileURL = dir.appendingPathComponent(String(format: "frame-%05d.img", idx))
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw StoreError.writeFailed(error)
        }
        let finalIndex: Int
        do {
            finalIndex = try lock.withLock { () throws -> Int in
                guard entries.count == idx, directoryURL == dir else { throw StoreError.writeFailed(CocoaError(.fileWriteUnknown)) }
                guard canFit(payloadBytes) else { throw StoreError.capacityExceeded }
                let next = entries.count
                entries.append(Entry(index: next, fileURL: fileURL, signature: sig, timestamp: timestamp, byteCount: payloadBytes))
                totalBytes += payloadBytes
                return next
            }
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
            throw error
        }
        return (finalIndex, UIImage(cgImage: thumbCG))
    }

    /// Removes trailing contiguous entries whose timestamp is at or after `cutoffTime` and deletes
    /// their disk files, returning the number of remaining entries in the pool.
    @discardableResult
    func trimTail(since cutoffTime: TimeInterval) -> Int {
        let (removedURLs, remaining) = lock.withLock { () -> ([URL], Int) in
            var removed: [URL] = []
            while let last = entries.last, last.timestamp >= cutoffTime {
                removed.append(last.fileURL)
                totalBytes = max(0, totalBytes - last.byteCount)
                entries.removeLast()
            }
            return (removed, entries.count)
        }
        for url in removedURLs { try? FileManager.default.removeItem(at: url) }
        return remaining
    }

    /// Deletes all stored frame files and prepares a fresh temporary directory.
    func reset() {
        let oldDir = lock.withLock { () -> URL in
            let prev = directoryURL
            entries.removeAll()
            totalBytes = 0
            directoryURL = Self.makeDirectory()
            return prev
        }
        try? FileManager.default.removeItem(at: oldDir)
    }

    /// Loads and normalizes a full-resolution `CGImage` at `poolIndex` on demand from disk.
    func loadCGImage(at poolIndex: Int) -> CGImage? {
        guard let url = url(for: poolIndex),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let normalized = try? ImageNormalizer.normalize(data: data) else { return nil }
        return normalized.image
    }

    /// Decodes a `SelectedImage` (full `CGImage` + strip thumbnail) at `poolIndex` from disk.
    func loadSelectedImage(at poolIndex: Int) throws -> SelectedImage {
        guard let url = url(for: poolIndex) else { throw ImageLoadError.decodeFailed }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try ImageDecoder.decode(data)
    }

    /// Decodes `indices` concurrently with bounded parallelism, preserving input order and `poolIndex`.
    func loadSelectedImages(
        at indices: [Int], maxConcurrency: Int = 4
    ) async -> (loaded: [SelectedImage], failedIndices: [Int]) {
        guard !indices.isEmpty else { return ([], []) }
        let limit = min(max(1, maxConcurrency), indices.count)
        let slots = await withTaskGroup(of: (Int, Result<SelectedImage, Error>).self) { group in
            for pos in 0..<limit {
                group.addTask(priority: .userInitiated) { [self] in (pos, self.decodeResult(poolIndex: indices[pos])) }
            }
            var next = limit, buffer = [Result<SelectedImage, Error>?](repeating: nil, count: indices.count)
            for await (pos, outcome) in group {
                buffer[pos] = outcome
                if next < indices.count {
                    let submitPos = next
                    next += 1
                    group.addTask(priority: .userInitiated) { [self] in (submitPos, self.decodeResult(poolIndex: indices[submitPos])) }
                }
            }
            return buffer
        }
        var loaded: [SelectedImage] = [], failed: [Int] = []
        for (pos, slot) in slots.enumerated() {
            if case .success(let item) = slot { loaded.append(item) } else { failed.append(pos) }
        }
        return (loaded, failed)
    }

    private func decodeResult(poolIndex: Int) -> Result<SelectedImage, Error> {
        Result { var item = try loadSelectedImage(at: poolIndex); item.poolIndex = poolIndex; return item }
    }

    /// Selects a sparse primary keyframe subset (~`strideFraction` scroll per step) from the dense
    /// pool while keeping intermediate frames on disk for `StitchEngine` gap backfill.
    /// Automatically trims trailing app-switcher / off-app transition signatures before selection.
    func selectPrimaryIndices(strideFraction: Float = 0.55) -> [Int] {
        lock.lock(); let snapshot = entries; lock.unlock()
        let active = Array(snapshot.prefix(Self.trimmedSessionEndCount(signatures: snapshot.map(\.signature))))
        guard active.count > 2 else { return active.map(\.index) }
        let sigs = active.map(\.signature), idxs = active.map(\.index)
        if let chosen = CapturePrimarySelector.selectPrimaryIndices(signatures: sigs, indices: idxs, strideFraction: strideFraction) {
            return chosen
        }
        var cfg = FrameSelector.Config()
        cfg.minInterval = 0; cfg.minScrollFraction = strideFraction
        cfg.settleInterval = .infinity; cfg.settledMinScrollFraction = strideFraction; cfg.maxFrames = active.count
        let selector = FrameSelector.Engine(config: cfg)
        var chosen: [Int] = []
        for (step, entry) in active.enumerated() where selector.consider(entry.signature, at: TimeInterval(step)).isKeep {
            chosen.append(entry.index)
        }
        if let last = active.last, chosen.last != last.index {
            let needsTail = chosen.last.map { FrameSelector.meanAbsDiff(snapshot[$0].signature, last.signature) >= cfg.duplicateThreshold } ?? true
            if needsTail { chosen.append(last.index) }
        }
        return chosen.count < 2 ? [active[0].index, active[active.count - 1].index] : chosen
    }

    /// Pure detector that returns the session prefix length after excluding trailing off-app
    /// transition frames (e.g. App Switcher carousel, Control Center, or host UI).
    ///
    /// Note: sequences shorter than 4 frames bypass Layer 2, and when `>= 50%` of a short sequence
    /// consists of outlier frames the lower-median chrome profile may still be dominated by
    /// outliers; Layer 3 full-resolution `StitchGraphResolver` serves as the final safeguard.
    static func trimmedSessionEndCount(signatures: [[Float]], gridSize: Int = 64) -> Int {
        guard signatures.count >= 4, gridSize >= 16, signatures.allSatisfy({ $0.count == gridSize * gridSize }) else {
            return signatures.count
        }
        let profile = chromeMedianProfile(signatures: signatures, gridSize: gridSize)
        let diffs = signatures.map { chromeDiff(from: $0, profile: profile, gridSize: gridSize) }
        let sorted = diffs.sorted()
        let outlierThreshold = max(0.085, sorted[(sorted.count - 1) / 2] * 2.5 + 0.03)
        var end = signatures.count, trimmedAny = false
        while end > 2, diffs[end - 1] > outlierThreshold,
              !isDenseVerticalScroll(prev: signatures[end - 2], curr: signatures[end - 1], gridSize: gridSize) {
            end -= 1
            trimmedAny = true
        }
        if trimmedAny, end > 2 {
            let idx = end - 1
            let abrupt = diffs[idx] > outlierThreshold * 0.75
                && !isDenseVerticalScroll(prev: signatures[idx - 1], curr: signatures[idx], gridSize: gridSize)
                && chromeDiff(signatures[idx - 1], signatures[idx], gridSize: gridSize) >= 0.055
            if abrupt { end -= 1 }
        }
        return end >= 2 ? end : signatures.count
    }

    private static func chromeRows(gridSize: Int) -> [Int] {
        let t0 = max(0, gridSize * 3 / 64), b0 = max(0, gridSize * 55 / 64)
        return Array(t0..<min(gridSize, max(t0 + 1, gridSize * 9 / 64)))
            + Array(b0..<min(gridSize, max(b0 + 1, gridSize * 61 / 64)))
    }

    private static func chromeMedianProfile(signatures: [[Float]], gridSize: Int) -> [Float] {
        let rows = chromeRows(gridSize: gridSize)
        var profile = [Float](repeating: 0, count: rows.count * gridSize)
        var scratch = [Float](repeating: 0, count: signatures.count)
        var outIdx = 0
        for row in rows {
            for col in 0..<gridSize {
                let px = row * gridSize + col
                for i in signatures.indices { scratch[i] = signatures[i][px] }
                profile[outIdx] = lowerMedian(&scratch)
                outIdx += 1
            }
        }
        return profile
    }

    private static func lowerMedian(_ values: inout [Float]) -> Float {
        var lo = 0, hi = values.count - 1
        let target = (values.count - 1) / 2
        while lo < hi {
            let pivot = values[lo + (hi - lo) / 2]
            var lt = lo, i = lo, gt = hi
            while i <= gt {
                if values[i] < pivot { values.swapAt(lt, i); lt += 1; i += 1 }
                else if values[i] > pivot { values.swapAt(i, gt); gt -= 1 }
                else { i += 1 }
            }
            if target < lt { hi = lt - 1 } else if target > gt { lo = gt + 1 } else { return values[target] }
        }
        return values[lo]
    }

    private static func chromeDiff(from signature: [Float], profile: [Float], gridSize: Int) -> Float {
        var sum: Float = 0, outIdx = 0
        for row in chromeRows(gridSize: gridSize) {
            for col in 0..<gridSize {
                sum += abs(signature[row * gridSize + col] - profile[outIdx])
                outIdx += 1
            }
        }
        return outIdx > 0 ? sum / Float(outIdx) : 0
    }

    private static func chromeDiff(_ a: [Float], _ b: [Float], gridSize: Int) -> Float {
        let rows = chromeRows(gridSize: gridSize)
        var sum: Float = 0
        for row in rows {
            let base = row * gridSize
            for col in 0..<gridSize { sum += abs(a[base + col] - b[base + col]) }
        }
        return rows.isEmpty ? 0 : sum / Float(rows.count * gridSize)
    }

    private static func activeBandDiff(_ a: [Float], _ b: [Float], gridSize: Int) -> Float {
        let startIdx = (gridSize / 8) * gridSize, endIdx = (gridSize - gridSize / 8) * gridSize
        guard endIdx > startIdx else { return 0 }
        var sum: Float = 0
        for i in startIdx..<endIdx { sum += abs(a[i] - b[i]) }
        return sum / Float(endIdx - startIdx)
    }

    private static func isDenseVerticalScroll(prev: [Float], curr: [Float], gridSize: Int) -> Bool {
        let startRow = gridSize / 8, rowCount = gridSize - 2 * startRow
        let maxShift = min(rowCount / 2, 24)
        guard maxShift >= 1 else { return false }
        let zeroLag = activeBandDiff(prev, curr, gridSize: gridSize)
        let down = minShiftedDiff(movingUp: curr, reference: prev, startRow: startRow, rowCount: rowCount, width: gridSize, maxShift: maxShift)
        let up = minShiftedDiff(movingUp: prev, reference: curr, startRow: startRow, rowCount: rowCount, width: gridSize, maxShift: maxShift)
        let best = min(down, up)
        return best < 0.055 && best < zeroLag * 0.70
    }

    private static func minShiftedDiff(
        movingUp a: [Float], reference b: [Float], startRow: Int, rowCount: Int, width: Int, maxShift: Int
    ) -> Float {
        var best: Float = .greatestFiniteMagnitude
        let aBase = startRow * width
        for s in 0...maxShift {
            let bBase = (startRow + s) * width
            if s >= 1 {
                let count = (rowCount - s) * width
                var sum: Float = 0
                for i in 0..<count { sum += abs(a[aBase + i] - b[bBase + i]) }
                best = min(best, sum / Float(count))
            }
            if s < maxShift, rowCount - s - 1 > 0 {
                let count = (rowCount - s - 1) * width
                var sum: Float = 0
                for i in 0..<count { sum += abs(a[aBase + i] - 0.5 * (b[bBase + i] + b[bBase + width + i])) }
                best = min(best, sum / Float(count))
            }
        }
        return best
    }

    private func url(for poolIndex: Int) -> URL? {
        lock.withLock { entries.indices.contains(poolIndex) ? entries[poolIndex].fileURL : nil }
    }

    private static func makeDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PostShotCapture-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func makeThumbnailCGImage(from data: Data, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary)
    }

    private static func signature(from image: CGImage, size: Int = 64) -> [Float]? {
        var gray = [UInt8](repeating: 0, count: size * size)
        let ok: Bool = gray.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress, width: size, height: size, bitsPerComponent: 8,
                bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        return ok ? gray.map { Float($0) / 255.0 } : nil
    }
}
