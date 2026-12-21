// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import PostShot

final class AppIntentsTests: XCTestCase {

    @MainActor
    func testRouteCoordinatorEnqueueAndConsume() {
        let coordinator = AppRouteCoordinator()
        XCTAssertNil(coordinator.pendingRoute)

        coordinator.enqueue(.openCaptureStudio)
        XCTAssertEqual(coordinator.pendingRoute, .openCaptureStudio)
        XCTAssertEqual(coordinator.consume(), .openCaptureStudio)
        XCTAssertNil(coordinator.pendingRoute)
        XCTAssertNil(coordinator.consume())
    }

    @MainActor
    func testRouteCoordinatorConsumeIfMatching() {
        let coordinator = AppRouteCoordinator()
        coordinator.enqueue(.autoStitchLatest)

        XCTAssertFalse(coordinator.consumeIfMatching(.openCaptureStudio))
        XCTAssertEqual(coordinator.pendingRoute, .autoStitchLatest)

        XCTAssertTrue(coordinator.consumeIfMatching(.autoStitchLatest))
        XCTAssertNil(coordinator.pendingRoute)
        XCTAssertFalse(coordinator.consumeIfMatching(.autoStitchLatest))
    }

    @MainActor
    func testOpenAutoStitchIntentEnqueuesRoute() async throws {
        let previousSink = AppRouteCoordinator.intentSink
        defer { AppRouteCoordinator.intentSink = previousSink }

        var received: [AppShortcutRoute] = []
        AppRouteCoordinator.intentSink = { received.append($0) }

        _ = try await OpenAutoStitchIntent().perform()
        XCTAssertEqual(received, [.autoStitchLatest])
    }

    @MainActor
    func testOpenCaptureStudioIntentEnqueuesRoute() async throws {
        let previousSink = AppRouteCoordinator.intentSink
        defer { AppRouteCoordinator.intentSink = previousSink }

        var received: [AppShortcutRoute] = []
        AppRouteCoordinator.intentSink = { received.append($0) }

        _ = try await OpenCaptureStudioIntent().perform()
        XCTAssertEqual(received, [.openCaptureStudio])
    }

    func testShortcutsProviderRegistersTwoShortcuts() {
        XCTAssertEqual(PostShotShortcuts.appShortcuts.count, 2)
    }
}
