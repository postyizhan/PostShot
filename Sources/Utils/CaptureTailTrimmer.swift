// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

extension CaptureFrameStore {

    /// Pure detector that returns the session prefix length after excluding trailing off-app
    /// transition frames (e.g. App Switcher carousel, Control Center, or host UI).
    ///
    /// Note: sequences shorter than 4 frames bypass Layer 2, and when `>= 50%` of a short sequence
    /// consists of outlier frames the lower-median chrome profile may still be dominated by
    /// outliers; Layer 3 full-resolution `StitchGraphResolver` serves as the final safeguard.
    static func trimmedSessionEndCount(signatures: [[Float]], gridSize: Int = 64) -> Int {
        guard signatures.count >= 4,
              gridSize >= 16,
              signatures.allSatisfy({ $0.count == gridSize * gridSize }) else {
            return signatures.count
        }
        let profile = chromeMedianProfile(signatures: signatures, gridSize: gridSize)
        let diffs = signatures.map { chromeDiff(from: $0, profile: profile, gridSize: gridSize) }
        let sorted = diffs.sorted()
        let outlierThreshold = max(0.085, sorted[(sorted.count - 1) / 2] * 2.5 + 0.03)
        var end = signatures.count
        var trimmedAny = false
        while end > 2,
              diffs[end - 1] > outlierThreshold,
              !isDenseVerticalScroll(prev: signatures[end - 2], curr: signatures[end - 1], gridSize: gridSize) {
            end -= 1
            trimmedAny = true
        }
        if trimmedAny, end > 2 {
            let idx = end - 1
            let abrupt = diffs[idx] > outlierThreshold * 0.75
                && !isDenseVerticalScroll(prev: signatures[idx - 1], curr: signatures[idx], gridSize: gridSize)
                && chromeDiff(signatures[idx - 1], signatures[idx], gridSize: gridSize) >= 0.055
            if abrupt {
                end -= 1
            }
        }
        return end >= 2 ? end : signatures.count
    }

    private static func chromeRows(gridSize: Int) -> [Int] {
        let topStart = max(0, gridSize * 3 / 64)
        let bottomStart = max(0, gridSize * 55 / 64)
        let topEnd = min(gridSize, max(topStart + 1, gridSize * 9 / 64))
        let bottomEnd = min(gridSize, max(bottomStart + 1, gridSize * 61 / 64))
        return Array(topStart..<topEnd) + Array(bottomStart..<bottomEnd)
    }

    private static func chromeMedianProfile(signatures: [[Float]], gridSize: Int) -> [Float] {
        let rows = chromeRows(gridSize: gridSize)
        var profile = [Float](repeating: 0, count: rows.count * gridSize)
        var scratch = [Float](repeating: 0, count: signatures.count)
        var outIdx = 0
        for row in rows {
            for col in 0..<gridSize {
                let px = row * gridSize + col
                for i in signatures.indices {
                    scratch[i] = signatures[i][px]
                }
                profile[outIdx] = lowerMedian(&scratch)
                outIdx += 1
            }
        }
        return profile
    }

    private static func lowerMedian(_ values: inout [Float]) -> Float {
        var lo = 0
        var hi = values.count - 1
        let target = (values.count - 1) / 2
        while lo < hi {
            let pivot = values[lo + (hi - lo) / 2]
            var lt = lo
            var i = lo
            var gt = hi
            while i <= gt {
                if values[i] < pivot {
                    values.swapAt(lt, i)
                    lt += 1
                    i += 1
                } else if values[i] > pivot {
                    values.swapAt(i, gt)
                    gt -= 1
                } else {
                    i += 1
                }
            }
            if target < lt {
                hi = lt - 1
            } else if target > gt {
                lo = gt + 1
            } else {
                return values[target]
            }
        }
        return values[lo]
    }

    private static func chromeDiff(from signature: [Float], profile: [Float], gridSize: Int) -> Float {
        var sum: Float = 0
        var outIdx = 0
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
            for col in 0..<gridSize {
                sum += abs(a[base + col] - b[base + col])
            }
        }
        return rows.isEmpty ? 0 : sum / Float(rows.count * gridSize)
    }

    private static func activeBandDiff(_ a: [Float], _ b: [Float], gridSize: Int) -> Float {
        let startIdx = (gridSize / 8) * gridSize
        let endIdx = (gridSize - gridSize / 8) * gridSize
        guard endIdx > startIdx else { return 0 }
        var sum: Float = 0
        for i in startIdx..<endIdx {
            sum += abs(a[i] - b[i])
        }
        return sum / Float(endIdx - startIdx)
    }

    private static func isDenseVerticalScroll(prev: [Float], curr: [Float], gridSize: Int) -> Bool {
        let startRow = gridSize / 8
        let rowCount = gridSize - 2 * startRow
        let maxShift = min(rowCount / 2, 24)
        guard maxShift >= 1 else { return false }
        let zeroLag = activeBandDiff(prev, curr, gridSize: gridSize)
        let best = FrameSelector.minShiftedDiff(
            curr,
            prev,
            maxShiftRows: maxShift,
            signatureSize: gridSize
        )
        return best < 0.055 && best < zeroLag * 0.70
    }
}
