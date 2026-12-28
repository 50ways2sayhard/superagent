# PRD：SuperAgent 计划模式（Plan Mode）

> **版本**：v1.0（已确认）  
> **适用范围**：SuperAgent Hub 服务端（`src/hub/`、`src/runner/`、`src/protocol/`）+ Flutter GUI 客户端（`clients/gui/`）+ CLI 协议扩展  
> **领域对齐**：遵循 [`ARCHITECTURE.md`](../ARCHITECTURE.md) 的「Router 只路由不干活、Role 不直接对人、Engine 单写者、不可信文本隔离」原则。

---

## 1. 背景与产品目标

### 1.1 问题背景
当前用户在主会话下达指令后，Router 会直接创建 Ticket 并立即派发执行。面对复杂需求、多角色分工或高风险改造时，存在以下痛点：
- 缺少**先调研、先出方案、对齐后再动手**的防误操作环节；
- 复杂目标拆出的多个 Ticket 散落在看板和主会话中，缺少一个**聚合视图**统一追踪整体进度、产物与参与角色；
- 后续在主会话中围绕同一方案推进、追加或分派任务时，无法一键引用整套计划上下文。

### 1.2 核心目标
引入一等公民实体 **`Plan（计划）`**，提供四个核心能力闭环：
1. **`/plan` 规划模式**：让 Role 在**宿主层严格只读**约束下先调研并输出「Markdown 方案正文 + 结构化任务清单」，经用户审阅修订后再转入执行。
2. **灵活执行编排**：批准执行时默认按依赖图自动建单并并行/自动解锁推进，也支持「仅生成任务暂不启动（Backlog）」供人工微调后再启动。
3. **左侧边栏固定「计划」入口**：提供计划列表页与详情页，集中呈现计划状态、方案与步骤、相关任务、聚合产物、参与角色，并支持手动创建/编辑及按需导出本地 Markdown。
4. **主会话 `@plan:xxx` 自动分配**：支持在主会话中提及任意计划，由 Router 结合计划内容与进度自动拆解、分派或推进任务。

### 1.3 非目标（Non-Goals）
- 不在本期实现多人实时协同编辑（CRDT）或复杂的甘特图排期。
- 不将本地 `.superagent/plans/*.md` 作为双向实时监听数据源（本期以 Hub DB 为单一真相源，本地 Markdown 为显式导出/可选单向同步）。

---

## 2. 核心领域模型

```mermaid
erDiagram
    PROJECT ||--o{ PLAN : "可选归属 (project)"
    PLAN ||--o{ PLAN_STEP : "结构化步骤清单 (1:N)"
    PLAN ||--o{ TICKET : "关联任务 (1:N)"
    PLAN_STEP ||--o| TICKET : "展开绑定 (0..1)"
    TICKET ||--o{ TICKET : "前置依赖 (ticket_dep)"
    TICKET ||--o{ DELIVERABLE : "产出物"
    ROLE ||--o{ PLAN : "起草者 / 执行者"
```

### 2.1 `Plan` 实体字段
| 字段 | 说明 |
| :--- | :--- |
| `id` | 唯一稳定 ID（如 `plan_<uuid>`） |
| `slug` | 人类可读唯一短标识（如 `auth-refactor`，用于 `@plan:auth-refactor` 引用；重名自动加后缀） |
| `title` | 计划标题（人类可读） |
| `summary` | 简短摘要（供主会话卡片、列表页与 Router 路由快速预览） |
| `bodyMarkdown` | 完整 Markdown 方案正文（背景、架构方案、风险、验收标准等） |
| `status` | 生命周期状态（见第 4 节状态机） |
| `project` | 可选归属项目名（对齐现有 `projects.yaml`） |
| `authorRole` | 起草该计划的 Role 名称（人工空白创建的计划为空） |
| `planningTicketId` | 负责起草/修订该计划的规划工单 ID（可选） |
| `version` | 正整数版本号，每次 Agent 修订或人工保存递增 |
| `syncToProjectFile` | 布尔开关（默认 `false`），开启后在保存/更新时同步导出到项目本地 `.superagent/plans/<slug>.md` |
| `createdAt` / `updatedAt` / `archivedAt` | 时间戳 |

### 2.2 `PlanStep` 结构化任务步骤
| 字段 | 说明 |
| :--- | :--- |
| `stepId` | 计划内唯一步骤编号（如 `S1`、`S2`、`S3`） |
| `order` | 排序序号 |
| `title` | 步骤标题（将作为生成 Ticket 的初始标题） |
| `description` | 明确的任务目标与验收要点（作为生成 Ticket 的输入说明） |
| `role` | 建议/指定的执行 Role（可空；为空时在执行分配阶段由 Router/Placement 自动匹配） |
| `dependsOn` | 前置依赖的 `stepId` 列表（校验无环 DAG；展开为 Ticket 时映射为现有 `ticket_dep`） |
| `ticketId` | 展开为真实 Ticket 后绑定的 `ticket.id`（未展开为空） |

### 2.3 与现有实体的关联
- **Ticket**：新增可选 `planId`（及可选 `planStepId`），标记该工单归属于哪个计划；依赖关系复用 [`src/hub/store.ts`](../src/hub/store.ts) 中的 `ticket_dep`。
- **产物（Artifacts）**：计划页产物 = 「当前计划文档本身（Markdown 产物）」+ 所有关联 Ticket 的 `DeliverableView`（复用 [`src/hub/inspect/views.ts`](../src/hub/inspect/views.ts)）。
- **角色（Roles）**：由 `Plan.authorRole` + 所有 `PlanStep.role` + 所有关联 `Ticket.role` 去重聚合。

---

## 3. 详细功能规格

### 3.1 F1：主会话 `/plan` 规划模式（先规划、后执行）

#### 触发语法与输入体验
- 在主会话输入框（[`workbench_composer.dart`](../clients/gui/lib/features/shell/widgets/center/workbench_composer.dart)）支持斜杠命令：
  - `/plan <需求描述>`
  - 可自由组合现有提及语法与附件：`/plan @architect @my-app @file:docs/spec.md 设计登录重构方案`
- **交互增强**：
  - 在输入框开头键入 `/` 时弹出斜杠命令补全浮层（展示 `/plan` 及简短说明「先让角色只读调研并输出可执行计划」）。
  - 输入包含 `/plan` 时，输入框上方 `ComposerRoutingBar` 高亮展示 **`计划模式（只读规划）`** 徽标及预计接手起草的 Role / Project。

#### 规划阶段行为与「宿主层硬只读」约束
1. Hub 识别 `/plan` 指令后，先在事务内创建一条状态为 `drafting` 的 `Plan` 记录，并经 Router 选定起草 Role（优先级：`@role` > 项目 `ownerRole` > Router 按职责选择），创建带 `mode: 'plan'` 标记的规划工单（`planningTicketId`）。
2. **宿主工具层强制只读（核心红线）**：
   - 在 Role 会话（[`src/hub/session/role-tools.ts`](../src/hub/session/role-tools.ts)）的 `beforeTool` Hook 中，当工单处于 `mode: 'plan'` 时，**硬性拦截 `write`、`edit`**，并对 `bash` 拦截写操作/非只读命令（或仅开放只读检索工具），阻止直接修改仓库或工作区文件。
   - 若 Role 在规划阶段需要调用 `spawn` 委派 Worker 调研代码库，Engine 必须强制将本次 Assignment 约束为**只读执行模式**（优先匹配只读 Capability / 向 Agent Adapter 传入只读权限标志，拒绝写入类操作）。
3. **计划产出提交**：
   - Role 通过专用的计划提交工具（或结构化 `report` 载荷）向 Hub 提交 `{ title, slug?, summary, bodyMarkdown, steps: [...] }`。
   - Hub 校验步骤列表的 `stepId` 唯一性与 `dependsOn` 无环（DAG），落库更新 `Plan`（`version = 1`），状态流转为 **`pending_review`（待确认）**。
4. **主会话卡片回执**：
   - 经 Router 向主会话发出「计划已生成」消息卡片，展示：计划标题、`@plan:<slug>`、摘要、拆解步骤数与建议角色。
   - 卡片内提供快捷按钮：**「批准并执行」**、**「仅生成任务」**、**「查看计划详情」**。

#### 规划修订闭环
- 当计划处于 `pending_review` 时，用户可通过以下任意方式修订：
  1. 在主会话回复该计划消息或发送 `@plan:<slug> 把第 2 步拆成前端和后端两步` → 路由回规划工单由起草 Role 修改并提交 `version + 1`；
  2. 在计划详情页直接手动编辑 Markdown 正文与步骤清单。

---

### 3.2 F2：执行批准与双模式编排

当用户点击 **「批准并执行」**、**「仅生成任务（暂不启动）」**，或在主会话通过 `@plan:<slug>` 触发执行时：

| 执行模式 | 行为说明 | 适用场景 |
| :--- | :--- | :--- |
| **自动编排执行（默认）** | 1. 在单事务内将所有尚未绑定 Ticket 的 `PlanStep` 批量转换为关联 Ticket（携带 `planId`、`planStepId`、`project`、以及映射后的 `ticket_dep` 依赖关系）。<br/>2. 未指定 `role` 的步骤由 Router/Placement 自动匹配合适角色。<br/>3. **无前置依赖（或依赖已满足）的 Ticket 立即启动（`startMode: 'immediate'`）并行执行**；有未满足前置依赖的 Ticket 自动等待，前置完成后由现有依赖引擎自动解锁启动。 | 方案已确认，希望团队全自动推进到底 |
| **仅生成任务（暂不启动）** | 1. 同样批量生成全部关联 Ticket 及 `ticket_dep` 依赖关系。<br/>2. 所有生成的 Ticket 统一以 **`startMode: 'backlog'`** 落库，暂不拉起 Role/Worker。<br/>3. 用户可在计划详情页（或看板）调整某个任务的角色、依赖或描述，再点击「启动全部待执行任务」或逐条点击「启动」。 | 需要先检查任务拆分细节、分批放量执行 |

> **上下文注入**：每个因 Plan 生成的执行 Ticket，其工作上下文（Role `ticket_context` / Worker `context.json`）均自动注入所属 Plan 的只读引用与方案正文/相关前置步骤产物路径，确保各 Role 共享全局对齐的蓝图，且遵守不可信文本隔离规范。

---

### 3.3 F3：左侧边栏固定入口 & 计划列表页

#### 左侧边栏（[`left_sidebar_pane.dart`](../clients/gui/lib/features/shell/widgets/sidebar/left_sidebar_pane.dart)）
- 在一级导航入口固定新增 **`计划`**（`NavSection.plans`），与现有入口并列：
  - `主会话`
  - **`计划`**（显示活跃计划数；若存在 `pending_review` 或 `needs_attention` 计划，展示提醒徽标）
  - `看板`
  - `定时任务`
- **项目联动**：选中侧边栏下方某个具体项目时，计划列表自动按该项目过滤；选中「全部项目」时展示全部计划（含未绑定项目的通用计划）。
- **Compact（移动端）适配**：与看板/定时任务一致纳入导航入口，支持列表 → 详情单栏钻取。

#### 计划列表页（`PlansStage`）
- **顶部工具栏**：
  - 状态筛选 Tab：`全部` / `待确认` / `进行中`（含规划中、执行中、待介入） / `已完成` / `已归档`
  - 关键词搜索框（按标题、`slug`、摘要过滤）
  - 主操作按钮：**`+ 新建计划`**（弹出新建表单直接创建空白计划）+ 次按钮 **`用 /plan 起草`**（切回主会话并在输入框预填 `/plan `）
- **列表项（Plan Card）**：
  - 计划标题 + `@plan:<slug>` 胶囊（点击一键复制 `@plan:<slug>`）
  - 状态徽章（不同状态区分色彩）+ 归属项目标签
  - 执行进度条与计数（如 `3/5 任务已完成`，规划中显示「正在起草方案…」）
  - 参与角色头像组、产物数量图标、最近更新时间
- **排序规则**：`needs_attention` 与 `pending_review` 优先置顶，其余按 `updatedAt` 倒序。

---

### 3.4 F4：计划详情页（状态 / 方案 / 任务 / 产物 / 角色 / 编辑 / 导出）

点击列表项进入详情页（支持返回列表页，保留原筛选与滚动位置）。

#### 1. 顶部操作 Header
- 返回按钮、计划标题、`@plan:<slug>`（点击复制）、版本号徽标（如 `v2`）、状态徽章、归属项目标签。
- **快捷动作**：
  - **「在主会话中引用」**：跳回主会话并在 Composer 预填 `@plan:<slug> `。
  - **「导出 Markdown」**：将计划导出为 `.md` 文件（见 3.4.4）；提供齿轮/菜单切换「变更时同步到本地 `.superagent/plans/<slug>.md`」。
  - **状态主按钮**：
    - `pending_review`：**「批准并执行」**（主按钮）+ **「仅生成任务」**（次按钮）+「取消」
    - `executing` / `needs_attention`：存在未启动 `backlog` 任务时显示 **「启动待执行任务」**；支持「取消计划」
    - `completed` / `cancelled`：「归档」/「重新打开」

#### 2. 计划正文与步骤区（支持查看与手动编辑）
- **查看模式**：
  - Markdown 渲染完整方案正文（复用 `MarkdownMessageBody`）。
  - 结构化步骤清单卡片：逐条展示 `stepId`、标题、描述预览、指定 Role、前置依赖徽标（如 `依赖 S1`）、以及当前绑定状态（未生成 / 已关联 Ticket 及其实时 Phase）。
- **手动编辑模式（点击「编辑」切换）**：
  - 支持直接编辑：标题、归属项目、Markdown 正文、以及结构化步骤清单（新增步骤、编辑标题/描述、下拉选择 Role、勾选前置依赖 `dependsOn`、删除未展开的步骤、调整顺序）。
  - **保护规则**：已经展开并关联到真实 Ticket 的步骤，其 `stepId` 与删除操作受保护（提示去对应 Ticket 操作），但允许新增后续步骤并保存为新版本（`version + 1`）。
  - 保存后若该计划处于执行中且新增了未展开步骤，提示用户「立即生成并启动新增步骤」或「暂存为步骤草稿」。

#### 3. 四个核心关联模块（Tab / 分区切换）
1. **状态（Overview & Status）**：
   - 计划状态进度条、关联任务按状态分布（待你决定 / 进行中 / 待启动 Backlog / 已完成 / 已失败）。
   - **待介入高亮区**：若有关联 Ticket 处于 `person/*`（如待审批、阻塞、失败、待回答），直接展示摘要卡片并支持一键点开处理。
   - **关键事件时间线**：创建、规划完成、人工/角色修订、批准执行、全部完成等审计记录（来自 `journal`）。
2. **相关任务（Tasks）**：
   - 列出所有关联到该计划的 Ticket（可选区分「规划任务」与「执行任务」）。
   - 支持切换 **「列表视图」** 与 **「依赖视图」**（复用现有 [`board_dependency_plan.dart`](../clients/gui/lib/features/shell/widgets/stages/board_dependency_plan.dart) 拓扑分层展示）。
   - 每条任务展示标题、Phase 徽章、负责 Role、依赖状态、Token/成本摘要；支持点击打开工单详情抽屉/弹窗；处于 `backlog` 的任务提供行内 **「启动」** 按钮。
3. **产物（Artifacts）**：
   - 顶部固定置顶 **「计划文档（vN）」** 条目（点击可全屏预览或导出）。
   - 下方汇总展示该 Plan 下所有关联 Ticket 产出的 Deliverables（标题、摘要、来源任务与 Role、PR 链接、外部链接、产出时间），点击复用现有产物详情弹窗完整查阅。
4. **角色（Roles）**：
   - 展示参与该 Plan 的所有 Role 卡片（头像、名称、协作模式）。
   - 清晰标注角色职责标签（`起草计划` / `执行任务`），列出每个 Role 在本计划下负责的所有任务及实时状态（工作中 / 待介入 / 已完成 / 待启动）。

#### 4. 存储与本地 Markdown 导出规范
- **单一真相源**：所有 Plan 数据保存在 Hub SQLite DB 中，**默认不在项目目录产生任何未跟踪文件**。
- **手动导出 / 可选同步**：
  - 点击「导出到项目文件」（或开启该计划的「同步到本地 Markdown」开关）时，由 Hub 写入 `<project.location>/.superagent/plans/<slug>.md`（自动创建父目录，校验路径不越界）。
  - 若计划未绑定本地项目，GUI 提供本地保存/复制完整 Markdown 文本。
  - 导出文件格式包含标准 YAML Frontmatter（`id`、`slug`、`title`、`status`、`project`、`version`、`updated_at`）+ 方案正文 + 附录「任务清单与进度表」，便于归档或提交 Git。

---

### 3.5 F5：主会话 `@plan:xxx` 引用与自动分配

#### 补全与解析
- 扩展前端 [`project_mention.dart`](../clients/gui/lib/features/shell/project_mention.dart) 与后端 [`src/hub/mentions.ts`](../src/hub/mentions.ts)：
  - 输入 `@plan:` 时自动弹出计划补全列表（按 `slug` 与 `title` 模糊匹配，默认排除已归档计划，除非精确输入），显示标题、状态徽标与项目名；输入普通 `@` 时也可搜索命中计划并插入 `@plan:<slug>`。
  - 输入框上方 Context Chips 区展示已引用的计划芯片（点击可预览或移除）。
  - 兼容与 `@role`、`@project`、`@file` 组合使用（如 `@plan:auth-refactor @coder 先做 S1`）。

#### 主会话 Router 自动分配逻辑
当主会话收到含 `@plan:<slug>` 的指令时，Hub 将该 Plan 的结构化元数据、步骤清单与关联 Ticket/产物摘要注入 `evalContext`（遵循不可信文本隔离），Router 按用户意图自动执行路由：

| 用户意图示例 | Router 路由与分配行为 |
| :--- | :--- |
| **整体启动 / 自动分配**<br/>`@plan:auth-refactor 开始执行`<br/>或仅发 `@plan:auth-refactor` | • 若步骤尚未生成 Ticket：自动将待执行步骤展开为关联 Ticket + `dependsOn` 依赖图，为未指定 Role 的步骤自动匹配最佳 Role，并启动无前置依赖的任务。<br/>• 若存在已生成但未启动的 `backlog` 任务：自动唤醒可执行任务。<br/>• 若计划无结构化步骤（如纯手写正文）：结合方案内容拆分并分配给最合适的 Role 执行。 |
| **局部执行 / 指定分配**<br/>`@plan:auth-refactor 先执行 S1 和 S2`<br/>`@plan:auth-refactor @coder 负责数据库迁移` | 仅展开/启动用户指定的步骤（或应用用户显式覆盖的 `@role`），其余步骤保持未展开或 `backlog`，新创建的 Ticket 自动归属该 Plan。 |
| **追加关联任务**<br/>`@plan:auth-refactor 顺便补一轮安全审查` | 创建新的执行 Ticket 并自动绑定到该 Plan（`planId`），自动将 Plan 正文与已有产物作为上下文注入接手 Role，路由给最匹配角色（如 reviewer）。 |
| **修订计划**<br/>`@plan:auth-refactor 把缓存改成 SQLite` | 路由给该 Plan 的起草 Role（只读规划模式）修订计划并升级版本，**不触发**实际代码执行。 |
| **进度查询 / 总结**<br/>`@plan:auth-refactor 现在进展如何？` | Router 基于 `evalContext` 中的任务状态与产物摘要直接回复总结，不新建多余工单。 |

---

## 4. 计划状态机与联动规则

```mermaid
stateDiagram-v2
    [*] --> drafting: /plan 发起起草
    [*] --> pending_review: GUI 手动新建空白计划保存
    drafting --> pending_review: Role 提交计划成功
    drafting --> cancelled: 用户取消 / 规划工单终止
    pending_review --> drafting: 要求 Role 修订计划
    pending_review --> executing: 批准执行 / 生成任务并启动 / @plan:xxx 触发执行
    pending_review --> cancelled: 用户取消
    executing --> needs_attention: 任一关联执行 Ticket 进入 person/*
    needs_attention --> executing: 所有 person/* 工单已处理恢复推进
    executing --> completed: 所有步骤已展开且全部执行 Ticket 已 ended
    completed --> executing: 新增步骤启动或通过 @plan:xxx 追加新任务
    completed --> archived: 归档
    cancelled --> archived: 归档
    archived --> pending_review: 取消归档恢复
```

**关键联动不变量**：
- **人工介入必显性**：只要计划下有任一未结束关联 Ticket 处于 `person/*`（`person/review` / `person/blocked` / `person/failed` / `person/answer`），计划展示态自动升级为 **`needs_attention`（待介入）**，并计入侧边栏提醒，避免被埋没。
- **仅生成 Backlog 时的状态**：若用户在 `pending_review` 点击「仅生成任务（暂不启动）」，所有任务为 `backlog` 且尚未有任何运行中任务，计划仍保持 `pending_review`（或显示子状态「待启动 · N 个任务已就绪」），一旦启动任意任务即进入 `executing`。
- **计划取消**：取消计划时可选择「同时停止正在运行的关联任务」或「仅标记计划取消」。

---

## 5. 架构与工程约束（对齐项目红线）

1. **单写者与事务原子性**：所有 `plan`、`plan_step` 写入以及「批准计划批量建 Ticket + `ticket_dep`」必须在 Hub Engine 单次 `tx(db, ...)` 事务内完成，并记录 `journal` 审计事件（仅存 ID 与原因码，不含正文）。
2. **不可信文本隔离**：计划正文与用户输入绝不直接拼入系统 prompt、RoleCard 或 `journal`；Router 与 Role 通过受控读工具按需读取，Worker 通过 `context.json` 获取。
3. **实时推送与双端同步**：Plan 创建/更新/状态变更均触发 WS `hub.changed`（`kind: 'plan'` + `planId`），GUI 实时刷新列表页、详情页与侧边栏计数。
4. **可测试性**：
   - Hub 侧通过确定性时钟与 scripted agent 覆盖：`/plan` 只读硬拦截、`PlanStep` 依赖 DAG 校验、批准执行（自动编排 & Backlog 两种模式）、`@plan:xxx` 自动分配与多意图路由、本地 Markdown 导出路径安全校验。
   - GUI 侧通过 `FakeTransport` 覆盖：侧边栏入口与项目联动、列表筛选与新建、详情页 4 大视图与手动编辑、Composer `/plan` 与 `@plan:` 补全。

---

## 6. 建议分期实施路径（Milestones）

| 阶段 | 范围 | 可验收成果 |
| :--- | :--- | :--- |
| **P1：Plan 领域核心 + `/plan` 只读规划 + 批准执行闭环（Hub + API）** | SQLite `plan`/`plan_step` 与 `ticket.plan_id`、`mode: 'plan'` 宿主层只读硬限制、计划提交工具、批量展开 Ticket（自动编排 + Backlog）、HTTP/WS Client API、Markdown 导出接口 | 通过 Hub 集成测试与 CLI/API 完整走通：`/plan` 调研出方案（写文件被硬拦截）→ 审阅修订 → 一键展开执行与自动解锁依赖 |
| **P2：GUI 计划入口、列表页与详情页（状态/任务/产物/角色/编辑/导出）** | 左侧边栏固定「计划」入口、`PlansBloc`、`PlansStage` 列表与筛选、`PlanDetailView`（方案查看与手动编辑、状态/任务/产物/角色四视图、批准/仅生成/导出操作） | 在 Desktop / Web / Compact 断点下可完整浏览、新建、编辑、审批、导出计划并实时追踪任务与产物 |
| **P3：主会话 `/plan` 与 `@plan:xxx` 补全 + Router 自动分配** | Composer `/` 与 `@plan:` 补全及 Context Chip、`mentions.ts` 解析、`evalContext` 注入计划摘要、Router 多意图路由（自动分配/局部执行/追加/修订/查进度）与主会话计划卡片 | 在主会话输入 `/plan ...` 生成卡片，再输入 `@plan:xxx` 自动将计划分配给合适角色并实时同步到计划详情页 |

---

## 7. 验收标准（Acceptance Criteria）

1. 在主会话发送 `/plan ...` 后，Role 在规划阶段尝试调用 `write`/`edit` 或写文件操作会被宿主明确拦截，最终产出包含 Markdown 正文与结构化步骤清单的计划，状态变为 `待确认`。
2. 点击左侧边栏固定入口「计划」可查看全部计划列表，并与左侧项目选择联动筛选；支持手动新建空白计划。
3. 点进任意计划详情页，可完整查看该计划的**状态**、**方案正文与步骤（支持手动编辑）**、**相关任务（列表+依赖）**、**产物（计划文档+工单 Deliverables）**与**参与角色**，并支持导出为项目内 `.superagent/plans/<slug>.md`。
4. 批准计划时同时支持「批准并执行（按依赖图自动并行/解锁）」与「仅生成任务（Backlog 暂不启动）」两种路径。
5. 在主会话中输入 `@plan:` 可补全选择已有计划；发送 `@plan:<slug> ...` 后，主会话能够结合计划内容自动创建/分派任务给合适角色，新任务自动归入该计划的「相关任务」并同步更新计划状态、产物与角色视图。
