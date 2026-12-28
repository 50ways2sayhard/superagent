// Shared `notify_session` tool factory across Plan, Role, and Main sessions.
import { num, obj, oneOf, opt, str } from '@earendil-works/pi-schema'
import { defineTool, type ToolRegistration } from '@earendil-works/pi-durable'
import type { SessionTarget } from '../../../domain/integration.ts'

export interface NotifySessionArgs {
  target: SessionTarget
  topic: string
  title: string
  body: string
  dedupeKey?: string
}

export interface NotifySessionToolOptions {
  notifySession?: (args: NotifySessionArgs) => unknown
  description?: string
}

export function createNotifySessionTool(opts: NotifySessionToolOptions): ToolRegistration {
  return defineTool({
    name: 'notify_session',
    description:
      opts.description ??
      'Send a structured SessionNotice to another session (main, plan, or ticket).',
    parameters: obj({
      target: obj({
        kind: oneOf(['main', 'plan', 'ticket'] as const),
        planId: opt(num()),
        ticketId: opt(str()),
      }),
      topic: str(),
      title: str(),
      body: str(),
      dedupeKey: opt(str()),
    }),
    replay: 'safe',
    execute: async (args) => {
      const target: SessionTarget =
        args.target.kind === 'plan'
          ? { kind: 'plan', planId: Number(args.target.planId) }
          : args.target.kind === 'ticket'
            ? { kind: 'ticket', ticketId: String(args.target.ticketId ?? '') }
            : { kind: 'main' }
      const result = opts.notifySession
        ? opts.notifySession({
            target,
            topic: args.topic,
            title: args.title,
            body: args.body,
            dedupeKey: args.dedupeKey,
          })
        : { ok: false, error: 'notify_session unavailable' }
      return { output: [{ type: 'text', text: JSON.stringify(result) }] }
    },
  })
}
