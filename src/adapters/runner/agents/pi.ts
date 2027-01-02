// pi Adapter: `pi --mode json` per turn (events per docs/json.md); we choose the session id so a
// later run reopens it with the same `--session-id`. Verified against pi 1.5.0
// (@earendil-works/pi-coding-agent). Any provider pi supports, including private OpenAI-compatible
// endpoints configured in pi's models.json — the reason pi runs on company machines (§16.3).
import { randomUUID } from 'node:crypto'
import { existsSync, readFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { isReadOnlyContext, type AgentEvent, type AssignmentContext } from './adapter.ts'
import {
  CliAgent,
  classifyError,
  withInstructions,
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

export interface PiOptions {
  bin?: string
  provider?: string
  model?: string
  thinkingLevel?: string
  sessionDir?: string
  profileEnv?: Record<string, string>
  extraArgs?: string[]
}

export class PiAdapter extends CliAgent {
  kind = 'pi'
  o: PiOptions

  constructor(opts: PiOptions = {}) {
    super(opts.bin ?? 'pi', opts.profileEnv)
    this.o = opts
  }

  protected newRef(): string {
    return `sa-${randomUUID()}`
  }

  protected override async probeAuth(
    env: NodeJS.ProcessEnv,
  ): Promise<{ authStatus: 'authenticated' | 'unauthenticated' | 'unknown'; authDetail?: string }> {
    const home = env.HOME?.trim() || homedir()
    const rawAgentDir = env.SA_PI_AGENT_DIR?.trim()
    const agentDir = rawAgentDir
      ? rawAgentDir === '~'
        ? home
        : rawAgentDir.startsWith('~/') || rawAgentDir.startsWith('~\\')
          ? join(home, rawAgentDir.slice(2))
          : rawAgentDir
      : join(home, '.pi', 'agent')
    const modelsPath = join(agentDir, 'models.json')
    if (existsSync(modelsPath)) {
      try {
        const parsed = JSON.parse(readFileSync(modelsPath, 'utf8')) as {
          providers?: Record<string, { baseUrl?: string; models?: { id?: string }[] }>
        }
        const providers = Object.entries(parsed.providers ?? {}).filter(([, cfg]) => !!cfg?.baseUrl)
        if (providers.length > 0) {
          return {
            authStatus: 'authenticated',
            authDetail: '~/.pi/agent/models.json configured',
          }
        }
      } catch {
        return {
          authStatus: 'unknown',
          authDetail: '~/.pi/agent/models.json could not be parsed',
        }
      }
    }
    if (env.ANTHROPIC_API_KEY?.trim()) {
      return { authStatus: 'authenticated', authDetail: 'ANTHROPIC_API_KEY set' }
    }
    if (env.OPENAI_API_KEY?.trim()) {
      return { authStatus: 'authenticated', authDetail: 'OPENAI_API_KEY set' }
    }
    return {
      authStatus: 'unauthenticated',
      authDetail: 'no provider configured in ~/.pi/agent/models.json or API key env',
    }
  }

  protected args(ctx: AssignmentContext, prompt: string, ref: string, mode: TurnMode): string[] {
    // Per-assignment `--thinking <level>` and read-only `--exclude-tools edit,write` follow the
    // pi 1.5.0 (@earendil-works/pi-coding-agent) CLI contract across initial and `--session-id`
    // resumed turns.
    const effectiveThinking = ctx.effort ?? this.o.thinkingLevel
    const readOnly =
      isReadOnlyContext(ctx) || ctx.permissionMode === 'plan' || ctx.sandboxPolicy === 'read-only'
    return [
      '--mode',
      'json',
      // Without it, print/json modes skip project skills and project config (docs/security.md).
      '--approve',
      '--session-id',
      ref,
      ...(this.o.sessionDir ? ['--session-dir', this.o.sessionDir] : []),
      ...(this.o.provider ? ['--provider', this.o.provider] : []),
      ...(this.o.model ? ['--model', this.o.model] : []),
      ...(effectiveThinking ? ['--thinking', effectiveThinking] : []),
      // pi loads Skills from paths given on the command line; nothing goes into the workspace.
      ...(ctx.skills ?? []).flatMap((s) => ['--skill', s.dir]),
      // A reviewer reads only (`--exclude-tools` checked against pi 1.5.0); bash stays for checks.
      ...(readOnly ? ['--exclude-tools', 'edit,write'] : []),
      ...(this.o.extraArgs ?? []),
      mode === 'new' || mode === 'fork' ? withInstructions(prompt) : prompt,
    ]
  }

  protected reader(h: CliHandle): TurnReader {
    let lastText = ''
    let failure: string | undefined
    const redactVerbose = h.ctx.redactVerbose === true
    return {
      line(msg): AgentEvent[] {
        if (msg.type === 'message_update' && msg.assistantMessageEvent?.type === 'thinking_start') {
          return [{ type: 'thinking' }]
        }
        if (msg.type === 'message_update' && msg.assistantMessageEvent?.type === 'thinking_end') {
          const text =
            !redactVerbose &&
            typeof msg.assistantMessageEvent.content === 'string' &&
            msg.assistantMessageEvent.content.trim()
              ? msg.assistantMessageEvent.content.trim()
              : undefined
          return text ? [{ type: 'thinking', text }] : []
        }
        if (
          msg.type === 'tool_execution_start' &&
          typeof msg.toolName === 'string' &&
          msg.toolName
        ) {
          const callId =
            typeof msg.toolCallId === 'string' && msg.toolCallId ? msg.toolCallId : undefined
          const target = extractToolTarget(msg.toolName, msg.args)
          const todos = extractTodoItems(msg.toolName, msg.args)
          const inputSummary = redactVerbose
            ? undefined
            : extractToolInputSummary(msg.toolName, msg.args)
          return [
            {
              type: 'tool',
              name: msg.toolName,
              ...(callId ? { callId } : {}),
              ...(target ? { target } : {}),
              ...(todos ? { todos } : {}),
              ...(inputSummary ? { inputSummary } : {}),
            },
          ]
        }
        if (
          msg.type === 'tool_execution_end' &&
          typeof msg.toolCallId === 'string' &&
          msg.toolCallId
        ) {
          const ok = msg.isError !== true
          const name = typeof msg.toolName === 'string' && msg.toolName ? msg.toolName : undefined
          const detail = ok ? undefined : extractToolErrorDetail(msg.result)
          const rawPreview = redactVerbose
            ? undefined
            : extractToolOutputPreview(name ?? '', msg.result)
          const output =
            rawPreview &&
            (ok || rawPreview.includes('\n') || rawPreview.length > (detail?.length ?? 0))
              ? rawPreview
              : undefined
          const durationMs =
            typeof msg.durationMs === 'number' && Number.isFinite(msg.durationMs)
              ? msg.durationMs
              : undefined
          return [
            {
              type: 'tool_result',
              callId: msg.toolCallId,
              ...(name ? { name } : {}),
              ok,
              ...(durationMs !== undefined ? { durationMs } : {}),
              ...(detail ? { detail } : {}),
              ...(output ? { output } : {}),
            },
          ]
        }
        if (msg.type !== 'message_end' || msg.message?.role !== 'assistant') return []
        const m = msg.message
        const out: AgentEvent[] = []
        if (!redactVerbose) {
          const thinkingText = (m.content ?? [])
            .filter(
              (b: any) =>
                b.type === 'thinking' && typeof b.thinking === 'string' && b.thinking.trim(),
            )
            .map((b: any) => String(b.thinking).trim())
            .join('\n')
          if (thinkingText) out.push({ type: 'thinking', text: thinkingText })
        }
        const text = (m.content ?? [])
          .filter((b: any) => b.type === 'text')
          .map((b: any) => b.text)
          .join('')
        if (text) {
          lastText = text
          out.push({ type: 'text', text })
        }
        if (m.usage) {
          const cost = m.usage.cost?.total
          out.push({
            type: 'usage',
            inputTokens: m.usage.input ?? 0,
            outputTokens: m.usage.output ?? 0,
            ...(typeof cost === 'number' ? { costUsd: cost } : {}),
          })
        }
        // pi exits 0 in json mode even when the model call failed: the stop reason says so.
        if (m.stopReason === 'error' || m.stopReason === 'aborted')
          failure = m.errorMessage ?? `stopped: ${m.stopReason}`
        return out
      },
      end(code, stderr) {
        if (failure || code !== 0)
          return {
            ok: false,
            error: classifyError(failure ?? (stderr.trim() || `pi exited with ${code}`)),
          }
        return { ok: true, text: lastText }
      },
    }
  }
}
