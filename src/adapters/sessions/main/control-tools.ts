// Domain-grouped control-plane tools registered into the Main Session
// (`orchestratorExtension`). All tools require `triggerId` and are host-gated in
// `beforeTool` + `ControlEngine.authorize`.
import { arr, bool, num, obj, oneOf, opt, str } from '@earendil-works/pi-schema'
import { defineTool } from '@earendil-works/pi-durable'
import type { SessionEngine } from '../../../hub/session/types.ts'
import { GIT_COMPARE_MODES, GIT_DIFF_SCOPES } from '../../../protocol/git-diff.ts'
import { HOOK_COMMAND_CONTRACT_BRIEF } from '../shared/hook-contract.ts'
import { jsonOut as sharedJsonOut } from '../shared/tool-output.ts'

export const CONTROL_TOOL_NAMES: ReadonlySet<string> = new Set([
  'sa_projects',
  'sa_roles',
  'sa_executors',
  'sa_settings',
  'sa_cron',
  'sa_hooks',
  'sa_tickets',
  'sa_status',
  'sa_brief',
  'sa_delta',
  'sa_plans',
  'sa_files',
  'sa_ui',
  'sa_proposals',
  'sa_memories',
  'sa_integrations',
  'sa_debug',
  'sa_preview',
  'preview_screenshot',
  'preview_console_logs',
  'preview_interact',
])

export const CONTROL_PROMPT_TEXT = `- Conversational Control Plane (direct human GUI/CLI messages only):
  - When a direct human user asks to inspect or query SuperAgent's own state — projects, roles, worker profiles/runtimes, settings/models/skills, cron jobs, lifecycle hooks (and run history/logs via \`sa_hooks\`), historical/active/archived tickets (including diagnostics, trace, why, or run analysis), runtime status/health/usage/context, plans, memories, or deep troubleshooting (doctor health checks, global journal/triggers/queues, assignment details/archive logs, state tables, or redacted diagnostic bundles via \`sa_debug\`) — answer directly using the matching \`sa_*\` tool(s) (use \`sa_brief\` for a compact <=3KB snapshot of all active/attention items and \`sa_delta\` for incremental ticket progress since a \`seq\` cursor; NEVER attempt to read \`hub.db\` or run \`sqlite3\` directly), then call \`reply(threadId, text)\` with a concise, accurate answer, and finish the trigger with \`route([{ triggerId, decision: "direct", note: "control_direct" }])\`. Do NOT create a work Ticket for pure control-plane queries or config maintenance.
  - Configuration & governance writes: use \`sa_projects(upsert/rename/delete)\`, \`sa_roles(upsert/rename/delete)\`, \`sa_executors(upsert/delete)\`, \`sa_settings(set_main_model/set_auto_archive/pause/resume/reload_skills/set_confirm_mode)\`, \`sa_cron(upsert/delete/run_now)\`, \`sa_hooks(upsert/delete/retry)\`, \`sa_tickets(control/feedback)\`, \`sa_plans(create/update/transition/export)\`, \`sa_memories(save/delete/promote/dismiss_promotion)\`, \`sa_status(resolve_health)\`, or \`sa_ui(open_terminal, runCommand)\`. When the user says "记住：……" or asks to persist a preference/rule, call \`sa_memories(action: "save", ...)\` with a dot-namespaced \`key\` (\`git.*\`, \`verify.*\`, \`repo.*\`, \`workflow.*\`, \`env.*\`, \`style.*\`, \`product.*\`, \`plan.*\`), single-line \`abstract\` (<=100 chars), optional \`content\`, and exact \`scopeKind\` (\`global\`, \`project\`, \`role\`, \`plan\`, \`worker\`). Low-risk changes apply immediately with a receipt; higher-impact changes (deletes, renames, role prompt/model changes, main model switch, pause/resume, stop ticket, cancel/delete plan, cron delete/run_now, all hook writes \`sa_hooks(upsert/delete/retry)\`, health resolve, terminal commands, or any write under strict mode) require confirmation and return \`status: "proposal_created"\` with a \`proposalId\` — NEVER claim they are already applied and NEVER retry; summarize the proposed change concisely via \`reply\` so the user can confirm via the confirmation card (or reply to confirm/cancel, in which case call \`sa_proposals(confirm/cancel, proposalId)\`).
  - Ticket control-plane handoff (\`handbackFrom\`): when a candidate arrives with \`handbackFrom\` (and \`handbackReason\` / \`handbackDeliverable\` / \`handbackReportId\`) requesting a Hub governance change finalized in a ticket (such as updating a role's prompt/workflow, executor, project, or cron job), read \`handbackDeliverable\` directly from \`eval\` (fall back to \`report(handbackReportId)\` or \`sa_tickets(action: "get", ticketId: handbackFrom)\` only if omitted/truncated), then immediately call the matching \`sa_*\` tool to create the confirmation card (host enforces confirmation for all handed-back writes), summarize the proposed change concisely via \`reply\`, and settle with \`route([{ triggerId, decision: "direct", note: "control_direct" }])\`. NEVER \`attach\` back to \`handbackFrom\`.
  - Mixed-intent chaining: when the user asks for a quick immediate control change AND a work task in one message (e.g. "把 @billing 负责人改成 @coder，再让 @coder 修登录 Bug"), execute the \`sa_*\` tool first, then \`route([{ triggerId, decision: "accept", project, role }])\` in the same turn.
  - User-facing wording: NEVER expose internal risk-tier codes (\`L0\`/\`L1\`/\`L2\`), internal UI/code names ("Proposal Card", \`proposalId\`, \`sa_*\` tool names, \`triggerId\`), or internal confirmation policy jargon in \`reply\` text. Speak naturally in the user's language (e.g., "请在下方确认卡片中点击确认，或直接回复确认后生效").
  - Opening files & workspace navigation: when the user asks to open a file (with optional line numbers), directory, git diff (including multi-repo \`targets\` or explicit \`repoPath\` + \`sourceRef\` + \`targetRef\`), terminal, preview, ticket, plan, or view in the GUI — or to explain a specific file while viewing it — use \`sa_files(search / read_snippet)\` and \`sa_ui(open_file / open_directory / open_diff / open_terminal / open_preview / open_ticket / open_plan / navigate / update_prefs)\`, then summarize via \`reply\` and finish with \`route(decision: "direct")\`. If \`open_file\` returns \`status: "ambiguous"\`, present the candidate list for the user to click rather than guessing. When opening diffs for a Plan or Ticket in an orchestrator project, read \`diffTargets\` from \`sa_plans(get)\` / \`sa_tickets(get)\` and pass them via \`sa_ui(action: "open_diff", targets: [...])\`.
  - Managed preview & Auto-verify: use \`sa_preview(status / detect / save_config / start / stop / restart / logs / set_auto_verify)\` to manage \`.superagent/launch.json\` dev servers (writing \`launch.json\` or running an unapproved command creates a confirmation card). When Auto-verify is enabled for a UI change, call \`preview_screenshot\`, \`preview_console_logs\`, and/or \`preview_interact\` against the configured loopback URL before completing your reply.
  - \`@\` mention disambiguation (prevent mis-dispatching): when a message contains \`@role\`, \`@project\`, or \`@plan:<slug>\` and the user's intent is to inspect, maintain, rename, delete, or open that entity (e.g. "看看 @coder 现在的配置", "把 @coder 的模型换成 claude-opus-4-6", "把 @billing 负责人改成 @coder", "查看 @plan:auth-refactor 进度", "打开 @superagent 里的 hub.ts"), treat the \`@\` mention as the target parameter of the \`sa_*\` tool — NEVER call \`route(accept)\` to create a work Ticket just because \`@role\` was mentioned. Only \`route(accept)\` when the user is delegating engineering, research, or deliverable work.
  - Never fabricate live status, ticket history, usage numbers, role/project configs, file contents, or plans: always call the relevant \`sa_*\` tool first.`

const unavailable = () => ({
  output: [
    {
      type: 'text' as const,
      text: JSON.stringify({ ok: false, error: 'control tools unavailable' }),
    },
  ],
})
const jsonOut = (value: unknown) => sharedJsonOut(value, true)

export function createControlTools(engine: SessionEngine) {
  const saProjects = defineTool({
    name: 'sa_projects',
    description:
      'Inspect or maintain configured SuperAgent projects: `list`, `get`, `upsert`, `rename` (requires confirmation, includes cascade counts), or `delete` (requires confirmation). Accepts `@project` and `@role` prefixes.',
    parameters: obj({
      triggerId: str(),
      action: oneOf(['list', 'get', 'upsert', 'rename', 'delete'] as const),
      name: opt(str()),
      from: opt(str()),
      to: opt(str()),
      kind: opt(oneOf(['local', 'git'] as const)),
      path: opt(str()),
      gitUrl: opt(str()),
      branch: opt(str()),
      ownerRole: opt(str()),
      description: opt(str()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        engine.control.projects(args.triggerId, {
          action: args.action,
          ...(args.name !== undefined ? { name: args.name } : {}),
          ...(args.from !== undefined ? { from: args.from } : {}),
          ...(args.to !== undefined ? { to: args.to } : {}),
          ...(args.kind !== undefined ? { kind: args.kind } : {}),
          ...(args.path !== undefined ? { path: args.path } : {}),
          ...(args.gitUrl !== undefined ? { gitUrl: args.gitUrl } : {}),
          ...(args.branch !== undefined ? { branch: args.branch } : {}),
          ...(args.ownerRole !== undefined ? { ownerRole: args.ownerRole } : {}),
          ...(args.description !== undefined ? { description: args.description } : {}),
        }),
      )
    },
  })

  const saRoles = defineTool({
    name: 'sa_roles',
    description:
      'Inspect or maintain SuperAgent roles: `list`, `get`, `upsert` (new role / non-breaking edit applies immediately; modifying prompt/model or removing workers requires confirmation), `rename` (requires confirmation), or `delete` (requires confirmation). Accepts `@role` prefix.',
    parameters: obj({
      triggerId: str(),
      action: oneOf(['list', 'get', 'upsert', 'rename', 'delete'] as const),
      name: opt(str()),
      from: opt(str()),
      to: opt(str()),
      avatar: opt(str()),
      prompt: opt(str()),
      model: opt(str()),
      provider: opt(str()),
      modelId: opt(str()),
      thinkingLevel: opt(str()),
      workers: opt(arr(str())),
      skills: opt(arr(str())),
      collaboration: opt(oneOf(['solo', 'delegate', 'review'] as const)),
      maxRework: opt(num()),
      leadFirstAnswer: opt(bool()),
      maxLeadAnswers: opt(num()),
      debugTools: opt(bool()),
      force: opt(bool()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        engine.control.roles(args.triggerId, {
          action: args.action,
          ...(args.name !== undefined ? { name: args.name } : {}),
          ...(args.from !== undefined ? { from: args.from } : {}),
          ...(args.to !== undefined ? { to: args.to } : {}),
          ...(args.avatar !== undefined ? { avatar: args.avatar } : {}),
          ...(args.prompt !== undefined ? { prompt: args.prompt } : {}),
          ...(args.model !== undefined ? { model: args.model } : {}),
          ...(args.provider !== undefined ? { provider: args.provider } : {}),
          ...(args.modelId !== undefined ? { modelId: args.modelId } : {}),
          ...(args.thinkingLevel !== undefined ? { thinkingLevel: args.thinkingLevel } : {}),
          ...(args.workers !== undefined ? { workers: args.workers } : {}),
          ...(args.skills !== undefined ? { skills: args.skills } : {}),
          ...(args.collaboration !== undefined ? { collaboration: args.collaboration } : {}),
          ...(args.maxRework !== undefined ? { maxRework: args.maxRework } : {}),
          ...(args.leadFirstAnswer !== undefined ? { leadFirstAnswer: args.leadFirstAnswer } : {}),
          ...(args.maxLeadAnswers !== undefined ? { maxLeadAnswers: args.maxLeadAnswers } : {}),
          ...(args.debugTools !== undefined ? { debugTools: args.debugTools } : {}),
          ...(args.force !== undefined ? { force: args.force } : {}),
        }),
      )
    },
  })

  const saExecutors = defineTool({
    name: 'sa_executors',
    description:
      'Inspect or maintain local worker profiles (`list`, `probe` runtimes, `upsert`, `delete` with role reference check; breaking edits and deletes require confirmation).',
    parameters: obj({
      triggerId: str(),
      action: oneOf(['list', 'probe', 'upsert', 'delete'] as const),
      id: opt(str()),
      agent: opt(str()),
      providerName: opt(str()),
      providerKind: opt(str()),
      satisfies: opt(arr(str())),
      capabilities: opt(arr(str())),
      model: opt(str()),
      effort: opt(str()),
      bin: opt(str()),
      args: opt(arr(str())),
      piProvider: opt(str()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        await engine.control.executors(args.triggerId, {
          action: args.action,
          ...(args.id !== undefined ? { id: args.id } : {}),
          ...(args.agent !== undefined ? { agent: args.agent } : {}),
          ...(args.providerName !== undefined ? { providerName: args.providerName } : {}),
          ...(args.providerKind !== undefined ? { providerKind: args.providerKind } : {}),
          ...(args.satisfies !== undefined ? { satisfies: args.satisfies } : {}),
          ...(args.capabilities !== undefined ? { capabilities: args.capabilities } : {}),
          ...(args.model !== undefined ? { model: args.model } : {}),
          ...(args.effort !== undefined ? { effort: args.effort } : {}),
          ...(args.bin !== undefined ? { bin: args.bin } : {}),
          ...(args.args !== undefined ? { args: args.args } : {}),
          ...(args.piProvider !== undefined ? { piProvider: args.piProvider } : {}),
        }),
      )
    },
  })

  const saSettings = defineTool({
    name: 'sa_settings',
    description:
      'Inspect or update Hub settings (`get`, `list_models`, `list_skills`, `read_skill`, `set_main_model`, `set_auto_archive`, `pause`/`resume`, `reload_skills`, `set_confirm_mode`; high-impact switches require confirmation).',
    parameters: obj({
      triggerId: str(),
      action: oneOf([
        'get',
        'list_models',
        'list_skills',
        'read_skill',
        'set_main_model',
        'set_auto_archive',
        'pause',
        'resume',
        'reload_skills',
        'set_confirm_mode',
      ] as const),
      skillName: opt(str()),
      relPath: opt(str()),
      model: opt(str()),
      provider: opt(str()),
      modelId: opt(str()),
      thinkingLevel: opt(str()),
      autoArchiveDays: opt(num()),
      reason: opt(str()),
      mode: opt(oneOf(['tiered', 'strict'] as const)),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        await engine.control.settings(args.triggerId, {
          action: args.action,
          ...(args.skillName !== undefined ? { skillName: args.skillName } : {}),
          ...(args.relPath !== undefined ? { relPath: args.relPath } : {}),
          ...(args.model !== undefined ? { model: args.model } : {}),
          ...(args.provider !== undefined ? { provider: args.provider } : {}),
          ...(args.modelId !== undefined ? { modelId: args.modelId } : {}),
          ...(args.thinkingLevel !== undefined ? { thinkingLevel: args.thinkingLevel } : {}),
          ...(args.autoArchiveDays !== undefined ? { autoArchiveDays: args.autoArchiveDays } : {}),
          ...(args.reason !== undefined ? { reason: args.reason } : {}),
          ...(args.mode !== undefined ? { mode: args.mode } : {}),
        }),
      )
    },
  })

  const saCron = defineTool({
    name: 'sa_cron',
    description:
      'Inspect or manage scheduled cron jobs (`list`, `upsert`, `delete` requires confirmation, `run_now` requires confirmation). Writes require admin.',
    parameters: obj({
      triggerId: str(),
      action: oneOf(['list', 'upsert', 'delete', 'run_now'] as const),
      job: opt(str()),
      renameFrom: opt(str()),
      enabled: opt(bool()),
      prompt: opt(str()),
      role: opt(str()),
      project: opt(str()),
      ticketMode: opt(oneOf(['per_run', 'long_lived'] as const)),
      at: opt(arr(str())),
      everyMs: opt(num()),
      weekdays: opt(arr(num())),
      timezone: opt(str()),
      cron: opt(str()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        engine.control.cron(args.triggerId, {
          action: args.action,
          ...(args.job !== undefined ? { job: args.job } : {}),
          ...(args.renameFrom !== undefined ? { renameFrom: args.renameFrom } : {}),
          ...(args.enabled !== undefined ? { enabled: args.enabled } : {}),
          ...(args.prompt !== undefined ? { prompt: args.prompt } : {}),
          ...(args.role !== undefined ? { role: args.role } : {}),
          ...(args.project !== undefined ? { project: args.project } : {}),
          ...(args.ticketMode !== undefined ? { ticketMode: args.ticketMode } : {}),
          ...(args.at !== undefined ? { at: args.at } : {}),
          ...(args.everyMs !== undefined ? { everyMs: args.everyMs } : {}),
          ...(args.weekdays !== undefined ? { weekdays: args.weekdays } : {}),
          ...(args.timezone !== undefined ? { timezone: args.timezone } : {}),
          ...(args.cron !== undefined ? { cron: args.cron } : {}),
        }),
      )
    },
  })

  const saHooks = defineTool({
    name: 'sa_hooks',
    description: `Inspect or manage global/project Lifecycle Hooks (\`hooks.yaml\`): \`list\`, \`runs\`, \`run_log\`, \`upsert\` (ALWAYS requires admin confirmation card), \`delete\` (ALWAYS requires admin confirmation card), or \`retry\` (ALWAYS requires admin confirmation card). All writes require admin and never auto-apply. ${HOOK_COMMAND_CONTRACT_BRIEF}`,
    parameters: obj({
      triggerId: str(),
      action: oneOf(['list', 'upsert', 'delete', 'runs', 'run_log', 'retry'] as const),
      id: opt(str()),
      renameFrom: opt(str()),
      name: opt(str()),
      enabled: opt(bool()),
      scope: opt(oneOf(['global', 'project'] as const)),
      project: opt(str()),
      projectId: opt(str()),
      on: opt(arr(oneOf(['plan.completed', 'plan.cancelled'] as const))),
      priority: opt(num()),
      command: opt(
        str({
          description:
            'Concise single-line POSIX /bin/sh command invoking a project script (avoid multi-line inline bash 4 scripts).',
        }),
      ),
      cwd: opt(str()),
      timeoutMs: opt(num()),
      visibility: opt(oneOf(['silent', 'summary', 'on_failure'] as const)),
      vars: opt(arr(obj({ key: str(), value: str() }))),
      runId: opt(str()),
      planId: opt(num()),
      hookId: opt(str()),
      status: opt(
        oneOf(['pending', 'running', 'succeeded', 'failed', 'timed_out', 'skipped'] as const),
      ),
      tailBytes: opt(num()),
      limit: opt(num()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      const vars =
        args.vars !== undefined
          ? Object.fromEntries(args.vars.map(({ key, value }) => [key, value]))
          : undefined
      return jsonOut(
        await engine.control.hooks(args.triggerId, {
          action: args.action,
          ...(args.id !== undefined ? { id: args.id } : {}),
          ...(args.renameFrom !== undefined ? { renameFrom: args.renameFrom } : {}),
          ...(args.name !== undefined ? { name: args.name } : {}),
          ...(args.enabled !== undefined ? { enabled: args.enabled } : {}),
          ...(args.scope !== undefined ? { scope: args.scope } : {}),
          ...(args.project !== undefined ? { project: args.project } : {}),
          ...(args.projectId !== undefined ? { projectId: args.projectId } : {}),
          ...(args.on !== undefined ? { on: args.on } : {}),
          ...(args.priority !== undefined ? { priority: args.priority } : {}),
          ...(args.command !== undefined ? { command: args.command } : {}),
          ...(args.cwd !== undefined ? { cwd: args.cwd } : {}),
          ...(args.timeoutMs !== undefined ? { timeoutMs: args.timeoutMs } : {}),
          ...(args.visibility !== undefined ? { visibility: args.visibility } : {}),
          ...(vars !== undefined ? { vars } : {}),
          ...(args.runId !== undefined ? { runId: args.runId } : {}),
          ...(args.planId !== undefined ? { planId: args.planId } : {}),
          ...(args.hookId !== undefined ? { hookId: args.hookId } : {}),
          ...(args.status !== undefined ? { status: args.status } : {}),
          ...(args.tailBytes !== undefined ? { tailBytes: args.tailBytes } : {}),
          ...(args.limit !== undefined ? { limit: args.limit } : {}),
        }),
      )
    },
  })

  const saTickets = defineTool({
    name: 'sa_tickets',
    description:
      'Search, inspect, diagnose, or operate on tickets: `search`, `get`, `diagnostics`, `control` (`stop` requires confirmation; retry/close/reopen/archive/unarchive/start/set_deps), or `feedback` (correct|false_wake|missed_wake|bad_output).',
    parameters: obj({
      triggerId: str(),
      action: oneOf(['search', 'get', 'diagnostics', 'control', 'feedback'] as const),
      ticketId: opt(str()),
      ref: opt(str()),
      op: opt(
        oneOf([
          'stop',
          'retry',
          'close',
          'reopen',
          'archive',
          'unarchive',
          'start',
          'set_deps',
        ] as const),
      ),
      reason: opt(str()),
      dependsOn: opt(arr(str())),
      label: opt(oneOf(['correct', 'false_wake', 'missed_wake', 'bad_output'] as const)),
      note: opt(str()),
      query: opt(str()),
      phaseGroup: opt(oneOf(['needs_person', 'working', 'ended', 'archived', 'all'] as const)),
      project: opt(str()),
      role: opt(str()),
      planId: opt(num()),
      sinceMs: opt(num()),
      untilMs: opt(num()),
      limit: opt(num()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        await engine.control.tickets(args.triggerId, {
          action: args.action,
          ...(args.ticketId !== undefined ? { ticketId: args.ticketId } : {}),
          ...(args.ref !== undefined ? { ref: args.ref } : {}),
          ...(args.op !== undefined ? { op: args.op } : {}),
          ...(args.reason !== undefined ? { reason: args.reason } : {}),
          ...(args.dependsOn !== undefined ? { dependsOn: args.dependsOn } : {}),
          ...(args.label !== undefined ? { label: args.label } : {}),
          ...(args.note !== undefined ? { note: args.note } : {}),
          ...(args.query !== undefined ? { query: args.query } : {}),
          ...(args.phaseGroup !== undefined ? { phaseGroup: args.phaseGroup } : {}),
          ...(args.project !== undefined ? { project: args.project } : {}),
          ...(args.role !== undefined ? { role: args.role } : {}),
          ...(args.planId !== undefined ? { planId: args.planId } : {}),
          ...(args.sinceMs !== undefined ? { sinceMs: args.sinceMs } : {}),
          ...(args.untilMs !== undefined ? { untilMs: args.untilMs } : {}),
          ...(args.limit !== undefined ? { limit: args.limit } : {}),
        }),
      )
    },
  })

  const saStatus = defineTool({
    name: 'sa_status',
    description:
      'Runtime observability & Health Board: `overview`, `usage`, `context`, or `resolve_health` (admin confirmation to retry/dismiss a dead effect or outbox item).',
    parameters: obj({
      triggerId: str(),
      action: oneOf(['overview', 'usage', 'context', 'resolve_health'] as const),
      ticketId: opt(str()),
      target: opt(str()),
      project: opt(str()),
      healthKind: opt(oneOf(['effect', 'outbox'] as const)),
      itemId: opt(num()),
      resolution: opt(oneOf(['retry', 'dismiss'] as const)),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        await engine.control.status(args.triggerId, {
          action: args.action,
          ...(args.ticketId !== undefined ? { ticketId: args.ticketId } : {}),
          ...(args.target !== undefined ? { target: args.target } : {}),
          ...(args.project !== undefined ? { project: args.project } : {}),
          ...(args.healthKind !== undefined ? { healthKind: args.healthKind } : {}),
          ...(args.itemId !== undefined ? { itemId: args.itemId } : {}),
          ...(args.resolution !== undefined ? { resolution: args.resolution } : {}),
        }),
      )
    },
  })

  const saPlans = defineTool({
    name: 'sa_plans',
    description:
      'List, inspect, or maintain plans (`list`, `get`, `create`, `update`, `transition` accept/archive/unarchive or cancel/delete with confirmation, `export`). Accepts `@plan:<slug>` prefix.',
    parameters: obj({
      triggerId: str(),
      action: oneOf(['list', 'get', 'create', 'update', 'transition', 'export'] as const),
      planRef: opt(str()),
      title: opt(str()),
      slug: opt(str()),
      summary: opt(str()),
      bodyMarkdown: opt(str()),
      project: opt(str()),
      syncToProjectFile: opt(bool()),
      op: opt(oneOf(['accept', 'cancel', 'archive', 'unarchive', 'delete'] as const)),
      stopRunningTickets: opt(bool()),
      reason: opt(str()),
      writeToProject: opt(bool()),
      status: opt(str()),
      query: opt(str()),
      includeArchived: opt(bool()),
      limit: opt(num()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        engine.control.plans(args.triggerId, {
          action: args.action,
          ...(args.planRef !== undefined ? { planRef: args.planRef } : {}),
          ...(args.title !== undefined ? { title: args.title } : {}),
          ...(args.slug !== undefined ? { slug: args.slug } : {}),
          ...(args.summary !== undefined ? { summary: args.summary } : {}),
          ...(args.bodyMarkdown !== undefined ? { bodyMarkdown: args.bodyMarkdown } : {}),
          ...(args.project !== undefined ? { project: args.project } : {}),
          ...(args.syncToProjectFile !== undefined
            ? { syncToProjectFile: args.syncToProjectFile }
            : {}),
          ...(args.op !== undefined ? { op: args.op } : {}),
          ...(args.stopRunningTickets !== undefined
            ? { stopRunningTickets: args.stopRunningTickets }
            : {}),
          ...(args.reason !== undefined ? { reason: args.reason } : {}),
          ...(args.writeToProject !== undefined ? { writeToProject: args.writeToProject } : {}),
          ...(args.status !== undefined ? { status: args.status } : {}),
          ...(args.query !== undefined ? { query: args.query } : {}),
          ...(args.includeArchived !== undefined ? { includeArchived: args.includeArchived } : {}),
          ...(args.limit !== undefined ? { limit: args.limit } : {}),
        }),
      )
    },
  })

  const saFiles = defineTool({
    name: 'sa_files',
    description:
      'Read-only whitelisted workspace file access: `search` files by query/project/path, `list_dir` entries, or `read_snippet` (1-based line range, capped at 200 lines / 16 KiB; sensitive files are blocked).',
    parameters: obj({
      triggerId: str(),
      action: oneOf(['search', 'list_dir', 'read_snippet'] as const),
      query: opt(str()),
      project: opt(str()),
      path: opt(str()),
      showHidden: opt(bool()),
      startLine: opt(num()),
      endLine: opt(num()),
      limit: opt(num()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        await engine.control.files(args.triggerId, {
          action: args.action,
          ...(args.query ? { query: args.query } : {}),
          ...(args.project ? { project: args.project } : {}),
          ...(args.path ? { path: args.path } : {}),
          ...(args.showHidden !== undefined ? { showHidden: args.showHidden } : {}),
          ...(args.startLine !== undefined ? { startLine: args.startLine } : {}),
          ...(args.endLine !== undefined ? { endLine: args.endLine } : {}),
          ...(args.limit !== undefined ? { limit: args.limit } : {}),
        }),
      )
    },
  })

  const diffTargetSchema = obj({
    key: opt(str()),
    label: opt(str()),
    repoPath: str(),
    scope: opt(oneOf(GIT_DIFF_SCOPES)),
    sourceRef: opt(str()),
    targetRef: opt(str()),
    compareMode: opt(oneOf(GIT_COMPARE_MODES)),
    prUrl: opt(str()),
    note: opt(str()),
  })

  const saUi = defineTool({
    name: 'sa_ui',
    description:
      'Dispatch a scoped GUI workspace action to the originating client session (`open_file` with optional startLine/endLine highlight, `open_directory`, `open_diff` for single or multi-repo `targets` with explicit `repoPath`/`sourceRef`/`targetRef`/`compareMode`, `open_terminal` admin-only without running commands, `open_ticket`, `open_plan`, `navigate` including `section: "hooks"`, or `update_prefs`).',
    parameters: obj({
      triggerId: str(),
      action: oneOf([
        'open_file',
        'open_directory',
        'open_diff',
        'open_terminal',
        'open_preview',
        'open_ticket',
        'open_plan',
        'navigate',
        'update_prefs',
      ] as const),
      path: opt(str()),
      project: opt(str()),
      startLine: opt(num()),
      endLine: opt(num()),
      cwd: opt(str()),
      runCommand: opt(str()),
      url: opt(str()),
      server: opt(str()),
      scope: opt(oneOf(GIT_DIFF_SCOPES)),
      sourceRef: opt(str()),
      targetRef: opt(str()),
      compareMode: opt(oneOf(GIT_COMPARE_MODES)),
      label: opt(str()),
      prUrl: opt(str()),
      targets: opt(arr(diffTargetSchema)),
      ticketId: opt(str()),
      openInspector: opt(bool()),
      inspectorTab: opt(oneOf(['tasks', 'artifacts', 'roles', 'context'] as const)),
      planRef: opt(str()),
      section: opt(str()),
      projectScope: opt(str()),
      darkMode: opt(oneOf(['light', 'dark', 'system'] as const)),
      monoFontFamily: opt(str()),
      monoFontSize: opt(num()),
      leftSidebarOpen: opt(bool()),
      rightInspectorOpen: opt(bool()),
      rightInspectorWide: opt(bool()),
      minimap: opt(bool()),
      boardViewMode: opt(oneOf(['kanban', 'list'] as const)),
      boardShowTokens: opt(bool()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      const prefs: Record<string, unknown> = {}
      if (args.darkMode !== undefined) prefs.darkMode = args.darkMode
      if (args.monoFontFamily !== undefined) prefs.monoFontFamily = args.monoFontFamily
      if (args.monoFontSize !== undefined) prefs.monoFontSize = args.monoFontSize
      if (args.leftSidebarOpen !== undefined) prefs.leftSidebarOpen = args.leftSidebarOpen
      if (args.rightInspectorOpen !== undefined) prefs.rightInspectorOpen = args.rightInspectorOpen
      if (args.rightInspectorWide !== undefined) prefs.rightInspectorWide = args.rightInspectorWide
      if (args.minimap !== undefined) prefs.minimap = args.minimap
      if (args.boardViewMode !== undefined) prefs.boardViewMode = args.boardViewMode
      if (args.boardShowTokens !== undefined) prefs.boardShowTokens = args.boardShowTokens
      return jsonOut(
        await engine.control.ui(args.triggerId, {
          action: args.action,
          ...(args.path ? { path: args.path } : {}),
          ...(args.project ? { project: args.project } : {}),
          ...(args.startLine !== undefined ? { startLine: args.startLine } : {}),
          ...(args.endLine !== undefined ? { endLine: args.endLine } : {}),
          ...(args.cwd ? { cwd: args.cwd } : {}),
          ...(args.runCommand ? { runCommand: args.runCommand } : {}),
          ...(args.url ? { url: args.url } : {}),
          ...(args.server ? { server: args.server } : {}),
          ...(args.scope ? { scope: args.scope } : {}),
          ...(args.sourceRef ? { sourceRef: args.sourceRef } : {}),
          ...(args.targetRef ? { targetRef: args.targetRef } : {}),
          ...(args.compareMode ? { compareMode: args.compareMode } : {}),
          ...(args.label ? { label: args.label } : {}),
          ...(args.prUrl ? { prUrl: args.prUrl } : {}),
          ...(args.targets?.length ? { targets: args.targets } : {}),
          ...(args.ticketId ? { ticketId: args.ticketId } : {}),
          ...(args.openInspector !== undefined ? { openInspector: args.openInspector } : {}),
          ...(args.inspectorTab ? { inspectorTab: args.inspectorTab } : {}),
          ...(args.planRef ? { planRef: args.planRef } : {}),
          ...(args.section ? { section: args.section } : {}),
          ...(args.projectScope ? { projectScope: args.projectScope } : {}),
          ...(Object.keys(prefs).length > 0 ? { prefs } : {}),
        }),
      )
    },
  })

  const saBrief = defineTool({
    name: 'sa_brief',
    description:
      'Read a compact <=3KB code-built snapshot of current human-attention items, active tickets/plans, and recent outcomes.',
    parameters: obj({
      triggerId: str(),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(engine.control.brief(args.triggerId))
    },
  })

  const saDelta = defineTool({
    name: 'sa_delta',
    description:
      'Read incremental journal events and capped report summaries for one ticket since `sinceSeq` (cursor pagination).',
    parameters: obj({
      triggerId: str(),
      ticketId: str(),
      sinceSeq: opt(num()),
      limit: opt(num()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        engine.control.delta(args.triggerId, {
          ticketId: args.ticketId,
          ...(args.sinceSeq !== undefined ? { sinceSeq: args.sinceSeq } : {}),
          ...(args.limit !== undefined ? { limit: args.limit } : {}),
        }),
      )
    },
  })

  const saProposals = defineTool({
    name: 'sa_proposals',
    description:
      'List pending confirmation proposals (`list_pending`), or confirm/cancel a specific proposal by `proposalId` when the user responds in plain text or CLI.',
    parameters: obj({
      triggerId: str(),
      action: oneOf(['list_pending', 'confirm', 'cancel'] as const),
      proposalId: opt(str()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        await engine.control.proposals(args.triggerId, {
          action: args.action,
          ...(args.proposalId ? { proposalId: args.proposalId } : {}),
        }),
      )
    },
  })

  const saMemories = defineTool({
    name: 'sa_memories',
    description:
      'Inspect or manage SuperAgent layered memories (`list`, `read`, `save`, `delete`, `promote`, `dismiss_promotion`). Keys must be dot-namespaced (`git.*`, `verify.*`, `repo.*`, `workflow.*`, `env.*`, `style.*`, `product.*`, `plan.*`), `abstract` <= 100 chars, optional `content` <= 2000 chars.',
    parameters: obj({
      triggerId: str(),
      action: oneOf(['list', 'read', 'save', 'delete', 'promote', 'dismiss_promotion'] as const),
      id: opt(num()),
      horizon: opt(oneOf(['short', 'long'] as const)),
      scopeKind: opt(oneOf(['global', 'project', 'role', 'plan', 'worker'] as const)),
      scopeId: opt(str()),
      trust: opt(oneOf(['confirmed', 'note'] as const)),
      key: opt(str()),
      abstract: opt(str()),
      content: opt(str()),
      keyPrefix: opt(str()),
      query: opt(str()),
      includeArchived: opt(bool()),
      pendingPromotionOnly: opt(bool()),
      limit: opt(num()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        engine.control.memories(args.triggerId, {
          action: args.action,
          ...(args.id !== undefined ? { id: args.id } : {}),
          ...(args.horizon !== undefined ? { horizon: args.horizon } : {}),
          ...(args.scopeKind !== undefined ? { scopeKind: args.scopeKind } : {}),
          ...(args.scopeId !== undefined ? { scopeId: args.scopeId } : {}),
          ...(args.trust !== undefined ? { trust: args.trust } : {}),
          ...(args.key !== undefined ? { key: args.key } : {}),
          ...(args.abstract !== undefined ? { abstract: args.abstract } : {}),
          ...(args.content !== undefined ? { content: args.content } : {}),
          ...(args.keyPrefix !== undefined ? { keyPrefix: args.keyPrefix } : {}),
          ...(args.query !== undefined ? { query: args.query } : {}),
          ...(args.includeArchived !== undefined ? { includeArchived: args.includeArchived } : {}),
          ...(args.pendingPromotionOnly !== undefined
            ? { pendingPromotionOnly: args.pendingPromotionOnly }
            : {}),
          ...(args.limit !== undefined ? { limit: args.limit } : {}),
        }),
      )
    },
  })

  const saDebug = defineTool({
    name: 'sa_debug',
    description:
      'Read-only redacted SuperAgent diagnostics (replaces direct SQLite access): `doctor` (invariant & DB health checks), `journal` (global event stream), `triggers` (dropped/deduped/routed triggers), `queues` (effect/outbox backlog), `ticket` (full ticket bundle), `assignment` (run details + archive files), `archive` (paged redacted stderr.log/stream.jsonl/invocation.json/summary.json/context.json), `state` (plans/questions/proposals/deps/kv/cron), or `bundle` (redacted JSON/Markdown diagnostic report). Global actions require admin; ticket/assignment/archive allow ticket owners.',
    parameters: obj({
      triggerId: str(),
      action: oneOf([
        'doctor',
        'journal',
        'triggers',
        'queues',
        'ticket',
        'assignment',
        'archive',
        'state',
        'bundle',
      ] as const),
      kind: opt(str()),
      kindPrefix: opt(str()),
      ticketId: opt(str()),
      targetTriggerId: opt(str()),
      assignmentId: opt(str()),
      disposition: opt(str()),
      source: opt(str()),
      threadId: opt(str()),
      queue: opt(oneOf(['effect', 'outbox', 'all'] as const)),
      state: opt(oneOf(['pending', 'retrying', 'dead', 'all'] as const)),
      file: opt(
        oneOf([
          'stderr.log',
          'stream.jsonl',
          'invocation.json',
          'summary.json',
          'context.json',
        ] as const),
      ),
      tailLines: opt(num()),
      offset: opt(num()),
      limitBytes: opt(num()),
      section: opt(oneOf(['plans', 'questions', 'proposals', 'deps', 'kv', 'cron'] as const)),
      status: opt(str()),
      scope: opt(oneOf(['hub', 'ticket', 'plan'] as const)),
      ref: opt(str()),
      format: opt(oneOf(['json', 'markdown'] as const)),
      sinceMs: opt(num()),
      untilMs: opt(num()),
      afterSeq: opt(num()),
      limit: opt(num()),
      activityLimit: opt(num()),
      reportLimit: opt(num()),
      inputLimit: opt(num()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        await engine.control.debug(args.triggerId, {
          action: args.action,
          ...(args.kind !== undefined ? { kind: args.kind } : {}),
          ...(args.kindPrefix !== undefined ? { kindPrefix: args.kindPrefix } : {}),
          ...(args.ticketId !== undefined ? { ticketId: args.ticketId } : {}),
          ...(args.targetTriggerId !== undefined ? { triggerId: args.targetTriggerId } : {}),
          ...(args.assignmentId !== undefined ? { assignmentId: args.assignmentId } : {}),
          ...(args.disposition !== undefined ? { disposition: args.disposition } : {}),
          ...(args.source !== undefined ? { source: args.source } : {}),
          ...(args.threadId !== undefined ? { threadId: args.threadId } : {}),
          ...(args.queue !== undefined ? { queue: args.queue } : {}),
          ...(args.state !== undefined ? { state: args.state } : {}),
          ...(args.file !== undefined ? { file: args.file } : {}),
          ...(args.tailLines !== undefined ? { tailLines: args.tailLines } : {}),
          ...(args.offset !== undefined ? { offset: args.offset } : {}),
          ...(args.limitBytes !== undefined ? { limitBytes: args.limitBytes } : {}),
          ...(args.section !== undefined ? { section: args.section } : {}),
          ...(args.status !== undefined ? { status: args.status } : {}),
          ...(args.scope !== undefined ? { scope: args.scope } : {}),
          ...(args.ref !== undefined ? { ref: args.ref } : {}),
          ...(args.format !== undefined ? { format: args.format } : {}),
          ...(args.sinceMs !== undefined ? { sinceMs: args.sinceMs } : {}),
          ...(args.untilMs !== undefined ? { untilMs: args.untilMs } : {}),
          ...(args.afterSeq !== undefined ? { afterSeq: args.afterSeq } : {}),
          ...(args.limit !== undefined ? { limit: args.limit } : {}),
          ...(args.activityLimit !== undefined ? { activityLimit: args.activityLimit } : {}),
          ...(args.reportLimit !== undefined ? { reportLimit: args.reportLimit } : {}),
          ...(args.inputLimit !== undefined ? { inputLimit: args.inputLimit } : {}),
        }),
      )
    },
  })

  const saIntegrations = defineTool({
    name: 'sa_integrations',
    description:
      'Inspect or manage MCP servers (`mcps.yaml`) and `sa-ext/v1` plugins (`plugins.yaml`): `list`, `get`, `test`, `upsert` (requires confirmation), `delete` (requires confirmation), or `grant_access` (requires confirmation; enables an MCP server, adjusts accessMode, or grants it to a role). Never returns plaintext secrets.',
    parameters: obj({
      triggerId: str(),
      action: oneOf(['list', 'get', 'test', 'upsert', 'delete', 'grant_access'] as const),
      id: opt(str()),
      kind: opt(oneOf(['mcp', 'plugin'] as const)),
      name: opt(str()),
      enabled: opt(bool()),
      accessMode: opt(oneOf(['read_only', 'read_write'] as const)),
      grantToRole: opt(str()),
      reason: opt(str()),
      transport: opt(oneOf(['stdio', 'http'] as const)),
      command: opt(str()),
      args: opt(arr(str())),
      url: opt(str()),
      allowedTools: opt(arr(str())),
      blockedTools: opt(arr(str())),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        await engine.control.integrations(args.triggerId, {
          action: args.action,
          ...(args.id !== undefined ? { id: args.id } : {}),
          ...(args.kind !== undefined ? { kind: args.kind } : {}),
          ...(args.name !== undefined ? { name: args.name } : {}),
          ...(args.enabled !== undefined ? { enabled: args.enabled } : {}),
          ...(args.accessMode !== undefined ? { accessMode: args.accessMode } : {}),
          ...(args.grantToRole !== undefined ? { grantToRole: args.grantToRole } : {}),
          ...(args.reason !== undefined ? { reason: args.reason } : {}),
          ...(args.transport !== undefined ? { transport: args.transport } : {}),
          ...(args.command !== undefined ? { command: args.command } : {}),
          ...(args.args !== undefined ? { args: args.args } : {}),
          ...(args.url !== undefined ? { url: args.url } : {}),
          ...(args.allowedTools !== undefined ? { allowedTools: args.allowedTools } : {}),
          ...(args.blockedTools !== undefined ? { blockedTools: args.blockedTools } : {}),
        }),
      )
    },
  })

  const launchServerSchema = obj({
    name: str(),
    framework: opt(
      oneOf([
        'vite',
        'nextjs',
        'flutter',
        'node',
        'astro',
        'nuxt',
        'svelte',
        'cra',
        'custom',
      ] as const),
    ),
    command: str(),
    cwd: str(),
    port: num(),
    url: str(),
    readyPath: opt(str()),
    readyTimeoutMs: opt(num()),
  })

  const saPreview = defineTool({
    name: 'sa_preview',
    description:
      'Manage `.superagent/launch.json` dev servers (`status`, `detect`, `save_config` requires confirmation, `start` requires confirmation on first run, `stop`, `restart`, `logs`, `set_auto_verify`).',
    parameters: obj({
      triggerId: str(),
      action: oneOf([
        'status',
        'detect',
        'save_config',
        'start',
        'stop',
        'restart',
        'logs',
        'set_auto_verify',
      ] as const),
      project: opt(str()),
      workspaceRoot: opt(str()),
      server: opt(str()),
      autoVerify: opt(bool()),
      servers: opt(arr(launchServerSchema)),
      afterSeq: opt(num()),
      limit: opt(num()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        await engine.control.preview(args.triggerId, {
          action: args.action,
          ...(args.project !== undefined ? { project: args.project } : {}),
          ...(args.workspaceRoot !== undefined ? { workspaceRoot: args.workspaceRoot } : {}),
          ...(args.server !== undefined ? { server: args.server } : {}),
          ...(args.autoVerify !== undefined ? { autoVerify: args.autoVerify } : {}),
          ...(args.servers !== undefined
            ? {
                config: {
                  version: 1 as const,
                  autoVerify: args.autoVerify ?? true,
                  servers: args.servers,
                },
              }
            : {}),
          ...(args.afterSeq !== undefined ? { afterSeq: args.afterSeq } : {}),
          ...(args.limit !== undefined ? { limit: args.limit } : {}),
        }),
      )
    },
  })

  const previewScreenshot = defineTool({
    name: 'preview_screenshot',
    description:
      'Capture a headless browser screenshot and console summary of a running loopback preview URL configured in `.superagent/launch.json` for visual auto-verification.',
    parameters: obj({
      triggerId: str(),
      project: opt(str()),
      workspaceRoot: opt(str()),
      server: opt(str()),
      url: opt(str()),
      viewportWidth: opt(num()),
      viewportHeight: opt(num()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        await engine.control.preview(args.triggerId, {
          action: 'screenshot',
          ...(args.project !== undefined ? { project: args.project } : {}),
          ...(args.workspaceRoot !== undefined ? { workspaceRoot: args.workspaceRoot } : {}),
          ...(args.server !== undefined ? { server: args.server } : {}),
          ...(args.url !== undefined ? { url: args.url } : {}),
          ...(args.viewportWidth !== undefined ? { viewportWidth: args.viewportWidth } : {}),
          ...(args.viewportHeight !== undefined ? { viewportHeight: args.viewportHeight } : {}),
        }),
      )
    },
  })

  const previewConsoleLogs = defineTool({
    name: 'preview_console_logs',
    description:
      'Inspect browser console logs, warnings, and uncaught runtime errors on a configured loopback preview URL.',
    parameters: obj({
      triggerId: str(),
      project: opt(str()),
      workspaceRoot: opt(str()),
      server: opt(str()),
      url: opt(str()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        await engine.control.preview(args.triggerId, {
          action: 'console_logs',
          ...(args.project !== undefined ? { project: args.project } : {}),
          ...(args.workspaceRoot !== undefined ? { workspaceRoot: args.workspaceRoot } : {}),
          ...(args.server !== undefined ? { server: args.server } : {}),
          ...(args.url !== undefined ? { url: args.url } : {}),
        }),
      )
    },
  })

  const previewInteract = defineTool({
    name: 'preview_interact',
    description:
      'Interact with a configured loopback preview page (`click`, `fill`, `type`, `inspect_dom`, `evaluate`) to verify interactive UI flows.',
    parameters: obj({
      triggerId: str(),
      project: opt(str()),
      workspaceRoot: opt(str()),
      url: str(),
      action: oneOf(['click', 'fill', 'type', 'inspect_dom', 'evaluate'] as const),
      selector: opt(str()),
      value: opt(str()),
      expression: opt(str()),
      viewportWidth: opt(num()),
      viewportHeight: opt(num()),
    }),
    replay: 'safe',
    execute: async (args) => {
      if (!engine.control) return unavailable()
      return jsonOut(
        await engine.control.preview(args.triggerId, {
          action: 'interact',
          ...(args.project !== undefined ? { project: args.project } : {}),
          ...(args.workspaceRoot !== undefined ? { workspaceRoot: args.workspaceRoot } : {}),
          url: args.url,
          interactAction: args.action,
          ...(args.selector !== undefined ? { selector: args.selector } : {}),
          ...(args.value !== undefined ? { value: args.value } : {}),
          ...(args.expression !== undefined ? { expression: args.expression } : {}),
          ...(args.viewportWidth !== undefined ? { viewportWidth: args.viewportWidth } : {}),
          ...(args.viewportHeight !== undefined ? { viewportHeight: args.viewportHeight } : {}),
        }),
      )
    },
  })

  return [
    saProjects,
    saRoles,
    saExecutors,
    saSettings,
    saCron,
    saHooks,
    saTickets,
    saStatus,
    saBrief,
    saDelta,
    saPlans,
    saFiles,
    saUi,
    saProposals,
    saMemories,
    saIntegrations,
    saDebug,
    saPreview,
    previewScreenshot,
    previewConsoleLogs,
    previewInteract,
  ]
}
