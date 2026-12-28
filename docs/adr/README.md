# Architecture Decision Records (ADR)

本目录记录 SuperAgent 全栈架构的关键决策，每个决策保持在 1 页以内，写明**背景、决策、边界约束与对应验证方式**。

## 索引

| 编号 | 标题 | 状态 | 对应守卫 / 验证 |
| :--- | :--- | :--- | :--- |
| [ADR-0001](0001-backend-layers-and-adapters.md) | 后端目录分层、外置 `src/api/`、`src/adapters/`、`src/config/` 与 `clients/cli/` | 已采纳 | `test/architecture.test.ts`、`npm run lint` |
| [ADR-0002](0002-gui-layers-and-narrow-repositories.md) | Flutter GUI 四层架构、窄 Repository 端口与 `HubSyncCoordinator` | 已采纳 | `clients/gui/test/architecture_test.dart`、`npm run gui:analyze` |
| [ADR-0003](0003-cross-stack-contracts-and-testing.md) | 跨端黄金 JSON 契约校验、镜像测试目录与社区静态检查 | 已采纳 | `test/contracts/contract.test.ts`、`clients/gui/test/contract_test.dart`、`npm run verify` |
| [ADR-0004](0004-unified-conversation-pipeline.md) | 统一对话时间线投影器与 `ConversationPane` 渲染架构 | 已采纳 | `clients/gui/test/features/conversation/` |
| [ADR-0005](0005-external-process-extension-protocol.md) | 外置进程扩展协议（`sa-ext/v1`）与四层抗洪峰护栏 | 已采纳 | `test/architecture.test.ts`、`test/sources/plugin-protocol.test.ts`、`test/e2e/plugin-hotplug.test.ts` |
| [ADR-0006](0006-plugin-packaging-install-and-auth.md) | 标准化插件包、显式安装流程与 Credential Vault | 已采纳（Phase 1–4 已完成） | `test/sources/plugin-*.test.ts`、`test/sources/vault.test.ts`、`test/cli/plugin.test.ts`、`clients/gui/test/plugin_lifecycle_ui_test.dart` |
