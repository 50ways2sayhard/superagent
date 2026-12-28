# SuperAgent GUI 客户端：架构设计与里程碑规划

> 本文档定义 SuperAgent 跨平台 GUI 客户端（Desktop / Web / Mobile）的前后端架构、响应式布局规范、状态管理模型与渐进式交付里程碑。核心领域模型与术语严格遵循 [`../ARCHITECTURE.md`](../ARCHITECTURE.md)。

---

## 1. 背景与定位

SuperAgent 并不是传统的单会话问答机器人，而是**以 Ticket（工单）为核心的异步 Agent 控制面 + 唯一出口（Outbox / Inbox）**。

GUI 客户端的目标是提供比 CLI（`superagent`）更直观、高效的可视化交互台，覆盖四类核心场景：
1. **团队主会话（Main Stage）**：默认视图——人直接向 Router 下指令（`instruct`），看到 Router 和各角色像团队成员一样发言；角色是带名字/头像的一等公民。
2. **日常交互与协作（Workbench）**：点开具体 Ticket 后发起/跟进（`ask` / `reply` / `reopen` / `close`）、处理待决（Attention 票拟 / 批红、Deliverable 检视）。
3. **按需诊断（Inspector）**：通过「诊断」按钮唤起，检视 Ticket 的 `trace` 时间线、准入原因（`why`）、Assignment 留档（`summary.json`、`context.json`、`stream.jsonl`）、反馈标注（`feedback`）。不常驻，看完即关。
4. **运维看板与治理（Observability & Decisions）**：Health Board 异常告警、全局暂停开关（`pause` / `resume`）、Token 与 USD 成本报表（`usage` / `metrics`）、团队决策库（`decision-log`）与规则回测（`replay`）、角色与 Worker 配置查看。

### 技术选型與工程位置
- **Monorepo 目录**：`clients/gui/`（与 `src/` 共享同一仓库，协议演进同步验证）
- **框架与 SDK**：Flutter `3.47.9`（Dart `3.13.7`，通过 FVM 锁定版本）
- **UI 组件库**：[`forui`](https://forui.dev)（提供桌面与移动端一致的极简现代工业风设计语言）
- **状态管理**：`flutter_bloc`（`Bloc` + `Cubit`）
- **支持平台**：初步优先支持 **Desktop（macOS / Windows / Linux）** 与 **Web**，通过一套响应式布局自适应 **Mobile（iOS / Android）**。

---

## 2. 整体布局与响应式设计（参考 Noop）

界面参考 [Noop](https://huacnlee.github.io/noop/) 的「主会话 + 团队列表」两栏式设计，结合 `forui` 的 `FScaffold`、`FResizable`、`FSheet` 构建三段式布局。Inspector 不常驻——注意力是预算，诊断只在需要时唤起。

```
+------+------------------------+--------------------------------------------------+
| Nav  |     Left Sidebar       |                Main Stage                        |
| Rail |     (240px~300px)      |             (Expanded, 主会话)                   |
+------+------------------------+--------------------------------------------------+
| [💬] | 🔍 搜索                 | 📌 主会话                                  [实时]|
| 会话 |------------------------|--------------------------------------------------|
|      | 💬 主会话               | [唐僧 11:20]                                     |
| [📋] | 🧠 记忆                 |  已写入 policies/autonomy.md 团队硬规则：         |
| 工单 |                        |  禁止向任何 Git 仓库提交临时 PNG 截图…            |
|      | 待你决定                |                                                  |
| [📜] |  没有待办，团队在自己推 | [猪八戒 11:26]                                   |
| 决策 |                        |  nsh: CI runs gallery tests with --target gpui   |
| [📊] | 进行中              1   |  under Xvfb nsh#1169 已由你在 03:16 UTC 合并…    |
| 观测 |  ● pr-review · 11-07    |                                                  |
|      |                        | ┌─ 人的指令 ──────────────────────────┐          |
| [⚙️] | 排队                7   | │ Noop 提交的 PR 不要 draft…          │          |
| 设置 |  ● own-prs-ci · 11-07   | │ gpu-fast Review PR 应该重点看他是否…│          |
|      |  ● nsh: Linux test…     | └─────────────────────────────────────┘          |
|      |  ● …                    |                                                  |
|      | 最近                    | [猪八戒 11:33]                                   |
|      |  ○ pr-review · 11-07    |  own-prs-ci · 2026-11-07 11:32                   |
|      |  ○ macOS 桌面为何…      |  检查了 nsh、gpui-kit、noop 里你还开着的 PR…      |
|      |                        |                                                  |
|      |                        | [+] 给团队下指令，例如：把 nsh 的 gallery 在      |
|      |                        |     Linux 上截图检查一遍                  [发送] |
+------+------------------------+--------------------------------------------------+
```

### 2.1 三段式职责划分

1. **Nav Rail（一级导航轨，最左 56px）**：
   - `会话`（主会话，默认视图）、`工单`（Ticket 看板）、`决策`（decision-log + replay）、`观测`（Health Board + usage）。
   - 底部：Hub 连接状态、`Paused` 徽章、设置。

2. **Left Sidebar（团队视图，240px~300px）**：
   - 顶部固定两项：`主会话`（当前选中态）、`记忆`（团队规则与决策的只读摘要）。
   - `待你决定`：person/* 阶段的 Ticket + 打开的 Attention，置顶红/橙点。
   - `进行中`：working / working/queued 的 Ticket，每条显示角色名、Ticket 短名、运行时长。
   - `排队`：等待角色处理的 Ticket。
   - `最近`：最近结束的 Ticket，默认折叠（只显示数量，展开看列表）。
   - 点击任意 Ticket → 主舞台切换到该 Ticket 的对话详情（不再是主会话）。

3. **Main Stage（主舞台，自适应）**：
   - **默认是「主会话」**：人、Router、各角色在同一个对话流里发言，角色用带头像/名字的气泡（如「唐僧」「猪八戒」对应 `coder`/`reviewer`）。人可以从底部输入框直接对团队下指令（`instruct`）。
   - **Ticket 详情态**：点开左侧某条 Ticket 后切换为该 Ticket 的对话流（消息 + 角色内部讨论 + 批红卡片），顶部 Header 显示短名、Phase、关联 PR、`Close`/`Reopen`、**「诊断」按钮**（唤起 Inspector）。
   - **Composer**：根据当前态路由——主会话时发 `instruct`；Ticket 详情时按 Phase 路由为 `reply` / `reopen`。

### 2.2 Inspector（按需唤起，不常驻）

- 入口：Ticket 详情 Header 的「诊断」按钮，或某条角色消息上的「为什么」上下文操作。
- 形态：**模态右侧抽屉**（`FSheet`，宽 380~480px）或全屏页（Compact 断点）。关闭即返回主舞台。
- 三个 Tab（与 G3 相同）：`Trace & Why`、`Runs`（留档检视）、`Meta`（Mandate / follows）。
- 诊断是一次性的：看完就关，不留分栏占视野。

### 2.3 角色在 GUI 里的一等公民地位

- 角色消息带 `role` 字段，GUI 按 `roles.yaml` 里的名字渲染气泡（可加 emoji/头像）。
- 主会话流混合三类消息：
  - **人说的话**（`instruct`、`reply`）
  - **Router 的话**（deliver 的成品，带 Router 标识）
  - **角色的话**（角色对 Router 的 `report`、角色间的交接说明——以角色名渲染，是团队的「内部对话」）
- 「角色 spawn 了谁、为什么」不必渲染成对话（太吵）；它体现在 Ticket 详情页的事件流里，诊断时去看。

### 2.4 响应式断点

| 断点 | 设备 | 导航 | 列表与详情 | Inspector |
|---|---|---|---|---|
| `>= 1024px` | 桌面 / 宽屏 Web | NavRail 左 | Sidebar + Stage 并排 | 模态右抽屉 |
| `600~1023px` | 平板 / 窄窗 | NavRail 左 | Sidebar (240px) + Stage | 模态右抽屉 |
| `< 600px` | 手机 | 底部 Nav | 单栏钻取（列表 → 详情） | 全屏页 |

---


---

## 3. 前后端架构与协议设计

### 3.1 后端架构现状与演进（Hub Client API）

目前 Hub 已在 `src/hub/clients/http.ts` 暴露了完整的客户端接口，同时支持 HTTP（`POST /api/v1/<op>`）和零依赖 WebSocket（`GET /api/v1/ws?token=<token>`），遵循统一的鉴权模型（`Authorization: Bearer <user token>`）。

#### 现有可直接复用的端点
- **身份与控制**：`whoami`、`pause`、`resume`、`users/add`
- **工单生命周期**：`tickets`、`ask`、`reply`、`reopen`、`close`、`messages`、`updates`
- **可观测与治理**：`status`、`trace`、`why`、`run`、`usage`、`metrics`、`feedback`、`replay`、`decision-log`、`decision-log/add`

#### 为支撑 GUI 需要演进的后端改动（按里程碑渐进合入）
1. **CORS 与 OPTIONS 预检支持（G1）**：Flutter Web 跨域时浏览器发 `OPTIONS` 预检，`clientApi` 需返回 CORS 响应头。
2. **WebSocket 服务端主动事件推送（G2）**：新增无 `id` 的服务端广播帧 `{ event: 'hub.changed', seq, kind, ticketId, assignmentId }`，前端据此局部刷新。遵守游标规则：重连或发 `reply` 前先锁定最新 `seq` / `cursor`。
3. **Ticket 列表摘要增强（G2）**：`TicketView` 补充 `createdAt`、`updatedAt`、`initiator`、`role`、`latestAssignee` 与最新消息预览。
4. **主会话 API（G7）**：
   - 新 Source `gui`（或 `main`）：主会话是一个内置 Thread（id 固定 `main`），所有 Router deliver、角色 report、人的 instruct 都归到它。
   - `GET /api/v1/conversation?cursor=`：主会话消息流（人 / Router / 角色三类，`role` 字段区分），按 `seq` 分页 + WS 推送。
   - `POST /api/v1/instruct`：向主会话发指令，等价于在 `gui` Source 产生一条 explicit Trigger，进正常 Eval → route → dispatch 链路。
   - `GET /api/v1/roles`：返回 `roles.yaml` 的角色清单（name、collaboration、worker 列表、model），供侧边栏「记忆/团队」与气泡渲染。

---

### 3.2 前端架构设计（Flutter + Forui + BLoC）

#### 目录结构（`clients/gui/`）
```text
clients/gui/
├── pubspec.yaml
├── analysis_options.yaml
├── lib/
│   ├── main.dart
│   ├── app/
│   │   ├── app.dart                  # FTheme 注入、亮暗色切换、顶层 BlocProvider
│   │   ├── router.dart               # GoRouter 路由表与认证守卫
│   │   └── breakpoints.dart          # Expanded / Medium / Compact 响应式断点计算
│   ├── core/
│   │   ├── protocol/                 # SuperAgentClient (WebSocket 主通道 + HTTP POST 兜底)
│   │   ├── models/                   # 领域 DTO (TicketView, Phase, TraceEntry, ConversationMsg, RoleInfo, WorkerInfo...)
│   │   └── storage/                  # 连接配置与 Token 本地持久化
│   ├── repositories/
│   │   ├── connection_repository.dart
│   │   ├── conversation_repository.dart  # 主会话消息流 + instruct
│   │   ├── ticket_repository.dart
│   │   ├── roles_repository.dart         # roles.yaml + workers 只读视图
│   │   └── observability_repository.dart
│   └── features/
│       ├── shell/                    # Noop 风格三段式响应式容器 + ShellLayoutCubit
│       ├── connect/                  # Hub 地址与 Token 登录页 + ConnectionBloc
│       ├── conversation/             # 主会话对话流 (ConversationBloc, RoleBubble)
│       ├── workbench/                # Ticket 详情态 (TicketDetailBloc, InspectorCubit 按需唤起)
│       ├── roles/                    # 角色与 Worker 只读列表 (RolesBloc)
│       ├── decisions/                # Decision Log 与 Replay 回测 (DecisionsBloc)
│       └── observability/            # Health Board 与 Usage/Metrics 报表 (ObservabilityBloc)
└── test/                             # Widget 测试、BLoC 单元测试、Fake Hub 协议集成测试
```

#### BLoC 状态流转模型
```mermaid
flowchart TB
    WS["SuperAgentClient<br/>(/api/v1/ws + HTTP fallback)"]
    REPO["Repositories<br/>(Connection / Conversation / Ticket / Roles / Observability)"]

    CBLOC["ConnectionBloc<br/>连接状态 / User / Paused"]
    VBLOC["ConversationBloc<br/>主会话消息流 / instruct / 角色气泡"]
    TBLOC["TicketListBloc<br/>侧边栏：待决定/进行中/排队/最近"]
    DBLOC["TicketDetailBloc<br/>工单详情消息流 / Reply / Close / Reopen"]
    IBLOC["InspectorCubit<br/>按需唤起：Trace / Why / Run 留档 / Feedback"]
    RBLOC["RolesBloc<br/>角色 + Worker 只读列表"]
    OBLOC["ObservabilityBloc<br/>Health Board / Usage / Metrics / Decisions"]

    WS -- "RPC 响应 + Push 事件流" --> REPO
    REPO --> CBLOC & VBLOC & TBLOC & DBLOC & IBLOC & RBLOC & OBLOC
```

---

## 4. 里程碑规划（Milestones）

每个里程碑均包含明确的**后端配合改动**、**前端交付范围**和**可重复执行的验证方式**。

| 阶段 | 名称 | 核心交付范围 | 验收与证据 |
| :--- | :--- | :--- | :--- |
| **G1** | **工程脚手架、传输层与响应式 LobeHub 外壳** | 1. Hub `clientApi` 支持 CORS (`OPTIONS`)。<br/>2. 初始化 `clients/gui/`（Flutter 3.47.9 + `forui` + `flutter_bloc`）。<br/>3. 实现 `SuperAgentClient`（HTTP + WS 协议封装、重连状态机）。<br/>4. 实现连接配置/登录页（Hub URL + Bearer Token，`whoami` 校验）与全局 `Pause/Resume` 状态栏。<br/>5. 实现 LobeHub 风格响应式四栏 Shell（Desktop 三/四栏并排，Mobile 底部导航+钻取）。 | 1. `npm test` 含 CORS 契约测试通过。<br/>2. `flutter test` 覆盖 `ConnectionBloc`、传输层与响应式断点切换。<br/>3. 桌面端与 Chrome Web 连上本地 Hub 通过 `whoami` 鉴权并展示外壳。 |
| **G2** | **工单工作台与对话/批红闭环** | 1. Hub WS 支持状态变更主动推送通知；`tickets` 视图补充时间与执行人摘要。<br/>2. 左侧 Ticket 分组列表（`person/*` 置顶高亮、`working`、`idle`、`ended`）与搜索筛选。<br/>3. 中间对话流（消息时间线、Markdown 渲染、顶部 Phase/PR 状态栏）。<br/>4. 底部 Composer（新建 `ask`、跟进 `reply`、重开 `reopen`、关闭 `close`）与 Attention 批红交互卡片。 | 1. 从 GUI 发起 `ask`，实时观察状态从 `working/queued` → `working` → 收到回复并继续 `reply`。<br/>2. 遵守游标规则：快速返回的回复不丢失。<br/>3. `flutter test` 覆盖 `TicketListBloc` 与 `TicketDetailBloc`。 |
| **G3** | **右侧可观测抽屉（Trace / Why / Run 留档）** | 1. 右侧可折叠 Inspector 抽屉。<br/>2. **Trace & Why 视图**：展示全链路 `journal` 事件流与准入原因，支持一键提交 Decision `feedback`。<br/>3. **Run 留档检视器**：展示历次 Assignment 的耗时、Token/USD 成本、`context.json`、`invocation.json` 与 `stream.jsonl` 明细。 | 1. 选中任意 Ticket 展开右侧栏，可完整检视其 Trace 时间线与每一轮 Agent Run 的输入输出留档，无需翻阅本地 `.runs/` 目录。 |
| **G4** | **Worker 与角色配置查看** | 1. **Workers 视图**：展示 `hub.yaml` `workers:` 中的 Profile 列表（agent / model / satisfies / 当前是否可用）。<br/>2. **Roles 视图**：展示 `roles.yaml` 的角色清单（name、collaboration、workers、model、prompt 摘要），供「记忆 / 团队」侧边栏使用。<br/>3. 不提供 GUI 编辑——配置由 `hub.yaml` / `roles.yaml` 维护，`role reload` 热更新。 | 1. GUI 能看到 workers / roles 只读列表，与配置文件一致。 |
| **G5** | **健康看板、成本报表、决策库与 Web 托管** | 1. **Health Board**：对接 `/api/v1/status`，聚合展示需人工介入的异常项并支持一键跳转。<br/>2. **Usage & Metrics**：按工单与全局展示 Token / 成本统计。<br/>3. **Decision Log & Replay**：管理 `decided` / `wont_do` 决策记录，触发规则回测（`replay`）对比回归。<br/>4. **Web 静态托管**：支持 Hub 直接托管编译后的 Flutter Web 静态产物。 | 1. 全量功能在 Desktop / Web / Mobile 断点下验收通过。<br/>2. `flutter analyze` 与 `flutter test` 全绿。 |
| **G6** | **Router 主舞台、工单命名 Worker 与状态看板** | 1. **默认对话 Router（Main Session）**：连接后主舞台默认进入 `SuperAgent Router` 总控对话模式，用户直接向 Router 提需求，Router 自动路由并展示派发的工单卡片。<br/>2. **Ticket Naming Worker（`title` effect）**：Hub 创建工单后入队 `'title'` effect 生成人类可读标题存入 `hub_state`（`ticket_title:<ticketId>`）并通过 `TicketView.title` 返回，保持 `short_name` 作为不可变工作区目录名。<br/>3. **深层诊断 Inspector**：右侧 Inspector 默认隐藏（`rightInspectorOpen: false`），仅在进入具体工单详情点击「诊断 Trace」按钮时按需唤起。<br/>4. **已结束工单置底默认折叠**：左侧列表底部提供可折叠的 `已结束 (N)` 分组，默认收起。<br/>5. **状态看板（`NavSection.board`）**：按状态分列（排队中、执行中/监听、待人处理、已结束）并支持按项目（`scope`）筛选。 | 1. `test/hub/client-api.test.ts` 验证 Naming Worker 可读标题与项目 `scope`。<br/>2. `flutter test` 验证 Router 默认模式、可读标题、已结束工单折叠、深层诊断唤起及看板项目筛选。 |
| **G7** | **Noop 风格主会话与角色气泡** | 1. Hub：`gui` Source + `GET /api/v1/conversation` + `POST /api/v1/instruct`；角色 report 也路由进主会话 Thread。<br/>2. 侧边栏改为团队视图：主会话 / 记忆 / 待你决定 / 进行中 / 排队 / 最近，Ticket 行显示角色名与运行时长。<br/>3. 主会话消息流混合渲染三类消息（人 / Router / 角色），角色气泡带头像与角色名，支持 Markdown。<br/>4. Ticket 详情态：从侧边栏点入，显示该 Ticket 的对话 + 角色内部讨论，Header 加「诊断」按钮唤起 Inspector（模态）。<br/>5. Composer 按当前态路由 `instruct` / `reply` / `reopen`。 | 1. `POST instruct` 后主会话能实时看到角色气泡的响应链（dispatch → spawn → report → deliver）。<br/>2. `flutter test` 覆盖 conversation 拉取、角色气泡渲染、Ticket 详情态切换。<br/>3. Inspector 只在点击「诊断」时唤起，不常驻。 |

