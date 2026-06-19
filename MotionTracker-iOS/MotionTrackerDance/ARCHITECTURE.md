# MotionTrackerDance iOS 架构梳理

> 基于 2026-06-19 的仓库代码、Xcode target 配置和模拟器测试结果。

## 1. 结论摘要

MotionTrackerDance 是一个面向本地视频的 SwiftUI 单体应用，核心能力包括：

1. 从多人视频中检测、选择并追踪某个人，生成单人聚焦视频。
2. 对练习视频和参考视频做姿态提取、DTW 对齐和多维度评分。
3. 生成 SwiftUI 结果页、HTML 报告和左右并排对比视频。

当前架构接近轻量 MVVM：

- `Views` 负责页面、导航和交互。
- `VideoProcessor`、`DanceCompareViewModel` 负责页面状态机和流程编排。
- `SinglePersonClipExporter`、`DanceComparisonVideoServices`、`PoseDetectionService` 负责 Vision/AVFoundation 平台能力。
- `DanceCoach`、`DTWMatcher`、`AngleCalculator` 负责纯算法。
- `Models` 负责跨层数据结构。

工程包含一个 App target 和一个单元测试 target，没有 Swift Package、CocoaPods 或后端依赖。App 与测试 target 均可成功构建，核心算法和视频回归基线已有自动化覆盖。

## 2. 工程状态

| 项目 | 当前值 |
| --- | --- |
| UI | SwiftUI |
| 最低系统 | iOS 16.0 |
| Swift | Swift 5 mode |
| Target | `MotionTrackerDance` |
| Bundle ID | `com.minddock.MotionTrackerDance` |
| 设备 | iPhone + iPad |
| 外部包 | 无 |
| 测试 target | `MotionTrackerDanceTests` |
| 主 target Swift 文件 | 28 |
| 磁盘 Swift 文件 | 28 |

主要 Apple 框架：

- `SwiftUI`：页面和状态驱动 UI
- `AVFoundation` / `AVKit`：视频读取、导出、合成、播放
- `Vision`：人体矩形检测、人体姿态检测、目标人物连续追踪
- `CoreImage`：逐帧图像变换和裁剪
- `Accelerate`：均值、方差、点积等向量计算
- `Photos` / `PhotosUI`：选择和保存视频
- `WebKit`：HTML 报告预览

权限声明：

- 相册读取
- 相册写入

## 3. 目录和 target 边界

```text
MotionTrackerDance/
├── MotionTrackerDance.xcodeproj/
├── MotionTrackerDance/
│   ├── MotionTrackerDanceApp.swift
│   ├── Models/
│   │   ├── Keypoint.swift
│   │   ├── PoseResult.swift
│   │   ├── DanceSequence.swift
│   │   ├── ComparisonResult.swift
│   │   └── ProcessedVideo.swift
│   ├── Core/
│   │   ├── AngleCalculator.swift
│   │   ├── DTWMatcher.swift
│   │   ├── DanceCoach.swift
│   │   └── VideoCoordinateTransform.swift
│   ├── Services/
│   │   ├── AVAssetExportSession+Async.swift
│   │   ├── PoseDetectionService.swift
│   │   ├── VideoProcessingService.swift
│   │   ├── VideoProcessingSupport.swift
│   │   ├── DanceComparisonVideoServices.swift
│   │   ├── HTMLReportGenerator.swift
│   │   ├── DanceCompareViewModel.swift
│   │   ├── HistoryStore.swift
│   │   ├── TemporaryFileStore.swift
│   │   ├── VideoProcessor.swift
│   │   └── SinglePersonClipExporter.swift
│   ├── Views/
│   │   ├── ContentView.swift
│   │   ├── DanceCompareView.swift
│   │   ├── DetailedReportView.swift
│   │   ├── VideoPicker.swift
│   │   ├── VideoPlayerView.swift
│   │   ├── HistoryView.swift
│   │   └── SinglePersonClipView.swift
│   └── Resources/
│       ├── Assets.xcassets
│       ├── Info.plist
│       └── PrivacyInfo.xcprivacy
└── MotionTrackerDanceTests/
    ├── MotionTrackerDanceTests.swift
    └── SyntheticVideoRegressionTests.swift
```

当前磁盘中的 28 个 Swift 文件均属于 App target，没有游离的实验 Swift 文件。

## 4. 当前运行时架构

```mermaid
flowchart TD
    App["MotionTrackerDanceApp"] --> Root["ContentView / TabView"]

    Root --> ClipView["SinglePersonClipView"]
    Root --> CompareView["DanceCompareView"]
    Root --> History["HistoryView"]

    ClipView --> Processor["VideoProcessor"]
    CompareView --> CompareVM["DanceCompareViewModel"]

    CompareVM --> Normalizer["VideoNormalizationService"]
    CompareVM --> PoseFrames["PoseFrameExtractionService"]
    CompareVM --> Composer["ComparisonVideoComposer"]
    CompareVM --> Coach["DanceCoach"]
    CompareVM --> HTML["HTMLReportGenerator"]
    CompareVM --> HistoryStore

    Processor --> Vision
    Processor --> AVF
    Processor --> ClipExporter["SinglePersonClipExporter"]
    ClipExporter --> Vision
    ClipExporter --> AVF
    Processor --> VideoService["VideoProcessingService（相册保存）"]
    Normalizer --> AVF["AVFoundation / CoreImage / Photos"]
    Composer --> AVF
    PoseFrames --> PoseService["PoseDetectionService"]
    PoseService --> Vision["Vision"]

    Coach --> Angle["AngleCalculator"]
    Coach --> DTW["DTWMatcher"]
    Coach --> Models["DanceSequence / ComparisonResult"]
```

入口非常薄：

```text
    MotionTrackerDanceApp
  -> ContentView
    -> TabView
      -> 单人剪辑
      -> 舞蹈对比
      -> 记录
```

每个主功能页面自己创建 `@StateObject`，没有全局 store、依赖注入容器或跨 Tab 数据总线。

## 5. 页面层

### 5.1 `ContentView`

根页面是三个 Tab：

- `SinglePersonClipView`：多人检测、点击选择、全时轴追踪和单人成片
- `DanceCompareView`：练习视频与参考视频比对
- `HistoryView`：持久化评分记录，并可回看已缓存的练习视频

`InteractiveTimelineView` 也定义在该文件中，实际供舞蹈对比结果页使用。

### 5.2 `SinglePersonClipView`

页面由独立的 `VideoProcessor` 驱动，状态机为：

```text
idle
  -> loading
  -> selecting
  -> selected
  -> processing
  -> completed
```

选择阶段通过 `VNDetectHumanRectanglesRequest` 按当前播放帧持续更新所有人物框；点击命中后锁定 Track ID，只有此时“Start Tracking”按钮才可用。开始后由 `SinglePersonClipExporter` 以选择点为中心向前、向后追踪整个时间轴，使用 `VNTrackObjectRequest` 持续更新目标，并定期用人体检测校验和重定位。

视频由 `UIViewRepresentable + AVPlayerLayer` 以 `.resizeAspect` 渲染。`VideoCoordinateTransform` 使用可逆 `CGAffineTransform` 将 Vision 左下角归一化坐标映射到去除黑边后的实际视频区域，触摸点使用同一矩阵的逆矩阵返回 Vision 坐标。

导出阶段会：

- 将置信度不足、被遮挡或离开画面的帧标记为无效。
- 把连续有效帧合并为源视频时间段，并无缝拼接视频和音频。
- 按人物框 1.2x 安全范围生成稳定宽高比的逐帧裁剪矩阵。
- 输出 H.264 MP4，并提供预览、统计、分享和保存到相册。

原有的 `CropPersonView` 和 `CropPersonViewModel` 已删除，其上传、点选、追踪、裁剪、预览、分享和保存能力统一由本页面提供。

### 5.3 `DanceCompareView`

页面状态机：

```text
selectPractice
  -> selectReference
  -> processing
  -> results
```

结果页展示：

- 五维综合得分
- 总结和主要问题
- 问题时间轴
- HTML 报告分享
- 左右并排视频
- 详细报告

页面提供舞种选择控件，并将所选舞种传入评分权重。

### 5.4 `DetailedReportView`

使用原生 SwiftUI 展示关节分数、五维反馈、问题片段和训练建议，同时嵌入 `WKWebView` 再显示一遍 HTML 报告。

### 5.5 `VideoPicker`

优先使用 `PHAsset` 获取 `AVAsset`，失败时回退到 `loadFileRepresentation`，并将安全作用域中的文件复制到临时目录。

当前限制：

- 最大 2 GB
- 最长 5 分钟
- 错误只打印到控制台，不能反馈给调用页面
- 临时文件按统一前缀管理，App 启动时清理超过 24 小时的文件

## 6. 状态和编排层

### 6.1 `VideoProcessor`

持有单人视频剪辑流程的页面状态，并串联：

```text
VideoPicker
  -> 当前帧多人检测
  -> 用户点选目标
  -> 全时间轴双向追踪
  -> SinglePersonClipExporter
  -> 预览 / 分享 / 保存到相册
```

### 6.2 `DanceCompareViewModel`

持有比对流程状态，并串联：

```text
validate single person
  -> extract reference poses (最多 10 FPS)
  -> extract practice poses
  -> DanceCoach.compare
  -> DanceCoach.generateReport
  -> HTMLReportGenerator.generate
  -> HistoryStore.save
  -> normalize
  -> ComparisonVideoComposer.createSideBySideVideo
```

所有步骤顺序执行，支持取消和分阶段真实进度。失败后回到参考视频选择页并显示错误。

## 7. 视频处理链路

单人剪辑由 `VideoProcessor + SinglePersonClipExporter` 负责。舞蹈对比的视频能力已经拆为 `VideoNormalizationService`、`PoseFrameExtractionService` 和 `ComparisonVideoComposer`；`VideoProcessingService` 在当前闭环中只被 `VideoProcessor` 用于保存成片到相册。

### 7.1 多人检测

```text
AVPlayerItemVideoOutput 当前播放帧
  -> VNDetectHumanRectanglesRequest
  -> 过滤低置信度和无效框
  -> 映射到 aspect-fit 实际视频区域
  -> 展示可点击人物框
```

用户点击人物框后，`VideoProcessor` 保存选择时刻、目标 bbox 和本次任务内的 Track ID。

### 7.2 正式单人追踪

```text
选择时刻
  -> VNTrackObjectRequest 向视频末尾追踪
  -> VNTrackObjectRequest 向视频开头追踪
  -> 周期性人体检测校验和重定位
  -> 合并为完整时间轴 TrackSample
```

低置信度、遮挡或离屏样本会标记为无效，不会直接沿用到最终成片。

### 7.3 动态裁剪

`SinglePersonClipExporter` 先将连续有效样本合并为源时间段，再逐帧生成稳定裁剪：

- 应用视频首选方向变换
- 将 Vision bbox 转成视频像素坐标
- 按人物范围增加 1.2x 安全边距
- 根据 Full Frame / Standard / Focused / Tight Focus 计算目标取景
- 对相邻裁剪中心和尺寸做平滑
- 跳过无效时间段并拼接对应音频
- 使用 H.264 输出 MP4

### 7.4 标准化

评分完成后，两个视频并行标准化为：

- 30 FPS
- 720 高度
- 宽度按原比例计算
- 保留各自完整时长和音频

方法注释提到对齐时长，但实现没有真正裁成相同时长。

### 7.5 姿态抽帧

按 `min(nominal FPS, 10 FPS)` 采样，通过 `AVAssetImageGenerator` 解码，然后用 Vision 提取单人姿态。分析前会在五个时间点抽样检查多人场景。

检测失败的帧会保留空姿态占位，以维持原始帧号和时间戳映射。

### 7.6 左右并排视频

合成视频取两者较短时长：

- 参考视频放左边
- 练习视频放右边
- 使用练习视频音频
- 输出 30 FPS

合成过程优先使用 DTW 路径中的参考与练习时间戳读取对应帧，旧历史数据缺少时间戳时才回退到 30 FPS 帧索引。

## 8. 姿态和数据模型

### 8.1 Vision 映射

`PoseDetectionService` 使用：

- `VNDetectHumanRectanglesRequest`：多人矩形
- `VNDetectHumanBodyPoseRequest`：单人姿态

项目注释称“19 到 33 点映射”，实际标准名称字典写入 17 个关键点：

- 鼻、双眼、双耳
- 双肩、双肘、双腕
- 双髋、双膝、双踝

Vision 的 `neck` 和 `root` 没有写入 `Keypoint`，也没有真正构造 33 点模型。

### 8.2 模型关系

```text
Keypoint[]
  -> PoseResult（单帧）
  -> AngleCalculator
  -> angleHistories + postureHistories
  -> DanceSequence（整段视频）
  -> DanceCoach
  -> ComparisonResult
  -> EvaluationReport
```

`ComparisonResult` 是算法原始结果，`EvaluationReport` 是面向用户的解释层。

需要注意项目存在两个“总分”：

- `ComparisonResult.overallScore`：带视觉噪声容差的关节 DTW 相似度；关节数量充足时会忽略一个最低异常值，避免遮挡或误追踪决定整段表现。
- `EvaluationReport.overallScore`：整体表现加权分。动作标准度 15%、发力质量 25%、动作幅度 15%、舞蹈质感 25%、节奏同步 20%。

“舞蹈质感”由动作连续性、发力曲线纹理和身体稳定控制共同构成，不要求练习者逐帧复制参考视频的每个关节角度。

UI 首页显示的是后者。

## 9. 核心算法

### 9.1 `AngleCalculator`

从二维关键点计算八个关节角：

- 左右肘
- 左右肩
- 左右膝
- 左右髋

同时计算头部倾斜、身体倾斜、肩倾斜、髋倾斜等体态指标。

### 9.2 `DTWMatcher`

能力包括：

- DTW 距离
- DTW 回溯路径
- 每个对齐点的角度偏差
- 距离转 0-100 分
- 平滑度
- 相对稳定性
- 节奏相关性

时间复杂度和空间复杂度最坏仍为 `O(n*m)`。当前比较调用使用序列长度 15% 的 Sakoe-Chiba window，并在视频姿态提取阶段限制到最多 10 FPS，但还没有分块或流式处理。

### 9.3 `DanceCoach`

比对输出包含：

1. 八关节 DTW 得分
2. 节奏相关性和快慢判断
3. 一阶速度、加速度、Jerk、发力和制动分析
4. 关节活动范围 ROM
5. 体态稳定性
6. 问题片段定位
7. 文本训练建议

`GenreWeights` 提供 Hiphop、Jazz、K-pop、编舞四套发力权重，UI 可以在分析前选择舞种。发力四个子维度先各自归一化，再按舞种权重聚合；重点关节只提高报告聚合占比，不会降低单关节满分。

### 9.4 报告生成

`HTMLReportGenerator` 输出字符串形式的 HTML。

当前 HTML 引用了远程 Chart.js CDN，但没有实际创建 Chart.js 图表，因此：

- 无网络时会请求失败
- 即使网络正常，也不会出现图表
- 报告并非真正自包含

`ShareLink` 分享的是 HTML 字符串，不是 `.html` 文件附件。

## 10. “单人视频剪辑”模块

以下模块已经进入 App target，并作为根 Tab 的默认页面：

```text
SinglePersonClipView
  -> VideoProcessor
  -> VideoCoordinateTransform
  -> SinglePersonClipExporter
```

当前能力：

- 当前播放帧多人检测与动态边界框
- 视频画面点击命中测试
- `VNTrackObjectRequest` 连续追踪
- 边界框指数平滑
- Full Frame / Standard / Focused / Tight Focus 输出取景比例
- Aspect-fit 黑边剔除和可逆坐标矩阵
- 视频滑动、播放、暂停和前后查找
- 1.2x 安全边距单人裁剪
- 遮挡和离屏帧剔除
- MP4 预览、分享和保存

该模块已经覆盖多人视频上传、目标点选、全视频追踪和单人成片闭环，但没有接入舞蹈评分流程。

## 11. 当前剩余风险

已解决的正确性问题包括缺失关节零填充、关节结果错配、问题片段时间定位、不同帧率映射，以及检测失败帧丢失时间信息。当前剩余风险为：

1. DTW 仍使用完整 `n*m` 矩阵，长视频内存增长明显。
2. 输入虽限制到最长 5 分钟、姿态提取限制到最多 10 FPS，但接近上限的视频仍会线性增加分析时间和结果内存，目前没有分块策略。
3. `VideoProcessingService` 保留了一批旧检测、裁剪和追踪方法；当前闭环只调用其相册保存能力，后续可删除或迁移未使用代码。
4. 错误提示尚未统一，本地化资源也未集中管理。
5. 自动视频样例验证媒体时间、方向和人物连续性；Vision 对真实人体遮挡的效果仍需按 `REGRESSION_TESTS.md` 做真机回归。
6. 当前安装的 iOS 26.0/26.4 Simulator runtime 缺少 `cnn_human_pose.espresso.weights`，无法执行 `VNDetectHumanBodyPoseRequest`；App 会快速给出真机验证提示，真实舞蹈评分需在设备上运行。

## 12. 建议的目标架构

短期不需要拆成多个 Swift Package，但建议先按 feature 和能力边界重组：

```text
App/
Features/
  SinglePersonClip/
    SinglePersonClipView
    VideoProcessor
  DanceComparison/
    DanceCompareView
    DanceCompareViewModel
    DetailedReportView
  History/
Domain/
  Models/
  PoseAnalysis/
    AngleCalculator
    DTWMatcher
    DanceCoach
Platform/
  Video/
    VideoReader
    VideoNormalizer
    PersonTracker
    VideoCropper
    ComparisonVideoComposer
  Vision/
    PoseDetector
    HumanDetector
  Photos/
    PhotoLibraryService
Reporting/
  EvaluationReportBuilder
  HTMLReportRenderer
Persistence/
  ComparisonHistoryStore
Shared/
  Geometry/
```

推荐依赖方向：

```text
View
  -> ViewModel
  -> Use Case / Coordinator
  -> Protocol
  -> Platform implementation or Domain algorithm
```

ViewModel 不应直接知道 Vision、AVFoundation 的具体实现。

## 13. 改造状态

已完成：

1. 建立测试 target，并覆盖坐标、角度、DTW、缺失关键点和时间映射。
2. 修正问题片段时间定位、关节错配、缺失值和不同 FPS 对齐。
3. 增加舞种选择、取消、真实进度、历史练习视频、临时文件清理和 HTML 文件分享。
4. 删除未使用的 `ComparisonCoordinator`，提取共享视频处理辅助函数。
5. 增加横竖屏、24/60 FPS、多人交叉和遮挡的自动回归基线。

下一阶段：

1. 按 `REGRESSION_TESTS.md` 持续积累真实人体视频验证记录。
2. 为长视频增加时长限制、降采样或分块策略。
3. 清理 `VideoProcessingService` 中当前闭环未调用的旧追踪和裁剪实现。
4. 增加单人导出真实多人交叉、长遮挡和快速出入画的真机样例。

## 14. 构建验证

已使用以下环境验证当前 target：

```text
Xcode 26.4.1
iOS Simulator 26.4
Debug
CODE_SIGNING_ALLOWED=NO
```

结果：

```text
BUILD SUCCEEDED
41 tests, 0 failures
TEST SUCCEEDED
```

该结果证明 Xcode target 中的 28 个 Swift 源文件可以编译；自动化测试覆盖核心算法、坐标转换、媒体方向/FPS 和人物连续性，但仍不代表 Vision 视频算法已经通过完整真机样例集验证。
