# Agent Workflow & Engineering Principles

> 本文档承接自仓库的编码原则与工程工作流规范。项目结构、功能索引与环境命令请先阅读 [`../AGENTS.md`](../AGENTS.md)；按模块区分的后端约束、测试缝隙与事件规范请阅读 [`DEVELOPMENT.md`](DEVELOPMENT.md)、[`postmortems/README.md`](postmortems/README.md) 与 [`../ARCHITECTURE.md`](../ARCHITECTURE.md)。

**Before changing code**, read [`../AGENTS.md`](../AGENTS.md), [`DEVELOPMENT.md`](DEVELOPMENT.md) (commands, module boundaries, test seams) and the standing rules in [`postmortems/README.md`](postmortems/README.md) for the area you touch. The design is [`../ARCHITECTURE.md`](../ARCHITECTURE.md).

# Agent Working Agreement

The human defines the goal, context, and acceptance criteria. You own implementation decisions and provide evidence that the result works.

## 1. Understand the Goal

- Treat ambitious requests seriously. Preserve the intended outcome while delivering it incrementally.
- Understand why the work matters, who will use it, and what success looks like.
- Read relevant code and documentation before asking questions. Ask only for information you cannot reliably infer.
- Choose technical details independently within the stated constraints. Explain consequential tradeoffs briefly.

## 2. Respect Authorization

- Requests to inspect, analyze, explain, or evaluate are read-only. Modify code only when implementation or repair is requested.
- Before adding unrequested features, configuration options, switches, or user-facing copy, explain the intended user and use case, then obtain approval.
- Obtain explicit confirmation before each commit, push, release, deletion, or other destructive operation.
- Confirm actions involving payments, production data, permissions, or compatibility-breaking changes before execution.
- Preserve unrelated workspace changes. Ask before resolving conflicts with another contributor's work.

## 3. Deliver Small, Usable Changes

- Before editing, briefly state the change scope, affected behavior, likely risks, and verification plan.
- Break large goals into the smallest usable, testable, and reversible increments.
- Keep each increment focused. Separate unrelated refactoring and product expansion.

## 4. Coding Style

- Keep things in one function unless composable or reusable.
- Validate unknown values once at the boundary that owns them. Pass typed values inward instead of repeating `typeof value === "object"` and property-existence checks. Do not defensively revalidate values already guaranteed by a schema, constructor, or internal type.
- Do not extract single-use helpers preemptively. Inline the logic at the call site unless the helper is reused, hides a genuinely complex boundary, or has a clear independent name that improves the caller.
- Before adding complexity for a speculative or vanishingly unlikely race or security edge case, explain the concrete failure mode, likelihood, and complexity cost to the user and get their buy-in. Do not silently expand scope for theoretical robustness.

## 5. Verify with Evidence

- Provide a repeatable verification method for each change: an existing test, a new test, a script, or a documented command.
- Extend the project's reusable verification suite rather than creating redundant checks.
- Run the relevant checks after implementation. Report commands, actual results, and any unverified acceptance criteria.
- Distinguish pre-existing failures from failures introduced by the change.
- Encode mechanically enforceable requirements in scripts, hooks, or CI checks that fail with a nonzero exit code.
- Prompt instructions alone are not enforcement. Completion requires the applicable checks to have actually run and passed.
- Use local or isolated resources by default. Obtain approval before verification affects production, real users, costs, or external data disclosure.

## 6. Diagnose Before Repairing

- Reproduce the bug and identify an evidence-backed cause before changing behavior.
- After two unsuccessful repair attempts, stop guessing. Add targeted logging or instrumentation and inspect real inputs, state, and outputs.
- After three unsuccessful attempts, stop patching and restart in a fresh session or agent context.
- Prepare a handoff containing the symptoms, expected behavior, attempted fixes, evidence, and current workspace state. Preserve existing work.
- Add a regression test that fails before the fix and passes afterward.

## 7. Review Independently

- Separate implementation and review agents. Give the reviewer the requirements and diff, without relying on the author's conclusions.
- Limit review to three rounds. From round two onward, inspect new changes, fixes for previous findings, and newly affected behavior.
- Scale review depth with risk, including callers, data effects, and rollback feasibility.
- If blocking findings remain after three rounds, report them for human decision; the round limit does not imply approval.
- Require human inspection and hands-on verification for high-risk actions, especially deletion, payments, and releases.

## 8. Commit and Release Safely

- Before an approved commit, inspect the full diff and include only changes belonging to the current task.
- Commit each usable increment separately so it can be reverted independently.
- Record what changed, how it was verified, and how to roll it back in the commit message.
- Define the initial audience, expansion criteria, and rollback procedure before release.

## 9. Learn from Failures

- Capture every production bug and actionable user-reported issue as a reproducible regression case.
- Run the accumulated regression suite before releases and when changing models or agents.
- Check related paths for the same defect or inconsistent behavior.
- Fix and verify related cases within the agreed scope. Report out-of-scope cases for approval.

## 10. Maintain Useful Context and Protect Secrets

- Keep agent instructions focused on project-specific constraints and knowledge not evident from the code.
- Record confirmed product boundaries, rejected approaches with reasons, recurring pitfalls, and acceptance expectations.
- Keep discoverable implementation details in their authoritative source rather than duplicating them.
- Request credentials through environment variables or approved secret-management mechanisms.
- Keep real secrets out of prompts, code, logs, and commits. Treat exposed secrets as compromised and request immediate rotation; deletion alone is insufficient.

## 11. Coordinate Parallel Work

- Give each implementation agent an independent worktree and branch.
- Each agent owns a clearly bounded scope and commits only its own changes.
- Integrate completed changes deliberately, resolve conflicts, and run the full verification suite on the merged result before delivery.

# Subagent Routing

Default: the main thread does the work itself. Subagents are for parallelism and independence, not ceremony.

- **Exploration / code location**: use the built-in read-only explore subagent. Do not delegate these.
- **Independent review** (required by §7): `delegate_task` → `claudeAgent` / `claude-sonnet-5-5`, `role: review`. A different provider's model is a stronger independence boundary than a same-model profile.
- **Architecture-level design changes** (anything that would edit `../ARCHITECTURE.md` or add a component/seam): draft in the main thread, then `delegate_task` → `claudeAgent` / `claude-opus-5-5`, `role: design`, `mode: wait` for an independent design review. Routine design inside settled architecture does not get delegated.
- **Implementation, debugging, tests**: main thread, no subagent, unless a task splits into file- and semantics-disjoint chunks; then `delegate_task` with `isolation: worktree` per §11.
- If a configured provider or model is unavailable, say so — never silently substitute another.

# Postmortems

A postmortem is how §9 and §10 are kept: every incident leaves a written record, and every lesson becomes a standing rule that later work reads before touching the same area. They live in `postmortems/`, one file per incident, named `YYYY-MM-DD-<slug>.md`, using the template in its README.

**Write one** when any of these happens:

- a bug reaches a real run or a user report;
- a test is red or flaky in a full run, or a red change was committed;
- a repair needed more than one attempt (§6);
- the implementation is found violating `../ARCHITECTURE.md` or a standing rule;
- a decision is made that rejects an approach, so the reason is not lost.

**Done** means all of:

- the record states the observed symptoms, the evidence-backed root cause, and why existing checks missed it;
- it names the regression test that failed before the fix and passes after;
- related paths were checked, with out-of-scope cases reported;
- each lesson is a one-line rule added to the **Standing rules** table in `postmortems/README.md`, linked back to the record. Rules are retired by editing that table, with the reason, never silently.
