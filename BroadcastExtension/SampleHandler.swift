// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ReplayKit

/// Broadcast Upload Extension entry point: dense keyframe selection and loopback streaming.
///
/// Streams ~8%-stride keyframes (`FrameSelector.Config.denseBroadcast`) over loopback TCP into the
/// host app's disk-backed `CaptureFrameStore`, delegating tail flush and finish coordination to
/// `BroadcastTailCoordinator`.
class SampleHandler: RPBroadcastSampleHandler {

    private static let denseConfig = FrameSelector.Config.denseBroadcast
    private let bridge = FrameBridgeClient()
    private let selector = FrameSelector.Engine(config: denseConfig)
    private let stateLock = NSLock()
    private var coordinator = BroadcastTailCoordinator()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        stateLock.lock()
        coordinator.reset()
        selector.reset()
        stateLock.unlock()

        bridge.connect()
        bridge.sendControl("started")
    }

    override func processSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        with sampleBufferType: RPSampleBufferType
    ) {
        guard sampleBufferType == .video else { return }
        autoreleasepool {
            let slots = bridge.availableSlots
            guard slots > 0,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

            let orientation = sampleOrientation(of: sampleBuffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

            guard let signature = FrameEncoder.signature(from: pixelBuffer, orientation: orientation) else {
                return
            }
            let rawSeconds = presentationSeconds(of: sampleBuffer)

            stateLock.lock()
            let plan = coordinator.evaluateFrame(
                signature: signature,
                rawSeconds: rawSeconds,
                availableSlots: slots,
                selector: selector,
                selectorConfig: Self.denseConfig
            )
            stateLock.unlock()

            guard let plan else { return }
            execute(plan, pixelBuffer: pixelBuffer, orientation: orientation, signature: signature)
        }
    }

    override func broadcastFinished() {
        stateLock.lock()
        let result = coordinator.finish(selector: selector)
        stateLock.unlock()

        var count = result.keptCount
        if let finalTail = result.finalTail, !bridge.sendFrame(finalTail.data) {
            count = max(0, count - 1)
        }
        bridge.finish(keptCount: count)
    }

    private func execute(
        _ plan: BroadcastTailCoordinator.FramePlan,
        pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        signature: [Float]
    ) {
        if let tail = plan.tailToFlush {
            let tailSent = bridge.sendFrame(tail.data)
            stateLock.lock()
            let canProceed = coordinator.completeTailFlush(tail, sent: tailSent, selector: selector)
            stateLock.unlock()
            guard canProceed else { return }
        }

        if plan.shouldEncodeCurrent {
            guard let encoded = FrameEncoder.encodedFrame(from: pixelBuffer, orientation: orientation) else {
                return
            }
            stateLock.lock()
            let active = !coordinator.isFinished
            stateLock.unlock()
            guard active, bridge.sendFrame(encoded) else { return }
            stateLock.lock()
            coordinator.commitCurrentKeep(signature: signature, at: plan.timestamp, selector: selector)
            stateLock.unlock()
        } else if plan.shouldSnapshotTail {
            guard let encoded = FrameEncoder.encodedFrame(from: pixelBuffer, orientation: orientation) else {
                return
            }
            stateLock.lock()
            coordinator.storePendingTail(data: encoded, signature: signature, at: plan.timestamp)
            stateLock.unlock()
        }
    }

    private func sampleOrientation(of sampleBuffer: CMSampleBuffer) -> CGImagePropertyOrientation {
        guard let raw = CMGetAttachment(
            sampleBuffer,
            key: RPVideoSampleOrientationKey as CFString,
            attachmentModeOut: nil
        ) as? NSNumber else {
            return .up
        }
        return FrameEncoder.orientation(from: UInt32(exactly: raw.int64Value))
    }

    private func presentationSeconds(of sampleBuffer: CMSampleBuffer) -> TimeInterval? {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isNumeric else { return nil }
        let seconds = CMTimeGetSeconds(pts)
        return seconds.isFinite ? seconds : nil
    }
}
