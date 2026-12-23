// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Pure, testable state machine coordinating Broadcast Extension monotonic timestamps, pending tail
/// snapshots/flushes, finish gating, and send-slot capacity checks alongside `FrameSelector.Engine`.
struct BroadcastTailCoordinator {

    /// Buffered candidate frame held briefly so static resting endpoints (e.g. after Control Center
    /// closes on ProMotion displays) can be flushed once settled or when the broadcast ends.
    struct PendingTail {
        let data: Data
        let signature: [Float]
        let timestamp: TimeInterval
    }

    /// Timing and duplicate thresholds controlling tail snapshot and flush behavior.
    struct Config {
        var maxTailDelay: TimeInterval = 0.22
        var settledTailDelay: TimeInterval = 0.10
        var snapshotMinInterval: TimeInterval = 0.06
        var duplicateThreshold: Float = FrameSelector.Config.denseBroadcast.duplicateThreshold
        var fallbackFrameStep: TimeInterval = 1.0 / 60.0

        init(
            maxTailDelay: TimeInterval = 0.22,
            settledTailDelay: TimeInterval = 0.10,
            snapshotMinInterval: TimeInterval = 0.06,
            duplicateThreshold: Float = FrameSelector.Config.denseBroadcast.duplicateThreshold,
            fallbackFrameStep: TimeInterval = 1.0 / 60.0
        ) {
            self.maxTailDelay = maxTailDelay
            self.settledTailDelay = settledTailDelay
            self.snapshotMinInterval = snapshotMinInterval
            self.duplicateThreshold = duplicateThreshold
            self.fallbackFrameStep = fallbackFrameStep
        }
    }

    /// Output plan produced for one incoming video frame under the caller's state lock.
    struct FramePlan {
        let timestamp: TimeInterval
        let tailToFlush: PendingTail?
        let shouldEncodeCurrent: Bool
        let shouldSnapshotTail: Bool
        let decision: FrameSelector.Decision?
    }

    let config: Config
    private(set) var lastTimestamp: TimeInterval?
    private(set) var pendingTail: PendingTail?
    private(set) var lastTailSnapshotTime: TimeInterval = -.infinity
    private(set) var isFinished = false

    init(config: Config = Config()) {
        self.config = config
    }

    /// Resets all per-broadcast state at `broadcastStarted`.
    mutating func reset() {
        lastTimestamp = nil
        pendingTail = nil
        lastTailSnapshotTime = -.infinity
        isFinished = false
    }

    /// Returns a strictly non-decreasing finite timestamp, advancing by `fallbackFrameStep` when
    /// the incoming presentation timestamp is missing or non-finite.
    mutating func monotonicSeconds(rawSeconds: TimeInterval?) -> TimeInterval {
        if let rawSeconds, rawSeconds.isFinite {
            let clamped = lastTimestamp.map { max(rawSeconds, $0) } ?? rawSeconds
            lastTimestamp = clamped
            return clamped
        }
        let next = (lastTimestamp ?? 0) + config.fallbackFrameStep
        lastTimestamp = next
        return next
    }

    /// Flushes `pendingTail` either when frame delivery paused for `>= maxTailDelay` or when the
    /// screen stabilized onto `pendingTail` for `>= settledTailDelay`.
    func shouldFlushTail(
        _ tail: PendingTail,
        currentSignature: [Float],
        at timestamp: TimeInterval
    ) -> Bool {
        let elapsed = timestamp - tail.timestamp
        if elapsed >= config.maxTailDelay { return true }
        return elapsed >= config.settledTailDelay
            && FrameSelector.meanAbsDiff(currentSignature, tail.signature) < config.duplicateThreshold
    }

    /// Plans tail flush and current-frame encoding without prematurely committing keeps into
    /// `selector` before frames are actually accepted by the bridge.
    mutating func evaluateFrame(
        signature: [Float],
        rawSeconds: TimeInterval?,
        availableSlots: Int,
        selector: FrameSelector.Engine,
        selectorConfig: FrameSelector.Config = .denseBroadcast
    ) -> FramePlan? {
        guard !isFinished, availableSlots > 0 else { return nil }
        let timestamp = monotonicSeconds(rawSeconds: rawSeconds)
        let tailToFlush = popFlushableTail(
            currentSignature: signature,
            at: timestamp,
            selector: selector,
            maxFrames: selectorConfig.maxFrames
        )
        let remainingSlots = availableSlots - (tailToFlush == nil ? 0 : 1)

        guard remainingSlots > 0 else {
            return FramePlan(
                timestamp: timestamp,
                tailToFlush: tailToFlush,
                shouldEncodeCurrent: false,
                shouldSnapshotTail: false,
                decision: nil
            )
        }

        let effectiveState = projectedState(base: selector.state, pendingFlush: tailToFlush)
        let safeTime = effectiveState.map { max(timestamp, $0.timestamp) } ?? timestamp
        let decision = FrameSelector.decide(
            signature: signature,
            timestamp: safeTime,
            state: effectiveState,
            config: selectorConfig
        )
        if decision == .skipDuplicate, tailToFlush == nil {
            _ = selector.consider(signature, at: safeTime)
        }
        let shouldSnapshot = (decision == .skipThrottled || decision == .skipMinorChange)
            && (timestamp - lastTailSnapshotTime >= config.snapshotMinInterval)
        return FramePlan(
            timestamp: timestamp,
            tailToFlush: tailToFlush,
            shouldEncodeCurrent: decision.isKeep,
            shouldSnapshotTail: shouldSnapshot,
            decision: decision
        )
    }

    private mutating func popFlushableTail(
        currentSignature: [Float],
        at timestamp: TimeInterval,
        selector: FrameSelector.Engine,
        maxFrames: Int
    ) -> PendingTail? {
        guard let tail = pendingTail,
              shouldFlushTail(tail, currentSignature: currentSignature, at: timestamp) else {
            return nil
        }
        pendingTail = nil
        guard tail.timestamp.isFinite, selector.keptCount < maxFrames else { return nil }
        return tail
    }

    /// Commits (or rolls back) a flushed tail frame after `FrameBridgeClient.sendFrame` finishes.
    /// Returns `true` when the caller may proceed with the current frame from the same plan.
    mutating func completeTailFlush(
        _ tail: PendingTail,
        sent: Bool,
        selector: FrameSelector.Engine
    ) -> Bool {
        guard !isFinished else { return false }
        guard sent else {
            if pendingTail == nil {
                pendingTail = tail
            }
            return false
        }
        return selector.recordForcedKeep(signature: tail.signature, at: tail.timestamp)
    }

    /// Commits a kept current frame after encoding and bridge enqueue both succeeded.
    @discardableResult
    mutating func commitCurrentKeep(
        signature: [Float],
        at timestamp: TimeInterval,
        selector: FrameSelector.Engine
    ) -> Bool {
        guard !isFinished else { return false }
        guard selector.recordForcedKeep(signature: signature, at: timestamp) else { return false }
        pendingTail = nil
        lastTailSnapshotTime = timestamp
        return true
    }

    /// Stores a newly encoded tail candidate if the broadcast has not finished yet.
    mutating func storePendingTail(data: Data, signature: [Float], at timestamp: TimeInterval) {
        guard !isFinished else { return }
        pendingTail = PendingTail(data: data, signature: signature, timestamp: timestamp)
        lastTailSnapshotTime = timestamp
    }

    /// Marks the broadcast finished and pops any remaining tail frame allowed by `maxFrames`.
    mutating func finish(selector: FrameSelector.Engine) -> (finalTail: PendingTail?, keptCount: Int) {
        guard !isFinished else { return (nil, selector.keptCount) }
        isFinished = true
        let candidate = pendingTail
        pendingTail = nil
        var finalTail: PendingTail?
        if let candidate,
           selector.recordForcedKeep(signature: candidate.signature, at: candidate.timestamp) {
            finalTail = candidate
        }
        return (finalTail, selector.keptCount)
    }

    private func projectedState(
        base: FrameSelector.State?,
        pendingFlush: PendingTail?
    ) -> FrameSelector.State? {
        guard let tail = pendingFlush else { return base }
        let safeTime = base.map { max(tail.timestamp, $0.timestamp) } ?? tail.timestamp
        return FrameSelector.State(
            signature: tail.signature,
            timestamp: safeTime,
            keptCount: (base?.keptCount ?? 0) + 1,
            lastStillTimestamp: nil
        )
    }
}
