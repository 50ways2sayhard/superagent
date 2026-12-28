# 2026-12-08 Natural-language plan reply bypassed Router and reopened drafting ticket

- **Severity**: user-facing
- **Commits**: uncommitted (working tree)

## What happened
In Main Session, the user clicked **「回复」** on Coder's `PlanCard` message (`Inbox 功能测试方案 3`, `@plan:inbox-test-plan-3`, produced by ended drafting ticket `T-cc9f327c`) and typed **`开始吧`**.

Instead of Router approving and starting the plan, the GUI reopened the ended drafting ticket `T-cc9f327c` directly (`POST /api/v1/reopen`), so Coder received `"开始吧"` inside the drafting ticket and replied:
> 计划「Inbox 功能测试方案 3」（`@plan:inbox-test-plan-3`）已提交并处于待审批状态。计划执行需要由您在主会话或 Plan 详情页手动审批并触发——角色本身无法启动计划执行。

Meanwhile, even if a user typed bare natural-language plan commands like `"开始吧"` / `"批准执行"` / `"验收通过"` / `"取消计划"` without explicitly typing `@plan:<slug>`, Router's `evalContext` had no `activePlans` list and did not inspect `replyToId` for `planCard`/`planNotice` metadata.

## Root cause
1. **GUI reply routing treated `PlanCard` / `PlanNotice` bubbles as plain ticket replies**:
   - `router_conversation_view.dart` built `ComposerReplyTarget(conversationId: item.id, ticketId: entry.replyTicketId, ...)` without carrying `planId`/`planSlug`.
   - `workbench_composer.dart:_sendMessage()` saw `!target.isFork && target.ticketId != null` and dispatched `MainSessionReplySubmitted(..., reopen: true)` -> `POST /api/v1/reopen`, completely bypassing Router (`POST /api/v1/instruct`).
2. **Backend Router `evalContext` only extracted `@plan:<slug>` from raw `t.text`**:
   - `src/hub/session/engine.ts:evalContext()` did not resolve target plans from `replyToId`'s conversation row (`planCard`/`planNotice`/`taskCard` or `replyTo.preview`) or `t.meta.to` (`plan:<id>`).
   - `EvalContext` did not include `activePlans`, and `PROMPT_PLATFORM` only described `@plan:<slug>` (`mentionedPlans`), not natural-language plan control over `activePlans` or `sa_plans` transitions.

## Fix
- **GUI**:
  - Added `planId`/`planSlug` (`isPlanTarget`) to `ComposerReplyTarget` (`clients/gui/lib/features/shell/widgets/workbench/composer_reply_target.dart`) and populated them from `planCard`/`planNotice` in `router_conversation_view.dart`.
  - Updated `workbench_composer.dart:_sendMessage()` so replying to a `isPlanTarget` message in Main Session (`!inTicketView`) dispatches `MainSessionAskSubmitted(..., replyToId: target.conversationId, fork: false)` -> `POST /api/v1/instruct` instead of `reopen`.
  - Updated `_ComposerReplyHeader` to show a quiet `处理计划 · @plan:<slug>` badge (`shell.composerReplyPlanBadge`) instead of the ticket `重开并继续 / 新建任务 (Fork)` toggle.
- **Backend**:
  - Added `activePlans?: MentionedPlanContext[]` to `EvalContext` (`src/hub/session/types.ts`).
  - Updated `src/hub/session/engine.ts:evalContext()` to populate `mentionedPlans` from `t.text`, `replyToId` (`conversationItemById` `planCard`/`planNotice`/`taskCard` + `replyTo.preview`), and `t.meta.to` (`plan:<id>`), and to populate `activePlans` (up to 6 active non-completed/non-archived plans sorted by `updatedAt` desc) on direct human messages.
  - Updated `PROMPT_PLATFORM` (`src/hub/session/tools.ts`) to instruct Router to handle natural-language plan commands using both `mentionedPlans` and `activePlans` via `execute_plan`, `start_plan_backlog`, `revise_plan`, and `sa_plans`, and never `attach` plan commands back to ended drafting tickets.

## Regression tests
- `test/hub/plans.test.ts`: verifies bare natural-language messages expose `activePlans`, and replying `"开始吧"` with `replyToId` pointing at a `PlanCard` populates both `mentionedPlans` and `activePlans` and starts plan execution.
- `clients/gui/test/plans_test.dart`: verifies replying to a `PlanCard` bubble attached to an ended drafting ticket displays `shell.composerReplyPlanBadge` (not `shell.composerReplyModeToggle`) and calls `instruct` (`replyToId`, `fork: false`), never `reopen`.

## Standing rule
Replying to a `PlanCard` or `PlanNotice` bubble in Main Session must always route through Router (`POST /api/v1/instruct` with `replyToId`, `fork: false`) rather than reopening the drafting ticket; Router's `evalContext` must resolve target plans from `t.text`, `replyToId`, and `plan:<id>` channels and expose `activePlans` on direct human messages so natural-language plan commands never bypass Router.
