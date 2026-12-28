// pi Adapter: `pi --mode json` per turn (events per docs/json.md); we choose the session id so a
// later run reopens it with the same `--session-id`. Verified against pi 1.5.0
// (@earendil-works/pi-coding-agent). Any provider pi supports, including private OpenAI-compatible
// endpoints configured in pi's models.json — the reason pi runs on company machines (§16.3).
import { randomUUID } from 'node:crypto'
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
  extraArgs?: string[]
}

export class PiAdapter extends CliAgent {
  kind = 'pi'
  o: PiOptions

  constructor(opts: PiOptions = {}) {
    super(opts.bin ?? 'pi')
    this.o = opts
  }

  protected newRef(): string {
    return `sa-${randomUUID()}`
  }

  protected args(ctx: AssignmentContext, prompt: string, ref: string, mode: TurnMode): string[] {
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
      ...(this.o.thinkingLevel ? ['--thinking', this.o.thinkingLevel] : []),
      // pi loads Skills from paths given on the command line; nothing goes into the workspace.
      ...(ctx.skills ?? []).flatMap((s) => ['--skill', s.dir]),
      // A reviewer reads only (`--exclude-tools` checked against pi 1.5.0); bash stays for checks.
      ...(isReadOnlyContext(ctx) ? ['--exclude-tools', 'edit,write'] : []),
      ...(this.o.extraArgs ?? []),
      mode === 'new' ? withInstructions(prompt) : prompt,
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
