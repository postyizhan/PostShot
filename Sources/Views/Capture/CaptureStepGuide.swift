// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Vertical 3-step guide whose rows highlight the current action, tick completed steps,
/// and flag the scroll step in orange when capture is paused in the foreground.
struct CaptureStepGuide: View {
    let statuses: [CaptureStepStatus]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(statuses.enumerated()), id: \.offset) { index, status in
                row(index: index, status: status, isLast: index == statuses.count - 1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appleCard()
        .appleAnimation(AppleMotion.smooth, value: statuses)
    }

    private func row(index: Int, status: CaptureStepStatus, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                marker(index: index, status: status)
                if !isLast {
                    Rectangle()
                        .fill(Color.primary.opacity(status == .done ? 0.35 : 0.12))
                        .frame(width: 1.5)
                        .frame(maxHeight: .infinity)
                        .padding(.vertical, 4)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(CaptureStudioState.stepTitles[safe: index] ?? "")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(status == .pending ? .secondary : .primary)
                Text(CaptureStudioState.stepSubtitle(index: index, status: status))
                    .font(.caption)
                    .foregroundStyle(status == .attention ? Color.orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 3)
            .padding(.bottom, isLast ? 8 : 16)
            Spacer(minLength: 0)
        }
        .padding(.top, index == 0 ? 8 : 0)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func marker(index: Int, status: CaptureStepStatus) -> some View {
        let size: CGFloat = 26
        switch status {
        case .done:
            Image(systemName: "checkmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(DesignTokens.onInk)
                .modifier(ConditionalSymbolBounce(active: !reduceMotion, value: status))
                .frame(width: size, height: size)
                .background(DesignTokens.ink, in: Circle())
        case .active:
            Text("\(index + 1)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
                .overlay(Circle().strokeBorder(DesignTokens.ink, lineWidth: 2))
        case .attention:
            Image(systemName: "pause.fill")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .symbolEffect(.pulse, isActive: status == .attention && !reduceMotion)
                .frame(width: size, height: size)
                .background(Color.orange, in: Circle())
        case .pending:
            Text("\(index + 1)")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1.5))
        }
    }
}

private struct ConditionalSymbolBounce<Value: Equatable>: ViewModifier {
    let active: Bool
    let value: Value

    func body(content: Content) -> some View {
        if active {
            content.symbolEffect(.bounce, value: value)
        } else {
            content
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
