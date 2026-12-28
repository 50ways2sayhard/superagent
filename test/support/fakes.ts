import { join } from 'node:path'
import type { GitHubPort, GitHubEvent } from '../../src/adapters/sources/github/index.ts'
import { cliSource } from '../../src/adapters/sources/cli.ts'
import { guiSource } from '../../src/adapters/sources/gui.ts'
import type { MainSession, Candidate, Route } from '../../src/hub/session/main-session.ts'
import type {
  AgentAdapter,
  AgentEvent,
  AssignmentContext,
  SessionHandle,
} from '../../src/adapters/runner/agents/adapter.ts'
import { tempDir } from './tmp.ts'

export const defaultClientSources = () => [
  (deliver: (thread: string, body: string) => void) => cliSource({ deliver }),
  (deliver: (thread: string, body: string) => void) => guiSource({ deliver }),
]

export function tempDbPath(): string {
  return join(tempDir('sa-test-'), 'hub.db')
}

export class FakeGitHub implements GitHubPort {
  comments: { repo: string; number: number; body: string }[] = []
  failNext = 0
  failStatus = 502
  async postComment(repo: string, number: number, body: string): Promise<void> {
    if (this.failNext > 0) {
      this.failNext--
      throw Object.assign(new Error(`${this.failStatus} from GitHub`), { status: this.failStatus })
    }
    this.comments.push({ repo, number, body })
  }
}

export class AcceptAllMainSession implements MainSession {
  seen: Candidate[] = []
  async route(candidates: Candidate[]): Promise<Route[]> {
    this.seen.push(...candidates)
    return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
  }
}

let seq = 1000
export function issueComment(opts: {
  repo?: string
  issue?: number
  user?: string
  body: string
  commentId?: number
}): GitHubEvent {
  const commentId = opts.commentId ?? seq++
  return {
    source: 'github',
    name: 'issue_comment',
    payload: {
      action: 'created',
      repository: { full_name: opts.repo ?? 'acme/app' },
      issue: { number: opts.issue ?? 123, title: 'Bug in parser' },
      comment: {
        id: commentId,
        body: opts.body,
        user: { login: opts.user ?? 'alice', type: 'User' },
        html_url: `https://github.com/${opts.repo ?? 'acme/app'}/issues/${opts.issue ?? 123}#issuecomment-${commentId}`,
      },
    },
  }
}

// Agent boundary fake: each start() plays a script of normalized events.
export class ScriptedAgent implements AgentAdapter {
  kind = 'fake'
  starts: AssignmentContext[] = []
  script: (ctx: AssignmentContext, n: number) => AgentEvent[]
  constructor(script: (ctx: AssignmentContext, n: number) => AgentEvent[]) {
    this.script = script
  }
  async start(ctx: AssignmentContext): Promise<SessionHandle> {
    this.starts.push(ctx)
    return { ref: ctx.resumeRef ?? `sess-${this.starts.length}`, ctx, n: this.starts.length }
  }
  async *events(h: SessionHandle): AsyncIterable<AgentEvent> {
    yield* this.script(h.ctx as AssignmentContext, h.n as number)
  }
  cancels: string[] = []
  async cancel(h: SessionHandle): Promise<void> {
    this.cancels.push(h.ref)
  }
}

export const readyWithPr = (url: string) => (): AgentEvent[] => [
  { type: 'text', text: 'working' },
  { type: 'report', status: 'ready', summary: 'Fixed the parser', pr: url },
  { type: 'turn_end' },
]

export function pullClosed(opts: {
  repo?: string
  number: number
  merged?: boolean
  user?: string
}): GitHubEvent {
  const repo = opts.repo ?? 'acme/app'
  return {
    source: 'github',
    name: 'pull_request',
    payload: {
      action: 'closed',
      repository: { full_name: repo },
      pull_request: {
        number: opts.number,
        title: 'Fix parser',
        merged: opts.merged ?? true,
        closed_at: '2026-11-04T10:00:00Z',
        html_url: `https://github.com/${repo}/pull/${opts.number}`,
      },
      sender: { login: opts.user ?? 'alice', type: 'User' },
    },
  }
}
