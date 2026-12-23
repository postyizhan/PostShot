# AGENTS.md

本文件为在 PostShot 仓库中工作的开发者与 AI 编程助手提供工程约束、核心架构与验证规范。

## 项目概述

**PostShot** 是一款开源、免费、无广告、无水印的 iOS 长截图拼接 App（部署目标 iOS 18.0+），核心采用原生 `Accelerate`（vDSP）水平边缘 **NCC（归一化互相关）** 算法，**零第三方依赖**。

界面与入口架构：
- **2 个主 Tab**：
  - **拼图**（`ContentView`）：融合 `AutoStitchViewModel` 自动发现最近连续截图与 `PhotosPicker` 手动多选。
  - **录制**（`CaptureView`）：通过 ReplayKit Broadcast Upload Extension 实时抽帧并流式传回主 App 拼接。
- **统一编辑器**：`StitchEditorView`（`Sources/Views/Editor/`），共享 `StitchViewModel`、`ExportSheetView`、`PhotoSaver`、`ImageExporter`。
- **系统集成与引导**：`PostShotIntents`（Shortcuts 快捷指令 / App Intents）与 `OnboardingView` / `GuideTutorialSheet`。

## 硬性开发约束

- **禁止手改 `.xcodeproj`**：`project.yml` 是工程配置与文件组织的唯一事实来源。修改配置或增删源码目录后，必须运行 `xcodegen generate` 重新生成工程。
- **严禁将个人签名信息提交到仓库**：`project.yml` 不设置个人签名，`Config/Base.xcconfig` 中 `DEVELOPMENT_TEAM` 必须保持为空，绝不提交任何人的 Team ID、证书、私钥或描述文件；本地真机调试的个人 Team ID / 自定义 Bundle ID 必须写入被 `.gitignore` 忽略的 `Config/Local.xcconfig`（参考 `Config/Local.xcconfig.example`）。
- **CI 保持无签名产出**：GitHub Actions（`.github/workflows/build.yml`，`macos-26`）通过 `xcodebuild` 命令行参数（`CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""`）显式关闭签名，产出未签名 `.ipa`（artifact `PostShot-ipa`）供设备端 SideStore 自签，CI 绝不接触苹果证书、私钥或描述文件。
- **系统与方向约束**：部署目标保持 **iOS 18.0+**，仅支持竖屏（`UIInterfaceOrientationPortrait`）；`TARGETED_DEVICE_FAMILY` 保留 `1,2`（同时兼容 iPhone 与 iPad）。
- **代码规范**：
  - 小文件优于大文件：单文件控制 `< 400` 行，单函数控制 `< 50` 行。**严禁用分号 `;` 压行规避 400 行限制**，接近上限时按职责拆分子文件或扩展。
  - 算法与状态机保持纯函数、与 UI/Photos 框架解耦，便于在无真机无相册的 CI 上做单元测试。
  - 显式错误处理，禁止静默吞错。
  - 所有 Swift 源文件首行必须保留 `// SPDX-License-Identifier: AGPL-3.0-or-later`。

## 核心架构与避坑铁律

### 1. 无 App Group 架构（本地回环 TCP + 静音保活）
- 免费 Apple ID 侧载下 **App Group 容器恒为 `nil`**，切勿重新引入 App Group 共享容器或 `.entitlements` 依赖。
- 扩展与主 App 跨进程传帧统一走本地回环 TCP（`Shared/FrameBridge.swift`，`127.0.0.1:52890`）与二进制长度前缀分帧协议（`Shared/FrameProtocol.swift`）。
- `FrameBridgeTransport` 监听端**必须**同时设置 `requiredInterfaceType = .loopback` 与 `requiredLocalEndpoint` 严格绑定回环接口，接入时还要校验对端回环地址。真机额外设置 `acceptLocalOnly = true`，模拟器上该选项可能在接入回调之前重置连接。控制帧独立限制上限为 `4096` 字节（`maxControlPayloadSize`），帧载荷上限 `32 MiB`；`CaptureFrameStore` 设置帧池上限保护（最多 `300` 帧 / `512 MiB`）。
- 主 App 通过 `Sources/Utils/AudioKeepAlive.swift` 播放运行时生成的静音 PCM（配合 `Info.plist` 中的 `UIBackgroundModes: audio`），在切出 App 录制时维持后台监听。

### 2. Broadcast Extension 内存红线（~50MB 硬上限）
- `BroadcastExtension/`（`SampleHandler`、`FrameEncoder`、`FrameBridgeClient`）常驻内存受系统 ~50MB 硬限制，**严禁在扩展内累积全分辨率帧或执行拼接**。
- `Shared/BroadcastFrameEncoder.swift` 复用禁用中间缓存的软件 `CIContext`（`workingFormat: CIFormat.RGBA8`、`cacheIntermediates: false`）：签名直接渲染到 `.L8` 64×64 灰度缓冲（无中间 `CGImage`/`CGContext`），关键帧通过 `jpegRepresentation` 直出 `quality = 0.95` sRGB JPEG；收尾与时间戳协调等纯逻辑位于 `Shared/BroadcastTailCoordinator.swift`，便于单测。
- 每帧经 `Shared/FrameSelector.swift` 粗筛后才编码流式发送并立即释放；`FrameBridgeClient` 控制在途上限（最多 `3` 帧，累计预算 `8 MiB`，空队列允许单个超预算帧）防止 TCP 背压堆积。
- 主 App 侧由 `FrameBridgeServer` / `FrameBridgeTransport` 接收、经 `CaptureStartGate` 门控（过滤切屏/倒计时/前台帧），并直接落盘到 `CaptureFrameStore`（`temporaryDirectory` 帧池），仅在内存中保留轻量签名供下游按需补帧。

### 3. 拼接与画质管线（`Sources/Stitching/`）
- **规范化与校验**：`ImageNormalizer` 统一 EXIF 方向与 sRGB 像素格式；`StitchInputValidator` 做前置维度与有效性校验。
- **固定栏检测**：`FixedBarDetector` / `FixedBarScanning` 负责离群帧过滤、竖屏灵动岛状态带跳过、毛玻璃栏检测与平坦背景回缩，避免误裁聊天留白或保留重复标题栏。
- **重叠检测**：`PixelBuffer`（64 列水平边缘特征抑制固定壁纸）→ `OverlapDetector`（全图重复帧预检 + 一维粗筛 + `vDSP` 二维 NCC，覆盖高重叠微移区间，零拷贝切片访问与 NaN/方差零值防护）。
- **图解析与排序**：`ScreenshotSequenceOrderer` 自动恢复截屏顺序并剔除孤立离群帧；`ScrollDirectionResolver` 负责双向滚动方向投票、重度折返拒绝与轻微回滚纠序；`StitchGraphResolver`（含 `+Finalize` 与 `+Pool` 扩展）自动跳过断档离群帧并从 `CaptureFrameStore` 按需补帧。
- **合成与细节清理**：
  - `ImageCompositor` 必须采用**中点硬拼接（禁止羽化混合）**，避免高对比界面接缝出现白线/重影；拼接前需将测量重叠值按 `commonWidth` 缩放至公共宽度空间；设置 `320 MiB` 位图内存上限（`maxBitmapBytes`）；支持眉头三档（`HeaderKeepMode`：`none` / `navBarOnly` / `full`）与底栏保留策略。
  - `ScrollIndicatorRemover` 采用双侧边距夹击判据消除右侧竖向滚动条，防止误伤右侧聊天头像或气泡。

### 4. 隐私打码 Fail-Closed 与大图内存规范
- **Fail-Closed 导出**：导出渲染统一走 `MarkupExportRenderer.renderOrThrow(baseImage:markup:)`，画布超限（`256 MiB` 上限）或上下文创建失败时显式抛错，**禁止 fail-open 回退返回未打码原图**。
- **局部 Patch 滤波**：`RedactImageProcessor` 必须采用局部 patch 裁剪与条带分块（strip tiling）执行 `CIPixellate` / `CIGaussianBlur`，规避 16,384 px Metal 纹理上限与整图渲染 OOM。
- **坐标重映射**：对已拼接长图执行二次首尾裁剪并重合成后，必须调用 `EditorMarkupState.remapVertically(oldHeight:newHeight:deltaTopPixels:)` 重映射 `strokes` / `stickers` / `autoRedactRegions` 归一化坐标，防止打码框与标注错位。
- **聊天上下文门控**：`AutoRedactTextClassifier` / `AutoRedactDetector` 对昵称与顶部标题启用聊天上下文门控（微信群昵称 / QQ 角色头衔剥离 / 居中顶部标题栏识别），防止非聊天页面误杀普通标题或标签。
- **离线识别与复核**：`EditorRedactController` 调用 `AutoRedactDetector` 按条带执行 Vision 识别，并用 NaturalLanguage 辅助人名判断。识别失败的条带必须提示用户复查，不能把扫描失败当作没有敏感内容。
- **标注与导出**：`EditorMarkupState` 记录笔迹、文字贴纸、打码和美化参数，`EditorUndoStack` 保存编辑快照。`ImageExporter` 对长图 PDF 按页裁切，`PDFExportDocument` 写入文件；`PhotoSaver` 仅处理图片，清理原图只使用实际拼入结果的资源标识符。

## 常用构建与验证命令

```bash
# 1. 生成 Xcode 工程（增删文件或修改 project.yml 后必跑）
xcodegen generate

# 2. 动态挑选已安装模拟器并运行单元测试（iPad 布局建议另选 iPad 模拟器验证）
DEVICE=$(xcrun simctl list devices available | grep -oE 'iPhone [1-9][0-9]*[^(]*' | head -1 | xargs)
xcodebuild test -project PostShot.xcodeproj -scheme PostShot \
  -destination "platform=iOS Simulator,name=${DEVICE:-iPhone 17}"

# 3. CI 同款未签名 Release 构建（验证不破坏无签名约束）
xcodebuild -project PostShot.xcodeproj -scheme PostShot \
  -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
```

- **测试与构建配置**：`PostShotTests` 同时运行 XCTest 和 Swift Testing。参数矩阵使用 `@Test(arguments:)`，修改共享静态状态的测试使用 `@Suite(.serialized)` 并在 `defer` 中恢复。`Tests/TestSupport/` 提供合成图像、可控时钟和隔离的 UserDefaults；回环测试使用动态端口，不依赖真实相册。
- **Release 构建**：在 `project.yml` 中关闭代码覆盖率插桩（`ENABLE_CODE_COVERAGE=NO`、`CLANG_COVERAGE_MAPPING=NO`）并启用符号剥离（`DEPLOYMENT_POSTPROCESSING=YES`、`STRIP_INSTALLED_PRODUCT=YES`、`STRIP_SWIFT_SYMBOLS=YES`）。

## License

`GNU AGPL-3.0-or-later`。任何分发（含修改后的衍生版本）必须以相同许可证开放完整源码。
