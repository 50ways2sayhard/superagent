# ADR-0001：后端分层目录、外置 `src/api/`、`src/adapters/`、`src/config/` 与 `clients/cli/`

- **状态**：已采纳（2026-12-17）
- **关联方案**：[`docs/ARCHITECTURE_OPTIMIZATION_PLAN.md`](../ARCHITECTURE_OPTIMIZATION_PLAN.md)

## 背景
v0.6 演进过程中，`src/hub/` 膨胀至 62 个文件（占后端主体），且 `test/architecture.test.ts` 仅守卫顶层目录，导致 `src/hub/` 内部出现 40 条循环依赖、32 个文件直接执行原始 SQL、`hub_state` 沦为跨 10+ 文件的隐式 KV 状态机、对外 HTTP 网关（`hub/clients/http.ts`）耦合在控制面内部，且配置与业务代码混杂。

## 决策
1. **顶层物理分层（目录即架构）**：
   - `config/examples/`：仓库级静态配置示例模板；
   - `src/protocol/`、`src/domain/`：L1 纯契约与端口定义（零内部依赖）；
   - `src/config/`：L1 统一配置 Schema、默认值、`SA_*` 环境变量与 YAML 读写；
   - `src/hub/`：L2–L3 纯控制面核心（根目录仅留 `hub.ts`，内部按 `shared/` ← `repos/` + `store/` ← `services/` ← `engine/` ← `inspect/` ← `orchestration/` ← `control/` ← `session/` ← `hub.ts` 单向分层），**零 `node:http`、零 YAML 文件 I/O、零外部 SDK 耦合**；
   - `src/adapters/`：L2 可插拔适配器层（`sources/`、`runner/`、`sessions/{shared,main,role,plan}/`、`terminal/`），仅实现 `domain` / `protocol` 端口；
   - `src/api/`：L4 唯一对外 HTTP / WS 网关层（按领域拆分路由），只调用 `hub` 暴露的窄服务接口，零 SQL；
   - `src/server/`：L4 进程启动与总装配根；
   - `clients/cli/`：CLI 迁出至客户端目录，与 `clients/gui/` 平级（`clients/cli/commands/serve.ts` 为唯一允许懒加载 `src/server` 的单文件例外）。
2. **单写者 Store 与生命周期钩子**：
   - 所有 SQLite SQL 与工单/计划状态标记收敛至 `src/hub/store/`；
   - 跨领域事务内联动（如关闭工单联动 Plan 与 Question）通过 `hub.ts` 注入的生命周期钩子完成，严禁 `services/` 或 `store/` 反向依赖或成环。
3. **统一 `PiSessionHost`**：合并 `pi.ts`、`role-pi.ts`、`plan-pi.ts` 的公共生命周期、模型热重配与 `watchSubmission` 逻辑至 `src/adapters/sessions/pi-host.ts`。

## 约束与验证
- `test/architecture.test.ts` 按目录校验顶层模块、`src/hub/` 目录放置与 7 层向下 DAG、`src/adapters/sessions/` 子目录及 DAG、`clients/cli/` 唯一例外、非 `hub/store/db.ts` 与 `hub/repos/` 禁 SQL，以及全 `src/` 运行时零循环导入。
- `npm run lint`（Oxlint）强制检查 `import/no-cycle`（Phase 1 完成后对 `src/hub/` 开启 `error`）。
