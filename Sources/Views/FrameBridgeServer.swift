// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Network
import UIKit

enum CapturePhase: Equatable {
    case ready
    case waitingForSwitch
    case countingDown(seconds: Int)
    case recording
    case pausedInForeground
    case finished
    case error(String)
}

/// Main-app side of the loopback frame bridge: receives length-prefixed `FrameProtocol` messages
/// from the broadcast extension, gates pre-switch / countdown / foreground frames via
/// `CaptureStartGate`, and streams accepted payloads directly into `CaptureFrameStore` on disk.
@MainActor
final class FrameBridgeServer: ObservableObject {
    struct CapturedPreview: Identifiable {
        let id = UUID()
        let poolIndex: Int
        let thumbnail: UIImage
    }

    private enum Keys {
        static let waitForAppSwitch = "capture.waitForAppSwitch"
        static let extraDelaySeconds = "capture.extraDelaySeconds"
    }

    let frameStore = CaptureFrameStore()
    var onBroadcastStarted: (() -> Void)?
    var onBroadcastReady: (() -> Void)?
    var onBroadcastFinished: (() -> Void)?

    @Published var waitForAppSwitch: Bool {
        didSet { persistAndSyncSettings() }
    }
    @Published var extraDelaySeconds: Int {
        didSet { persistAndSyncSettings() }
    }

    @Published private(set) var status = "准备就绪"
    @Published private(set) var capturePhase: CapturePhase = .ready
    @Published private(set) var diagnosticStatus = "未启动"
    @Published private(set) var previews: [CapturedPreview] = []
    @Published private(set) var lastControl = "(无)"
    @Published private(set) var isFinished = false
    @Published private(set) var recordingSessionToken = 0

    var frameCount: Int { previews.count }

    private let userDefaults: UserDefaults
    private let gateBox: CaptureStartGateBox
    private let transport = Transport()
    private var observers: [NSObjectProtocol] = []
    private var readyTimerTask: Task<Void, Never>?
    private var activeSessionID: UInt64 = 0

    init(defaults: UserDefaults = .standard) {
        let waitSwitch = defaults.object(forKey: Keys.waitForAppSwitch) as? Bool ?? true
        let rawDelay = defaults.object(forKey: Keys.extraDelaySeconds) as? Int ?? 0
        let delay = [0, 1, 2, 3, 5].contains(rawDelay) ? rawDelay : 0
        self.userDefaults = defaults
        self.waitForAppSwitch = waitSwitch
        self.extraDelaySeconds = delay
        let isFG = UIApplication.shared.applicationState != .background
        self.gateBox = CaptureStartGateBox(
            waitForAppSwitch: waitSwitch, extraDelaySeconds: delay, isHostForeground: isFG
        )
        observeAppLifecycle()
    }

    deinit {
        readyTimerTask?.cancel()
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func start() {
        transport.start(store: frameStore, gateBox: gateBox) { [weak self] event in
            Task { @MainActor in self?.handleEvent(event) }
        }
    }

    func stop() {
        readyTimerTask?.cancel()
        transport.stop()
    }

    /// Clears collected frames and disk files for a fresh recording (keeps listener running).
    func reset() {
        readyTimerTask?.cancel()
        readyTimerTask = nil
        activeSessionID = gateBox.bumpSessionAndReset()
        frameStore.reset()
        previews.removeAll()
        lastControl = "(无)"
        isFinished = false
        setPhase(.ready)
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
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleForegroundChange(isFG) }
            })
        }
    }

    private func persistAndSyncSettings() {
        userDefaults.set(waitForAppSwitch, forKey: Keys.waitForAppSwitch)
        userDefaults.set(extraDelaySeconds, forKey: Keys.extraDelaySeconds)
        let now = ProcessInfo.processInfo.systemUptime
        if let scheduled = gateBox.updateSettings(
            waitForAppSwitch: waitForAppSwitch, extraDelaySeconds: extraDelaySeconds, at: now
        ) {
            scheduleReadyTimer(until: scheduled)
        } else {
            syncStatusFromGate()
        }
    }

    private func handleForegroundChange(_ isForeground: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if let scheduled = gateBox.setHostForeground(isForeground, at: now) {
            scheduleReadyTimer(until: scheduled)
        } else {
            if isForeground && waitForAppSwitch {
                readyTimerTask?.cancel()
            }
            syncStatusFromGate()
        }
    }

    private func scheduleReadyTimer(until readyAt: TimeInterval?) {
        readyTimerTask?.cancel()
        readyTimerTask = nil
        syncStatusFromGate()
        guard let readyAt else { return }
        let remaining = readyAt - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { return }
        readyTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let left = readyAt - ProcessInfo.processInfo.systemUptime
                if left <= 0 { break }
                self?.syncStatusFromGate()
                let step = min(left + 0.02, 0.5)
                try? await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            self?.readyTimerTask = nil
            self?.syncStatusFromGate()
        }
    }

    private func setPhase(_ phase: CapturePhase) {
        capturePhase = phase
        switch phase {
        case .ready: status = "准备就绪"
        case .waitingForSwitch: status = "已连接，请切换至目标页面"
        case .countingDown(let sec): status = "准备开录，\(sec) 秒后开始"
        case .recording: status = "正在采集画面"
        case .pausedInForeground: status = "已暂停采帧，切出页面后继续"
        case .finished: status = "录制已完成"
        case .error(let msg): status = msg
        }
    }

    private func syncStatusFromGate() {
        let now = ProcessInfo.processInfo.systemUptime
        let snapshot = gateBox.pollReadyAndPhase(at: now)
        if snapshot.shouldPlayCue {
            transport.flushStagedFrame(store: frameStore, gateBox: gateBox) { [weak self] event in
                Task { @MainActor in self?.handleEvent(event) }
            }
            onBroadcastReady?()
        }
        switch snapshot.phase {
        case .idle:
            break
        case .waitingForAppSwitch:
            setPhase(.waitingForSwitch)
            lastControl = "等待切出本软件"
        case .countingDown(let readyAt):
            let secs = max(1, Int(ceil(readyAt - now)))
            setPhase(.countingDown(seconds: secs))
            lastControl = "倒计时 \(secs)s"
            if readyTimerTask == nil { scheduleReadyTimer(until: readyAt) }
        case .recording:
            setPhase(.recording)
            lastControl = "录制进行中"
        case .pausedInHostForeground:
            setPhase(.pausedInForeground)
            lastControl = "前台自动暂停采帧"
        }
    }

    // MARK: - Transport Events

    private func adoptSession(_ sessionID: UInt64) {
        guard activeSessionID != sessionID else { return }
        activeSessionID = sessionID
        previews.removeAll()
        isFinished = false
    }

    private func handleEvent(_ event: Transport.Event) {
        switch event {
        case .state(let text):
            diagnosticStatus = text
            if !gateBox.isBroadcastActive && !isFinished, case .error = capturePhase {
                setPhase(.ready)
            }
        case .error(let diagnostic, let message):
            diagnosticStatus = diagnostic
            if !gateBox.isBroadcastActive { setPhase(.error(message)) }
        case .connected:
            isFinished = false
            diagnosticStatus = "扩展已连接"
            if !gateBox.isBroadcastActive { setPhase(.ready) }
        case .started(let sessionID, let readyAt):
            guard sessionID >= activeSessionID else { return }
            adoptSession(sessionID)
            onBroadcastStarted?()
            scheduleReadyTimer(until: readyAt)
        case .frameStored(let sessionID, let index, let thumbnail):
            guard sessionID >= activeSessionID else { return }
            adoptSession(sessionID)
            previews.append(CapturedPreview(poolIndex: index, thumbnail: thumbnail))
            syncStatusFromGate()
        case .control(let raw):
            handleControl(raw)
        }
    }

    private func handleControl(_ raw: String) {
        if raw.hasPrefix("finished") {
            readyTimerTask?.cancel()
            readyTimerTask = nil
            setPhase(.finished)
            lastControl = "已完成（采集 \(previews.count) 帧）"
            isFinished = true
            if previews.count >= 2 { recordingSessionToken &+= 1 }
            onBroadcastFinished?()
        } else {
            lastControl = raw.isEmpty ? "(空)" : raw
        }
    }
}

/// Serial-queue-isolated socket listener and per-connection decoder state so `NWConnection`
/// never crosses `@MainActor` boundaries on iOS 16.
private final class Transport: @unchecked Sendable {
    enum Event: Sendable {
        case state(String)
        case error(diagnostic: String, message: String)
        case connected
        case started(sessionID: UInt64, readyAt: TimeInterval?)
        case frameStored(sessionID: UInt64, index: Int, thumbnail: UIImage)
        case control(String)
    }

    private let queue = DispatchQueue(label: "com.postshot.bridge.server", qos: .userInitiated)
    private var listener: NWListener?
    private var sessions: [ObjectIdentifier: (conn: NWConnection, decoder: FrameProtocol.Decoder)] = [:]

    func start(store: CaptureFrameStore, gateBox: CaptureStartGateBox, onEvent: @escaping @Sendable (Event) -> Void) {
        queue.async { [weak self] in self?.startListener(store: store, gateBox: gateBox, onEvent: onEvent) }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            self.sessions.values.forEach { $0.conn.cancel() }
            self.sessions.removeAll()
        }
    }

    func flushStagedFrame(store: CaptureFrameStore, gateBox: CaptureStartGateBox, onEvent: @escaping @Sendable (Event) -> Void) {
        queue.async {
            let now = ProcessInfo.processInfo.systemUptime
            guard let drained = gateBox.drainStagedFrameIfOpen(at: now),
                  let saved = store.append(drained.payload) else { return }
            onEvent(.frameStored(sessionID: drained.sessionID, index: saved.index, thumbnail: saved.thumbnail))
        }
    }

    private func startListener(store: CaptureFrameStore, gateBox: CaptureStartGateBox, onEvent: @escaping @Sendable (Event) -> Void) {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.acceptLocalOnly = true
            let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: FrameBridge.port)!)
            self.listener = listener
            onEvent(.state("启动中…"))
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: onEvent(.state("监听中 (127.0.0.1:\(FrameBridge.port))"))
                case .failed(let err):
                    onEvent(.error(diagnostic: "监听失败：\(err.localizedDescription)", message: "录制监听启动失败"))
                case .cancelled: onEvent(.state("已停止"))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.accept(conn, store: store, gateBox: gateBox, onEvent: onEvent)
            }
            listener.start(queue: queue)
        } catch {
            onEvent(.error(diagnostic: "无法创建监听：\(error.localizedDescription)", message: "无法创建录制服务"))
        }
    }

    private func accept(_ conn: NWConnection, store: CaptureFrameStore, gateBox: CaptureStartGateBox, onEvent: @escaping @Sendable (Event) -> Void) {
        let id = ObjectIdentifier(conn)
        sessions[id] = (conn, FrameProtocol.Decoder())
        onEvent(.connected)
        conn.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.sessions.removeValue(forKey: id) }
            if case .cancelled = state { self?.sessions.removeValue(forKey: id) }
        }
        conn.start(queue: queue)
        receiveLoop(id: id, store: store, gateBox: gateBox, onEvent: onEvent)
    }

    private func receiveLoop(id: ObjectIdentifier, store: CaptureFrameStore, gateBox: CaptureStartGateBox, onEvent: @escaping @Sendable (Event) -> Void) {
        guard let conn = sessions[id]?.conn else { return }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, let entry = self.sessions[id] else { return }
            if let data, !data.isEmpty {
                do {
                    for msg in try entry.decoder.push(data) {
                        self.route(msg, store: store, gateBox: gateBox, onEvent: onEvent)
                    }
                } catch {
                    entry.decoder.reset()
                    entry.conn.cancel()
                    self.sessions.removeValue(forKey: id)
                    onEvent(.error(diagnostic: "协议解码错误，连接已重置", message: "数据传输异常，请重试"))
                    return
                }
            }
            if error == nil && !isComplete {
                self.receiveLoop(id: id, store: store, gateBox: gateBox, onEvent: onEvent)
            } else {
                entry.conn.cancel()
                self.sessions.removeValue(forKey: id)
            }
        }
    }

    private func route(_ msg: FrameProtocol.Message, store: CaptureFrameStore, gateBox: CaptureStartGateBox, onEvent: @escaping @Sendable (Event) -> Void) {
        switch msg.type {
        case .frame:
            let now = ProcessInfo.processInfo.systemUptime
            if let accepted = gateBox.receiveFrame(msg.payload, at: now) {
                for payload in accepted.payloads {
                    if let saved = store.append(payload) {
                        onEvent(.frameStored(sessionID: accepted.sessionID, index: saved.index, thumbnail: saved.thumbnail))
                    }
                }
            }
        case .control:
            let text = String(data: msg.payload, encoding: .utf8) ?? ""
            if text == "started" {
                store.reset()
                let started = gateBox.startBroadcast(at: ProcessInfo.processInfo.systemUptime)
                onEvent(.started(sessionID: started.sessionID, readyAt: started.readyAt))
            } else {
                if text.hasPrefix("finished") { gateBox.finishBroadcast() }
                onEvent(.control(text))
            }
        }
    }
}
