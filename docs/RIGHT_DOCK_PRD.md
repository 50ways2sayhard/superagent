# PRD：SuperAgent 右侧边栏多标签扩展（文件浏览器 & 终端）

- **版本**：v1.1（已锁定核心决策）
- **日期**：2026-12-04
- **适用范围**：`clients/gui/`（Flutter 3.47.9 / Forui / BLoC） + `src/hub/` & `src/protocol/` & `src/server/`（Node.js ≥ 24 ESM）
- **分期规划**：
  - **Phase 1（本期，P0）**：右侧栏多标签容器重构 + 等宽字体配置 + 文件浏览器（多开只读预览 & `@` 引用） + 终端（`libghostty-vt` + Hub 托管 PTY）
  - **Phase 2（后续）**：Git Diff 查看器、内置浏览器、文件轻量编辑与实时监听

---

## 1. 背景、目标与已锁定架构决策

### 1.1 现状痛点
- 当前右侧栏（`RightInspectorPane`）固定展示单一的「工作区」面板（任务 / 产物 / 角色 / 上下文）。
- 用户在主会话或工单中与 Agent 协作时，一旦需要浏览项目目录结构、查阅某份源码全文或在项目目录内执行命令验证，必须离开 SuperAgent 切换到外部 IDE 或终端，上下文割裂。

### 1.2 产品目标
1. **将右侧栏定位为开发工具多标签容器（Right Dock）**：保留轻量的「当前上下文（Active Context）」作为默认常驻首标签（展示 Token/Cache/提示词结构及当前计划属性），提供 `+` 按钮按需动态增删文件浏览器与终端标签；看板、计划与工单详情统一收口至主舞台「工作（Work）」视图，不再与右侧开发工具争抢空间。
2. **上线文件浏览器（P0）**：基于当前项目/工单上下文快速浏览目录、搜索文件、只读预览代码/Markdown/图片，支持多开及一键将文件 `@` 引用回聊天输入框。
3. **上线高性能内置终端（P0）**：前端基于 `libghostty-vt` 终端仿真引擎，后端通过 Hub 受控 PTY 提供交互式 Shell，支持多开、缩放、复制粘贴、主题与字体联动及断连保活。
4. **独立等宽字体体系（P0）**：建立跨平台默认等宽字体栈，并在「设置 → 外观与连接」允许用户自定义等宽字体族与字号，统一作用于代码预览、终端与后续 Diff。
5. **零破坏兼容**：不破坏既有「工作区」全部交互、快捷键入口、状态持久化与跨断点响应式行为。

### 1.3 非目标（本期明确不做）
- 文件浏览器内代码编辑、保存、重命名、删除、拖拽移动（Phase 2+ 评估）。
- Git Diff 查看器与内置浏览器标签页（Phase 2，本期仅做数据结构与注册位预留）。
- 右侧栏内部再次分屏（Split Pane）及标签拖出为独立窗口。
- 非管理员用户的宿主机任意目录浏览与终端执行权限。

### 1.4 已锁定架构决策

| 决策项 | 结论 |
| :--- | :--- |
| **1. Web 端终端策略** | M0 先对比 `flterm` 与 `ghostty_dart_flutter`。若 Web WASM 路径稳定可用则本期同步支持；若存在构建/IME/兼容性硬伤，则本期优先交付 Desktop，Web 端在 `+` 菜单和终端视图给出明确降级提示，不阻塞主线。 |
| **2. PTY 运行位置** | 统一采用 **Hub 托管 PTY + 独立 WebSocket 通道（`/api/v1/terminal/ws`）**，仅限 `admin` 用户，本机/远程 Hub 与多端形态一套架构打通。 |
| **3. 文件浏览器多开** | 支持多开，与终端共用同一 `RightPanelTab` 模型，并实施强制标题消歧规则避免混淆。 |
| **4. 面板收起与切页行为** | 收起右侧栏或切换主导航（对话/工作/设置）时，已开标签与运行中 PTY **后台保活**；仅在显式关闭标签 `×`、断开 Hub 或退出应用时释放。 |
| **5. 等宽字体策略** | 独立构建跨平台默认等宽字体栈，并在「设置 → 外观与连接」允许用户自定义字体族与字号，统一作用于代码预览、终端与后续 Diff。 |

---

## 2. 右侧栏多标签容器（Right Dock）设计

### 2.1 整体视觉层级（消除双层标题冗余）

右侧栏收敛为专注开发工具的一级 Dock 标签栏（52px），移除原 `RightInspectorPane` 内嵌的迷你工作区壳层（看板/角色/工单列表统一由「工作」主舞台承载）：

```text
+--------------------------------------------------------------------------+
| [📌 当前上下文] [📁 superagent ×] [📁 docs/specs ×] [>_ superagent #1 ×] [+] [⤢] [×] |
+--------------------------------------------------------------------------+
|  当激活「当前上下文」时：                                                 |
|  Token 用量进度条 · Prompt Cache 命中率 · 稳定层 / 动态层提示词结构       |
|  （在「工作 → 计划」打开具体计划时，可快速切换查看「当前计划」属性）       |
|--------------------------------------------------------------------------|
|  当激活「文件浏览器」时：                                                 |
|  [项目/根目录选择 ▾]  [路径面包屑]    [🔍] [显示隐藏] [刷新]              |
|  目录树 / 文件列表  <-->  文件只读预览视图（窄屏切页 / 宽屏双栏）         |
|--------------------------------------------------------------------------|
|  当激活「终端」时：                                                       |
|  [cwd: ~/Documents/superagent]  [重启] [清屏] [状态灯]                    |
|  libghostty-vt 终端渲染画布                                               |
+--------------------------------------------------------------------------+
```

### 2.2 一级 Dock 标签栏规范

| 元素 | 交互与规则 |
| :--- | :--- |
| **固定默认标签「当前上下文」** | 始终位于 index 0，`pinned: true`，**不可关闭**（无 `×` 按钮）；首次打开右侧栏默认激活此标签。 |
| **动态扩展标签** | 由 `[类型图标] + [清晰主标题] + [可选消歧后缀] + [关闭按钮 ×]` 构成；支持中键关闭；水平溢出时横向滚动。 |
| **添加标签按钮 `+`** | 点击弹出 `FPopoverMenu`：<br/>• **文件浏览器**（`FLucideIcons.folderTree`）<br/>• **终端**（`FLucideIcons.terminal`，非 admin 或降级平台置灰并提示原因）<br/>• *(Phase 2 预留位：Diff 查看器、浏览器)* |
| **快捷加宽按钮 `[⤢]`** | 在「当前拖拽宽度」与「加宽模式（约占窗口 50% 宽度）」间一键切换，解决在工作区与终端/代码预览间频繁拖宽的痛点。 |
| **收起右侧栏 `[×]`** | 隐藏右侧栏，**不销毁已打开的标签与运行中的终端会话**；再次点开右侧栏时原样恢复。 |
| **标签数量软上限** | 最多 8 个动态标签，其中活跃终端最多 4 个；达上限时 `+` 菜单对应项置灰提示。 |

### 2.3 多标签命名与消歧规范（防混淆硬要求）

| 标签类型 | 图标 | 基础标题规则 | 冲突消歧规则 | Hover Tooltip |
| :--- | :--- | :--- | :--- | :--- |
| **当前上下文** | `pin` | 固定 `当前上下文`（轻量展示当前会话/工单上下文快照与活跃计划属性） | 单例不可关闭，无冲突 | `当前上下文（Token / 缓存 / 提示词结构）` |
| **文件浏览器** | `folderTree` | 1. 仅浏览目录：优先显示所属已注册项目名（如 `superagent`），否则取当前目录 `basename`。<br/>2. 正在预览文件：显示 `<目录或项目名> · <文件名>`（空间不足时优先保留文件名）。 | 当 ≥2 个文件标签基础标题相同时：<br/>1. 自动补充最短差异父目录段（如 `gui/widgets` vs `hub/widgets`）；<br/>2. 若路径完全相同，追加稳定序号 `#2`、`#3`。 | `文件 · <项目名(如有)> · <完整路径>` |
| **终端** | `terminal` | 创建时按上下文命名：`<项目名或目录basename>`（如 `superagent`、`~`）；运行期收到 OSC 0/2 标题时可显示 `<上下文>: <简短进程名>` 或 `<OSC标题>`。 | 同一上下文存在 ≥2 个终端时自动带编号（`superagent #1`、`superagent #2`）；支持**双击标签名自定义重命名**（如 `dev-server`、`test`），重命名后锁定不被 OSC 标题覆盖（清空恢复自动命名）。 | `终端 #N · <shell> · cwd: <完整路径> · <运行中 / 已退出(code)>` |

### 2.4 宽度与响应式断点规范

| 断点 | 布局形态 | 右侧栏宽度策略 | 终端 & 文件浏览器适配 |
| :--- | :--- | :--- | :--- |
| **Expanded (`>= 1024px`)** | 右侧停靠可拖拽分栏 | 最小 `300px`，最大 `min(960px, 窗口宽度 - 左侧栏 - 400px)`（保底主画布至少 `400px`）。拖拽宽度持久化至 `ConnectionStorage`。 | 宽度 `>= 640px` 时，文件浏览器呈「左树（220px）+ 右预览」双栏；`< 640px` 时呈「目录 ↔ 预览」单栏钻取。 |
| **Medium (`600~1023px`)** | 右侧浮层抽屉（带遮罩） | 激活当前上下文标签宽 `360px`；激活文件/终端标签时拓宽至 `min(680px, 窗口宽度 * 0.88)`。 | 文件浏览器单栏钻取；终端完整可用。 |
| **Compact (`< 600px`)** | 全屏浮层覆盖 | 100% 宽度。 | 文件浏览器完整支持；终端在 P0 优先保证 Desktop（Web 视 M0 结论），移动端提供基础兼容或清晰提示。 |

### 2.5 状态模型、保活与向后兼容

- **`ShellLayoutCubit`**：仅负责壳层几何、显隐、主题、`inspectorTab` 与等宽字体偏好。
- **新建 `RightDockCubit`（挂载于应用/Shell 顶层，绑定 `ConnectionFollower`）**：
  - `RightPanelTabKind`：`context`、`files`、`terminal`（Phase 2 预留 `diff`、`browser`）。
  - `RightPanelTab`：`{ id, kind, title, customTitle, pinned, rootPath, projectName, previewFilePath, terminalSessionId, ordinal }`。
  - `RightDockState`：`{ tabs, activeTabId }`，不变量：`tabs.first.kind == RightPanelTabKind.context`。
- **视图保活**：
  - 标签间切换使用 `IndexedStack`（按 `tab.id` 稳定映射 Key），避免重建丢失滚动与终端画布。
  - 面板收起或切换 `NavSection` 时，标签数据与底层 `TerminalSessionRegistry` 保留在顶层会话中，仅在显式关闭标签 `×` 或断开 Hub 时释放。
- **入口路由**：
  - 工单点击、`open_ticket`、`open_plan`、`⌘K` 搜索与顶栏「待你决定」药丸直接路由至「工作（Work）」主舞台及其内联 4-tab 工单详情面板，不打断右侧 Dock 已打开的文件预览或终端会话。
  - 移动端溢出菜单「工具面板」展开右侧 Dock 并定位至 `context` 标签。

---

## 3. 等宽字体配置（Monospace Typography）

### 3.1 跨平台默认等宽字体栈（扩展 `system_fonts.dart`）
- 独立于比例中文字体 `systemCjkFontFamily`（`PingFang SC`），但将 CJK 字体保留在 fallback 链尾部以保证中英混排对齐且无缺失字形：
  - **macOS**：主字体 `'SF Mono'`，fallback `['Menlo', 'Monaco', 'PingFang SC', 'Hiragino Sans GB']`
  - **Windows**：主字体 `'Cascadia Mono'`，fallback `['Consolas', 'Microsoft YaHei']`
  - **Linux**：主字体 `'JetBrains Mono'`，fallback `['DejaVu Sans Mono', 'Liberation Mono', 'Noto Sans Mono CJK SC', 'Noto Sans CJK SC']`
  - **Web**：`'ui-monospace'`，fallback `['SFMono-Regular', 'Menlo', 'Consolas', 'monospace']`

### 3.2 设置页面（`设置 → 外观与连接`）
- 持久化字段（`ConnectionStorage` + `ShellLayoutState`）：
  - `monoFontFamily: String?`（`null`/空表示系统默认）
  - `monoFontSize: double`（默认 `13.0`，范围 `10.0 ~ 24.0`，步进 `1.0`）
- UI 交互：
  - 常用预设芯片/选择：`系统默认`、`SF Mono`、`Menlo`、`JetBrains Mono`、`Fira Code`、`Maple Mono`、`Cascadia Mono`、`Sarasa Mono SC`。
  - 自定义字体名称输入框：支持填入本机已安装的任意字体（如 Nerd Font），提供「恢复默认」按钮。
  - 字号调节（`− / +`）+ 实时预览条（`const ok = "中文对齐 0O1lI -> =>";`）。
- 生效范围：文件浏览器代码预览、内置终端画布（变更字号时自动触发重新计算 `cols/rows` 与 `resize`）、后续 Phase 2 Diff 查看器。

---

## 4. 功能详细需求（Phase 1 / P0）

### 4.1 文件浏览器

#### 初始根目录解析优先级
1. 当前选中工单关联的 `local` 项目路径；
2. 当前项目筛选器（`selectedProjectScope`）对应的 `local` 项目路径；
3. Hub 已配置的首个 `local` 项目路径；
4. `admin` 用户回退至 Hub 宿主机 `~`；非 `admin` 且无本地项目时展示空态引导。

#### 核心功能
1. **顶栏导航**：项目/根目录切换下拉（含全部 `local` 项目 + admin 自定义路径输入）、可点击路径面包屑、快捷搜索（复用 `fs/search`）、显示隐藏文件开关、手动刷新。
2. **目录树与文件列表**：复用 `fs/entries`，目录优先排序，显示 Git 仓库角标、文件大小，超 500 项显示截断提示；宽栏支持树形懒加载展开。
3. **文件只读预览**：
   - 文本/代码：用户配置的等宽字体与字号、行号、基础语法高亮、自动换行开关、复制路径、复制内容。
   - Markdown：支持「渲染预览（复用 `MarkdownMessageBody`）/ 源码」切换。
   - 图片（`png/jpg/jpeg/webp/gif`）：`<= 5 MiB` 内联预览。
   - 保护边界：二进制文件显示元信息与不支持文本预览提示；超大文本（`> 512 KiB`）截断头部预览并标出 `truncated`。
4. **工作流联动**：
   - 「引用到对话」：一键将 `@<filePath>` 写入主舞台 `WorkbenchComposer`。
   - 「在此目录打开终端」：以当前目录为 `cwd` 新建终端标签（仅 admin 可见）。

#### 后端接口变更
- **`POST /api/v1/fs/entries`**：统一权限边界，与 `fs/search` 对齐——`admin` 允许宿主机任意路径，普通用户允许访问已注册 `local` 项目 `realpath` 范围内路径（防 symlink 逃逸）。
- **新增 `POST /api/v1/fs/read`**：
  - 入参：`{ path: string, maxBytes?: number }`（文本上限 512 KiB，图片上限 5 MiB）。
  - 出参：`{ path, name, sizeBytes, mtimeMs, kind: 'text' | 'image' | 'binary', encoding?: 'utf8' | 'base64', mime?: string, content?: string, truncated: boolean }`。
  - 校验与 `fs/entries` 一致的 `realpath` 边界，拒绝非普通文件（设备文件/FIFO/目录等）。

---

### 4.2 内置终端（基于 `libghostty-vt`）

#### 整体架构
```text
Flutter GUI Client                            SuperAgent Hub (Node.js >= 24)
  TerminalTabView                               HTTP: POST/GET/DELETE /api/v1/terminal/sessions
    └─ TerminalEmulatorAdapter                  WS:   GET /api/v1/terminal/ws?sessionId=&token=
         └─ libghostty-vt 引擎     <=========>        └─ TerminalManager
    └─ TerminalSessionController    Binary+JSON            └─ PtyProvider (PTY)
```

#### 前端设计
- **适配层抽象 `TerminalEmulatorAdapter`**：隔离底层 `libghostty-vt` Flutter 绑定包（M0 对比 `flterm` vs `ghostty_dart_flutter` 后锁定），测试中注入 `FakeTerminalEmulatorAdapter` 保证 `flutter test` 无原生库依赖。
- **核心能力**：
  - TrueColor / ANSI 16 & 256 色，自动联动 SuperAgent 亮/暗色主题调色板，应用用户设置的 `monoFontFamily` / `monoFontSize`。
  - 窗口与分栏缩放防抖（50ms）同步 `(cols, rows)` 至 Hub PTY。
  - 鼠标拖拽选区、双击选词、三击选行、复制、安全粘贴（调用 `libghostty-vt` paste-safety）、滚轮滚动、OSC 标题监听、OSC 8 链接点击。
  - **快捷键焦点隔离**：终端聚焦时阻止 `LobeShellView` 的 `CallbackShortcuts` 拦截 `Ctrl+K`、`Ctrl+1..9`、`Ctrl+,` 等控制键，保证所有 `Ctrl+*` 直达 PTY；macOS 复制粘贴用 `Cmd+C`/`Cmd+V`，Linux/Windows 用 `Ctrl+Shift+C`/`Ctrl+Shift+V`。
- **轻量顶栏（32px）**：`cwd` 展示、连接/运行状态灯（连接中 / 运行中 / 重连中 / 已退出及退出码）、清屏、重启会话。

#### 后端设计
- **扩展 `src/protocol/ws.ts`**：支持 RFC 6455 Binary Frame (`opcode 0x2`) 及分片，完全向后兼容既有 JSON Text Frame (`opcode 0x1`)。
- **新增端点（全部严格 `admin only` + Bearer Token 鉴权）**：
  - `POST /api/v1/terminal/sessions`：创建 PTY 会话（入参 `{ cwd?, cols, rows, shell? }`，出参 `{ sessionId, pid, shell, cwd }`）。
  - `GET /api/v1/terminal/sessions`：列出活跃终端会话。
  - `DELETE /api/v1/terminal/sessions/:id`：优雅终止进程组（`SIGTERM` → 超时 `SIGKILL`），严禁僵尸/孤儿进程。
  - `GET /api/v1/terminal/ws?sessionId=<id>&token=<token>`：
    - **Binary Frame (`0x2`)**：双向原始 PTY 字节流（stdin / stdout）。
    - **Text Frame (`0x1`, JSON)**：控制信令 `{ type: 'resize', cols, rows }`、`{ type: 'exit', code, signal }`、`{ type: 'error', message }`、`{ type: 'ping' | 'pong' }`。
- **断线保活与缓冲回放**：WS 意外断开后 Hub 保留 PTY 默认 5 分钟 + 最近 64 KiB 环形输出缓冲，客户端重连携带 `sessionId` 回放缓冲；超时自动回收。
- **PTY 依赖与显式降级**：通过 `PtyProvider` 抽象（默认对接 `node-pty` 或 M0 验证通过的本机 PTY 方案）；环境不支持时 Hub 正常启动，终端接口显式返回 `501 { error: 'terminal_pty_unavailable' }`。
- **安全、限流与架构红线**：
  - 单 Hub 默认并发 PTY 上限 `8`，单会话输出背压保护。
  - 会话创建/销毁记入 Hub 日志流（仅记用户/cwd/sessionId/退出码，不记录交互正文）。
  - 严格遵守 `test/architecture.test.ts` 的模块导入边界。

---

## 5. 里程碑与验证计划

| 里程碑 | 核心交付 | 验收与出口条件 |
| :--- | :--- | :--- |
| **M0：技术 Spike** | 1. 实测 `flterm` vs `ghostty_dart_flutter`（Flutter 3.47.9 macOS + Chrome Web 编译、CJK IME、TUI、字号动态切换）。<br/>2. 实测当前 Node ≥ 24 环境下 `node-pty` 加载、`SIGWINCH` 与进程组清理。 | 输出实测结论，锁定前端包选型（及 Web 支持或降级结论）与后端 PTY 方案。 |
| **M1：右侧多标签容器 + 等宽字体设置** | 1. `RightDockCubit` + `RightDockPane`（一级标签栏、`+` 菜单、同名消歧、双击终端重命名、`IndexedStack` 保活、宽度放宽与 `[⤢]`）。<br/>2. `system_fonts.dart` 默认等宽栈 + 「设置 → 外观与连接」等宽字体与字号配置。 | `flutter analyze` & `flutter test` 全绿；既有工作区全部入口与快捷键零回归。 |
| **M2：文件浏览器闭环** | 1. 后端新增 `fs/read`、对齐 `fs/entries` 权限。<br/>2. 前端目录树、搜索、代码/Markdown/图片只读预览、多开消歧、`@file` 引用与「在此目录打开终端」。 | `npm run typecheck` & `npm test` 新增 `fs/read` 安全边界/大文件/二进制测试；GUI Widget 测试通过。 |
| **M3：终端闭环** | 1. 后端 `ws.ts` 二进制帧扩展 + `TerminalManager` + `/api/v1/terminal/*`。<br/>2. 前端 `TerminalEmulatorAdapter` + 终端标签页 + 快捷键焦点隔离 + 主题/字体联动 + 断连重连。 | 后端单测覆盖鉴权、并发上限、resize、优雅退出与断连回收；实机验证 `zsh`/`vim`/`npm test`/CJK 输入/收起再展开保活。 |
