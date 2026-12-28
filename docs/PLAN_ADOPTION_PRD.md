# Plan 事后入库（Adopt Plan）PRD

> 状态：**提案待评审**（2026-12-07 整理，源自真实用户场景；尚未实现）
> 相关：[`PLAN_MODE_PRD.md`](PLAN_MODE_PRD.md)、[`../ARCHITECTURE.md`](../ARCHITECTURE.md) §0 Plan 术语、[`postmortems/2026-12-07-governance-config-no-hot-reload.md`](postmortems/2026-12-07-governance-config-no-hot-reload.md) 同日出处的 plan 工具调查

## 1. 问题定义

**真实场景**（2026-12-07 实证）：T-2856518a（work 模式巡检工单）执行中产出了一份计划文件 `plans/7196666923-plan.md`。用户想把它纳入 Plan 库以获得一等公民能力——结构化 steps、DAG 依赖编排、执行进度追踪、`@plan:<slug>` 引用、项目文件同步——但发现无路可走：

- work 模式角色只有 `read_plan`，五个 mutation 工具被 `plan mutation tools are only allowed in plan mode` 硬门挡住（`src/hub/roles.ts`）；
- Router 的 `sa_plans(create)` 技术上能造记录，但它是裸 INSERT 入口：没有"这张工单产出的"溯源、没有步骤结构化的引导、角色不知道它的存在，用户也不知道该找 Router。

**这不是边缘 case**：凡是"先干活、干着干着沉淀出方案"的工作方式（巡检、排障、调研类工单尤其如此）都会撞上。自上而下 `/plan` 起草只覆盖了"先规划后执行"的一半场景。

## 2. 现状机制（设计必须贴合的事实）

| 机制 | 现状 |
| :--- | :--- |
| 状态机 | `drafting(0) → pending_review(1) → executing(2) / needs_attention(3) → pending_acceptance → completed(4)`，旁路 `cancelled(5)/archived(6)` |
| plan 模式创建 | `create_plan` 以 `drafting` 落库，绑定 `planning_ticket_id` + `ticket.plan_id`；`submit_plan` 才把 drafting → pending_review 交人审 |
| Router 创建 | `sa_plans(create)` 默认直接进 `pending_review`，无 drafting 阶段、无工单关联 |
| 执行门 | `executePlan` 只拒绝 archived/cancelled，执行权 = 人类指令 + initiator/admin —— **创建从来不是风险边界，执行才是** |
| steps | `plan_step` + `plan_step_dep`，创建/替换时校验 DAG 无环、role 必须在 roles.yaml 中 |
| 文件同步 | 已有**正向**通道 `sync_to_project_file` + `exportPlanToProjectFile`（库 → 项目 markdown）；本需求是它的**逆向** |

## 3. 关键洞察

> "Create 与 execute 之间隔着 pending_review 和人类指令两道门，所以**放开创建没有任何风险增量**——现在的 mode 门是在用'创建资格'保护一个根本不需要保护的东西。"

当前设计把"谁能写 plan 库"和"工单处于什么模式"耦合在一起，这是一个**特殊情况思维**：plan 模式需要 read-only 宿主（因为它专职起草、不该改代码），但"写 plan 库"这个行为本身对 work 角色毫无危害——写得再烂也只是一张待在 pending_review 的草稿，不消耗任何执行资源。消除这个特殊情况后：

- plan 模式的 read-only 守卫**保持不变**（它管的是文件系统，不是 plan 库）；
- 执行门**保持不变**（executePlan + 人类指令）；
- 唯一变化：work 角色获得 plan 创建/编辑工具，产物统一进 `drafting`/`pending_review` 走既有审批流。

## 4. 方案设计

### 4.1 核心改动：放开 mode 门，统一进 drafting

`src/hub/roles.ts` 五个 mutation 工具的 `p.mode !== 'plan'` 硬门改为**状态门**：

- 任何模式的工单都可以 `create_plan`；创建记录统一以 `status: 'drafting'` 落库，`planning_ticket_id` 绑定当前工单（溯源），`author_role` 绑定当前角色；
- `update_plan` / `set_plan_steps` / `patch_plan_step` / `submit_plan` 只允许作用于 **drafting 状态**的 plan（防止 work 工单篡改已在审批/执行中的 plan）；
- 唯一保留的 mode 差异：plan 模式工单创建后回写 `ticket.plan_id`（既有行为，支撑修订回路 `revise_plan`）；work 工单不写，避免一张执行工单被意外绑死到 plan 生命周期。

效果：plan 入库从"两种模式两个世界"变成"一条 drafting 流水线，谁都从同一个入口进"。

### 4.2 溯源与呈现

- `planning_ticket_id` 已存在于 schema，GUI plan 详情页增加"产出自工单 T-xxx"链接（点击 `open_ticket`），让用户能回溯计划是在哪次实际工作中沉淀的；
- work 工单 `submit_plan` 后，回复中给出 `uiLinks` 打开 plan 详情（复用既有 `ui.action` 通道）。

### 4.3 Prompt 知识补齐

work 模式角色 prompt 补一段：plan 库是什么、mutation 工具可用、产物进 drafting 需用户审批才执行、**不要**把"无法执行 plan"误解为"无法创建 plan"。杜绝再次臆造"需要规划角色"之类的解释。

### 4.4 文件领养（可选增量，二期）

场景里的计划已经是项目里的 markdown 文件。`create_plan` 增加可选参数 `importFromFile`：宿主读取项目内文件内容作为 `bodyMarkdown` 初始值（角色自己也能 read 文件再传入，所以这只是便利性糖，**可以不做**）。注意 `sync_to_project_file` 是单向（库→文件），不要试图做双向同步——文件永远是导出物，库才是事实来源，这已在现有注释中明确。

## 5. 明确不做的（边界）

- **不放开执行**：`executePlan` 的门槛一字不动；work 角色**永远**不能自己执行自己提交的 plan，执行只能由人类在主会话发起；
- **不做双向文件同步**；
- **不动 read-only 守卫**：plan 模式的文件系统只读与 plan 库写入权彻底解耦后，各自独立；
- **不给 CLI 加 plan 子命令**（CLI 不是 plan 管理面）。

## 6. 风险点与缓解

| 风险 | 评估 | 缓解 |
| :--- | :--- | :--- |
| work 角色滥造 drafting 垃圾 plan | 低：drafting 不执行、不占资源，且角色本就受 prompt 约束 | drafting plan 可 cancel/archive；GUI 列表已按状态过滤 |
| 篡改他人审批中的 plan | 状态门拦住：非 drafting 拒绝 mutation | 测试覆盖 |
| `ticket.plan_id` 语义混淆 | work 工单不回写该字段，只有 plan 模式写 | 测试覆盖 |
| 步骤里指定的 role 不存在 | `validatePlanSteps` 已有校验 | 复用，无新风险 |

## 7. 验证计划

1. `test/hub/roles.test.ts`：work 模式工单 `create_plan` 成功且状态为 drafting、`planning_ticket_id` 绑定正确、`ticket.plan_id` 未被回写；`update_plan` 作用于非 drafting plan 被拒；
2. plan 模式工单行为**逐条回归**（drafting 绑定、submit 流转、revise 回路）——这是"Never break userspace"的另一半：放开创建绝不能改变 plan 模式既有语义；
3. E2E：work 工单产出 plan → 用户主会话审 → `execute_plan` 执行，全链路走通。

## 8. 待决策的开放问题

1. **提交后是否自动通知用户审批**？（建议在工单回复中由角色说明 + GUI 已有 pending_review 角标，不做额外推送）
2. `importFromFile` 便利性参数做不做（倾向不做，read + create 两步已够）；
3. work 创建的 plan，`initiator` 取工单 initiator 还是当前操作人（倾向沿用 `p.initiator`，与 plan 模式一致）。
