// SPDX-License-Identifier: AGPL-3.0-or-later
import Accelerate
import CoreGraphics
import Foundation

enum MatchStatus: Equatable {
    case matched
    case duplicate
    /// Retained for compatibility with exhaustive callers; not emitted by `OverlapDetector`.
    case noOverlap
    case ambiguous
    case insufficientEvidence
    case invalidInput
}

struct OverlapCandidate: Equatable {
    let overlap: Int
    let score: Float
}

struct OverlapResult: Equatable {
    let status: MatchStatus
    let overlap: Int
    let bestScore: Float
    let secondBestScore: Float?
    let scoreMargin: Float?
    let candidates: [OverlapCandidate]
    let diagnostics: [String]
}

/// Conservative vertical-overlap matcher. Uncertain evidence is never represented by overlap zero.
enum OverlapDetector {
    private static let tallImageThreshold = 450
    private static let tallMinOverlapDivisor = 25
    private static let coarseLengthDamping = 24
    private static let competitorSeparationFraction: Float = 0.01
    private static let varianceEpsilon: Float = 1e-6
    private static let coarseRefineRadius = 3
    private static let maxPeakLimit = 8
    private static let minPeakSeparation = 12
    private static let peakSeparationDivisor = 32
    private static let minWideSeparation = 16

    struct Config {
        var minOverlap: Int = 16
        var maxOverlapFraction: Float = 0.985
        /// Edge-feature NCC floor calibrated against real sparse chat & web captures.
        var acceptThreshold: Float = 0.60
        /// Stricter floor for micro-scrolls above `maxOverlapFraction` (`98.5%..<100%`).
        var highOverlapAcceptThreshold: Float = 0.80
        /// Full-height correlation floor for near-duplicate broadcast frames.
        var nearDuplicateThreshold: Float = 0.92
        var candidateCount: Int = 12
        var duplicateThreshold: Float = 0.995
        var minimumScoreMargin: Float = 0.002
        var minCompetitorSeparation: Int = 16
    }

    static func detect(top: CGImage, bottom: CGImage, config: Config = Config()) -> OverlapResult {
        guard top.width == bottom.width, top.height == bottom.height,
              let a = PixelBuffer.from(top), let b = PixelBuffer.from(bottom) else {
            return invalid("Images must have equal positive canonical dimensions")
        }
        return detect(top: a, bottom: b, config: config)
    }

    static func detect(top a: PixelBuffer, bottom b: PixelBuffer, config: Config = Config()) -> OverlapResult {
        guard a.isStructurallyValid, b.isStructurallyValid, a.width == b.width,
              a.height == b.height else { return invalid("Malformed or unequal feature buffers") }
        guard isValidConfig(config) else { return invalid("Invalid detector configuration") }

        var scratchX: [Float] = []
        var scratchY: [Float] = []
        let fullScore = nccScore(aTail: a, bHead: b, overlap: a.height, scratchX: &scratchX, scratchY: &scratchY)
        if fullScore >= config.duplicateThreshold {
            return duplicateResult(height: a.height, score: fullScore)
        }

        let maxOverlap = min(
            Int(Float(a.height) * config.maxOverlapFraction),
            Int(Float(b.height) * config.maxOverlapFraction)
        )
        // On tall full-resolution screenshots, avoid 16-row (< 1% height) coincidences by scaling
        // the floor to ~4% of height while keeping `config.minOverlap` exact on compact test images.
        let scaledFloor = a.height >= tallImageThreshold
            ? max(config.minOverlap, a.height / tallMinOverlapDivisor)
            : config.minOverlap
        let effectiveMin = min(scaledFloor, maxOverlap)
        guard maxOverlap >= config.minOverlap, effectiveMin >= config.minOverlap else {
            return evidence("Too few rows for the configured overlap search")
        }
        let coarse = coarseCandidates(
            aMeans: a.rowMeans, bMeans: b.rowMeans,
            minOverlap: effectiveMin, maxOverlap: maxOverlap, keep: config.candidateCount,
            scratchX: &scratchX, scratchY: &scratchY
        )
        let ranked = buildRankedCandidates(
            coarse: coarse, maxOverlap: maxOverlap, top: a, bottom: b,
            config: config, scratchX: &scratchX, scratchY: &scratchY
        )
        return classify(ranked: ranked, fullScore: fullScore, fullHeight: a.height, config: config)
    }

    private static func isValidConfig(_ config: Config) -> Bool {
        config.minOverlap > 0 && config.candidateCount >= 2 &&
            config.maxOverlapFraction > 0 && config.maxOverlapFraction < 1 &&
            config.acceptThreshold >= -1 && config.acceptThreshold <= 1 &&
            config.highOverlapAcceptThreshold >= -1 && config.highOverlapAcceptThreshold <= 1 &&
            config.nearDuplicateThreshold >= -1 && config.nearDuplicateThreshold <= 1 &&
            config.duplicateThreshold >= -1 && config.duplicateThreshold <= 1 &&
            config.minimumScoreMargin.isFinite && config.minimumScoreMargin >= 0 &&
            config.minCompetitorSeparation >= 0
    }

    private static func duplicateResult(height: Int, score: Float) -> OverlapResult {
        OverlapResult(status: .duplicate, overlap: height, bestScore: score,
                      secondBestScore: nil, scoreMargin: nil,
                      candidates: [OverlapCandidate(overlap: height, score: score)], diagnostics: [])
    }

    /// Scores primary candidates and merges high-confidence micro-scroll peaks in `(maxOverlap, height)`.
    private static func buildRankedCandidates(
        coarse: [Int], maxOverlap: Int, top a: PixelBuffer, bottom b: PixelBuffer,
        config: Config, scratchX: inout [Float], scratchY: inout [Float]
    ) -> [OverlapCandidate] {
        var seen = Set(coarse)
        var combined: [OverlapCandidate] = []
        combined.reserveCapacity(coarse.count)
        for h in coarse {
            let score = nccScore(aTail: a, bHead: b, overlap: h, scratchX: &scratchX, scratchY: &scratchY)
            combined.append(OverlapCandidate(overlap: h, score: score))
        }
        let ceilingFloor = max(config.acceptThreshold, config.highOverlapAcceptThreshold)
        if maxOverlap + 1 < a.height {
            for h in (maxOverlap + 1)..<a.height where seen.insert(h).inserted {
                let score = nccScore(aTail: a, bHead: b, overlap: h, scratchX: &scratchX, scratchY: &scratchY)
                if score >= ceilingFloor {
                    combined.append(OverlapCandidate(overlap: h, score: score))
                }
            }
        }
        combined.sort { $0.score == $1.score ? $0.overlap < $1.overlap : $0.score > $1.score }
        return combined
    }

    private static func classify(
        ranked: [OverlapCandidate], fullScore: Float, fullHeight: Int, config: Config
    ) -> OverlapResult {
        let nearDupFloor = max(config.acceptThreshold, config.nearDuplicateThreshold)
        if fullScore >= nearDupFloor {
            let hasBetterPeak = ranked.first.map {
                $0.score.isFinite && $0.score > fullScore + config.minimumScoreMargin
            } ?? false
            if !hasBetterPeak {
                let fullSep = max(
                    config.minCompetitorSeparation,
                    Int((Float(fullHeight) * competitorSeparationFraction).rounded(.up))
                )
                let distinct = ranked.first { abs(fullHeight - $0.overlap) > fullSep }
                let beatsDistinct = distinct.map { fullScore - $0.score >= config.minimumScoreMargin } ?? true
                if beatsDistinct {
                    return duplicateResult(height: fullHeight, score: fullScore)
                }
            }
        }
        guard let best = ranked.first, best.score.isFinite, best.score > -1 else {
            return evidence("NCC variance was insufficient")
        }
        let separation = max(
            config.minCompetitorSeparation,
            Int((Float(best.overlap) * competitorSeparationFraction).rounded(.up))
        )
        let competitor = ranked.dropFirst().first { abs($0.overlap - best.overlap) > separation }
        let margin = competitor.map { best.score - $0.score }
        guard best.score >= config.acceptThreshold else {
            return OverlapResult(status: .insufficientEvidence, overlap: 0, bestScore: best.score,
                                 secondBestScore: competitor?.score, scoreMargin: margin,
                                 candidates: ranked, diagnostics: ["Best score is below acceptance threshold"])
        }
        if let margin, margin < config.minimumScoreMargin {
            return OverlapResult(status: .ambiguous, overlap: best.overlap, bestScore: best.score,
                                 secondBestScore: competitor?.score, scoreMargin: margin,
                                 candidates: ranked, diagnostics: ["Competing overlap candidates are too close"])
        }
        return OverlapResult(status: .matched, overlap: best.overlap, bestScore: best.score,
                             secondBestScore: competitor?.score, scoreMargin: margin,
                             candidates: ranked, diagnostics: [])
    }

    /// Returns coarse overlap candidates for fine 2D NCC scoring.
    ///
    /// Damps ultra-short 1D correlation noise (`h / (h + 24)`) so coincidental blank+text spikes
    /// cannot hijack rank #1, and refines a `±3px` neighborhood around EVERY distinct NMS peak so
    /// 1–2px offsets between 1D row-means and 2D edge features never miss the true overlap.
    static func coarseCandidates(
        aMeans: [Float], bMeans: [Float], minOverlap: Int, maxOverlap: Int, keep: Int
    ) -> [Int] {
        var scratchX: [Float] = []
        var scratchY: [Float] = []
        return coarseCandidates(
            aMeans: aMeans, bMeans: bMeans,
            minOverlap: minOverlap, maxOverlap: maxOverlap, keep: keep,
            scratchX: &scratchX, scratchY: &scratchY
        )
    }

    private static func coarseCandidates(
        aMeans: [Float], bMeans: [Float], minOverlap: Int, maxOverlap: Int, keep: Int,
        scratchX: inout [Float], scratchY: inout [Float]
    ) -> [Int] {
        guard minOverlap > 0, maxOverlap >= minOverlap, keep > 0,
              aMeans.count >= maxOverlap, bMeans.count >= maxOverlap else { return [] }
        var scored: [(overlap: Int, rankScore: Float)] = []
        scored.reserveCapacity(maxOverlap - minOverlap + 1)
        let aCount = aMeans.count
        aMeans.withUnsafeBufferPointer { aBuf in
            bMeans.withUnsafeBufferPointer { bBuf in
                guard let aBase = aBuf.baseAddress, let bBase = bBuf.baseAddress else { return }
                for h in minOverlap...maxOverlap {
                    let raw = normalizedCorrelation(
                        aBase + (aCount - h), bBase, count: h,
                        scratchX: &scratchX, scratchY: &scratchY
                    )
                    let weight = raw > 0 ? Float(h) / Float(h + coarseLengthDamping) : 1
                    scored.append((h, raw * weight))
                }
            }
        }
        scored.sort { $0.rankScore == $1.rankScore ? $0.overlap < $1.overlap : $0.rankScore > $1.rankScore }
        return selectCoarsePeaks(from: scored, minOverlap: minOverlap, maxOverlap: maxOverlap, keep: keep)
    }

    private static func selectCoarsePeaks(
        from scored: [(overlap: Int, rankScore: Float)], minOverlap: Int, maxOverlap: Int, keep: Int
    ) -> [Int] {
        let peakLimit = max(2, min(keep, maxPeakLimit))
        let peakSeparation = max(minPeakSeparation, (maxOverlap - minOverlap) / peakSeparationDivisor)
        var peakCenters: [Int] = []
        for cand in scored where peakCenters.count < peakLimit {
            if peakCenters.allSatisfy({ abs($0 - cand.overlap) > peakSeparation }) {
                peakCenters.append(cand.overlap)
            }
        }
        var chosen: [Int] = []
        var seen = Set<Int>()
        for center in peakCenters {
            for h in (center - coarseRefineRadius)...(center + coarseRefineRadius)
            where h >= minOverlap && h <= maxOverlap && seen.insert(h).inserted {
                chosen.append(h)
            }
        }
        let wideSeparation = max(minWideSeparation, (maxOverlap - minOverlap) / max(keep, 1))
        let maxChosen = peakLimit * (coarseRefineRadius * 2 + 1) + keep
        for cand in scored where chosen.count < maxChosen {
            if peakCenters.allSatisfy({ abs($0 - cand.overlap) > wideSeparation }),
               seen.insert(cand.overlap).inserted {
                chosen.append(cand.overlap)
                peakCenters.append(cand.overlap)
            }
        }
        return chosen
    }

    static func nccScore(aTail a: PixelBuffer, bHead b: PixelBuffer, overlap: Int) -> Float {
        var scratchX: [Float] = []
        var scratchY: [Float] = []
        return nccScore(aTail: a, bHead: b, overlap: overlap, scratchX: &scratchX, scratchY: &scratchY)
    }

    static func nccScore(
        aTail a: PixelBuffer, bHead b: PixelBuffer, overlap: Int,
        scratchX: inout [Float], scratchY: inout [Float]
    ) -> Float {
        guard a.isStructurallyValid, b.isStructurallyValid, a.width == b.width,
              overlap > 0, overlap <= a.height, overlap <= b.height,
              a.width <= Int.max / overlap else { return -1 }
        let count = overlap * a.width
        let aStart = (a.height - overlap) * a.width
        return a.rows.withUnsafeBufferPointer { aBuf in
            b.rows.withUnsafeBufferPointer { bBuf in
                guard let aBase = aBuf.baseAddress, let bBase = bBuf.baseAddress else { return -1 }
                return normalizedCorrelation(
                    aBase + aStart, bBase, count: count,
                    scratchX: &scratchX, scratchY: &scratchY
                )
            }
        }
    }

    static func normalizedCorrelation(_ x: [Float], _ y: [Float]) -> Float {
        guard !x.isEmpty, x.count == y.count else { return -1 }
        var scratchX = [Float](repeating: 0, count: x.count)
        var scratchY = [Float](repeating: 0, count: x.count)
        return x.withUnsafeBufferPointer { xBuf in
            y.withUnsafeBufferPointer { yBuf in
                guard let xBase = xBuf.baseAddress, let yBase = yBuf.baseAddress else { return -1 }
                return normalizedCorrelation(
                    xBase, yBase, count: x.count,
                    scratchX: &scratchX, scratchY: &scratchY
                )
            }
        }
    }

    static func normalizedCorrelation(
        _ x: UnsafePointer<Float>, _ y: UnsafePointer<Float>, count: Int,
        scratchX: inout [Float], scratchY: inout [Float]
    ) -> Float {
        guard count > 0 else { return -1 }
        if scratchX.count < count { scratchX = [Float](repeating: 0, count: count) }
        if scratchY.count < count { scratchY = [Float](repeating: 0, count: count) }
        let n = vDSP_Length(count)
        var meanX: Float = 0
        var meanY: Float = 0
        vDSP_meanv(x, 1, &meanX, n)
        vDSP_meanv(y, 1, &meanY, n)
        var nx = -meanX
        var ny = -meanY
        var dot: Float = 0
        var normX: Float = 0
        var normY: Float = 0
        scratchX.withUnsafeMutableBufferPointer { cxBuf in
            scratchY.withUnsafeMutableBufferPointer { cyBuf in
                guard let cx = cxBuf.baseAddress, let cy = cyBuf.baseAddress else { return }
                vDSP_vsadd(x, 1, &nx, cx, 1, n)
                vDSP_vsadd(y, 1, &ny, cy, 1, n)
                vDSP_dotpr(cx, 1, cy, 1, &dot, n)
                vDSP_svesq(cx, 1, &normX, n)
                vDSP_svesq(cy, 1, &normY, n)
            }
        }
        guard normX.isFinite, normY.isFinite, dot.isFinite,
              normX > varianceEpsilon, normY > varianceEpsilon else { return -1 }
        let denominator = normX.squareRoot() * normY.squareRoot()
        guard denominator.isFinite, denominator > varianceEpsilon else { return -1 }
        let score = dot / denominator
        guard score.isFinite else { return -1 }
        return max(-1, min(1, score))
    }

    private static func invalid(_ message: String) -> OverlapResult {
        OverlapResult(status: .invalidInput, overlap: 0, bestScore: -1, secondBestScore: nil,
                      scoreMargin: nil, candidates: [], diagnostics: [message])
    }

    private static func evidence(_ message: String) -> OverlapResult {
        OverlapResult(status: .insufficientEvidence, overlap: 0, bestScore: -1, secondBestScore: nil,
                      scoreMargin: nil, candidates: [], diagnostics: [message])
    }
}
