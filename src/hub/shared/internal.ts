// internal Source (§6.3), built into the Hub: work agents ask for. `emit` becomes a non-human
// Trigger that must pass the Policy rules like any other, carrying how deep in a chain of agent
// requests it is; `later` is a reminder fanned out to the ticket that set it, with no Eval.
// Replies go to the originating ticket's channel.
import type { Source, SourceEvent } from '../../domain/source.ts'
import type { ChannelAddress, Translation } from '../../domain/trigger.ts'

export type InternalEvent = SourceEvent & {
  source: 'internal'
  ticketId: string
  channel: ChannelAddress
} & (
    | { kind: 'emit'; key: string; topic: string; text: string; depth: number }
    | { kind: 'later'; key: string; about: string; at: number; depth: number }
  )

export function internalSource(): Source<InternalEvent> {
  return {
    name: 'internal',
    translate(e): Translation {
      if (e.kind === 'emit') {
        const id = `internal:${e.ticketId}:${e.key}`
        return {
          kind: 'trigger',
          trigger: {
            id,
            source: 'internal',
            kind: 'message',
            threadId: id,
            threadUrl: `superagent://${e.ticketId}/emit/${e.key}`,
            guidance: `Another agent, working on ticket ${e.ticketId}, asked for this work; what it needs is in the context file.`,
            actor: { login: `agent:${e.ticketId}`, human: false },
            addressed: null,
            text: e.text,
            channel: e.channel,
            origin: { ticketId: e.ticketId, depth: e.depth },
            meta: { topic: e.topic },
          },
        }
      }
      const at = new Date(e.at).toISOString()
      return {
        kind: 'trigger',
        trigger: {
          id: `internal:${e.ticketId}:later:${e.key}:${at}`,
          source: 'internal',
          kind: 'message',
          threadId: laterThread(e.ticketId),
          threadUrl: `superagent://reminder/${e.ticketId}/${e.key}`,
          guidance: '',
          actor: { login: `agent:${e.ticketId}`, human: false },
          addressed: null,
          text: e.about,
          channel: e.channel,
          followUpOf: e.ticketId,
          origin: { ticketId: e.ticketId, depth: e.depth },
          meta: { key: e.key },
        },
      }
    },
    // Replies travel on the originating ticket's channel.
    async send() {},
    resolveArtifact: () => null,
  }
}

export const laterThread = (ticketId: string) => `internal:later:${ticketId}`
