// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Network
import UIKit

/// Serial-queue-isolated socket listener and per-connection decoder state. Image decoding and disk
/// writes run on a dedicated serial `storageQueue` so the receive loop stays responsive.
final class FrameBridgeTransport: @unchecked Sendable {
    enum Event: Sendable {
        case state(String)
        case error(diagnostic: String, message: String)
        case connected
        case started(sessionID: UInt64, readyAt: TimeInterval?)
        case frameStored(sessionID: UInt64, index: Int, thumbnail: UIImage)
        case control(sessionID: UInt64?, text: String)
        case tailTrimmed(sessionID: UInt64, remaining: Int)
        case unexpectedDisconnect(sessionID: UInt64, reason: String)
    }

    private struct SessionEntry {
        let conn: NWConnection
        let decoder: FrameProtocol.Decoder
        var activeSessionID: UInt64?
        var didFinishNormally = false
    }

    private let queue = DispatchQueue(label: "com.postshot.bridge.server", qos: .userInitiated)
    private let storageQueue = DispatchQueue(label: "com.postshot.bridge.storage", qos: .userInitiated)
    private let port: UInt16
    private let clock: @Sendable () -> TimeInterval
    private let boundPortLock = NSLock()
    private var _boundPort: UInt16?
    private var listener: NWListener?
    private var sessions: [ObjectIdentifier: SessionEntry] = [:]
    private var isListeningRequested = false
    private var retryAttempt = 0
    private var retryWorkItem: DispatchWorkItem?
    private var store: CaptureFrameStore?
    private var gateBox: CaptureStartGateBox?
    private var onEvent: (@Sendable (Event) -> Void)?

    private static let retryDelays: [TimeInterval] = [0.25, 0.5, 1.0, 1.5]
    private static let maxConcurrentSessions = 2

    var boundPort: UInt16? { boundPortLock.withLock { _boundPort } }

    static func retryDelay(for error: NWError, attempt: Int) -> TimeInterval? {
        guard case .posix(.EADDRINUSE) = error, attempt >= 0, attempt < retryDelays.count else { return nil }
        return retryDelays[attempt]
    }

    static func isBenignBackgroundListenerError(_ error: NWError) -> Bool {
        switch error {
        case .posix(.ECANCELED), .posix(.ECONNABORTED): return true
        default: return false
        }
    }

    static func isLoopbackEndpoint(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let addr):
            let b = Array(addr.rawValue)
            return b.count == 4 && b[0] == 127
        case .ipv6(let addr):
            let b = Array(addr.rawValue)
            guard b.count == 16 else { return false }
            let isV6Loop = b[0..<15].allSatisfy { $0 == 0 } && b[15] == 1
            let isV4Mapped = b[0..<10].allSatisfy { $0 == 0 } && b[10] == 0xFF && b[11] == 0xFF && b[12] == 127
            return isV6Loop || isV4Mapped
        case .name(let name, _):
            return name == "127.0.0.1" || name == "::1" || name == "localhost"
        @unknown default:
            return false
        }
    }

    init(
        port: UInt16 = FrameBridge.port,
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.port = port
        self.clock = clock
    }

    private func setBoundPort(_ value: UInt16?) {
        boundPortLock.withLock { _boundPort = value }
    }

    deinit {
        retryWorkItem?.cancel()
        listener?.cancel()
        sessions.values.forEach { $0.conn.cancel() }
    }

    func start(store: CaptureFrameStore, gateBox: CaptureStartGateBox, onEvent: @escaping @Sendable (Event) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.cancelRetry()
            self.isListeningRequested = true
            self.store = store
            self.gateBox = gateBox
            self.onEvent = onEvent
            self.startListenerIfNeeded()
        }
    }

    func ensureListening() {
        queue.async { [weak self] in
            guard let self, self.isListeningRequested else { return }
            self.cancelRetry()
            self.startListenerIfNeeded()
        }
    }

    func stop() {
        queue.async {
            self.isListeningRequested = false
            self.cancelRetry()
            self.listener?.cancel()
            self.listener = nil
            self.setBoundPort(nil)
            for id in Array(self.sessions.keys) {
                self.cleanupConnection(id: id, reason: "监听已停止")
            }
        }
    }

    private func cancelRetry() {
        retryWorkItem?.cancel()
        retryWorkItem = nil
        retryAttempt = 0
    }

    func flushStagedFrame(store: CaptureFrameStore, gateBox: CaptureStartGateBox, onEvent: @escaping @Sendable (Event) -> Void) {
        let clock = self.clock
        queue.async {
            let now = clock()
            guard let drained = gateBox.drainStagedFrameIfOpen(at: now) else { return }
            self.enqueueStoreFrame(drained.payload, sessionID: drained.sessionID, timestamp: now, store: store, onEvent: onEvent)
        }
    }

    func trimTail(
        store: CaptureFrameStore, sessionID: UInt64, since cutoffTime: TimeInterval,
        completion: @escaping @Sendable (UInt64, Int) -> Void
    ) {
        storageQueue.async {
            completion(sessionID, store.trimTail(since: cutoffTime, expectedSessionID: sessionID))
        }
    }

    private func startListenerIfNeeded() {
        guard listener == nil, let store, let gateBox, let onEvent else { return }
        do {
            let params = NWParameters.tcp
            params.requiredInterfaceType = .loopback
            // Simulator resets loopback connections before the accept callback with acceptLocalOnly.
            // Both environments still bind to lo0/127.0.0.1 and validate the peer in accept(_:...).
            #if !targetEnvironment(simulator)
            params.acceptLocalOnly = true
            #endif
            params.allowLocalEndpointReuse = true
            let nwPort = NWEndpoint.Port(rawValue: port) ?? .any
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
            let newListener = try NWListener(using: params)
            listener = newListener
            onEvent(.state("启动中…"))
            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                guard let self, let newListener, self.listener === newListener else { return }
                self.handleListenerState(state, listener: newListener, onEvent: onEvent)
            }
            newListener.newConnectionHandler = { [weak self] conn in
                self?.accept(conn, store: store, gateBox: gateBox, onEvent: onEvent)
            }
            newListener.start(queue: queue)
        } catch {
            listener = nil
            onEvent(.error(diagnostic: "无法创建监听：\(error.localizedDescription)", message: "无法创建录制服务"))
        }
    }

    private func handleListenerState(_ state: NWListener.State, listener newListener: NWListener, onEvent: @escaping @Sendable (Event) -> Void) {
        switch state {
        case .ready:
            cancelRetry()
            let actualPort = newListener.port?.rawValue ?? port
            setBoundPort(newListener.port?.rawValue)
            onEvent(.state("监听中 (127.0.0.1:\(actualPort))"))
        case .waiting(let err):
            onEvent(.state("等待网络就绪：\(err.localizedDescription)"))
        case .failed(let err):
            listener = nil
            setBoundPort(nil)
            newListener.cancel()
            handleListenerFailure(err, onEvent: onEvent)
        case .cancelled:
            listener = nil
            setBoundPort(nil)
            onEvent(.state("已停止"))
        default:
            break
        }
    }

    private func handleListenerFailure(_ err: NWError, onEvent: @escaping @Sendable (Event) -> Void) {
        if isListeningRequested, let delay = Self.retryDelay(for: err, attempt: retryAttempt) {
            retryAttempt += 1
            onEvent(.state("端口释放中，正在重试 (\(retryAttempt))…"))
            let work = DispatchWorkItem { [weak self] in
                self?.retryWorkItem = nil
                self?.startListenerIfNeeded()
            }
            retryWorkItem = work
            queue.asyncAfter(deadline: .now() + delay, execute: work)
            return
        }
        if Self.isBenignBackgroundListenerError(err), gateBox?.isBroadcastActive != true {
            onEvent(.state("后台已暂停监听"))
            return
        }
        onEvent(.error(diagnostic: "监听失败：\(err.localizedDescription)", message: "录制监听启动失败"))
    }

    private func accept(_ conn: NWConnection, store: CaptureFrameStore, gateBox: CaptureStartGateBox, onEvent: @escaping @Sendable (Event) -> Void) {
        guard Self.isLoopbackEndpoint(conn.endpoint), sessions.count < Self.maxConcurrentSessions else {
            conn.cancel()
            return
        }
        let id = ObjectIdentifier(conn)
        sessions[id] = SessionEntry(conn: conn, decoder: FrameProtocol.Decoder())
        onEvent(.connected)
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let err): self?.cleanupConnection(id: id, reason: err.localizedDescription)
            case .cancelled: self?.cleanupConnection(id: id, reason: "连接已取消")
            default: break
            }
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
                        self.route(msg, from: id, store: store, gateBox: gateBox, onEvent: onEvent)
                    }
                } catch {
                    let wasActiveSession = (entry.activeSessionID != nil)
                    entry.decoder.reset()
                    self.cleanupConnection(id: id, reason: "协议解码错误")
                    if !wasActiveSession {
                        onEvent(.error(diagnostic: "协议解码错误，连接已重置", message: "数据传输异常，请重试"))
                    }
                    return
                }
            }
            if let error {
                self.cleanupConnection(id: id, reason: error.localizedDescription)
            } else if isComplete {
                self.cleanupConnection(id: id, reason: "EOF")
            } else {
                self.receiveLoop(id: id, store: store, gateBox: gateBox, onEvent: onEvent)
            }
        }
    }

    private func route(_ msg: FrameProtocol.Message, from id: ObjectIdentifier, store: CaptureFrameStore, gateBox: CaptureStartGateBox, onEvent: @escaping @Sendable (Event) -> Void) {
        switch msg.type {
        case .frame:
            guard let sid = sessions[id]?.activeSessionID, sid == gateBox.currentSessionID else { return }
            let now = clock()
            if let accepted = gateBox.receiveFrame(msg.payload, at: now) {
                for payload in accepted.payloads {
                    enqueueStoreFrame(payload, sessionID: accepted.sessionID, timestamp: now, store: store, onEvent: onEvent)
                }
            }
        case .control:
            let text = String(data: msg.payload, encoding: .utf8) ?? ""
            routeControl(text, from: id, store: store, gateBox: gateBox, onEvent: onEvent)
        }
    }

    private func routeControl(_ text: String, from id: ObjectIdentifier, store: CaptureFrameStore, gateBox: CaptureStartGateBox, onEvent: @escaping @Sendable (Event) -> Void) {
        if text == "started" {
            guard !hasOtherActiveSession(excluding: id, gateBox: gateBox) else {
                cleanupConnection(id: id, reason: "已有活跃录制会话")
                return
            }
            let started = gateBox.startBroadcast(at: clock())
            guard store.reset(sessionID: started.sessionID) else {
                _ = gateBox.finishBroadcast(matchingSessionID: started.sessionID)
                return
            }
            sessions[id]?.activeSessionID = started.sessionID
            sessions[id]?.didFinishNormally = false
            onEvent(.started(sessionID: started.sessionID, readyAt: started.readyAt))
            return
        }
        let sid = sessions[id]?.activeSessionID
        if text.hasPrefix("finished") {
            sessions[id]?.didFinishNormally = true
            if let sid {
                _ = gateBox.finishBroadcast(matchingSessionID: sid)
            } else if !hasOtherActiveSession(excluding: id, gateBox: gateBox) {
                gateBox.finishBroadcast()
            }
            storageQueue.async { onEvent(.control(sessionID: sid, text: text)) }
            return
        }
        onEvent(.control(sessionID: sid, text: text))
    }

    private func hasOtherActiveSession(excluding id: ObjectIdentifier, gateBox: CaptureStartGateBox) -> Bool {
        sessions.contains { key, entry in
            key != id && entry.activeSessionID != nil && entry.activeSessionID == gateBox.currentSessionID
        }
    }

    private func enqueueStoreFrame(
        _ payload: Data, sessionID: UInt64, timestamp: TimeInterval,
        store: CaptureFrameStore, onEvent: @escaping @Sendable (Event) -> Void
    ) {
        storageQueue.async {
            do {
                let saved = try store.appendThrowing(payload, timestamp: timestamp, expectedSessionID: sessionID)
                onEvent(.frameStored(sessionID: sessionID, index: saved.index, thumbnail: saved.thumbnail))
            } catch CaptureFrameStore.StoreError.staleSession {
                return
            } catch {
                onEvent(.error(diagnostic: "写盘失败：\(error.localizedDescription)", message: "录制帧保存失败"))
            }
        }
    }

    private func cleanupConnection(id: ObjectIdentifier, reason: String) {
        guard let entry = sessions.removeValue(forKey: id) else { return }
        entry.conn.cancel()
        if let sid = entry.activeSessionID, !entry.didFinishNormally,
           let gateBox, let onEvent, gateBox.finishBroadcast(matchingSessionID: sid) {
            storageQueue.async { onEvent(.unexpectedDisconnect(sessionID: sid, reason: reason)) }
        }
    }
}
