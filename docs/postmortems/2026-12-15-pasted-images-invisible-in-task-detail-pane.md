# 2026-12-15 右侧任务详情「结论性对话」里粘贴的截图不显示（worker 会话看不到图）

- **Severity**: user-facing
- **Commits**: the commit that adds this record

## What happened

用户截图（`T-7f5a59bd` 灵动岛排查）：右侧任务详情面板里，14:25 自己发的「加上探针……」那条消息只有一个文字气泡，
本该跟着的 iPhone 截图（图 2）没有出现；同一条消息带的图在 hub 里确实存在。

真实库 `~/.superagent/hub.db` 的证据：

- `conversation` 表 1039（`speaker=person`、`to=T-7f5a59bd`、At 14:25）带 1 张 image（base64 1.8MB），
  1036（`to` 为空 = 主会话、13:55）带 1 张 image（base64 4.9MB）。
- `attachments/gui-reply-1797315911975-1/gui-reply-1797315911975-1-0.png` 1.3MB 存在；
  trigger `gui:reply:gui-reply-1797315911975-1` 的 `meta.images[0].path` 指向它。
- `POST /api/v1/messages {ticketId: T-7f5a59bd}` 返回的 `inputs` 两条都带 `images`（`input:315` 1.8MB、
  origin trigger 4.9MB）——即 hub 侧读、写、接口三处都正常，缺图只发生在渲染层。

## Root cause

- 工单页把「用户提问」画成 `InputBubble`（读 `TicketInput.images`），主会话/计划频道走 `ConversationBubble`
  （读 `item.images`），这两条路都正常。
- 右侧任务详情面板走的是第三条路：`right_panel_task_detail.dart` 的 `_buildConclusive()` **自己合成**
  `ConversationItemView`——从 `detail.inputs` 造 `person` 气泡时只给了 `id/author/ticketId/text/at`，**没有 `images`**，
  于是 `ConversationBubble` 的 `if (item.images.isNotEmpty)` 不成立，缩略图整块不渲染。
- 同一处还有第二半：`if (i.text.trim().isEmpty) continue;` 会把「只贴图不写字」的追问整条丢掉。

## Why existing checks missed it

- 粘贴图片的回归测试只覆盖了两条真实数据路径：`clients/gui/test/shell_helpers_test.dart` 断言
  `shell.input.images.*`（工单页的 `InputBubble`）和 `shell.conversation.images.*`（会话气泡）。
- 面板自己的测试（`clients/gui/test/right_panel_full_report_test.dart`）只断言了文本、同毫秒排序、
  task card 去重，从来没跑过「input 带图」的合成路径。

## Fix

- `right_panel_task_detail.dart`：合成 `person` 气泡时带上 `images: i.images`；只在
  `i.text.trim().isEmpty && i.images.isEmpty` 时才跳过（纯图片追问要保留）。
- **回归测试**：`clients/gui/test/right_panel_full_report_test.dart` —
  *task detail shows pasted images attached to an ask, including image-only asks*（一个带文字带图的 input +
  一个纯图片 input，断言面板里出现 2 个 `MessageImageThumbnails`）。修复前失败（0 个），修复后通过。
- **验证**：`cd clients/gui && ~/fvm/versions/3.47.9/bin/flutter analyze`（No issues）、
  `flutter test`（353 passed）。

## Related paths checked

- 工单页 `ticket_conversation_view.dart` + `message_bubbles.dart`：`input.images` 正常，无同缺陷。
- 主会话 `router_conversation_view.dart` / `router_history_bubbles.dart`：`entryPerson.images` 正常。
- 计划频道 `plan_conversation_tab.dart`：同样复用人 `ConversationBubble`，`item.images` 正常。
- 右侧「执行日志」（worker 会话原始日志）按设计只有文本：worker 通过 `context.json` 的
  `fileContextItems` 拿到图片落盘路径（实测该 ticket 的 assignment context 里有
  `Pasted image: /Users/alice/.superagent/attachments/...  Read it directly with your file tools.`），
  它需要的是路径而不是内联图，不属于本缺陷。
- 全仓 `grep "speaker: 'person'"` 只有面板这一处在合成会话条目，其余视图都用 hub 下发的 item。
