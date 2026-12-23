// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Observation
import UIKit

enum CapturePhase: Equatable {
    case ready
    case starting
    case waitingForSwitch
    case countingDown(seconds: Int)
    case recording
    case pausedInForeground
    case finished
    case error(String)
}

private final class NotificationToken: @unchecked Sendable {
    private let rawToken: NSObjectProtocol
    init(_ rawToken: NSObjectProtocol) { self.rawToken = rawToken }
    deinit { NotificationCenter.default.removeObserver(rawToken) }
}

/// Main-app side of the loopback frame bridge: receives `FrameProtocol` messages from the
/// broadcast extension, gates pre-switch frames via `CaptureStartGate`, and stores accepted frames.
@MainActor
@Observable
final class FrameBridgeServer {
    struct CapturedPreview: Identifiable {
        let id = UUID()
        let poolIndex: Int
        let thumbnail: UIImage
    }

    static let delayOptions = [0, 1, 2, 3, 5]

    private enum Keys {
        static let waitForAppSwitch = "capture.waitForAppSwitch"
        static let extraDelaySeconds = "capture.extraDelaySeconds"
    }

    @ObservationIgnored let frameStore = CaptureFrameStore()
    @ObservationIgnored let gateBox: CaptureStartGateBox
    @ObservationIgnored var onBroadcastStarted: (() -> Void)?
    @ObservationIgnored var onBroadcastReady: (() -> Void)?
    @ObservationIgnored var onBroadcastFinished: (() -> Void)?
    @ObservationIgnored var onBroadcastActivityChanged: ((Bool) -> Void)?

    var waitForAppSwitch: Bool { didSet { persistAndSyncSettings() } }
    var extraDelaySeconds: Int { didSet { persistAndSyncSettings() } }

    private(set) var status = "准备就绪"
    private(set) var capturePhase: CapturePhase = .ready
    private(set) var diagnosticStatus = "未启动"
    private(set) var previews: [CapturedPreview] = []
    private(set) var lastControl = "(无)"
    private(set) var isFinished = false
    private(set) var recordingSessionToken = 0
    /// Wall-clock time the current session first entered `.recording`, for the elapsed timer.
    private(set) var recordingStartedAt: Date?

    var frameCount: Int { previews.count }
    var isBroadcastActive: Bool { gateBox.isBroadcastActive }

    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let clock: @Sendable () -> TimeInterval
    @ObservationIgnored private let transport: FrameBridgeTransport
    @ObservationIgnored private var observers: [NotificationToken] = []
    @ObservationIgnored private var readyTimerTask: Task<Void, Never>?
    @ObservationIgnored private var startingTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var preStartingPhase: CapturePhase?
    @ObservationIgnored private var eventContinuation: AsyncStream<FrameBridgeTransport.Event>.Continuation?
    @ObservationIgnored private var eventConsumerTask: Task<Void, Never>?
    @ObservationIgnored private var activeSessionID: UInt64 = 0

    init(
        defaults: UserDefaults = .standard,
        isHostForeground: Bool? = nil,
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        let waitSwitch = defaults.object(forKey: Keys.waitForAppSwitch) as? Bool ?? true
        let rawDelay = defaults.object(forKey: Keys.extraDelaySeconds) as? Int ?? 0
        let delay = Self.delayOptions.contains(rawDelay) ? rawDelay : 0
        self.userDefaults = defaults
        self.clock = clock
        self.transport = FrameBridgeTransport(clock: clock)
        self.waitForAppSwitch = waitSwitch
        self.extraDelaySeconds = delay
        let isFG = isHostForeground ?? (UIApplication.shared.applicationState != .background)
        self.gateBox = CaptureStartGateBox(waitForAppSwitch: waitSwitch, extraDelaySeconds: delay, isHostForeground: isFG)
        observeAppLifecycle()
    }

    deinit {
        readyTimerTask?.cancel()
        startingTimeoutTask?.cancel()
        preStartingPhase = nil
        eventContinuation?.finish()
        eventConsumerTask?.cancel()
    }

    func start() {
        CaptureFrameStore.cleanupOrphanedDirectories(excluding: frameStore.storageDirectoryURL, olderThan: 3600)
        transport.start(store: frameStore, gateBox: gateBox, onEvent: makeEventSink())
    }

    func stop() {
        cancelReadyTimer()
        clearStartingState()
        stopEventStream()
        transport.stop()
    }

    /// Clears collected frames and disk files for a fresh recording (restarts listener if needed).
    func reset() {
        cancelReadyTimer()
        clearStartingState()
        activeSessionID = gateBox.bumpSessionAndReset()
        frameStore.reset(sessionID: activeSessionID)
        previews.removeAll()
        lastControl = "(无)"
        isFinished = false
        recordingStartedAt = nil
        setPhase(.ready)
        onBroadcastActivityChanged?(false)
        transport.ensureListening()
    }

    func markBroadcastStarting(timeout: TimeInterval = 15) {
        guard !isBroadcastActive, capturePhase != .starting else { return }
        preStartingPhase = capturePhase
        setPhase(.starting)
        scheduleStartingTimeout(seconds: timeout)
    }

    func cancelStartingIfPending() {
        let restore = capturePhase == .starting ? (preStartingPhase ?? .ready) : nil
        clearStartingState()
        if let restore { setPhase(restore) }
    }

    private func cancelReadyTimer() {
        readyTimerTask?.cancel()
        readyTimerTask = nil
    }

    private func scheduleStartingTimeout(seconds: TimeInterval) {
        startingTimeoutTask?.cancel()
        guard seconds.isFinite else { return }
        startingTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, seconds)))
            if !Task.isCancelled { self?.cancelStartingIfPending() }
        }
    }

    private func clearStartingState() {
        startingTimeoutTask?.cancel()
        startingTimeoutTask = nil
        preStartingPhase = nil
    }

    // MARK: - Lifecycle & Gate Synchronization

    private func observeAppLifecycle() {
        let nc = NotificationCenter.default
        let pairs: [(Notification.Name, Bool)] = [
            (UIApplication.didEnterBackgroundNotification, false),
            (UIApplication.willEnterForegroundNotification, true),
            (UIApplication.didBecomeActiveNotification, true),
        ]
        for (name, isFG) in pairs {
            observers.append(NotificationToken(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleForegroundChange(isFG) }
            }))
        }
    }

    private func persistAndSyncSettings() {
        userDefaults.set(waitForAppSwitch, forKey: Keys.waitForAppSwitch)
        userDefaults.set(extraDelaySeconds, forKey: Keys.extraDelaySeconds)
        if let scheduled = gateBox.updateSettings(
            waitForAppSwitch: waitForAppSwitch, extraDelaySeconds: extraDelaySeconds, at: clock()
        ) {
            scheduleReadyTimer(until: scheduled)
        } else {
            syncStatusFromGate()
            if case .countingDown = capturePhase {} else { cancelReadyTimer() }
        }
    }

    func handleForegroundChange(_ isForeground: Bool) {
        if isForeground {
            transport.ensureListening()
            if capturePhase == .starting { scheduleStartingTimeout(seconds: 5.0) }
        }
        let now = clock()
        let wasRecording = (capturePhase == .recording)
        if let scheduled = gateBox.setHostForeground(isForeground, at: now) {
            scheduleReadyTimer(until: scheduled)
        } else {
            if isForeground && waitForAppSwitch { cancelReadyTimer() }
            syncStatusFromGate()
        }
        if isForeground && waitForAppSwitch && wasRecording {
            let cutoff = now - CaptureStartGate.appSwitchSettleFloor
            let targetSession = activeSessionID
            prunePreviews(keepingCount: frameStore.trimTail(since: cutoff, expectedSessionID: targetSession))
            let sink = makeEventSink()
            transport.trimTail(store: frameStore, sessionID: targetSession, since: cutoff) { sid, finalRemaining in
                sink(.tailTrimmed(sessionID: sid, remaining: finalRemaining))
            }
        }
    }

    private func prunePreviews(keepingCount count: Int) {
        previews.removeAll { $0.poolIndex >= count }
    }

    private func scheduleReadyTimer(until readyAt: TimeInterval?) {
        cancelReadyTimer()
        if let readyAt, readyAt - clock() > 0 {
            readyTimerTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let now = self?.clock() else { return }
                    let left = readyAt - now
                    if left <= 0 { break }
                    self?.syncStatusFromGate(allowReschedule: false)
                    try? await Task.sleep(nanoseconds: UInt64(min(left + 0.02, 0.5) * 1_000_000_000))
                }
                guard !Task.isCancelled else { return }
                self?.readyTimerTask = nil
                self?.syncStatusFromGate(allowReschedule: false)
            }
        }
        syncStatusFromGate(allowReschedule: false)
    }

    private func setPhase(_ phase: CapturePhase) {
        capturePhase = phase
        if phase == .recording, recordingStartedAt == nil { recordingStartedAt = Date() }
        switch phase {
        case .ready: status = "准备就绪"
        case .starting: status = "等待系统开始录屏…"
        case .waitingForSwitch: status = "已连接，请切换至目标页面"
        case .countingDown(let sec): status = "准备开录，\(sec) 秒后开始"
        case .recording: status = "正在采集画面"
        case .pausedInForeground: status = "已暂停采帧，切出页面后继续"
        case .finished: status = "录制已完成"
        case .error(let msg): status = msg
        }
    }

    func syncStatusFromGate(allowReschedule: Bool = true) {
        let now = clock()
        let snapshot = gateBox.pollReadyAndPhase(at: now)
        if snapshot.shouldPlayCue {
            transport.flushStagedFrame(store: frameStore, gateBox: gateBox, onEvent: makeEventSink())
            onBroadcastReady?()
        }
        switch snapshot.phase {
        case .idle: break
        case .waitingForAppSwitch:
            setPhase(.waitingForSwitch)
            lastControl = "等待切出本软件"
        case .countingDown(let readyAt):
            let secs = max(1, Int(ceil(readyAt - now)))
            setPhase(.countingDown(seconds: secs))
            lastControl = "倒计时 \(secs)s"
            if allowReschedule && readyTimerTask == nil { scheduleReadyTimer(until: readyAt) }
        case .recording:
            setPhase(.recording)
            lastControl = "录制进行中"
        case .pausedInHostForeground:
            setPhase(.pausedInForeground)
            lastControl = "前台自动暂停采帧"
        }
    }

    // MARK: - Transport Event Stream

    private func makeEventSink() -> @Sendable (FrameBridgeTransport.Event) -> Void {
        let continuation = ensureEventStream()
        return { event in continuation.yield(event) }
    }

    private func ensureEventStream() -> AsyncStream<FrameBridgeTransport.Event>.Continuation {
        if let eventContinuation { return eventContinuation }
        let (stream, continuation) = AsyncStream.makeStream(
            of: FrameBridgeTransport.Event.self, bufferingPolicy: .bufferingNewest(256)
        )
        eventContinuation = continuation
        eventConsumerTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard !Task.isCancelled, let self else { break }
                self.handleEvent(event)
            }
        }
        return continuation
    }

    private func stopEventStream() {
        eventContinuation?.finish()
        eventContinuation = nil
        eventConsumerTask?.cancel()
        eventConsumerTask = nil
    }

    private func adoptSession(_ sessionID: UInt64) {
        guard activeSessionID != sessionID else { return }
        activeSessionID = sessionID
        previews.removeAll()
        isFinished = false
        recordingStartedAt = nil
    }

    func handleEvent(_ event: FrameBridgeTransport.Event) {
        switch event {
        case .state(let text):
            diagnosticStatus = text
            if !gateBox.isBroadcastActive && !isFinished, case .error = capturePhase { setPhase(.ready) }
        case .error(let diagnostic, let message):
            diagnosticStatus = diagnostic
            if !gateBox.isBroadcastActive { setPhase(.error(message)) }
        case .connected:
            isFinished = false
            diagnosticStatus = "扩展已连接"
            if !gateBox.isBroadcastActive && capturePhase != .starting { setPhase(.ready) }
        case .started(let sessionID, let readyAt):
            guard sessionID >= activeSessionID else { return }
            clearStartingState()
            adoptSession(sessionID)
            onBroadcastStarted?()
            onBroadcastActivityChanged?(true)
            scheduleReadyTimer(until: readyAt)
        case .frameStored(let sessionID, let index, let thumbnail):
            handleFrameStored(sessionID: sessionID, index: index, thumbnail: thumbnail)
        case .control(let sessionID, let raw):
            handleControl(raw, sessionID: sessionID)
        case .tailTrimmed(let sessionID, let finalRemaining):
            guard activeSessionID == sessionID else { return }
            prunePreviews(keepingCount: finalRemaining)
        case .unexpectedDisconnect(let sessionID, let reason):
            handleUnexpectedDisconnect(sessionID: sessionID, reason: reason)
        }
    }

    private func handleFrameStored(sessionID: UInt64, index: Int, thumbnail: UIImage) {
        guard sessionID >= activeSessionID, index < frameStore.count else { return }
        adoptSession(sessionID)
        let preview = CapturedPreview(poolIndex: index, thumbnail: thumbnail)
        if let existing = previews.firstIndex(where: { $0.poolIndex == index }) {
            previews[existing] = preview
        } else {
            previews.append(preview)
        }
        syncStatusFromGate()
    }

    private func handleUnexpectedDisconnect(sessionID: UInt64, reason: String) {
        guard sessionID >= activeSessionID else { return }
        cancelReadyTimer()
        isFinished = false
        recordingStartedAt = nil
        diagnosticStatus = "扩展意外断开（\(reason)）"
        lastControl = "连接意外中断（已收 \(previews.count) 帧）"
        setPhase(.error("录屏连接意外中断，请重置后重试"))
        onBroadcastActivityChanged?(false)
    }

    private func handleControl(_ raw: String, sessionID: UInt64?) {
        if raw.hasPrefix("finished") {
            guard let sid = sessionID, sid == activeSessionID else { return }
            cancelReadyTimer()
            setPhase(.finished)
            lastControl = "已完成（采集 \(previews.count) 帧）"
            isFinished = true
            if previews.count >= 2 { recordingSessionToken &+= 1 }
            onBroadcastActivityChanged?(false)
            onBroadcastFinished?()
        } else {
            guard sessionID == nil || sessionID == activeSessionID else { return }
            lastControl = raw.isEmpty ? "(空)" : raw
        }
    }
}
