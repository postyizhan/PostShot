// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Semantic tint of the recording studio, mapped to concrete colors by the view layer.
enum CaptureTint: Equatable {
    case neutral, recording, attention, success, failure
}

/// Visual status of one row in the 3-step recording guide.
enum CaptureStepStatus: Equatable {
    case pending, active, attention, done
}

/// Shape rendered inside the shutter ring.
enum CaptureShutterStyle: Equatable {
    case idle
    case starting
    case stop
    case countdown(Int)
    case processing
}

/// Pure, UI-framework-free presentation of the recording studio derived from
/// `CapturePhase`, collected frame count, and whether frames are being prepared for the editor.
struct CaptureStudioState: Equatable {
    let headline: String
    let detail: String
    let tint: CaptureTint
    let shutter: CaptureShutterStyle
    let steps: [CaptureStepStatus]
    let isBroadcastActive: Bool
    let showsBreathingRing: Bool

    static let minimumStitchFrames = 2

    static func make(phase: CapturePhase, frameCount: Int, isProcessing: Bool) -> CaptureStudioState {
        if isProcessing { return processing(frameCount: frameCount) }
        switch phase {
        case .ready:
            return idle(headline: "准备录制", detail: "边滚动边录屏，停止后自动拼成长图", tint: .neutral)
        case .starting:
            return starting()
        case .error(let message):
            return idle(headline: "连接异常", detail: message, tint: .failure)
        case .finished:
            return finished(frameCount: frameCount)
        case .waitingForSwitch, .countingDown, .recording, .pausedInForeground:
            return active(phase: phase, frameCount: frameCount)
        }
    }

    // MARK: - Phase Builders

    private static func idle(headline: String, detail: String, tint: CaptureTint) -> CaptureStudioState {
        CaptureStudioState(
            headline: headline, detail: detail, tint: tint, shutter: .idle,
            steps: [.active, .pending, .pending], isBroadcastActive: false, showsBreathingRing: false
        )
    }

    private static func starting() -> CaptureStudioState {
        CaptureStudioState(
            headline: "等待系统开录…",
            detail: "在弹出面板中点击「开始直播」，倒计时结束自动连接",
            tint: .attention, shutter: .starting,
            steps: [.active, .pending, .pending], isBroadcastActive: false, showsBreathingRing: true
        )
    }

    private static func processing(frameCount: Int) -> CaptureStudioState {
        CaptureStudioState(
            headline: "正在整理 \(frameCount) 帧…", detail: "提取关键帧并识别固定栏，马上进入编辑",
            tint: .neutral, shutter: .processing,
            steps: [.done, .done, .done], isBroadcastActive: false, showsBreathingRing: false
        )
    }

    private static func finished(frameCount: Int) -> CaptureStudioState {
        let enough = frameCount >= minimumStitchFrames
        return CaptureStudioState(
            headline: "录制完成",
            detail: enough ? "共 \(frameCount) 帧，可继续编辑或重新录制" : "没采到足够的画面",
            tint: enough ? .success : .attention, shutter: .idle,
            steps: [.done, .done, .done], isBroadcastActive: false, showsBreathingRing: false
        )
    }

    private static func active(phase: CapturePhase, frameCount: Int) -> CaptureStudioState {
        let scrolling: [CaptureStepStatus] = [.done, .active, .pending]
        switch phase {
        case .countingDown(let seconds):
            return CaptureStudioState(
                headline: "\(seconds) 秒后开始", detail: "准备好要截取的页面",
                tint: .attention, shutter: .countdown(seconds),
                steps: scrolling, isBroadcastActive: true, showsBreathingRing: false
            )
        case .recording:
            return CaptureStudioState(
                headline: "已采集 \(frameCount) 帧", detail: "单向匀速滚动，完成后停止录屏",
                tint: .recording, shutter: .stop,
                steps: scrolling, isBroadcastActive: true, showsBreathingRing: true
            )
        case .pausedInForeground:
            return CaptureStudioState(
                headline: "已暂停 · \(frameCount) 帧", detail: "切回目标 App 继续，或直接停止",
                tint: .attention, shutter: .stop,
                steps: [.done, .attention, .active], isBroadcastActive: true, showsBreathingRing: false
            )
        default:
            return CaptureStudioState(
                headline: "等待切出", detail: "切到要截取的 App 后自动开始",
                tint: .attention, shutter: .stop,
                steps: scrolling, isBroadcastActive: true, showsBreathingRing: false
            )
        }
    }
}

// MARK: - Copy Helpers

extension CaptureStudioState {
    static let stepTitles = ["开始录屏", "切到目标 App 匀速滚动", "停止录屏"]

    static func stepSubtitle(index: Int, status: CaptureStepStatus) -> String {
        switch index {
        case 0: return "点按上方按钮，选择「PostShot」后开始直播"
        case 1: return status == .attention ? "已暂停，切回目标 App 继续滚动" : "单向慢慢滑动，不要来回拉"
        default: return "推荐点顶部红色状态栏直接停止，或回来点按按钮自动进编辑"
        }
    }

    static func policySummary(waitForAppSwitch: Bool, extraDelaySeconds: Int) -> String {
        let delay = max(0, extraDelaySeconds)
        if waitForAppSwitch {
            return delay > 0 ? "切出后 \(delay) 秒开录" : "切出后立即开录"
        }
        return delay > 0 ? "\(delay) 秒后开录" : "立即开录"
    }

    /// Formats elapsed recording time as `mm:ss` (minutes keep growing past 59).
    static func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
