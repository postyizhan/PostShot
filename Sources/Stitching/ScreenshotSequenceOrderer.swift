// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation

/// Recovers the top-to-bottom order of a small imported screenshot batch from overlap evidence,
/// automatically excluding up to `maxExcludedOutliers` unrelated screenshots (e.g. Control Center).
enum ScreenshotSequenceOrderer {
    static let maximumAutomaticCount = 12
    static let maxExcludedOutliers = 2

    private struct DPEntry {
        let score: Float
        let prev: Int
    }

    static func order(
        images: [CGImage],
        topCropFraction: Float,
        bottomCropFraction: Float,
        detectorConfig: OverlapDetector.Config = .init()
    ) -> [Int]? {
        guard images.count >= 2, images.count <= maximumAutomaticCount else { return nil }
        let cropped = images.compactMap {
            try? ImageNormalizer.crop(
                $0,
                topFraction: topCropFraction,
                bottomFraction: bottomCropFraction
            )
        }
        guard cropped.count == images.count else { return nil }
        let buffers = cropped.compactMap { PixelBuffer.from($0) }
        guard buffers.count == images.count else { return nil }
        return order(buffers: buffers, detectorConfig: detectorConfig)
    }

    static func order(
        buffers: [PixelBuffer],
        detectorConfig: OverlapDetector.Config = .init()
    ) -> [Int]? {
        guard buffers.count >= 2, buffers.count <= maximumAutomaticCount else { return nil }
        let scores = matchScores(buffers: buffers, config: detectorConfig)
        return bestLongestPath(scores: scores)
    }

    private static func matchScores(
        buffers: [PixelBuffer],
        config: OverlapDetector.Config
    ) -> [[Float?]] {
        let indices = Array(buffers.indices)
        return IndexedSlotBuffer<[Float?]>.map(indices, parallelThreshold: 3) { top in
            var row = Array<Float?>(repeating: nil, count: buffers.count)
            for bottom in buffers.indices where top != bottom {
                let result = OverlapDetector.detect(
                    top: buffers[top],
                    bottom: buffers[bottom],
                    config: config
                )
                if result.status == .matched {
                    row[bottom] = result.bestScore
                }
            }
            return row
        }
    }

    /// Held-Karp dynamic programming with parent pointers. Prefers a complete path over all
    /// screenshots; if an outlier breaks completeness, falls back to the longest valid chain
    /// dropping at most 2 outliers.
    private static func bestLongestPath(scores: [[Float?]]) -> [Int]? {
        let count = scores.count
        guard count >= 2, count < Int.bitWidth else { return nil }
        let stateCount = 1 << count
        var states = Array(
            repeating: Array<DPEntry?>(repeating: nil, count: count),
            count: stateCount
        )
        for index in 0..<count {
            states[1 << index][index] = DPEntry(score: 0, prev: -1)
        }
        fillDPStates(count: count, stateCount: stateCount, scores: scores, states: &states)
        return extractBestPath(count: count, stateCount: stateCount, states: states)
    }

    private static func fillDPStates(
        count: Int, stateCount: Int, scores: [[Float?]], states: inout [[DPEntry?]]
    ) {
        for mask in 1..<stateCount {
            for end in 0..<count {
                guard let entry = states[mask][end] else { continue }
                for next in 0..<count where mask & (1 << next) == 0 {
                    guard let edge = scores[end][next] else { continue }
                    let nextMask = mask | (1 << next)
                    let newScore = entry.score + edge
                    if states[nextMask][next]?.score ?? -.infinity < newScore {
                        states[nextMask][next] = DPEntry(score: newScore, prev: end)
                    }
                }
            }
        }
    }

    private static func extractBestPath(
        count: Int, stateCount: Int, states: [[DPEntry?]]
    ) -> [Int]? {
        let minLen = max(2, count - maxExcludedOutliers)
        for targetLen in stride(from: count, through: minLen, by: -1) {
            var bestScore: Float = -.infinity
            var bestMask = -1
            var bestEnd = -1
            for mask in 1..<stateCount where mask.nonzeroBitCount == targetLen {
                for end in 0..<count {
                    guard let entry = states[mask][end] else { continue }
                    if bestMask == -1 || entry.score > bestScore {
                        bestScore = entry.score
                        bestMask = mask
                        bestEnd = end
                    }
                }
            }
            if bestMask != -1 {
                return reconstructPath(mask: bestMask, end: bestEnd, states: states)
            }
        }
        return nil
    }

    private static func reconstructPath(mask: Int, end: Int, states: [[DPEntry?]]) -> [Int] {
        var path: [Int] = []
        var curMask = mask
        var curEnd = end
        while curEnd >= 0, let entry = states[curMask][curEnd] {
            path.append(curEnd)
            let prev = entry.prev
            curMask ^= (1 << curEnd)
            curEnd = prev
        }
        path.reverse()
        return path
    }
}
