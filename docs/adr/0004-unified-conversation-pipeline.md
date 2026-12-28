# ADR-0004：统一对话时间线投影器与 `ConversationPane` 渲染架构

- **状态**：已采纳（2026-12-17）
- **关联方案**：[`docs/ARCHITECTURE_OPTIMIZATION_PLAN.md`](../ARCHITECTURE_OPTIMIZATION_PLAN.md)

## 背景
GUI 的 4 个对话入口（主会话 `RouterConversationView`、工单对话 `TicketConversationView`、计划对话 `PlanConversationTab`、右栏工单详情 `RightPanelTaskDetail`）各自实现了消息合成、回执过滤与滚动协调，导致多次线上回归（如粘贴图片漏传、回执过滤不一致、手动重建 `ConversationItemView` 遗漏 6 个卡片字段）。同时 `conversation_bubble.dart`（2,331L）与 `child_report_receipt_tile.dart` 形成文件级循环导入。

## 决策
1. **唯一纯函数投影器（`ConversationTimelineProjector`）**：
   - 将主会话、工单、计划与右栏的消息/输入/活动统一投影为密封类 `TimelineEntry`；
   - 全局复用唯一回执过滤 `isAckOrServiceNotice`，**禁止在任何 UI 视图中手工逐字段重建 `ConversationItemView`**。
2. **统一 `ConversationPane` 与泛化滚动协调器**：
   - `ChatScrollCoordinator` 与 5 个具体 BLoC 解耦，仅接收窄 `ChatSlotState(slotId, ready, count, backgroundAdded, hasError)`，统一主舞台与独立面板的滚动接口。
3. **拆分 `ConversationBubble` 与多态卡片注册表**：
   - 抽出纯函数 `formatCardSummaryMarkdown` 立刻打破与 `ChildReportReceiptTile` 的循环导入；
   - 将 7 类卡片拆为独立小组件并经 `CardRendererRegistry` 分派，卡片上的变更操作统一发回对应 BLoC，禁止在卡片 `State` 中直连 Transport。

## 约束与验证
- 所有新增气泡字段或卡片类型只需在 `ConversationTimelineProjector` 与 `CardRendererRegistry` 注册一次，4 个对话视图自动同步生效。
- `clients/gui/test/architecture_test.dart` 强制校验零循环导入。
