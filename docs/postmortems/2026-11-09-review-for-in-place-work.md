# 2026-11-09 Cross review for work that never becomes a PR

- **Severity**: decision (no incident)
- **Commits**: the commit that adds this record

## What happened
Writing the M3 end-to-end tests, "one Profile writes, another reviews" could not be exercised through the CLI: the Hub only requested a review when the author's `ready` named a PR that a Source could resolve, and CLI work is files in the Node's workspace, so a CLI ticket ended at the author's first `ready`.

## Decision
Review work done in place, instead of only testing review through a fake GitHub API:
- the Source says the work stays in place (`Trigger.inPlace`; the CLI Source sets it), stored on the Ticket's placement; the Engine does not check the source name;
- with `review` configured, an in-place `ready` starts a review round in a fresh session of the review class, pinned to the Node that ran the writer (the workspace only exists there);
- `approve` does not end the Ticket: when the review run ends, the writer's own session gets a wrap-up turn (commit, push if asked and there is a remote, remove scratch files), and that turn's `ready` ends the Ticket;
- `changes` go back to the writer's session as before; after `max_rounds` the Ticket waits in `person/review`, and a reply sends it round again;
- a review that has reported but not ended counts as `working`, so `ask --wait` does not stop between a verdict and what follows it.

Rejected: a configurable GitHub API base URL with a fake GitHub server for the e2e suite. It would test the PR path only, and leave CLI users without review.

## Verification
`test/e2e/m3.test.ts`: write → changes → fix → approve → wrap-up, with profiles `writer, reviewer, writer, reviewer, writer` and the wrap-up resuming the writer's session; the last-round case; the review staying on the workspace's machine when another reviewer has more free slots (fails with the pin removed). `test/hub/review.test.ts`: a reported-but-running review is `working` (fails with that rule removed).

An independent review of the first version found two defects, both fixed with a test that failed first:
- a CLI ticket whose work did go out as a PR got a wrap-up after the PR review approved, and the wrap-up's `ready` asked for another review: review and wrap-up alternated forever (`in-place work that ends up as a PR…`; the red run never finished). The wrap-up now only follows in-place work with no PR.
- a Hub restart between an approving verdict and the end of the review run lost the wrap-up, because the recovered review (with no report) was taken as the latest verdict (`an approving review interrupted by a hub restart…`). The latest verdict is now the latest review *report*.

## Open
- ~~A review nobody can take waits in `working/queued` forever.~~ Done 2026-11-09: a review not started within `timing.unplaced_after_ms` is dropped (`review.unplaced`, with the placement reasons) and the asker is told to reply or close. A review recreated by restart recovery gets no such deadline.
- A person who replies after "please decide" sends the work round again, into review round `max+1` ("round 3 of 2"); there is no way yet to say "ship it as is".
~~The reviewer is kept from editing only by its prompt.~~ Done 2026-11-09: review runs lose the file-editing tools (Claude `--disallowedTools Edit,Write,NotebookEdit`, verified on 2.1.311 to hold under `bypassPermissions`; Codex `-s read-only`, 0.167.0; pi `--exclude-tools edit,write`, 1.5.0). Claude and pi keep a shell to run checks, and the shell is not sandboxed.

## Rules adopted
- Whether work goes out as a PR or stays in place is the Source's to say (`Trigger.inPlace`), like `guidance`; the Engine never branches on the source name.
