// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import PostShot

/// Deterministic tests for the pure recording-studio presentation mapping.
final class CaptureStudioStateTests: XCTestCase {

    func testReadyHighlightsFirstStepWithIdleShutter() {
        let state = CaptureStudioState.make(phase: .ready, frameCount: 0, isProcessing: false)
        XCTAssertEqual(state.shutter, .idle)
        XCTAssertEqual(state.steps, [.active, .pending, .pending])
        XCTAssertFalse(state.isBroadcastActive)
        XCTAssertEqual(state.tint, .neutral)
    }

    func testStartingShowsAttentionBreathingShutterWithoutActiveBroadcast() {
        let state = CaptureStudioState.make(phase: .starting, frameCount: 0, isProcessing: false)
        XCTAssertEqual(state.shutter, .starting)
        XCTAssertEqual(state.tint, .attention)
        XCTAssertTrue(state.showsBreathingRing)
        XCTAssertFalse(state.isBroadcastActive)
        XCTAssertEqual(state.steps, [.active, .pending, .pending])
        XCTAssertEqual(state.headline, "等待系统开录…")
    }

    func testRecordingShowsStopShutterBreathingAndFrameCount() {
        let state = CaptureStudioState.make(phase: .recording, frameCount: 37, isProcessing: false)
        XCTAssertEqual(state.shutter, .stop)
        XCTAssertTrue(state.showsBreathingRing)
        XCTAssertTrue(state.isBroadcastActive)
        XCTAssertEqual(state.headline, "已采集 37 帧")
        XCTAssertEqual(state.steps, [.done, .active, .pending])
        XCTAssertEqual(state.tint, .recording)
    }

    func testPausedFlagsScrollStepAndPromotesStop() {
        let state = CaptureStudioState.make(phase: .pausedInForeground, frameCount: 5, isProcessing: false)
        XCTAssertEqual(state.steps, [.done, .attention, .active])
        XCTAssertEqual(state.tint, .attention)
        XCTAssertFalse(state.showsBreathingRing)
        XCTAssertEqual(
            CaptureStudioState.stepSubtitle(index: 1, status: .attention),
            "已暂停，切回目标 App 继续滚动"
        )
    }

    func testCountdownRendersSecondsInsideShutter() {
        let state = CaptureStudioState.make(phase: .countingDown(seconds: 3), frameCount: 0, isProcessing: false)
        XCTAssertEqual(state.shutter, .countdown(3))
        XCTAssertTrue(state.isBroadcastActive)
    }

    func testWaitingForSwitchIsActiveBroadcast() {
        let state = CaptureStudioState.make(phase: .waitingForSwitch, frameCount: 0, isProcessing: false)
        XCTAssertEqual(state.shutter, .stop)
        XCTAssertTrue(state.isBroadcastActive)
        XCTAssertEqual(state.steps, [.done, .active, .pending])
    }

    func testFinishedDistinguishesInsufficientFrames() {
        let ok = CaptureStudioState.make(phase: .finished, frameCount: 12, isProcessing: false)
        XCTAssertEqual(ok.tint, .success)
        XCTAssertEqual(ok.steps, [.done, .done, .done])

        let short = CaptureStudioState.make(phase: .finished, frameCount: 1, isProcessing: false)
        XCTAssertEqual(short.tint, .attention)
        XCTAssertEqual(short.detail, "没采到足够的画面")
    }

    func testProcessingOverridesPhase() {
        let state = CaptureStudioState.make(phase: .finished, frameCount: 20, isProcessing: true)
        XCTAssertEqual(state.shutter, .processing)
        XCTAssertEqual(state.headline, "正在整理 20 帧…")
        XCTAssertFalse(state.isBroadcastActive)
    }

    func testErrorSurfacesMessageAndFailureTint() {
        let state = CaptureStudioState.make(phase: .error("录制监听启动失败"), frameCount: 0, isProcessing: false)
        XCTAssertEqual(state.tint, .failure)
        XCTAssertEqual(state.detail, "录制监听启动失败")
        XCTAssertEqual(state.shutter, .idle)
    }

    func testPolicySummaryCoversAllCombinations() {
        XCTAssertEqual(CaptureStudioState.policySummary(waitForAppSwitch: true, extraDelaySeconds: 0), "切出后立即开录")
        XCTAssertEqual(CaptureStudioState.policySummary(waitForAppSwitch: true, extraDelaySeconds: 2), "切出后 2 秒开录")
        XCTAssertEqual(CaptureStudioState.policySummary(waitForAppSwitch: false, extraDelaySeconds: 0), "立即开录")
        XCTAssertEqual(CaptureStudioState.policySummary(waitForAppSwitch: false, extraDelaySeconds: 5), "5 秒后开录")
    }

    func testFormatElapsed() {
        XCTAssertEqual(CaptureStudioState.formatElapsed(0), "00:00")
        XCTAssertEqual(CaptureStudioState.formatElapsed(65.9), "01:05")
        XCTAssertEqual(CaptureStudioState.formatElapsed(-3), "00:00")
        XCTAssertEqual(CaptureStudioState.formatElapsed(3725), "62:05")
    }
}
