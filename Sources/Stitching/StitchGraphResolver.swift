// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation

/// Resolves a sequence of cropped frames into composable segments, automatically backfilling gaps
/// from the dense recording pool and skipping isolated outlier frames (such as Control Center).
enum StitchGraphResolver {
    static let maxReversalEvents = 2

    struct Node {
        let rawImage: CGImage
        let image: CGImage
        let buffer: PixelBuffer?
        let poolIndex: Int?
        let sourceIndex: Int?
    }

    struct KeptNode {
        let node: Node
        let overlap: Int
    }

    struct Context {
        let options: StitchEngine.Options
        let canonicalSize: PixelSize
        let adjacentCache: [Int: OverlapResult]

        init(
            options: StitchEngine.Options,
            canonicalSize: PixelSize,
            adjacentCache: [Int: OverlapResult] = [:]
        ) {
            self.options = options
            self.canonicalSize = canonicalSize
            self.adjacentCache = adjacentCache
        }
    }

    private struct OrientedInput {
        let nodes: [Node]
        let orderAdjustment: OrderAdjustment
        let resolvedOrder: [Int]
        let rawBuffers: [PixelBuffer?]
        let adjacentCache: [Int: OverlapResult]
    }

    enum LinkOutcome {
        case connected(items: [KeptNode], backfilled: Int)
        case failed(OverlapResult)
    }

    struct WalkState {
        var items: [KeptNode]
        var skipped: [Int]
        var backfilled: Int
        var backtrackSkippedCount = 0
        var reversalEvents = 0
        var anchor: Int
        var index: Int
    }

    private struct InitialStep {
        let anchor: Int
        let next: Int
        let items: [KeptNode]
        let skipped: [Int]
        let backfilled: Int
    }

    static func resolve(
        images: [CGImage],
        rawImages: [CGImage]? = nil,
        options: StitchEngine.Options,
        canonicalSize: PixelSize,
        progress: StitchEngine.ProgressHandler
    ) -> Result<ResolvedChain, StitchEngine.StitchError> {
        guard !images.isEmpty else { return .failure(.noImages) }
        if options.isCancelled?() == true { return .failure(.cancelled) }
        let baseCtx = Context(options: options, canonicalSize: canonicalSize)
        let poolIndices = (options.backfill?.poolIndices.count == images.count) ? options.backfill?.poolIndices : nil
        if images.count == 1 {
            let matchingRaws = rawImages.flatMap { $0.count == 1 ? $0 : nil }
            let raw = matchingRaws?[0] ?? images[0]
            let node = Node(
                rawImage: raw, image: images[0], buffer: PixelBuffer.from(images[0]),
                poolIndex: poolIndices?[0], sourceIndex: 0
            )
            return .success(finalizeChain(
                kept: [KeptNode(node: node, overlap: 0)], skipped: [], backfilled: 0,
                ctx: baseCtx, orderAdjustment: .none, resolvedOrder: [0], backtrackSkippedCount: 0
            ))
        }
        let rawBuffers = IndexedSlotBuffer<PixelBuffer?>.map(images) { PixelBuffer.from($0) }
        switch orientInputs(images: images, rawImages: rawImages, rawBuffers: rawBuffers, poolIndices: poolIndices, ctx: baseCtx) {
        case .failure(let error):
            if case .cancelled = error { return .failure(.cancelled) }
            let reordered = tryScrambledReorder(
                originalImages: images, originalRawImages: rawImages, rawBuffers: rawBuffers,
                originalPoolIndices: poolIndices, ctx: baseCtx, progress: progress
            )
            return reordered.map { .success($0) } ?? .failure(error)
        case .success(let oriented):
            return resolveOriented(
                oriented, images: images, rawImages: rawImages,
                poolIndices: poolIndices, baseCtx: baseCtx, progress: progress
            )
        }
    }

    private static func resolveOriented(
        _ oriented: OrientedInput,
        images: [CGImage],
        rawImages: [CGImage]?,
        poolIndices: [Int]?,
        baseCtx: Context,
        progress: StitchEngine.ProgressHandler
    ) -> Result<ResolvedChain, StitchEngine.StitchError> {
        let ctx = Context(
            options: baseCtx.options,
            canonicalSize: baseCtx.canonicalSize,
            adjacentCache: oriented.adjacentCache
        )
        let monotonic = resolveMonotonic(oriented, ctx: ctx, progress: progress)
        if case .failure(.cancelled) = monotonic { return .failure(.cancelled) }
        let nonBacktrackSkips = (try? monotonic.get()).map { $0.skippedIndices.count - $0.backtrackSkippedCount } ?? Int.max
        let currentSkips = (try? monotonic.get())?.skippedIndices.count ?? Int.max
        if nonBacktrackSkips > 0, ctx.options.isCancelled?() != true,
           let reordered = tryScrambledReorder(
               originalImages: images, originalRawImages: rawImages, rawBuffers: oriented.rawBuffers,
               originalPoolIndices: poolIndices, ctx: baseCtx, progress: progress
           ),
           reordered.skippedIndices.count < currentSkips {
            return .success(reordered)
        }
        if case .failure(.unsafeSeam(let seam)) = monotonic, oriented.orderAdjustment == .reversed,
           oriented.resolvedOrder.indices.contains(seam.topIndex),
           oriented.resolvedOrder.indices.contains(seam.bottomIndex) {
            let a = oriented.resolvedOrder[seam.topIndex]
            let b = oriented.resolvedOrder[seam.bottomIndex]
            return .failure(.unsafeSeam(seam: StitchSeam(
                topIndex: min(a, b), bottomIndex: max(a, b),
                result: seam.result, isReverseConflict: seam.isReverseConflict
            )))
        }
        return monotonic
    }

    private static func resolveMonotonic(
        _ oriented: OrientedInput, ctx: Context, progress: StitchEngine.ProgressHandler
    ) -> Result<ResolvedChain, StitchEngine.StitchError> {
        let maxSkip = max(0, ctx.options.maxSkippedOutliers)
        let trailingMaxSkip = maxSkip == 0 ? 0 : max(
            maxSkip,
            ctx.options.maxTrailingOutliers ?? (ctx.options.backfill != nil ? 12 : maxSkip)
        )
        let leadingMaxSkip = oriented.orderAdjustment == .reversed ? trailingMaxSkip : maxSkip
        switch findInitialConnection(nodes: oriented.nodes, maxSkip: maxSkip, leadingMaxSkip: leadingMaxSkip, ctx: ctx) {
        case .failure(let error):
            return .failure(error)
        case .success(let start):
            return walkChain(
                nodes: oriented.nodes, initial: start, maxSkip: maxSkip,
                trailingMaxSkip: trailingMaxSkip, ctx: ctx,
                orderAdjustment: oriented.orderAdjustment,
                resolvedOrder: oriented.resolvedOrder, progress: progress
            )
        }
    }

    private static func orientInputs(
        images: [CGImage],
        rawImages: [CGImage]?,
        rawBuffers: [PixelBuffer?],
        poolIndices: [Int]?,
        ctx: Context
    ) -> Result<OrientedInput, StitchEngine.StitchError> {
        var order = Array(images.indices)
        var adjustment: OrderAdjustment = .none
        var adjacentCache: [Int: OverlapResult] = [:]
        if ctx.options.autoDetectScrollDirection {
            let analysis = ScrollDirectionResolver.analyze(
                buffers: rawBuffers, poolIndices: poolIndices,
                options: ctx.options, canonicalSize: ctx.canonicalSize
            )
            if analysis.isHeavyZigZag {
                let pair = analysis.firstConflictPair ?? (0, 1)
                let result = analysis.firstConflictResult ?? OverlapDetector.detect(
                    top: images[pair.top], bottom: images[pair.bottom], config: ctx.options.detectorConfig
                )
                return .failure(.unsafeSeam(seam: StitchSeam(
                    topIndex: pair.top, bottomIndex: pair.bottom,
                    result: result, isReverseConflict: true
                )))
            }
            if analysis.direction == .bottomToTop {
                order.reverse()
                adjustment = .reversed
            }
            adjacentCache = buildAdjacentCache(
                analysis: analysis, count: images.count, reversed: adjustment == .reversed
            )
        }
        let matchingRaws = rawImages.flatMap { $0.count == images.count ? $0 : nil }
        let nodes = order.enumerated().map { resolvedIdx, origIdx in
            let img = images[origIdx]
            return Node(
                rawImage: matchingRaws?[origIdx] ?? img, image: img,
                buffer: rawBuffers[origIdx],
                poolIndex: poolIndices?[origIdx],
                sourceIndex: resolvedIdx
            )
        }
        return .success(OrientedInput(
            nodes: nodes, orderAdjustment: adjustment,
            resolvedOrder: order, rawBuffers: rawBuffers, adjacentCache: adjacentCache
        ))
    }

    private static func buildAdjacentCache(
        analysis: DirectionAnalysis, count: Int, reversed: Bool
    ) -> [Int: OverlapResult] {
        var cache: [Int: OverlapResult] = [:]
        cache.reserveCapacity(analysis.adjacentPairs.count)
        for (origIdx, pair) in analysis.adjacentPairs.enumerated() {
            if reversed {
                let orientedIdx = count - 2 - origIdx
                if orientedIdx >= 0 {
                    if let rev = pair.rev {
                        cache[orientedIdx] = rev
                    } else if pair.fwd?.status == .duplicate, let fwd = pair.fwd {
                        cache[orientedIdx] = fwd
                    }
                }
            } else if let fwd = pair.fwd {
                cache[origIdx] = fwd
            }
        }
        return cache
    }

    private static func tryScrambledReorder(
        originalImages: [CGImage],
        originalRawImages: [CGImage]?,
        rawBuffers: [PixelBuffer?],
        originalPoolIndices: [Int]?,
        ctx: Context,
        progress: StitchEngine.ProgressHandler
    ) -> ResolvedChain? {
        guard ctx.options.isCancelled?() != true,
              ctx.options.allowAutoReorder,
              originalImages.count >= 2,
              originalImages.count <= ScreenshotSequenceOrderer.maximumAutomaticCount else {
            return nil
        }
        let compactBuffers = rawBuffers.compactMap { $0 }
        guard compactBuffers.count == originalImages.count,
              let recovered = ScreenshotSequenceOrderer.order(
                  buffers: compactBuffers, detectorConfig: ctx.options.detectorConfig
              ) else {
            return nil
        }
        let seen = Set(recovered)
        let fullOrder = recovered + (0..<originalImages.count).filter { !seen.contains($0) }
        guard fullOrder != Array(0..<originalImages.count) else { return nil }
        let reorderedImages = fullOrder.map { originalImages[$0] }
        let reorderedRaws = originalRawImages.map { raws in fullOrder.map { raws[$0] } }
        var optionsCopy = ctx.options
        optionsCopy.autoDetectScrollDirection = false
        optionsCopy.allowAutoReorder = false
        if let pools = originalPoolIndices, let bf = ctx.options.backfill {
            optionsCopy.backfill = FrameBackfillSource(poolIndices: fullOrder.map { pools[$0] }, loadFrame: bf.loadFrame)
        }
        guard case .success(let chain) = resolve(
            images: reorderedImages, rawImages: reorderedRaws, options: optionsCopy,
            canonicalSize: ctx.canonicalSize, progress: progress
        ) else { return nil }
        return chain.withOrder(.reordered, resolvedOrder: fullOrder)
    }

    private static func findInitialConnection(
        nodes: [Node], maxSkip: Int, leadingMaxSkip: Int, ctx: Context
    ) -> Result<InitialStep, StitchEngine.StitchError> {
        let count = nodes.count
        let buffers = nodes.map(\.buffer)
        var firstFailure: OverlapResult?
        let maxStart = min(leadingMaxSkip, count - 2)
        for start in 0...maxStart {
            if ctx.options.isCancelled?() == true { return .failure(.cancelled) }
            if start > maxSkip {
                guard count - start >= 2,
                      ScrollDirectionResolver.isLeadingNonScrollRun(
                          buffers: buffers, upTo: start, config: ctx.options.detectorConfig
                      ) else {
                    break
                }
            }
            let maxTarget = min(count - 1, start + 1 + maxSkip)
            for target in (start + 1)...maxTarget {
                if ctx.options.isCancelled?() == true { return .failure(.cancelled) }
                let outcome = connect(from: nodes[start], to: nodes[target], ctx: ctx)
                if start == 0, target == 1, case .failed(let res) = outcome { firstFailure = res }
                if case .connected(let segs, let added) = outcome {
                    let lead = start > 0 ? rescueLeadingPool(before: nodes[start], afterPool: nodes[start - 1].poolIndex, ctx: ctx) : nil
                    let head = lead?.items ?? [KeptNode(node: nodes[start], overlap: 0)]
                    let skipped = Array(0..<start) + Array((start + 1)..<target)
                    return .success(InitialStep(
                        anchor: target, next: target + 1, items: head + segs,
                        skipped: skipped, backfilled: (lead?.backfilled ?? 0) + added
                    ))
                }
            }
        }
        let fallback = firstFailure ?? matchPair(nodes[0], nodes[1], ctx)
        let isRev = ScrollDirectionResolver.isReversePair(nodes[0].buffer, nodes[1].buffer, config: ctx.options.detectorConfig)
        return .failure(.unsafeSeam(seam: StitchSeam(topIndex: 0, bottomIndex: 1, result: fallback, isReverseConflict: isRev)))
    }

    private static func walkChain(
        nodes: [Node], initial: InitialStep, maxSkip: Int, trailingMaxSkip: Int, ctx: Context,
        orderAdjustment: OrderAdjustment, resolvedOrder: [Int], progress: StitchEngine.ProgressHandler
    ) -> Result<ResolvedChain, StitchEngine.StitchError> {
        var state = WalkState(
            items: initial.items, skipped: initial.skipped, backfilled: initial.backfilled,
            anchor: initial.anchor, index: initial.next
        )
        let buffers = nodes.map(\.buffer)
        let pairCount = max(1, nodes.count - 1)
        progress(Double(state.anchor) / Double(pairCount) * 0.7)

        while state.index < nodes.count {
            if ctx.options.isCancelled?() == true { return .failure(.cancelled) }
            switch connect(from: nodes[state.anchor], to: nodes[state.index], ctx: ctx) {
            case .connected(let segs, let added):
                applyConnectedStep(segs: segs, added: added, state: &state, nodes: nodes, ctx: ctx)
            case .failed(let directResult):
                if let error = handleStepFailure(
                    directResult: directResult, state: &state, nodes: nodes, buffers: buffers,
                    maxSkip: maxSkip, trailingMaxSkip: trailingMaxSkip, ctx: ctx
                ) {
                    return .failure(error)
                }
            }
            progress(Double(min(state.anchor, pairCount)) / Double(pairCount) * 0.7)
        }
        return .success(finalizeChain(
            kept: state.items, skipped: state.skipped, backfilled: state.backfilled, ctx: ctx,
            orderAdjustment: orderAdjustment, resolvedOrder: resolvedOrder,
            backtrackSkippedCount: state.backtrackSkippedCount
        ))
    }

    private static func applyConnectedStep(
        segs: [KeptNode], added: Int, state: inout WalkState, nodes: [Node], ctx: Context
    ) {
        if added == 0, segs.count == 1, ctx.options.preferSparseKeyframes,
           let jumped = farthestDirectMatch(
               from: nodes[state.anchor], startingAt: state.index,
               initial: segs[0], nodes: nodes, ctx: ctx
           ) {
            state.items.append(jumped.kept)
            state.anchor = jumped.target
            state.index = jumped.target + 1
            return
        }
        state.items.append(contentsOf: segs)
        state.backfilled += added
        if !segs.isEmpty {
            state.anchor = state.index
        }
        state.index += 1
    }
}
