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
        VStack(spacing: 8) {
            Button(action: handlePrimaryTap) {
                Text(page < pages.count - 1 ? "下一步" : "完成")
            }
            .buttonStyle(ApplePrimaryButtonStyle())

            if page > 0 {
                Button("上一步") {
                    withAnimation(AppleMotion.animation(AppleMotion.snappy, reduceMotion: reduceMotion)) {
                        page -= 1
                    }
                }
                .buttonStyle(AppleGhostButtonStyle())
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 16)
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
        VStack(spacing: 16) {
            HStack {
                Text("第 \(stepIndex + 1) / \(totalSteps) 步")
                    .capsuleLabelStyle(tint: accent)
                Spacer()
                Image(systemName: page.badgeIcon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(accent.opacity(0.08))
                    .frame(height: 148)

                VStack(spacing: 12) {
                    Image(systemName: page.icon)
                        .font(.system(size: 46, weight: .medium))
                        .foregroundStyle(accent)
                        .symbolRenderingMode(.hierarchical)

                    Text(page.previewTag)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
                }
            }
        }
        .padding(20)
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
    let icon: String
    let badgeIcon: String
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
            icon: "photo.on.rectangle.angled",
            badgeIcon: "1.circle",
            previewTag: "支持单次最多选取 20 张截图",
            title: "选取连续截图",
            body: "点击右上角「+」或空白页的「从相册选图」，从系统相册中挑出同一页面截取的多张截图。"
        ),
        TutorialPage(
            icon: "arrow.left.arrow.right.square",
            badgeIcon: "2.circle",
            previewTag: "长按拖拽调序 · 替换或删减帧",
            title: "管理顺序与分段",
            body: "在预览右上角「…」打开「管理原图」，或在「编辑 → 裁剪 → 分段」中长按拖拽调整顺序、替换或删除异常帧。"
        ),
        TutorialPage(
            icon: "slider.horizontal.3",
            badgeIcon: "3.circle",
            previewTag: "裁剪 · 打码 · 美化 · 导出",
            title: "裁剪、标注与导出",
            body: "可在编辑器内自由裁切首尾、涂抹或自动打码隐私信息、添加圆角阴影美化，并一键拷贝或导出。"
        ),
    ]

    private static let autoPages: [TutorialPage] = [
        TutorialPage(
            icon: "sparkles.rectangle.stack",
            badgeIcon: "1.circle",
            previewTag: "按拍摄时间与比例自动分组",
            title: "自动发现连续截图",
            body: "打开「拼图」标签页后，系统会扫描最近截图并将同一次连续滚动操作自动聚合成群组。"
        ),
        TutorialPage(
            icon: "arrow.triangle.branch",
            badgeIcon: "2.circle",
            previewTag: "自动剔除重复与离群帧",
            title: "还原滚动顺序直接拼",
            body: "点击任一截图组，自动恢复正确顺序并过滤不衔接画面，直接进入长图预览与编辑。"
        ),
    ]

    private static let recordPages: [TutorialPage] = [
        TutorialPage(
            icon: "record.circle",
            badgeIcon: "1.circle",
            previewTag: "ReplayKit 屏幕录制扩展",
            title: "启动滚动录屏",
            body: "在「录制」标签页点按大号录制按钮，在系统面板中选择「PostShot」并开始直播，然后切到目标应用。"
        ),
        TutorialPage(
            icon: "hand.draw",
            badgeIcon: "2.circle",
            previewTag: "单向匀速向下或向上滑动均可",
            title: "单向匀速滑动采集",
            body: "听到提示音后单向匀速向下或向上滚动页面，避免反复回拉；扩展会实时抽帧传回本机。"
        ),
        TutorialPage(
            icon: "checkmark.rectangle.stack",
            badgeIcon: "3.circle",
            previewTag: "本地回环传输 · 隐私不离机",
            title: "停录自动进入编辑",
            body: "点状态栏红色指示停止录屏并回到 PostShot，App 会就地整理关键帧并直接进入长图预览与编辑。"
        ),
    ]
}
