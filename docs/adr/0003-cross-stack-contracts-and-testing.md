# ADR-0003：跨端黄金 JSON 契约校验、镜像测试目录与社区静态检查

- **状态**：已采纳（2026-12-17）
- **关联方案**：[`docs/ARCHITECTURE_OPTIMIZATION_PLAN.md`](../ARCHITECTURE_OPTIMIZATION_PLAN.md)

## 背景
前后端长期缺乏自动化契约校验，导致真实线上 Bug（如 `roles/save` 409 冲突未返回 `activeTickets`，前端解析永远为空数组）与 5 个废弃 BYOM 404 路由被 `FakeTransport` 掩盖。同时测试套件出现严重倒金字塔（GUI 71.8% `pumpWidget` 挂载整棵 `SuperAgentGuiApp`、`widget_test.dart` 达 10,351 行）以及后端测试大量直连 SQLite 与复制 fake。

## 决策
1. **跨端黄金 JSON 契约测试（单向事实源）**：
   - `test/contracts/contract.test.ts` 同时校验：① 后端 `ROUTES` 与 Flutter `SuperAgentClient` 的 op 齐性（零 404 漂移）；② 真实内存 Hub HTTP 响应与 `test/contracts/golden/*.json` 一致。
   - `clients/gui/test/contract_test.dart` 直接读取同一批黄金 JSON，通过真实 Dart `fromJson` 模型校验字段与错误载荷。
2. **采用社区标准静态分析工具，摒弃死板 LOC 预算（Ratchet Guard）**：
   - 后端采用 **Oxlint**（`.oxlintrc.json`）：原生支持 TypeScript 7.0（`typescript-eslint` 尚不支持 TS 7.0），内置 TS/Import 规则与 `import/no-cycle`，毫秒级运行；
   - 前端强化 `clients/gui/analysis_options.yaml` 内置社区规则；
   - 统一收口于 `package.json` 的 `npm run verify`（`typecheck → lint → test → gui:analyze → gui:test`），GUI 命令默认带 `--no-pub` 避免离线阻塞。
3. **测试目录与源码一一镜像**：
   - 后端按 `test/{config,hub,adapters,api,server,cli,contracts,e2e}/` 组织，严格保持 `test/e2e/` 黑盒不导入 `src/`；
   - 前端按 `clients/gui/test/{core,data,features,integration}/` 组织，提供共享 `pumpShell` 与按域拆分的轻量 Fakes。

## 约束与验证
- 任何新增或修改 `/api/v1/*` 协议字段时，同步运行 `UPDATE_GOLDEN=1 node --test test/contracts/contract.test.ts`（如契约变化）并确保 `npm run verify` 全绿。
