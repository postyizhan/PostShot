// SPDX-License-Identifier: AGPL-3.0-or-later
// PostShot 驿站截图 — 开源免费的 iOS 长截图拼接 App
// Copyright (C) 2026 PostShot contributors

import SwiftUI

@main
struct PostShotApp: App {
    @StateObject private var bridgeServer = FrameBridgeServer()
    @StateObject private var keepAlive    = AudioKeepAlive()
    @StateObject private var settings     = AppSettings()
    @State private var selectedTab = 0
    @State private var showOnboarding = false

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
            .environmentObject(settings)
            .environmentObject(bridgeServer)
            .environmentObject(keepAlive)
            .onAppear(perform: appDidAppear)
            .onChange(of: settings.backgroundKeepAliveEnabled) { enabled in
                keepAlive.setAlwaysOn(enabled)
            }
            .fullScreenCover(isPresented: $showOnboarding) {
                OnboardingView { preferredTab in
                    if let preferredTab {
                        selectedTab = preferredTab
                    }
                }
                .environmentObject(settings)
            }
        }
    }

    private func appDidAppear() {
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

        if !settings.hasCompletedOnboarding {
            showOnboarding = true
        }
    }
}
