# clients/gui/AGENTS.md — Flutter GUI 客户端开发指南

本指南适用于 `clients/gui/` 下的全部 Dart/Flutter 与原生平台代码。修改前请结合根目录 [`../../AGENTS.md`](../../AGENTS.md)、[`../../GLOSSARY.md`](../../GLOSSARY.md)、[`../../docs/adr/README.md`](../../docs/adr/README.md)、[`../../docs/ARCHITECTURE_OPTIMIZATION_PLAN.md`](../../docs/ARCHITECTURE_OPTIMIZATION_PLAN.md)、[`../../docs/AGENT_WORKFLOW.md`](../../docs/AGENT_WORKFLOW.md)、[`../../docs/postmortems/README.md`](../../docs/postmortems/README.md) 与设计规划 [`../../docs/GUI.md`](../../docs/GUI.md) 阅读。

---

## 1. 技术栈与当前代码现状（与 `docs/GUI.md` 的差异）

- **SDK 与核心依赖（[`pubspec.yaml`](pubspec.yaml)）**：Flutter `3.47.9` / Dart `3.13.7`（`sdk: ^3.13.7`）、Dart Workspace 本地包 `superagent_ui`（纯 `package:flutter/widgets.dart` + `lucide_icons_flutter: ^4.0.5`，见 [`packages/superagent_ui/`](packages/superagent_ui/)）、`lucide_icons_flutter` (`^4.0.5`)、`flutter_bloc` (`^9.1.1`)、`equatable`、`http`、`web_socket_channel`、`shared_preferences`、`gpt_markdown`、`url_launcher`；**已彻底移除 `forui`（含 `forui_lucide` 与 `sugar`）**，主题层收口为纯 `widgets.dart` 的 [`lib/core/theme/app_theme.dart`](lib/core/theme/app_theme.dart)；过渡期仍保留 `material_ui`（`MaterialApp`/`SelectableText` 等）与 `cupertino_ui`（`GlobalCupertinoLocalizations`）；测试与 lint 使用 `flutter_lints` (`^6.0.0`)、`bloc_test`、`http/testing.dart`。
- **与 `docs/GUI.md` 规划稿的实际差异（以本目录代码为准）**：
  - 业务状态按职责拆为聚焦的状态容器（经 [`HubSyncCoordinator`](lib/data/sync/hub_sync_coordinator.dart) 响应 [`ConnectionSessionPort`](lib/data/sync/connection_session_port.dart) 的 `syncGeneration` 变化、远端 WS `hub.changed` 与细粒度本地失效事件，统一替代原 `ConnectionFollower` 与跨 BLoC 核弹级 `ConnectionRefreshed`）：[`ConnectionBloc`](lib/features/connect/state/connection_bloc.dart) 实现 `ConnectionSessionPort`，只管会话生命周期、健康探针、暂停与错误横幅；[`TicketBoardCubit`](lib/features/tickets/state/ticket_board_cubit.dart)、[`TicketDetailBloc`](lib/features/tickets/state/ticket_detail_bloc.dart)、[`MainSessionBloc`](lib/features/main_session/state/main_session_bloc.dart)、[`GovernanceBloc`](lib/features/governance/state/governance_bloc.dart)、[`InsightsBloc`](lib/features/insights/state/insights_bloc.dart)、[`PlansBloc`](lib/features/plans/state/plans_bloc.dart)、[`FileBrowserCubit`](lib/features/file_browser/state/file_browser_cubit.dart) 均仅依赖 `data/repositories/` 的窄领域接口与 `ConnectionSessionPort`，零直接 `SuperAgentTransport` 依赖；[`TerminalSessionRegistry`](lib/features/terminal/state/terminal_session_registry.dart) 与 [`TerminalTab`](lib/features/terminal/ui/terminal_tab.dart) 仅依赖 `ConnectionSessionPort` + `TerminalRepository` 与窄 props/回调，彻底解除对 `features/shell/` 的依赖。壳层布局与主题偏好由 [`ShellLayoutCubit`](lib/features/shell/state/shell_layout_cubit.dart) 经窄 `UiPreferencesStorage` 管理。每个 `features/<domain>/` 统一划分为 `state/` 与 `ui/`（`terminal/` 另设 `adapter/`），目录边界、`state/` 不依赖 `ui/` 与 UI 库、以及零循环规则均由 [`test/architecture_test.dart`](test/architecture_test.dart) 强制校验。
  - 壳层按职责拆为独立 Dart 库（不使用 `part`）：[`lobe_shell_view.dart`](lib/features/shell/ui/lobe_shell_view.dart) 只负责三档响应式布局装配，只 watch `ShellLayoutCubit` 并通过 `BlocSelector` / `context.select` 隔离暂停/断联横幅、终端快捷键与底部导航；[`LeftSidebarPane`](lib/features/shell/ui/sidebar/left_sidebar_pane.dart)、[`CenterStagePane`](lib/features/shell/ui/center/center_stage_pane.dart)（含 `MultiBlocListener` + [`WorkbenchScrollAdapter`](lib/features/shell/ui/center/workbench_scroll_adapter.dart) 滚动同步）与 [`RightDockPane`](lib/features/shell/ui/dock/right_dock_pane.dart) 各自局部订阅所需 BLoC，零父级 state prop-drilling；壳层自身内部组件按区域放在 `features/shell/ui/<区域>/`，各业务域 UI 归位到对应 `features/<domain>/ui/`（大模块按子域分组，见下方索引）。跨文件使用的组件为公开类，仅单文件内使用的保持 `_` 私有；[`test/architecture_test.dart`](test/architecture_test.dart) 已移除环路白名单，全库零循环导入。
  - **演进原则**：一个文件只放一个职责（一个视图/一组紧密相关的组件/一组纯函数）；状态与领域合并逻辑放 `features/<domain>/state/`，业务 UI 放对应 `features/<domain>/ui/`（如 `governance/ui/{roles,executors,projects,stages,shared}/`、`tickets/ui/{board,detail,inspector,shared}/`），跨区域纯 UI 基础组件与视觉令牌位于 `core/widgets/` 与 `core/theme/app_visual_tokens.dart`，共享对话状态投影、滚动与多态卡片收口于 `features/conversation/`。Stage/对话视图通过构造参数接收数据与回调（如 `scrollController`、`onJumpToMessage`），不反向依赖 `CenterStagePane` 的内部状态；`shell/` 内不允许循环导入。
  - **对话交互统一**：主会话、任务对话、计划对话、Board/右栏任务详情共用同一对话基础设施——[`ConversationTimelineProjector`](lib/features/conversation/state/conversation_timeline_projector.dart) + [`ConversationPane`](lib/features/conversation/ui/conversation_pane.dart) + [`ConversationBubble`](lib/features/conversation/ui/conversation_bubble.dart)（经 [`CardRendererRegistry`](lib/features/conversation/ui/cards/card_renderer_registry.dart) 分发 `ui/cards/*`）+ [`ChatScrollCoordinator`](lib/features/conversation/ui/chat_scroll_coordinator.dart)（含窄 [`ChatSlotState`](lib/features/conversation/ui/chat_scroll_coordinator.dart) `syncSlot` 与独立 slot 的 `bindStandaloneSlot` / `noteStandaloneContentChanged`）+ [`WorkbenchComposer`](lib/features/shell/ui/center/workbench_composer.dart)（可用 `onSubmitOverride` 保留 `@plan` / ticket reply 语义）。禁止再为这些场景另起简易 `ListView` + `SaTextField` 输入框。唯一例外：结构化提问卡（`InlineQuestionCard`，对应 `ask_user_question`）上的每题自由文本输入使用卡片自带的轻量 `SaTextField`，不嵌入 `WorkbenchComposer`——共享草稿/焦点/提及状态在每张卡片一个实例时会互相争抢，理由见 [postmortem 2026-12-14 handback inline reply](../../docs/postmortems/2026-12-14-handback-inline-reply.md)。

---

## 2. 目录结构与文件索引

```text
clients/gui/
├── pubspec.yaml                              # 依赖与 SDK 版本约束
├── analysis_options.yaml                     # flutter_lints 规则配置
├── lib/
│   ├── main.dart                             # 应用入口：初始化 SharedPreferences、ConnectionBloc 与轮询间隔
│   ├── app/
│   │   └── app.dart                          # SuperAgentGuiApp：注入 FTheme（light/dark desktop）与认证路由切换
│   ├── core/
│   │   ├── config/                           # AppDefaults（默认 Hub URL/轮询间隔）与 ModelPresets（模型预设目录）
│   │   ├── local_hub/                        # LocalHubSupervisor 抽象 + Desktop 实现（本机自动初始化/启动/复用/退出策略与 PATH 解析）
│   │   ├── models/                           # 领域 DTO：hub_models.dart（统一导出 barrel）、composer_reply_target.dart + connection/hub_error/hub_status/ticket/conversation/governance/insights/plan/fs/terminal_models
│   │   ├── network/hub_rpc_channel.dart      # 底层 HubRpcChannel 接口（HTTP/WS 复用）
│   │   ├── protocol/superagent_client.dart   # SuperAgentTransport + SuperAgentClient（实现 HubRpcChannel，仅由 ConnectionBloc/data 层使用）
│   │   ├── state/async_data_slice.dart       # 纯 Dart 异步切片状态包装 AsyncDataSlice<T>（data / isLoading / hasLoaded / error）
│   │   ├── storage/                          # 4 个窄存储接口（ConnectionProfile / LocalHubPrefs / RouterHistory / UiPreferences）+ ConnectionStorage 实现
│   │   ├── theme/                            # app_visual_tokens.dart（ThemeExtension 与光/暗色板视觉令牌）
│   │   ├── timezone/                         # iana_timezone.dart（内置精简 IANA 时区库初始化、校验、偏移与预览格式化）
│   │   ├── widgets/                          # 纯 UI 基础组件（uniform_selection_area、markdown_message_body、action_feedback、role_avatar、layout_primitives、editorial_card_primitives、status_indicators 等）
│   │   └── platform/                         # 可注入平台端口（DirectoryPickerPort、PasteboardImagesPort、system_fonts、macos_window_chrome）
│   ├── data/
│   │   ├── repositories/                     # 7 个窄领域 Repository 端口（Ticket / Plan / Conversation / Governance / Insights / WorkspaceFs / Terminal）+ HubRepositories
│   │   └── sync/                             # ConnectionSessionPort 与 HubSyncCoordinator（统一 syncGeneration、WS/本地失效过滤、合并刷新与可注入 Timer）
│   └── features/                               # 按业务域垂直切片，每个域内部统一划分为 state/ + ui/（terminal 另设 adapter/）
│       ├── connect/
│       │   ├── state/                        # ConnectionBloc（实现 ConnectionSessionPort）、ConnectionEvent、HubConnectionState
│       │   └── ui/connect_view.dart          # Hub URL 与 Bearer Token 登录页（零 storage 直连）
│       ├── conversation/
│       │   ├── state/                        # conversation_timeline_projector（projectTaskDetailItems）、conversation_timeline、card_summary_formatter、service_notice
│       │   └── ui/                           # conversation_pane、conversation_bubble、chat_scroll_coordinator（BLoC 无关）、conversation_scroll_frame、lazy_conversation_list、activity_widgets、child_report_receipt_tile、conversation_minimap、main_session_progress、telegram_widgets + cards/（CardRendererRegistry + 7 种卡片渲染器）
│       ├── file_browser/
│       │   ├── state/file_browser_cubit.dart # FileBrowserCubit：目录树加载、根目录边界夹紧、文件预览与防抖搜索
│       │   └── ui/                           # file_browser_tab、file_type_icon、code_syntax_highlighter
│       ├── governance/
│       │   ├── state/governance_bloc.dart    # GovernanceBloc：角色、项目、Profile、Cron、Skills 加载与增删改
│       │   └── ui/                           # executors/、projects/、roles/、stages/（cron/main_session/skills）、shared/
│       ├── insights/
│       │   ├── state/insights_bloc.dart      # InsightsBloc：决策库/记忆与用量的加载、编辑与记录
│       │   └── ui/                           # decisions_stage、memory_editor_dialog、observability_stage
│       ├── main_session/
│       │   ├── state/                        # MainSessionBloc（Ask/Reply、routerHistory、流与轮询）、router_sync、service_notice（复用并补充 Router ack）
│       │   └── ui/                           # router_conversation_view、router_history_{card,bubbles}、router_timeline_builder、live_working_reply_card、active_plans_composer_strip、attention_decision_bar
│       ├── plans/
│       │   ├── state/plans_bloc.dart         # PlansBloc：Plan 列表、详情、步骤与审批控制
│       │   └── ui/                           # plans_stage、plan_detail_view、plan_conversation_tab、plan_editor_dialog、plan_steps_graph、plan_timeline_view
│       ├── terminal/
│       │   ├── adapter/                      # terminal_adapter（条件导出 native / stub）
│       │   ├── state/terminal_session_registry.dart # TerminalSessionRegistry：管理多终端 Tab PTY/WS 会话
│       │   └── ui/terminal_tab.dart          # 终端 Tab 视图（零 features/shell/ 依赖）
│       ├── tickets/
│       │   ├── state/                        # TicketBoardCubit、TicketDetailBloc、ticket_merge 纯函数
│       │   └── ui/                           # board/、detail/（right_panel_task_detail、ticket_execution_view、worker_stream_tab、task_diagnostics_tab）、inspector/、shared/（ticket_list_tile、ticket_actions）
│       └── shell/
│           ├── state/                        # ShellLayoutCubit（NavSection / InspectorTab / WindowSizeClass）、RightDockCubit、attention_summary
│           └── ui/                           # 壳层装配（lobe_shell_view、ui_action_coordinator）与内部区域子目录
│               ├── chrome/                   # banners（错误/离线/暂停横幅）
│               ├── sidebar/                  # left_sidebar_pane（工单与计划侧栏）
│               ├── center/                   # center_stage_{pane,header}、workbench_scroll_adapter、workbench_composer、composer_{mentions,routing_bar}、project_mention
│               ├── dock/                     # right_dock_pane（右侧 Dock 容器）
│               ├── settings/                 # settings_stage（统一设置导航容器）
│               └── dialogs/                  # directory_picker_dialog（Hub 远端目录选择弹窗）
├── macos/Runner/
│   ├── MainFlutterWindow.swift               # 原生 `superagent/directory_picker` MethodChannel（NSOpenPanel）
│   ├── DebugProfile.entitlements             # macOS 调试权限（含 network.client、user-selected.read-only）
│   ├── Release.entitlements                  # macOS 发布权限
│   └── Info.plist                            # 含 NSAllowsLocalNetworking
├── ios/Runner/Info.plist                     # 含 NSAllowsLocalNetworking
├── android/app/src/main/AndroidManifest.xml  # 含 INTERNET 权限与 https VIEW query
└── test/
    ├── architecture_test.dart                # 目录边界守卫 + 零循环导入断言
    ├── support/fake_transport.dart           # 跨测试共享的 FakeTransport
    ├── core_and_transport_test.dart          # DTO/契约、平台权限 Manifest 守卫、选区几何、SuperAgentClient HTTP 传输测试
    ├── conversation_projector_test.dart      # ConversationTimelineProjector 与 ChatScrollCoordinator.syncSlot 单测
    ├── blocs_test.dart                       # ConnectionBloc、GovernanceBloc、InsightsBloc、MainSessionBloc、TicketBoard/Detail 状态流测试
    ├── shell_helpers_test.dart               # @提及、目录解析、WorkbenchScrollAdapter、时间线规划、Stage 表单与 MarkdownMessageBody 纯单测
    └── widget_test.dart                      # LobeShellView G1-G5 与交互流程端到端 Widget 测试
```

### 核心布局与枚举定义（[`shell_layout_cubit.dart`](lib/features/shell/state/shell_layout_cubit.dart)）

- **`NavSection`**：顶级主视图为 `workbench`（对话）、`work`（工作：看板/列表/计划/依赖拓扑/产物库）与 `cron`（定时任务）；低频配置与运维视图收拢至统一设置页 `SettingsStage`（含 `projects` 项目、`mainSession` 主会话、`fleet` 角色、`executors` 本机执行器、`decisions` 团队定论、`observability` 健康与用量、`general` 外观与连接）。
- **统一右侧栏（`RightDockPane`）与 `InspectorTab`**：全应用收敛为单一右侧栏容器 `RightDockPane`（初始为空态启动菜单 `_EmptyDockLauncher`，按需打开）：在计划详情页自动切入上下文 `plan` Tab（`计划产出`，承载 `PlanExecutionDrawer`）；打开工单时自动切入单例 `ticket` Tab（`TicketInspectorPane`，提供 `tasks` / `execution` / `artifacts` 3 个子 Tab，不再重复渲染 `上下文`）；`当前上下文`（`ActiveContextDockTab`）、`文件`、`Git Diff`、`终端` 均为按需可关闭的动态 Tab（可通过空态启动菜单或顶栏 `+` 菜单打开）。
- **`WindowSizeClass` 断点**：`< 600px` 为 `compact`（5 Tab 底部导航 `对话/工作/定时任务/记忆/更多` + 单栏钻取与抽屉），`600px ~ 1023px` 为 `medium`（默认折叠图标栏，`649px ~ 1023px` 可内联展开 `248px` 侧栏、`600px ~ 648px` 以 `248px` 浮层抽屉展开 + 主舞台 + 浮层右侧 Dock），`>= 1024px` 为 `expanded`（侧栏 + 主舞台 + 按需右侧 Dock 三栏布局）。

---

## 3. GUI 功能与 Hub 接口映射

所有网络请求均经 [`SuperAgentTransport`](lib/core/protocol/superagent_client.dart) 发起，对应后端 [`../../src/api/http.ts`](../../src/api/http.ts) 操作名：

| GUI 功能区 / 交互 | 前端位置 | 对应 Hub API `op` |
| :--- | :--- | :--- |
| 连接认证与 Token 校验 | `connect/ui/connect_view.dart` / `connect/state/connection_bloc.dart` | `whoami` |
| 全局状态、健康探针、全局暂停/恢复 | `connect/state/connection_bloc.dart` / `PauseBanner`（`shell/ui/chrome/banners.dart`） | `status`、`pause`、`resume` |
| 主会话（Router）对话流与下达指令 | `main_session/ui/router_conversation_view.dart`、`shell/ui/center/workbench_composer.dart`（Composer） / `main_session/state/main_session_bloc.dart` | `conversation`、`instruct` |
| 工单列表、详情会话、跟进、重开、关闭、归档 | `shell/ui/sidebar/left_sidebar_pane.dart`、`tickets/ui/detail/right_panel_task_detail.dart`、`tickets/ui/detail/ticket_execution_view.dart` / `tickets/state/ticket_board_cubit.dart`、`tickets/state/ticket_detail_bloc.dart`、`main_session/state/main_session_bloc.dart` | `tickets`、`ask`、`messages`、`updates`、`reply`、`reopen`、`close`、`archive`、`unarchive` |
| Work 内联工单详情、实时输出流与反馈 | `tickets/ui/inspector/ticket_inspector_pane.dart`、`tickets/ui/detail/{worker_stream_tab,task_diagnostics_tab}.dart` / `tickets/state/ticket_detail_bloc.dart` | `trace`、`why`、`run`、`run/stream`、`feedback` |
| 项目管理与目录选择（`@project` 补全） | `governance/ui/projects/projects_section.dart`、`shell/ui/dialogs/directory_picker_dialog.dart`、`shell/ui/center/project_mention.dart` / `governance/state/governance_bloc.dart` | `projects`、`projects/save`、`fs/dirs` |
| 统一工作区（看板 / 列表 / 计划 / 依赖拓扑 / 产物库 + `scope` 过滤） | `tickets/ui/board/board_stage.dart`、`tickets/ui/board/deliverables_library_view.dart` | 复用 `tickets`、`plans`、`deliverables`、`projects` 数据 |
| 主会话模型设置（`hub.yaml`） | `governance/ui/stages/main_session_stage.dart` / `governance/state/governance_bloc.dart` | `main-session`、`main-session/save` |
| 角色管理 | `governance/ui/roles/{roles_section,fleet_stage}.dart` / `governance/state/governance_bloc.dart` | `roles`、`roles/save` |
| 本机执行器管理（`workers.yaml`） | `governance/ui/executors/{executors_section,executors_stage}.dart` / `governance/state/governance_bloc.dart` | `profiles`、`profiles/save`（旧多节点 `nodes` 在 v0.6 返回 404 时自动兼容降级） |
| 团队定论库（Decision Log） | `insights/ui/decisions_stage.dart` / `insights/state/insights_bloc.dart` | `decision-log`、`decision-log/add` |
| Token / USD 成本与健康大盘 | `insights/ui/observability_stage.dart` / `insights/state/insights_bloc.dart`（`status` 来自 `connect/state/connection_bloc.dart`） | `status`、`usage` |

---

## 4. 开发与验证命令

```bash
cd clients/gui && flutter pub get --enforce-lockfile                # 按 pubspec.lock 严格安装依赖（不修改锁文件）
cd clients/gui && PUB_HOSTED_URL=https://pub.dev flutter pub get    # 修改 pubspec.yaml 后以 https://pub.dev 刷新 pubspec.lock（忽略本地镜像 PUB_HOSTED_URL）
cd clients/gui && dart format lib test tool                         # 格式化 Dart 源码、测试与工具脚本（仓库根目录可用 npm run gui:format）
cd clients/gui && dart format --output=none --set-exit-if-changed lib test tool  # 严格检查 Dart 格式（仓库根目录可用 npm run gui:format:check）
cd clients/gui && flutter analyze --no-pub                          # 静态分析与 lint 检查（仓库根目录可用 npm run gui:analyze）
cd clients/gui && flutter test --no-pub                             # 运行全量测试（仓库根目录可用 npm run gui:test）
cd clients/gui && flutter test --no-pub --plain-name "xxx"          # 按名称筛选测试
cd clients/gui && flutter build web --release --no-pub              # 构建 Web Release 产物（仓库根目录可用 npm run gui:build:web）
cd clients/gui && flutter build macos --config-only --debug --no-pub  # 在 macOS 上仅生成 Debug Xcode / CocoaPods 配置（不重复编译 app）
cd clients/gui/macos && xcodebuild test -workspace Runner.xcworkspace -scheme Runner -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO  # 在 macOS 上运行原生 RunnerTests（需先执行 flutter build macos --config-only --debug --no-pub）
cd clients/gui && flutter build macos --release --no-pub            # 在 macOS 上构建 macOS Release 产物（仓库根目录可用 npm run gui:build:macos）
cd clients/gui && flutter run -d macos                              # 启动 macOS 桌面端调试
cd clients/gui && flutter run -d chrome                             # 启动 Web 端调试
```

> CI 门禁（[`../../.github/workflows/ci.yml`](../../.github/workflows/ci.yml)）：每个针对 `master` 的 PR 与 `master` 推送均会通过复合 Action [`../../.github/actions/setup-flutter/action.yml`](../../.github/actions/setup-flutter/action.yml) 从根目录 `.fvmrc` 动态读取 Flutter 版本（Dart `^3.13.7`）、启用 `subosito/flutter-action` 内置缓存并执行 `flutter pub get --enforce-lockfile`，并并行运行 **`gui-static`**（`dart format --output=none --set-exit-if-changed lib test tool` + `flutter analyze --no-pub`）、**`gui-test (1/2)` / `gui-test (2/2)`**（`fail-fast: false`，按排序后的 `test/**/*_test.dart` 索引取模确定性分片执行 `flutter test --no-pub`）与 **`gui-web-build`**（`flutter build web --release --no-pub` 并校验 `build/web/index.html` 与 `build/web/main.dart.js`），最终由轻量聚合门禁 **`gui-verify`**（`needs: [gui-static, gui-test, gui-web-build]`，`if: always()`）统一汇总上报状态，与 `backend-verify`（含 `npm test` 中的 `test/lockfile.test.ts` 对 `clients/gui/pubspec.lock` 直接依赖覆盖、`https://pub.dev` 源地址以及 `.fvmrc` 与工作流/复合 Action 联动的离线校验）并行运行。同时通过 `gui-macos-changes`（检测 `clients/gui/**`、`.fvmrc`、`scripts/run-flutter.mjs`、`.github/workflows/ci.yml`，在 `master` 推送时恒为 `true`）驱动 `gui-macos-verify`（`macos-15` 上同样从 `.fvmrc` 动态读取 Flutter 版本，依次执行 `flutter pub get --enforce-lockfile`、`flutter build macos --config-only --debug --no-pub`、`xcodebuild test -workspace Runner.xcworkspace -scheme Runner -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO`、`flutter build macos --release --no-pub` 及 `SuperAgent.app` / `App.framework` / `Release.entitlements` 冒烟检查），并由 `gui-macos-gate`（`ubuntu-latest`，`if: always()`）提供稳定的必过门禁检查。本地复现各子项可分别运行 `npm run gui:format:check`、`npm run gui:analyze`、`npm run gui:test`、`npm run gui:build:web`、`npm run gui:build:macos` 以及上述 `xcodebuild test` 命令（或在 `clients/gui` 下执行对应 `dart` / `flutter` 命令）。
>
> 本地 Git Pre-commit 钩子（[`../../.githooks/pre-commit`](../../.githooks/pre-commit)）：在仓库根目录执行 `npm install` 会自动配置 `git config core.hooksPath .githooks`，提交暂存 `.dart` 文件前会通过 `scripts/run-dart.mjs` 对暂存内容执行 `dart format --output=none --set-exit-if-changed`（按 `DART_BIN` → `FLUTTER_BIN` 同级 `dart` → `fvm` → `~/fvm/versions/3.47.9/bin/dart` → `PATH` 上的 `dart` 顺序解析 SDK）。

推荐在仓库根目录使用统一的 npm 脚本验证（不要改 `pubspec.yaml`）。这些脚本通过 `scripts/run-flutter.mjs`（按 `FLUTTER_BIN` → `fvm` → `~/fvm/versions/3.47.9/bin/flutter` → `PATH`）与 `scripts/run-dart.mjs`（按 `DART_BIN` → `FLUTTER_BIN` 同级 `dart` → `fvm` → `~/fvm/versions/3.47.9/bin/dart` → `PATH`）自动读取 `.fvmrc` 解析 SDK；干净检出缺少 `clients/gui/.dart_tool/package_config.json` 时会自动先运行 `pub get --enforce-lockfile`，已有缓存时保持 `--no-pub` 离线运行：

```bash
npm run gui:format
npm run gui:format:check
npm run gui:analyze
npm run gui:test
npm run gui:test -- test/contract_test.dart
npm run gui:build:web
npm run gui:build:macos
npm run gui:pub-get
PUB_HOSTED_URL=https://pub.dev npm run gui:pub-get  # 本地配置了镜像 PUB_HOSTED_URL 时，强制以 https://pub.dev 生成可提交的 pubspec.lock
```

> 本地开发可使用镜像 `PUB_HOSTED_URL`，但提交到仓库的 `clients/gui/pubspec.lock` 必须全部指向 `https://pub.dev`；`npm test` 会在提交与 CI 中离线校验直接依赖完整性与 hosted 源地址。

### Release 构建、AOT 冒烟与校验（与 [`../../.github/workflows/release.yml`](../../.github/workflows/release.yml) 同步）

正式发布由 `v*.*.*` 标签触发（`workflow_dispatch` 干跑在只读 `package-checksums` 作业完成产物校验与 `SHA256SUMS.txt` 上传后结束，跳过 `publish` 作业、不创建 GitHub Release），`verify-gui-static`、`verify-gui-test`（通过 `./.github/actions/setup-flutter`）、`build-macos` 与 `build-web` 均严格执行 `flutter pub get --enforce-lockfile` 按 `pubspec.lock` 安装依赖，使用 Flutter `3.47.9` 并通过 `lib/core/build_info.dart` 注入 `SA_COMMIT` 与 `SA_DIRTY=clean`：

```bash
# 在 clients/gui/ 目录执行（示例标签 v0.6.0 → build-name 0.6.0, build-number 6000.1.0）
RELEASE_TAG="v0.6.0"
BUILD_NAME="0.6.0"
BUILD_NUMBER="6000.1.0"
COMMIT_SHA="$(git rev-parse HEAD)"

# macOS Release AOT 构建（Apple Silicon / macOS）
flutter build macos --release \
  --build-name="$BUILD_NAME" \
  --build-number="$BUILD_NUMBER" \
  --dart-define="SA_COMMIT=$COMMIT_SHA" \
  --dart-define="SA_DIRTY=clean"

# macOS Release AOT 冒烟检查（App.framework + 版本元数据 + Release.entitlements）
APP_BUNDLE="build/macos/Build/Products/Release/SuperAgent.app"
test -x "$APP_BUNDLE/Contents/MacOS/SuperAgent"
test -f "$APP_BUNDLE/Contents/Frameworks/App.framework/App"
file -L "$APP_BUNDLE/Contents/Frameworks/App.framework/App" | grep -q "Mach-O"
plutil -lint macos/Runner/Release.entitlements
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' macos/Runner/Release.entitlements)" = "false"
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.network.client' macos/Runner/Release.entitlements)" = "true"
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.files.user-selected.read-only' macos/Runner/Release.entitlements)" = "true"

# Web Release 构建
flutter build web --release \
  --build-name="$BUILD_NAME" \
  --build-number="$BUILD_NUMBER" \
  --dart-define="SA_COMMIT=$COMMIT_SHA" \
  --dart-define="SA_DIRTY=clean"

# 打包、生成并校验 SHA256SUMS.txt 与构建溯源证明（在仓库根目录执行）
mkdir -p ../../dist
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "../../dist/superagent-macos-arm64-${RELEASE_TAG}.zip"
tar -czf "../../dist/superagent-web-${RELEASE_TAG}.tar.gz" -C build/web .
(cd ../../dist && sha256sum "superagent-macos-arm64-${RELEASE_TAG}.zip" "superagent-web-${RELEASE_TAG}.tar.gz" > SHA256SUMS.txt && sha256sum -c SHA256SUMS.txt)
gh attestation verify "../../dist/superagent-macos-arm64-${RELEASE_TAG}.zip" --repo 50ways2sayhard/superagent
gh attestation verify "../../dist/superagent-web-${RELEASE_TAG}.tar.gz" --repo 50ways2sayhard/superagent
gh attestation verify "../../dist/SHA256SUMS.txt" --repo 50ways2sayhard/superagent
```

---

## 5. GUI 最佳实践

1. **BLoC 周期性 Timer 必须可注入且可关闭**：
   - `ConnectionBloc` 的 `healthCheckInterval` 与 `TicketDetailBloc` / `MainSessionBloc` 的 `pollInterval` 在生产入口 [`lib/main.dart`](lib/main.dart) 传入，在测试中保持默认 `null`（不启动周期性 `Timer`），且在断连和 `close()` 时必须取消。否则会直接破坏 `pumpAndSettle` 和 Flutter 测试的无挂起 Timer 断言。
2. **网络健康状态必须主动感知并诚实展示**：
   - 连接可用性由定期 `status()` 健康探针维护（`hubReachable`），并区分连接失败/5xx/超时与 4xx 业务拒绝（`_isConnectivityError`）；断联时必须持续显示常驻提示条（`_HubUnreachableBanner`），不可只在用户点击发送报错时才暴露故障。
3. **严守原生平台权限 Manifest（受单测校验）**：
   - [`test/core_and_transport_test.dart`](test/core_and_transport_test.dart) 直接校验原生配置文件：
     - `macos/Runner/DebugProfile.entitlements` 与 `Release.entitlements` 必须设置 `com.apple.security.app-sandbox = false`（以允许本机 `LocalHubSupervisor` 拉起 `node`/`superagent` 并读取 `~/.superagent/`），同时保留 `com.apple.security.network.client` 与 `com.apple.security.files.user-selected.read-only`。
     - `macos/Runner/Info.plist` 与 `ios/Runner/Info.plist` 必须包含 `NSAllowsLocalNetworking`。
     - `android/app/src/main/AndroidManifest.xml` 必须声明 `android.permission.INTERNET` 及 `VIEW` / `https` `<queries>`。
4. **目录选择双路径与路径解析**：
   - 仅当非 Web、运行在 macOS 且连接本机回环 Hub（`NativeDirectoryPicker.shouldPreferNative`）时走原生 `NSOpenPanel`（`MainFlutterWindow.swift`）；Web、移动端或远程 Hub 统一走 `showDirectoryPickerDialog` 调用后端 `fs/dirs`。
5. **Phase 映射、双向会话与游标规则**：
   - `TicketPhase.fromWire` 必须覆盖已知 `person/*` 状态以及 `ended` / `archived`，且未知 `person/*` 一律映射为 `personUnknown`（绝不能回退为 `idle`）；侧边栏与看板统一按 4 组呈现（`待你决定`、`进行中`、`已结束`、`已归档`）。
   - 工单详情对话流必须同时回放用户输入（`inputs`）与 Agent 回复（`messages`），不要只渲染单向消息；机械回执提示通过 `isHubServiceNotice` / `isAckOrServiceNotice`（`features/conversation/state/service_notice.dart`）过滤避免重复气泡。
   - 严格推进并携带 `conversationCursor` 与 `activityAfter` 游标，避免重复拉取或丢失快速返回的响应。
6. **选区重绘不变量（[`uniform_selection_area.dart`](lib/core/widgets/uniform_selection_area.dart)）**：
   - 自定义选区渲染绝不能假定每个 leaf 的 `selectionRects` 完整覆盖自身；当 leaf 严格落在选区跨度内部时，必须用其 `boundingBoxes` 补全高亮，避免自底向上拖拽时出现漏选空洞。
7. **主题一致性、按需 Inspector 与可测试性**：
   - 交互控件统一使用 `superagent_ui`（`SaButton`、`SaIconButton`、`SaTextField`、`SaSelect`、`SaMultiSelect`、`SaCheckbox`、`SaSwitch`、`SaCard`、`SaBadge`、`SaDialog`、`SaPopover`、`SaMenu`、`SaTooltip`、`SaDivider`、`SaSpinner`、`SaProgress`、`SaBottomNavBar`）及跨路由封装 `showAppDialog`；颜色与排版令牌统一取自 `context.saTokens` / `context.visualTokens` / `context.theme`（纯 `widgets.dart` 的 `AppTheme`，零 `forui` 依赖）。
   - Inspector 默认收起，仅在用户进入工单详情并点击诊断入口时打开。
   - 关键交互控件应分配稳定语义化的 `Key('...')`（如 `connect.*`、`shell.*`），测试一律通过注入 `FakeTransport` 完成，禁止在测试中发起真实网络请求。
