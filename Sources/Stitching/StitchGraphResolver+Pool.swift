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
        return (left.items + right.items, left.backfilled + 1 + right.backfilled)
    }

    static func connectOrBridge(
        from top: Node, to bottom: Node, span: PoolSpan?, depth: Int, ctx: Context
    ) -> (items: [KeptNode], backfilled: Int)? {
        let direct = matchPair(top, bottom, ctx.options.detectorConfig)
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
                  let linked = connectOrBridge(from: node, to: firstValid, span: span.suffix(after: offset), depth: 0, ctx: ctx) else { continue }
            return ([KeptNode(node: node, overlap: 0)] + linked.items, linked.items.isEmpty ? 0 : (linked.backfilled + 1))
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
            let res = matchPair(anchor, nodes[probe], ctx.options.detectorConfig)
            switch res.status {
            case .duplicate:
                bestTarget = probe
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

    static func loadPoolNode(at poolIndex: Int, ctx: Context) -> Node? {
        guard let raw = ctx.options.backfill?.loadFrame(poolIndex),
              let cropped = try? ImageNormalizer.crop(raw, topFraction: ctx.options.topCropFraction, bottomFraction: ctx.options.bottomCropFraction),
              cropped.width == ctx.canonicalSize.width, cropped.height == ctx.canonicalSize.height else { return nil }
        return Node(rawImage: raw, image: cropped, buffer: PixelBuffer.from(cropped), poolIndex: poolIndex, sourceIndex: nil)
    }
}
