// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Actionable welcome sheet shown on first launch and from Settings → 「重新查看欢迎介绍」.
/// Demonstrates the actual Before → After output and exact steps for both tabs.
struct OnboardingView: View {
    var onComplete: ((Int?) -> Void)? = nil

    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView(showsIndicators: false) {
                VStack(spacing: 20) {
                    heroHeader
                    workflowsSection
                    privacyCaption
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom) {
            footer
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .tint(DesignTokens.ink)
    }

    private var topBar: some View {
        HStack {
            Spacer()
            Button("关闭") { completeOnboarding(preferredTab: nil) }
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
                .buttonStyle(AppleTactileButtonStyle())
                .padding(.vertical, 6)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private var heroHeader: some View {
        VStack(spacing: 14) {
            OnboardingIllustrationView()

            VStack(spacing: 6) {
                Text("PostShot")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(.primary)

                Text("两步把多张截屏或滚动录屏，拼成一张无缝长图")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var workflowsSection: some View {
        VStack(spacing: 12) {
            OnboardingWorkflowCard(
                icon: "photo.on.rectangle.angled",
                tint: DesignTokens.ink,
                title: "「拼图」标签页 · 相册直接拼",
                subtitle: "自动聚合最近连续截图，点卡片即拼；也可点右上角「+」手动多选。",
                steps: ["1 选图/点组", "2 自动裁边拼接", "3 原图直出"]
            )
            OnboardingWorkflowCard(
                icon: "record.circle",
                tint: .red,
                title: "「录制」标签页 · 超长页边滑边录",
                subtitle: "点快门选 PostShot 开录，切到目标 App 单向慢滑，点顶部红条停录。",
                steps: ["1 点快门开录", "2 切出慢滑", "3 点红条进编辑"]
            )
        }
    }

    private var privacyCaption: some View {
        Label("全程本地离线处理 · 开源免费 · 无广告无水印", systemImage: "lock.shield")
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.top, 2)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Button(settings.hasCompletedOnboarding ? "知道了" : "开始使用") {
                completeOnboarding(preferredTab: nil)
            }
            .buttonStyle(ApplePrimaryButtonStyle())

            if onComplete != nil {
                Button("先去试试滚动录屏") {
                    completeOnboarding(preferredTab: 1)
                }
                .buttonStyle(AppleGhostButtonStyle())
            }
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private func completeOnboarding(preferredTab: Int?) {
        settings.hasCompletedOnboarding = true
        onComplete?(preferredTab)
        dismiss()
    }
}

private struct OnboardingWorkflowCard: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 40, height: 40)
                    .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)

                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            ViewThatFits(in: .horizontal) {
                stepPillsHorizontal
                stepPillsVertical
            }
        }
        .padding(14)
        .appleCard(cornerRadius: 16)
    }

    private var stepPillsHorizontal: some View {
        HStack(spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { idx, label in
                stepPill(label)
                    .fixedSize(horizontal: true, vertical: false)
                if idx < steps.count - 1 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var stepPillsVertical: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { _, label in
                stepPill(label)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stepPill(_ label: String) -> some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
    }
}
