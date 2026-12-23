// SPDX-License-Identifier: AGPL-3.0-or-later
// PostShot — 开源免费的 iOS 长截图拼接 App
// Copyright (C) 2026 PostShot contributors

import SwiftUI

@main
struct PostShotApp: App {
    @State private var bridgeServer = FrameBridgeServer()
    @State private var keepAlive    = AudioKeepAlive()
    @State private var settings     = AppSettings()
    @State private var routeCoordinator = AppRouteCoordinator.shared
    @State private var selectedTab = 0
    @State private var showOnboarding = false
    @State private var didStart = false

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                ContentView(selectedTab: $selectedTab)
                    .tabItem { Label("拼图", systemImage: "photo.on.rectangle.angled") }
                    .tag(0)
                CaptureView(server: bridgeServer)
                    .tabItem { Label("录制", systemImage: "record.circle") }
                    .tag(1)
            }
            .tint(DesignTokens.ink)
            .environment(settings)
            .environment(bridgeServer)
            .environment(keepAlive)
            .environment(routeCoordinator)
            .onAppear(perform: appDidAppear)
            .onChange(of: settings.backgroundKeepAliveEnabled) { _, enabled in
                keepAlive.setAlwaysOn(enabled)
            }
            .onChange(of: routeCoordinator.pendingRequest) { _, request in
                handlePendingRoute(request?.route)
            }
            .fullScreenCover(isPresented: $showOnboarding) {
                OnboardingView { preferredTab in
                    if let preferredTab {
                        selectedTab = preferredTab
                    }
                }
                .environment(settings)
            }
        }
    }

    private func appDidAppear() {
        guard !didStart else { return }
        didStart = true

        keepAlive.setAlwaysOn(settings.backgroundKeepAliveEnabled)
        bridgeServer.onBroadcastStarted = {
            if selectedTab != 1 { selectedTab = 1 }
        }
        bridgeServer.onBroadcastReady = { [weak keepAlive, weak settings] in
            guard settings?.soundEnabled ?? true else { return }
            keepAlive?.playStartCue()
        }
        bridgeServer.onBroadcastFinished = {
            if selectedTab != 1 { selectedTab = 1 }
        }
        bridgeServer.onBroadcastActivityChanged = { [weak keepAlive] active in
            keepAlive?.setBroadcastActive(active)
        }
        bridgeServer.start()

        if !settings.hasCompletedOnboarding && routeCoordinator.pendingRequest == nil {
            showOnboarding = true
        }
        handlePendingRoute(routeCoordinator.pendingRequest?.route)
    }

    private func handlePendingRoute(_ route: AppShortcutRoute?) {
        guard let route else { return }
        if !settings.hasCompletedOnboarding {
            settings.hasCompletedOnboarding = true
        }
        showOnboarding = false
        switch route {
        case .openCaptureStudio:
            selectedTab = 1
            _ = routeCoordinator.consume()
        case .autoStitchLatest:
            selectedTab = 0
        }
    }
}
