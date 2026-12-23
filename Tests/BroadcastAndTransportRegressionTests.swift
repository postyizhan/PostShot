// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreVideo
import Foundation
import ImageIO
import Network
import Testing
@testable import PostShot

@Suite(.serialized)
struct BroadcastAndTransportRegressionTests {
    @Test func monotonicClockRecoversFromInvalidAndReversedTime() {
        var tail = BroadcastTailCoordinator()
        #expect(tail.monotonicSeconds(rawSeconds: 5) == 5)
        #expect(tail.monotonicSeconds(rawSeconds: 2) == 5)
        for invalid: Double? in [nil, .nan, .infinity] {
            let previous = tail.lastTimestamp ?? 0
            let next = tail.monotonicSeconds(rawSeconds: invalid)
            #expect(next == previous + 1.0 / 60)
        }
        tail.reset()
        #expect(tail.lastTimestamp == nil)
    }

    @Test(arguments: [true, false])
    func flushAtSettledOrPausedBoundary(settled: Bool) throws {
        var tail = BroadcastTailCoordinator()
        let selector = FrameSelector.Engine(config: .denseBroadcast)
        tail.storePendingTail(data: Data([7]), signature: [0], at: 0)
        let current: [Float] = settled ? [0] : [1]
        let threshold = settled ? 0.10 : 0.22
        let early = tail.evaluateFrame(signature: current, rawSeconds: threshold.nextDown,
                                       availableSlots: 1, selector: selector)
        #expect(early?.tailToFlush == nil)
        let result = tail.evaluateFrame(signature: current, rawSeconds: threshold,
                                                   availableSlots: 1, selector: selector)
        let plan = try #require(result)
        let candidate = try #require(plan.tailToFlush)
        #expect(!plan.shouldEncodeCurrent)
        let sent = tail.completeTailFlush(candidate, sent: false, selector: selector)
        #expect(!sent)
        #expect(selector.keptCount == 0)
        let finished = tail.finish(selector: selector)
        #expect(finished.finalTail?.data == Data([7]))
        #expect(finished.keptCount == 1)
        #expect(tail.finish(selector: selector).finalTail == nil)
    }

    @Test func denseCaptureEnforcesFrameLimitEvenAtFinish() {
        let config = FrameSelector.Config.denseBroadcast
        #expect(config.maxFrames == 240)
        #expect(config.minInterval == 0.09)
        #expect(config.minScrollFraction == 0.08)
        let selector = FrameSelector.Engine(config: config)
        #expect(!selector.recordForcedKeep(signature: [0], at: .nan))
        #expect(!selector.recordForcedKeep(signature: [0], at: .infinity))
        for i in 0..<240 {
            #expect(selector.recordForcedKeep(signature: [0], at: Double(i)))
        }
        var tail = BroadcastTailCoordinator()
        tail.storePendingTail(data: Data([1]), signature: [1], at: 241)
        #expect(tail.finish(selector: selector).finalTail == nil)
        #expect(selector.keptCount == 240)
    }

    @Test(arguments: [0, -1])
    func disabledSelectorNeverAcceptsFirstFrame(limit: Int) {
        var config = FrameSelector.Config.denseBroadcast
        config.maxFrames = limit
        let selector = FrameSelector.Engine(config: config)
        #expect(selector.consider([0], at: 1) == .skipCapped)
        #expect(!selector.recordForcedKeep(signature: [0], at: 1))
        #expect(selector.state == nil)
    }

    // A black top half and white bottom half make 180° rotations visible even at identical dimensions.
    private func twoToneBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &result)
        try #require(status == kCVReturnSuccess)
        let buffer = try #require(result)
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let address = try #require(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            let row = address.advanced(by: y * stride).assumingMemoryBound(to: UInt32.self)
            row.initialize(repeating: y < height / 2 ? 0xff000000 : 0xffffffff, count: width)
        }
        return buffer
    }

    @Test(arguments: [UInt32(1), 3, 6, 8])
    func jpegAndSignatureHonorCaptureOrientation(raw: UInt32) throws {
        let orientation = BroadcastFrameEncoder.orientation(from: raw)
        #expect(orientation.rawValue == raw)
        let width = raw == 1 ? 2064 : 128
        let height = raw == 1 ? 2752 : 256
        let buffer = try twoToneBuffer(width: width, height: height)
        let signature = try #require(BroadcastFrameEncoder.signature(from: buffer, orientation: orientation))
        try #require(signature.count == 64 * 64)
        #expect(signature.allSatisfy { (0...1).contains($0) })
        let jpeg = try #require(BroadcastFrameEncoder.encodedFrame(from: buffer, orientation: orientation))
        #expect(jpeg.starts(with: [0xff, 0xd8]))
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let sideways = raw == 6 || raw == 8
        #expect(image.width == (sideways ? height : width))
        #expect(image.height == (sideways ? width : height))
        let topLeft = SyntheticImageFixtures.pixelRGBA(image, x: 10, y: 10)
        #expect((topLeft.r > 128) == (raw == 3 || raw == 6))
        #expect(abs(signature[8 * 64 + 8] - signature[55 * 64 + 55]) > 0.8)
        #expect(BroadcastFrameEncoder.encodedFrame(from: buffer, quality: .nan) == nil)
        #expect(BroadcastFrameEncoder.orientation(from: 99) == .up)
    }

    @Test func fragmentedControlAndResetPreserveUTF8() throws {
        let text = String(repeating: "a", count: 4095) + "图"
        #expect(FrameProtocol.encodeControlIfValid(text) == nil)
        #expect(FrameProtocol.encodeIfValid(type: .control, payload: Data(count: 4096)) != nil)
        #expect(FrameProtocol.encodeIfValid(type: .control, payload: Data(count: 4097)) == nil)
        let encoded = FrameProtocol.encodeControl(text)
        let decoder = FrameProtocol.Decoder()
        #expect(try decoder.push(encoded.prefix(2)).isEmpty)
        #expect(try decoder.push(encoded.subdata(in: 2..<5)).isEmpty)
        #expect(try decoder.push(encoded.subdata(in: 5..<17)).isEmpty)
        let messages = try decoder.push(encoded.dropFirst(17))
        #expect(messages == [.init(type: .control, payload: Data(text.utf8.prefix(4095)))])
        _ = try decoder.push(encoded.prefix(3))
        decoder.reset()
        #expect(try decoder.push(FrameProtocol.encodeControl("ok")).first?.payload == Data("ok".utf8))
    }

    @Test(arguments: ["127.0.0.1", "::1", "192.168.1.50"])
    func loopbackOnly(host: String) {
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: 1234)
        #expect(FrameBridgeTransport.isLoopbackEndpoint(endpoint) == (host != "192.168.1.50"))
    }
}

extension BroadcastAndTransportRegressionTests {
    /// Keep the TCP round trip local to this test, with a bounded wait even if no event arrives.
    private final class Bridge {
        let server = FrameBridgeTransport(port: 0)
        let store = CaptureFrameStore()
        let gate = CaptureStartGateBox(waitForAppSwitch: false, extraDelaySeconds: 0, isHostForeground: false)
        private let events = AsyncStream<FrameBridgeTransport.Event>.makeStream()
        private var iterator: AsyncStream<FrameBridgeTransport.Event>.Iterator
        private let timeout: Task<Void, Never>
        private var clients: [NWConnection] = []

        init() {
            iterator = events.stream.makeAsyncIterator()
            let sink = events.continuation
            timeout = Task {
                try? await Task.sleep(for: .seconds(8))
                sink.finish()
            }
            server.start(store: store, gateBox: gate) { sink.yield($0) }
        }

        func stop() {
            timeout.cancel()
            clients.forEach { $0.cancel() }
            server.stop()
            events.continuation.finish()
        }

        func next() async throws -> FrameBridgeTransport.Event {
            while let event = await iterator.next() {
                switch event {
                case .state, .connected: continue
                default: return event
                }
            }
            throw Failure.timeout
        }

        func connect() async throws -> NWConnection {
            while server.boundPort == nil {
                guard let event = await iterator.next() else { throw Failure.timeout }
                if case .error = event { throw Failure.listener }
            }
            let raw = try #require(server.boundPort)
            try #require(raw != 0)
            let port = try #require(NWEndpoint.Port(rawValue: raw))
            let params = NWParameters.tcp
            params.requiredInterfaceType = .loopback
            let client = NWConnection(host: .ipv4(.loopback), port: port, using: params)
            clients.append(client)
            client.start(queue: .global())
            return client
        }

        func send(_ data: Data, to client: NWConnection) {
            client.send(content: data, completion: .contentProcessed { error in
                if let error { Issue.record("Loopback send failed: \(error)") }
            })
        }

        enum Failure: Error { case timeout, listener }
    }

    @Test func fragmentedFrameStoredBeforeFinish() async throws {
        let bridge = Bridge()
        defer { bridge.stop() }
        let client = try await bridge.connect()
        let buffer = try twoToneBuffer(width: 64, height: 128)
        let jpeg = try #require(BroadcastFrameEncoder.encodedFrame(from: buffer))
        let frame = FrameProtocol.encode(type: .frame, payload: jpeg)
        bridge.send(FrameProtocol.encodeControl("started") + frame.prefix(2), to: client)
        guard case .started(let id, _) = try await bridge.next() else {
            Issue.record("Missing start event")
            return
        }
        bridge.send(frame.subdata(in: 2..<32), to: client)
        bridge.send(frame.dropFirst(32) + FrameProtocol.encodeControl("finished 1"), to: client)
        guard case .frameStored(let savedID, let index, _) = try await bridge.next(),
              case .control(let finishedID, let message) = try await bridge.next() else {
            Issue.record("Expected stored frame before completion")
            return
        }
        #expect(savedID == id && finishedID == id)
        #expect(message == "finished 1")
        #expect(index == 0 && bridge.store.count == 1)
        #expect(bridge.store.loadCGImage(at: 0)?.height == 128)
        #expect(!bridge.gate.isBroadcastActive)
    }

    @Test(arguments: [true, false])
    func interruptedStreamEndsSession(oversizedControl: Bool) async throws {
        let bridge = Bridge()
        defer { bridge.stop() }
        let client = try await bridge.connect()
        bridge.send(FrameProtocol.encodeControl("started"), to: client)
        guard case .started(let id, _) = try await bridge.next() else {
            Issue.record("Missing start event")
            return
        }
        if oversizedControl {
            let header = FrameProtocol.encode(type: .control, payload: Data(count: 4097)).prefix(5)
            bridge.send(header, to: client)
        } else {
            client.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
        }
        guard case .unexpectedDisconnect(let session, let reason) = try await bridge.next() else {
            Issue.record("Missing disconnect event")
            return
        }
        #expect(session == id)
        #expect(reason == (oversizedControl ? "协议解码错误" : "EOF"))
        #expect(!bridge.gate.isBroadcastActive)
        #expect(bridge.store.count == 0)
    }

    @Test func secondClientCannotReplaceActiveSession() async throws {
        let bridge = Bridge()
        defer { bridge.stop() }
        let first = try await bridge.connect()
        bridge.send(FrameProtocol.encodeControl("started"), to: first)
        guard case .started(let id, _) = try await bridge.next() else {
            Issue.record("Missing start event")
            return
        }
        let second = try await bridge.connect()
        let (closed, sink) = AsyncStream<Bool>.makeStream()
        let deadline = Task {
            try? await Task.sleep(for: .seconds(5))
            sink.finish()
        }
        defer { deadline.cancel() }
        bridge.send(FrameProtocol.encodeControl("started"), to: second)
        second.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, done, error in
            sink.yield(done || error != nil)
            sink.finish()
        }
        let rejected = await closed.first { _ in true }
        try #require(rejected == true)
        #expect(bridge.gate.currentSessionID == id)
        #expect(bridge.gate.isBroadcastActive)
        bridge.send(FrameProtocol.encodeControl("finished 0"), to: first)
        guard case .control(let session, "finished 0") = try await bridge.next() else {
            Issue.record("Original client lost ownership")
            return
        }
        #expect(session == id)
    }
}
