# ADR-0002：Flutter GUI 四层架构、窄 Repository 端口与 `HubSyncCoordinator`

- **状态**：已采纳（2026-12-17）
- **关联方案**：[`docs/ARCHITECTURE_OPTIMIZATION_PLAN.md`](../ARCHITECTURE_OPTIMIZATION_PLAN.md)

## 背景
GUI 当前缺少 Data / Repository 层，92 成员的 `SuperAgentTransport` 上帝接口导致所有 BLoC 与 2,604 行 `FakeTransport` 强耦合于全量协议；14 个 UI Widget 直接绕过 BLoC 调用 Transport/Storage；6 个 BLoC 复制 WS 订阅、轮询 Timer 与防抖刷新队列，并以核弹级 `ConnectionRefreshed` 触发全应用重载；`LobeShellView` 顶层 watch 全部 8 个 BLoC 造成重绘风暴与 30 参数 Prop Drilling。

## 决策
1. **严格四层目录划分**：
   - `lib/core/`（L1）：`config/`、`network/HubRpcChannel`、`models/`、`storage/`（拆分为 4 个窄存储接口）、`platform/`（可注入端口）、`local_hub/`、`theme/`、`widgets/`（零 BLoC 依赖的纯 UI 组件）；禁止导入 `data/`、`features/`、`app/`。
   - `lib/data/`（L2）：`repositories/` 暴露 **7 个窄 Repository 端口**（`Ticket`、`Plan`、`Conversation`、`Governance`、`Insights`、`WorkspaceFs`、`Terminal`），`sync/HubSyncCoordinator` 统一 WS 过滤、防抖合并刷新与可注入轮询 `Timer`。
   - `lib/features/<domain>/state/`（L3）：BLoC/Cubit 与纯状态/合并算法仅依赖对应 Repository 与窄 `ConnectionSessionPort`，禁止兄弟 BLoC 互相持有/修改，亦禁止导入 `features/*/ui/` 或 Flutter Material/Forui 库；从 `FileBrowserTab` 抽离 `FileBrowserCubit`。
   - `lib/features/<domain>/ui/`（L4，含 `shell/ui/` 与大模块内的子业务域目录）及 `lib/features/terminal/adapter/`：纯视图与意图分派，**禁止直接导入 `HubRpcChannel` 或 `*Storage`**；`LobeShellView` 仅订阅壳层状态，子面板使用 `BlocSelector` 局部订阅。
2. **清理废弃 v0.5 BYOM 接口**：删除 `FleetNodeView` 及 5 个服务端返回 404 的多节点方法。

## 约束与验证
- `clients/gui/test/architecture_test.dart` 按目录约定自动守卫 `core → data → features` 单向依赖、`features/<domain>/{state,ui,adapter}/` 分类、`state/` 与 `ui/` 隔离、`terminal/` 零 `shell/` 依赖、全端零循环导入，以及 UI 零直连网络/存储。
- `clients/gui/analysis_options.yaml` 启用 `cancel_subscriptions`、`close_sinks`、`avoid_relative_lib_imports`、`depend_on_referenced_packages`、`unawaited_futures`，由 `npm run gui:analyze` 强制验证。
