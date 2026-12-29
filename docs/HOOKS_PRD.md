# SuperAgent Lifecycle Hooks（生命周期钩子）PRD

> 状态：**Phase 1（MVP）实施中**（2026-12-27 定稿）  
> 相关：[`../ARCHITECTURE.md`](../ARCHITECTURE.md)、[`../GLOSSARY.md`](../GLOSSARY.md)、[`PLAN_ORCHESTRATOR_DESIGN.md`](PLAN_ORCHESTRATOR_DESIGN.md)、[`PLUGIN_LIFECYCLE.md`](PLUGIN_LIFECYCLE.md)

---

## 1. 背景与痛点

当前 SuperAgent 的自动化主要覆盖**入口侧**（GitHub / CLI / GUI / Cron / `watch_external`）和工作区初始化（`workers.yaml` 的 `workspace.prepare`，仅针对新建无项目 scratch 目录）。在 Plan 结束等生命周期节点缺少确定性的宿主持久化钩子：

1. **收尾动作依赖人工盯防**：Plan 验收通过后清理工作区、临时脚本、构建产物等重复工作，目前需要用户手动提醒 Agent；写进 Prompt 或 Memory 仍是概率性软约束。
2. **调度型项目 ≠ 实际代码工作区**：用户的 `@project` 可能是只负责调度的编排仓，实际操作的是多个外部目录、临时 worktree 或未注册到 `projects.yaml` 的同类工作区，因此不能假设 `project.path` 是唯一目标路径。
3. **不同项目/计划清理方式不同**：清理策略需要支持全局、项目级（主力）与计划级（覆写/禁用/追加/传参）三层配置。

---

## 2. 设计原则

1. **触发归代码，确定性执行（0 Token）**：Phase 1 以 `command`（Shell/脚本）为核心，由宿主状态机 100% 确定性触发，不依赖 LLM 记忆。
2. **先存再做（Effects 模式）**：状态流转（`acceptPlan` / `cancelPlan`）、`hook_run` 落库、`effect(kind: 'hook')` 入队与 `journal` 在同一 SQLite 事务内完成；事务提交后由 Effect Loop 异步执行子进程，绝不在事务内做子进程或重 I/O。
3. **解耦调度项目与目标工作区**：引入 `plan_target`（记录外部目录/临时路径及预留 `baseline_json`）与 `plan_hook_context`（记录自定义 `vars`），通过只读 `SA_HOOK_CONTEXT_FILE` 传递给脚本。
4. **安全隔离不可信文本与凭据**：外部消息原文绝不拼入命令模板；子进程使用 `cleanEnv()` 剥离 Hub Token、LLM API Key、OAuth 凭据等敏感环境变量；Agent 动态提议的 Plan 自定义命令默认 `approved = false`，必须由人类显式勾选批准后才执行。
5. **注意力是预算**：支持 `silent` / `summary` / `on_failure` 三档可见性；成功时按配置静默或发单行回执，**失败或超时必在 Plan 对话流高亮可见**并支持手动重试。

---

## 3. 范围与分期

### Phase 1（MVP — 本期交付）
- **触发事件**：`plan.completed`（点击「验收通过」`acceptPlan` 后）与 `plan.cancelled`（`cancelPlan` 后）。
- **动作类型**：确定性 `command`（Shell 命令/脚本），支持 `cwd`（`project` / `hub_dir` / 自定义路径）、`timeoutMs`（1s–10min，默认 60s）、`priority` 与同 `cwd` 串行排队。
- **三层配置**：
  - **Global / Project（方案 A）**：统一存于 `~/.superagent/hooks.yaml`（通过 `hub.yaml` 的 `hooks:` 或 `SA_HOOKS` 指定路径），Project 级通过 `project_id` 绑定项目。
  - **Plan**：持久化于 SQLite `plan_hook` 表，支持覆写继承 Hook 的启用态/命令/cwd/超时/可见性/vars，或新增 Plan 专属命令（`source: 'user' | 'agent'`，Agent 新增默认 `approved: false`）。
- **调度型项目目标注册**：`plan_target` 与 `plan_hook_context` 表 + `PlanSession` 工具 `register_plan_target` / `remove_plan_target` / `set_plan_hook_context` / `propose_plan_hook`。
- **执行与留档**：`hook_run` 表、`.hooks/<runId>.context.json` 与 `.hooks/<runId>.log`、超时强杀整个进程组、`journal` 记录、对话回执与一键重试。
- **API 与 GUI**：
  - 设置 → Hooks 治理总览与运行历史页；
  - 项目卡片展示绑定 Hook 数量与快捷管理入口；
  - Plan 右侧栏「Hooks」Tab（继承/覆写/自定义 Hook、目标工作区列表、执行记录/日志/重试）；
  - 点击「验收通过」时若存在将执行的 `plan.completed` Hook，弹出确认预览（可单次跳过或勾选批准 Agent 提议 Hook）。
- **对话式管理（已交付）**：主会话 `sa_hooks` 工具（`list` / `runs` / `run_log` / `upsert` / `delete` / `retry`），所有写操作强制走 L2 `ProposalGate` 管理员确认卡片，并支持 `sa_ui(action: "navigate", section: "hooks")` 跳转至设置页。

### Phase 2（后续演进 — 预留扩展点）
- **Diff 导出与 `workspace.changed`**：复用 `plan_target.baseline_json`（由 Agent 自主决定在哪个目标目录、以何种方式记录基线快照）与 `hook_run.artifacts_json`（挂载导出产物，对接未来 App Diff 查看器）。
- **一键试跑（Dry-run / Test）**、仓库内 `.superagent/hooks.yaml`（须显式 Trust 预览授权）、`plan.before_acceptance` 门控与 `agent` 动作类型。

---

## 4. 数据与配置模型

### 4.1 `hooks.yaml`（Global / Project）

```yaml
version: 1
hooks:
  - id: superagent-cleanup
    name: 清理构建与临时测试文件
    enabled: true
    scope: project
    project_id: prj_a1b2c3
    on:
      - plan.completed
      - plan.cancelled
    priority: 100
    action:
      type: command
      command: ./scripts/clean-workspace.sh
      cwd: project
      timeout_ms: 60000
    visibility: summary
```

### 4.2 SQLite 表结构（`src/hub/store/db.ts` & `src/hub/repos/hooks.ts`）
- `plan_hook`：Plan 级覆写（`kind: 'override'`）与自定义新增（`kind: 'custom'`），含 `source`（`user`/`agent`）与 `approved` 标记。
- `plan_target`：Plan 实际驱动的外部工作区/临时目录/输出目录（`target_key`、`path`、`kind: 'workspace' | 'temp' | 'output'`、`note`、预留 `baseline_json`）。
- `plan_hook_context`：Plan 级 Hook 键值参数（`vars_json`）。
- `hook_run`：每次触发的固化快照、状态（`pending | running | succeeded | failed | timed_out | skipped`）、退出码、耗时、头尾截断摘要、日志与上下文文件路径、重试关联 `retry_of_run_id` 及预留 `artifacts_json`。

### 4.3 合并与解析顺序
触发 `plan.completed` / `plan.cancelled` 时在事务内固化快照：
1. 收集启用的 `global` Hooks 与匹配 `plan.projectId`（兼容无 `projectId` 时的 `projectName`）的 `project` Hooks；
2. 按 `baseHookId` 应用 `plan_hook` 的覆写/禁用；
3. 追加 `plan_hook` 中 `kind = 'custom'` 的条目；
4. 若 `skipHookIds` 包含某 `hookId`，插入 `skipped` 记录；若 `origin === 'agent'` 且未批准（不在 `approvedPlanHookIds` 内且 DB 中 `approved = false`），强制跳过并记录 `skipped`；
5. 按 `priority ASC, id ASC` 排序入队，运行时按解析后的 `cwd` 串行执行。

---

## 5. 上下文与环境变量契约

子进程基于 `cleanEnv()` 注入受控元数据：
- `SA_HOOK_ID`、`SA_HOOK_RUN_ID`、`SA_HOOK_EVENT`
- `SA_PLAN_ID`、`SA_PLAN_SLUG`、`SA_PLAN_STATUS`
- `SA_PROJECT_ID`、`SA_PROJECT_NAME`、`SA_PROJECT_DIR`（若绑定了 local 项目）
- `SA_VAR_<KEY>`（清洗后的自定义键值变量，键名转大写非 `[A-Z0-9]` 替换为 `_`）
- `SA_HOOK_CONTEXT_FILE`：只读 JSON 文件（`<hubDir>/.hooks/<runId>.context.json`），包含 `plan`、`project`、`tickets`、`targets`（含预留 `baseline`）与 `vars`。

---

## 6. 安全与可靠性护栏

- **命令审批隔离**：Agent 通过 `propose_plan_hook` 新增的自定义命令默认 `approved: false`，UI 验收弹窗默认不勾选，宿主侧拒绝未经批准自动执行。
- **路径穿越防护**：日志读取接口通过 `realpath` 校验目标文件必须位于 `<hubDir>/.hooks/` 内。
- **超时与进程组强杀**：子进程以 `detached: true` 启动，超时或 Hub 关闭时向 `-pid` 发送 `SIGTERM`，1.5s 后未退出则 `SIGKILL`。
- **同工作区串行化**：按归一化 `cwd` 在内存队列中串行执行，避免多条清理脚本并发冲突。
- **全局暂停尊重**：`hook` effect 受 Hub `paused` 开关控制。
