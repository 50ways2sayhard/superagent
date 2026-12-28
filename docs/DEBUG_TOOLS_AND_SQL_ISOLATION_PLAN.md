# SuperAgent 统一排查工具与防外部直连 SQL 实施计划

> 创建日期：2026-12-19  
> 状态：阶段一（已提交）、阶段二（已提交）、阶段三（已提交）、阶段四已完成

## 1. 背景与目标

当前排查问题时，由于现有诊断能力（`status`、`why`、`trace`、`run`、`usage`、`metrics`）主要覆盖单工单与已放弃（dead）的异常项，缺少全局事件流、队列堆积（`effect`/`outbox`）、执行明细（`assignment`/`report`/`activity`/归档日志）、编排与治理状态以及一键体检/诊断包，导致排障不得不直接用 `sqlite3` 查询 `hub.db`。同时，外部 Agent（Claude Code、Codex、Cursor 等）与内部会话也缺乏低权限只读排查通道与对 `hub.db` 的硬隔离防护。

本计划围绕以下四项原则推进：

1. **单一数据源（Single Source of Truth）**：所有排查查询严格收口在 `src/hub/repos/` → `src/hub/inspect/`，复用同一套查询、分页与脱敏逻辑，统一对外暴露给 HTTP Client API（`/api/v1/debug/*`）、CLI（`superagent doctor` / `superagent debug`）、只读 MCP Server（`superagent mcp`）以及 App 内部（主会话 `sa_debug`、Worker 按需 MCP 与 GUI）。
2. **零 SQL 泄漏与零放松既有守卫**：保持 `test/architecture.test.ts` 的全部边界约束（`src/api/` 零 `node:sqlite`、零直连 `hub/repos/`；`clients/cli/` 仅在 `serve` 与显式 `--offline` 诊断通道接触本地只读 Store）。
3. **最小权限与默认脱敏**：新增只读诊断 Token（`readonly_debug`），外部 Agent 与 App 内排查 Worker 均只能读不能写；所有响应经过统一脱敏层，绝不暴露 `user.token_hash`、鉴权头、密钥及超长未截断的不可信正文。
4. **纵深防直连 SQL**：同时从目录权限、子进程环境清洗、Session 工具硬拦截、Worker 角色级按需授权四层收口。

## 2. 数据表覆盖与脱敏矩阵

| 原需查 SQL 的表 | 对应诊断入口 | 脱敏与输出限制 |
| :--- | :--- | :--- |
| `journal`、`trigger`、`decision` | `debug/journal`、`debug/triggers` | 默认分页上限 100 条；`trigger.data` 仅返回元数据与截断摘要（≤500 字符），过滤 Authorization/Cookie/Token 字段 |
| `effect`、`outbox` | `debug/queues` | 返回 `id`、`kind`、`attempts`、`next_at`、`done/sent`、`last_error` 及脱敏后的 `payload`/`body` 摘要（≤400 字符） |
| `ticket`、`assignment`、`assignment_depth`、`report`、`input`、`activity`、`subscription`、`skill_binding` | `debug/ticket`、`debug/assignment`、`debug/archive` | 强制 `canAccessTicket` 校验；`prompt` / `report.data` / `input.item` / 归档日志按行/字节分页截断（单次 ≤32 KiB），不回传原始密钥 |
| `plan`、`plan_step`、`plan_step_dep`、`plan_activity`、`plan_artifact` | `debug/state`（`section=plans`）& `plans/detail` | 按 Plan 权限与分页截断 `body_markdown` / `plan_activity` |
| `user_question`、`control_proposal`、`ticket_dep`、`hub_state`、`cron_job`、`attention_snooze` | `debug/state` | `hub_state` 仅开放白名单键（如 `paused`、`control_confirm_mode`）；`control_proposal` 剥离敏感 payload 字段 |
| `user` | **禁止任何诊断接口暴露** | 永不返回 `token_hash`；仅在 `whoami` / `users` 管理接口按需展示 `login`、`admin`、`scope` |

## 3. 权限模型：只读诊断 Token（`readonly_debug`）

- **Schema 扩展**：在 `user` 表新增 `scope TEXT NOT NULL DEFAULT 'full'`（在 `openStore()` 做兼容补列，支持 `'full' | 'readonly_debug'`）。
- **签发与管理**：扩展 `Users.add(login, { admin, scope })` 与 CLI `superagent user add <login> --readonly-debug`（及 `users/add` API），一次返回明文 Token，库内仅存 `tokenHash`。
- **网关鉴权（`src/api/http.ts`）**：
  - `scope === 'readonly_debug'` 仅放行只读诊断路由白名单（`health`、`whoami`、`status`、`why`、`trace`、`run`、`usage`、`metrics`、`tickets`、`plans`、`plans/detail`、`context`、`roles`、`projects`、`profiles`、`settings`、`cron` 及全部 `debug/*`）。
  - 对所有写操作、配置修改、消息发送、`fs/*`、`terminal/*` 一律返回 `403 Forbidden`。
- **审计记录**：每次调用 `/api/v1/debug/*` 写入一条轻量 `journal` 审计事件（`debug.queried`，仅记录调用者 `login`、端点、筛选条件，不记录正文）。

## 4. 接口、CLI 与 MCP 工具清单

### 4.1 Hub HTTP API（`src/api/routes/diagnostics.ts`）

所有接口同时支持 `POST /api/v1/debug/<op>` 与 `GET /api/v1/debug/<op>`，默认需要 `admin` 或 `readonly_debug` 权限（单工单接口对普通用户按 `canAccessTicket` 放行）：

1. **`debug/doctor`**：状态机不变量与健康巡检（超时/孤儿 `running` assignment、积压/重试/dead 的 `effect`/`outbox`、Plan 与子工单状态一致性、悬挂 `user_question`/过期 `control_proposal`、SQLite 与 WAL 文件大小及文件权限/路径安全检查）。
2. **`debug/journal`**：参数 `{ kind?, kindPrefix?, ticketId?, triggerId?, assignmentId?, sinceMs?, untilMs?, afterSeq?, limit? }`，全局流水分页检索。
3. **`debug/triggers`**：参数 `{ disposition?, source?, threadId?, sinceMs?, limit? }`，排查被丢弃（`dropped`）、去重或未路由的触发记录及对应 `decision`。
4. **`debug/queues`**：参数 `{ queue?: 'effect' | 'outbox' | 'all', state?: 'pending' | 'retrying' | 'dead' | 'all', ticketId?, limit? }`，查看队列堆积与退避详情。
5. **`debug/ticket`**：参数 `{ ticketId, activityLimit?, reportLimit?, inputLimit? }`，单工单聚合排障视图（基础信息 + `why` + 全部 `assignment` + 最近 `report`/`input`/`activity` + `ticket_dep` + `subscription` + 关联 `effect`/`outbox`）。
6. **`debug/assignment`**：参数 `{ assignmentId }`，单个 `assignment` 完整明细（`status`、`role`、`session_ref`、`accepted`、`attempt`、`failure`、`ended_reason`、`assignment_depth`、关联 `report` 与归档文件清单）。
7. **`debug/archive`**：参数 `{ assignmentId, file: 'stderr.log' | 'stream.jsonl' | 'invocation.json' | 'summary.json' | 'context.json', tailLines?, offset?, limitBytes? }`，分页安全读取运行归档文件。
8. **`debug/state`**：参数 `{ section: 'plans' | 'questions' | 'proposals' | 'deps' | 'kv' | 'cron', status?, limit? }`，查看编排与控制面表状态。
9. **`debug/bundle`**：参数 `{ scope?: 'hub' | 'ticket' | 'plan', ref?, sinceMs?, format?: 'json' | 'markdown' }`，一键导出脱敏诊断包。

### 4.2 CLI 命令（`clients/cli/commands/debug.ts`）

统一支持 `--json` 与标准退出码（`0` 正常、`1` 发现异常或失败、`2` Hub 不可达、`64` 参数用法错误）：

- `superagent doctor [--json] [--offline]`
- `superagent debug journal [--kind <k>] [--ticket <id>] [--since 30m] [--limit 50] [--json] [--offline]`
- `superagent debug triggers [--disposition dropped] [--since 1h] [--limit 50] [--json] [--offline]`
- `superagent debug queues [--state pending|retrying|dead|all] [--ticket <id>] [--json] [--offline]`
- `superagent debug ticket <ticketId> [--json] [--offline]`
- `superagent debug assignment <assignmentId> [--logs stderr|stream|summary] [--tail 100] [--json] [--offline]`
- `superagent debug state <plans|questions|proposals|deps|kv|cron> [--json] [--offline]`
- `superagent debug bundle [--ticket <id> | --plan <ref>] [--format json|md] [--out <file>] [--offline]`
- `superagent mcp [--hub <url>] [--token <token>]`

### 4.3 只读 MCP Server（`clients/cli/commands/mcp.ts`）

基于 Node.js 原生 JSON-RPC 2.0 over stdio（零新增外部依赖），转发到 `/api/v1/debug/*`，提供 9 个只读 Tool：`sa_debug_doctor`、`sa_debug_journal`、`sa_debug_triggers`、`sa_debug_queues`、`sa_debug_ticket`、`sa_debug_assignment`、`sa_debug_archive`、`sa_debug_state`、`sa_debug_bundle`。

- **外部 Agent（Claude Code / Codex / Cursor）**：注册 `superagent mcp` + `SA_TOKEN=<readonly_debug_token>` 即可直接调用。
- **App 内 Worker Agent**：通过 `RoleConfig.debugTools?: boolean`（默认 `false`）按角色显式开启，仅对直接人类会话触发的工单挂载 `superagent mcp` + 只读 Token，禁止对 GitHub/Cron 等不可信外部触发挂载。

### 4.4 App 内主会话（`sa_debug`）

主会话运行在 Hub 进程内，通过 `ControlEngine` 直接调用 `src/hub/inspect/`，新增只读 `sa_debug` 工具（不走 MCP 子进程），受 `authorizeControlTrigger` 保护。

## 5. 防外部直接访问 SQL 纵深方案

1. **目录与文件权限收敛**：`openStore()` 对数据库目录设置 `0700`，对 `*.db` / `*-wal` / `*-shm` 设置 `0600`；`doctor` 与启动检查告警数据库位于项目目录内的情况。
2. **只读离线保护**：`openStore(path, { readOnly: true })` 使用只读模式 + `PRAGMA query_only = ON`，跳过建表与 `ALTER TABLE`。
3. **子进程环境变量清洗**：`src/adapters/runner/` 与 `src/adapters/terminal/` 启动子进程前剥离 `SA_DB`、`SA_TOKEN` 等 Hub 内部变量。
4. **Session 工具硬拦截**：在 `src/adapters/sessions/{main,role,plan}/` 的 `beforeTool` 钩子中复核工具入参，硬拦截对 `hub.db`/`superagent.db`/`session.sqlite` 的文件读及 `sqlite3`/`node:sqlite` 命令调用。
5. **外部 Agent 协同约束**：更新 `AGENTS.md` / `src/AGENTS.md` 排障 SOP，并提供可选的客户端 deny 规则与独立系统用户运行 `superagent serve` 文档。

## 6. 分阶段实施路线

### 阶段一：核心只读排查引擎 + 只读 Token + CLI
- [x] `src/hub/store/db.ts`：`user.scope` 补列、`openStore(path, { readOnly })` 与目录/文件权限收敛（`0700`/`0600`）
- [x] `src/hub/repos/`：新增 `src/hub/repos/debug.ts` 与 `users.ts` scope 扩展，补齐全部只读诊断分页与不变量检查查询
- [x] `src/hub/inspect/`：新增 `redact.ts`、`debug.ts`、`doctor.ts`、`bundle.ts` 并在 `index.ts` 与 `hub.ts` 暴露
- [x] `src/hub/store/users.ts`、`src/api/http.ts`、`src/api/routes/diagnostics.ts` & `governance.ts`：`readonly_debug` 作用域鉴权、HTTP/WS 路由白名单与 9 个 `debug/*` 路由（含 `debug.queried` 审计）
- [x] `clients/cli/`：新增 `commands/debug.ts`，接入 `doctor`、`debug` 子命令与 `user add --readonly-debug`
- [x] 单测与架构守卫验证：`test/hub/debug-tools.test.ts`、`test/architecture.test.ts`、`oxlint` 及回归测试通过

### 阶段二：离线只读模式 + 只读 MCP Server + 外部 Agent 指引
- [x] `src/server/offline-debug.ts` 与 `clients/cli/commands/debug.ts` 支持 `--offline`（`--dir` / `--db`）只读本地 Store 排查
- [x] 新增 `clients/cli/commands/mcp.ts`（零依赖 stdio JSON-RPC 2.0 只读 MCP Server，支持在线与 `--offline`，暴露 9 个 `sa_debug_*` 只读工具）
- [x] 更新 `AGENTS.md`、`src/AGENTS.md`、`docs/DEVELOPMENT.md` 排障与外部 Agent 接入规范，并补齐 `test/hub/debug-mcp-offline.test.ts` 测试

### 阶段三：防直连 SQL 纵深加固 + App 内 Worker MCP 挂载
- [x] `src/adapters/runner/` 与 `src/adapters/terminal/` 剥离敏感环境变量
- [x] 扩展 `src/hub/control/guard.ts` 并在 `src/adapters/sessions/{main,role,plan}/` 的 `beforeTool` 接入 DB 访问硬拦截
- [x] `RoleConfig.debugTools` 与 `claude-code`/`codex` Worker 受控只读 MCP 挂载（含 `test/hub/debug-isolation.test.ts`）

### 阶段四：主会话 `sa_debug` 与 GUI 观测面板同步
- [x] `src/hub/control/engine.ts` 与 `src/adapters/sessions/main/control-tools.ts` 新增 `sa_debug`
- [x] `clients/gui/` 同步 `insights_models.dart` / `superagent_client.dart` / `insights_repository.dart` 与 Insights 面板（Doctor 自检、队列监控、全局事件流、导出诊断包）

## 7. 验证与验收标准

- `node --test test/architecture.test.ts` 通过，零 SQL 泄漏与零循环依赖。
- 权限与脱敏测试覆盖：`readonly_debug` 放行只读诊断并 403 拒绝全部写/FS/终端接口；普通用户禁止跨用户查单工单；输出永不含 `token_hash` 或 Bearer Token。
- CLI 与 MCP 测试覆盖：`doctor --json`、`debug` 全子命令、`--offline` 只读打开、`mcp` stdio 工具调用。
- 每阶段结束运行全量门禁 `npm run verify`。
