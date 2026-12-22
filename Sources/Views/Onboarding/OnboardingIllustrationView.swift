// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Concrete Before → After mini schematic showing two overlapping screenshots being aligned
/// and merged into one clean, status-bar-free long screenshot.
struct OnboardingIllustrationView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                overlappingSources
                    .offset(x: appeared ? 0 : -8)
                    .opacity(appeared ? 1 : 0)

                Image(systemName: "arrow.right")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.secondary)
                    .opacity(appeared ? 1 : 0)

                stitchedOutput
                    .scaleEffect(appeared ? 1 : 0.94)
                    .opacity(appeared ? 1 : 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
            .appleCard(cornerRadius: 20)
        }
        .accessibilityHidden(true)
        .onAppear(perform: triggerAppear)
    }

    private var overlappingSources: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topLeading) {
                miniScreenCard(label: "图 1", topAccent: .orange, rows: [0.76, 0.54], highlightBottom: true)
                    .frame(width: 96, height: 84)

                miniScreenCard(label: "图 2", topAccent: .blue, rows: [0.68, 0.84], highlightTop: true)
                    .frame(width: 96, height: 84)
                    .offset(x: 20, y: 56)
            }
            .frame(width: 116, height: 140, alignment: .topLeading)

            Text("重叠对齐")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.blue)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.blue.opacity(0.10), in: Capsule())
        }
    }

    private var stitchedOutput: some View {
        VStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 6) {
                miniChatRow(leadingDot: .orange, widthFactor: 0.72)
                miniChatRow(leadingDot: .secondary, widthFactor: 0.56)
                Divider().opacity(0.45)
                miniChatRow(leadingDot: .blue, widthFactor: 0.68)
                miniChatRow(leadingDot: .secondary, widthFactor: 0.82)
                miniChatRow(leadingDot: .green, widthFactor: 0.60)
            }
            .padding(10)
            .frame(width: 112, height: 140, alignment: .topLeading)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.10), radius: 10, y: 4)

            Text("去状态栏 · 无缝直出")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(DesignTokens.success)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(DesignTokens.success.opacity(0.12), in: Capsule())
        }
    }

    private func miniScreenCard(
        label: String,
        topAccent: Color,
        rows: [CGFloat],
        highlightTop: Bool = false,
        highlightBottom: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Capsule()
                    .fill(Color.primary.opacity(0.16))
                    .frame(width: 24, height: 4)
            }

            if highlightTop {
                overlapBar
            }

            ForEach(Array(rows.enumerated()), id: \.offset) { idx, factor in
                miniChatRow(leadingDot: idx == 0 ? topAccent : .secondary, widthFactor: factor)
            }

            Spacer(minLength: 0)

            if highlightBottom {
                overlapBar
            }
        }
        .padding(7)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 6, y: 2)
    }

    private var overlapBar: some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(Color.blue.opacity(0.20))
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.blue.opacity(0.55), lineWidth: 0.75)
            )
            .frame(height: 8)
    }

    private func miniChatRow(leadingDot: Color, widthFactor: CGFloat) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(leadingDot.opacity(0.65))
                .frame(width: 8, height: 8)
            GeometryReader { geo in
                Capsule()
                    .fill(Color.primary.opacity(0.18))
                    .frame(width: max(18, geo.size.width * widthFactor), height: 5)
            }
            .frame(height: 5)
        }
    }

    private func triggerAppear() {
        if reduceMotion {
            appeared = true
        } else {
            withAnimation(AppleMotion.smooth.delay(0.05)) {
                appeared = true
            }
        }
    }
}
