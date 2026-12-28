# 2026-11-12 ticket prompts invisible in the GUI

- **Severity**: user-facing
- **Commits**: pending

## What happened
Opening a ticket in the GUI showed only the agent's replies. The original ask —
and every follow-up the person sent — was nowhere on the timeline, so a task
could not be reviewed from the GUI ("看不到原始提示词，无法回顾任务").

## Root cause
The client API's `messages` op returned only `cli_message` rows (what the Hub
sends back to CLI threads). What went *into* a ticket had no read path at all:
the originating prompt lives on the `trigger` row (reachable via
`ticket.mandate.triggerId`) and is passed straight into the first Assignment's
`context` — it is never written to `input` (`engine/eval.ts`); later prompts
(reply, attach, long-lived, review findings) are `input` rows, which no endpoint
exposed either. Existing checks missed it because they verified one direction
each: API tests asserted agent replies come back, and the GUI test fake stubbed
only `messages`, so "the prompt never appears" satisfied every test.

## Fix
`POST /api/v1/messages` now also returns `inputs`: the ticket's originating
trigger plus every `input` row, oldest first, each
`{id, author, source, url, title?, text, at}` (`at` backfilled for trigger-less
inputs from the previous known timestamp). `updates` and its `cli_message`
cursor are unchanged. The GUI merges inputs and messages into one timeline and
renders prompts as user bubbles keyed `shell.input.*`.
Regression: `test/hub/client-api.test.ts` "a ticket's inputs replay the original
ask and each reply, oldest first"; `clients/gui/test/widget_test.dart` asserts
the ask and reply texts render in the ticket conversation.

## Related paths checked
`updates` (long-poll + cursor) stays message-only — its cursor counts
`cli_message` ids and echoing inputs would re-print the user's own text in
`superagent --wait`. `superagent messages` unchanged (prints `messages` only).
`trace`/`run` already expose per-run `context.json`, a different view.
GitHub-sourced tickets with no `cli:` subscription now show their origin prompt
instead of the empty state.

## Rules adopted
- A client-facing conversation view must replay both directions — what went into
  the ticket (originating trigger + `input` rows) and what came back
  (`cli_message`) — not only agent replies.
