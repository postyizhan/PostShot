// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Workflow modes available in onboarding and settings tutorials.
enum TutorialMode: String, CaseIterable, Identifiable {
    case manual
    case auto
    case record

    var id: String { rawValue }

    var title: String {
        switch self {
        case .manual: return "手动拼图"
        case .auto:   return "自动发现"
        case .record: return "滚动录屏"
        }
    }

    var subtitle: String {
        switch self {
        case .manual: return "自由选图 · 手动调整顺序"
        case .auto:   return "自动聚合截图 · 智能恢复顺序"
        case .record: return "后台实时抽帧 · 边滚边拼"
        }
    }

    var icon: String {
        switch self {
        case .manual: return "photo.on.rectangle.angled"
        case .auto:   return "wand.and.stars"
        case .record: return "record.circle"
        }
    }

    var tint: Color {
        switch self {
        case .manual: return DesignTokens.ink
        case .auto:   return .primary
        case .record: return .red
        }
    }
}

/// Apple-style paged modal tutorial with custom stylized visual cards for each step.
struct GuideTutorialSheet: View {
    let mode: TutorialMode

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0

    private var pages: [TutorialPage] { TutorialPage.pages(for: mode) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TabView(selection: $page) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { index, item in
                        TutorialPageSlide(
                            page: item,
                            stepIndex: index,
                            totalSteps: pages.count,
                            accent: mode.tint
                        )
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .indexViewStyle(.page(backgroundDisplayMode: .always))

                bottomControls
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                        .font(.body.weight(.medium))
                        .buttonStyle(AppleTactileButtonStyle())
                }
            }
        }
        .tint(DesignTokens.ink)
    }

    private var bottomControls: some View {
        HStack(spacing: 12) {
            if page > 0 {
                Button("上一步", action: handlePreviousTap)
                    .buttonStyle(AppleSecondaryButtonStyle())
                    .frame(minWidth: 92)
                    .fixedSize(horizontal: true, vertical: false)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            Button(action: handlePrimaryTap) {
                Text(page < pages.count - 1 ? "下一步" : "完成")
                    .lineLimit(1)
            }
            .buttonStyle(ApplePrimaryButtonStyle())
        }
        .frame(minHeight: 54)
        .animation(AppleMotion.animation(AppleMotion.smooth, reduceMotion: reduceMotion), value: page > 0)
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private func handlePreviousTap() {
        guard page > 0 else { return }
        withAnimation(AppleMotion.animation(AppleMotion.snappy, reduceMotion: reduceMotion)) {
            page -= 1
        }
    }

    private func handlePrimaryTap() {
        if page < pages.count - 1 {
            withAnimation(AppleMotion.animation(AppleMotion.snappy, reduceMotion: reduceMotion)) {
                page += 1
            }
        } else {
            dismiss()
        }
    }
}

// MARK: - Slide Card

private struct TutorialPageSlide: View {
    let page: TutorialPage
    let stepIndex: Int
    let totalSteps: Int
    let accent: Color

    var body: some View {
        GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 20) {
                    Spacer(minLength: 8)
                    visualCard
                    textBlock
                    Spacer(minLength: 32)
                }
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
                .padding(.horizontal, 24)
            }
        }
    }

    private var visualCard: some View {
        VStack(spacing: 14) {
            HStack {
                Text("第 \(stepIndex + 1) / \(totalSteps) 步")
                    .capsuleLabelStyle(tint: accent)
                Spacer()
                Text(page.previewTag)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            GuideTutorialVisual(kind: page.visual, accent: accent)
        }
        .padding(18)
        .appleCard()
    }

    private var textBlock: some View {
        VStack(spacing: 8) {
            Text(page.title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)

            Text(page.body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
        }
    }
}

// MARK: - Page Data

private struct TutorialPage {
    let visual: TutorialVisualKind
    let previewTag: String
    let title: String
    let body: String

    static func pages(for mode: TutorialMode) -> [TutorialPage] {
        switch mode {
        case .manual: return manualPages
        case .auto:   return autoPages
        case .record: return recordPages
        }
    }

    private static let manualPages: [TutorialPage] = [
        TutorialPage(
            visual: .manualPick,
            previewTag: "最多选取 20 张截图",
            title: "点右上角「+」选图",
            body: "在「拼图」页点右上角「+」或「从相册选图」，一次勾选同一页面的多张连续截图。"
        ),
        TutorialPage(
            visual: .manualSegments,
            previewTag: "编辑 → 裁剪 → 分段",
            title: "拖拽调序或删减分段",
            body: "在预览右上角「…」打开「管理原图」，或进入「编辑 → 裁剪 → 分段」拖拽调整顺序、替换或删除异常帧。"
        ),
        TutorialPage(
            visual: .manualEditExport,
            previewTag: "裁剪 | 标注 | 美化",
            title: "编辑美化后保存或拷贝",
            body: "在底栏「裁剪 | 标注 | 美化」中调整范围与打码；美化默认关闭，需要时可开启质感或自定义。回到预览后可点底栏「拷贝」，或点「导出」保存与分享。"
        ),
    ]

    private static let autoPages: [TutorialPage] = [
        TutorialPage(
            visual: .autoDiscover,
            previewTag: "拼图页自动聚合",
            title: "打开「拼图」查看分组",
            body: "系统会自动扫描相册中最近的连续截图，按时间与画面比例聚合成双列卡片并标出张数。"
        ),
        TutorialPage(
            visual: .autoRestoreOrder,
            previewTag: "自动纠序并剔除重复帧",
            title: "点卡片直接进入预览",
            body: "点击任一截图组，PostShot 会自动恢复滚动顺序、跳过重复或离群画面，直接打开长图预览与编辑。"
        ),
    ]

    private static let recordPages: [TutorialPage] = [
        TutorialPage(
            visual: .recordStart,
            previewTag: "PostShot 系统录屏面板",
            title: "点录制按钮开始广播",
            body: "切到「录制」标签页点击中央快门圆环，在系统屏幕广播面板选中「PostShot」并点「开始直播」，再切回目标应用。"
        ),
        TutorialPage(
            visual: .recordScroll,
            previewTag: "实时抽帧 · 无需手动截图",
            title: "单向匀速滑动页面",
            body: "开始后沿同一方向匀速向下或向上滚动，避免反复回拉；扩展会实时抽帧并统计已捕获帧数。"
        ),
        TutorialPage(
            visual: .recordStopToEditor,
            previewTag: "本地回环传输 · 零上传",
            title: "点红色状态栏直接停止",
            body: "滑到末尾后直接点击屏幕顶部红色状态栏停止录屏，回到 PostShot 即自动整理长图并进入预览与编辑。"
        ),
    ]
}
