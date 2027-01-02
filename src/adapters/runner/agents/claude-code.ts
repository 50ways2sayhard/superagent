// Claude Code Adapter: one headless `claude -p` process per turn; continuity via --resume.
import { randomUUID } from 'node:crypto'
import { mkdirSync, writeFileSync } from 'node:fs'
import { cp, mkdir, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import {
  extractClaudeMaxBudgetUsdArg,
  extractClaudeMaxTurnsArg,
  extractClaudePermissionModeArg,
  type ClaudePermissionMode,
} from '../../../protocol/assignment.ts'
import { isReadOnlyContext, type AgentEvent, type AssignmentContext } from './adapter.ts'
import {
  CliAgent,
  REPORT_INSTRUCTIONS,
  classifyError,
  stripAnsi,
  type CliHandle,
  type TurnMode,
  type TurnReader,
} from './cli-agent.ts'
import {
  extractTodoItems,
  extractToolErrorDetail,
  extractToolInputSummary,
  extractToolOutputPreview,
  extractToolTarget,
} from './tool-summary.ts'

export interface ClaudeCodeOptions {
  bin?: string
  effort?: string
  permissionMode?: ClaudePermissionMode
  maxCostUsd?: number
  maxTurns?: number
  profileEnv?: Record<string, string>
  extraArgs?: string[]
}

function stripClaudePermissionFlags(args: readonly string[]): string[] {
  const out: string[] = []
  for (let i = 0; i < args.length; i++) {
    const token = args[i]
    if (token === '--permission-mode') {
      i++
      continue
    }
    if (token.startsWith('--permission-mode=') || token === '--dangerously-skip-permissions') {
      continue
    }
    out.push(token)
  }
  return out
}

export class ClaudeCodeAdapter extends CliAgent {
  kind = 'claude_code'
  effort?: string
  permissionMode?: ClaudePermissionMode
  maxCostUsd?: number
  maxTurns?: number
  extraArgs: string[]
  // Runs whose first result already carried `total_cost_usd` (per CliHandle, spans repair turns).
  private reportedCost = new WeakSet<CliHandle>()

  constructor(opts: ClaudeCodeOptions = {}) {
    super(opts.bin ?? 'claude', opts.profileEnv)
    this.effort = opts.effort
    this.permissionMode = opts.permissionMode
    this.maxCostUsd = opts.maxCostUsd
    this.maxTurns = opts.maxTurns
    this.extraArgs = opts.extraArgs ?? []
  }

  // Chosen here rather than read from init, so the Hub knows it even if the process dies early.
  protected newRef(): string {
    return randomUUID()
  }

  protected override async probeAuth(
    env: NodeJS.ProcessEnv,
  ): Promise<{ authStatus: 'authenticated' | 'unauthenticated' | 'unknown'; authDetail?: string }> {
    if (env.ANTHROPIC_API_KEY?.trim()) {
      return { authStatus: 'authenticated', authDetail: 'ANTHROPIC_API_KEY set' }
    }
    const res = await this.execProbe(['auth', 'status'], env, 4_000)
    if (res.timedOut) {
      return { authStatus: 'unknown', authDetail: 'auth status check timed out' }
    }
    const cleanOut = stripAnsi(res.stdout).trim()
    const cleanErr = stripAnsi(res.stderr).trim()
    if (cleanOut.startsWith('{')) {
      try {
        const parsed = JSON.parse(cleanOut) as { loggedIn?: unknown; authMethod?: unknown }
        if (typeof parsed.loggedIn === 'boolean') {
          if (parsed.loggedIn) {
            const method =
              typeof parsed.authMethod === 'string' && parsed.authMethod.trim()
                ? ` (${parsed.authMethod.trim()})`
                : ''
            return { authStatus: 'authenticated', authDetail: `logged in${method}` }
          }
          return {
            authStatus: 'unauthenticated',
            authDetail: 'not logged in (run `claude auth login`)',
          }
        }
      } catch {
        // Fall through to plain-text parsing.
      }
    }
    const combined = [cleanOut, cleanErr].filter(Boolean).join('\n')
    if (
      /unknown (?:command|subcommand|option)|unrecognized (?:command|subcommand|option)|invalid (?:command|option)/i.test(
        combined,
      )
    ) {
      return { authStatus: 'unknown' }
    }
    if (
      /not logged in|not authenticated|unauthenticated|logged out|please log in|login required/i.test(
        combined,
      )
    ) {
      return {
        authStatus: 'unauthenticated',
        authDetail: 'not logged in (run `claude auth login`)',
      }
    }
    if (res.ok && /\blogged in\b|\bauthenticated\b/i.test(combined)) {
      return { authStatus: 'authenticated', authDetail: 'CLI session active' }
    }
    return { authStatus: 'unknown' }
  }

  // Verified against claude 2.1.332: default CLAUDE_CODE_MAX_RETRIES=9 causes ~9-10 min hangs on
  // persistent 5xx errors (e.g. broken model or gateway). Capping to 2 allows brief blips to
  // recover while failing fast enough to notify the owning role/user.
  protected override env(_ctx: AssignmentContext, base: NodeJS.ProcessEnv): NodeJS.ProcessEnv {
    return base.CLAUDE_CODE_MAX_RETRIES === undefined
      ? { ...base, CLAUDE_CODE_MAX_RETRIES: '2' }
      : base
  }

  protected args(ctx: AssignmentContext, prompt: string, ref: string, mode: TurnMode): string[] {
    const readOnly = isReadOnlyContext(ctx) || ctx.permissionMode === 'plan'
    const contextDir = dirname(ctx.contextFile)
    const addDirs = [...new Set([contextDir, ...(ctx.extraDirs ?? []).filter(Boolean)])]
    const mcpConfigPath = ctx.debugMcp || ctx.externalMcps?.length ? writeMcpConfig(ctx) : undefined
    // Per-assignment `--permission-mode <mode>` and `--effort <level>` follow the Claude Code
    // 2.1.332 `-p --output-format stream-json` CLI contract (`--permission-mode plan` and
    // `--disallowedTools` verified on 2.1.311; live CLI smoke verification for per-turn
    // `--permission-mode`/`--effort` overrides across `--resume` turns awaits a non-sandbox
    // environment with `claude` installed).
    const effectiveEffort = ctx.effort ?? this.effort
    const effectivePermissionMode = ctx.permissionMode ?? this.permissionMode
    const effectiveExtraArgs = readOnly
      ? stripClaudePermissionFlags(this.extraArgs)
      : ctx.permissionMode
        ? stripClaudePermissionFlags(this.extraArgs)
        : this.permissionMode
          ? this.extraArgs.filter((token) => token !== '--dangerously-skip-permissions')
          : this.extraArgs
    const permissionArgs = readOnly
      ? ['--permission-mode', 'plan']
      : ctx.permissionMode
        ? ['--permission-mode', ctx.permissionMode]
        : effectivePermissionMode && extractClaudePermissionModeArg(this.extraArgs) === undefined
          ? ['--permission-mode', effectivePermissionMode]
          : []
    // Budget caps (`--max-budget-usd <usd>`, `--max-turns <n>`) follow the Claude Code 2.1.332
    // `-p --output-format stream-json` CLI contract (live CLI smoke verification for
    // `--max-budget-usd` / `--max-turns` still awaits a non-sandbox environment): on limit hit,
    // Claude emits a terminal `result` frame with `subtype: 'error_max_budget_usd'` or
    // `'error_max_turns'` (often with `is_error: false` and empty `result` text) alongside
    // `total_cost_usd`/`modelUsage`/`num_turns`.
    // Note: `--max-budget-usd` caps the single CLI invocation, while `total_cost_usd` in `result`
    // is session-cumulative across `--resume` (cumulative reporting verified on 2.1.311; Runner
    // subtracts the prior session baseline when checking per-run `maxCostUsd`).
    const budgetArgs = [
      ...(this.maxCostUsd !== undefined &&
      extractClaudeMaxBudgetUsdArg(effectiveExtraArgs) === undefined
        ? ['--max-budget-usd', String(this.maxCostUsd)]
        : []),
      ...(this.maxTurns !== undefined && extractClaudeMaxTurnsArg(effectiveExtraArgs) === undefined
        ? ['--max-turns', String(this.maxTurns)]
        : []),
    ]
    return [
      '-p',
      prompt,
      '--output-format',
      'stream-json',
      '--verbose',
      '--append-system-prompt',
      REPORT_INSTRUCTIONS,
      // Worktree tools move the session elsewhere, and a later --resume can no longer find it.
      // A reviewer also loses the file-editing tools: denied even under bypassPermissions
      // (checked against 2.1.311). Bash stays, so it can run checks; the shell is not sandboxed.
      '--disallowedTools',
      readOnly
        ? 'EnterWorktree,ExitWorktree,Edit,Write,NotebookEdit'
        : 'EnterWorktree,ExitWorktree',
      ...(ctx.skills?.length ? ['--plugin-dir', pluginPath(ctx)] : []),
      ...(mcpConfigPath ? ['--mcp-config', mcpConfigPath] : []),
      // The context file (and any verified external `@file` directories) sit outside the workspace;
      // headless runs cannot ask for permission to read them.
      ...addDirs.flatMap((d) => ['--add-dir', d]),
      ...(effectiveEffort ? ['--effort', effectiveEffort] : []),
      ...permissionArgs,
      ...budgetArgs,
      // Session continuity & branching (target CLI contract: claude 2.1.332; cumulative
      // `modelUsage`/`total_cost_usd` verified on 2.1.311; live CLI smoke verification for
      // `--fork-session` still awaits a non-sandbox environment with `claude` installed):
      // `--resume <parentRef> --fork-session` branches from `<parentRef>` into a new `session_id`
      // emitted on the `system/init` frame (captured into `h.ref` and emitted as a `session` event
      // below). Runner preserves the parent session's `priorSessionCostUsd`/`baselineCostUsd` on
      // forked launches so cumulative `total_cost_usd` cannot double-count or falsely trip
      // `maxCostUsd`, while recording the post-run baseline under the newly forked `session_id`.
      ...(mode === 'new'
        ? ['--session-id', ref]
        : mode === 'fork'
          ? ['--resume', ref, '--fork-session']
          : ['--resume', ref]),
      ...effectiveExtraArgs,
    ]
  }

  protected reader(h: CliHandle): TurnReader {
    let result: any = null
    let apiError = ''
    const reportedCost = this.reportedCost
    const redactVerbose = h.ctx.redactVerbose === true
    const toolNames = new Map<string, string>()
    return {
      line(msg): AgentEvent[] {
        if (msg.type === 'system' && msg.subtype === 'init' && msg.session_id) {
          h.ref = msg.session_id
          return [{ type: 'session', ref: msg.session_id }]
        }
        if (msg.type === 'assistant') {
          if (msg.is_api_error_message || msg.message?.model === '<synthetic>') {
            const text = (msg.message?.content ?? [])
              .filter((b: any) => b.type === 'text' && b.text)
              .map((b: any) => String(b.text))
              .join('\n')
              .trim()
            if (text) apiError = text
            return []
          }
          const out: AgentEvent[] = []
          for (const block of msg.message?.content ?? []) {
            if (block.type === 'thinking') {
              const thinkingText =
                !redactVerbose && typeof block.thinking === 'string' && block.thinking.trim()
                  ? block.thinking.trim()
                  : undefined
              out.push({ type: 'thinking', ...(thinkingText ? { text: thinkingText } : {}) })
            } else if (block.type === 'text' && block.text) {
              out.push({ type: 'text', text: block.text })
            } else if (block.type === 'tool_use' && typeof block.name === 'string' && block.name) {
              const callId = typeof block.id === 'string' && block.id ? block.id : undefined
              const target = extractToolTarget(block.name, block.input)
              const todos = extractTodoItems(block.name, block.input)
              const inputSummary = redactVerbose
                ? undefined
                : extractToolInputSummary(block.name, block.input)
              if (callId) toolNames.set(callId, block.name)
              out.push({
                type: 'tool',
                name: block.name,
                ...(callId ? { callId } : {}),
                ...(target ? { target } : {}),
                ...(todos ? { todos } : {}),
                ...(inputSummary ? { inputSummary } : {}),
              })
            }
          }
          return out
        }
        if (msg.type === 'user') {
          const out: AgentEvent[] = []
          for (const block of msg.message?.content ?? []) {
            if (
              block?.type !== 'tool_result' ||
              typeof block.tool_use_id !== 'string' ||
              !block.tool_use_id
            ) {
              continue
            }
            const ok = block.is_error !== true
            const name = toolNames.get(block.tool_use_id)
            const detail = ok ? undefined : extractToolErrorDetail(block.content)
            const rawPreview = redactVerbose
              ? undefined
              : extractToolOutputPreview(name ?? '', block.content)
            const output =
              rawPreview &&
              (ok || rawPreview.includes('\n') || rawPreview.length > (detail?.length ?? 0))
                ? rawPreview
                : undefined
            out.push({
              type: 'tool_result',
              callId: block.tool_use_id,
              ...(name ? { name } : {}),
              ok,
              ...(detail ? { detail } : {}),
              ...(output ? { output } : {}),
            })
          }
          return out
        }
        if (msg.type !== 'result') return []
        result = msg
        const isBudgetLimitSubtype =
          msg.subtype === 'error_max_turns' || msg.subtype === 'error_max_budget_usd'
        if (msg.is_error && !isBudgetLimitSubtype) return []
        // `modelUsage` is the running per-model session total (verified on claude 2.1.311): on a
        // resumed run it reports the whole session's spend, so it is cumulative. `result.usage`
        // covers only this process's calls; versions without modelUsage report it as per-call.
        // Only the first result of a run carries `total_cost_usd` in that case: on a --resume
        // (follow-up or report repair) it may itself be session-cumulative and would double-count.
        const models = (
          Object.values(msg.modelUsage ?? {}) as { inputTokens?: number; outputTokens?: number }[]
        ).filter((m) => m.inputTokens !== undefined || m.outputTokens !== undefined)
        if (!models.length && !msg.usage) return []
        const sum = (k: 'inputTokens' | 'outputTokens') =>
          models.reduce((t, m) => t + (m[k] ?? 0), 0)
        const cost =
          typeof msg.total_cost_usd === 'number' &&
          (models.length > 0 || (!h.ctx.resumeRef && !reportedCost.has(h)))
            ? { costUsd: msg.total_cost_usd }
            : {}
        if (cost.costUsd !== undefined) reportedCost.add(h)
        const turns =
          typeof msg.num_turns === 'number' && Number.isInteger(msg.num_turns) && msg.num_turns > 0
            ? { turns: msg.num_turns }
            : {}
        return [
          {
            type: 'usage',
            inputTokens: models.length ? sum('inputTokens') : (msg.usage?.input_tokens ?? 0),
            outputTokens: models.length ? sum('outputTokens') : (msg.usage?.output_tokens ?? 0),
            ...cost,
            ...(models.length ? { cumulative: true } : {}),
            ...turns,
          },
        ]
      },
      end(code, stderr) {
        if (result?.subtype === 'error_max_budget_usd' || result?.subtype === 'error_max_turns') {
          const detail = String(result.result ?? '').trim()
          const fallback =
            result.subtype === 'error_max_budget_usd'
              ? 'Budget limit exceeded: Claude Code reached --max-budget-usd'
              : 'Budget limit exceeded: Claude Code reached --max-turns'
          return {
            ok: false,
            error: {
              type: 'error',
              kind: 'environment',
              message: detail || fallback,
            },
          }
        }
        if (!result || result.is_error || code !== 0) {
          return {
            ok: false,
            error: classifyError(
              String(result?.result ?? '') ||
                apiError ||
                stderr.trim() ||
                `claude exited with ${code}`,
            ),
          }
        }
        return { ok: true, text: String(result.result ?? '') }
      },
    }
  }

  // Skills reach Claude Code as a throwaway plugin (§9.3, `--plugin-dir`): nothing is written into
  // the workspace, so the agent cannot commit them and the user's own config stays untouched.
  protected override async installSkills(ctx: AssignmentContext): Promise<void> {
    const root = pluginPath(ctx)
    await rm(root, { recursive: true, force: true })
    await Promise.all([
      mkdir(join(root, '.claude-plugin'), { recursive: true }),
      mkdir(join(root, 'skills'), { recursive: true }),
    ])
    await Promise.all([
      writeFile(
        join(root, '.claude-plugin', 'plugin.json'),
        JSON.stringify({ name: 'superagent', description: 'Skills pinned by SuperAgent' }),
      ),
      ...(ctx.skills ?? []).map((s) =>
        cp(s.dir, join(root, 'skills', s.name.replace(/\//g, '-')), { recursive: true }),
      ),
    ])
  }
}

function pluginPath(ctx: AssignmentContext): string {
  return join(
    ctx.archive?.dir ?? join(tmpdir(), 'superagent-plugins'),
    `plugin-${ctx.assignmentId}`,
  )
}

const DEFAULT_CLI_ENTRY = resolve(import.meta.dirname, '../../../../clients/cli/main.ts')

function writeMcpConfig(ctx: AssignmentContext): string {
  const dir = ctx.archive?.dir ?? join(tmpdir(), 'superagent-mcp')
  mkdirSync(dir, { recursive: true, mode: 0o700 })
  const filePath = join(dir, `mcp-${ctx.assignmentId}.json`)
  const mcpServers: Record<string, unknown> = {}
  if (ctx.debugMcp) {
    const cfg = ctx.debugMcp
    const cliEntry = cfg.cliEntry?.trim() || DEFAULT_CLI_ENTRY
    mcpServers['superagent-debug'] = {
      command: process.execPath,
      args: [cliEntry, 'mcp', '--hub', cfg.hubUrl],
      env: { SA_TOKEN: cfg.token },
    }
  }
  for (const srv of ctx.externalMcps ?? []) {
    if (srv.transport === 'stdio' && srv.command) {
      mcpServers[srv.id] = {
        command: srv.command,
        ...(srv.args?.length ? { args: srv.args } : {}),
        ...(srv.env && Object.keys(srv.env).length ? { env: srv.env } : {}),
      }
    } else if (srv.transport === 'http' && srv.url) {
      mcpServers[srv.id] = {
        type: 'http',
        url: srv.url,
        ...(srv.headers && Object.keys(srv.headers).length ? { headers: srv.headers } : {}),
      }
    }
  }
  writeFileSync(filePath, JSON.stringify({ mcpServers }, null, 2), { mode: 0o600 })
  return filePath
}
