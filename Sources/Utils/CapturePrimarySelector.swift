// SPDX-License-Identifier: AGPL-3.0-or-later
import Accelerate
import Foundation

/// Background-subtracted primary keyframe selector for dense screen-recording frame pools.
///
/// Subtracts the per-pixel temporal median across the active middle band so static high-contrast
/// wallpapers and fixed chrome cancel to near zero, then greedily walks forward using vectorized
/// 2D NCC on the remaining scrolling foreground.
enum CapturePrimarySelector {
    private static let uniqueDiffThreshold: Float = 0.015
    private static let minUniqueFrames = 5
    private static let maxBackgroundSamples = 24
    private static let minForegroundRMS: Float = 0.015
    private static let overlapNCCThreshold: Float = 0.42
    private static let tailDiffThreshold: Float = 0.008
    private static let minMeanEnergy: Float = 0.00005

    static func selectPrimaryIndices(
        signatures: [[Float]], indices: [Int], strideFraction: Float = 0.55, gridSize: Int = 64
    ) -> [Int]? {
        let expectedLen = gridSize * gridSize
        guard signatures.count > 2, signatures.count == indices.count, gridSize >= 16,
              signatures.allSatisfy({ $0.count == expectedLen }) else { return nil }
        let unique = uniqueFrameIndices(signatures: signatures, threshold: uniqueDiffThreshold)
        guard unique.count >= minUniqueFrames else { return nil }

        let topRows = gridSize / 8
        let activeRows = gridSize - 2 * topRows
        let activeStart = topRows * gridSize, activeCount = activeRows * gridSize
        guard activeRows > 8 else { return nil }

        let samples = evenSampleIndices(from: unique, maxCount: maxBackgroundSamples)
        let background = temporalMedianBackground(
            signatures: signatures, sampleIndices: samples, activeStart: activeStart, activeCount: activeCount
        )
        let foregrounds = subtractBackground(
            signatures: signatures, background: background, activeStart: activeStart, activeCount: activeCount
        )
        guard medianRMS(foregrounds, count: activeCount) >= minForegroundRMS else { return nil }

        let targetShift = max(4, Int((Float(gridSize) * min(max(strideFraction, 0.20), 0.62)).rounded()))
        let maxShift = min(activeRows - 8, max(targetShift + 4, 40))
        guard maxShift >= 1 else { return nil }
        return greedyWalk(
            signatures: signatures, indices: indices, foregrounds: foregrounds,
            gridSize: gridSize, activeRows: activeRows, targetShift: targetShift, maxShift: maxShift
        )
    }

    private static func uniqueFrameIndices(signatures: [[Float]], threshold: Float) -> [Int] {
        var unique = [0]
        var lastIdx = 0
        for i in 1..<signatures.count {
            if FrameSelector.meanAbsDiff(signatures[lastIdx], signatures[i]) >= threshold {
                unique.append(i)
                lastIdx = i
            }
        }
        return unique
    }

    private static func evenSampleIndices(from source: [Int], maxCount: Int) -> [Int] {
        guard source.count > maxCount, maxCount > 1 else { return source }
        return (0..<maxCount).map { source[($0 * (source.count - 1)) / (maxCount - 1)] }
    }

    private static func temporalMedianBackground(
        signatures: [[Float]], sampleIndices: [Int], activeStart: Int, activeCount: Int
    ) -> [Float] {
        var bg = [Float](repeating: 0, count: activeCount)
        var scratch = [Float](repeating: 0, count: sampleIndices.count)
        let n = sampleIndices.count
        let mid = n / 2
        for i in 0..<activeCount {
            let px = activeStart + i
            for s in 0..<n { scratch[s] = signatures[sampleIndices[s]][px] }
            scratch.sort()
            bg[i] = n.isMultiple(of: 2) ? 0.5 * (scratch[mid - 1] + scratch[mid]) : scratch[mid]
        }
        return bg
    }

    private static func subtractBackground(
        signatures: [[Float]], background: [Float], activeStart: Int, activeCount: Int
    ) -> [[Float]] {
        signatures.map { sig in
            var fg = [Float](repeating: 0, count: activeCount)
            for i in 0..<activeCount { fg[i] = sig[activeStart + i] - background[i] }
            return fg
        }
    }

    private static func medianRMS(_ foregrounds: [[Float]], count: Int) -> Float {
        guard !foregrounds.isEmpty, count > 0 else { return 0 }
        let invCount = Float(1) / Float(count)
        var values = [Float]()
        values.reserveCapacity(foregrounds.count)
        for fg in foregrounds {
            var sumSq: Float = 0
            vDSP_svesq(fg, 1, &sumSq, vDSP_Length(count))
            values.append((sumSq * invCount).squareRoot())
        }
        values.sort()
        let mid = values.count / 2
        return values.count.isMultiple(of: 2) ? 0.5 * (values[mid - 1] + values[mid]) : values[mid]
    }

    private static func greedyWalk(
        signatures: [[Float]], indices: [Int], foregrounds: [[Float]],
        gridSize: Int, activeRows: Int, targetShift: Int, maxShift: Int
    ) -> [Int] {
        var chosen = [indices[0]]
        var lastChosenPos = 0, anchor = 0, k = 1
        var lastOverlapping: Int?
        while k < signatures.count {
            let best = bestForegroundShift(
                foregrounds[anchor], foregrounds[k], width: gridSize, rows: activeRows, maxShift: maxShift
            )
            if best.ncc >= overlapNCCThreshold {
                lastOverlapping = k
                if best.shift >= targetShift {
                    chosen.append(indices[k]); lastChosenPos = k; anchor = k; lastOverlapping = nil
                }
                k += 1
            } else if let prev = lastOverlapping, prev > anchor {
                chosen.append(indices[prev]); lastChosenPos = prev; anchor = prev; lastOverlapping = nil
                // Re-evaluate k against the newly committed anchor.
            } else {
                chosen.append(indices[k]); lastChosenPos = k; anchor = k; k += 1
            }
        }
        let finalPos = signatures.count - 1
        if chosen.last != indices[finalPos],
           FrameSelector.meanAbsDiff(signatures[lastChosenPos], signatures[finalPos]) >= tailDiffThreshold {
            chosen.append(indices[finalPos])
        }
        return chosen.count < 2 ? [indices[0], indices[finalPos]] : chosen
    }

    private static func bestForegroundShift(
        _ anchor: [Float], _ candidate: [Float], width: Int, rows: Int, maxShift: Int
    ) -> (shift: Int, ncc: Float) {
        var bestShift = 0
        var bestNCC: Float = -1
        for shift in 0...maxShift {
            if let down = shiftedNCC(movingUp: candidate, reference: anchor, width: width, rows: rows, shift: shift),
               down > bestNCC {
                bestNCC = down
                bestShift = shift
            }
            if shift > 0,
               let up = shiftedNCC(movingUp: anchor, reference: candidate, width: width, rows: rows, shift: shift),
               up > bestNCC {
                bestNCC = up
                bestShift = shift
            }
        }
        return (bestShift, bestNCC)
    }

    private static func shiftedNCC(
        movingUp a: [Float], reference b: [Float], width: Int, rows: Int, shift: Int
    ) -> Float? {
        let overlapRows = rows - shift
        guard overlapRows > 0 else { return nil }
        let count = overlapRows * width
        let refOffset = shift * width
        let minEnergy = Float(count) * minMeanEnergy
        let len = vDSP_Length(count)
        return a.withUnsafeBufferPointer { aPtr in
            b.withUnsafeBufferPointer { bPtr in
                guard let aBase = aPtr.baseAddress, let bBase = bPtr.baseAddress else { return nil }
                let bShifted = bBase.advanced(by: refOffset)
                var energyA: Float = 0, energyB: Float = 0, dot: Float = 0
                vDSP_svesq(aBase, 1, &energyA, len)
                vDSP_svesq(bShifted, 1, &energyB, len)
                guard energyA >= minEnergy, energyB >= minEnergy else { return nil }
                vDSP_dotpr(aBase, 1, bShifted, 1, &dot, len)
                return dot / (energyA * energyB).squareRoot()
            }
        }
    }
}
