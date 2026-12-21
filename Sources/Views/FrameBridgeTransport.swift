// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Network
import UIKit

/// Serial-queue-isolated socket listener and per-connection decoder state so `NWConnection`
/// never crosses `@MainActor` boundaries on iOS 16.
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
    private let clock: @Sendable () -> TimeInterval
    private var listener: NWListener?
    private var sessions: [ObjectIdentifier: SessionEntry] = [:]
    private var isListeningRequested = false
    private var store: CaptureFrameStore?
    private var gateBox: CaptureStartGateBox?
    private var onEvent: (@Sendable (Event) -> Void)?

    init(clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    deinit {
        listener?.cancel()
        sessions.values.forEach { $0.conn.cancel() }
    }

    func start(
        store: CaptureFrameStore,
        gateBox: CaptureStartGateBox,
        onEvent: @escaping @Sendable (Event) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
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
            self.startListenerIfNeeded()
        }
    }

    func stop() {
        queue.async {
            self.isListeningRequested = false
            self.listener?.cancel()
            self.listener = nil
            let activeIDs = Array(self.sessions.keys)
            for id in activeIDs {
                self.cleanupConnection(id: id, reason: "监听已停止")
            }
        }
    }

    func flushStagedFrame(
        store: CaptureFrameStore,
        gateBox: CaptureStartGateBox,
        onEvent: @escaping @Sendable (Event) -> Void
    ) {
        let clock = self.clock
        queue.async {
            let now = clock()
            guard let drained = gateBox.drainStagedFrameIfOpen(at: now),
                  let saved = store.append(drained.payload, timestamp: now) else { return }
            onEvent(.frameStored(sessionID: drained.sessionID, index: saved.index, thumbnail: saved.thumbnail))
        }
    }

    func trimTail(
        store: CaptureFrameStore,
        sessionID: UInt64,
        since cutoffTime: TimeInterval,
        completion: @escaping @Sendable (UInt64, Int) -> Void
    ) {
        queue.async {
            let remaining = store.trimTail(since: cutoffTime)
            completion(sessionID, remaining)
        }
    }

    private func startListenerIfNeeded() {
        guard listener == nil,
              let store,
              let gateBox,
              let onEvent else { return }
        do {
            let params = NWParameters.tcp
            params.acceptLocalOnly = true
            let newListener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: FrameBridge.port)!)
            self.listener = newListener
            onEvent(.state("启动中…"))
            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                guard let self, let newListener, self.listener === newListener else { return }
                switch state {
                case .ready:
                    onEvent(.state("监听中 (127.0.0.1:\(FrameBridge.port))"))
                case .waiting(let err):
                    onEvent(.state("等待网络就绪：\(err.localizedDescription)"))
                case .failed(let err):
                    self.listener = nil
                    newListener.cancel()
                    onEvent(.error(diagnostic: "监听失败：\(err.localizedDescription)", message: "录制监听启动失败"))
                case .cancelled:
                    self.listener = nil
                    onEvent(.state("已停止"))
                default:
                    break
                }
            }
            newListener.newConnectionHandler = { [weak self] conn in
                self?.accept(conn, store: store, gateBox: gateBox, onEvent: onEvent)
            }
            newListener.start(queue: queue)
        } catch {
            self.listener = nil
            onEvent(.error(diagnostic: "无法创建监听：\(error.localizedDescription)", message: "无法创建录制服务"))
        }
    }

    private func accept(
        _ conn: NWConnection,
        store: CaptureFrameStore,
        gateBox: CaptureStartGateBox,
        onEvent: @escaping @Sendable (Event) -> Void
    ) {
        let id = ObjectIdentifier(conn)
        sessions[id] = SessionEntry(conn: conn, decoder: FrameProtocol.Decoder())
        onEvent(.connected)
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let err):
                self?.cleanupConnection(id: id, reason: err.localizedDescription)
            case .cancelled:
                self?.cleanupConnection(id: id, reason: "连接已取消")
            default:
                break
            }
        }
        conn.start(queue: queue)
        receiveLoop(id: id, store: store, gateBox: gateBox, onEvent: onEvent)
    }

    private func receiveLoop(
        id: ObjectIdentifier,
        store: CaptureFrameStore,
        gateBox: CaptureStartGateBox,
        onEvent: @escaping @Sendable (Event) -> Void
    ) {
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

    private func route(
        _ msg: FrameProtocol.Message,
        from id: ObjectIdentifier,
        store: CaptureFrameStore,
        gateBox: CaptureStartGateBox,
        onEvent: @escaping @Sendable (Event) -> Void
    ) {
        switch msg.type {
        case .frame:
            guard let sid = sessions[id]?.activeSessionID, sid == gateBox.currentSessionID else { return }
            let now = clock()
            if let accepted = gateBox.receiveFrame(msg.payload, at: now) {
                for payload in accepted.payloads {
                    if let saved = store.append(payload, timestamp: now) {
                        onEvent(.frameStored(sessionID: accepted.sessionID, index: saved.index, thumbnail: saved.thumbnail))
                    }
                }
            }
        case .control:
            let text = String(data: msg.payload, encoding: .utf8) ?? ""
            if text == "started" {
                store.reset()
                let started = gateBox.startBroadcast(at: clock())
                sessions[id]?.activeSessionID = started.sessionID
                sessions[id]?.didFinishNormally = false
                onEvent(.started(sessionID: started.sessionID, readyAt: started.readyAt))
            } else {
                let sid = sessions[id]?.activeSessionID
                if text.hasPrefix("finished") {
                    sessions[id]?.didFinishNormally = true
                    if let sid {
                        _ = gateBox.finishBroadcast(matchingSessionID: sid)
                    } else {
                        gateBox.finishBroadcast()
                    }
                }
                onEvent(.control(sessionID: sid, text: text))
            }
        }
    }

    private func cleanupConnection(id: ObjectIdentifier, reason: String) {
        guard let entry = sessions.removeValue(forKey: id) else { return }
        entry.conn.cancel()
        if let sid = entry.activeSessionID,
           !entry.didFinishNormally,
           let gateBox,
           gateBox.finishBroadcast(matchingSessionID: sid) {
            onEvent?(.unexpectedDisconnect(sessionID: sid, reason: reason))
        }
    }
}
