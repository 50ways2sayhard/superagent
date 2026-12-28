// Dynamic Source bridge for `sa-ext/v1` external plugins.
// Enforces Hub-owned guidance (no untrusted text), namespaced IDs/threadIds,
// Hub-side sender allowlist/login mapping, and synchronous static artifactPatterns.
import type { PluginPolicySettings } from '../../../domain/integration.ts'
import type { Source } from '../../../domain/source.ts'
import type { ChannelAddress, Translation } from '../../../domain/trigger.ts'
import type { ImageAttachment } from '../../../hub/shared/images.ts'
import type {
  PluginArtifactPattern,
  PluginChannelEventParams,
} from '../../../protocol/extension.ts'

const MAX_ARTIFACT_PATTERNS = 20
const MAX_PATTERN_LENGTH = 256

export interface CompiledArtifactResolver {
  resolve(url: string): { threadId: string; url: string } | null
}

function applyTemplate(template: string, integrationId: string, match: RegExpExecArray): string {
  return template
    .replaceAll('$integrationId', integrationId)
    .replace(/\$([1-9])/g, (_, idx) => match[Number(idx)] ?? '')
}

export function compileArtifactPatterns(
  integrationId: string,
  patterns: readonly PluginArtifactPattern[] | undefined,
  log?: (entry: Record<string, unknown>) => void,
): CompiledArtifactResolver {
  const compiled: Array<{ re: RegExp; threadIdTemplate: string; urlTemplate?: string }> = []
  for (const p of (patterns ?? []).slice(0, MAX_ARTIFACT_PATTERNS)) {
    if (p.regex.length > MAX_PATTERN_LENGTH) {
      log?.({
        kind: 'plugin.artifact_pattern_skipped',
        integrationId,
        reason: 'pattern_too_long',
      })
      continue
    }
    try {
      compiled.push({
        re: new RegExp(p.regex),
        threadIdTemplate: p.threadIdTemplate,
        ...(p.urlTemplate ? { urlTemplate: p.urlTemplate } : {}),
      })
    } catch (err) {
      log?.({
        kind: 'plugin.artifact_pattern_skipped',
        integrationId,
        reason: 'invalid_regex',
        error: err instanceof Error ? err.message : String(err),
      })
    }
  }
  return {
    resolve(url: string) {
      for (const item of compiled) {
        const match = item.re.exec(url)
        if (!match) continue
        const threadId = applyTemplate(item.threadIdTemplate, integrationId, match).trim()
        if (!threadId) continue
        const resolvedUrl = item.urlTemplate
          ? applyTemplate(item.urlTemplate, integrationId, match).trim() || url
          : url
        return { threadId, url: resolvedUrl }
      }
      return null
    },
  }
}

export interface PluginChannelSourceEvent {
  source: string
  integrationId: string
  displayLabel?: string
  policy?: PluginPolicySettings
  defaultLogin?: string
  event: PluginChannelEventParams
  images?: ImageAttachment[]
}

export interface PluginSourceOptions {
  sourceName: string
  displayLabel?: string
  humanChannel?: boolean
  supportsStructuredQuestion?: boolean
  sendReply(
    integrationId: string,
    pluginAddress: Record<string, unknown>,
    body: string,
  ): Promise<void | { externalMessageId?: string }>
  resolveArtifact(url: string): { threadId: string; url: string } | null
}

export function pluginSource(opts: PluginSourceOptions): Source<PluginChannelSourceEvent> {
  const sourceName = opts.sourceName
  return {
    name: sourceName,
    capabilities: {
      humanChannel: opts.humanChannel ?? true,
      supportsStructuredQuestion: opts.supportsStructuredQuestion ?? false,
      isLocalGui: false,
    },
    translate(e): Translation {
      const ev = e.event
      const policy = e.policy
      const triggerId = `${sourceName}:${e.integrationId}:${ev.eventId}`

      if (ev.sender.isBot === true) {
        return { kind: 'filtered', reason: 'self', detail: 'ignored bot message', triggerId }
      }

      if (policy?.allowedSenders && policy.allowedSenders.length > 0) {
        if (!policy.allowedSenders.includes(ev.sender.id)) {
          return {
            kind: 'filtered',
            reason: 'out_of_scope',
            detail: `sender ${ev.sender.id} not in allowedSenders`,
            triggerId,
          }
        }
      }

      const text = (ev.text ?? '').trim()
      const hasImages = Boolean(e.images?.length)
      if (ev.kind === 'message' && !text && !hasImages) {
        return { kind: 'filtered', reason: 'unhandled', detail: 'empty message text', triggerId }
      }

      const label = (e.displayLabel ?? opts.displayLabel ?? sourceName).trim() || sourceName
      const login =
        policy?.senderLogins?.[ev.sender.id] ?? policy?.actorLogin ?? e.defaultLogin ?? ev.sender.id
      const threadId = `${sourceName}:${e.integrationId}:${ev.threadId}`
      const threadUrl =
        ev.threadUrl ||
        `ext://${sourceName}/${encodeURIComponent(e.integrationId)}/${encodeURIComponent(ev.threadId)}`
      const guidance = `This event arrived from the external "${label}" channel plugin (source: ${sourceName}). Replies are delivered back to the same external thread via the plugin. Keep replies concise and clear.`

      return {
        kind: 'trigger',
        trigger: {
          id: triggerId,
          source: sourceName,
          kind: ev.kind,
          threadId,
          threadUrl,
          guidance,
          inPlace: true,
          actor: { login, human: true },
          addressed: ev.addressed,
          text,
          channel: {
            source: sourceName,
            integrationId: e.integrationId,
            pluginAddress: ev.replyAddress,
          },
          meta: {
            integrationId: e.integrationId,
            externalEventId: ev.eventId,
            externalThreadId: ev.threadId,
            senderExternalId: ev.sender.id,
            ...(ev.sender.name ? { senderName: ev.sender.name } : {}),
            ...(ev.chatType ? { chatType: ev.chatType } : {}),
            ...(e.images?.length ? { images: e.images } : {}),
            ...(ev.meta ? { pluginMeta: ev.meta } : {}),
          },
        },
      }
    },
    send(address: ChannelAddress, body: string): Promise<void | { externalMessageId?: string }> {
      const integrationId = typeof address.integrationId === 'string' ? address.integrationId : ''
      if (!integrationId) {
        return Promise.reject(
          Object.assign(new Error(`missing integrationId for plugin source "${sourceName}"`), {
            status: 400,
            transient: false,
          }),
        )
      }
      const pluginAddress =
        address.pluginAddress &&
        typeof address.pluginAddress === 'object' &&
        !Array.isArray(address.pluginAddress)
          ? (address.pluginAddress as Record<string, unknown>)
          : {}
      return opts.sendReply(integrationId, pluginAddress, body)
    },
    resolveArtifact(url: string) {
      return opts.resolveArtifact(url)
    },
  }
}
