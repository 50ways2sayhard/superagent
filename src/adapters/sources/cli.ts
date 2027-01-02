// CLI Source (built into the Hub, behind the client API): tasks and follow-ups typed into `superagent`, and the replies that go back to it. The
// client authenticates to the Hub, so the actor is a verified login, not a claim (§1 principle 2).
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

export interface CliEvent {
  source: 'cli'
  kind: 'ask' | 'reply'
  // Client-chosen, so a retried request is a duplicate rather than a second task.
  requestId: string
  login: string
  text: string
  // Optional project / repository scope for filtering and placement.
  scope?: string
  // Optional explicit role, prerequisite ticket IDs, and start mode (E9).
  role?: string
  dependsOn?: string[]
  startMode?: 'immediate' | 'backlog'
  externalIssue?: ExternalIssueRef
  // Optional per-session permission mode, sandbox policy, and effort overrides (null clears on reply).
  permissionMode?: ClaudePermissionMode | null
  sandboxPolicy?: CodexSandboxPolicy | null
  effort?: ThinkingLevel | null
  // reply only: the thread the Ticket started on.
  thread?: string
  to?: string
  files?: AttachedFile[]
  images?: ImageAttachment[]
}

export interface CliSourceOptions {
  // Stores a reply for the client to pick up.
  deliver(thread: string, body: string): void
}

export function cliSource(opts: CliSourceOptions): Source<CliEvent> {
  return {
    name: 'cli',
    translate(e): Translation {
      if (!/^[A-Za-z0-9._-]{1,100}$/.test(String(e.requestId)))
        return { kind: 'filtered', reason: 'unhandled', detail: 'bad request id' }
      if (e.kind === 'reply' && !e.thread?.startsWith('cli:'))
        return { kind: 'filtered', reason: 'unhandled', detail: 'reply without a cli thread' }
      const thread = e.kind === 'ask' ? `cli:${e.requestId}` : e.thread!
      const url = `superagent://${thread}`
      return {
        kind: 'trigger',
        trigger: {
          id: `cli:${e.kind}:${e.requestId}`,
          source: 'cli',
          kind: 'message',
          threadId: thread,
          threadUrl: url,
          guidance:
            'The request was typed into the superagent command line, and your report goes back there. ' +
            'Do the work in the current directory, which may start empty; there is no branch to push or pull request to open unless the request asks for one.',
          inPlace: true,
          ...(e.scope ? { scope: e.scope } : {}),
          actor: { login: e.login, human: true },
          addressed: 'direct',
          text: String(e.text ?? ''),
          channel: { source: 'cli', thread },
          meta: {
            url: `${url}#${e.requestId}`,
            ...(e.role ? { role: e.role } : {}),
            ...(e.dependsOn?.length ? { dependsOn: e.dependsOn } : {}),
            ...(e.startMode ? { startMode: e.startMode } : {}),
            ...(e.externalIssue ? { externalIssue: e.externalIssue } : {}),
            ...(e.permissionMode !== undefined ? { permissionMode: e.permissionMode } : {}),
            ...(e.sandboxPolicy !== undefined ? { sandboxPolicy: e.sandboxPolicy } : {}),
            ...(e.effort !== undefined ? { effort: e.effort } : {}),
            ...(e.to ? { to: e.to } : {}),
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
