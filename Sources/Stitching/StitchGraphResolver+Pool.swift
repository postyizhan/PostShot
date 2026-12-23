// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation

extension StitchGraphResolver {

    static func bridgePool(
        from top: Node, to bottom: Node, span: PoolSpan?, depth: Int, ctx: Context
    ) -> (items: [KeptNode], backfilled: Int)? {
        guard depth < 3, let span, span.count > 0,
              let midNode = loadPoolNode(at: span.poolIndex(at: span.midOffset), ctx: ctx),
              let left = connectOrBridge(from: top, to: midNode, span: span.leftHalf, depth: depth + 1, ctx: ctx),
              let right = connectOrBridge(from: midNode, to: bottom, span: span.rightHalf, depth: depth + 1, ctx: ctx)
        else { return nil }
        let midCount = left.items.isEmpty ? 0 : 1
        return (left.items + right.items, left.backfilled + midCount + right.backfilled)
    }

    static func connectOrBridge(
        from top: Node, to bottom: Node, span: PoolSpan?, depth: Int, ctx: Context
    ) -> (items: [KeptNode], backfilled: Int)? {
        let direct = matchPair(top, bottom, ctx)
        if direct.status == .matched { return ([KeptNode(node: bottom, overlap: direct.overlap)], 0) }
        if direct.status == .duplicate { return ([], 0) }
        return bridgePool(from: top, to: bottom, span: span, depth: depth, ctx: ctx)
    }

    static func rescueLeadingPool(
        before firstValid: Node, afterPool: Int?, ctx: Context
    ) -> (items: [KeptNode], backfilled: Int)? {
        guard let pL = afterPool, let pR = firstValid.poolIndex, let span = PoolSpan.between(pL, pR) else { return nil }
        for offset in span.offsets {
            guard let node = loadPoolNode(at: span.poolIndex(at: offset), ctx: ctx),
                  let linked = connectOrBridge(from: node, to: firstValid, span: span.suffix(after: offset), depth: 0, ctx: ctx),
                  !linked.items.isEmpty else { continue }
            return ([KeptNode(node: node, overlap: 0)] + linked.items, linked.backfilled + 1)
        }
        return nil
    }

    static func rescueTrailingPool(
        after anchor: Node, beforePool: Int?, ctx: Context
    ) -> (items: [KeptNode], backfilled: Int) {
        guard let pL = anchor.poolIndex, let pR = beforePool, let span = PoolSpan.between(pL, pR) else { return ([], 0) }
        for offset in span.offsets.reversed() {
            guard let node = loadPoolNode(at: span.poolIndex(at: offset), ctx: ctx),
                  let linked = connectOrBridge(from: anchor, to: node, span: span.prefix(upTo: offset), depth: 0, ctx: ctx) else { continue }
            return (linked.items, linked.items.isEmpty ? 0 : (linked.backfilled + 1))
        }
        return ([], 0)
    }

    static func farthestDirectMatch(
        from anchor: Node, startingAt index: Int, initial: KeptNode, nodes: [Node], ctx: Context
    ) -> (target: Int, kept: KeptNode)? {
        guard ctx.options.preferSparseKeyframes,
              ctx.canonicalSize.height > 0,
              initial.overlap > Int(Float(ctx.canonicalSize.height) * 0.48),
              index + 1 < nodes.count else { return nil }
        let minSafeOverlap = Int(Float(ctx.canonicalSize.height) * 0.22)
        let sweetSpotOverlap = Int(Float(ctx.canonicalSize.height) * 0.35)
        let upper = min(nodes.count - 1, index + 12)
        var bestTarget = index
        var bestKept = initial
        for probe in (index + 1)...upper {
            let res = matchPair(anchor, nodes[probe], ctx)
            switch res.status {
            case .duplicate:
                return bestTarget > index ? (bestTarget, bestKept) : nil
            case .matched where res.bestScore >= 0.70 && res.overlap >= minSafeOverlap:
                bestTarget = probe
                bestKept = KeptNode(node: nodes[probe], overlap: res.overlap)
                if res.overlap <= sweetSpotOverlap { return (bestTarget, bestKept) }
            default:
                return bestTarget > index ? (bestTarget, bestKept) : nil
            }
        }
        return bestTarget > index ? (bestTarget, bestKept) : nil
    }

    static func handleStepFailure(
        directResult: OverlapResult, state: inout WalkState, nodes: [Node],
        buffers: [PixelBuffer?], maxSkip: Int, trailingMaxSkip: Int, ctx: Context
    ) -> StitchEngine.StitchError? {
        let backtrack = ScrollDirectionResolver.detectMinorBacktrackSkip(
            anchor: state.anchor, failingAt: state.index, buffers: buffers, config: ctx.options.detectorConfig
        ) { fromIdx, toIdx -> (items: [KeptNode], backfilled: Int)? in
            if case .connected(let segs, let added) = connect(from: nodes[fromIdx], to: nodes[toIdx], ctx: ctx) {
                return (segs, added)
            }
            return nil
        }
        switch backtrack {
        case .excessiveBacktrack(let failIdx):
            return .unsafeSeam(seam: StitchSeam(
                topIndex: state.anchor, bottomIndex: failIdx, result: directResult, isReverseConflict: true
            ))
        case .reconnected(let target, let conn, let skippedCount):
            state.reversalEvents += 1
            guard state.reversalEvents <= maxReversalEvents else {
                return .unsafeSeam(seam: StitchSeam(
                    topIndex: state.anchor, bottomIndex: state.index, result: directResult, isReverseConflict: true
                ))
            }
            state.skipped.append(contentsOf: state.index..<target)
            state.items.append(contentsOf: conn.items)
            state.backfilled += conn.backfilled
            state.backtrackSkippedCount += skippedCount
            state.anchor = target
            state.index = target + 1
            return nil
        case .trailingBacktrack(let skippedCount):
            state.reversalEvents += 1
            guard state.reversalEvents <= maxReversalEvents else {
                return .unsafeSeam(seam: StitchSeam(
                    topIndex: state.anchor, bottomIndex: state.index, result: directResult, isReverseConflict: true
                ))
            }
            finishTrailingRescue(state: &state, nodes: nodes, backtrackSkipped: skippedCount, ctx: ctx)
            return nil
        case .none:
            return handleNonBacktrackFailure(
                directResult: directResult, state: &state, nodes: nodes, buffers: buffers,
                maxSkip: maxSkip, trailingMaxSkip: trailingMaxSkip, ctx: ctx
            )
        }
    }

    static func handleNonBacktrackFailure(
        directResult: OverlapResult, state: inout WalkState, nodes: [Node],
        buffers: [PixelBuffer?], maxSkip: Int, trailingMaxSkip: Int, ctx: Context
    ) -> StitchEngine.StitchError? {
        if let jumped = lookAheadSkip(from: state.anchor, failingAt: state.index, nodes: nodes, maxSkip: maxSkip, ctx: ctx) {
            state.skipped.append(contentsOf: state.index..<jumped.target)
            state.items.append(contentsOf: jumped.items)
            state.backfilled += jumped.backfilled
            state.anchor = jumped.target
            state.index = jumped.target + 1
            return nil
        }
        let trailingCount = nodes.count - state.index
        let isTrailingNoise = trailingCount <= maxSkip || (
            trailingCount <= trailingMaxSkip && state.items.count >= 2 &&
            ScrollDirectionResolver.isTrailingNonScrollRun(
                buffers: buffers, from: state.index, config: ctx.options.detectorConfig
            )
        )
        if isTrailingNoise {
            finishTrailingRescue(state: &state, nodes: nodes, backtrackSkipped: 0, ctx: ctx)
            return nil
        }
        let isRev = ScrollDirectionResolver.isReversePair(
            nodes[state.anchor].buffer, nodes[state.index].buffer, config: ctx.options.detectorConfig
        )
        return .unsafeSeam(seam: StitchSeam(
            topIndex: state.anchor, bottomIndex: state.index, result: directResult, isReverseConflict: isRev
        ))
    }

    static func finishTrailingRescue(state: inout WalkState, nodes: [Node], backtrackSkipped: Int, ctx: Context) {
        let rescue = rescueTrailingPool(after: nodes[state.anchor], beforePool: nodes[state.index].poolIndex, ctx: ctx)
        state.items.append(contentsOf: rescue.items)
        state.backfilled += rescue.backfilled
        state.skipped.append(contentsOf: state.index..<nodes.count)
        state.backtrackSkippedCount += backtrackSkipped
        state.index = nodes.count
    }

    static func lookAheadSkip(
        from anchor: Int, failingAt index: Int, nodes: [Node], maxSkip: Int, ctx: Context
    ) -> (target: Int, items: [KeptNode], backfilled: Int)? {
        guard maxSkip > 0, index + 1 < nodes.count else { return nil }
        let upper = min(nodes.count - 1, index + maxSkip)
        guard index + 1 <= upper else { return nil }
        for target in (index + 1)...upper {
            if case .connected(let segs, let added) = connect(from: nodes[anchor], to: nodes[target], ctx: ctx) {
                return (target, segs, added)
            }
        }
        return nil
    }

    static func connect(from top: Node, to bottom: Node, ctx: Context) -> LinkOutcome {
        let direct = matchPair(top, bottom, ctx)
        switch direct.status {
        case .matched:
            return .connected(items: [KeptNode(node: bottom, overlap: direct.overlap)], backfilled: 0)
        case .duplicate:
            return .connected(items: [], backfilled: 0)
        case .noOverlap:
            return .connected(items: [KeptNode(node: bottom, overlap: 0)], backfilled: 0)
        case .ambiguous, .insufficientEvidence, .invalidInput:
            if let pL = top.poolIndex, let pR = bottom.poolIndex, let span = PoolSpan.between(pL, pR),
               let bridged = bridgePool(from: top, to: bottom, span: span, depth: 0, ctx: ctx) {
                return .connected(items: bridged.items, backfilled: bridged.backfilled)
            }
            return .failed(direct)
        }
    }

    static func matchPair(_ top: Node, _ bottom: Node, _ ctx: Context) -> OverlapResult {
        if let topIdx = top.sourceIndex, let bottomIdx = bottom.sourceIndex,
           bottomIdx == topIdx + 1, let cached = ctx.adjacentCache[topIdx] {
            return cached
        }
        return matchPair(top, bottom, ctx.options.detectorConfig)
    }

    static func matchPair(_ top: Node, _ bottom: Node, _ config: OverlapDetector.Config) -> OverlapResult {
        if let topBuf = top.buffer, let bottomBuf = bottom.buffer {
            return OverlapDetector.detect(top: topBuf, bottom: bottomBuf, config: config)
        }
        return OverlapDetector.detect(top: top.image, bottom: bottom.image, config: config)
    }

    static func loadPoolNode(at poolIndex: Int, ctx: Context) -> Node? {
        autoreleasepool {
            guard let raw = ctx.options.backfill?.loadFrame(poolIndex),
                  let cropped = try? ImageNormalizer.crop(raw, topFraction: ctx.options.topCropFraction, bottomFraction: ctx.options.bottomCropFraction),
                  cropped.width == ctx.canonicalSize.width, cropped.height == ctx.canonicalSize.height else { return nil }
            return Node(rawImage: raw, image: cropped, buffer: PixelBuffer.from(cropped), poolIndex: poolIndex, sourceIndex: nil)
        }
    }
}
