// SPDX-License-Identifier: AGPL-3.0-or-later
import AVFoundation
import Foundation
import Observation
import UIKit

/// Pure, deterministic policy controlling whether background silent audio keep-alive should run.
struct KeepAlivePolicy: Equatable, Sendable {
    /// Grace window after tapping the shutter so the ReplayKit sheet + 3-2-1 countdown can finish
    /// even if the user switches away before the extension connects.
    static let launchArmDuration: TimeInterval = 20.0

    var alwaysOn: Bool = false
    var isBroadcastActive: Bool = false
    var armedUntil: TimeInterval?

    mutating func setAlwaysOn(_ enabled: Bool) {
        alwaysOn = enabled
    }

    mutating func armForLaunch(at now: TimeInterval, duration: TimeInterval = launchArmDuration) {
        let clamped = max(0, duration)
        guard clamped > 0 else { return }
        let target = now + clamped
        armedUntil = armedUntil.map { max($0, target) } ?? target
    }

    mutating func setBroadcastActive(_ active: Bool) {
        isBroadcastActive = active
        if !active {
            armedUntil = nil
        }
    }

    func shouldRun(at now: TimeInterval) -> Bool {
        if alwaysOn || isBroadcastActive { return true }
        guard let armedUntil else { return false }
        return now < armedUntil
    }
}

/// Keeps the host app alive in the background by playing continuous silent audio according to
/// `KeepAlivePolicy`, recovers automatically from audio interruptions / route changes, and plays a
/// subtle two-note readiness cue when ReplayKit's start gate opens.
@Observable final class AudioKeepAlive: @unchecked Sendable {
    enum Status: Equatable, Sendable {
        case stopped
        case running
        case interrupted
        case failed(String)

        var displayText: String {
            switch self {
            case .stopped: return "已关闭（按需）"
            case .running: return "运行中"
            case .interrupted: return "已中断，等待恢复"
            case .failed(let msg): return "启动失败：\(msg)"
            }
        }
    }

    private(set) var status: Status = .stopped

    @ObservationIgnored private let audioQueue = DispatchQueue(
        label: "com.postshot.audio-keep-alive",
        qos: .userInitiated
    )
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let player = AVAudioPlayerNode()
    @ObservationIgnored private var silentBuffer: AVAudioPCMBuffer?
    @ObservationIgnored private var cueBuffer: AVAudioPCMBuffer?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var policy = KeepAlivePolicy()
    @ObservationIgnored private var armTimeoutWorkItem: DispatchWorkItem?
    @ObservationIgnored private var configChangeWorkItem: DispatchWorkItem?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        registerObservers()
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
        armTimeoutWorkItem?.cancel()
        configChangeWorkItem?.cancel()
    }

    // MARK: - Public Policy & Playback API

    func setAlwaysOn(_ enabled: Bool) {
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.policy.setAlwaysOn(enabled)
            self.reconcileOnQueue()
        }
    }

    func armForBroadcastLaunch() {
        audioQueue.async { [weak self] in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            self.policy.armForLaunch(at: now)
            self.scheduleArmTimeoutOnQueue()
            self.reconcileOnQueue()
        }
    }

    func setBroadcastActive(_ active: Bool) {
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.policy.setBroadcastActive(active)
            if !active {
                self.armTimeoutWorkItem?.cancel()
                self.armTimeoutWorkItem = nil
            }
            self.reconcileOnQueue()
        }
    }

    /// Starts silent playback directly (idempotent). Prefer policy APIs for app lifecycle control.
    func start() {
        audioQueue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    /// Plays a short readiness chime mixed into the active background audio session.
    func playStartCue() {
        audioQueue.async { [weak self] in
            self?.playStartCueOnQueue()
        }
    }

    /// Stops playback and deactivates the audio session (idempotent).
    func stop() {
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.armTimeoutWorkItem?.cancel()
            self.armTimeoutWorkItem = nil
            self.stopOnQueue()
        }
    }

    // MARK: - Serialized audioQueue Operations

    private func reconcileOnQueue() {
        let now = ProcessInfo.processInfo.systemUptime
        if policy.shouldRun(at: now) {
            if !isHealthyRunningOnQueue() {
                startOnQueue()
            }
        } else {
            stopOnQueue()
        }
    }

    private func scheduleArmTimeoutOnQueue() {
        armTimeoutWorkItem?.cancel()
        guard let armedUntil = policy.armedUntil else {
            armTimeoutWorkItem = nil
            return
        }
        let delay = max(0.05, armedUntil - ProcessInfo.processInfo.systemUptime + 0.05)
        let item = DispatchWorkItem { [weak self] in
            self?.armTimeoutWorkItem = nil
            self?.reconcileOnQueue()
        }
        armTimeoutWorkItem = item
        audioQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func isHealthyRunningOnQueue() -> Bool {
        isRunning && engine.isRunning && player.isPlaying
    }

    @discardableResult
    private func startOnQueue() -> Bool {
        if isHealthyRunningOnQueue() { return true }
        var sessionActivated = false
        do {
            try configureSession(active: true)
            sessionActivated = true
            try startEngineLoop()
            isRunning = true
            publishStatus(.running)
            return true
        } catch {
            if sessionActivated {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
            isRunning = false
            publishStatus(.failed(error.localizedDescription))
            return false
        }
    }

    private func scheduleConfigRestartOnQueue() {
        configChangeWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.configChangeWorkItem = nil
            self?.restartEngineOnQueue()
        }
        configChangeWorkItem = item
        audioQueue.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    private func restartEngineOnQueue() {
        configChangeWorkItem?.cancel()
        configChangeWorkItem = nil
        let now = ProcessInfo.processInfo.systemUptime
        guard policy.shouldRun(at: now) else {
            stopOnQueue()
            return
        }
        player.stop()
        engine.stop()
        isRunning = false
        startOnQueue()
    }

    private func playStartCueOnQueue() {
        let now = ProcessInfo.processInfo.systemUptime
        let keepLooping = policy.shouldRun(at: now)
        let startedForCue = !isHealthyRunningOnQueue()
        guard startOnQueue(), let cue = cueBuffer else { return }
        if keepLooping, let silent = silentBuffer {
            player.scheduleBuffer(cue, at: nil, options: .interrupts, completionHandler: nil)
            player.scheduleBuffer(silent, at: nil, options: .loops, completionHandler: nil)
        } else {
            player.scheduleBuffer(
                cue, at: nil, options: .interrupts, completionCallbackType: .dataPlayedBack
            ) { [weak self] _ in
                guard let self else { return }
                self.audioQueue.async { [weak self] in
                    guard let self, startedForCue,
                          !self.policy.shouldRun(at: ProcessInfo.processInfo.systemUptime) else { return }
                    self.stopOnQueue()
                }
            }
        }
        if !player.isPlaying { player.play() }
    }

    private func stopOnQueue() {
        configChangeWorkItem?.cancel()
        configChangeWorkItem = nil
        let hadActivity = isRunning || engine.isRunning || player.isPlaying
        if hadActivity {
            player.stop()
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        isRunning = false
        publishStatus(.stopped)
    }

    private func publishStatus(_ newStatus: Status) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.status != newStatus else { return }
            self.status = newStatus
        }
    }

    // MARK: - System Observers

    private func registerObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: nil
        ) { [weak self] note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            self?.audioQueue.async { [weak self] in
                self?.handleInterruptionOnQueue(rawType: rawType)
            }
        })
        observers.append(nc.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.audioQueue.async { [weak self] in self?.recoverIfNeededOnQueue() }
        })
        observers.append(nc.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.audioQueue.async { [weak self] in self?.scheduleConfigRestartOnQueue() }
        })
        for name in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.audioQueue.async { [weak self] in self?.recoverIfNeededOnQueue() }
            })
        }
    }

    private func handleInterruptionOnQueue(rawType: UInt?) {
        guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            isRunning = false
            if policy.shouldRun(at: ProcessInfo.processInfo.systemUptime) {
                publishStatus(.interrupted)
            }
        case .ended:
            restartEngineOnQueue()
        @unknown default:
            break
        }
    }

    private func recoverIfNeededOnQueue() {
        guard policy.shouldRun(at: ProcessInfo.processInfo.systemUptime),
              !isHealthyRunningOnQueue() else { return }
        restartEngineOnQueue()
    }

    // MARK: - Engine Setup

    private func configureSession(active: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setActive(active, options: .notifyOthersOnDeactivation)
    }

    private enum KeepAliveError: LocalizedError {
        case invalidAudioFormat

        var errorDescription: String? {
            "音频输出格式不可用"
        }
    }

    private func startEngineLoop() throws {
        let mixer = engine.mainMixerNode
        let format = mixer.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0,
              let silent = makeSilentBuffer(format: format) else {
            throw KeepAliveError.invalidAudioFormat
        }
        silentBuffer = silent
        cueBuffer = makeChimeBuffer(format: format)
        if player.engine == nil {
            engine.attach(player)
        }
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: mixer, format: format)
        try engine.start()
        player.scheduleBuffer(silent, at: nil, options: .loops, completionHandler: nil)
        player.play()
    }

    private func makeSilentBuffer(format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard format.channelCount > 0, format.sampleRate > 0 else { return nil }
        let frameCount = max(1, AVAudioFrameCount(format.sampleRate * 0.5))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let floatData = buffer.floatChannelData else {
            return nil
        }
        buffer.frameLength = frameCount
        let bytes = Int(frameCount) * MemoryLayout<Float>.size
        for ch in 0..<Int(format.channelCount) {
            memset(floatData[ch], 0, bytes)
        }
        return buffer
    }

    /// Synthesizes a soft 90ms two-note chime (G5 → C6) with raised-cosine envelopes (no clicks).
    private func makeChimeBuffer(format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let channels = format.channelCount
        guard channels > 0, format.sampleRate > 0 else { return nil }
        let sr = format.sampleRate
        let totalFrames = max(1, Int(sr * 0.09))
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)
        ), let floatData = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(totalFrames)
        let half = max(1, totalFrames / 2)
        for i in 0..<totalFrames {
            let localIdx = i < half ? i : (i - half)
            let localLen = i < half ? half : max(1, totalFrames - half)
            let freq = i < half ? 784.0 : 1046.5
            let env = 0.5 * (1.0 - cos(2.0 * .pi * Double(localIdx) / Double(localLen)))
            let sample = Float(0.12 * env * sin(2.0 * .pi * freq * Double(i) / sr))
            for ch in 0..<Int(channels) {
                floatData[ch][i] = sample
            }
        }
        return buffer
    }
}
