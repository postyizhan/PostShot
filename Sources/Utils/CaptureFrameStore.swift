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

    struct Entry {
        let index: Int
        let fileURL: URL
        let signature: [Float]
        let timestamp: TimeInterval
    }

    private let lock = NSLock()
    private var directoryURL: URL
    private var entries: [Entry] = []

    init() {
        directoryURL = Self.makeDirectory()
    }

    deinit {
        try? FileManager.default.removeItem(at: directoryURL)
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    /// Writes one encoded frame to disk and returns its pool index plus a small UI preview image.
    func append(
        _ data: Data, timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> (index: Int, thumbnail: UIImage)? {
        guard !data.isEmpty,
              let thumbCG = Self.makeThumbnailCGImage(from: data, maxPixel: 240),
              let sig = Self.signature(from: thumbCG) else { return nil }

        lock.lock()
        let idx = entries.count
        let dir = directoryURL
        lock.unlock()

        let fileURL = dir.appendingPathComponent(String(format: "frame-%05d.img", idx))
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            return nil
        }

        lock.lock()
        let finalIndex = entries.count
        guard finalIndex == idx && directoryURL == dir else {
            // Reset or concurrent append raced with write: discard orphaned write outside lock.
            lock.unlock()
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        entries.append(Entry(index: finalIndex, fileURL: fileURL, signature: sig, timestamp: timestamp))
        lock.unlock()
        return (finalIndex, UIImage(cgImage: thumbCG))
    }

    /// Removes trailing contiguous entries whose timestamp is at or after `cutoffTime` and deletes
    /// their disk files, returning the number of remaining entries in the pool.
    @discardableResult
    func trimTail(since cutoffTime: TimeInterval) -> Int {
        lock.lock()
        var removedURLs: [URL] = []
        while let last = entries.last, last.timestamp >= cutoffTime {
            removedURLs.append(last.fileURL)
            entries.removeLast()
        }
        let remaining = entries.count
        lock.unlock()
        for url in removedURLs {
            try? FileManager.default.removeItem(at: url)
        }
        return remaining
    }

    /// Deletes all stored frame files and prepares a fresh temporary directory.
    func reset() {
        lock.lock()
        let oldDir = directoryURL
        entries.removeAll()
        directoryURL = Self.makeDirectory()
        lock.unlock()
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
        guard let url = url(for: poolIndex),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw ImageLoadError.decodeFailed
        }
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
                let poolIdx = indices[pos]
                group.addTask(priority: .userInitiated) { [self] in (pos, self.decodeResult(poolIndex: poolIdx)) }
            }
            var next = limit, buffer = [Result<SelectedImage, Error>?](repeating: nil, count: indices.count)
            for await (pos, outcome) in group {
                buffer[pos] = outcome
                if next < indices.count {
                    let submitPos = next, poolIdx = indices[submitPos]; next += 1
                    group.addTask(priority: .userInitiated) { [self] in (submitPos, self.decodeResult(poolIndex: poolIdx)) }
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
        guard signatures.count >= 4, gridSize >= 16,
              signatures.allSatisfy({ $0.count == gridSize * gridSize }) else {
            return signatures.count
        }
        let profile = chromeMedianProfile(signatures: signatures, gridSize: gridSize)
        let diffs = signatures.map { chromeDiff(from: $0, profile: profile, gridSize: gridSize) }
        let sorted = diffs.sorted()
        let medianDiff = sorted[(sorted.count - 1) / 2]
        let outlierThreshold = max(0.085, medianDiff * 2.5 + 0.03)

        var end = signatures.count
        var trimmedAny = false
        while end > 2 {
            let idx = end - 1
            if diffs[idx] > outlierThreshold,
               !isDenseVerticalScroll(prev: signatures[idx - 1], curr: signatures[idx], gridSize: gridSize) {
                end -= 1
                trimmedAny = true
            } else {
                break
            }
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

    private static func chromeRowRanges(gridSize: Int) -> (top: Range<Int>, bottom: Range<Int>) {
        let topStart = max(0, gridSize * 3 / 64)
        let topEnd = min(gridSize, max(topStart + 1, gridSize * 9 / 64))
        let botStart = max(0, gridSize * 55 / 64)
        let botEnd = min(gridSize, max(botStart + 1, gridSize * 61 / 64))
        return (topStart..<topEnd, botStart..<botEnd)
    }

    private static func chromeMedianProfile(signatures: [[Float]], gridSize: Int) -> [Float] {
        let ranges = chromeRowRanges(gridSize: gridSize)
        let total = (ranges.top.count + ranges.bottom.count) * gridSize
        var profile = [Float](repeating: 0, count: total)
        var scratch = [Float](repeating: 0, count: signatures.count)
        var outIdx = 0
        for range in [ranges.top, ranges.bottom] {
            for row in range {
                let base = row * gridSize
                for col in 0..<gridSize {
                    let px = base + col
                    for i in signatures.indices { scratch[i] = signatures[i][px] }
                    profile[outIdx] = lowerMedian(&scratch)
                    outIdx += 1
                }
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
                let v = values[i]
                if v < pivot { values.swapAt(lt, i); lt += 1; i += 1 }
                else if v > pivot { values.swapAt(i, gt); gt -= 1 }
                else { i += 1 }
            }
            if target < lt { hi = lt - 1 }
            else if target > gt { lo = gt + 1 }
            else { return values[target] }
        }
        return values[lo]
    }

    private static func chromeDiff(from signature: [Float], profile: [Float], gridSize: Int) -> Float {
        let ranges = chromeRowRanges(gridSize: gridSize)
        var sum: Float = 0
        var outIdx = 0
        for range in [ranges.top, ranges.bottom] {
            for row in range {
                let base = row * gridSize
                for col in 0..<gridSize {
                    sum += abs(signature[base + col] - profile[outIdx])
                    outIdx += 1
                }
            }
        }
        return outIdx > 0 ? sum / Float(outIdx) : 0
    }

    private static func chromeDiff(_ a: [Float], _ b: [Float], gridSize: Int) -> Float {
        let ranges = chromeRowRanges(gridSize: gridSize)
        var sum: Float = 0
        var count = 0
        for range in [ranges.top, ranges.bottom] {
            for row in range {
                let base = row * gridSize
                for col in 0..<gridSize { sum += abs(a[base + col] - b[base + col]) }
                count += gridSize
            }
        }
        return count > 0 ? sum / Float(count) : 0
    }

    private static func activeBandDiff(_ a: [Float], _ b: [Float], gridSize: Int) -> Float {
        let startRow = gridSize / 8
        let endRow = gridSize - startRow
        let startIdx = startRow * gridSize
        let endIdx = endRow * gridSize
        let count = endIdx - startIdx
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for i in startIdx..<endIdx { sum += abs(a[i] - b[i]) }
        return sum / Float(count)
    }

    private static func isDenseVerticalScroll(prev: [Float], curr: [Float], gridSize: Int) -> Bool {
        let startRow = gridSize / 8
        let rowCount = gridSize - 2 * startRow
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
            if s < maxShift {
                let halfRows = rowCount - s - 1
                if halfRows > 0 {
                    let count = halfRows * width
                    var sum: Float = 0
                    for i in 0..<count {
                        let blended = 0.5 * (b[bBase + i] + b[bBase + width + i])
                        sum += abs(a[aBase + i] - blended)
                    }
                    best = min(best, sum / Float(count))
                }
            }
        }
        return best
    }

    private func url(for poolIndex: Int) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard entries.indices.contains(poolIndex) else { return nil }
        return entries[poolIndex].fileURL
    }

    private static func makeDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PostShotCapture-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func makeThumbnailCGImage(from data: Data, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func signature(from image: CGImage, size: Int = 64) -> [Float]? {
        var gray = [UInt8](repeating: 0, count: size * size)
        let ok: Bool = gray.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress, width: size, height: size,
                bitsPerComponent: 8, bytesPerRow: size,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        return ok ? gray.map { Float($0) / 255.0 } : nil
    }
}
