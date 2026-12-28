# SuperAgent Glossary（统一术语表）

本术语表是 SuperAgent 领域语言与代码结构设计词汇的权威索引，与 [`ARCHITECTURE.md`](ARCHITECTURE.md) §0 保持一致。代码命名、ADR、PR 描述与架构评审应优先使用以下标准术语。

---

## 1. 控制面与执行域术语（Domain Terms）

| 术语 | 中文 | 定义 |
| :--- | :--- | :--- |
| **Hub** | 控制面核心 | 单机单进程控制面，协调工单状态机、主会话路由、Role 协作与持久化副作用。 |
| **Source** | 事件源 | 外部或内部事件流适配器（如 `github`、`cli`、`gui`、`cron`、`internal`），负责把原始事件翻译为不可变 `Trigger` 并提供回写 `Channel`。 |
| **Trigger** | 触发 | 不可变的单条输入事件，携带来源元数据、发起者身份、`guidance` 与 `inPlace` 标记。 |
| **Thread** | 线程 | 由 `Source` 归组的时间有序 `Trigger` 序列（如 Issue 评论流、GUI 主会话）。同一 Thread 同一时刻最多运行一个 `Eval`。 |
| **Eval** | 评估 | 对一批候选 `Trigger` 的研判，分为确定性 `Gate`（代码规则）与模型 `Assessment`（主会话研判）。 |
| **Decision** | 决定 | `Eval` 的不可变结论：`accept` / `stop` / `ignore` / `unavailable`，或路由动作 `attach` / `direct`。 |
| **Mandate** | 授权 | `accept` 时授予 `Ticket` 的不可变授权边界（Policy 版本、范围、强度、命中规则与发起者身份）。 |
| **Ticket** | 工单 | 获得授权的持久工作目标，可跨多次 `Assignment` 完成；其外部可见阶段由 `TicketPhase`（`person/*` / `working` / `idle` / `ended` / `archived`）表达。 |
| **Assignment** | 派工 | 将 `Ticket` 交给某个本机 `Executor` Profile 的一次具体执行绑定。 |
| **Subscription** | 订阅 | `Ticket` 与 `Thread` 间的多对多关系；被订阅 Thread 上的后续 Trigger 扇出到对应 Ticket。 |
| **Executor** | 执行器端口 | 运行 `Assignment` 的抽象端口；v0.6 单节点固定实现为本机 `Runner`。 |
| **Runner** | 本地执行器 | 负责准备隔离工作区（scratch / local / git worktree）、记录运行留档（Run Archive）并驱动编码 Agent CLI（`claude_code` / `codex` / `pi`）的本机实现。 |
| **Report** | 报告 | `Assignment` 回报的结构化状态：`progress` / `waiting` / `ready` / `blocked` / `failed` / `dropped`（经 `protocol/report.ts` 清洗限长）。 |
| **Input** | 输入 | 投递给 `Ticket` 的后续上下文（扇出 Trigger、人类跟进、审查退回意见等）。 |
| **Channel** | 渠道 | `Thread` 的写入方向（回复、评论、卡片），统一通过 `outbox` 提交后投递。 |
| **Policy** | 策略 | 版本化的准入与自动化规则（白名单、bot 名单、auto/observe 规则）。 |
| **Main Session / Router** | 主会话 / 路由 | 全局唯一对人出口，基于 `pi-durable` 运行，只做研判、路由、汇总回报与对话式控制，不直接写代码。 |
| **Role** | 角色 | 具备提示词、模型、可用 worker 列表与协作模式（`solo` / `delegate` / `review`）的专家会话（按 `(role, ticketId)` 隔离）；只对 Router 汇报，不直接对人发言。 |
| **Capability Class** | 能力等级 | 抽象工种标签（如 `coder.high`、`reviewer.readonly`），Role 派活时声明 Class，由 Engine 按规则匹配具体 `Profile`。 |
| **Profile** | Worker 规格 | 本机 `workers.yaml` 中配置的具体执行器（Agent Adapter + Provider + Model + Effort + `satisfies`）。 |
| **Placement** | 放置 / 匹配 | 两级选择：accept 时选 `Role`；launch 时按 `Capability Class` + `Data Class` 为 `Assignment` 选择本机 `Profile`。 |
| **Plan** | 计划 | 一等公民任务编排容器（`plan` / `plan_step` / `plan_step_dep`），在只读模式下起草方案与 DAG，审批后自动编排或生成 Backlog Ticket。 |
| **Read-Only Mode** | 宿主只读守卫 | 跨 Role 与 Worker Adapter 的统一只读限制，用于 `/plan` 起草与 `reviewer` 审查。 |
| **Question** | 结构化提问 | Router / Role / PlanSession 通过 `ask_user_question` 或 `ask_agent_question` 发起的持久化问答卡片，支持就地结算。 |
| **Proposal** | 变更提案 | 对话式控制（L2 风险操作）生成的待确认提案，经人类确认后由宿主代码执行并写入审计 `journal`。 |

---

## 2. 模块与架构设计词汇（Architecture Vocabulary）

在架构评审与 ADR 中保持术语一致，避免用“component / service / API / boundary”混称：

| 术语 | 含义 |
| :--- | :--- |
| **Module（模块）** | 任何拥有清晰 `Interface` 与内部 `Implementation` 的代码单元（函数、类、子包或跨层切片）。 |
| **Interface（接口）** | 调用方与测试必须知道的全部契约：类型签名、不变量、调用顺序约束、错误模式与配置前提。 |
| **Implementation（实现）** | 模块内部隐藏的具体代码体。 |
| **Depth（深度）** | 衡量接口杠杆率的指标：**Deep module** 用极小接口隐藏大量复杂行为；**Shallow module** 接口与实现几乎同样复杂，应合并或删除。 |
| **Seam（接缝）** | 无需修改调用方即可替换行为的位置，即模块 `Interface` 所在处。 |
| **Adapter（适配器）** | 坐在 `Seam` 上满足特定接口的具体实现（如 `GitHubSource`、`ClaudeCodeAdapter`、`FakeTransport`）。遵循原则：**单一适配器往往只是假设接缝，至少两个适配器（如生产 + 测试）才证明接缝真实必要**。 |
| **Leverage（杠杆）** | 深度带来的调用收益：学习一套窄接口即可复用复杂能力。 |
| **Locality（局部性）** | 深度带来的维护收益：状态、不变量、缺陷与测试集中在单一模块内，改一处即处处修复。 |
