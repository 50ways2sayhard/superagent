// GitHub webhook → Trigger translation and scope.
import type { Translation } from '../../../domain/trigger.ts'

export interface GitHubEvent {
  source: 'github'
  name: string
  // X-GitHub-Delivery: lets a webhook delivery be traced end to end.
  deliveryId?: string
  payload: any
}

export interface ScopeOptions {
  botLogin: string
  repos: string[]
}

export function translate(event: GitHubEvent, scope: ScopeOptions): Translation {
  const repo: string | undefined = event.payload?.repository?.full_name
  const inScope = !!repo && scope.repos.some((p) => matchRepo(p, repo))
  if (event.name === 'issue_comment' && event.payload.action === 'created') {
    const { issue, comment } = event.payload
    const id = `github:comment:${comment.id}`
    const url: string = comment.html_url
    if (!inScope)
      return { kind: 'filtered', reason: 'out_of_scope', detail: repo, triggerId: id, url }
    const login: string = comment.user.login
    if (login === scope.botLogin) return { kind: 'filtered', reason: 'self', triggerId: id, url }
    const text: string = comment.body ?? ''
    return {
      kind: 'trigger',
      trigger: {
        id,
        source: 'github',
        kind: 'message',
        threadId: threadId(repo!, issue.number),
        threadUrl: `https://github.com/${repo}/issues/${issue.number}`,
        guidance: `The request was made on ${`https://github.com/${repo}/issues/${issue.number}`}. Work on a branch, push it, and open a pull request when it is ready for review.`,
        scope: repo,
        actor: { login, human: comment.user.type !== 'Bot' },
        addressed: mentions(text, scope.botLogin) ? 'mention' : null,
        text,
        channel: { source: 'github', repo, number: issue.number },
        meta: { title: issue.title, url, ...delivery(event) },
      },
    }
  }
  if (event.name === 'pull_request' && event.payload.action === 'closed') {
    const { pull_request: pr, sender } = event.payload
    const id = `github:pull:${repo}#${pr.number}:closed:${pr.closed_at}`
    if (!inScope)
      return {
        kind: 'filtered',
        reason: 'out_of_scope',
        detail: repo,
        triggerId: id,
        url: pr.html_url,
      }
    return {
      kind: 'trigger',
      trigger: {
        id,
        source: 'github',
        kind: 'thread_closed',
        threadId: threadId(repo!, pr.number),
        threadUrl: `https://github.com/${repo}/pull/${pr.number}`,
        guidance: '',
        scope: repo,
        actor: { login: sender.login, human: sender.type !== 'Bot' },
        addressed: null,
        text: '',
        channel: { source: 'github', repo, number: pr.number },
        meta: { title: pr.title, url: pr.html_url, merged: pr.merged === true, ...delivery(event) },
      },
    }
  }
  return { kind: 'filtered', reason: 'unhandled', detail: `${event.name}.${event.payload?.action}` }
}

function delivery(event: GitHubEvent): { delivery?: string } {
  return event.deliveryId ? { delivery: event.deliveryId } : {}
}

// Issues and PRs share a number space, so one thread id covers both.
export function threadId(repo: string, number: number): string {
  return `github:${repo}#${number}`
}

function matchRepo(pattern: string, repo: string): boolean {
  if (pattern.endsWith('/*')) return repo.startsWith(pattern.slice(0, -1))
  return pattern === repo
}

function mentions(text: string, login: string): boolean {
  return new RegExp(`(^|[^\\w-])@${login}(?![\\w-])`, 'i').test(text)
}
