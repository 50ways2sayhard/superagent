# PRD：SuperAgent 对话式工作台与自维护控制面（Conversational Control Plane & Workspace Assistant）

> **版本**：v1.1（已锁定核心产品决策）  
> **日期**：2026-12-04  
> **适用范围**：SuperAgent Hub 服务端（`src/hub/`、`src/runner/`、`src/protocol/`）+ Flutter GUI 客户端（`clients/gui/`）+ CLI 兼容降级  
> **领域对齐**：严格遵循 [`ARCHITECTURE.md`](../ARCHITECTURE.md) 的「规则写在代码里、判断交给模型」「Hub Engine 单写者」「不可信文本隔离」「Router 不做耗时工程任务、不等待」四大核心原则，并与 [`PLAN_MODE_PRD.md`](PLAN_MODE_PRD.md)、[`RIGHT_DOCK_PRD.md`](RIGHT_DOCK_PRD.md) 保持能力衔接。

---

## 1. 背景、产品目标与架构定位

### 1.1 现状痛点
随着 SuperAgent 功能逐步丰富（项目管理、角色与协作、本机执行器、主会话模型、定时任务、本地技能、计划模式、右侧多标签文件浏览器与终端），用户在日常使用中存在明显的操作割裂：
1. **配置维护路径深**：新增/修改项目、微调角色 Prompt 或模型、切换主会话模型、配置定时任务，都需要切出对话流进入多级「设置」页手工填表，无法顺手在对话里完成。
2. **状态与历史检索效率低**：想快速了解「现在有哪些任务卡住了」「上周那个认证重构任务为什么失败/花了多少钱」「目前有哪些待确认的计划」，必须在侧边栏、看板、计划页、健康大盘和工单 Inspector 之间反复跳转。
3. **对话与右侧工作台割裂**：右侧栏已上线文件浏览器与终端（[`RIGHT_DOCK_PRD.md`](RIGHT_DOCK_PRD.md)），但 Agent 无法在回答问题时同步把相关源码文件打开并定位到目标行，用户仍需自己去目录树里翻找。
4. **控制面操作与工程派单混用成本高**：若为了「改个配置」或「查个历史任务」去建一张 Ticket 并拉起编码 Worker，既慢（数十秒）又危险（Worker 不应绕过 Hub 校验直接改写配置文件）。

### 1.2 核心产品目标
在 SuperAgent 主会话中赋予 Agent **受控的「控制面自维护」与「工作台联动」能力**，构建五大闭环：
1. **对话式自维护（配置与治理）**：通过自然语言并结合现有 **`@` 提及补全语法**（`@role` / `@project` / `@plan:<slug>` / `@file:...`）维护项目、角色、本机执行器、主会话模型、系统设置、定时任务与本地技能，并支持调整 GUI 客户端外观/布局偏好。
2. **对话式全局观测（历史与状态）**：通过自然语言检索历史/进行中/已归档任务（含消息、产物、`why`、`trace` 与 Run 留档分析）、查询全局运行状态/Health Board/Token 用量与上下文占用、查看与管理全部计划。
3. **对话式工作台联动（打开文件与终端/导航）**：一句话让 Agent 搜索并打开指定文件（支持自动展开右侧栏、定位并高亮行号）、打开项目目录/终端（支持 L2 授权后在终端执行命令），或跳转到指定工单、计划、看板与设置子页；支持「边讲代码边在右侧打开」。
4. **宿主级安全护栏与分级确认**：以代码强制约束来源隔离、RBAC 权限（`admin`）与文件白名单，通过 **L0 / L1 / L2 分级策略**与**结构化变更提案卡片（Action Proposal Card）**确保高风险/破坏性变更先看变更摘要、经人确认再落盘或执行。
5. **路由无缝协同**：纯控制面查询与操作由主会话在毫秒至秒级内直接完成，不建多余工单；混合意图（如「新建项目 `@billing` 并让 `@coder` 排查它的单测失败」）先完成控制面操作，再自然派单给对应 Role。

### 1.3 架构定位：为什么放在主会话（Router）控制面层？
SuperAgent 的主会话已承担计划模式（`read_plan` / `execute_plan` / `start_plan_backlog` / `revise_plan`）的受控操作。本特性将其系统化演进为**「主会话控制面工具层（Control-Plane Toolset）」**，并严格划定职责边界：

| 意图类别 | 执行路径 | 耗时与行为边界 |
| :--- | :--- | :--- |
| **控制面只读查询**<br/>（查任务、状态、计划、配置、搜索/预览文件片段） | **主会话直达**（不建 Ticket） | 毫秒级本地 SQLite / 内存状态 / 白名单只读文件访问，严格遵守 Never-Wait |
| **工作台 UI 联动**<br/>（打开文件/目录/空终端、跳转页面、改本地主题字体） | **主会话直达**（下发 `ui.action`） | 异步推送至发起端客户端，同时在对话中附带可复用卡片 |
| **控制面配置、运维写操作与终端命令执行**<br/>（维护项目/角色/设置/Cron、启停工单/计划、终端执行命令） | **主会话直达 + 分级确认**（经 Hub 唯一写者 API） | L1 直接落盘并附回执；L2 生成 `control_proposal` 提案卡片，确认后原子执行并写 `journal` |
| **工程执行任务**<br/>（写代码、改仓库文件、跑测试/构建、深度代码调研、提 PR、`/plan` 起草） | **保持既有链路**（`route accept` → Role → Worker） | 绝不由主会话直接代做，继续走 Ticket / Mandate / Role / Worker 闭环 |
| **混合意图**<br/>（例：「新增项目 X 并让 `@coder` 修它的报错」） | **串联执行** | 先执行（或发起确认）控制面步骤，成功后再 `route accept` 创建并派发工程 Ticket |

### 1.4 非目标（Non-Goals）
- **不做对话式代码修改**：主会话控制面工具**不提供**修改项目源码文件的能力，代码变更一律走 Role/Worker 工单流程。
- **暂不纳入「团队定论库（Decision Log）」对话维护**：团队定论后续将统一重构为「记忆（Memory）」模块，本期不在控制面工具与维护范围内覆盖。
- **不暴露底层凭据与敏感文件**：严禁通过对话读取、展示或修改 `.env`、`auth.json`、用户 Bearer Token 哈希、`hub.db` 二进制文件及宿主机 SSH/TLS 私钥。
- **不支持跨外部渠道提权管理**：来自 GitHub Issue/PR 评论、Webhook、Cron、非人类 Actor 或 `inferred` 候选的消息，永远无权触发任何控制面工具或打开文件动作。
- **不做 Hub 底层进程拓扑热改**：如监听端口、DB 路径、废弃的远程 Node 配置项不在对话维护范围内（保持启动期静态配置校验）。

### 1.5 已锁定产品决策

| 决策项 | 锁定结论 |
| :--- | :--- |
| **1. L1 操作默认策略** | 低风险可逆写入默认「**直接执行 + 回执卡片**」；同时在设置页提供「严格确认模式」开关，开启后 L1 亦升级为提案确认。 |
| **2. 文件访问范围与工单工作区归属** | **归属项目**的工单直接在项目根目录（或 Git 项目工作区）执行；**不归属项目**的独立工单统一在用户文档目录（默认 `~/Documents/SuperAgent/workspaces/<人类可读目录名>`）创建临时工作区，目录名与临时文件名均采用**人类可读命名**。`sa_files` / `open_file` 白名单限定在「已注册本地项目 + 工单/临时工作区 + Run 留档摘要 + 本地技能目录」内，不放开整个 `~/` 宿主机目录。 |
| **3. 打开终端与执行命令** | 仅打开指定目录的终端标签为 **L0（限 `admin`）**；若要求在终端内自动执行某条命令，必须通过 **L2 确认提案卡片**明示 `cwd` 与完整命令，经用户确认授权后才向终端 PTY 写入执行。 |
| **4. 角色 Prompt 编辑 Diff 展示** | 提案卡片本期先展示**「变更摘要 + 关键修改片段」**，底层 `diff_json` 保留完整 `before` / `after` 字段，预留与 Right Dock Phase 2 内置 Diff 查看器的联动位。 |
| **5. `@` 语法选择控制面目标** | 控制面查询与维护全场景支持 `@role`、`@project`、`@plan:<slug>`、`@file:...` 补全选择；主会话路由层显式区分「对实体本身的控制面查询/维护」与「委托角色执行工程任务」，防止误建工单。 |
| **6. 团队定论库（Decision Log）** | 本期不纳入，留待后续统一重构为「记忆（Memory）」模块。 |

---

## 2. 安全模型、权限隔离与分级确认机制（核心护栏）

> **核心原则**：所有安全边界必须在 **Hub 宿主代码与 `beforeTool` Hook 中强制校验**，绝不依赖 System Prompt 的口头约束。

### 2.1 三层宿主硬门禁

#### 门禁一：来源与会话隔离（防外部 Prompt Injection）
- 每次主会话处理某个 `triggerId` 时，宿主维护当前受控调用上下文（绑定触发该轮的 `trigger` 元信息）。
- 所有控制面与工作台工具（`sa_*`）**仅在同时满足以下条件时放行**：
  1. `trigger.actor.human === true`；
  2. `strength === 'explicit'`；
  3. `trigger.addressed === 'direct'` 且来源为受信任直连通道（`source === 'gui'` 或 `source === 'cli'`）。
- 若当前轮次处理的是 GitHub / Webhook / Cron / `inferred` 候选或 Worker `relay` 卡片，宿主层直接拦截任何 `sa_*` 工具调用，返回 `{ ok: false, code: 'FORBIDDEN_SOURCE' }`。

#### 门禁二：RBAC 身份权限（复用 Hub `User.admin`）
通过 `trigger.actor.login` 反查 Hub `users` 权限表，与 [`src/hub/clients/http.ts`](../src/hub/clients/http.ts) 保持完全一致：
- **普通直连人类用户（`admin: false`）**：
  - 允许：查询自身发起的或全局可见的只读工单/计划/运行概览、查看项目/角色/模型/设置只读信息、搜索/打开已注册项目或自身工单工作区内的只读文件、调整自身 GUI 客户端外观偏好、操作自己发起的工单（关闭/重开/停止/归档，与 HTTP API 一致）。
  - 禁止：一切 Hub 级写操作（项目/角色/执行器/主会话模型/自动归档/暂停恢复/定时任务/技能重载/Health 处理）以及打开/执行宿主机终端，直接返回 `403 admin_only`。
- **管理员用户（`admin: true`）**：开放全部控制面读写与工作台联动能力（高风险写操作与终端命令执行仍受 L2 分级确认保护）。

#### 门禁三：工作区落点、文件访问白名单与脱敏边界
- **工单工作区归属规则**：
  - **归属项目**：在项目根目录执行（`local` 项目直接指向项目根目录，`git` 项目按既有规则在项目 worktree/分支目录执行）；
  - **不归属项目**：在用户文档目录（默认 `~/Documents/SuperAgent/workspaces/`，跨平台解析系统 `Documents` 目录，可在配置中覆盖）自动创建**人类可读名称**的临时工作目录（如 `2026-12-04-summarize-api-docs`，重名自动追加 `-2`、`-3`；工单内生成的临时文档/草稿同样采用人类可读文件名，如 `api-summary.md`），既方便用户直接用 Finder / Right Dock 查阅，也隔离于系统配置目录之外。
- **只读白名单根目录**：`sa_files` 与 `sa_ui(open_file)` 仅允许访问：
  1. 已在 `projects.yaml` 注册的 `local` 项目根目录；
  2. 用户有权访问的工单 `workspaceDir`（含上述用户文档目录下的临时工作区）及 `.runs/<assignment>/` 留档摘要；
  3. 本机已加载的 `skills.local` 目录。
- **路径穿越与软链防护**：复用 [`src/hub/clients/fs-browse.ts`](../src/hub/clients/fs-browse.ts) 的 `realpath` + `isPathInside` 校验，阻断 `..` 与指向白名单外的符号链接。
- **敏感文件黑名单（硬拦截）**：无论是否在项目内，一律禁止 `sa_files(read_snippet)` 读取以下模式的文件内容：`.env`、`.env.*`、`*.pem`、`*.key`、`*.p12`、`id_rsa*`、`id_ed25519*`、`auth.json`、`*secret*`、`*credential*`、`hub.db*`。若用户请求打开，仅允许提示受保护原因。
- **上下文大小硬限制**：单次 `read_snippet` 最多返回 **200 行 / 16 KiB**（默认自动按行号窗口截断并给出总行数），避免撑爆长寿主会话上下文。

---

### 2.2 操作风险分级（L0 / L1 / L2）

| 风险等级 | 定义与策略 | 典型操作清单 |
| :--- | :--- | :--- |
| **L0：只读与安全导航** | **直接执行，无需确认**。不修改任何持久化状态。 | • 查询项目/角色/执行器/模型/设置/定时任务/技能<br/>• 检索历史/进行中工单、查看详情/`why`/`trace`/Run 留档分析<br/>• 查看运行状态、Health Board、Token 用量、会话上下文<br/>• 查看计划列表与详情<br/>• 搜索文件、读取代码片段、在 GUI 打开文件/目录/空终端标签（限 `admin`）/跳转页面 |
| **L1：低风险可逆变更** | **默认直接执行**，在主会话输出带前后摘要的**变更回执卡片**（支持跳转查看/快捷撤销）。<br/>*若用户开启「严格确认模式」，L1 亦升级为 L2 提案确认。* | • 新增项目、修改项目描述/分支/`ownerRole`<br/>• 新增角色、修改角色头像/思考强度/协作参数（非破坏性字段）<br/>• 新增定时任务、启停定时任务开关<br/>• 修改自动归档天数（`autoArchiveDays`）<br/>• 热重载本地技能（`skills/reload`）<br/>• 归档/解档已结束工单、重开工单、启动 Backlog 工单、提交 Decision 反馈<br/>• 导出计划为本地 Markdown、归档/解档计划<br/>• 调整 GUI 客户端本地外观/字体/布局偏好 |
| **L2：高影响 / 破坏性 / 命令执行 / 批量变更** | **强制生成待确认提案（`control_proposal`）**，在对话流渲染「变更确认卡片（变更摘要 + 影响面警告）」，**用户显式点击「确认应用」或回复确认前绝不落盘或执行**。 | • 删除项目、删除角色、删除执行器 Profile、删除定时任务、删除计划<br/>• 重命名项目或角色（涉及级联更新 Ticket/Plan/Cron/Project）<br/>• 修改已有角色的核心 `prompt`、`model` 或移除其绑定的 `workers`<br/>• 切换主会话模型（`main-session/save`）<br/>• 全局暂停/恢复 Hub（`pause` / `resume`）<br/>• 停止运行中工单（`stop`）、取消进行中计划（`cancel`）、立即触发定时任务（`run-now`）<br/>• **在右侧终端自动执行命令**（须明示 `cwd` 与完整命令，授权后写入 PTY）<br/>• 忽略/重试 Health Board 异常项<br/>• 任意单次涉及 **≥ 2 个对象**的批量写操作 |

### 2.3 变更提案（Action Proposal）生命周期与防冲突设计

```mermaid
stateDiagram-v2
    [*] --> pending: 主会话工具生成 L2 提案（落库 + 推卡片）
    pending --> applied: 用户点击「确认应用」或回复确认（通过乐观锁校验）
    pending --> rejected: 用户点击「取消」或回复取消
    pending --> expired: 超过 TTL（默认 10 分钟）未确认
    pending --> stale: 确认时检测到目标配置已被他人/设置页修改（baseHash 不匹配）
```

- **数据表 `control_proposal`**（SQLite `BEGIN IMMEDIATE` 单写者）：
  - `id`（`prop_<uuid>`）、`trigger_id`、`actor`、`client_session_id`（供确认后定向触发终端执行等 UI 联动）、`domain`（`projects` / `roles` / `settings` / `terminal` / ...）、`action`、`risk_level`（`L1` / `L2`）
  - `summary`（人类可读一句话变更说明）、`diff_json`（结构化变更摘要、关键修改片段、完整 `before`/`after` 原始快照与影响面列表；其中完整 `before`/`after` 为后续 Right Dock 内置 Diff 视图预留）
  - `payload_json`（待执行的规范化参数）、`base_hash`（生成提案时目标配置集合的 SHA-256 摘要，防止与设置页手动编辑互相覆盖；无状态动作如终端执行可为空）
  - `status`（`pending` / `applied` / `rejected` / `expired` / `stale`）、`result_json`、`created_at`、`expires_at`、`resolved_at`、`resolved_by`
- **双通道确认**：
  - **GUI**：在主会话气泡下方渲染交互式 Proposal Card（展示变更摘要/片段、影响面徽章、倒计时、`[确认应用]`、`[取消]`）；点击后直接调用 `POST /api/v1/proposals/confirm` 或 `proposals/cancel`，无需再走一轮 LLM，毫秒级生效并实时更新卡片状态、对应设置页或触发终端执行。
  - **CLI / 纯文本跟进**：用户若直接回复「确认」「同意执行」或「取消」，主会话通过 `sa_proposals(confirm/cancel, proposalId)` 落地，保持幂等不重复执行。
- **完整审计留痕**：所有经对话触发的 L1/L2 写操作，一律通过 Hub 既有的 `setProjects` / `setRoles` / `setProfiles` / `setMainSessionModel` / `setAutoArchiveDays` / `saveCronJob` 等唯一写入入口落地，在 `journal` 中统一记录 `{ by: actor, via: 'conversational_control', triggerId, proposalId? }`，并自动广播 `hub.changed` 通知全端刷新。

---

## 3. 详细功能规格（通用 `@` 交互 + 7 大能力矩阵）

### 3.0 通用交互：`@` 提及语法与控制面目标选择
复用现有输入框的 `@` 补全（[`project_mention.dart`](../clients/gui/lib/features/shell/project_mention.dart)、[`composer_mentions.dart`](../clients/gui/lib/features/shell/widgets/center/composer_mentions.dart)）与后端解析（[`src/hub/mentions.ts`](../src/hub/mentions.ts)），用户在任意控制面查询与维护对话中均可直接使用 `@` 快速选择目标实体，避免手打全名出错：

| 提及类型 | 示例说法 | 控制面解析与路由行为 |
| :--- | :--- | :--- |
| **`@role`** | 「看看 `@coder` 现在的配置」<br/>「把 `@coder` 的模型换成 `claude-opus-4-6`」<br/>「给 `@reviewer` 加一条审查提示」 | `evalContext.mentionedRoles` 精准锁定目标角色；识别为**角色查询/配置维护意图**时，直接调用 `sa_roles`，**不创建工程 Ticket 也不派活给该角色**。 |
| **`@project`** | 「查看 `@superagent` 项目信息」<br/>「把 `@billing` 的负责人改成 `@coder`」<br/>「在 `@superagent` 打开终端跑 `npm test`」 | `evalContext.mentionedProjects` 精准锁定目标项目；同步作为 `sa_projects`、`sa_files`、`sa_tickets`、`sa_ui` 的默认上下文。 |
| **`@plan:<slug>`** | 「看看 `@plan:auth-refactor` 当前进度」<br/>「把 `@plan:auth-refactor` 导出到本地并打开」 | `evalContext.mentionedPlans` 精准锁定目标计划；按意图分流至 `sa_plans` / 既有计划执行工具 / `sa_ui(open_plan)`。 |
| **`@file:<path>`** | 「打开 `@file:src/hub/hub.ts` 第 685 行并解释一下」 | `evalContext.mentionedFiles` 直接作为目标文件路径，跳过模糊搜索直接打开并读取片段。 |

> **关键防误派单规则**：当消息同时包含 `@role` 与普通任务动词（如「`@coder` 修一下登录超时」）时，保持既有规则 `route(accept, role: 'coder')`；当核心动词指向角色/项目/计划/文件本身的**元信息查看、配置修改、重命名、删除、打开或状态检索**时，`@role` / `@project` / `@plan` 仅作为控制面工具的目标参数，绝不误派工程工单。

---

### 3.1 F1：对话式项目管理（Projects）
复用 [`src/hub/projects.ts`](../src/hub/projects.ts) 与 [`src/hub/hub.ts`](../src/hub/hub.ts) 的 `setProjects`。

| 用户典型说法 | 系统能力与行为 |
| :--- | :--- |
| 「目前配置了哪些项目？各自负责角色是什么？」 | 列出所有项目（名称、`local`/`git` 类型、路径或 URL、分支、`ownerRole`、描述、当前进行中工单数与活跃计划数）。 |
| 「帮我把 `~/code/billing` 加成新项目叫 `billing`，负责人设为 `@coder`」 | 校验本地路径是否存在及是否为 Git 仓库、校验 `ownerRole` 存在性；自动探测默认分支；L1 直接调用 `setProjects` 保存并广播刷新，返回项目卡片（带「打开项目目录」「以此项目发任务」快捷入口）。 |
| 「把 `@billing` 重命名为 `billing-service`」 | 生成 L2 提案卡片，明确提示「将同步级联更新关联的 N 个工单、M 个计划与 K 个定时任务」；确认后走 `setProjects(..., { renamed: { from, to } })` 原子生效。 |
| 「删除 `@old-demo`」 | 生成 L2 提案卡片，展示该项目下未结束工单/计划提示；确认后删除。 |

---

### 3.2 F2：对话式角色管理（Roles）
复用 [`src/hub/settings.ts`](../src/hub/settings.ts) 的 `RoleConfig` 与 [`src/hub/hub.ts`](../src/hub/hub.ts) 的 `setRoles`。

| 用户典型说法 | 系统能力与行为 |
| :--- | :--- |
| 「看看 `@coder` 现在的配置」 | 展示角色名称、头像、协作模式（`solo`/`delegate`/`review`）、模型与思考强度、绑定执行器（`workers`）、绑定技能（`skills`）、`maxRework`、`leadFirstAnswer`/`maxLeadAnswers`、Prompt 摘要及当前负责的活跃工单数。 |
| 「新建一个 `qa` 角色，负责写测试和回归验证，用 claude sonnet，solo 模式，绑 `claude-default` 执行器」 | 自动调用 `modelCatalog`、`profiles`、`skills` 校验合法性（若模型名模糊如 "claude sonnet"，自动匹配目录内精确 `provider/modelId` 或给出候选项）；辅助补全清晰的 Role Prompt；创建后热更新 `roleSessions`。 |
| 「把 `@coder` 的模型换成 `anthropic/claude-opus-4-6`，思考强度调高」 | 生成 L2 提案卡片，展示 `model` 与 `thinkingLevel` 的 Before → After 对比；确认后热更新。 |
| 「在 `@reviewer` 的提示词里加一条：禁止放过未补充单测的接口变更」 | 读取现有 `prompt` 构造增量修订，生成 L2 提案卡片展示**变更摘要与关键修改片段**（完整 `before`/`after` 随提案留存，供后续 Right Dock Diff 视图对接），确认后保存。 |
| 「重命名 `@coder` 为 `engineer`」 / 「删除 `@qa`」 | 生成 L2 提案卡片；重命名时自动级联更新项目 `ownerRole`；删除时显式列出哪些项目的 `ownerRole` 将被清空或哪些进行中工单受影响。 |

---

### 3.3 F3：对话式设置项、执行器与系统治理（Settings & Governance）
严格区分 **Hub 控制面配置（跨端持久化，需 `admin`）** 与 **GUI 客户端本地偏好（单端即时生效）**。

#### A. Hub 服务端配置与治理
1. **主会话调度模型（`main-session`）**：
   - 查询当前主会话模型、思考强度与可用模型目录（`models`）；
   - 切换主会话模型/思考强度（L2 确认，调用 `setMainSessionModel` 热切换并持久化 `hub.yaml`）。
2. **本机执行器（`workers.yaml` Profiles）**：
   - 查询已配置 Profile 列表及各 Profile 满足的 Capability Class、数据分级权限；
   - 探测本机已安装的编码 Agent CLI（复用 `probeRuntimes`：Claude Code / Codex / pi 版本与可用状态）；
   - 新增/修改/删除 Profile（删除前自动检查是否被角色引用，复用 `setProfiles` 的 `409` 引用保护）。
3. **系统运行设置**：
   - 查看/修改已结束工单自动归档天数（`autoArchiveDays`，`0` 表示关闭）；
   - 全局暂停 / 恢复 Hub 派发（`pause` / `resume`，支持附带暂停原因，L2 确认）。
4. **定时任务（Cron Jobs）**：
   - 查询全部定时任务、启停状态、执行周期、目标角色/项目及上次/下次触发时间；
   - 自然语言创建/修改定时任务（将「每天早上 9 点让 `@reviewer` 检查 `@superagent` 未合 PR」转换为标准 `cron`/`at`/`weekdays`/`timezone` 配置）、启停开关、删除（L2）、立即运行一次（`run-now`，L2）。
5. **本地技能（Skills）**：
   - 列出已加载本地技能清单、按需读取指定技能的 `SKILL.md` 说明、触发技能热重载（`reloadSkills`）。

#### B. GUI 客户端本地设置（通过 `ui.action: update_prefs`）
- 支持对话直接调整：
  - 外观主题：`light` / `dark` / `system`（跟随系统）；
  - 等宽字体族与字号（`monoFontFamily`、`monoFontSize`，校验范围 `10.0 ~ 24.0`）；
  - 工作台布局：展开/收起左侧栏与右侧栏、切换右侧栏加宽模式、开关对话小地图（`conversationMinimapEnabled`）、切换看板视图模式（`kanban` / `list`）与 Token 显示开关（`boardShowTokens`）。
- 仅作用于发起本次对话的客户端，即时更新 `ShellLayoutCubit` 并持久化至 `ConnectionStorage`；若在 CLI 发起则友好说明该项仅适用于 GUI 客户端。

---

### 3.4 F4：打开文件与工作台 UI 联动（Open File & Workspace UI Actions）

#### 文件定位与打开流程
当用户说「打开 `src/hub/hub.ts`」「把 `@superagent` 里处理项目重命名的文件打开给我看」「打开 `right_dock_cubit.dart` 第 397 行」或「打开刚才那个独立任务生成的报告文件」时：
1. **智能解析路径**：
   - 优先解析 `@file:<path>`、绝对路径、当前 `@project` 相对路径，或目标无归属项目工单在用户文档目录下的临时工作区路径（`~/Documents/SuperAgent/workspaces/<可读目录名>/...`）；
   - 若仅给出文件名或模糊描述（如「打开处理权限的 http 文件」），自动调用 `sa_files(search)`（复用 [`fs-browse.ts`](../src/hub/clients/fs-browse.ts) 的 `searchFiles`）在目标项目或白名单工作区内检索。
2. **命中策略**：
   - **唯一命中**：安全校验通过后调用 `sa_ui(open_file, { path, project?, startLine?, endLine? })`，向发起端 GUI 推送 `ui.action`，自动展开右侧栏（Right Dock）→ 若已有打开该文件的标签则直接激活复用，否则复用同项目文件标签或新开文件标签 → 加载预览并**平滑滚动高亮到 `startLine..endLine`**；同时在对话回复中嵌入可点击的文件定位芯片（如 `📄 src/hub/hub.ts:685-767`）。
   - **多文件命中（2~5 个）**：不盲猜乱开，直接在对话流列出候选文件卡片（含项目名与相对路径），用户点击任意卡片即可在右侧栏打开预览。
   - **未命中 / 无权限**：明确告知原因，并给出相近文件名建议。
3. **「边讲边看」复合场景**：
   - 用户说「打开 `@superagent` 的 `src/hub/hub.ts` 并解释一下 `setProjects` 的逻辑」→ Agent 先用 `sa_files(read_snippet)` 读取关键行范围，同步调用 `sa_ui(open_file, { path, startLine: 685, endLine: 767 })` 打开预览，并在对话中给出精准解释。

#### 完整 UI 联动动作集（`ui.action`）
| 动作类型（`kind`） | 载荷（`payload`） | GUI 响应行为 |
| :--- | :--- | :--- |
| `open_file` | `{ path, project?, startLine?, endLine?, focus?: boolean }` | 展开右侧栏，复用或打开文件浏览器标签预览该文件，滚动高亮目标行区间 |
| `open_directory` | `{ path, project? }` | 展开右侧栏，打开文件浏览器定位到该目录 |
| `open_terminal` | `{ cwd, project?, runCommand?, proposalId? }` | 仅 `admin`；不带 `runCommand` 时（L0）直接展开右侧栏打开指定目录终端；带 `runCommand` 时须先经 **L2 提案卡片确认授权**，确认后自动打开（或复用）对应目录终端并向 PTY 写入执行该命令 |
| `open_ticket` | `{ ticketId, openInspector?: boolean, inspectorTab?: 'tasks'\|'artifacts'\|'roles'\|'context' }` | 主舞台切到该工单对话详情；按需展开右侧工作区/诊断视图 |
| `open_plan` | `{ planId, slug? }` | 切换至计划视图并打开该计划详情页 |
| `navigate` | `{ section: NavSection, projectScope?: string }` | 切换到指定导航页（如看板并预选项目筛选、角色管理、健康与用量、定时任务等） |
| `update_prefs` | `{ darkMode?, monoFontFamily?, monoFontSize?, leftSidebarOpen?, rightInspectorOpen?, rightInspectorWide?, minimap?, boardViewMode?, boardShowTokens? }` | 更新本地 `ShellLayoutCubit` 并持久化，弹出轻量 Toast 提示 |

#### 多端隔离与降级原则
- **定向投递不串屏**：GUI 建立 WS 连接时生成唯一 `clientSessionId` 并在发送 `instruct` 时透传给 Hub；`ui.action` 仅定向推送给对应的 `clientSessionId`，避免同一账号多开窗口时「一边聊天、另一边屏幕乱跳」。
- **历史回放可复点击**：所有触发过的 `open_file` / `open_ticket` / `open_plan` / `navigate` 动作都会作为只读元数据（`uiLinks`）随消息保存在 `conversation` 表中，用户刷新页面或事后回看聊天记录时，仍可直接点击芯片重新打开对应文件或页面。
- **CLI / 非 GUI 降级**：在 CLI 下发起「打开文件」或「跳转」请求时，不报错，而是返回规范的文件路径、行号摘要或可执行的等效 `superagent` CLI 命令。

---

### 3.5 F5：查看与管理历史任务（Tickets & History）
复用 [`src/hub/inspect/`](../src/hub/inspect/)（`views.ts`、`trace.ts`、`why.ts`、`run-analysis.ts`、`replay.ts`）与 `messages` / `deliverables` 接口。

1. **多维检索（`sa_tickets(search)`）**：
   - 支持组合筛选：`query`（模糊匹配标题、`shortName`、最新摘要）、`phaseGroup`（`needs_person` / `working` / `ended` / `archived` / `all`，**默认可覆盖历史已结束与已归档工单**）、`project`（支持直接承接 `@project`）、`role`（支持直接承接 `@role`）、`planId`（支持直接承接 `@plan:<slug>`）、`since` / `until`、`limit`（默认 15，最大 50）。
   - 返回紧凑摘要列表：ID、可读标题、Phase、项目、负责角色、关联 PR、最后活跃时间、结果摘要。
2. **深度检视（`sa_tickets(get)` & `sa_tickets(diagnostics)`）**：
   - **任务全貌**：发起背景、工作区路径（项目根目录或用户文档目录临时工作区）、对话与输入记录（`inputs` + `messages` 摘要）、所有 Deliverables 产物链接、前后置依赖（`dependsOn` / `blocks`）。
   - **排障诊断**：聚合 `why`（准入原因、命中规则、Mandate 强度）、`trace`（关键 `journal` 里程碑时间线，过滤低价值噪声）、以及历次 Assignment 的 Run 留档分析（使用模型、耗时、Token/USD 成本、报错原因、修改文件概览）。
3. **运维控制（`sa_tickets(control)` & `sa_tickets(feedback)`）**：
   - 支持直接或经确认执行：`stop`（L2）、`retry`（L1/L2）、`close`（L1）、`reopen`（L1）、`archive` / `unarchive`（L1）、`start`（启动 Backlog 工单，L1）、`set_deps`（调整依赖，L1）、`feedback`（标注决策反馈，L1）。
   - 对话输出中附带可点击的工单芯片，点击即可在主舞台打开工单详情或唤起诊断面板。

---

### 3.6 F6：查看运行状态与可观测性（Runtime Status & Observability）
复用 [`src/hub/inspect/status.ts`](../src/hub/inspect/status.ts)、[`usage.ts`](../src/hub/inspect/usage.ts) 与 [`src/hub/session/context-inspect.ts`](../src/hub/session/context-inspect.ts)。

1. **全局运行态总览（`sa_status(overview)`）**：
   - Hub 暂停态（`paused` + 原因）、当前并发运行中的工单与 Assignment 列表（标出持续时长、是否触发 `silentAfterMs` 静默告警）；
   - 待人决定清单（`person/review`、`person/answer`、`person/blocked`、`person/failed`）；
   - Health Board 异常队列（失败/死信 Effect、待重试 Outbox 及其报错原因）；
   - Cron 调度概览（启用数、最近一次执行状态）。
2. **成本与指标报表（`sa_status(usage)`）**：
   - 支持按时间范围（今日 / 近 7 天 / 近 30 天 / 全部）、按项目、按单张工单汇总输入/输出/缓存 Token 与 USD 成本，及系统吞吐/失败率指标（`metrics`）。
3. **上下文窗口检视（`sa_status(context)`）**：
   - 查看主会话或指定工单 Role Session 的当前上下文 Token 占用率、Prompt 分区构成与压缩状态。
4. **异常处置（`sa_status(resolve_health)`）**：
   - 对 Health Board 异常项说明根因，并可生成 L2 提案执行 `retry` 或 `dismiss`。

---

### 3.7 F7：查看与管理计划（Plans）
在主会话现有 `read_plan` / `execute_plan` / `start_plan_backlog` / `revise_plan` 基础上补齐完整闭环，复用 [`src/hub/plans.ts`](../src/hub/plans.ts)：

1. **计划检索（`sa_plans(list)`）**：支持按 `project`（含 `@project`）、`status`（`drafting` / `pending_review` / `executing` / `needs_attention` / `completed` / `cancelled` / `archived`）、`includeArchived` 与关键词列出计划及步骤完成度，用户无需记住 `@plan:<slug>` 也能随时提问「我还有哪些计划没做完」。
2. **计划维护（`sa_plans(create / update / transition / export)`）**：
   - 快捷创建空白/结构化计划草稿或更新计划标题、摘要、归属项目与步骤；
   - 执行生命周期流转：`accept`（验收完成，L1）、`cancel`（取消计划及可选停止运行中任务，L2）、`archive` / `unarchive`（L1）、`delete`（L2）；
   - 导出计划至项目本地 `.superagent/plans/<slug>.md`（`export`，L1）。
3. **与 UI 联动**：查询或操作计划后可一键附带/触发 `ui.action: open_plan` 打开计划详情页。

---

## 4. 主会话工具设计与路由协同规范

### 4.1 领域聚合工具集（控制上下文开销）
为避免向主会话注入数十个零碎工具导致 Schema Token 暴涨和模型选错工具，采用 **11 个粗粒度、强校验的领域聚合工具**（注册在 `src/hub/control/tools.ts`，由 `orchestratorExtension` 装配）：

| 工具名 | 核心 `action` 枚举 | 说明 |
| :--- | :--- | :--- |
| `sa_projects` | `list` \| `get` \| `upsert` \| `rename` \| `delete` | 项目 CRUD 与路径/Git 检查 |
| `sa_roles` | `list` \| `get` \| `upsert` \| `rename` \| `delete` | 角色配置 CRUD 与依赖检查 |
| `sa_executors` | `list` \| `probe` \| `upsert` \| `delete` | 本机 Worker Profile 与运行时探测 |
| `sa_settings` | `get` \| `list_models` \| `set_main_model` \| `set_auto_archive` \| `pause` \| `resume` \| `list_skills` \| `read_skill` \| `reload_skills` | 主会话模型、系统运行参数、暂停恢复与技能管理 |
| `sa_cron` | `list` \| `upsert` \| `delete` \| `run_now` | 定时任务查询、配置与触发 |
| `sa_tickets` | `search` \| `get` \| `diagnostics` \| `control` \| `feedback` | 历史/活跃任务检索、深度排障与运维操作 |
| `sa_status` | `overview` \| `usage` \| `context` \| `resolve_health` | 运行态总览、成本用量、上下文诊断与健康项处置 |
| `sa_plans` | `list` \| `get` \| `create` \| `update` \| `transition` \| `export` | 计划列表与全生命周期维护（与现有 `execute_plan`/`revise_plan` 协同） |
| `sa_files` | `search` \| `list_dir` \| `read_snippet` | 白名单只读文件检索、目录列举与受限片段阅读 |
| `sa_ui` | `open_file` \| `open_directory` \| `open_terminal` \| `open_ticket` \| `open_plan` \| `navigate` \| `update_prefs` | 向发起端 GUI 下发工作台 UI 联动动作（带 `runCommand` 的 `open_terminal` 自动转 L2 提案） |
| `sa_proposals` | `list_pending` \| `confirm` \| `cancel` | 供纯文本/CLI 场景确认或取消待决 L2 提案 |

> **工具实现守则**：
> - 所有写操作及终端命令执行在内部统一经过 `evaluateControlRisk()` 分级校验：若为 L2（或严格模式下的 L1），工具本身**直接落库创建 `control_proposal` 并返回 `{ status: 'proposal_created', proposalId, summary, diff }`，绝不直接写入业务配置或执行命令**；模型随后通过 `reply` 向用户呈现提案说明并自动挂载 Proposal Card。
> - 工具返回值严格结构化且带明确上限（列表默认截断至 20 条并返回 `total` 与 `hasMore`）。

### 4.2 主会话路由终结语义与 `@` 意图分流
1. **避免污染决策回测**：
   - 在 `SessionEngine` / `eval.ts` 中为控制面直达请求引入显式终结状态 `trigger.disposition = 'handled_direct'`（在 `decision` 中记录 `note: 'control_direct'`），`inspect/replay.ts` 回测时跳过此类记录，不将其误统计为业务路由误拒。
2. **`@` 提及意图优先级（防误派单）**：
   - 更新 `src/hub/session/tools.ts` 的主会话路由指引：先判定请求是否属于**控制面查询/维护/UI 联动**，若是则将 `mentionedRoles` / `mentionedProjects` / `mentionedPlans` / `mentionedFiles` 作为目标实体传入对应 `sa_*` 工具并直接回复终结；仅当请求是委托执行工程/调研/产出任务时，才按原优先级 `route(accept, role, project)` 派单。
3. **混合意图处理示例**：
   - 用户：「把 `@demo` 的负责人改成 `@coder`，然后让 `@coder` 帮我修一下它的登录校验 Bug」
   - 主会话：① 调用 `sa_projects(upsert)`（L1 生效）→ ② 调用 `route(decision: 'accept', project: 'demo', role: 'coder')` 派发工单 → ③ 在主会话同时展示「项目配置已更新」回执条与新工单气泡。
   - 若前置控制面步骤属于 L2 待确认（如「把主会话换成 opus，再帮我做 X」），先发起 L2 提案卡片或将无依赖的工程任务独立派单并明确告知用户。

---

## 5. 前后端协议与交互设计

### 5.1 后端改动清单（`src/hub/` & `src/runner/`）
严格遵守 [`test/architecture.test.ts`](../test/architecture.test.ts) 模块依赖边界（`hub` 仅依赖 `domain` 与 `protocol`）：

1. **新建控制面模块 `src/hub/control/`**：
   - `guard.ts`：三层宿主硬校验（来源隔离、`User.admin` 检查、文件白名单与敏感路径黑名单）。
   - `proposals.ts`：L0/L1/L2 风险定级器、`control_proposal` 持久化 CRUD、变更摘要与完整 `before`/`after` 快照生成器、`baseHash` 乐观锁校验与幂等执行器（含确认后下发 `open_terminal` 命令执行的闭环）。
   - `ui-actions.ts`：`ui.action` 事件定义、按 `clientSessionId` 的定向订阅/派发注册表与 TTL 清理。
   - `tools.ts`：11 个 `sa_*` 聚合工具定义与 `beforeTool` 安全 Hook，接入 `src/hub/session/tools.ts`。
2. **无归属项目工单临时工作区落点（[`src/runner/runner.ts`](../src/runner/runner.ts) & 配置）**：
   - 归属项目的工单保持在项目根目录/工作区执行；
   - 不归属任何项目的独立工单，默认在用户文档目录（`~/Documents/SuperAgent/workspaces/<YYYY-MM-DD>-<human-readable-slug>`，可配置）创建临时工作区，并在角色/Worker 上下文中约定临时文件采用人类可读命名；将该目录同步纳入 `guard.ts` 文件白名单。
3. **数据库 Schema（[`src/hub/store.ts`](../src/hub/store.ts)）**：
   - 新增 `control_proposal` 表（`CREATE TABLE IF NOT EXISTS`，遵循无自动迁移约束）。
4. **Conversation 扩展（[`src/hub/clients/gui-source.ts`](../src/hub/clients/gui-source.ts)）**：
   - `ConversationEntry` 增加可选字段（向后兼容旧客户端）：
     - `proposalCard?: ControlProposalCardPayload`（提案 ID、状态、标题、风险级别、变更摘要/片段、完整 `before`/`after` 预留字段、影响面提示、过期时间）
     - `actionReceipts?: ControlActionReceipt[]`（已执行 L1/确认后的 L2 操作摘要、`domain`、`target`）
     - `uiLinks?: UiActionLink[]`（可复点击的文件/工单/计划/设置跳转动作）
   - `hydrateConversationRows` 动态回填 `proposalCard` 最新状态（`pending` / `applied` / `rejected` / `expired` / `stale`），确保刷新或重连后卡片状态始终真实。
5. **HTTP & WebSocket API（[`src/hub/clients/http.ts`](../src/hub/clients/http.ts)）**：
   - 新增 RPC 端点：
     - `GET/POST /api/v1/proposals`（列出当前待确认或最近提案）
     - `POST /api/v1/proposals/confirm`（`{ proposalId }`，鉴权校验仅原发起人或 admin 可确认；若为终端执行类提案，确认后定向推送带 `runCommand` 的 `ui.action` 至发起端 GUI）
     - `POST /api/v1/proposals/cancel`（`{ proposalId }`）
   - `POST /api/v1/instruct` 增加可选字段 `clientSessionId?: string`（随 Trigger `meta.clientSessionId` 透传，供 `sa_ui` 定向推送）。
   - WS `/api/v1/ws` 连接支持查询参数 `?clientSessionId=<id>`（或在首个控制帧注册），新增服务端推送帧：
     - `{ event: 'ui.action', actionId, clientSessionId, kind, payload, at }`
     - 提案状态变更触发既有 `{ event: 'hub.changed', kind: 'proposal', proposalId }`。

### 5.2 前端改动清单（`clients/gui/`）
1. **传输层（[`superagent_client.dart`](../clients/gui/lib/core/protocol/superagent_client.dart)）**：
   - 为每次客户端生命周期生成稳定的 `clientSessionId`，连接 WS 时上报并在 `instruct` 中自动携带；
   - 新增 `Stream<UiActionEvent> get uiActions` 解析 `event: 'ui.action'` 帧；
   - 新增 `confirmProposal(proposalId)`、`cancelProposal(proposalId)` RPC 方法。
2. **UI 动作协调器（新增 `lib/features/shell/ui_action_coordinator.dart`）**：
   - 订阅 `uiActions` 流（按 `actionId` 去重），根据 `kind` 协调 `RightDockCubit`、`ShellLayoutCubit`、`TicketDetailBloc`、`PlansBloc`、`GovernanceBloc`；
   - 对带已授权 `proposalId` + `runCommand` 的 `open_terminal`，打开（或复用）目标目录终端标签并在 PTY 就绪后写入命令回车执行；
   - 自动弹出轻量反馈条（例：「已在右侧打开 `src/hub/hub.ts:685`」），若涉及切页提供「返回对话」快捷按钮。
3. **Right Dock 文件行号高亮增强（[`right_dock_cubit.dart`](../clients/gui/lib/features/shell/right_dock_cubit.dart)、[`file_browser_tab.dart`](../clients/gui/lib/features/shell/widgets/inspector/file_browser_tab.dart)）**：
   - `RightPanelTab` 增加可选 `highlightStartLine` / `highlightEndLine` 与 `openSeq`（用于同一文件再次定位不同行时触发滚动）；
   - 新增 `RightDockCubit.openFilePreview({ required String path, String? projectName, int? startLine, int? endLine })`：优先复用已打开同路径或同项目的文件标签，不触达标签上限时新开；
   - `FileBrowserTab` 代码预览区支持按行号自动滚动至视口中央并短暂高亮背景色（兼容亮暗主题）。
4. **主会话内嵌交互组件（`clients/gui/lib/features/shell/widgets/workbench/`）**：
   - **`ControlProposalCard`**：Forui 工业风紧凑卡片，清晰展示：
     - 标题 + 风险徽章（`需确认` / `破坏性操作` / `命令执行`）+ 剩余有效期；
     - 变更摘要与关键修改片段（长 Prompt 本期仅展示摘要与变动片段，预留后续对接 Right Dock Diff 标签的入口位）；
     - 影响面警告条（如「将清空项目 `billing` 的负责角色」或目标终端工作目录）；
     - 底部操作栏：`[确认应用]`（主按钮，提交时 loading）、`[取消]`（幽灵按钮）；确认/取消/过期/冲突后自动切换为只读终态徽章。
   - **`ControlActionReceiptStrip`**：L1 操作完成后的单行紧凑回执条（例：`✓ 已新增项目 billing（~/code/billing）· 查看设置`），避免刷屏。
   - **`UiActionChipBar`**：挂在消息气泡底部的可点击动作芯片（如 `📄 src/hub/hub.ts:685`、`🎫 T-1042`、`📋 @plan:auth-refactor`），点击复用 `UiActionCoordinator` 即时打开。
5. **设置项补充（[`settings_stage.dart`](../clients/gui/lib/features/shell/widgets/stages/settings_stage.dart)）**：
   - 在「设置 → 连接与账号」或「主会话」增加 **「对话配置变更确认模式」** 选项：`分级确认（推荐，仅高风险/删除/命令执行需确认）` / `严格模式（所有写入变更均需确认）`。

---

## 6. 交互体验示例（核心场景走查）

### 场景 1：使用 `@` 语法维护角色 + 确认卡片
```text
[用户] 把 @coder 的模型换成 claude-opus-4-6，并在提示词里强调改动前先读 AGENTS.md
[Router]
  已生成角色 `coder` 的配置变更提案，请确认后生效：
  ┌─ ⚠️ 变更提案：更新角色 coder ──────────────────────────┐
  │ • model: anthropic/claude-sonnet-4-5 → anthropic/claude-opus-4-6
  │ • prompt（摘要）: 追加「修改代码前先阅读对应目录的 AGENTS.md 规范」
  │ 影响范围：后续派发给 coder 的新工单生效（不影响运行中会话）
  │                              [取消]   [确认应用]       │
  └────────────────────────────────────────────────────────┘
```

### 场景 2：边查文件边在右侧打开
```text
[用户] 打开 @superagent 里处理项目重命名的代码，顺便讲下它都会同步改哪些表
[Router]
  项目重命名的级联逻辑在 `src/hub/hub.ts` 的 `setProjects()` 中，会同步更新：
  1. `plan` 表（`renamePlanProject`）
  2. `ticket` 表的 `placement` JSON（`project` / `scope` / `workspace.name`）
  3. 内存与磁盘上的 `cron` 定时任务引用
  已同步在右侧文件浏览器为你打开并定位到对应位置。
  [📄 src/hub/hub.ts:685-767]  [📁 打开 superagent 目录]
```
*(此时右侧栏自动展开，激活文件浏览器标签并高亮 `src/hub/hub.ts` 第 685–767 行)*

### 场景 3：L2 授权在右侧终端执行命令
```text
[用户] 在 @superagent 打开终端跑一下单测
[Router]
  将在右侧终端执行命令，请确认授权：
  ┌─ ⚠️ 命令执行授权：@superagent 终端 ────────────────────┐
  │ • 目录 (cwd): /Users/alice/Documents/projects/superagent
  │ • 命令: npm test
  │                              [取消]   [确认执行]       │
  └────────────────────────────────────────────────────────┘
```
*(点击「确认执行」后，右侧栏自动展开终端标签并向 PTY 写入 `npm test` 实时输出)*

### 场景 4：查运行状态与历史任务
```text
[用户] 现在系统忙不忙？另外帮我查一下昨天那个「登录超时」任务后来怎么解决的
[Router]
  **当前运行态**：Hub 正常（未暂停），进行中工单 1 个、待你决定 1 个、Health Board 无异常。
  - 进行中：`T-209` 右侧终端字体配置（`coder`，已运行 4m）
  - 待你决定：`T-205` API 限流方案待批红（`architect`）

  **历史任务检索（登录超时）**：找到 1 条匹配记录：
  - `T-198` 修复 OAuth 回调超时（已结束 · 昨日 18:42 · 耗时 3m12s · \$0.18）
    原因定位为反向代理未透传 `X-Forwarded-Proto`，已提交 PR #84 并合并。
  [🎫 查看 T-198 对话]  [🔍 查看 T-198 Trace/Run]  [🎫 处理待决 T-205]
```

---

## 7. 分期实施路径（Milestones）与验收标准

### 7.1 分期里程碑
| 阶段 | 交付范围 | 核心验证方式 |
| :--- | :--- | :--- |
| **C1（P0）：安全门禁底座 + `@` 路由分流 + 只读观测与历史检索** | • `src/hub/control/guard.ts`（来源隔离 + RBAC + 脱敏黑名单）<br/>• `sa_tickets`（search/get/diagnostics）、`sa_status`（overview/usage/context）、`sa_plans`（list/get）、`sa_projects`/`sa_roles`/`sa_settings` 只读动作<br/>• `handled_direct` 路由终结标记 + `@role`/`@project`/`@plan` 控制面防误派单规则 | Hub 单测覆盖：外部 GitHub/inferred Trigger 调用 `sa_*` 被硬拦截；「看看 `@coder` 配置」直达返回配置而不建工程 Ticket；历史/归档任务与运行态问答 1 轮直达；`npm test` 全绿 |
| **C2（P0）：打开文件、临时工作区规范与工作台 UI 联动** | • 无归属项目工单默认在用户文档目录 `~/Documents/SuperAgent/workspaces/<人类可读名>` 创建临时工作区并入白名单<br/>• `sa_files`（search/list_dir/read_snippet）+ `sa_ui`（open_file/open_directory/open_terminal/open_ticket/open_plan/navigate/update_prefs）<br/>• Hub `clientSessionId` 定向 `ui.action` WS 推送 + `conversation.uiLinks`<br/>• GUI `UiActionCoordinator` + Right Dock 文件预览行号滚动高亮 + `UiActionChipBar` | 端到端验证：主会话说「打开 `@superagent` 的 `src/hub/hub.ts` 第 685 行」自动展开右侧栏并定位高亮；独立工单产物落用户文档目录且可读可预览；多开窗口不串屏；软链/敏感文件（`.env`/`auth.json`）被硬拒绝 |
| **C3（P0）：对话式维护项目/角色/设置 + L2 提案确认闭环（含终端命令授权）** | • SQLite `control_proposal` 表与 `proposals.ts`（L0/L1/L2 分级、摘要与 `before`/`after` 快照、乐观锁 `baseHash`、TTL）<br/>• `proposals` / `proposals/confirm` / `proposals/cancel` API<br/>• `sa_projects`、`sa_roles`、`sa_executors`、`sa_settings` 写操作、L2 `open_terminal(runCommand)` 授权与 `sa_proposals`<br/>• GUI `ControlProposalCard`、`ControlActionReceiptStrip` 与设置页联动热刷新 | 端到端验证：非 admin 写操作返回 403；L1 新增项目直接生效并同步设置页；L2 修改角色模型/删除项目/终端执行命令弹出确认卡片，未点确认前配置不变且命令不执行、并发手动修改触发 `stale` 冲突保护、确认后生效并写 `journal` |
| **C4（P1）：治理扩展与体验打磨** | • `sa_cron`、`sa_tickets(control/feedback)`、`sa_plans(create/update/transition/export)`、`sa_status(resolve_health)`<br/>• GUI 客户端本地偏好对话调节 + 严格确认模式开关<br/>• 混合意图（先改配置再派工单）与 CLI 降级 E2E 测试 | 全量 `npm run typecheck`、`npm test`、`flutter analyze`、`flutter test` 通过；补充 `test/e2e/` 验收用例 |

### 7.2 核心验收标准（Acceptance Criteria）
1. **安全不可绕过**：在单元测试与集成测试中，来自 GitHub Webhook、`inferred` Trigger 或 Worker `relay` 的任何注入文本尝试触发项目/角色修改、文件读取或终端执行，均在宿主层被硬性拦截（零副作用）。
2. **RBAC 一致性**：非 `admin` 用户的对话写操作（改项目/角色/设置/执行器/定时任务/打开与执行终端）全部返回 `403`，只读查询与自身工单操作正常可用。
3. **`@` 语法精准且不误派单**：用户输入「看看 `@coder` 现在的配置」「把 `@billing` 改名」等含 `@` 提及的控制面指令时，精准锁定目标对象并直达处理，不误创建工程 Ticket；输入「`@coder` 修复登录报错」仍正常建单派发。
4. **工作区落点清晰**：归属项目的工单在项目根目录执行；无归属项目的独立工单在用户文档目录下自动生成人类可读命名的临时工作区，并可直接在对话中搜索与在右侧栏打开预览。
5. **分级确认无漂移**：所有 L2 操作（含终端自动执行命令）在用户点击「确认应用/确认执行」前绝不落盘或运行；配置类提案在并发修改后必须返回 `stale` 冲突提示而不是静默覆盖；长 Prompt 修改在卡片中展示摘要与变动片段并留存完整快照供后续 Right Dock Diff 视图使用。
6. **打开文件精准联动**：在 GUI 主会话要求打开项目或临时工作区内指定文件（含行号）时，发起端右侧栏自动展开并高亮对应行区间，消息保留可复点击芯片，其他并发连接窗口不受影响。
7. **不破坏既有架构**：`test/architecture.test.ts` 与 `test/e2e/milestones.test.ts` 保持全绿；控制面直达操作不产生多余 Ticket，也不污染 Decision 回测数据；工程开发类任务仍正常走 Role → Worker 流程。
