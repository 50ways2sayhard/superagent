// GUI Source (§8, G7): turns GUI `instruct` / `reply` actions into normal explicit Triggers.
import type { Source } from '../../domain/source.ts'
import type { ChannelAddress, Translation } from '../../domain/trigger.ts'
import type {
  ClaudePermissionMode,
  CodexSandboxPolicy,
  ThinkingLevel,
} from '../../protocol/assignment.ts'
import type { ExternalIssueRef } from '../../protocol/external-issues.ts'
import type { AttachedFile } from '../../hub/shared/files.ts'
import type { ImageAttachment } from '../../hub/shared/images.ts'

export const MAIN_CONVERSATION_THREAD = 'gui:main'

export interface GuiEvent {
  source: 'gui'
  kind: 'instruct' | 'reply'
  requestId: string
  login: string
  text: string
  mode?: 'work' | 'plan'
  scope?: string
  role?: string
  dependsOn?: string[]
  startMode?: 'immediate' | 'backlog'
  externalIssue?: ExternalIssueRef
  permissionMode?: ClaudePermissionMode | null
  sandboxPolicy?: CodexSandboxPolicy | null
  effort?: ThinkingLevel | null
  thread?: string
  replyToId?: number
  replyTo?: { id: number; author: string; preview: string }
  fork?: boolean
  to?: string
  clientSessionId?: string
  files?: AttachedFile[]
  images?: ImageAttachment[]
}

export interface GuiSourceOptions {
  deliver(thread: string, body: string): void
}

export function guiSource(opts: GuiSourceOptions): Source<GuiEvent> {
  return {
    name: 'gui',
    translate(e): Translation {
      if (!/^[A-Za-z0-9._-]{1,100}$/.test(String(e.requestId)))
        return { kind: 'filtered', reason: 'unhandled', detail: 'bad request id' }
      if (e.kind === 'reply' && !e.thread?.startsWith('gui:'))
        return { kind: 'filtered', reason: 'unhandled', detail: 'reply without a gui thread' }
      const thread = e.kind === 'instruct' ? `gui:${e.requestId}` : e.thread!
      const url = `superagent://${thread}`
      return {
        kind: 'trigger',
        trigger: {
          id: `gui:${e.kind}:${e.requestId}`,
          source: 'gui',
          kind: 'message',
          threadId: thread,
          threadUrl: url,
          guidance:
            'The instruction was sent from the SuperAgent GUI main session, and your report goes back there. ' +
            'Do the work in the current directory, which may start empty; there is no branch to push or pull request to open unless the request asks for one.',
          inPlace: true,
          ...(e.scope ? { scope: e.scope } : {}),
          actor: { login: e.login, human: true },
          addressed: 'direct',
          text: String(e.text ?? ''),
          channel: { source: 'gui', thread },
          meta: {
            url: `${url}#${e.requestId}`,
            ...(e.mode ? { mode: e.mode } : {}),
            ...(e.role ? { role: e.role } : {}),
            ...(e.dependsOn?.length ? { dependsOn: e.dependsOn } : {}),
            ...(e.startMode ? { startMode: e.startMode } : {}),
            ...(e.externalIssue ? { externalIssue: e.externalIssue } : {}),
            ...(e.permissionMode !== undefined ? { permissionMode: e.permissionMode } : {}),
            ...(e.sandboxPolicy !== undefined ? { sandboxPolicy: e.sandboxPolicy } : {}),
            ...(e.effort !== undefined ? { effort: e.effort } : {}),
            ...(typeof e.replyToId === 'number' ? { replyToId: e.replyToId } : {}),
            ...(e.replyTo ? { replyTo: e.replyTo } : {}),
            ...(e.fork ? { fork: true } : {}),
            ...(e.to ? { to: e.to } : {}),
            ...(e.clientSessionId ? { clientSessionId: e.clientSessionId } : {}),
            ...(e.files?.length ? { files: e.files } : {}),
            ...(e.images?.length ? { images: e.images } : {}),
          },
        },
      }
    },
    async send(address: ChannelAddress, body: string) {
      opts.deliver(String(address.thread), body)
    },
    resolveArtifact: () => null,
  }
}
