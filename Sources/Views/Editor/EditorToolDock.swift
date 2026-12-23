// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Primary bottom modules inside Unified Edit Mode (matching iOS 26 Photos Edit layout).
enum EditorPrimaryTab: String, CaseIterable, Identifiable {
    case crop, markup, beautify

    var id: String { rawValue }

    var title: String {
        switch self {
        case .crop: return "裁剪"
        case .markup: return "标注"
        case .beautify: return "美化"
        }
    }

    var systemImage: String {
        switch self {
        case .crop: return "crop"
        case .markup: return "pencil.tip.crop.circle"
        case .beautify: return "sparkles"
        }
    }
}

/// Pure markup tools exposed in Unified Edit Mode when `EditorPrimaryTab.markup` is active.
enum EditorTool: String, CaseIterable, Identifiable {
    case redact, text, draw

    var id: String { rawValue }

    var title: String {
        switch self {
        case .redact: return "打码"
        case .text: return "文字"
        case .draw: return "画笔"
        }
    }

    var systemImage: String {
        switch self {
        case .redact: return "checkerboard.rectangle"
        case .text: return "textformat"
        case .draw: return "pencil.tip"
        }
    }
}

/// Single-row Liquid Glass primary 3-tab selector capsule (`裁剪 | 标注 | 美化`).
struct EditorPrimaryTabPill: View {
    @Binding var selectedTab: EditorPrimaryTab
    var modifiedTabs: Set<EditorPrimaryTab>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let dirtyDotYellow = Color(red: 1.0, green: 0.80, blue: 0.0)

    var body: some View {
        HStack(spacing: 4) {
            ForEach(EditorPrimaryTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    withAnimation(AppleMotion.animation(AppleMotion.snappy, reduceMotion: reduceMotion)) {
                        selectedTab = tab
                    }
                } label: {
                    VStack(spacing: 2) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.systemImage)
                                .font(.subheadline.weight(.semibold))
                            if modifiedTabs.contains(tab) {
                                Circle()
                                    .fill(dirtyDotYellow)
                                    .frame(width: 5, height: 5)
                                    .offset(x: 5, y: -3)
                            }
                        }
                        Text(tab.title)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .frame(minWidth: 58, maxWidth: 72, minHeight: 48)
                    .background(Capsule().fill(isSelected ? Color.primary.opacity(0.10) : Color.clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(AppleTactileButtonStyle())
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .frame(minHeight: 56)
        .liquidGlass(in: Capsule(), interactive: true)
    }
}

/// Secondary bottom-zone selector pill for Crop mode (`顶部 | 底部 | 分段`).
struct CropSubSelectorPill: View {
    @Binding var cropTab: CropAdjustTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(CropAdjustTab.allCases) { tab in
                let isSelected = cropTab == tab
                Button {
                    withAnimation(AppleMotion.animation(AppleMotion.snappy, reduceMotion: reduceMotion)) {
                        cropTab = tab
                    }
                } label: {
                    Text(tab.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(isSelected ? Color.primary.opacity(0.10) : Color.clear))
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(AppleTactileButtonStyle())
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 42)
        .liquidGlass(in: Capsule(), interactive: true)
    }
}

/// Secondary bottom-zone selector pill for Markup mode (`打码 | 文字 | 画笔`).
struct MarkupSubSelectorPill: View {
    @Binding var activeTool: EditorTool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            ForEach(EditorTool.allCases) { tool in
                let isSelected = activeTool == tool
                Button {
                    withAnimation(AppleMotion.animation(AppleMotion.snappy, reduceMotion: reduceMotion)) {
                        activeTool = tool
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: tool.systemImage)
                            .font(.caption.weight(.semibold))
                        Text(tool.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                    .background(Capsule().fill(isSelected ? Color.primary.opacity(0.10) : Color.clear))
                    .frame(minHeight: 44)
                    .contentShape(Capsule())
                }
                .buttonStyle(AppleTactileButtonStyle())
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 42)
        .liquidGlass(in: Capsule(), interactive: true)
    }
}

/// Secondary bottom-zone selector pill for Beautify mode (`原图 | 质感 | 自定义`).
struct BeautifySubSelectorPill: View {
    @Binding var mode: BeautifyPresetMode
    @Binding var markup: EditorMarkupState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            ForEach(BeautifyPresetMode.allCases) { preset in
                let isSelected = mode == preset
                Button {
                    selectMode(preset)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: preset.systemImage)
                            .font(.caption.weight(.semibold))
                        Text(preset.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                    .background(Capsule().fill(isSelected ? Color.primary.opacity(0.10) : Color.clear))
                    .frame(minHeight: 44)
                    .contentShape(Capsule())
                }
                .buttonStyle(AppleTactileButtonStyle())
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 42)
        .liquidGlass(in: Capsule(), interactive: true)
    }

    private func selectMode(_ preset: BeautifyPresetMode) {
        withAnimation(AppleMotion.animation(AppleMotion.snappy, reduceMotion: reduceMotion)) {
            switch preset {
            case .original:
                mode = .original
                markup.applyBeautify(.original)
            case .polished:
                mode = .polished
                markup.applyBeautify(.polished)
            case .custom:
                mode = .custom
            }
        }
    }
}

/// Contextual floating Liquid Glass crop mode selector (`无眉头 | 仅标题栏 | 完整顶部` or `隐藏底栏 | 保留底栏`).
struct EditorCropOptionsDock: View {
    let cropTab: CropAdjustTab
    @Bindable var model: StitchViewModel

    var body: some View {
        if !model.images.isEmpty {
            switch cropTab {
            case .top:
                CropModeGlassPill(
                    selection: $model.headerMode,
                    segments: [(.none, "无眉头"), (.navBarOnly, "仅标题栏"), (.full, "完整顶部")],
                    isDisabled: model.isStitching
                )
                .padding(.horizontal, 12)
            case .bottom:
                CropModeGlassPill(
                    selection: $model.keepFooter,
                    segments: [(false, "隐藏底栏"), (true, "保留底栏")],
                    isDisabled: model.isStitching
                )
                .padding(.horizontal, 12)
            case .segments:
                EmptyView()
            }
        }
    }
}

/// Single-row floating Liquid Glass contextual sub-panel for the active markup tool.
struct EditorMarkupDock: View {
    @Binding var activeTool: EditorTool
    @Binding var markup: EditorMarkupState
    var isScanningRedact: Bool = false
    var onAddTextSticker: () -> Void
    var onRescanAutoRedact: (() -> Void)? = nil

    var body: some View {
        DockAdaptiveGlassContainer { contextualSubBar(for: activeTool) }
            .padding(.horizontal, 12)
            .appleAnimation(AppleMotion.snappy, value: activeTool)
    }

    @ViewBuilder
    private func contextualSubBar(for tool: EditorTool) -> some View {
        switch tool {
        case .redact:
            RedactSubBar(
                markup: $markup,
                isScanningRedact: isScanningRedact,
                onRescanAutoRedact: onRescanAutoRedact
            )
        case .text: TextSubBar(markup: $markup, onAddTextSticker: onAddTextSticker)
        case .draw: DrawSubBar(markup: $markup)
        }
    }
}

/// Single-row floating Liquid Glass contextual bar for corner radius, shadow, and frame styling.
struct EditorBeautifyDock: View {
    @Binding var markup: EditorMarkupState

    var body: some View {
        DockAdaptiveGlassContainer { BeautifySubBar(markup: $markup) }
            .padding(.horizontal, 12)
    }
}

/// Complete bottom-thumb-zone stack in Unified Edit Mode (contextual options, secondary tabs, primary 3-tab pill).
struct EditorEditBottomDock: View {
    var model: StitchViewModel
    @Binding var editTab: EditorPrimaryTab
    @Binding var cropTab: CropAdjustTab
    @Binding var activeMarkupTool: EditorTool
    @Binding var beautifyMode: BeautifyPresetMode
    @Binding var markup: EditorMarkupState
    var isScanningRedact: Bool = false
    var modifiedTabs: Set<EditorPrimaryTab>
    var onAddTextSticker: () -> Void
    var onRescanAutoRedact: (() -> Void)? = nil

    var body: some View {
        LiquidGlassGroup(spacing: 8) {
            VStack(spacing: 8) {
                contextualBar

                if editTab == .crop {
                    CropSubSelectorPill(cropTab: $cropTab)
                } else if editTab == .markup {
                    MarkupSubSelectorPill(activeTool: $activeMarkupTool)
                } else if editTab == .beautify {
                    BeautifySubSelectorPill(mode: $beautifyMode, markup: $markup)
                }

                EditorPrimaryTabPill(selectedTab: $editTab, modifiedTabs: modifiedTabs)
            }
        }
    }

    @ViewBuilder
    private var contextualBar: some View {
        switch editTab {
        case .crop:
            EditorCropOptionsDock(cropTab: cropTab, model: model)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        case .markup:
            EditorMarkupDock(
                activeTool: $activeMarkupTool,
                markup: $markup,
                isScanningRedact: isScanningRedact,
                onAddTextSticker: onAddTextSticker,
                onRescanAutoRedact: onRescanAutoRedact
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
        case .beautify:
            if beautifyMode == .custom {
                EditorBeautifyDock(markup: $markup)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }
}
