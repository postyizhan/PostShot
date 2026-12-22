// SPDX-License-Identifier: AGPL-3.0-or-later
import Network
import UIKit
import XCTest
@testable import PostShot

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval

    init(_ initial: TimeInterval = 10.0) {
        self.value = initial
    }

    var now: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func advance(by delta: TimeInterval) {
        lock.lock()
        value += delta
        lock.unlock()
    }
}

/// Deterministic regression tests for `FrameBridgeServer` background-switch countdown recursion,
/// unexpected disconnect handling, and `KeepAlivePolicy` transitions.
final class FrameBridgeAndKeepAliveTests: XCTestCase {

    @MainActor
    func testMarkBroadcastStartingClearedByStartedEvent() {
        let suite = makeDefaults()
        defer { removeDefaults(suite) }
        let clock = TestClock(10.0)
        let server = FrameBridgeServer(
            defaults: suite.defaults, isHostForeground: true, clock: { clock.now }
        )
        defer { server.stop() }

        server.markBroadcastStarting(timeout: 15)
        XCTAssertEqual(server.capturePhase, .starting)
        server.handleEvent(.connected)
        XCTAssertEqual(server.capturePhase, .starting)

        let started = server.gateBox.startBroadcast(at: clock.now)
        server.handleEvent(.started(sessionID: started.sessionID, readyAt: started.readyAt))
        XCTAssertEqual(server.capturePhase, .waitingForSwitch)

        server.cancelStartingIfPending()
        XCTAssertEqual(server.capturePhase, .waitingForSwitch)
    }

    @MainActor
    func testCancelStartingRestoresPreviousReadyOrFinishedPhase() {
        let suite = makeDefaults()
        defer { removeDefaults(suite) }
        let clock = TestClock(20.0)
        let server = FrameBridgeServer(
            defaults: suite.defaults, isHostForeground: false, clock: { clock.now }
        )
        defer { server.stop() }

        server.markBroadcastStarting(timeout: 15)
        XCTAssertEqual(server.capturePhase, .starting)
        server.cancelStartingIfPending()
        XCTAssertEqual(server.capturePhase, .ready)

        let started = server.gateBox.startBroadcast(at: clock.now)
        server.handleEvent(.started(sessionID: started.sessionID, readyAt: started.readyAt))
        XCTAssertTrue(server.gateBox.finishBroadcast(matchingSessionID: started.sessionID))
        server.handleEvent(.control(sessionID: started.sessionID, text: "finished 0"))
        XCTAssertEqual(server.capturePhase, .finished)

        server.markBroadcastStarting(timeout: 15)
        XCTAssertEqual(server.capturePhase, .starting)
        server.cancelStartingIfPending()
        XCTAssertEqual(server.capturePhase, .finished)
    }

    @MainActor
    func testForegroundStartThenBackgroundSwitchZeroDelayDoesNotCrashAndOpensRecording() {
        let suite = makeDefaults()
        defer { removeDefaults(suite) }
        let clock = TestClock(10.0)
        let server = FrameBridgeServer(
            defaults: suite.defaults, isHostForeground: true, clock: { clock.now }
        )
        defer { server.stop() }
        server.waitForAppSwitch = true
        server.extraDelaySeconds = 0

        var readyCueCount = 0
        var activityEvents: [Bool] = []
        server.onBroadcastReady = { readyCueCount += 1 }
        server.onBroadcastActivityChanged = { activityEvents.append($0) }

        let started = server.gateBox.startBroadcast(at: clock.now)
        server.handleEvent(.started(sessionID: started.sessionID, readyAt: started.readyAt))
        XCTAssertEqual(server.capturePhase, .waitingForSwitch)
        XCTAssertEqual(activityEvents, [true])
        XCTAssertEqual(readyCueCount, 0)

        // Previously triggered synchronous infinite recursion between scheduleReadyTimer & syncStatusFromGate.
        server.handleForegroundChange(false)
        XCTAssertEqual(server.capturePhase, .countingDown(seconds: 1))
        XCTAssertEqual(readyCueCount, 0)

        // Advance past the 0.35s app-switch settle window.
        clock.advance(by: 0.36)
        server.syncStatusFromGate()
        XCTAssertEqual(server.capturePhase, .recording)
        XCTAssertEqual(readyCueCount, 1)

        // Returning to PostShot pauses capture; leaving again resumes without re-firing the cue.
        server.handleForegroundChange(true)
        XCTAssertEqual(server.capturePhase, .pausedInForeground)
        server.handleForegroundChange(false)
        XCTAssertEqual(server.capturePhase, .recording)
        XCTAssertEqual(readyCueCount, 1)
    }

    @MainActor
    func testBackgroundSwitchWithExtraDelayCountsDownAndOpens() {
        let suite = makeDefaults()
        defer { removeDefaults(suite) }
        let clock = TestClock(100.0)
        let server = FrameBridgeServer(
            defaults: suite.defaults, isHostForeground: true, clock: { clock.now }
        )
        defer { server.stop() }
        server.waitForAppSwitch = true
        server.extraDelaySeconds = 3

        var readyCueCount = 0
        server.onBroadcastReady = { readyCueCount += 1 }

        let started = server.gateBox.startBroadcast(at: clock.now)
        server.handleEvent(.started(sessionID: started.sessionID, readyAt: started.readyAt))
        server.handleForegroundChange(false)
        XCTAssertEqual(server.capturePhase, .countingDown(seconds: 3))

        clock.advance(by: 1.5)
        server.syncStatusFromGate()
        XCTAssertEqual(server.capturePhase, .countingDown(seconds: 2))
        XCTAssertEqual(readyCueCount, 0)

        clock.advance(by: 1.6)
        server.syncStatusFromGate()
        XCTAssertEqual(server.capturePhase, .recording)
        XCTAssertEqual(readyCueCount, 1)
    }

    @MainActor
    func testUnexpectedDisconnectAlwaysTransitionsToErrorAndEndsActivity() {
        let suite = makeDefaults()
        defer { removeDefaults(suite) }
        let clock = TestClock(50.0)
        let server = FrameBridgeServer(
            defaults: suite.defaults, isHostForeground: false, clock: { clock.now }
        )
        defer { server.stop() }
        server.waitForAppSwitch = true
        server.extraDelaySeconds = 0

        var activityEvents: [Bool] = []
        server.onBroadcastActivityChanged = { activityEvents.append($0) }

        let started = server.gateBox.startBroadcast(at: clock.now)
        server.handleEvent(.started(sessionID: started.sessionID, readyAt: started.readyAt))
        let pngData = makeDummyPNGData()
        let saved0 = server.frameStore.append(pngData, timestamp: clock.now)!
        let saved1 = server.frameStore.append(pngData, timestamp: clock.now + 0.1)!
        server.handleEvent(.frameStored(sessionID: started.sessionID, index: saved0.index, thumbnail: saved0.thumbnail))
        server.handleEvent(.frameStored(sessionID: started.sessionID, index: saved1.index, thumbnail: saved1.thumbnail))
        XCTAssertEqual(server.frameCount, 2)
        XCTAssertTrue(server.isBroadcastActive)

        XCTAssertTrue(server.gateBox.finishBroadcast(matchingSessionID: started.sessionID))
        server.handleEvent(.unexpectedDisconnect(sessionID: started.sessionID, reason: "EOF"))

        XCTAssertEqual(server.capturePhase, .error("录屏连接意外中断，请重置后重试"))
        XCTAssertFalse(server.isBroadcastActive)
        XCTAssertFalse(server.isFinished)
        XCTAssertEqual(activityEvents, [true, false])
        XCTAssertTrue(server.diagnosticStatus.contains("EOF"))

        server.reset()
        XCTAssertEqual(server.capturePhase, .ready)
        XCTAssertEqual(server.frameCount, 0)
        XCTAssertEqual(activityEvents, [true, false, false])
    }

    @MainActor
    func testStaleUnexpectedDisconnectDoesNotInterruptNewerSession() {
        let suite = makeDefaults()
        defer { removeDefaults(suite) }
        let clock = TestClock(20.0)
        let server = FrameBridgeServer(
            defaults: suite.defaults, isHostForeground: false, clock: { clock.now }
        )
        defer { server.stop() }
        server.waitForAppSwitch = true
        server.extraDelaySeconds = 0

        let first = server.gateBox.startBroadcast(at: clock.now)
        server.handleEvent(.started(sessionID: first.sessionID, readyAt: first.readyAt))
        clock.advance(by: 1.0)
        let second = server.gateBox.startBroadcast(at: clock.now)
        server.handleEvent(.started(sessionID: second.sessionID, readyAt: second.readyAt))
        XCTAssertEqual(server.capturePhase, .recording)

        server.handleEvent(.unexpectedDisconnect(sessionID: first.sessionID, reason: "stale"))
        XCTAssertEqual(server.capturePhase, .recording)
        XCTAssertTrue(server.isBroadcastActive)
    }

    @MainActor
    func testStaleControlFinishedIgnoredAfterResetAndNewSession() {
        let suite = makeDefaults()
        defer { removeDefaults(suite) }
        let clock = TestClock(30.0)
        let server = FrameBridgeServer(
            defaults: suite.defaults, isHostForeground: false, clock: { clock.now }
        )
        defer { server.stop() }
        var finishedCalls = 0
        server.onBroadcastFinished = { finishedCalls += 1 }
        let pngData = makeDummyPNGData()

        // Session 1 collects 2 frames, then resets.
        let first = server.gateBox.startBroadcast(at: clock.now)
        server.handleEvent(.started(sessionID: first.sessionID, readyAt: first.readyAt))
        appendFrame(pngData, sessionID: first.sessionID, to: server, at: clock.now)
        appendFrame(pngData, sessionID: first.sessionID, to: server, at: clock.now + 0.1)
        server.reset()
        XCTAssertEqual(server.capturePhase, .ready)
        XCTAssertEqual(server.recordingSessionToken, 0)

        // Stale finished control from session 1 after reset must be ignored.
        server.handleEvent(.control(sessionID: first.sessionID, text: "finished 2"))
        XCTAssertEqual(server.capturePhase, .ready)
        XCTAssertFalse(server.isFinished)
        XCTAssertEqual(server.recordingSessionToken, 0)
        XCTAssertEqual(finishedCalls, 0)

        // Session 2 starts and collects 2 frames; stale session 1 & nil controls are ignored.
        clock.advance(by: 1.0)
        let second = server.gateBox.startBroadcast(at: clock.now)
        server.handleEvent(.started(sessionID: second.sessionID, readyAt: second.readyAt))
        appendFrame(pngData, sessionID: second.sessionID, to: server, at: clock.now + 0.1)
        appendFrame(pngData, sessionID: second.sessionID, to: server, at: clock.now + 0.2)
        server.handleEvent(.control(sessionID: first.sessionID, text: "finished 2"))
        server.handleEvent(.control(sessionID: nil, text: "finished 2"))
        XCTAssertEqual(server.capturePhase, .recording)
        XCTAssertFalse(server.isFinished)
        XCTAssertEqual(server.recordingSessionToken, 0)

        // Matching session 2 finished control finishes normally and bumps token.
        server.handleEvent(.control(sessionID: second.sessionID, text: "finished 2"))
        XCTAssertEqual(server.capturePhase, .finished)
        XCTAssertTrue(server.isFinished)
        XCTAssertEqual(server.recordingSessionToken, 1)
        XCTAssertEqual(finishedCalls, 1)
    }

    func testFrameStoreResetClearsEntriesAndNextAppendStartsAtZero() {
        let store = CaptureFrameStore()
        defer { store.reset() }
        let pngData = makeDummyPNGData()

        let first = store.append(pngData, timestamp: 1.0)
        let second = store.append(pngData, timestamp: 2.0)
        XCTAssertEqual(first?.index, 0)
        XCTAssertEqual(second?.index, 1)
        XCTAssertEqual(store.count, 2)

        store.reset()
        XCTAssertEqual(store.count, 0)
        XCTAssertNil(store.loadCGImage(at: 0))

        let restarted = store.append(pngData, timestamp: 3.0)
        XCTAssertEqual(restarted?.index, 0)
        XCTAssertEqual(store.count, 1)
        XCTAssertNotNil(store.loadCGImage(at: 0))
    }

    @MainActor
    func testCaptureSessionLoaderSupersedesOldTokenAndDiscardResets() {
        let store1 = CaptureFrameStore()
        let store2 = CaptureFrameStore()
        defer { store1.reset(); store2.reset() }
        let colors: [UIColor] = [.systemRed, .systemGreen, .systemBlue]
        for t in 0..<2 { XCTAssertNotNil(store1.append(makeDummyPNGData(color: colors[t]), timestamp: TimeInterval(t))) }
        for t in 0..<3 { XCTAssertNotNil(store2.append(makeDummyPNGData(color: colors[t]), timestamp: TimeInterval(t))) }

        let loader = CaptureSessionLoader()
        defer { loader.discard() }
        var token1Ready = 0
        var token2Ready = 0
        let exp = expectation(description: "token 2 prepared")

        loader.prepare(store: store1, token: 1) { token1Ready += 1 }
        loader.prepare(store: store2, token: 2) {
            token2Ready += 1
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)

        XCTAssertEqual(token1Ready, 0)
        XCTAssertEqual(token2Ready, 1)
        XCTAssertFalse(loader.isProcessing)
        XCTAssertEqual(loader.preparedModel?.images.count, 3)

        // Calling again with the same prepared token returns cached model immediately.
        loader.prepare(store: store2, token: 2) { token2Ready += 1 }
        XCTAssertEqual(token2Ready, 2)

        loader.discard()
        XCTAssertNil(loader.preparedModel)
        XCTAssertFalse(loader.isProcessing)
    }

    func testAudioKeepAlivePolicyCallsDoNotCrash() {
        let keepAlive = AudioKeepAlive()
        XCTAssertEqual(keepAlive.status, .stopped)
        keepAlive.setAlwaysOn(true)
        keepAlive.armForBroadcastLaunch()
        keepAlive.setBroadcastActive(true)
        keepAlive.setBroadcastActive(false)
        keepAlive.setAlwaysOn(false)
        keepAlive.stop()
    }

    func testKeepAlivePolicyOnDemandAndAlwaysOnTransitions() {
        var policy = KeepAlivePolicy()
        XCTAssertFalse(policy.shouldRun(at: 0.0))

        // Arming from shutter press runs for launchArmDuration (20s).
        policy.armForLaunch(at: 10.0)
        XCTAssertTrue(policy.shouldRun(at: 10.0))
        XCTAssertTrue(policy.shouldRun(at: 29.99))
        XCTAssertFalse(policy.shouldRun(at: 30.0))

        // Active broadcast keeps running well beyond arm window.
        policy.setBroadcastActive(true)
        XCTAssertTrue(policy.shouldRun(at: 120.0))

        // Ending broadcast clears any pending launch arm window immediately.
        policy.armForLaunch(at: 120.0)
        policy.setBroadcastActive(false)
        XCTAssertFalse(policy.shouldRun(at: 121.0))

        // Always-on keeps running regardless of broadcast or arm window.
        policy.setAlwaysOn(true)
        XCTAssertTrue(policy.shouldRun(at: 500.0))
        policy.setAlwaysOn(false)
        XCTAssertFalse(policy.shouldRun(at: 500.0))
    }

    func testTransportAddressInUseRetryBackoffSchedule() {
        let expected: [TimeInterval] = [0.25, 0.5, 1.0, 1.5]
        for (attempt, delay) in expected.enumerated() {
            XCTAssertEqual(FrameBridgeTransport.retryDelay(for: .posix(.EADDRINUSE), attempt: attempt), delay)
        }
        XCTAssertNil(FrameBridgeTransport.retryDelay(for: .posix(.EADDRINUSE), attempt: expected.count))
        XCTAssertNil(FrameBridgeTransport.retryDelay(for: .posix(.EACCES), attempt: 0))
    }

    // MARK: - Helpers

    private func makeDefaults() -> (name: String, defaults: UserDefaults) {
        let name = "com.postshot.test.bridge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        return (name, defaults)
    }

    private func removeDefaults(_ suite: (name: String, defaults: UserDefaults)) {
        suite.defaults.removePersistentDomain(forName: suite.name)
    }

    @MainActor
    private func appendFrame(
        _ data: Data, sessionID: UInt64, to server: FrameBridgeServer, at timestamp: TimeInterval
    ) {
        let saved = server.frameStore.append(data, timestamp: timestamp)!
        server.handleEvent(.frameStored(sessionID: sessionID, index: saved.index, thumbnail: saved.thumbnail))
    }

    private func makeDummyPNGData(color: UIColor = .systemBlue) -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        return renderer.pngData { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }
}
