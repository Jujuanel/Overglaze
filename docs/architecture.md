# 架构

Overglaze 是 SwiftUI 菜单栏 App（`MenuBarExtra` + 设置 `Window`）。它在目标 App 的 Dock 图标上方盖一个透明面板，面板里画「原图标 + 用量叠加」。设计规范见 [design/](design/)，各 App 的取数方式见 [usage-sources.md](usage-sources.md)。

## 模块

| 目录 | 职责 |
|---|---|
| `App/` | `AppModel`：持有长期存在的对象，启动一次；`Updater` 封装 Sparkle 的自动更新（见 [release.md](release.md)） |
| `Dock/` | `DockTracker` 定位 Dock 图标；`OverlayController` 管理每个 App 的叠加面板；`OverlaySpace` 把面板放进 Dock 的 Space |
| `Rendering/` | `IconRenderer` 用 Core Graphics 画图标和叠加；`IconAnimator` 把当前状态缓动到目标状态；`Palette` 定义水色和不透明度 |
| `Model/` | `Settings` 是用户设置和目标 App 列表；`Usage` 定义窗口、额度池、余额、读数，以及「显示哪个额度」和余额分档的规则；`UsageStore` 调度各 Provider、处理账号切换并保存读数；`DeepSeekMonitor` 管 DeepSeek Harness 的各个余额池（同一账户的凭据合为一个）、它们的查询和 Dock 显示哪个池 |
| `Providers/` | 每个 App 一个 Provider，产出 `UsageSnapshot`；`DeepSeekSessions` 增量读 DSH 的对话日志（多帧 zstd 流式解码），`BlockYAML` 读块结构的 YAML，`FileEvents` 封装 FSEvents，`HTTPDate` 解析响应的 `date` 头 |
| `UI/` | 菜单栏面板、设置窗口；`LiveIconView` 和 Dock 叠加共用同一套渲染器和动画 |
| `Vendor/zstd/` | 单文件 zstd 解码器，用来解压 Claude Desktop 的缓存和 DSH 的对话日志 |

## 数据流

Provider → `UsageSnapshot` → `UsageStore`（读数存进 `UserDefaults` 的 `lastSnapshot.<app>`，启动时先显示它）→ `Usage` 和 `Settings` 算出 `IconTarget` → `IconAnimator` → `IconRenderer` → `OverlayPanel`。按窗口限额的 App 从额度池算，余额类 App 从余额算（`IconTarget.make(app:store:…)` 统一入口）。

`UsageStore` 调度本机数据源（落盘数据、本地服务），按 60 秒间隔和各种时机读取。官方接口直连的 DeepSeek Harness 交给 `DeepSeekMonitor`：每个余额池单独按自己的时机查询，读数、上次查询时间、429 冷却、最近使用的路由和同一账户的判断结果持久化在 `UserDefaults` 的 `deepseek.*`；它把 Dock 显示的池的状态和读数交回 `UsageStore`，作为该 App 的状态和读数。`FileEvents` 监听 `~/.dsh/`，据此发现凭据和路由的变化，并增量读取对话日志，判断一轮对话结束和最近使用的路由。设置里选定的池由 `AppModel` 传给 `DeepSeekMonitor.selection`。

`AppModel` 把设置中打开的 App 交给 `UsageStore.track` 和 `DockTracker.track`；关闭的 App 不读取、不追踪，`OverlayController` 也不为它保留叠加面板。

`UsageStore.now` 是唯一的显示时钟，每 30 秒和每次有新读数时前进。Dock 叠加、设置窗口的预览图标、菜单栏面板、应用页都按它算倒计时和过期归零，不各自计时。

## Dock 叠加

- **定位**：用辅助功能读 Dock 的 `AXList`，取每个 `AXApplicationDockItem` 的 URL 和位置。Dock 不发移动通知，所以靠轮询；轮询频率随场景切换，具体见 `DockTracker` 的类型注释。AX 框到图标主体的几何换算也在 `DockTracker` 里，误差为 0 物理像素。
- **面板**：每个打开的目标 App 一个透明、点击穿透的 `OverlayPanel`，窗口层级比 Dock 高一级。面板始终在屏幕上，隐藏只把透明度设为 0。
- **Space**：用 SkyLight 私有函数把面板移进 Dock 自己的 Space，切换桌面和打开调度中心时面板跟着 Dock 走。Dock 重启后重新迁入；加入失败时，退回自建的 SkyLight Space，再不行退回普通 Space。
- **不画的时机**：
  - 图标跳动或 App 正在启动时隐藏，静止 1.5 秒后淡入。
  - Dock 重排时隐藏，位置静止 0.1 秒后在新位置淡入。
  - 当前 Space 是全屏 App 时不画（`SLSSpaceGetType` 为 4）。

## 渲染

- 每帧用 Core Graphics 画成位图，交给面板的图层显示；只在目标外观变化时重绘。
- 只有在有图标处于动画中时才运行 display link，帧率 24 fps，动画结束即停。水下图层、百分比标签和倒计时横条都缓存成图像，每帧只重画水面。
- 读数据的函数标为 `@concurrent`，在后台执行。
- 性能基线（Release 构建，两个图标在显示）：内存约 20 MB；目标 App 在后台运行时 CPU 约 0.9%，都没运行时接近 0；水面动态为「持续」时约 7%。
