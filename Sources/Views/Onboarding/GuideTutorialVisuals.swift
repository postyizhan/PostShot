// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Concrete UI schematic variants rendered inside `GuideTutorialSheet` step cards.
enum TutorialVisualKind: Hashable {
    case recordStart, recordScroll, recordStopToEditor
    case autoDiscover, autoRestoreOrder
    case manualPick, manualSegments, manualEditExport
}

/// Miniature SwiftUI schematics mirroring the actual PostShot interface for each tutorial step.
struct GuideTutorialVisual: View {
    let kind: TutorialVisualKind
    let accent: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(accent.opacity(0.06))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75))

            visualContent
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
        }
        .frame(height: 172)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var visualContent: some View {
        switch kind {
        case .recordStart: RecordStartSchematic(accent: accent)
        case .recordScroll: RecordScrollSchematic(accent: accent)
        case .recordStopToEditor: RecordStopSchematic(accent: accent)
        case .autoDiscover: AutoDiscoverSchematic()
        case .autoRestoreOrder: AutoRestoreOrderSchematic()
        case .manualPick: ManualPickSchematic()
        case .manualSegments: ManualSegmentsSchematic()
        case .manualEditExport: ManualEditExportSchematic()
        }
    }
}

// MARK: - Record Flow Schematics

private struct RecordStartSchematic: View {
    let accent: Color
    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 8) {
                ZStack {
                    Circle().fill(accent.opacity(0.12)).frame(width: 68, height: 68)
                    Circle().strokeBorder(DesignTokens.ink, lineWidth: 3).frame(width: 52, height: 52)
                    Circle().fill(DesignTokens.ink).frame(width: 38, height: 38)
                }
                Text("录制").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }
            Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            broadcastSheet
        }
    }
    private var broadcastSheet: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("屏幕广播").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(DesignTokens.ink).frame(width: 16, height: 16)
                    .overlay(Image(systemName: "rectangle.stack").font(.system(size: 8, weight: .bold)).foregroundStyle(DesignTokens.onInk))
                Text("PostShot").font(.system(size: 10, weight: .semibold))
                Spacer(minLength: 4)
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(accent)
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text("开始直播").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 5).background(accent, in: Capsule())
        }
        .padding(9).frame(width: 132).miniSurface(cornerRadius: 12)
    }
}

private struct RecordScrollSchematic: View {
    let accent: Color
    var body: some View {
        HStack(spacing: 16) {
            MiniPhoneFrame {
                VStack(spacing: 5) {
                    HStack {
                        Text("0:06").font(.system(size: 7, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 2).background(accent, in: Capsule())
                        Spacer()
                    }
                    feedRow(0.72); feedRow(0.56); feedRow(0.80); feedRow(0.48)
                }.padding(7)
            }.frame(width: 86, height: 140)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 5) {
                    Circle().fill(accent).frame(width: 7, height: 7)
                    Text("已捕获 6 帧").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                }.padding(.horizontal, 10).padding(.vertical, 6).miniSurface(cornerRadius: 99)
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.and.down").font(.system(size: 11, weight: .bold)).foregroundStyle(accent)
                    Text("单向匀速滑动").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                }.padding(.horizontal, 10).padding(.vertical, 6).background(accent.opacity(0.10), in: Capsule())
            }
        }
    }
    private func feedRow(_ w: CGFloat) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color(.tertiarySystemFill)).frame(width: 14, height: 14)
            VStack(alignment: .leading, spacing: 3) { MiniLine(widthFactor: w); MiniLine(widthFactor: max(0.35, w - 0.2), faded: true) }
        }.padding(.vertical, 2)
    }
}

private struct RecordStopSchematic: View {
    let accent: Color
    var body: some View {
        HStack(spacing: 12) {
            MiniPhoneFrame {
                VStack(spacing: 6) {
                    HStack(spacing: 3) {
                        Circle().fill(.white).frame(width: 4, height: 4)
                        Text("0:08").font(.system(size: 8, weight: .bold)).monospacedDigit().foregroundStyle(.white)
                    }
                    .padding(.horizontal, 7).padding(.vertical, 3).background(accent, in: Capsule())
                    .overlay(Capsule().strokeBorder(accent.opacity(0.35), lineWidth: 3).padding(-3))
                    Spacer(minLength: 4)
                    Text("点红色状态栏\n直接停止").font(.system(size: 8.5, weight: .medium)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Spacer(minLength: 4)
                }.padding(7)
            }.frame(width: 84, height: 136)
            Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            MiniPhoneFrame {
                VStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(.tertiarySystemFill))
                        .overlay(VStack(spacing: 5) { MiniLine(widthFactor: 0.72); MiniLine(widthFactor: 0.54, faded: true); Divider(); MiniLine(widthFactor: 0.80); MiniLine(widthFactor: 0.62, faded: true) }.padding(6))
                    HStack(spacing: 3) { MiniChip(title: "编辑", filled: false); MiniChip(title: "拷贝", filled: false); MiniChip(title: "导出", filled: true) }
                }.padding(6)
            }.frame(width: 98, height: 136)
        }
    }
}

// MARK: - Auto Discovery Schematics

private struct AutoDiscoverSchematic: View {
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("拼图").font(.system(size: 13, weight: .bold))
                Spacer()
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                Image(systemName: "gearshape").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            }.padding(.horizontal, 10)
            HStack(spacing: 10) {
                galleryCard("14:32", "5张", DesignTokens.ink.opacity(0.14))
                galleryCard("11:08", "3张", DesignTokens.ink.opacity(0.08))
            }
        }.padding(10).frame(maxWidth: 236).miniSurface(cornerRadius: 14)
    }
    private func galleryCard(_ time: String, _ count: String, _ tint: Color) -> some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint).frame(height: 100)
                .overlay(alignment: .top) { VStack(spacing: 5) { MiniLine(widthFactor: 0.72); MiniLine(widthFactor: 0.50, faded: true); MiniLine(widthFactor: 0.65) }.padding(8) }
            LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                .frame(height: 36).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 4) {
                Text(time).font(.system(size: 8.5, weight: .medium)).foregroundStyle(.white)
                Spacer(minLength: 2)
                Text(count).font(.system(size: 8, weight: .semibold))
                    .padding(.horizontal, 5).padding(.vertical, 2).background(.ultraThinMaterial, in: Capsule())
            }.padding(6)
        }
    }
}

private struct AutoRestoreOrderSchematic: View {
    var body: some View {
        HStack(spacing: 14) {
            VStack(spacing: 5) {
                unorderedBadge("2", false); unorderedBadge("1", false)
                unorderedBadge("×", true); unorderedBadge("3", false)
            }
            Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                orderedStrip("1", true); orderedStrip("2", true); orderedStrip("3", false)
            }.frame(width: 92).miniSurface(cornerRadius: 10)
        }
    }
    private func unorderedBadge(_ label: String, _ faded: Bool) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 9, weight: .bold)).foregroundStyle(faded ? .secondary : DesignTokens.onInk)
                .frame(width: 18, height: 18).background(faded ? Color(.tertiarySystemFill) : DesignTokens.ink, in: Circle())
            MiniLine(widthFactor: faded ? 0.50 : 0.78, faded: faded).frame(width: 44)
        }.padding(.horizontal, 7).padding(.vertical, 4).miniSurface(cornerRadius: 8).opacity(faded ? 0.52 : 1)
    }
    private func orderedStrip(_ index: String, _ hasDivider: Bool) -> some View {
        HStack(spacing: 6) {
            Text(index).font(.system(size: 8.5, weight: .bold)).foregroundStyle(DesignTokens.ink)
            MiniLine(widthFactor: 0.72)
        }.padding(.horizontal, 8).padding(.vertical, 11).frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) { if hasDivider { Rectangle().fill(DesignTokens.ink.opacity(0.20)).frame(height: 1) } }
    }
}

// MARK: - Manual Stitch Schematics

private struct ManualPickSchematic: View {
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("拼图").font(.system(size: 13, weight: .bold))
                Spacer()
                ZStack {
                    Circle().fill(DesignTokens.ink.opacity(0.10)).frame(width: 24, height: 24)
                    Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(DesignTokens.ink)
                }.overlay(Circle().strokeBorder(DesignTokens.ink.opacity(0.35), lineWidth: 1.5).padding(-3))
            }.padding(.horizontal, 10)
            HStack(spacing: 7) { selectedThumb("1"); selectedThumb("2"); selectedThumb("3") }
            HStack(spacing: 4) {
                Image(systemName: "photo.on.rectangle").font(.system(size: 9, weight: .semibold))
                Text("从相册选图").font(.system(size: 9.5, weight: .semibold))
            }.foregroundStyle(DesignTokens.onInk).padding(.horizontal, 14).padding(.vertical, 6).background(DesignTokens.ink, in: Capsule())
        }.padding(10).frame(maxWidth: 236).miniSurface(cornerRadius: 14)
    }
    private func selectedThumb(_ number: String) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(.tertiarySystemFill)).frame(height: 56)
            .overlay(alignment: .topTrailing) {
                Text(number).font(.system(size: 8.5, weight: .bold)).foregroundStyle(DesignTokens.onInk)
                    .frame(width: 16, height: 16).background(DesignTokens.ink, in: Circle()).padding(4)
            }
    }
}

private struct ManualSegmentsSchematic: View {
    var body: some View {
        VStack(spacing: 7) {
            segmentRow("分段 1", 0.72, false)
            segmentRow("分段 2", 0.56, true)
            segmentRow("分段 3", 0.68, false)
        }.frame(maxWidth: 236)
    }
    private func segmentRow(_ index: String, _ width: CGFloat, _ highlighted: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color(.tertiarySystemFill)).frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(index).font(.system(size: 9.5, weight: .semibold))
                MiniLine(widthFactor: width, faded: true)
            }
            Spacer(minLength: 4)
            Image(systemName: "trash").font(.system(size: 9.5, weight: .medium)).foregroundStyle(highlighted ? .red : .secondary)
                .padding(5).background((highlighted ? Color.red : Color.primary).opacity(0.08), in: Circle())
        }.padding(.horizontal, 10).padding(.vertical, 7).miniSurface(cornerRadius: 11).scaleEffect(highlighted ? 1.03 : 1)
    }
}

private struct ManualEditExportSchematic: View {
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                MiniChip(title: "原图", filled: false); MiniChip(title: "圆角", filled: true); MiniChip(title: "阴影", filled: true)
            }
            HStack(spacing: 12) {
                dockTab("crop", "裁剪", false)
                dockTab("pencil.tip.crop.circle", "标注", false)
                dockTab("sparkles", "美化", true)
            }.padding(.horizontal, 12).padding(.vertical, 7).miniSurface(cornerRadius: 99)
            HStack(spacing: 8) {
                actionPill("拷贝", "doc.on.doc", false)
                actionPill("保存到相册", "square.and.arrow.down", true)
            }
        }
    }
    private func dockTab(_ icon: String, _ title: String, _ selected: Bool) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            Text(title).font(.system(size: 8.5, weight: .semibold))
        }.foregroundStyle(selected ? .primary : .secondary)
        .padding(.horizontal, 10).padding(.vertical, 4).background(selected ? Color.primary.opacity(0.10) : .clear, in: Capsule())
    }
    private func actionPill(_ title: String, _ icon: String, _ filled: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9, weight: .semibold))
            Text(title).font(.system(size: 9.5, weight: .semibold))
        }.foregroundStyle(filled ? DesignTokens.onInk : .primary)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(filled ? DesignTokens.ink : Color(.secondarySystemGroupedBackground), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(filled ? 0 : 0.09), lineWidth: 0.75))
    }
}

// MARK: - Shared Mini Primitives

private struct MiniPhoneFrame<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.secondarySystemGroupedBackground))
            .overlay(content())
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1.25))
    }
}

private struct MiniLine: View {
    let widthFactor: CGFloat
    var faded: Bool = false
    var body: some View {
        GeometryReader { geo in
            Capsule().fill(faded ? Color(.quaternaryLabel) : Color(.tertiaryLabel))
                .frame(width: max(12, geo.size.width * widthFactor), height: 4)
        }
        .frame(height: 4)
    }
}

private struct MiniChip: View {
    let title: String
    let filled: Bool
    var body: some View {
        Text(title).font(.system(size: 8.5, weight: .semibold)).foregroundStyle(filled ? DesignTokens.onInk : .primary)
            .padding(.horizontal, 7).padding(.vertical, 3.5)
            .background(filled ? DesignTokens.ink : Color(.secondarySystemGroupedBackground), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(filled ? 0 : 0.09), lineWidth: 0.6))
    }
}

private extension View {
    func miniSurface(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self.background(Color(.secondarySystemGroupedBackground), in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
    }
}
