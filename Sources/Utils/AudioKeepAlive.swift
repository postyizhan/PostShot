// SPDX-License-Identifier: AGPL-3.0-or-later
import AVFoundation
import Foundation
import Observation
import UIKit

/// Pure policy controlling whether background silent audio keep-alive should run.
struct KeepAlivePolicy: Equatable, Sendable {
    static let launchArmDuration: TimeInterval = 20.0
    var alwaysOn: Bool = false
    var isBroadcastActive: Bool = false
    var armedUntil: TimeInterval?

    mutating func setAlwaysOn(_ enabled: Bool) { alwaysOn = enabled }
    mutating func armForLaunch(at now: TimeInterval, duration: TimeInterval = launchArmDuration) {
        let clamped = max(0, duration)
        guard clamped > 0 else { return }
        let target = now + clamped
        armedUntil = armedUntil.map { max($0, target) } ?? target
    }
    mutating func setBroadcastActive(_ active: Bool) {
        isBroadcastActive = active
        if !active { armedUntil = nil }
    }
    func shouldRun(at now: TimeInterval) -> Bool {
        alwaysOn || isBroadcastActive || (armedUntil.map { now < $0 } ?? false)
    }
}

/// Keeps the host app alive in the background with silent audio per `KeepAlivePolicy`, recovers
/// from interruptions/resets with bounded backoff, and plays a two-note start chime.
@Observable final class AudioKeepAlive: @unchecked Sendable {
    enum Status: Equatable, Sendable {
        case stopped, running, interrupted, failed(String)
        var displayText: String {
            switch self {
            case .stopped: return "已关闭（按需）"
            case .running: return "运行中"
            case .interrupted: return "已中断，等待恢复"
            case .failed(let msg): return "启动失败：\(msg)"
            }
        }
    }

    private enum KeepAliveError: LocalizedError {
        case invalidAudioFormat
        var errorDescription: String? { "音频输出格式不可用" }
    }

    private static let retryDelays: [TimeInterval] = [0.25, 0.5, 1.0]

    var status: Status {
        access(keyPath: \.status)
        return statusLock.withLock { _status }
    }

    @ObservationIgnored private let statusLock = NSLock()
    @ObservationIgnored private var _status: Status = .stopped
    @ObservationIgnored private let audioQueue = DispatchQueue(label: "com.postshot.audio-keep-alive", qos: .userInitiated)
    @ObservationIgnored private var engine = AVAudioEngine()
    @ObservationIgnored private var player = AVAudioPlayerNode()
    @ObservationIgnored private var silentBuffer: AVAudioPCMBuffer?
    @ObservationIgnored private var cueBuffer: AVAudioPCMBuffer?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var policy = KeepAlivePolicy()
    @ObservationIgnored private var armTimeoutWorkItem: DispatchWorkItem?
    @ObservationIgnored private var configChangeWorkItem: DispatchWorkItem?
    @ObservationIgnored private var retryWorkItem: DispatchWorkItem?
    @ObservationIgnored private var retryAttempt = 0
    @ObservationIgnored private var configObserver: NSObjectProtocol?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() { registerObservers() }

    deinit {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        armTimeoutWorkItem?.cancel()
        configChangeWorkItem?.cancel()
        retryWorkItem?.cancel()
        stopAudioHardware()
    }

    // MARK: - Public Policy & Playback API

    func setAlwaysOn(_ enabled: Bool) {
        audioQueue.async { [weak self] in
            self?.policy.setAlwaysOn(enabled)
            self?.reconcileOnQueue()
        }
    }

    func armForBroadcastLaunch() {
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.policy.armForLaunch(at: ProcessInfo.processInfo.systemUptime)
            self.scheduleArmTimeoutOnQueue()
            self.reconcileOnQueue()
        }
    }

    func setBroadcastActive(_ active: Bool) {
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.policy.setBroadcastActive(active)
            if !active { self.cancelTimer(&self.armTimeoutWorkItem) }
            self.reconcileOnQueue()
        }
    }

    func start() { audioQueue.async { [weak self] in self?.startOnQueue(allowRetry: false) } }
    func playStartCue() { audioQueue.async { [weak self] in self?.playStartCueOnQueue() } }
    func stop() {
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.cancelTimer(&self.armTimeoutWorkItem)
            self.stopOnQueue()
        }
    }

    // MARK: - Serialized audioQueue Operations

    private func reconcileOnQueue() {
        if policy.shouldRun(at: ProcessInfo.processInfo.systemUptime) {
            if !isHealthyRunningOnQueue() { startOnQueue(allowRetry: true) }
        } else {
            stopOnQueue()
        }
    }

    private func cancelTimer(_ item: inout DispatchWorkItem?) {
        item?.cancel()
        item = nil
    }

    private func cancelRetryOnQueue() {
        cancelTimer(&retryWorkItem)
        retryAttempt = 0
    }

    private func scheduleArmTimeoutOnQueue() {
        cancelTimer(&armTimeoutWorkItem)
        guard let armedUntil = policy.armedUntil else { return }
        let delay = max(0.05, armedUntil - ProcessInfo.processInfo.systemUptime + 0.05)
        let item = DispatchWorkItem { [weak self] in
            self?.armTimeoutWorkItem = nil
            self?.reconcileOnQueue()
        }
        armTimeoutWorkItem = item
        audioQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func scheduleRetryIfAllowedOnQueue() {
        guard policy.shouldRun(at: ProcessInfo.processInfo.systemUptime),
              retryAttempt < Self.retryDelays.count else { return }
        let delay = Self.retryDelays[retryAttempt]
        retryAttempt += 1
        retryWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.retryWorkItem = nil
            self?.recoverIfNeededOnQueue()
        }
        retryWorkItem = item
        audioQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func isHealthyRunningOnQueue() -> Bool {
        isRunning && engine.isRunning && player.isPlaying
    }

    @discardableResult
    private func startOnQueue(allowRetry: Bool) -> Bool {
        if isHealthyRunningOnQueue() {
            cancelRetryOnQueue()
            return true
        }
        var sessionActivated = false
        do {
            try configureSession(active: true)
            sessionActivated = true
            try startEngineLoop()
            cancelRetryOnQueue()
            isRunning = engine.isRunning && player.isPlaying
            publishStatus(isRunning ? .running : .stopped)
            return isRunning
        } catch {
            if sessionActivated { try? configureSession(active: false) }
            isRunning = false
            publishStatus(.failed(error.localizedDescription))
            if allowRetry { scheduleRetryIfAllowedOnQueue() }
            return false
        }
    }

    private func scheduleConfigRestartOnQueue() {
        cancelTimer(&configChangeWorkItem)
        let item = DispatchWorkItem { [weak self] in
            self?.configChangeWorkItem = nil
            self?.restartEngineOnQueue()
        }
        configChangeWorkItem = item
        audioQueue.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    private func restartEngineOnQueue() {
        cancelTimer(&configChangeWorkItem)
        guard policy.shouldRun(at: ProcessInfo.processInfo.systemUptime) else {
            stopOnQueue()
            return
        }
        player.stop()
        engine.stop()
        engine.reset()
        isRunning = false
        startOnQueue(allowRetry: true)
    }

    private func playStartCueOnQueue() {
        cancelTimer(&configChangeWorkItem)
        let keepLooping = policy.shouldRun(at: ProcessInfo.processInfo.systemUptime)
        let startedForCue = !isHealthyRunningOnQueue()
        guard startOnQueue(allowRetry: false), engine.isRunning, let cue = cueBuffer else {
            if !engine.isRunning { isRunning = false }
            return
        }
        if keepLooping, let silent = silentBuffer {
            player.scheduleBuffer(cue, at: nil, options: .interrupts, completionHandler: nil)
            player.scheduleBuffer(silent, at: nil, options: .loops, completionHandler: nil)
        } else {
            player.scheduleBuffer(cue, at: nil, options: .interrupts, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                self?.audioQueue.async { [weak self] in
                    guard let self, startedForCue, !self.policy.shouldRun(at: ProcessInfo.processInfo.systemUptime) else { return }
                    self.stopOnQueue()
                }
            }
        }
        guard engine.isRunning else {
            isRunning = false
            return
        }
        if !player.isPlaying { player.play() }
        isRunning = keepLooping && engine.isRunning && player.isPlaying
    }

    private func stopAudioHardware() {
        guard isRunning || engine.isRunning || player.isPlaying else { return }
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func stopOnQueue() {
        cancelTimer(&configChangeWorkItem)
        cancelRetryOnQueue()
        stopAudioHardware()
        isRunning = false
        publishStatus(.stopped)
    }

    private func publishStatus(_ newStatus: Status) {
        let changed = statusLock.withLock { () -> Bool in
            guard _status != newStatus else { return false }
            _status = newStatus
            return true
        }
        guard changed else { return }
        DispatchQueue.main.async { [weak self] in self?.withMutation(keyPath: \.status) {} }
    }

    // MARK: - System Observers

    private func registerObservers() {
        let nc = NotificationCenter.default
        let recover: @Sendable (Notification) -> Void = { [weak self] _ in
            guard let self else { return }
            self.audioQueue.async { [weak self] in self?.recoverIfNeededOnQueue() }
        }
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard let self else { return }
            self.audioQueue.async { [weak self] in self?.handleInterruptionOnQueue(rawType: rawType) }
        })
        for name in [AVAudioSession.routeChangeNotification, UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: nil, using: recover))
        }
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.audioQueue.async { [weak self] in self?.handleMediaServicesResetOnQueue() }
        })
        observeEngineConfigChange()
    }

    private func observeEngineConfigChange() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.audioQueue.async { [weak self] in self?.scheduleConfigRestartOnQueue() }
        }
    }

    private func handleMediaServicesResetOnQueue() {
        cancelTimer(&configChangeWorkItem)
        cancelRetryOnQueue()
        player.stop()
        engine.stop()
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        silentBuffer = nil
        cueBuffer = nil
        isRunning = false
        observeEngineConfigChange()
        if policy.shouldRun(at: ProcessInfo.processInfo.systemUptime) {
            startOnQueue(allowRetry: true)
        } else {
            publishStatus(.stopped)
        }
    }

    private func handleInterruptionOnQueue(rawType: UInt?) {
        guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            cancelRetryOnQueue()
            isRunning = false
            if policy.shouldRun(at: ProcessInfo.processInfo.systemUptime) { publishStatus(.interrupted) }
        case .ended:
            restartEngineOnQueue()
        @unknown default:
            break
        }
    }

    private func recoverIfNeededOnQueue() {
        guard policy.shouldRun(at: ProcessInfo.processInfo.systemUptime), !isHealthyRunningOnQueue() else { return }
        restartEngineOnQueue()
    }

    // MARK: - Engine Setup

    private func configureSession(active: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        if active { try session.setActive(true) }
        else { try session.setActive(false, options: .notifyOthersOnDeactivation) }
    }

    private func resolveOutputFormat() throws -> AVAudioFormat {
        let output = engine.outputNode.outputFormat(forBus: 0)
        if output.channelCount > 0, output.sampleRate > 0, output.isStandard { return output }
        let mixer = engine.mainMixerNode.outputFormat(forBus: 0)
        if mixer.channelCount > 0, mixer.sampleRate > 0, mixer.isStandard { return mixer }
        throw KeepAliveError.invalidAudioFormat
    }

    private func startEngineLoop() throws {
        let format = try resolveOutputFormat()
        guard let silent = makeSilentBuffer(format: format) else { throw KeepAliveError.invalidAudioFormat }
        silentBuffer = silent
        cueBuffer = makeChimeBuffer(format: format)
        if player.engine == nil { engine.attach(player) }
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        try engine.start()
        player.scheduleBuffer(silent, at: nil, options: .loops, completionHandler: nil)
        player.play()
    }

    private func makeSilentBuffer(format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard format.channelCount > 0, format.sampleRate > 0 else { return nil }
        let frameCount = max(1, AVAudioFrameCount(format.sampleRate * 0.5))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let floatData = buffer.floatChannelData else { return nil }
        buffer.frameLength = frameCount
        let bytes = Int(frameCount) * MemoryLayout<Float>.size
        for ch in 0..<Int(format.channelCount) { memset(floatData[ch], 0, bytes) }
        return buffer
    }

    /// Synthesizes a soft 90ms two-note chime (G5 → C6) with raised-cosine envelopes (no clicks).
    private func makeChimeBuffer(format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard format.channelCount > 0, format.sampleRate > 0 else { return nil }
        let totalFrames = max(1, Int(format.sampleRate * 0.09))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)),
              let floatData = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(totalFrames)
        let half = max(1, totalFrames / 2)
        for i in 0..<totalFrames {
            let localIdx = i < half ? i : (i - half)
            let localLen = i < half ? half : max(1, totalFrames - half)
            let freq = i < half ? 784.0 : 1046.5
            let env = 0.5 * (1.0 - cos(2.0 * .pi * Double(localIdx) / Double(localLen)))
            let sample = Float(0.12 * env * sin(2.0 * .pi * freq * Double(i) / format.sampleRate))
            for ch in 0..<Int(format.channelCount) { floatData[ch][i] = sample }
        }
        return buffer
    }
}
