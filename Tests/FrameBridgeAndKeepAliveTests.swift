// SPDX-License-Identifier: AGPL-3.0-or-later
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

    // MARK: - Helpers

    private func makeDefaults() -> (name: String, defaults: UserDefaults) {
        let name = "com.postshot.test.bridge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        return (name, defaults)
    }

    private func removeDefaults(_ suite: (name: String, defaults: UserDefaults)) {
        suite.defaults.removePersistentDomain(forName: suite.name)
    }

    private func makeDummyPNGData() -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        return renderer.pngData { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }
}
