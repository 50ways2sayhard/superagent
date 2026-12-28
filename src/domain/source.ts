// Source port (§0.1): one implementation per Source kind, e.g. GitHub, Feishu, cron.
import type { ChannelAddress, Translation } from './trigger.ts'

export interface SourceEvent {
  source: string
}

export interface SourceCapabilities {
  humanChannel?: boolean
  supportsStructuredQuestion?: boolean
  isLocalGui?: boolean
}

export interface Source<E extends SourceEvent = SourceEvent> {
  name: string
  capabilities?: SourceCapabilities
  // Native event → Trigger, or filtered with a reason (scope, self, unhandled type).
  translate(event: E): Translation
  // Outbound Channel: deliver a reply. Errors carry an HTTP-like `status` when known.
  send(address: ChannelAddress, body: string): Promise<void | { externalMessageId?: string }>
  // A work artifact an agent reported (e.g. a PR URL) as a thread the Ticket should follow.
  resolveArtifact(url: string): { threadId: string; url: string } | null
}
