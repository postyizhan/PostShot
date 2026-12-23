// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Network

/// Extension side of the loopback frame bridge: connects to the main app's listener on
/// 127.0.0.1 and streams length-prefixed messages (`FrameProtocol`).
///
/// Uses a serial queue to preserve frame order and caps both in-flight frame count and bytes so
/// TCP backpressure cannot accumulate multi-MB JPEG payloads inside the extension's ~50 MB limit.
/// All mutable state is strictly serialized on the private serial `DispatchQueue` `queue`.
final class FrameBridgeClient: @unchecked Sendable {

    private final class FinishSignal: @unchecked Sendable {
        private let semaphore: DispatchSemaphore
        private let lock = NSLock()
        private var completed = false

        init(semaphore: DispatchSemaphore) {
            self.semaphore = semaphore
        }

        func complete() {
            lock.lock()
            let shouldSignal = !completed
            completed = true
            lock.unlock()
            if shouldSignal {
                semaphore.signal()
            }
        }
    }

    private let queue = DispatchQueue(label: "com.postshot.bridge.client", qos: .userInitiated)
    private let port: UInt16
    private let maxInFlightFrames = 3
    private let maxInFlightBytes = 8 * 1024 * 1024
    private let maxReconnectAttempts = 5
    private var connection: NWConnection?
    private var inFlightFrames = 0
    private var inFlightBytes = 0
    private var isActive = false
    private var isHealthy = false
    private var reconnectAttempts = 0
    private var nextReconnectTime: TimeInterval = 0

    init(port: UInt16 = FrameBridge.port) {
        self.port = port
    }

    deinit {
        connection?.cancel()
    }

    /// Number of additional frames the client can accept right now without exceeding backpressure caps.
    var availableSlots: Int {
        queue.sync {
            guard isActive else { return 0 }
            if connection == nil {
                return canReconnectNowLocked() ? 1 : 0
            }
            guard isHealthy, inFlightBytes < maxInFlightBytes else { return 0 }
            return max(0, maxInFlightFrames - inFlightFrames)
        }
    }

    var canAcceptFrame: Bool {
        availableSlots > 0
    }

    func connect() {
        queue.sync {
            isActive = true
            reconnectAttempts = 0
            nextReconnectTime = 0
            startConnectionLocked()
        }
    }

    /// Sends one quality-0.95 JPEG keyframe using batched header + payload sends to avoid copying
    /// multi-MB image data. Returns `true` when queued.
    @discardableResult
    func sendFrame(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= Int(FrameProtocol.maxPayloadSize) else { return false }
        let header = makeFrameHeader(payloadLength: data.count)
        let payloadBytes = data.count
        return queue.sync {
            guard isActive else { return false }
            if connection == nil, canReconnectNowLocked() {
                startConnectionLocked()
            }
            guard let conn = connection, isHealthy else { return false }
            let withinByteBudget = (inFlightFrames == 0) || (inFlightBytes + payloadBytes <= maxInFlightBytes)
            guard inFlightFrames < maxInFlightFrames, withinByteBudget else { return false }
            inFlightFrames += 1
            inFlightBytes += payloadBytes
            conn.batch {
                conn.send(content: header, completion: .contentProcessed { _ in })
                conn.send(content: data, completion: .contentProcessed { [weak self] _ in
                    guard let self, self.connection === conn else { return }
                    self.inFlightFrames = max(0, self.inFlightFrames - 1)
                    self.inFlightBytes = max(0, self.inFlightBytes - payloadBytes)
                })
            }
            return true
        }
    }

    /// Sends a control text line (e.g. `"started"`), framed by `FrameProtocol`.
    func sendControl(_ text: String) {
        let packet = FrameProtocol.encodeControl(text)
        queue.async { [weak self] in
            guard let self, self.isActive, let conn = self.connection, self.isHealthy else { return }
            conn.send(content: packet, completion: .contentProcessed { _ in })
        }
    }

    /// Sends the final control message with `isComplete: true`, waits for peer EOF (bounded by
    /// 1500 ms), then cancels the connection.
    func finish(keptCount: Int) {
        let packet = FrameProtocol.encodeControl("finished \(keptCount)")
        let done = DispatchSemaphore(value: 0)
        let signal = FinishSignal(semaphore: done)
        queue.async { [weak self] in
            self?.sendFinishLocked(packet: packet, signal: signal)
        }
        _ = done.wait(timeout: .now() + .milliseconds(1500))
        queue.sync {
            isActive = false
            connection?.cancel()
            resetConnectionStateLocked()
        }
    }

    private func sendFinishLocked(packet: Data, signal: FinishSignal) {
        isActive = false
        guard let conn = connection, isHealthy else {
            connection?.cancel()
            resetConnectionStateLocked()
            signal.complete()
            return
        }
        conn.send(content: packet, isComplete: true, completion: .contentProcessed { [weak self] error in
            guard let self, self.connection === conn, error == nil else {
                signal.complete()
                return
            }
            self.waitForPeerEOF(on: conn, signal: signal)
        })
    }

    private func waitForPeerEOF(on conn: NWConnection, signal: FinishSignal) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, isComplete, error in
            guard let self, self.connection === conn else {
                signal.complete()
                return
            }
            if isComplete || error != nil {
                signal.complete()
                return
            }
            self.waitForPeerEOF(on: conn, signal: signal)
        }
    }

    private func startConnectionLocked() {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        connection?.cancel()
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        let conn = NWConnection(
            host: NWEndpoint.Host(FrameBridge.host),
            port: nwPort,
            using: params
        )
        inFlightFrames = 0
        inFlightBytes = 0
        isHealthy = true
        connection = conn
        conn.stateUpdateHandler = { [weak self] state in
            self?.handleStateUpdate(state, for: conn)
        }
        conn.start(queue: queue)
    }

    private func handleStateUpdate(_ state: NWConnection.State, for conn: NWConnection) {
        guard connection === conn else { return }
        switch state {
        case .ready:
            isHealthy = true
            reconnectAttempts = 0
            nextReconnectTime = 0
        case .waiting:
            isHealthy = false
        case .failed:
            conn.cancel()
            resetConnectionStateLocked()
            scheduleReconnectBackoffLocked()
        case .cancelled:
            resetConnectionStateLocked()
        default:
            break
        }
    }

    private func resetConnectionStateLocked() {
        connection = nil
        isHealthy = false
        inFlightFrames = 0
        inFlightBytes = 0
    }

    private func scheduleReconnectBackoffLocked() {
        guard isActive else { return }
        reconnectAttempts += 1
        guard reconnectAttempts <= maxReconnectAttempts else {
            nextReconnectTime = .infinity
            return
        }
        let delay = min(0.15 * pow(2.0, Double(reconnectAttempts - 1)), 2.0)
        nextReconnectTime = Self.monotonicNow() + delay
    }

    private func canReconnectNowLocked() -> Bool {
        guard isActive, reconnectAttempts <= maxReconnectAttempts else { return false }
        return Self.monotonicNow() >= nextReconnectTime
    }

    private func makeFrameHeader(payloadLength: Int) -> Data {
        var header = Data(capacity: FrameProtocol.headerSize)
        header.append(FrameProtocol.MessageType.frame.rawValue)
        var lengthBE = UInt32(payloadLength).bigEndian
        withUnsafeBytes(of: &lengthBE) { header.append(contentsOf: $0) }
        return header
    }

    private static func monotonicNow() -> TimeInterval {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    }
}
