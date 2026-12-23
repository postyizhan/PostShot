// SPDX-License-Identifier: AGPL-3.0-or-later
import AppIntents
import Observation

/// In-app navigation targets triggered by App Intents and Shortcuts.
enum AppShortcutRoute: Equatable, Sendable {
    case autoStitchLatest
    case openCaptureStudio
}

/// Unique shortcut delivery wrapper so repeated triggers of the same route fire SwiftUI `onChange`.
struct AppShortcutRequest: Equatable, Sendable {
    let id: UUID
    let route: AppShortcutRoute

    init(id: UUID = UUID(), route: AppShortcutRoute) {
        self.id = id
        self.route = route
    }
}

/// Bridges App Intent execution (which runs outside SwiftUI view lifetimes) to the active app UI.
@MainActor
@Observable
final class AppRouteCoordinator {
    static let shared = AppRouteCoordinator()

    /// Overridable sink used by intents; defaults to `shared.enqueue(_:)`,
    /// allowing unit tests to verify intent routing without driving the live app host.
    static var intentSink: @MainActor (AppShortcutRoute) -> Void = { shared.enqueue($0) }

    private(set) var pendingRequest: AppShortcutRequest?

    var pendingRoute: AppShortcutRoute? {
        pendingRequest?.route
    }

    init() {}

    func enqueue(_ route: AppShortcutRoute) {
        pendingRequest = AppShortcutRequest(route: route)
    }

    func consumeIfMatching(_ route: AppShortcutRoute) -> Bool {
        guard pendingRequest?.route == route else { return false }
        pendingRequest = nil
        return true
    }

    func consume() -> AppShortcutRoute? {
        defer { pendingRequest = nil }
        return pendingRequest?.route
    }
}

/// Opens PostShot and automatically discovers and prepares the most recent screenshot session.
struct OpenAutoStitchIntent: AppIntent {
    static let title: LocalizedStringResource = "自动拼接最近截图"
    static let description = IntentDescription("打开 PostShot 并自动发现与拼接最近一组连续截图。")
    static let openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            AppRouteCoordinator.intentSink(.autoStitchLatest)
        }
        return .result()
    }
}

/// Opens PostShot directly on the rolling capture tab.
struct OpenCaptureStudioIntent: AppIntent {
    static let title: LocalizedStringResource = "打开滚动录屏"
    static let description = IntentDescription("打开 PostShot 并直接进入滚动录屏页面。")
    static let openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            AppRouteCoordinator.intentSink(.openCaptureStudio)
        }
        return .result()
    }
}

/// Registers built-in Siri / Shortcuts phrases for PostShot actions.
struct PostShotShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenAutoStitchIntent(),
            phrases: [
                "用\(.applicationName)自动拼接最近截图",
                "在\(.applicationName)拼接最近截图",
            ],
            shortTitle: "自动拼最近截图",
            systemImageName: "sparkles.rectangle.stack"
        )
        AppShortcut(
            intent: OpenCaptureStudioIntent(),
            phrases: [
                "打开\(.applicationName)滚动录屏",
                "用\(.applicationName)开始滚动录屏",
            ],
            shortTitle: "打开滚动录屏",
            systemImageName: "record.circle"
        )
    }
}
