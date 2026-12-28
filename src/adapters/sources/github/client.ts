// Thin GitHub REST client used by the GitHub Source's Channel. Errors carry `status` so the Outbox can classify them.
import type { GitHubPort } from './index.ts'

export const DEFAULT_GITHUB_TIMEOUT_MS = 15_000

export interface GitHubRestClientOptions {
  timeoutMs?: number
}

export class GitHubRestClient implements GitHubPort {
  token: string
  timeoutMs: number
  constructor(token: string, opts: GitHubRestClientOptions = {}) {
    this.token = token
    this.timeoutMs = opts.timeoutMs ?? DEFAULT_GITHUB_TIMEOUT_MS
  }

  async postComment(repo: string, number: number, body: string): Promise<void> {
    const res = await fetch(`https://api.github.com/repos/${repo}/issues/${number}/comments`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${this.token}`,
        accept: 'application/vnd.github+json',
        'content-type': 'application/json',
      },
      body: JSON.stringify({ body }),
      ...(this.timeoutMs > 0 ? { signal: AbortSignal.timeout(this.timeoutMs) } : {}),
    })
    if (!res.ok)
      throw Object.assign(new Error(`GitHub ${res.status}: ${await res.text()}`), {
        status: res.status,
      })
  }
}
