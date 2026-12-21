// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Zero-friction single-screen welcome sheet presented on first launch or from Settings.
struct OnboardingView: View {
    var onComplete: ((Int?) -> Void)? = nil

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView(showsIndicators: false) {
                VStack(spacing: 24) {
                    heroHeader
                    highlightsSection
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 24)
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
            Button("关闭", action: completeOnboarding)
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
        VStack(spacing: 18) {
            OnboardingIllustrationView()

            VStack(spacing: 8) {
                Text("PostShot")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(.primary)

                Text("开源免费的长截图拼接工具 · 全部处理本地完成")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var highlightsSection: some View {
        VStack(spacing: 10) {
            OnboardingIconCard(
                icon: "sparkles.rectangle.stack",
                tint: DesignTokens.ink,
                title: "自动聚合连续截图",
                subtitle: "按时间与画面自动分组，点击即可拼成长图"
            )
            OnboardingIconCard(
                icon: "record.circle",
                tint: .red,
                title: "跨应用滚动录屏",
                subtitle: "长内容边滑边录，停录后自动进入编辑"
            )
            OnboardingIconCard(
                icon: "lock.shield",
                tint: DesignTokens.ink,
                title: "本地离线零上传",
                subtitle: "零第三方依赖，裁剪、标注与打码都在本机完成"
            )
        }
    }

    private var footer: some View {
        Button("开始使用", action: completeOnboarding)
            .buttonStyle(ApplePrimaryButtonStyle())
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 20)
            .background(Color(.systemGroupedBackground))
    }

    private func completeOnboarding() {
        settings.hasCompletedOnboarding = true
        onComplete?(nil)
        dismiss()
    }
}

private struct OnboardingIconCard: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 42, height: 42)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
        .padding(14)
        .appleCard(cornerRadius: 16)
    }
}
