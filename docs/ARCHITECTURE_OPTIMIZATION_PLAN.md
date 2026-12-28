# SuperAgent 全栈分层与模块化架构优化方案（Architecture Optimization Plan）

> 制定日期：2026-12-17  
> 适用范围：后端与 CLI（`src/`）、Flutter GUI（`clients/gui/`）、双端测试体系（`test/` 与 `clients/gui/test/`）及配置目录。  
> 参考基线：[`ARCHITECTURE.md`](../ARCHITECTURE.md)、[`AGENTS.md`](../AGENTS.md)、[`docs/GUI.md`](GUI.md)、[`docs/AGENT_WORKFLOW.md`](AGENT_WORKFLOW.md)、[`docs/postmortems/README.md`](postmortems/README.md)。

---

## 0. 已确认的核心架构决策与边界

### 0.1 已拍板的设计决策
1. **对外接入层外置（`src/api/`）**：将原 `src/hub/clients/http.ts` 与 `fs-browse.ts` 抽离到顶层 `src/api/`；`src/hub/` 彻底移除 `node:http` 依赖，成为传输无关的控制面核心。原 `cli-source` / `guiSource` 归位为事件源，`conversation` 与 `users` 持久化沉回 `src/hub/store/`。
2. **可插拔适配器下沉（`src/adapters/`）**：将 `sources/`（`github` / `cli` / `gui` / `cron` / `internal`）、`runner/`（本机执行器与 `agents/{claude-code,codex,pi}`）、`sessions/`（统一 `pi-durable` 宿主）与 `terminal/`（`node-pty`）统一收拢为顶层 `src/adapters/`，仅实现 `domain` / `protocol` 端口。
3. **CLI 独立为客户端（`clients/cli/`）**：将 `src/cli/` 迁出至 `clients/cli/`，与 `clients/gui/` 平级组成纯客户端目录；`src/` 100% 保持为纯服务端代码。`clients/cli/commands/serve.ts` 作为唯一允许懒加载 `src/server` 的受控桥接点。
4. **配置与代码彻底分离**：
   - 静态配置示例模板从根目录收拢至 `config/examples/`（`hub` / `roles` / `workers` / `capabilities.example.yaml`）；
   - 后端全部配置 Schema、默认值、`SA_*` 环境变量覆盖与 YAML 读写收敛至顶层 `src/config/`；
   - 前端应用配置、轮询常量、统一默认模型目录与 `BuildInfo` 收敛至 `clients/gui/lib/core/config/`。
5. **轻量防劣化机制（不做死板的 Ratchet Guard / LOC 预算）**：
   - **目录即架构**：通过清晰的分层目录 + 极简目录导入守卫测试（`test/architecture.test.ts` 与 `clients/gui/test/architecture_test.dart`）直观看目录、自动验边界；
   - **社区标准静态检查**：后端接入 **Oxlint（`.oxlintrc.json`，原生支持 TS 7.0）**，前端强化 `clients/gui/analysis_options.yaml`，全部收口至 `npm run verify`；
   - **契约与文档闭环**：建立前后端黄金 JSON 契约校验（`test/contracts/`），新建 `GLOSSARY.md` 与 `docs/adr/` 并在三份 `AGENTS.md` 中挂出目录树与“新代码落点对照表”。

### 0.2 明确不做（Non-Goals）与工程红线
- **不恢复 v0.5 BYOM 多节点架构**：彻底清理 GUI 残留的 5 个已废弃 `nodes/*` 与 `profiles/approve` 接口，坚守 v0.6 单节点边界。
- **不削弱既有守卫**：严禁为了“凑绿”调松 `test/architecture.test.ts` 或 `test/e2e/milestones.test.ts` 断言；与 `ARCHITECTURE.md` 存在设计出入时同步更新 §14 偏差表。
- **严守 Standing Rules（[`docs/postmortems/README.md`](postmortems/README.md)）**：
  - 不可信文本隔离：外部消息正文绝不拼进 prompt、RoleCard 或 `journal`；
  - 单写者 + 同事务副作用：域表修改、`journal` 与 `effect`/`outbox` 必须在同一 `tx(db, ...)` 内完成；
  - 可注入时钟与确定性：测试推进时钟并调用 `drain()` 而非 `sleep`，BLoC 周期 `Timer` 必须可注入且测试中默认 `null`；
  - TypeScript 可擦除语法约束（`tsconfig.json` `erasableSyntaxOnly`）：禁用 `enum`/`namespace`/构造参数属性，相对导入带 `.ts`，纯类型使用 `import type`。

---

## 1. 现状盘点与核心架构问题（SOLID / DRY / Deep-Module 视角）

### 1.1 现状规模总览

| 代码域 | 当前目录 | 规模 | 结构特征 |
| :--- | :--- | :--- | :--- |
| **后端与 CLI** | `src/`（7 个顶层目录：`protocol`、`domain`、`hub`、`runner`、`sources`、`cli`、`server`） | **34,492 LOC** | `src/hub/` 占绝对主体（62 文件），内含 `<root>`（11,219L）、`control/`（4,937L）、`session/`（4,483L）、`clients/`（3,739L）、`engine/`（2,771L）、`inspect/`（1,628L）、`terminal/`（472L）、`skills/`（216L） |
| **Flutter GUI** | `clients/gui/lib/`（`app/`、`core/`、`features/`） | **63,560 LOC**<br>（144 文件） | `features/shell/` 及 `widgets/` 超 4.6 万行；Top 15 文件占全端 35.6% 代码 |
| **测试体系** | `test/` + `clients/gui/test/` | **50,217 LOC**<br>（76 文件 / 775 用例） | 后端 21,776L（417 `test()`）；前端 28,441L（196 `test()` + 162 `testWidgets()`） |

### 1.2 后端（`src/`）核心问题

1. **`src/hub/` 内部存在 40 条循环依赖，边界倒置严重**
   - `test/architecture.test.ts` 仅校验 7 个顶层目录，未守卫 `src/hub/` 内部，且正则漏掉 `await import(...)` 与 TS `import('...')` 类型导入。
   - 典型环路：`hub/clients/gui-source.ts -> hub/plans.ts -> hub/engine/context.ts -> hub/plan-sessions.ts -> hub/orchestration.ts -> hub/engine/assignments.ts -> hub/engine/reports.ts -> hub/roles.ts -> hub/engine/intake.ts -> hub/clients/gui-source.ts`。
   - `engine/` 反向依赖 `clients/gui-source`、`inspect/views`、`control`；`hub.ts` 直接引入 `node:http`。

2. **“领域表唯一写入者”不变量已瓦解，`hub_state` 沦为隐式状态机**
   - 共 **32 个 `src/hub/` 文件**直接执行 550+ 条原生 `.prepare(` 或 `tx(`，包括 HTTP 接入层 `src/hub/clients/http.ts`（14 处直接 SQL）与 `gui-source.ts`（28 处）。
   - `hub_state` KV 表被当作无类型全局状态机跨文件读写（`ticket_stopped:*` 跨 9 文件、`role_session_failed:*` 跨 8 文件、`role_final_report:*` 跨 6 文件），多起 postmortem 均源于状态切换时漏清某个魔法键。

3. **SRP 巨石模块与超长函数**
   - `src/hub/control/engine.ts`（3,444L）：混杂 RBAC、直接写库审计、500 行 `executeProposalRecord` 大开关、10 个子域工具与路径校验。
   - `src/hub/plans.ts`（2,721L）：状态码、DAG 校验、CRUD、执行编排、Inbox 卡片、Context 构造、Markdown 导出全混在一起。
   - `src/hub/roles.ts`（2,448L）：`RoleEngine`、`ReviewCycle` 状态机、Worker 报告、卡片调度与 `AutoRoleSessions` 耦合。
   - `src/hub/clients/http.ts`（2,058L）：鉴权、REST 特殊分支、`ROUTES` 82 个路由、JSON 校验、文件/图片处理与直接 SQL 混在单文件。
   - `src/hub/hub.ts`（1,478L）：`openHub()` 单函数超 **1,050 行**（L425–L1478）。
   - `src/hub/session/engine.ts`（1,303L）：主会话路由、工具回调、历史上下文拼接全部堆叠。

4. **ISP / DRY 违规与死代码**
   - **三重门面透传**：新增任何 Hub 能力均需在 `Hub`（56 成员）→ `ClientApiDeps`（68 成员）→ `ControlDeps`（42 成员）手工重复转发 3 遍；`http.ts` 与 `control/engine.ts` 各自维护一套校验与更新逻辑。
   - **3 套 `pi-durable` 会话宿主重复实现**：`session/pi.ts`（400L）、`role-pi.ts`（277L）、`plan-pi.ts`（297L）各自复制 `openNodeSqliteStorage`、`Harness.open`、`syncModelConfig`、`watchSubmission`、`activeByKey`、`cancel`/`close`，且 `updateRoles()` 热重载已在 `role-pi` 与 `plan-pi` 间产生漂移。
   - **工具函数散落复制**：`~` 展开函数 7 份、`isPathInside` 安全守卫 3 份、`compactText` 2 份；`src/hub/skills/{registry,resolve}.ts`（214L）全库 0 引用。
   - **配置散落**：`hub/settings.ts`、`server/config.ts`、`server/hub-config.ts`、`runner/config.ts` 与根目录 4 个 `*.example.yaml` 混杂在代码与根路径中。

### 1.3 前端 Flutter GUI（`clients/gui/lib/`）核心问题

1. **缺失 Data / Repository 层 + 92 成员 `SuperAgentTransport` 上帝接口（ISP 违规）**
   - `core/protocol/superagent_client.dart`（1,716L）的 `SuperAgentTransport` 塞入 **92 个成员**（4 getter + 88 方法，横跨 12 个域），含 **5 个已废弃 v0.5 BYOM 404 接口**（`nodes`、`createNodeEnrollToken`、`drainNode`、`cordonNode`、`approveProfile`）与 3 个零调用方法（`ask`、`updateTicketDeps`、`listTerminalSessions`）。
   - `TicketBoardCubit` 仅用 2 个方法却依赖全部 92 个成员，测试替身 `FakeTransport` 膨胀至 **2,604 行**。

2. **分层倒置与循环依赖**
   - **14 个 UI / 壳层文件绕过 BLoC 直接调 Transport/Storage**：`file_browser_tab.dart`（1,927L）完全无 BLoC；`settings_stage.dart`、`skills_stage.dart`、`workbench_composer.dart`、`conversation_bubble.dart`、`inline_question_card.dart`、`board_stage.dart`、`plan_detail_view.dart`、`right_panel_task_detail.dart` 等直接在 Widget `State` 调 RPC。
   - **真实文件级循环导入**：`conversation_bubble.dart` ↔ `child_report_receipt_tile.dart`（违反 `clients/gui/AGENTS.md`）。
   - **公共底层与特征倒挂**：`widgets/common/` 反向导入 `features/{plans,tickets,shell}` 与 `app/`；`features/terminal/terminal_session_registry.dart` 依赖 `features/shell/right_dock_cubit.dart`（且 `TerminalSessionRegistry.dispose()` 无人调用）；`features/connect/connect_view.dart` 依赖 `shell/widgets/common`。

3. **BLoC 职责过载、核弹级重载与兄弟互写**
   - `ConnectionBloc`（1,090L）身兼 6 职；`ConnectionRefreshed` 递增 `syncGeneration` 触发全部 6 个数据 BLoC 全量重载。
   - `MainSessionBloc`、`TicketDetailBloc`、`TicketBoardCubit` 直接互相持有并修改；`TicketDetailBloc` 混入 UI 标志位与手写 30 条 LRU 缓存；`ConnectionStorage`（356L）混杂 4 个无关域的 17 个 key。

4. **SRP 巨型 Widget + 根节点重绘风暴 + 30 参数 Prop Drilling**
   - `LobeShellView` 顶层 watch 全部 8 个 BLoC，把状态与 18–30 个参数透传到 `ConversationBubble`（2,331L / 30 参数）与 `WorkbenchComposer`（1,951L / 18 参数），同时仍有 37 个深层文件内部自行 `context.read/watch`。

5. **DRY / OCP / DIP 违规（近期 Postmortem 根源）**
   - **4 套分裂的对话时间线**（Main / Ticket / Plan / RightPanelTaskDetail）：`RightPanelTaskDetail` 手工逐字段重建 `ConversationItemView` 时漏掉 `questionCard` / `proposalCard` / `proposalCards` / `actionReceipts` / `planChangeReceipt` / `originMeta` 6 个字段；`TicketConversationView` 与 `RightPanelTaskDetail` 复制了不完整的回执过滤。
   - **重复样板与漂移**：4 份 WS `hub.changed` 订阅、3 份轮询 `Timer`、2 份刷新合并队列、2 份已漂移的模型下拉目录（`role_editor_card.dart` vs `main_session_stage.dart`）、6 份 `PlanStatus` 颜色映射、3 份 `startTicket` + 刷新；`NativeDirectoryPicker` 与 `NativePasteboardImages` 静态绑定 `MethodChannel`（不可注入替换）。

### 1.4 测试体系与跨端契约核心问题

1. **后端测试（`test/`）**
   - 巨型单测文件：`client-api.test.ts`（2,857L）、`roles.test.ts`（2,597L）、`plans.test.ts`（2,554L）。
   - 夹具复制与泄漏：`MainSession` fake 复制 42 次、`ScriptedRoleSessions` 4 份、`startApiServer` 3 份、`guiDirect` 4 份；68 处原始 `mkdtempSync` 未清理；`test/support/skill-packs.ts` 死代码。
   - 越界耦合内部实现：17 个测试文件直接执行 **108 条原始 SQL**；`plans.test.ts` 用 `as any` 调 3 个 Runner Adapter 私有 `.args()`；`test/e2e/control-plane.test.ts` 导入 6 个 `src/hub` 模块并直连 SQLite（违反黑盒 E2E 边界）；`test/spike/` 混放废弃实验代码与生产单测。

2. **前端测试（`clients/gui/test/`）**
   - **倒金字塔严重**：**107 / 149（71.8%）** 的 `pumpWidget` 挂载整棵 `SuperAgentGuiApp`；`widget_test.dart` 膨胀至 **10,351L**、`shell_helpers_test.dart` 4,750L、`plans_test.dart` 4,031L；缺乏共享 `pumpShell` harness（105 次重复初始化）。
   - 无 Dart 目录边界测试；`SuperAgentClient` 仅覆盖 **24 / 81（29.6%）** 客户端方法。

3. **跨端契约零校验（已暴露真实线上 Bug）**
   - **真实线上 Bug**：删除被活跃工单引用的角色返回 409 时，后端 `hub.ts` + `http.ts` 仅返回 `{ error }`、**从未返回 `activeTickets` 数组**；前端 `GovernanceBloc` 读取永远为 `[]`，却被 `FakeTransport` 伪造数据掩盖。
   - **其他漂移**：5 个废弃 BYOM 接口线上全 404；WS `hub.changed` 的 `proposal`/`settings` 前端无人监听；`projects/save` 的 `warnings`、`proposals/confirm` 的 `result`/`receipt` 等字段被前端丢弃。

---

## 2. 目标分层架构与全仓目录设计

### 2.1 全仓目标目录全景（目录即分层）

```text
superagent/
├── config/
│   └── examples/              # 静态配置示例（hub / roles / workers / capabilities.example.yaml）
├── docs/
│   ├── adr/                   # 轻量架构决策记录（ADR-0001 ~ 0004 + README 索引）
│   └── postmortems/
├── GLOSSARY.md                # 领域与架构统一术语表
├── .oxlintrc.json             # Oxlint 静态检查配置（原生支持 TS 7.0，接入 npm run verify）
├── src/                       # 【纯服务端】Node.js TypeScript
│   ├── protocol/              #   L1 跨端/跨进程纯契约（DTO / WS 帧 / Report 清洗）
│   ├── domain/                #   L1 领域端口（Source / Trigger）
│   ├── config/                #   L1 配置层（Schema / 默认值 / SA_* ENV / YAML 读写）
│   │                          #      (defaults / hub / capabilities / roles / projects / rules / cron / workers)
│   ├── hub/                   #   L2-L3 控制面核心（纯业务，零 node:http、零 YAML I/O、零 SDK 耦合）
│   │   ├── shared/            #     纯工具（path-guard / mentions / types）
│   │   ├── store/             #     唯一 SQLite 读写层（db / ticket / plan / conversation / users / effect / governance）
│   │   ├── services/          #     领域服务（ticket / role / plan / question / governance / diagnostics / proposal / pump）
│   │   ├── control/           #     对话式控制编排（sa_* 工具契约 + ProposalGate）
│   │   └── hub.ts             #     纯组合根（装配 store → services → 生命周期钩子）
│   ├── adapters/              #   L2 可插拔适配层
│   │   ├── sources/           #     github / cli / gui / cron / internal
│   │   ├── runner/            #     本地 Runner + agents/{claude-code,codex,pi} + 运行时探测
│   │   ├── sessions/          #     统一 PiSessionHost + main/role/plan 轻量扩展
│   │   └── terminal/          #     node-pty 终端适配
│   ├── api/                   #   L4 对外 HTTP / WS 网关（http / ws / terminal-ws / fs-browse / routes/*）
│   └── server/                #   L4 进程入口与总装配（连接 config + hub + adapters + api）
├── clients/                   # 【全部客户端】
│   ├── cli/                   #   `superagent` CLI 客户端（原 src/cli/）
│   └── gui/                   #   Flutter 桌面/Web 客户端
│       ├── lib/
│       │   ├── main.dart
│       │   ├── app/           #     根装配（Repository/BLoC Provider、Theme）
│       │   ├── core/          #     L1 基础设施（config / network / models / storage / platform / local_hub / theme / widgets）
│       │   ├── data/          #     L2 数据与同步层（repositories/ 7 个窄端口 + sync/ HubSyncCoordinator）
│       │   └── features/      #     L3 state/ + L4 ui/（connect / main_session / tickets / plans /
│       │                      #       governance / insights / file_browser / terminal / conversation / shell）
│       └── test/              #   architecture_test / contract_test / support / core / data / features / integration
└── test/                      # 后端测试、跨端黄金契约、目录守卫与黑盒 E2E
    ├── architecture.test.ts   #   顶层 + src/hub/ 内部 + clients/cli/ + test/e2e/ 边界守卫
    ├── contracts/             #   黄金 JSON 契约快照与前后端 op 齐性校验
    ├── support/               #   统一测试夹具（hub / fakes / api-server / tmp）
    ├── {config,hub,adapters,api,server,cli}/  # 与源码一一镜像的单元测试
    └── e2e/                   #   严格黑盒 CLI 里程碑 E2E（禁止导入 src/）
```

### 2.2 后端依赖矩阵与层间通信

| 模块 | 允许导入的内部模块 | 关键约束 |
| :--- | :--- | :--- |
| `src/protocol` | 无 | 纯契约 |
| `src/domain` | 无 | 纯端口 |
| `src/config` | `protocol`, `domain` | 统一配置解析、默认值、YAML/ENV 读写 |
| `src/hub` | `domain`, `protocol`, `config`（仅类型/纯函数） | 内部严格 `shared ← store ← services ← control / hub.ts`；**非 `store/` 禁 SQL**；禁止导入 `api` / `adapters` / `server` |
| `src/adapters` | `domain`, `protocol`, `config` | 实现 `Source` / `Executor` / `Sessions` / `Terminal` 端口，不碰 Hub SQLite |
| `src/api` | `hub`, `protocol`, `domain`, `config` | 唯一对外 HTTP/WS 网关，按域拆分路由，只调用 `hub` 暴露的窄服务接口，零 SQL |
| `src/server` | 全部服务端顶层模块 | 纯进程启动与总装配根 |
| `clients/cli` | `src/protocol`, `src/config` | **唯一单文件例外**：`clients/cli/commands/serve.ts` 允许懒加载 `src/server`（`package.json` 的 `bin.superagent` 指向 `clients/cli/main.ts`） |

> **过渡耦合拆解说明**：原 `src/runner/config.ts` 拆分为两部分——`workers.yaml` 的 Schema/解析/保存迁入 `src/config/workers.ts`，本机运行时探测（`probeLocalRuntimes`、`adapterFor`、`discoverLocalSkills`）留在 `src/adapters/runner/`，确保 `config` 不反向依赖 `adapters`。

```mermaid
flowchart TB
  API["L4 对外接入与装配: src/api + src/server"]
  SVC["L3 控制面领域服务: src/hub/services + control + hub.ts"]
  STO["L2 持久化与适配层: src/hub/store + src/adapters"]
  COR["L1 纯契约与配置: src/protocol + src/domain + src/config"]

  API --> SVC
  SVC --> STO
  STO --> COR
  SVC -.->|"事务内生命周期钩子 (onTicketEnded 等)"| SVC
  SVC -.->|"提交后通知 (EventBus / Outbox / EffectPump)"| API
```

**后端通信机制**：
- **同步调用**：严格向下 `api → services → store`，统一参数校验与领域错误（`DomainError`）下沉至 `services/`，HTTP 路由与 `sa_*` 对话控制工具共用同一入口。
- **事务内跨领域联动（消除 40 条环路）**：由 `hub.ts` 在组合根注册生命周期钩子（例如 `onTicketEnded` → `PlanService.syncStatus` / `QuestionService.dismissForTicket`），服务间无需彼此 import。
- **异步与实时推送**：事务内原子落库域表 + `journal` + `effect`/`outbox`；提交后由 `EventBus` 推送 WS `hub.changed` 并唤醒 `EffectPump` 驱动 `adapters/runner` 与 `adapters/sessions`。

### 2.3 前端 4 层架构与层间通信

```mermaid
flowchart TB
  UI["L4 Presentation: features/*/ui + features/conversation + shell"]
  ST["L3 Application State: features/*/state (BLoC / Cubit)"]
  DA["L2 Data & Sync: data/repositories (7 窄端口) + HubSyncCoordinator"]
  CO["L1 Core: core/{config,network,models,storage,platform,local_hub,theme,widgets}"]

  UI --> ST
  ST --> DA
  DA --> CO
```

**前端核心重构与通信机制**：
- **拆解 92 成员上帝接口**：底层由深模块 `HubRpcChannel`（`core/network/`）隐藏 HTTP/WS 复用、鉴权、重连与请求关联；向上经 `data/repositories/` 暴露 **7 个窄端口**（`Ticket`、`Plan`、`Conversation`、`Governance`、`Insights`、`WorkspaceFs`、`Terminal`），清理 5 个废弃 BYOM 接口与 3 个零调用方法。
- **统一同步协调器**：`HubSyncCoordinator`（`data/sync/`）收编 `ConnectionFollower`、4 份 WS `hub.changed` 过滤、2 份刷新合并队列与 3 份可注入 `Timer`；数据 BLoC 仅依赖窄 `ConnectionSessionPort`，不再直连 `ConnectionBloc` 或触发全应用级 `ConnectionRefreshed`。
- **消除 UI 越层与重绘风暴**：抽出 `FileBrowserCubit` 并收归 14 处直接 RPC 调用；`LobeShellView` 只 watch 壳层布局状态，各面板使用 `BlocSelector` 局部订阅，消除 30 参数 Prop Drilling。
- **统一对话管道**：`features/conversation/` 提供纯函数 `ConversationTimelineProjector`（密封 `TimelineEntry` + 共享 `isAckOrServiceNotice`）、统一 `ConversationPane` 与多态 `CardRendererRegistry`，彻底打破 `ConversationBubble` 循环依赖并消除 4 套对话分叉。
- **跨 Feature 通信**：写操作或 WS 到达后由对应 `Repository` 发出细粒度失效事件流，目标 BLoC 经 `HubSyncCoordinator` 按需刷新，解除兄弟 BLoC 互写。

---

## 3. 轻量防劣化体系

摒弃死板的 Ratchet Guard 与单文件 LOC 硬性预算，采用 **4 项轻量、直观、社区标准化的防线**：

1. **目录边界守卫（看目录即可核对）**：
   - 升级 `test/architecture.test.ts`：用 TypeScript AST 解析所有静态/动态/类型导入，按上述目录矩阵校验顶层模块、`src/hub/` 内部 4 层、`clients/cli/` 唯一例外、`store/` 唯一 SQL 写入及 `test/e2e/` 黑盒纯度。
   - 新增 `clients/gui/test/architecture_test.dart`：按目录矩阵校验 `core/ → data/ → features/` 单向依赖、全库零循环导入、以及 `ui/` 禁止导入 `core/network/` 或 `core/storage/`。
2. **社区标准静态检查统一收口至 `npm run verify`**：
   - **后端引入 Oxlint（`.oxlintrc.json`）**：原生支持 TypeScript 7.0（`typescript-eslint` 尚不支持 TS 7.0），启用 `typescript` 与 `import` 插件（含 `import/no-cycle`、`import/no-duplicates`、`typescript/consistent-type-imports`、`no-unused-vars`、`prefer-const`、`eqeqeq` 等社区最佳实践规则）。
   - **前端强化 `clients/gui/analysis_options.yaml`**：在 `flutter_lints` 基础上开启 `cancel_subscriptions`、`close_sinks`、`unawaited_futures`、`avoid_relative_lib_imports`、`depend_on_referenced_packages`，并按重构节奏逐步加强严格类型检查。
   - **统一验证入口（`package.json`）**：
     ```json
     "lint": "oxlint src test",
     "verify": "npm run typecheck && npm run lint && npm test && npm run gui:analyze && npm run gui:test"
     ```
3. **跨端黄金 JSON 契约校验（终结 Fake 掩盖真 Bug）**：
   - `test/contracts/` 用真实内存 Hub 生成核心响应、错误信封（含 `409` `activeTickets`）与 WS 帧快照，并自动核对后端 `ROUTES` 与前端调用清单的 op 齐性；
   - `clients/gui/test/contract_test.dart` 直接读取该快照跑全量 Dart `fromJson` 与关键字段断言。
4. **文档与 AI 协作指引闭环**：
   - 新建 `GLOSSARY.md` 与 `docs/adr/`（`ADR-0001` 后端目录与单写者 Store、`ADR-0002` 前端 4 层与窄 Repository、`ADR-0003` 跨端契约与镜像测试、`ADR-0004` 统一对话管道）；
   - 更新根 `AGENTS.md`、`src/AGENTS.md`、`clients/gui/AGENTS.md`：明示最新分层目录树、配置归属、层间通信规则、“新代码落点对照表”以及 `GLOSSARY.md` + `docs/adr/README.md` 索引。

---

## 4. 分阶段实施路线图（Phase 0 – Phase 4）

每阶段均按小步可回滚增量推进，以 `npm run verify` 全绿为收口门槛：

| 阶段 | 主题 | 核心交付物 | 状态 | 验收标准 |
| :--- | :--- | :--- | :--- | :--- |
| **Phase 0** | 工具、契约、配置模板与文档基座 | Oxlint + 强化 `analysis_options.yaml` + 更新 `npm run verify`；迁移 `*.example.yaml` 至 `config/examples/`；建 `GLOSSARY.md`、`docs/adr/` 与更新三份 `AGENTS.md`；建 `test/contracts/` 黄金契约并修复 `roles/save` 409 `activeTickets` 缺陷、清理 5 个废弃 BYOM 接口 | 已完成 | `npm run verify` 全绿，跨端契约与 409 回归测试通过 |
| **Phase 1** | 后端外置 `src/api/`、`src/config/`、`src/adapters/`、`clients/cli/` 与 `src/hub/` 4 层化 | 抽离 `src/config/`、`src/api/`、`src/adapters/{sources,runner,sessions,terminal}` 与 `clients/cli/`；整合 `src/hub/repos/` + 落地 `src/hub/{shared,store}/`、合并 `PiSessionHost`、精简 `hub.ts`；升级 `test/architecture.test.ts` | 已完成 | `src/hub/` 零循环、非 `store.ts`/`repos/` 零 SQL、`src/hub/` 零 `node:http`、`npm run verify` 全绿 |
| **Phase 2** | 前端 `core/config/` + `data/` 层与 BLoC 退耦 | 落地 `core/config/`、`core/network/HubRpcChannel`、`data/repositories/`（7 窄端口）与 `HubSyncCoordinator`；消除 14 处 UI 越层调用；抽出 `FileBrowserCubit`；拆分 `ConnectionStorage`；落地 `architecture_test.dart` | 已完成 | UI 零直连 Transport/Storage、零跨 BLoC 核弹刷新、`npm run verify` 全绿 |
| **Phase 3** | 前端对话统一与 UI 瘦身 | 落地 `features/conversation/`（`ConversationTimelineProjector` + `ConversationPane` + `CardRendererRegistry`）与 `core/widgets/`；打破 `ConversationBubble` 循环依赖；`LobeShellView` 改为局部 `BlocSelector` 订阅 | 已完成 | 4 套对话收口为 1、全端零循环导入、`npm run verify` 全绿 |
| **Phase 4** | 测试金字塔重建与镜像整理 | 抽取双端共享测试夹具（收敛 42 处 fake、消除 68 处 `mkdtempSync` 泄漏、提供 `pumpShell`）；拆分后端巨型单测与万行 `widget_test.dart`；迁移 `test/e2e/control-plane.test.ts` 并清理死代码 | 待开始 | 测试目录与源码一一镜像、全壳 Widget 挂载比例显著下降、`npm run verify` 全绿 |

---

### 各阶段执行清单（Checklist）

#### Phase 0：工具、契约与文档基座
- [x] 配置 `.oxlintrc.json`（Oxlint 原生支持 TS 7.0，含 `typescript` + `import` 插件与 `import/no-cycle`），在 `package.json` 增加 `lint` 并接入 `verify`（GUI 校验加 `--no-pub`）。
- [x] 更新 `clients/gui/analysis_options.yaml` 引入社区最佳实践规则（`cancel_subscriptions`、`close_sinks`、`avoid_relative_lib_imports`、`depend_on_referenced_packages`、`unawaited_futures`）并修复存量 lint 问题。
- [x] 迁移根目录 4 个 `*.example.yaml` 至 `config/examples/` 并同步文档与引用。
- [x] 新建 `GLOSSARY.md` 与 `docs/adr/{README,0001..0004}.md`，更新三份 `AGENTS.md`。
- [x] 修复 `roles/save` 409 返回 `activeTickets` 缺陷；移除前端 5 个废弃 BYOM 接口与死模型 `FleetNodeView`。
- [x] 建立 `test/contracts/` 黄金 JSON 契约快照与 `clients/gui/test/contract_test.dart`（含 op 齐性守卫）。

#### Phase 1：后端分层与目录重组
- [x] 抽离 `src/config/`（拆出 `src/runner/config.ts` 的 YAML 读写与 `server/{config,hub-config}.ts`、`hub/settings.ts`、`config/models.ts`）。
- [x] 整合 `origin/master` 的 `src/hub/repos/`（15 个 SQL Repository）并落地 `src/hub/store/`（`users`、`conversation`、`journal`、`ticket-flags`、`plan-state`、`ticket-phase`、`client-queries`）与 `src/hub/shared/{path-guard,plan-status,fs-browse}.ts`。
- [x] 合并 `pi.ts` / `role-pi.ts` / `plan-pi.ts` 公共宿主逻辑至 `src/adapters/sessions/pi-host.ts`；将 `sources/`、`runner/`、`sessions/`、`terminal/` 归位 `src/adapters/`（零运行时 `adapters -> hub` 导入）。
- [x] 落地 `Ctx.hooks` 生命周期钩子与 `engine/assignment-ops.ts`，彻底消除 `src/hub/` 全部循环依赖（`import/no-cycle` 全仓升为 `error`），移除 `src/hub/skills/` 与 `repos/skills.ts` 死代码。
- [x] 外置 `src/api/`（按领域拆分 6 个路由模块与 `fs-browse`，完整保留全部 90 个接口且零 SQL / 零 `hub/repos/` 直连），迁出 `clients/cli/` 并更新 `package.json` / `tsconfig.json` / `.oxlintrc.json`。
- [x] 升级 `test/architecture.test.ts` 锁死全仓顶层、`clients/cli/`、`src/hub/` 内部 DAG、零 `node:http`、SQL 零泄漏、`src/api/` 零 `hub/repos/` 与 `hub/repos/` 单向依赖规则。
- [x] 细化 `src/hub/` 与 `src/adapters/sessions/` 子目录归类：`src/hub/` 根目录仅保留 `hub.ts`，其余收拢至 `shared/`、`repos/`、`store/`（含 `db.ts` 与 `journal.ts`）、`services/`、`engine/`（含 `effects.ts`）、`inspect/`、`session/`（含 `main-session.ts`）、`orchestration/`（含 `roles.ts`、`questions.ts`、`plans/`）与 `control/`；`src/adapters/sessions/` 拆为 `shared/`、`main/`、`role/`、`plan/`；清理 `store/conversation.ts -> snooze.ts` 越层依赖与 `engine/journal.ts` 转发壳，并将 `test/architecture.test.ts` 升级为纯目录守卫 + 全 `src/` 运行时零循环检测。

#### Phase 2：前端 Data 层与状态退耦
- [x] 抽离 `core/config/`（`AppDefaults` 与 `ModelPresets` 统一默认模型目录与轮询配置），拆分 `ConnectionStorage` 为 4 个窄存储接口（`ConnectionProfileStorage`、`LocalHubPrefsStorage`、`RouterHistoryStorage`、`UiPreferencesStorage`），可注入化平台接口（`DirectoryPickerPort`、`PasteboardImagesPort`）。
- [x] 落地 `core/network/HubRpcChannel` 与 `data/repositories/` 7 个窄端口（`Ticket`、`Plan`、`Conversation`、`Governance`、`Insights`、`WorkspaceFs`、`Terminal`），新增组合式 Domain Fakes（`test/support/fake_repositories.dart`）。
- [x] 落地 `data/sync/HubSyncCoordinator` 与 `ConnectionSessionPort`，迁移全部 7 个 BLoC/Cubit 并移除 `ConnectionFollower` 与全部跨 BLoC 核弹级 `ConnectionRefreshed`。
- [x] 抽出 `FileBrowserCubit`（`features/file_browser/`），清除全部 14 处 UI 越层直连 Transport/Storage 调用，修复 `TerminalSessionRegistry` 对 `features/shell/` 的依赖倒置与 `SuperAgentGuiApp` 的 `dispose()` 泄漏。
- [x] 新增 `clients/gui/test/architecture_test.dart`、`hub_sync_coordinator_test.dart`、`file_browser_cubit_test.dart` 锁死前端分层与零循环规则。
- [x] 细化 `clients/gui/lib/features/` 全部 9 个功能模块的内部目录为 `state/` + `ui/`（`terminal/` 另设 `adapter/`），并将原 `shell/widgets/{stages,inspector,workbench}` 中的业务 UI 归位到对应域（`governance/ui/{roles,executors,projects,stages,shared}/`、`tickets/ui/{board,detail,inspector}/` 等）；解除 `TerminalTab` 对 `features/shell/` 的依赖，并在 `architecture_test.dart` 启用目录约定的 `state/`/`ui/` 边界校验。

#### Phase 3：前端对话统一与壳层退耦
- [x] 将 `shell/ui/common/` 中的纯 UI 基础组件下沉至 `core/widgets/`，消除 `shell/ui/common/` 与 `connect/` 的反向导入。
- [x] 将 `shell/ui/conversation/` 收口落地至 `features/conversation/`（纯 `ConversationTimelineProjector` + 泛化 `ChatScrollCoordinator` + 统一 `ConversationPane`）。
- [x] 拆分 `ConversationBubble`（提取 `formatCardSummaryMarkdown` 与 7 个卡片渲染器），打破与 `ChildReportReceiptTile` 的循环导入。
- [x] 重构 `LobeShellView` 与下级视图改用 `BlocSelector` 局部订阅，消除 30 参数 Prop Drilling。

#### Phase 4：测试金字塔重建与镜像归位
- [ ] 整合 `test/support/`（共享 Hub / Session / API harness，消除 68 处 `mkdtempSync` 泄漏与 42 处 fake 复制）。
- [ ] 拆分 `test/hub/{client-api,roles,plans}.test.ts`，迁移 `test/e2e/control-plane.test.ts` → `test/hub/control-c4.test.ts`，归位 `test/spike/` 生产单测并清理废弃 spike。
- [ ] 新增 `clients/gui/test/support/pump_shell.dart`，按 `test/features/<domain>/` 拆解万行 `widget_test.dart`、`shell_helpers_test.dart`、`plans_test.dart`、`blocs_test.dart`。
