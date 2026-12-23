// SPDX-License-Identifier: AGPL-3.0-or-later
import Testing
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

    func testShortcutsProviderRegistersTwoShortcuts() {
        XCTAssertEqual(PostShotShortcuts.appShortcuts.count, 2)
    }
}

// Both intents temporarily replace the same process-wide callback across an await.
@MainActor
@Suite(.serialized)
struct IntentDeliveryTests {
    @Test(arguments: [AppShortcutRoute.autoStitchLatest, .openCaptureStudio])
    func intentEnqueuesOnlyRequestedRoute(route: AppShortcutRoute) async throws {
        let previousSink = AppRouteCoordinator.intentSink
        defer { AppRouteCoordinator.intentSink = previousSink }
        var received: [AppShortcutRoute] = []
        AppRouteCoordinator.intentSink = { received.append($0) }
        switch route {
        case .autoStitchLatest: _ = try await OpenAutoStitchIntent().perform()
        case .openCaptureStudio: _ = try await OpenCaptureStudioIntent().perform()
        }
        #expect(received == [route])
    }
}
