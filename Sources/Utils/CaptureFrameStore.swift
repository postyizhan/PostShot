// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation
import ImageIO
import UIKit

/// Disk-backed pool of dense recording frames in `temporaryDirectory`, keeping only 64×64
/// grayscale signatures in memory for primary keyframe selection and on-demand gap backfill.
final class CaptureFrameStore: @unchecked Sendable {

    static let maxFrames = 300
    static let maxTotalBytes: Int64 = 512 * 1024 * 1024

    enum StoreError: Error, LocalizedError {
        case invalidPayload
        case capacityExceeded
        case staleSession
        case writeFailed(Error)

        var errorDescription: String? {
            switch self {
            case .invalidPayload: return "录制帧数据无效"
            case .capacityExceeded: return "录制帧缓存已达上限"
            case .staleSession: return "录制会话已过期"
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
    private var currentSessionID: UInt64 = 0
    private var entries: [Entry] = []
    private var totalBytes: Int64 = 0

    internal var storageDirectoryURL: URL { lock.withLock { directoryURL } }
    var sessionID: UInt64 { lock.withLock { currentSessionID } }
    var count: Int { lock.withLock { entries.count } }

    init() {
        directoryURL = Self.makeDirectory()
    }

    deinit {
        try? FileManager.default.removeItem(at: directoryURL)
    }

    /// Removes orphaned `PostShotCapture-*` temp directories left behind by prior crashed runs.
    static func cleanupOrphanedDirectories(excluding activeURL: URL? = nil, olderThan minAge: TimeInterval = 0) {
        let fm = FileManager.default
        let activePath = activeURL?.standardizedFileURL.path
        let now = Date()
        guard let items = try? fm.contentsOfDirectory(
            at: fm.temporaryDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for item in items where item.lastPathComponent.hasPrefix("PostShotCapture-") {
            if let activePath, item.standardizedFileURL.path == activePath { continue }
            let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            guard vals?.isDirectory == true else { continue }
            if minAge > 0, let mod = vals?.contentModificationDate, now.timeIntervalSince(mod) < minAge { continue }
            try? fm.removeItem(at: item)
        }
    }

    func append(
        _ data: Data, timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime, expectedSessionID: UInt64? = nil
    ) -> (index: Int, thumbnail: UIImage)? {
        try? appendThrowing(data, timestamp: timestamp, expectedSessionID: expectedSessionID)
    }

    private func canFit(_ payloadBytes: Int64) -> Bool {
        entries.count < Self.maxFrames && totalBytes + payloadBytes <= Self.maxTotalBytes
    }

    /// Writes one encoded frame to disk, enforcing session ownership and capacity caps.
    func appendThrowing(
        _ data: Data, timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime, expectedSessionID: UInt64? = nil
    ) throws -> (index: Int, thumbnail: UIImage) {
        guard !data.isEmpty,
              let thumbCG = Self.makeThumbnailCGImage(from: data, maxPixel: 240),
              let sig = Self.signature(from: thumbCG) else {
            throw StoreError.invalidPayload
        }
        let payloadBytes = Int64(data.count)
        let (idx, dir) = try lock.withLock { () -> (Int, URL) in
            if let expectedSessionID, expectedSessionID != currentSessionID {
                throw StoreError.staleSession
            }
            guard canFit(payloadBytes) else { throw StoreError.capacityExceeded }
            return (entries.count, directoryURL)
        }
        let fileURL = dir.appendingPathComponent(String(format: "frame-%05d.img", idx))
        try writePayload(data, to: fileURL, expectedSessionID: expectedSessionID)
        let entry = Entry(index: idx, fileURL: fileURL, signature: sig, timestamp: timestamp, byteCount: payloadBytes)
        let finalIndex = try commitEntry(entry, dir: dir, expectedSessionID: expectedSessionID)
        return (finalIndex, UIImage(cgImage: thumbCG))
    }

    private func writePayload(_ data: Data, to fileURL: URL, expectedSessionID: UInt64?) throws {
        do {
            try data.write(to: fileURL, options: .withoutOverwriting)
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
            if let expectedSessionID, expectedSessionID != sessionID {
                throw StoreError.staleSession
            }
            throw StoreError.writeFailed(error)
        }
    }

    private func commitEntry(_ entry: Entry, dir: URL, expectedSessionID: UInt64?) throws -> Int {
        do {
            return try lock.withLock { () throws -> Int in
                if let expectedSessionID, expectedSessionID != currentSessionID {
                    throw StoreError.staleSession
                }
                guard entries.count == entry.index, directoryURL == dir else {
                    throw StoreError.writeFailed(CocoaError(.fileWriteUnknown))
                }
                guard canFit(entry.byteCount) else { throw StoreError.capacityExceeded }
                let next = entries.count
                entries.append(
                    Entry(index: next, fileURL: entry.fileURL, signature: entry.signature, timestamp: entry.timestamp, byteCount: entry.byteCount)
                )
                totalBytes += entry.byteCount
                return next
            }
        } catch {
            try? FileManager.default.removeItem(at: entry.fileURL)
            throw error
        }
    }

    /// Removes trailing entries at or after `cutoffTime` and deletes their disk files.
    @discardableResult
    func trimTail(since cutoffTime: TimeInterval, expectedSessionID: UInt64? = nil) -> Int {
        let (removedURLs, remaining) = lock.withLock { () -> ([URL], Int) in
            if let expectedSessionID, expectedSessionID != currentSessionID {
                return ([], entries.count)
            }
            var removed: [URL] = []
            while let last = entries.last, last.timestamp >= cutoffTime {
                removed.append(last.fileURL)
                totalBytes = max(0, totalBytes - last.byteCount)
                entries.removeLast()
            }
            return (removed, entries.count)
        }
        for url in removedURLs {
            try? FileManager.default.removeItem(at: url)
        }
        return remaining
    }

    /// Deletes stored frame files and creates a fresh directory. Returns `false` if `newSessionID` is stale.
    @discardableResult
    func reset(sessionID newSessionID: UInt64? = nil) -> Bool {
        let oldDir: URL? = lock.withLock {
            if let newSessionID {
                let behind = currentSessionID &- newSessionID
                if newSessionID != currentSessionID && behind < UInt64.max / 2 {
                    return nil
                }
                currentSessionID = newSessionID
            } else {
                currentSessionID &+= 1
            }
            let prev = directoryURL
            entries.removeAll()
            totalBytes = 0
            directoryURL = Self.makeDirectory()
            return prev
        }
        guard let oldDir else { return false }
        try? FileManager.default.removeItem(at: oldDir)
        return true
    }

    func loadCGImage(at poolIndex: Int) -> CGImage? {
        guard let url = url(for: poolIndex),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let normalized = try? ImageNormalizer.normalize(data: data) else { return nil }
        return normalized.image
    }

    func loadSelectedImage(at poolIndex: Int) throws -> SelectedImage {
        guard let url = url(for: poolIndex) else { throw ImageLoadError.decodeFailed }
        return try ImageDecoder.decode(try Data(contentsOf: url, options: .mappedIfSafe))
    }

    /// Decodes `indices` concurrently with bounded parallelism, preserving input order and `poolIndex`.
    func loadSelectedImages(at indices: [Int], maxConcurrency: Int = 4) async -> (loaded: [SelectedImage], failedIndices: [Int]) {
        guard !indices.isEmpty else { return ([], []) }
        let limit = min(max(1, maxConcurrency), indices.count)
        let slots = await withTaskGroup(of: (Int, Result<SelectedImage, Error>).self) { group in
            for pos in 0..<limit {
                group.addTask(priority: .userInitiated) { [self] in (pos, self.decodeResult(poolIndex: indices[pos])) }
            }
            var next = limit
            var buffer = [Result<SelectedImage, Error>?](repeating: nil, count: indices.count)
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
        var loaded: [SelectedImage] = []
        var failed: [Int] = []
        for (pos, slot) in slots.enumerated() {
            if case .success(let item) = slot { loaded.append(item) } else { failed.append(pos) }
        }
        return (loaded, failed)
    }

    private func decodeResult(poolIndex: Int) -> Result<SelectedImage, Error> {
        Result {
            var item = try loadSelectedImage(at: poolIndex)
            item.poolIndex = poolIndex
            return item
        }
    }

    /// Selects sparse primary keyframes (~`strideFraction` scroll per step) after tail trimming.
    func selectPrimaryIndices(strideFraction: Float = 0.55) -> [Int] {
        let snapshot = lock.withLock { entries }
        let endCount = Self.trimmedSessionEndCount(signatures: snapshot.map(\.signature))
        let active = Array(snapshot.prefix(endCount))
        guard active.count > 2 else { return active.map(\.index) }
        if let chosen = CapturePrimarySelector.selectPrimaryIndices(
            signatures: active.map(\.signature), indices: active.map(\.index), strideFraction: strideFraction
        ) {
            return chosen
        }
        var cfg = FrameSelector.Config()
        cfg.minInterval = 0
        cfg.minScrollFraction = strideFraction
        cfg.settleInterval = .infinity
        cfg.settledMinScrollFraction = strideFraction
        cfg.maxFrames = active.count
        let selector = FrameSelector.Engine(config: cfg)
        var chosen: [Int] = []
        for (step, entry) in active.enumerated() {
            if selector.consider(entry.signature, at: TimeInterval(step)).isKeep {
                chosen.append(entry.index)
            }
        }
        if let last = active.last, chosen.last != last.index {
            let needsTail = chosen.last.map {
                FrameSelector.meanAbsDiff(snapshot[$0].signature, last.signature) >= cfg.duplicateThreshold
            } ?? true
            if needsTail { chosen.append(last.index) }
        }
        return chosen.count < 2 ? [active[0].index, active[active.count - 1].index] : chosen
    }

    private func url(for poolIndex: Int) -> URL? {
        lock.withLock { entries.indices.contains(poolIndex) ? entries[poolIndex].fileURL : nil }
    }

    private static func makeDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PostShotCapture-\(UUID().uuidString)", isDirectory: true)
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
