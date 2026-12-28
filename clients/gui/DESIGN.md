---
version: alpha
name: SuperAgent Calm Workbench
description: ChatGPT-inspired tonal minimalism adapted for SuperAgent's asynchronous multi-role coding-agent control plane (Desktop, Web, and Mobile).
---

# SuperAgent GUI Design System

## Overview

SuperAgent GUI 的视觉基调参考 **ChatGPT macOS 原生客户端的平静阅读舱（Calm Editorial Workspace）**，并针对多角色异步 Agent 控制面（主会话 Router、多角色协作、工单与计划、按需右侧工作区）进行克制适配。

界面像一本摊开在工作台上的干净笔记本，而不是堆满仪表与线框的传统后台：左侧栏是安静的目录抽屉，中间是唯一聚焦的居中阅读列与悬浮输入胶囊，右侧工作区（任务、产物、文件、终端）默认收起、随用随开。页面不靠 1px 深灰边框去“画格子”，而是靠微妙的表面明度差建立空间层次；AI 与角色的回复直接以开放式文档流落在画布上，让代码、表格、决策与多轮讨论成为绝对主角。

所有视觉决策同时服务于 **Light（暖白画布 + 浅灰侧栏）** 与 **Dark（低眩光炭灰画布 + 深黑侧栏）** 双模式，并在 macOS 桌面端通过透明沉浸标题栏消除系统窗口割裂感。

## Colors

```yaml
colors:
  primary: "#0D0D0D"
  on-primary: "#FFFFFF"
  secondary: "#5D5D5D"
  tertiary: "#595959"
  status-success: "#0B7259"
  status-warning: "#92400E"
  status-attention: "#E5484D"
  status-live: "#0B7259"
  status-danger: "#B91C1C"
  status-danger-on-dark: "#F87171"
  light:
    sidebar: "#F9F9F9"
    canvas: "#FFFFFF"
    panel: "#FAFAFA"
    elevated: "#FFFFFF"
    user-bubble: "#F4F4F4"
    card: "#F8F8F8"
    soft-card: "#F4F4F5"
    code-bg: "#F7F7F8"
    code-header: "#EFEFF1"
    hover: "#F2F2F2"
    active: "#EBEBEB"
    text-primary: "#0D0D0D"
    text-secondary: "#5D5D5D"
    text-tertiary: "#595959"
    action-bg: "#0D0D0D"
    action-fg: "#FFFFFF"
    action-disabled-bg: "#F0F0F0"
    action-disabled-fg: "#666666"
    link: "#1D4ED8"
    danger-surface: "#FEF2F2"
    danger-text: "#B91C1C"
  dark:
    sidebar: "#171717"
    canvas: "#212121"
    panel: "#1B1B1B"
    elevated: "#2F2F2F"
    user-bubble: "#2F2F2F"
    card: "#282828"
    soft-card: "#262626"
    code-bg: "#0D0D0D"
    code-header: "#1C1C1E"
    hover: "#262626"
    active: "#2E2E2E"
    text-primary: "#ECECEC"
    text-secondary: "#B4B4B4"
    text-tertiary: "#ADADAD"
    action-bg: "#FFFFFF"
    action-fg: "#0D0D0D"
    action-disabled-bg: "#383838"
    action-disabled-fg: "#A8A8A8"
    link: "#60A5FA"
    danger-surface: "#3B181A"
    danger-text: "#FCA5A5"
```

色彩体系采用 **中性灰度分层 + 高对比黑白主动作 + 极度克制的语义点缀**：

- **三层中性表面**：浅色模式用侧栏 `{colors.light.sidebar}`、主画布 `{colors.light.canvas}` 与右侧工作区 `{colors.light.panel}` 区分功能区；深色模式用 `{colors.dark.sidebar}`、`{colors.dark.canvas}` 与 `{colors.dark.panel}` 形成沉静层次，避免纯黑（`#000000`）带来的高对比眩光。
- **高对比单色主动作**：核心发送按钮与主 CTA 使用 `{colors.light.action-bg}` / `{colors.dark.action-bg}` 纯黑与纯白反转，不引入额外的品牌彩色按钮，保持整体画面如纸墨般克制。
- **文字三级可读性**：正文与标题使用 `{colors.light.text-primary}` / `{colors.dark.text-primary}`；次级标签、导航默认态与过程步骤使用 `{colors.light.text-secondary}` / `{colors.dark.text-secondary}`；时间戳、占位提示与统计数字使用 `{colors.light.text-tertiary}` / `{colors.dark.text-tertiary}`，所有文本对背景均满足 WCAG AA（≥ 4.5:1）。
- **状态与角色色彩边界**：
  - 仅在需要人工拍板（`person/*`）、运行失败或 Hub 断联时使用 `{colors.light.danger-surface}` + `{colors.light.danger-text}`（深色对应 `{colors.dark.danger-surface}` + `{colors.dark.danger-text}`）。
  - 在线健康点与完成标记使用 `{colors.status-success}`；暂停或等待告警使用 `{colors.status-warning}`。
  - 多角色确定性色板（定义于 `@lib/features/shell/widgets/common/role_avatar.dart`）**仅用于圆形角色头像底色、首字母或极小徽标点缀**，严禁染成整条消息的底色或边框。
- **分隔线与边框色（纯实现常量，非组件 token）**：hairline 浅色 `#ECECEC` / 深色 `#2E2E2E`，subtle 边框浅色 `#E2E2E2` / 深色 `#383838`，focus 边框浅色 `#767676` / 深色 `#858585`，统一经 `AppVisualTokens` 读取。
- **工程落地**：所有颜色统一收敛至 `ThemeExtension`（`AppVisualTokens`）并与 `forui` `FColors` 协同注入，禁止在业务组件中散落硬编码透明度调色。

## Typography

```yaml
typography:
  display-welcome:
    fontFamily: PingFang SC
    fontSize: 26px
    fontWeight: 600
    lineHeight: 1.3
    letterSpacing: -0.02em
  headline-header:
    fontFamily: PingFang SC
    fontSize: 15px
    fontWeight: 600
    lineHeight: 1.35
    letterSpacing: -0.01em
  headline-md-h1:
    fontFamily: PingFang SC
    fontSize: 19px
    fontWeight: 700
    lineHeight: 1.35
    letterSpacing: -0.02em
  headline-md-h2:
    fontFamily: PingFang SC
    fontSize: 16.5px
    fontWeight: 600
    lineHeight: 1.38
    letterSpacing: -0.01em
  headline-md-h3:
    fontFamily: PingFang SC
    fontSize: 15px
    fontWeight: 600
    lineHeight: 1.42
  body-chat:
    fontFamily: PingFang SC
    fontSize: 14.5px
    fontWeight: 400
    lineHeight: 1.62
  body-ui:
    fontFamily: PingFang SC
    fontSize: 13.5px
    fontWeight: 500
    lineHeight: 1.4
  body-sm:
    fontFamily: PingFang SC
    fontSize: 13px
    fontWeight: 400
    lineHeight: 1.5
  label-md:
    fontFamily: PingFang SC
    fontSize: 12.5px
    fontWeight: 600
    lineHeight: 1.35
  label-sm:
    fontFamily: PingFang SC
    fontSize: 11.5px
    fontWeight: 500
    lineHeight: 1.35
  code-block:
    fontFamily: SF Mono
    fontSize: 13px
    fontWeight: 400
    lineHeight: 1.55
  code-header:
    fontFamily: PingFang SC
    fontSize: 11.5px
    fontWeight: 500
    lineHeight: 1.3
```

字体栈以中英混排基线对齐为第一优先级（详见 `@lib/core/platform/system_fonts.dart`）：

- **正文字体回退链**：`PingFang SC` → `Hiragino Sans GB` → `Microsoft YaHei` → `Noto Sans CJK SC` → `Source Han Sans SC` → `WenQuanYi Micro Hei`，避免中文、拉丁字符与带圈数字割裂到不同字体家族。
- **等宽字体回退链**：桌面与终端代码默认按平台选择 `SF Mono`（macOS / iOS）、`Cascadia Mono`（Windows）、`JetBrains Mono`（Linux），末尾始终追加 CJK 回退链以防中文注释出现豆腐块，并在「设置 → 外观」支持用户自定义字体与字号（`10px–24px`）。
- **编辑级阅读节奏**：对话正文采用 `{typography.body-chat}`（`14.5px` / `1.62` 行高），Markdown 块间距 `10px`，标题上留白大于下留白；元数据、时间戳与数字列表启用 `tabular-nums` 避免动态刷新抖动。
- **代码块与选区**：Markdown 代码块使用 `{colors.light.code-bg}` / `{colors.dark.code-bg}` 搭配独立 `{colors.light.code-header}` / `{colors.dark.code-header}` 顶栏（左侧 `{typography.code-header}` 语言名，右侧复制按钮）；正文渲染必须保持 `@lib/features/shell/uniform_selection_area.dart` 的跨行选区补全不变量。

## Layout

```yaml
spacing:
  unit: 4px
  xs: 4px
  sm: 8px
  md: 12px
  lg: 16px
  xl: 24px
  2xl: 32px
  header-height: 52px
  reading-max-width: 768px
  sidebar-default: 260px
  sidebar-min: 220px
  sidebar-max: 360px
  dock-default: 360px
  dock-min: 280px
  dock-max: 960px
  macos-traffic-lights-inset: 76px
  turn-gap: 32px
  compact:
    margin: 14px
    gutter: 12px
  medium:
    margin: 20px
    gutter: 16px
  expanded:
    margin: 24px
    gutter: 16px
```

布局以 **4px 基础网格**、**三栏齐平顶栏（`{spacing.header-height}`）** 与 **居中阅读列（`{spacing.reading-max-width}`）** 为核心骨架：

- **三栏职责与默认态**：
  1. **Left Sidebar（默认展开 `{spacing.sidebar-default}`）**：承载主会话 / 计划 / 看板 / 定时任务、项目列表与底部个人/设置入口；支持平滑折叠至 `0`，折叠后主舞台顶栏最左侧出现展开图标。
  2. **Center Stage（自适应，最小 `400px`）**：主对话流、工单对话流与底部悬浮 Composer 严格共享 `{spacing.reading-max-width}`（`768px`）居中宽度，外层滚动条贴靠主舞台右边缘，确保大屏下视线集中且全宽区域均可滚轮滚动。
  3. **Right Dock（默认收起，展开默认 `{spacing.dock-default}`）**：承载工作区（任务 / 产物 / 角色 / 上下文）、文件浏览与终端标签。**初次启动默认收起**以保持对话纯净聚焦，记住用户手动开关与拖拽宽度，可通过顶栏图标、`⌘K` 或「待你决定」提醒一键唤出。
- **三档响应式断点**（定义于 `@lib/features/shell/shell_layout_cubit.dart`）：
  - `expanded`（`>= 1024px`）：左栏 + 居中主舞台 + 按需右侧并排 Dock，栏间配备 `6px` 热区拖拽条（平时视觉为 `1px` hairline）。
  - `medium`（`600px–1023px`）：左栏（`248px`）+ 主舞台，右侧 Dock 以模态抽屉浮于右侧。
  - `compact`（`< 600px`）：底部导航栏 + 单栏列表/详情钻取，右侧 Dock 全屏覆盖。
- **macOS 原生沉浸式标题栏**（`@macos/Runner/MainFlutterWindow.swift`）：
  - 启用 `fullSizeContentView`、`titlebarAppearsTransparent = true`、`titleVisibility = .hidden`，让顶部 `{spacing.header-height}` Chrome 带直接延伸到窗口最上沿。
  - 当左栏展开时，左上角预留 `{spacing.macos-traffic-lights-inset}`（`76px`）安全区容纳系统红绿灯；当左栏收起或进入全宽设置页时，该安全区自动移交给主舞台顶栏左侧，确保「展开侧栏」按钮紧随红绿灯右侧且永不重叠。顶栏空白区支持拖拽移动窗口。

## Elevation & Depth

深度主要依靠 **表面明度层级（Tonal Layering）** 而非重边框或厚重阴影建立：

- **Level 0（沉底容器）**：左侧栏 `{colors.light.sidebar}` / `{colors.dark.sidebar}` 与右侧工作区 `{colors.light.panel}` / `{colors.dark.panel}`，零阴影，仅用极淡 `#ECECEC` / `#2E2E2E` 与主画布轻分隔。
- **Level 1（主阅读平面）**：主画布 `{colors.light.canvas}` / `{colors.dark.canvas}`。AI 与角色回复直接落于此层，零背景、零边框、零阴影；用户消息 `{colors.light.user-bubble}` / `{colors.dark.user-bubble}` 与进行中/已结算/只读类轻卡片采用无边框软表面 `{colors.light.soft-card}` / `{colors.dark.soft-card}` 仅靠微弱明度差与圆角区分，零阴影；而**高注意力决策卡片**（待答复 `InlineQuestionCard`、待你决定工单与计划/变更提案确认卡）则抬升为纯白/高亮表面 `{colors.light.elevated}` / `{colors.dark.elevated}` 搭配极淡 `hairline` 描边与轻量漫反射阴影 `card-shadow`（Light `0 2px 14px rgba(0,0,0,0.04)` / Dark `0 3px 16px rgba(0,0,0,0.20)`），让真正需要人类拍板的事项天然浮现；已结束/闲置/归档条目在右侧工单栏沉降为无框单行列表行（Dot + 标题 + 相对耗时）。
- **Level 2（悬浮交互层）**：底部悬浮输入胶囊与居中「回到底部」按钮。浅色模式使用柔和弥散投影 `0 4px 20px rgba(0, 0, 0, 0.06), 0 1px 3px rgba(0, 0, 0, 0.04)` + `1px` `#E2E2E2`；深色模式使用 `0 6px 24px rgba(0, 0, 0, 0.28)` + `1px` `#383838`。
- **Level 3（弹层与模态层）**：`@` 补全菜单、附件弹窗、确认对话框。浅色模式 `0 8px 30px rgba(0, 0, 0, 0.10)`，深色模式 `0 10px 36px rgba(0, 0, 0, 0.45)`。
- **滚动感知顶栏**：主舞台顶栏静止在顶部时完全无缝（无底边线）；列表向下滚动后淡入 `1px` hairline 分界线，底部输入框上方可叠加极轻的背景渐隐，让消息流柔和进入输入区后方。

## Shapes

```yaml
rounded:
  xs: 6px
  sm: 8px
  md: 10px
  lg: 14px
  xl: 20px
  2xl: 24px
  full: 9999px
```

形状语言追求 **温润的几何圆角梯度**——越小越克制，越接近悬浮胶囊越饱满，同一层级不混用尖角与大圆角：

- **微型装饰（`{rounded.xs}` / `6px`）**：行内代码片段、键盘快捷键徽标、紧凑状态小标签。
- **轻交互单元（`{rounded.sm}` / `8px`）**：消息底部小图标按钮、右键/弹层菜单行、右侧 Dock 标签芯片。
- **常规控件（`{rounded.md}` / `10px`）**：侧栏顶部项目作用域切换器、侧栏导航行、底部 Profile 入口、常规表单输入框与按钮。
- **结构化容器（`{rounded.lg}` / `14px`）**：Markdown 代码块、内联 Plan / Proposal 卡片、设置分组卡片、看板列与工单卡片、`@` 补全弹层。
- **用户消息胶囊（`{rounded.xl}` / `20px`）**：四角统一柔和圆角，取消传统 IM 的尖角聊天尾巴。
- **底部悬浮输入胶囊（`{rounded.2xl}` / `24px`）**：ChatGPT 标志性的饱满悬浮输入形态，内部顶部引用条与底部工具栏自然贴合其曲率。
- **全圆元素（`{rounded.full}` / `9999px`）**：发送圆按钮、回到底部圆按钮、角色圆形头像、路由与 Scope 轻胶囊。

## Motion & Micro-interaction

| 动效规格 | 时长 | 缓动曲线 | 延迟 |
| :--- | :--- | :--- | :--- |
| `state-change` | `140ms` | `ease-out` | `0ms` |
| `surface-enter` | `220ms` | `cubic-bezier(0.2, 0, 0, 1)` | `0ms` |
| `surface-exit` | `160ms` | `cubic-bezier(0.3, 0, 1, 1)` | `0ms` |
| `highlight-fade` | `240ms` | `ease-out` | `0ms` |

动效遵循 **迅速、克制、无弹跳、服务反馈** 原则：

- **即时反馈（`state-change`，`140ms`）**：导航与按钮 hover、输入框聚焦边框过渡、消息底部操作条淡入淡出，全部在 `140ms` 内完成。
- **面板滑入与收起（`surface-enter` `220ms` / `surface-exit` `160ms`）**：左侧栏与右侧工作区展开使用 `220ms` 减速曲线，收起稍快（`160ms`），展开/收起过程保持内部排版定宽裁剪，绝不挤压文字重排。
- **跳转定位高亮（`highlight-fade`，`240ms`）**：点击引用跳转到原消息时给予柔和一次性脉动高亮并平滑消退。
- **执行中微光**：仅在 Agent 活跃执行时，于过程折叠条使用低频柔和 Shimmer 扫光与微弱状态点，禁止高频旋转或大面积闪烁动画。
- **减少动态效果**：全局尊重 `MediaQuery.maybeDisableAnimationsOf(context)`，开启系统减弱动态效果时所有过渡时长坍缩为 `0ms`。

## Voice & Content Strategy

- **语气与风格**：冷静、直接、诚实、不说废话。避免感叹号、夸张营销词或拟人化寒暄；系统故障与拒绝必须直接说明原因与下一步操作。
- **中英文与大小写**：界面主语言为简体中文，专有名词与快捷键保持规范英文大小写（`SuperAgent`、`Hub`、`Token`、`Markdown`、`PR`、`⌘K`），中英文及数字之间保持自然视觉呼吸。
- **统一领域术语（严禁混用同义词，统一由 `lib/core/ui_labels.dart` 维护）**：
  - `主会话`（团队唯一总控对话入口，对应内部 Router，不直出「Router」，不称「首页」「大厅」）
  - `执行器`（对应内部 Worker，不直出「Worker」）
  - `角色直接执行`（对应内部 Solo 直出模式，不直出「Solo」）
  - `外部同步`（对应内部 Effect 队列，状态统一译为「待处理」「重试中」「已失败」，不直出「Effect」）
  - `消息投递`（对应内部 Outbox 队列，状态统一译为「待处理」「重试中」「已失败」，不直出「Outbox」）
  - `工单`（对应 Ticket，不与「任务卡」「事项」混用；看板/工作区 Tab 可简标「任务」）
  - `角色`（对应 Role，如 `coder` / `reviewer`，不称「机器人」「助手」）
  - `项目`（对应 `@project` 工作区，不混称「仓库」「目录」）
  - `计划`（对应 Plan Mode，不称「方案集」）
  - `工作区`（指右侧按需面板，不称「检查器」「调试栏」）
- **按钮与操作标签**：采用「动词 + 明确对象/结果」短语（如「停止执行」「结束工单」「取消归档」「切换服务」），避免模糊的「确定」「提交」「好」。
- **空状态、加载与报错**：
  - 空状态说明此处用途并提供单一直接行动入口（如主会话欢迎语 + 快捷引导胶囊，空项目列表提供「配置项目」）。
  - 加载态优先采用安静的行内微光或紧凑指示器，不遮挡整屏。
  - 报错直接呈现具体原因与恢复路径（如 Hub 断联常驻横幅 + 重试，高危操作弹窗明示影响范围；低危可逆操作直接执行并提供 5 秒撤销 Toast）。
- **时间与数字**：当天消息显示 `HH:mm`，跨日显示 `MM-DD HH:mm`；Token / 成本与计数采用简洁缩写与等宽数字对齐。

## Components

```yaml
components:
  sidebar-nav-item:
    backgroundColor: "{colors.light.sidebar}"
    textColor: "{colors.light.text-secondary}"
    typography: "{typography.body-ui}"
    rounded: "{rounded.md}"
    padding: "{spacing.sm}"
    height: 36px
  sidebar-nav-item-active:
    backgroundColor: "{colors.light.active}"
    textColor: "{colors.light.text-primary}"
    typography: "{typography.body-ui}"
    rounded: "{rounded.md}"
    height: 36px
  sidebar-nav-item-dark-active:
    backgroundColor: "{colors.dark.active}"
    textColor: "{colors.dark.text-primary}"
    typography: "{typography.body-ui}"
    rounded: "{rounded.md}"
    height: 36px
  person-bubble:
    backgroundColor: "{colors.light.user-bubble}"
    textColor: "{colors.light.text-primary}"
    typography: "{typography.body-chat}"
    rounded: "{rounded.xl}"
    padding: "{spacing.md}"
  person-bubble-dark:
    backgroundColor: "{colors.dark.user-bubble}"
    textColor: "{colors.dark.text-primary}"
    typography: "{typography.body-chat}"
    rounded: "{rounded.xl}"
    padding: "{spacing.md}"
  assistant-prose:
    backgroundColor: "{colors.light.canvas}"
    textColor: "{colors.light.text-primary}"
    typography: "{typography.body-chat}"
  assistant-prose-dark:
    backgroundColor: "{colors.dark.canvas}"
    textColor: "{colors.dark.text-primary}"
    typography: "{typography.body-chat}"
  composer-pill:
    backgroundColor: "{colors.light.elevated}"
    textColor: "{colors.light.text-primary}"
    typography: "{typography.body-chat}"
    rounded: "{rounded.2xl}"
    padding: "{spacing.md}"
  composer-pill-dark:
    backgroundColor: "{colors.dark.elevated}"
    textColor: "{colors.dark.text-primary}"
    typography: "{typography.body-chat}"
    rounded: "{rounded.2xl}"
    padding: "{spacing.md}"
  button-send:
    backgroundColor: "{colors.light.action-bg}"
    textColor: "{colors.light.action-fg}"
    rounded: "{rounded.full}"
    size: 32px
  button-send-dark:
    backgroundColor: "{colors.dark.action-bg}"
    textColor: "{colors.dark.action-fg}"
    rounded: "{rounded.full}"
    size: 32px
  button-send-disabled:
    backgroundColor: "{colors.light.action-disabled-bg}"
    textColor: "{colors.light.action-disabled-fg}"
    rounded: "{rounded.full}"
    size: 32px
  inline-card:
    backgroundColor: "{colors.light.card}"
    textColor: "{colors.light.text-primary}"
    typography: "{typography.body-sm}"
    rounded: "{rounded.lg}"
    padding: "{spacing.md}"
  inline-card-dark:
    backgroundColor: "{colors.dark.card}"
    textColor: "{colors.dark.text-primary}"
    typography: "{typography.body-sm}"
    rounded: "{rounded.lg}"
    padding: "{spacing.md}"
  code-block:
    backgroundColor: "{colors.light.code-bg}"
    textColor: "{colors.light.text-primary}"
    typography: "{typography.code-block}"
    rounded: "{rounded.lg}"
    padding: "{spacing.md}"
  code-block-dark:
    backgroundColor: "{colors.dark.code-bg}"
    textColor: "{colors.dark.text-primary}"
    typography: "{typography.code-block}"
    rounded: "{rounded.lg}"
    padding: "{spacing.md}"
  pill-danger:
    backgroundColor: "{colors.light.danger-surface}"
    textColor: "{colors.light.danger-text}"
    typography: "{typography.label-sm}"
    rounded: "{rounded.full}"
    padding: "{spacing.xs}"
  pill-danger-dark:
    backgroundColor: "{colors.dark.danger-surface}"
    textColor: "{colors.dark.danger-text}"
    typography: "{typography.label-sm}"
    rounded: "{rounded.full}"
    padding: "{spacing.xs}"
  sidebar-nav-item-hover:
    backgroundColor: "{colors.light.hover}"
    textColor: "{colors.light.text-primary}"
    rounded: "{rounded.md}"
    height: 36px
  sidebar-nav-item-dark:
    backgroundColor: "{colors.dark.sidebar}"
    textColor: "{colors.dark.text-secondary}"
    typography: "{typography.body-ui}"
    rounded: "{rounded.md}"
    padding: "{spacing.sm}"
    height: 36px
  sidebar-nav-item-dark-hover:
    backgroundColor: "{colors.dark.hover}"
    textColor: "{colors.dark.text-primary}"
    rounded: "{rounded.md}"
    height: 36px
  button-send-dark-disabled:
    backgroundColor: "{colors.dark.action-disabled-bg}"
    textColor: "{colors.dark.action-disabled-fg}"
    rounded: "{rounded.full}"
    size: 32px
  dock-panel:
    backgroundColor: "{colors.light.panel}"
    textColor: "{colors.light.text-primary}"
    padding: "{spacing.md}"
  dock-panel-dark:
    backgroundColor: "{colors.dark.panel}"
    textColor: "{colors.dark.text-primary}"
    padding: "{spacing.md}"
  code-block-header:
    backgroundColor: "{colors.light.code-header}"
    textColor: "{colors.light.text-secondary}"
    typography: "{typography.code-header}"
    padding: "{spacing.sm}"
    height: 34px
  code-block-header-dark:
    backgroundColor: "{colors.dark.code-header}"
    textColor: "{colors.dark.text-secondary}"
    typography: "{typography.code-header}"
    padding: "{spacing.sm}"
    height: 34px
  meta-caption:
    backgroundColor: "{colors.light.canvas}"
    textColor: "{colors.light.text-tertiary}"
    typography: "{typography.label-sm}"
  meta-caption-dark:
    backgroundColor: "{colors.dark.canvas}"
    textColor: "{colors.dark.text-tertiary}"
    typography: "{typography.label-sm}"
  markdown-link:
    backgroundColor: "{colors.light.canvas}"
    textColor: "{colors.light.link}"
    typography: "{typography.body-chat}"
  markdown-link-dark:
    backgroundColor: "{colors.dark.canvas}"
    textColor: "{colors.dark.link}"
    typography: "{typography.body-chat}"
  badge-status-success:
    backgroundColor: "{colors.status-success}"
    textColor: "{colors.primary}"
    typography: "{typography.label-sm}"
    rounded: "{rounded.full}"
    padding: "{spacing.xs}"
  badge-status-warning:
    backgroundColor: "{colors.status-warning}"
    textColor: "{colors.on-primary}"
    typography: "{typography.label-sm}"
    rounded: "{rounded.full}"
    padding: "{spacing.xs}"
  badge-status-danger:
    backgroundColor: "{colors.status-danger}"
    textColor: "{colors.on-primary}"
    typography: "{typography.label-sm}"
    rounded: "{rounded.full}"
    padding: "{spacing.xs}"
  badge-status-danger-dark:
    backgroundColor: "{colors.status-danger-on-dark}"
    textColor: "{colors.primary}"
    typography: "{typography.label-sm}"
    rounded: "{rounded.full}"
    padding: "{spacing.xs}"
```

### 1. 左侧导航栏（Left Sidebar）
对应源码：`@lib/features/shell/widgets/sidebar/left_sidebar_pane.dart`、`@lib/features/shell/widgets/common/layout_primitives.dart`

- 底色使用 `{colors.light.sidebar}` / `{colors.dark.sidebar}`，去掉内部区段间的 1px 横切硬线，改用 `16px` 留白与 `{typography.label-sm}` 分组小标题（「项目」）区分全局与项目区域。
- 顶部 `52px` 区域包含收起侧栏按钮（`panelLeftClose`）与快速回到主会话逻辑；macOS 下左侧预留 `{spacing.macos-traffic-lights-inset}` 给交通灯。
- 顶栏下方首先放置不隶属于具体项目的**全局导航区**（`首页`、`主会话`、`定时任务`）。
- 其下用 `16px` 留白引出「项目」分组，包含带 `1px` `borderSubtle` 描边与独立表面底色（浅色 `{colors.light.elevated}` / 深色 `{colors.dark.card}`）的**项目作用域切换器（`FPopoverMenu` 下拉选择器）**：默认显示 `全部项目`，选中特定 `@project` 后在右侧提供一键清除（`×`）与其他项目待办警示点（`status-attention`）；切换器固定在项目区顶部，由上而下统一约束其下方的 `计划`（含活跃计划列表与计数）与 `看板`（计数同步按作用域过滤）以及右侧工作区面板。
- 导航项（`sidebar-nav-item`）去掉图标外的方形底块和外边框，直接使用 `16px` 线性图标 + 标签 + 右侧弱化计数（其中「看板」展示当前作用域下未归档工单数）；hover 铺 `{colors.light.hover}` / `{colors.dark.hover}`，选中态用 `sidebar-nav-item-active` / `sidebar-nav-item-dark-active`。
- 底部个人/连接区做为圆角 `10px` 可点击行：左侧用户首字母圆头像（叠加 `{colors.status-success}` / 断联红点）+ 用户名 + 设置图标（有健康告警时叠加红点）。

### 2. 主舞台顶栏（Center Stage Header）
对应源码：`@lib/features/shell/widgets/center/center_stage_header.dart`

- 高度严格对齐 `{spacing.header-height}`（`52px`），默认透明无底边线，内容区向下滚动后才显现 `1px` hairline。
- 左栏收起时，最左侧自动出现「展开侧栏」按钮（`panelLeftOpen`）；主会话标题旁按需展示可点击切换/清除的项目 Scope 轻胶囊。
- 右侧保持极简：仅在存在待决工单且右侧面板收起时显示轻巧 `pill-danger` 提醒；工单详情态只保留必要阶段标与停止/溢出动作；最右侧固定「工作区面板」切换图标（`panelRight`）。

### 3. 对话消息流（Conversation Stream）
对应源码：`@lib/features/shell/widgets/workbench/router_conversation_view.dart`、`@lib/features/shell/widgets/workbench/conversation_bubble.dart`、`@lib/features/shell/widgets/common/person_bubble_shell.dart`、`@lib/features/shell/widgets/workbench/message_bubbles.dart`、`@lib/features/shell/widgets/workbench/router_history_bubbles.dart`、`@lib/features/shell/widgets/workbench/live_working_reply_card.dart`、`@lib/features/shell/widgets/workbench/main_session_progress.dart`

- **用户消息（`person-bubble`）**：右对齐、最大占阅读列 `72%`（`<= 550px`）、四角统一 `{rounded.xl}`、`11px 16px` 内边距、**无边框**。默认省略右侧头像与重复用户名（仅外部来源如 GitHub 时在气泡上方显示极轻来源标）。复制、回复、时间戳位于气泡**正下方右对齐**，hover 平滑淡入。
- **AI / Router / Role 回复（`assistant-prose`）**：**无背景框、无外边框**，直接铺满居中 `768px` 阅读列。正文先落墨，正文下方留 `{spacing.md}`（`12px`）再接一行**底部署名**：`18px` 圆形 `RoleAvatar`（或 SuperAgent 图标）+ `{typography.label-md}` 角色名 + 仅在异常/审查结论时出现的轻胶囊 + `·` + 时间戳。署名与操作同在正文下方，不做顶部身份栏。
- **过程折叠条**：单行无框轻字（`{typography.label-sm}`），运行中带柔和 Shimmer；展开后用左侧 `1.5px` hairline 竖线纵向收纳步骤，溢出展开严格使用 `TextPainter.didExceedMaxLines` 判定。
- **单行页脚操作条**：复制、回复、查看工单、结束、归档（`28×28` 图标按钮，`{rounded.sm}`）与署名**同行**、靠该行右侧对齐；最后一条回复低对比度常驻，历史消息 hover 淡入。禁止在署名下方再叠一行图标——那会让每条回复多占约 `28px` 死高度。
- **轮次间距（`turn-gap`）**：相邻两条消息之间固定 `{spacing.turn-gap}`（`32px`），明显大于消息内部的正文→署名 `12px`，使一屏内多轮回复的边界一眼可辨。
- **内嵌结构化卡片（`inline-card` / 三级注意力分层）**：通过 `EditorialCardSurface` 区分注意力层级——待人类决策卡片（提问卡、需人工介入工单、待重审/待验收计划、待确认 Control Proposal）使用 `elevated` + `1px` hairline + `card-shadow` 并以 `{colors.status-attention}` 珊瑚红点点明状态；进行中/已结算/只读卡片使用无框 `soft-card` 与 `{colors.status-live}` 实时绿点；多选/单选卡片取消框线按钮盒子，改用无框单选圈 / 复选框、右对齐弱化「推荐」标注与内联 `✎ 自定义输入…` 录入，并在页脚统一收纳 `@handle`、引用与下拉「暂缓 ⌄」操作。
- **空态欢迎屏与回到底部**：主会话无历史时居中显示 `{typography.display-welcome}` 问候语与快捷启动胶囊；「回到底部」为 `34×34` 悬浮圆按钮，水平居中悬停在输入框上方 `12px`。

### 4. 悬浮胶囊输入区（Floating Pill Composer）
对应源码：`@lib/features/shell/widgets/center/workbench_composer.dart`、`@lib/features/shell/widgets/center/composer_routing_bar.dart`、`@lib/features/shell/widgets/center/composer_mentions.dart`

- 居中对齐 `{spacing.reading-max-width}`（`768px`），单一 `composer-pill` 容器（`{rounded.2xl}` + Level 2 浮层阴影 + `1px` subtle/focus 边框）。
- 顶部按需内嵌引用回复条、已粘贴图片缩略图与 `@` 上下文 Chips，自然贴合胶囊上沿曲率。
- 底部单行工具栏：
  - 左侧：`+` 圆形附件按钮（`32×32`）+ **收拢后的角色路由轻胶囊**（默认显示「自动分配 ▾」或当前 `@role` 头像+名称，点击弹出角色选择；日常优先直接键入 `@` 触发补全）+ 已选项目 Scope 轻胶囊（按需显示）。
  - 右侧：`button-send` / `button-send-dark`（`32×32` 全圆高对比发送按钮，空内容态为 `button-send-disabled`，发送中切换紧凑进度环）。

### 5. 右侧工作区与二级页面（Right Dock & Secondary Stages）
对应源码：`@lib/features/shell/widgets/inspector/right_dock_pane.dart`、`@lib/features/shell/widgets/inspector/right_inspector_pane.dart`、`@lib/features/shell/widgets/stages/settings_stage.dart`、`@lib/features/shell/widgets/stages/board_stage.dart`、`@lib/features/connect/connect_view.dart`

- **Right Dock**：`{colors.light.panel}` / `{colors.dark.panel}` 底色，顶栏齐平 `52px`，Tab 使用 `{rounded.sm}` 柔和胶囊高亮；默认收起，打开时如 Canvas 侧板平滑滑入。工单栏采用纯排印分段标题（`待你决定 (N)`、`进行中 (N)`）与可折叠极简区段头（`已结束 (N)` 等），活跃/待办大卡呈现状态点 · 耗时 · `#项目`、标题、实时进展摘要及 `@role` / 动态计数 / 引用 / 暂缓页脚，安静态与已结束条目收拢为无边框单行列表。
- **Settings**：左侧导航（`216px`）复用侧栏的 `sidebar-nav-item` 体系；右侧表单居中 `<= 680px` 并采用无框开放排版——每个分组以 `16px w600` 标题加下方 `1px` hairline 分隔线开场，设置行直接落于 `canvas`，行与行之间仅用 `1px` hairline（`AppDivider`）分隔，不再使用灰底填色卡片包裹；项目 / 角色 / 执行器等实体卡片则使用干净的 `canvas`（Light）/ `panel`（Dark）表面 + 极淡 hairline 描边与 `12px` 圆角。
- **Board / Plans / Cron / Connect**：视图切换使用紧凑 Segmented Control；看板列采用侧栏表面色 + `{rounded.lg}` 圆角，卡片采用 `elevated` 表面 + 极淡描边；登录与本地引导页居中 `420px` 柔和浮层卡片（`{rounded.xl}`）。

## Do's and Don'ts

- **Do** 用 `sidebar` / `canvas` / `panel` / `elevated` 的柔和表面明度差组织界面层次，让视觉呼吸自然通透。
- **Do** 保持对话流与底部 Composer 同享居中 `768px` 阅读列宽，并让 AI / 角色回复以无框开放文档流呈现。
- **Do** 默认收起右侧工作区，通过 `@` 提及与输入框左下角轻胶囊完成角色和项目路由。
- **Do** 把消息的复制、回复、工单操作与署名放在正文下方**同一行**，并以 hover 淡入降低阅读噪音。
- **Do** 所有颜色、圆角、阴影与字阶统一从 `AppVisualTokens` 读取，同时验证 Light 与 Dark 模式及 WCAG AA 对比度。
- **Do** 严格保留关键语义 `Key('shell.*')` / `Key('connect.*')`、高危操作确认弹窗、Hub 断联常驻横幅、`UniformSelectionArea` 选区补全与 `TextPainter.didExceedMaxLines` 溢出判定。
- **Don't** 用满屏 1px 深灰实线框住每个侧栏、顶栏、消息气泡与嵌套子卡片。
- **Don't** 在 AI 回复外部加聊天框底色和边框，或在用户消息旁堆砌冗余头像与重复用户名。
- **Don't** 在输入框上方堆叠多层横向按钮条（如平铺所有角色按钮）挤占对话视野。
- **Don't** 把角色确定性语义色铺成整条消息的背景色或大面积彩色边框——它只属于小巧头像与微型徽标。
- **Don't** 使用超过 `300ms` 的拖沓动画、弹跳曲线或纯装饰性常驻循环动效。
- **Don't** 在组件中散写 `theme.colors.secondary.withValues(alpha: ...)` 这类零散硬编码透明度调色。
