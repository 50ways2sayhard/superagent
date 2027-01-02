# src/AGENTS.md — 服务端与 CLI 开发指南

本指南适用于 `src/` 下的全部 Node.js TypeScript 服务端与 `superagent` CLI 代码。修改前请结合根目录 [`../AGENTS.md`](../AGENTS.md)、[`../GLOSSARY.md`](../GLOSSARY.md)、[`../docs/adr/README.md`](../docs/adr/README.md)、[`../docs/ARCHITECTURE_OPTIMIZATION_PLAN.md`](../docs/ARCHITECTURE_OPTIMIZATION_PLAN.md)、[`../docs/AGENT_WORKFLOW.md`](../docs/AGENT_WORKFLOW.md)、[`../docs/DEVELOPMENT.md`](../docs/DEVELOPMENT.md)、[`../docs/postmortems/README.md`](../docs/postmortems/README.md) 与 [`../ARCHITECTURE.md`](../ARCHITECTURE.md) 阅读。

---

## 1. 运行时与 TypeScript 约束

- **直接运行 `.ts`（Node.js ≥ 24）**：不经过打包/编译步骤，代码格式与静态检查由 `npm run format:ts:check`（`oxfmt`，配置在 [`../.oxfmtrc.json`](../.oxfmtrc.json)）、`npm run typecheck`（`tsc --noEmit`）与 `npm run lint`（`oxlint`，配置在 [`../.oxlintrc.json`](../.oxlintrc.json)）共同承担；本地 `npm install` 会自动配置 `git config core.hooksPath .githooks` 以在提交前校验暂存 `.ts` 文件，全量门禁统一跑 `npm run verify`。
- **可擦除语法约束（[`../tsconfig.json`](../tsconfig.json)）**：
  - 启用 `erasableSyntaxOnly`、`verbatimModuleSyntax`、`allowImportingTsExtensions`、`strict`。
  - **禁止使用**：`enum`、`namespace`、构造函数参数属性（`constructor(private x: string)`）。
  - **导入规范**：所有相对路径导入必须显式带 `.ts` 后缀；纯类型导入必须使用 `import type`。
- **SQLite 存储（[`hub/store/db.ts`](hub/store/db.ts) & `src/hub/repos/`）**：
  - 基于内置 `node:sqlite`（开启 `PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;`）。
  - 所有 `node:sqlite` 导入与 SQLite 查询均严格封装在 [`hub/store/db.ts`](hub/store/db.ts)（`Db`、`openStore`、`tx`）与 `src/hub/repos/`（15 个按域划分的 Repository 模块）内；业务引擎、服务层、客户端通道与只读诊断模块必须通过 `src/hub/repos/` 访问数据库。
  - 所有域写操作通过 `tx(db, fn)` 在 `BEGIN IMMEDIATE` 事务中完成。
  - **无自动 Schema Migration**：`SCHEMA` 仅执行 `CREATE TABLE IF NOT EXISTS`。修改表结构后，测试或本地环境中的旧 `*.db`（如 `~/.superagent/hub.db`）必须删除重建。

---

## 2. 模块依赖边界（由 `test/architecture.test.ts` 强制校验）

[`../test/architecture.test.ts`](../test/architecture.test.ts) 在测试时扫描 `src/` 下所有相对导入，违反即失败：

| 模块 | 允许导入的内部模块（除自身外） | 说明 |
| :--- | :--- | :--- |
| `protocol` | 无 | Hub、Runner、CLI 共享的纯契约层 |
| `domain` | 无 | Source-neutral `Trigger` 与 `Source` 端口 |
| `config` | `protocol`, `domain` | 统一配置 Schema、默认值、`SA_*` ENV 与 YAML 读写 |
| `hub` | `domain`, `protocol`, `config` | 纯控制面核心（零 `node:http`、零适配器耦合；根目录仅保留 `hub.ts`，内部 `shared <- repos/store <- services <- engine <- inspect <- orchestration <- control <- session <- hub.ts` 单向 DAG 且零运行时循环） |
| `adapters` | `domain`, `protocol`, `config`, `hub`（仅 `import type`） | 可插拔适配层（`sources/`、`runner/`、`sessions/{shared,main,role,plan}/`、`terminal/`），零运行时 `adapters -> hub` 导入 |
| `api` | `hub`, `config`, `domain`, `protocol`, `adapters` | 对外 HTTP/WS 网关层（`routes/*`），零 `node:sqlite` / `.prepare()` / `hub/repos/` |
| `server` | `hub`, `adapters`, `api`, `config`, `domain`, `protocol` | 进程入口与总装配根 |
| `clients/cli` | `src/protocol`, `src/config`, `src/adapters` | 仅通过 Client API 访问 Hub；**唯一例外** `clients/cli/commands/serve.ts` 允许导入 `src/server` |

此外，[`../test/architecture.test.ts`](../test/architecture.test.ts) 还强制持久层、目录分类与网关封装守卫：
- **SQL 零泄漏守卫**：`src/` 下除 `hub/store/db.ts` 与 `hub/repos/` 外的任何文件（含 `src/api/`）均禁止导入 `node:sqlite` 或直接执行 `.prepare()` / `db.exec()`。
- **网关零 Repository 直连守卫**：`src/api/` 禁止直接导入 `src/hub/repos/`，只读/写查询统一经 `src/hub/store/client-queries.ts` 与 Hub 领域方法暴露。
- **Repository 单向依赖守卫**：`src/hub/repos/` 仅允许在运行时导入 `../store/db.ts`、`./*.ts`、`../../domain/*.ts`、`../../protocol/*.ts`、`../../config/*.ts`（及 `node:*`），禁止反向依赖非持久层 `hub/` 模块。
- **目录放置与运行时零循环守卫**：`src/hub/` 除 `hub.ts` 外均须归入 9 个允许层子目录；`src/adapters/sessions/` 均须归入 `shared/`、`main/`、`role/`、`plan/` 且严守内部单向 DAG；全 `src/` 保持零运行时循环导入。

---

## 3. 服务端目录与功能索引

### `src/hub/` — 控制面与状态机

- **组合根**：[`hub/hub.ts`](hub/hub.ts)
  - `openHub()` 在打开数据库前校验 `default_class` / `review.capability`（借助 `satisfies()`）、`validateRoles()` 与 `validateProjects()`。
  - 注册并驱动 11 类持久化 Effect Handler：`eval`、`title`、`launch`、`retry`、`cancel`、`unplaced`、`review_deadline`、`role_card`、`relay`、`relay_deadline`、`internal`。
  - 持有 `drain()` 主泵循环与 `start()` 定时触发器，对外暴露 `apiDeps`（交由 `src/api/http.ts` `createClientApi()` 组装 HTTP/WS）与 `Inspector`。
- **无状态共用工具（`src/hub/shared/`）**：`fs-browse.ts`、`path-guard.ts`、`plan-status.ts`、`files.ts`、`images.ts`、`mentions.ts`、`policy.ts`、`projects.ts`（`local` / `git` 项目校验、`@<name>` 解析与 `resolveProject()`）、`internal.ts`（Agent `emit` / `later`）。
- **持久层（`src/hub/repos/` 与 `src/hub/store/`）**：
  - `src/hub/repos/`：15 个按域封装的 SQLite Repository 模块（`kv`、`tickets`、`assignments`、`triggers`、`effects`、`journal`、`plans`、`questions`、`conversations`、`memory`、`snooze`、`cron`、`decision-log`、`users`、`control-proposals`）。
  - `src/hub/store/`：`db.ts`（`Db` / `openStore` / `tx`）及 7 个组合读写状态模块（`users`、`conversation`、`journal`、`ticket-flags`、`plan-state`、`ticket-phase`、`client-queries`），均通过 `repos/*` 访问数据库（零直连 SQL）。
- **轻量领域服务（`src/hub/services/`）**：`cron.ts`、`decision-log.ts`（人类定论库）、`memory.ts`（分层记忆）、`pause.ts`（全局暂停开关）、`snooze.ts`（注意力暂缓）。
- **核心引擎（`src/hub/engine/`）** — 领域表唯一写者：
  - `intake.ts`：事件翻译（`Source.translate`）、去重、向已订阅 Ticket fan-out、Gate 后送入 Eval。
  - `eval.ts`：调用 `MainSession.route` 或匹配 Policy `auto` 规则，在单事务内落库 `decision` / `ticket` / `subscription` / `assignment`（或 attach 到已有工单）。
  - `assignments.ts` & `assignment-ops.ts`：创建 Assignment、通过 `Executor` 启动、处理 follow-up（`startFollowUp` / `deliverFollowUp`）、退避重试与重启对账（`reconcile`）。
  - `reports.ts` & `effects.ts`：处理 Agent 回报（`ready` / `waiting` / `blocked` / `failed` / `dropped` / `progress`）、PR 绑定、经 `MainSession.relay` 与 `relay_deadline` 兜底投递回复，并由 `effects.ts` 在提交后执行持久化副作用。
  - `placement.ts`：纯函数 `place()` / `satisfies()` / `providerAllowed()`，按 Capability Class、Data Class、Session Pinning 与 Affinity 选择本地 Profile。
  - `context.ts` & `dependencies.ts`：事务内共享辅助函数、依赖解锁与跨领域生命周期钩子（`Ctx.hooks`）。
- **只读诊断视图（`src/hub/inspect/`）**：`index.ts`、`views.ts`（`Phase` 推导与 `TicketView`）、`brief.ts`、`run-analysis.ts`、`trace.ts`、`why.ts`、`status.ts`、`usage.ts`、`replay.ts`。
- **多代理协作编排（`src/hub/orchestration/`）**：
  - `roles.ts`：Role 层编排（`solo` / `delegate` / `review` 协作模式、`ReviewCycle` 交叉审查与返工上限 `maxRework`、`RoleEngine` 工具后端）。
  - `questions.ts`：结构化用户提问（`ask_user_question`）状态流转与回复。
  - `plans/{plans,plan-sessions,orchestration}.ts`：Plan DAG、生命周期编排、步骤调度与 PlanSession 宿主接口。
- **主会话控制端口（`src/hub/session/`）**：`main-session.ts`（`MainSession` 端口与 `ExplicitAcceptSession`）、`engine.ts`、`context-inspect.ts`、`types.ts`。
- **对话式控制面（`src/hub/control/`）**：`engine.ts`、`guard.ts`、`proposals.ts`、`ui-actions.ts`（`sa_*` 工具后端与 ProposalGate）。

### `src/adapters/`、`src/config/`、`src/api/`、`src/server/`、`src/protocol/`、`src/domain/`、`clients/cli/`

- **`src/adapters/`**：
  - `sessions/{shared,main,role,plan}/`：`shared/`（`pi-host.ts`、`models.ts`、`prose-question-guard.ts`、`question-tool.ts`、`read-only-mode.ts`）、`main/`（`pi.ts`、`tools.ts`、`control-tools.ts`）、`role/`（`role-pi.ts`、`role-tools.ts`）、`plan/`（`plan-pi.ts`、`plan-tools.ts`）。
  - `runner/`：`runner.ts`（工作区准备与运行调度）、`runtime.ts`（本机 CLI 探测与技能发现）、`archive.ts`、`skill-cache.ts`、`agents/{adapter,cli-agent,claude-code,codex,pi,tool-summary}.ts`。
  - `sources/`：`cli.ts`、`gui.ts`、`github/{client,index,translate,webhook}.ts`。
  - `terminal/`：`manager.ts`、`node-pty.ts`、`types.ts`。
- **`src/config/`**：`index.ts`、`defaults.ts`、`hub.ts`、`hub-files.ts`、`models.ts`、`path.ts`、`projects.ts`、`cron.ts`、`workers.ts`（统一配置 Schema、`SA_*` ENV 覆盖与 YAML 读写；显式拒绝已移除键 `mode`、`bootstrap_node`、`skills` 与 `SA_EXECUTOR=remote`、`SA_SKILLS`）。
- **`src/api/`**：`http.ts`、`fs-browse.ts`、`routes/{conversation,diagnostics,governance,plans,tickets,types,workspace}.ts`。
- **`src/server/`**：`main.ts`、`serve.ts`（进程入口与总装配根）。
- **`src/protocol/`**：`assignment.ts`、`auth.ts`、`context.ts`、`health.ts`、`questions.ts`、`report.ts`、`rules.ts`、`skills.ts`、`ws.ts`。
- **`src/domain/`**：`source.ts`、`trigger.ts`。
- **`clients/cli/`**：`main.ts`（退出码约定：`0` 正常、`1` 失败/被拒、`2` Hub 不可达或组件故障、`4` 等待超时、`64` 参数用法错误）、`options.ts`、`client.ts`、`format.ts`、`commands/{init,serve,daemon,tasks,inspect,admin}.ts`。

---

## 4. Client API（[`api/http.ts`](api/http.ts) & `src/api/routes/*`）速查

- **传输与鉴权**：HTTP `/api/v1/<op>` 与 WebSocket `/api/v1/ws`（`Authorization: Bearer <token>` 或 WS `?token=`），含 `CORS_HEADERS` 与 `OPTIONS` 204 预检。`GET` 仅开放 `conversation`、`roles`、`projects`，其余统一 `POST`。
- **身份与控制**：`whoami`、`pause`（admin）、`resume`（admin）、`users/add`（admin）。
- **主会话与工单**：`instruct`、`conversation`、`ask`、`reply`、`reopen`、`close`、`messages`（返回 `messages` + `inputs` + `activity` 尾部 500 条）、`updates`（长轮询 + 游标）、`tickets`。
- **角色 / 执行器 / 主会话 / 项目 / 目录**：`roles`、`roles/save`（admin）、`profiles`、`profiles/save`（admin）、`main-session`、`main-session/save`（admin）、`projects`、`projects/save`（admin）、`fs/dirs`（admin）。
- **可观测与决策**：`status`、`trace`、`why`、`run`、`usage`、`metrics`、`feedback`、`replay`、`decision-log`、`decision-log/add`（admin）。
- **只读排障与诊断（支持 `admin` 或 `readonly_debug` 令牌，GET/POST 均可用）**：`debug/doctor`、`debug/journal`、`debug/triggers`、`debug/queues`、`debug/ticket`、`debug/assignment`、`debug/archive`、`debug/state`、`debug/bundle`；CLI 提供 `superagent doctor`、`superagent debug <subcmd> [--offline]` 及只读 stdio MCP Server `superagent mcp`。

---

## 5. 测试分层与命令

```bash
npm run format:ts
npm run format:ts:check
npm run typecheck
npm run lint
npm test
npm run verify
node --test test/hub/client-api.test.ts
node --test test/e2e/m6.test.ts
```

> CI 门禁（[`../.github/workflows/ci.yml`](../.github/workflows/ci.yml)）：每个针对 `master` 的 PR 与 `master` 推送均会通过复合 Action [`../.github/actions/setup-node/action.yml`](../.github/actions/setup-node/action.yml) 在 Node.js `24` 上执行 `npm ci`，并并行运行 **`backend-static`**（`npm run format:ts:check`、`npm run typecheck`、`npm run lint`）与 3 分片 **`backend-test (1/3..3/3)`**（`fail-fast: false`，使用 Node.js 原生 `--test-shard` 运行 `test/**/*.test.ts`），最终由轻量聚合门禁 **`backend-verify`**（`needs: [backend-static, backend-test]`，`if: always()`）统一汇总上报状态，与并行拆分的 GUI 作业（`gui-static`、2 分片 `gui-test`、`gui-web-build`）及其汇总门禁 `gui-verify` 并行运行。

- `test/architecture.test.ts`：模块边界守卫。
- `test/hub/`：通过 `receive` / `drain`、真实 HTTP/WS 与纯函数测试 Hub 端到端行为。
- `test/runner/`：使用 fake CLI 二进制（模拟真实输出格式）测试各 Adapter 与 archive/config/skill-cache。
- `test/server/` & `test/sources/` & `test/cli/`：配置校验（含拒绝废弃键）、GitHub webhook 验签与 CLI 子进程测试。
- `test/e2e/`：基于全新临时 `HOME` + `init` → `serve` → CLI 命令 + fake `claude` 验收各里程碑（禁止导入 `src/`）；`milestones.test.ts` 校验 `../ARCHITECTURE.md` §14 里程碑都有对应文件。
- `test/support/`：Fake GitHub、fake CLI、fake Claude、临时目录与 Hub 测试夹具。

---

## 6. 服务端最佳实践

1. **单写者 + 事务内持久化副作用**：域表修改、`journal()` 与 `enqueueEffect()` / `enqueueReply()` 必须在同一 `tx(db, ...)` 内完成；禁止在事务内发起网络请求、子进程或文件系统重 I/O，统一由 `hub/engine/effects.ts` 在提交后带退避执行。
2. **不可信文本与 Source 中立**：绝不将外部文本拼入 prompt、RoleCard 或 `journal`；工作模式由 Source 的 `Trigger.guidance` 和 `Trigger.inPlace` 决定，Engine 禁止按 `source` 名称写条件分支。
3. **Phase 与唤醒不变量**：
   - 任何等待人操作的状态必须使用 `person/*` phase，`idle` 仅表示系统可自行唤醒的等待。
   - 用户主动发起（`explicit`）且无未关闭 PR 的工单在 `ready` 后留在 `person/review`，直至用户关闭或关联 PR 关闭；仅 `inferred` 一次性工单在 `ready` 后自动 `ended`。
   - `attach` 决策必须写入 `subscription` + `input`，且在无活跃 Assignment 时立刻调用 `deliverFollowUp` 唤醒执行。
   - 客户端等待新消息前必须在发送请求前先取得 `cursor`；`messages` 接口须双向返回 `inputs` 与 `messages`。
4. **可注入时间与确定性**：Hub 逻辑通过注入 `now` 推进时间，测试推进时钟并调用 `drain()` 而非 `sleep`；同分候选（如 Placement）保持确定性选择；跨链调用深度持久化在 `assignment_depth` 中逐级传递，不从关联记录反推。
5. **Runner 与 Agent Adapter 守卫**：
   - 只有收到真实 Agent 事件才标记 `accepted = 1`，仅恢复已 accepted 的 session。
   - 无头 Agent 需要读取工作区外路径时必须显式传 `--add-dir`。
   - 修改 CLI argv、事件流格式、session/resume 或 usage 字段前，必须在真实对应版本的 CLI 上验证并更新 adapter 注释版本号（Claude 累计用量取 `modelUsage` / `total_cost_usd`，勿取单次 `result.usage`）。
   - 所有 Agent `Report` 须经 `protocol/report.ts` 清洗并限制字段大小。
6. **配置、路径与命令行注入防护**：
   - 解析配置或环境变量路径时展开 `~` 并递归创建父目录；废弃配置键启动即报错，所有被接受的配置项（如 Data Class / Capability Class）必须严格执行。
   - 外部输入的 `gitUrl`、`branch` 禁止 `-` 开头；CLI 解析放在 `try` 块中并将参数错误转为 `UsageError`（exit 64），Token 类逻辑需覆盖 `-` 开头最坏输入测试。
7. **并发测试与 E2E 稳定性**：多并发共享 scripted agent 时必须按 prompt（`when`）匹配步骤而非调用次序；上限测试必须直接测量受限指标；E2E 在机器高负载下超时时，先在正常负载下单独重跑该文件确认再判断是否引入回归。
