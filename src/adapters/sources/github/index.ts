// GitHub Source: translation + scope, the comment Channel, and PR links as followable threads.
import type { Source } from '../../../domain/source.ts'
import type { ChannelAddress } from '../../../domain/trigger.ts'
import { threadId, translate, type GitHubEvent, type ScopeOptions } from './translate.ts'

export type { GitHubEvent } from './translate.ts'

// The REST surface the Source needs (GitHubRestClient in production, a fake in tests).
export interface GitHubPort {
  postComment(repo: string, number: number, body: string): Promise<void>
}

export interface GitHubSourceOptions extends ScopeOptions {
  client: GitHubPort
}

export function githubSource(opts: GitHubSourceOptions): Source<GitHubEvent> {
  return {
    name: 'github',
    translate: (event) => translate(event, opts),
    send: (address: ChannelAddress, body: string) =>
      opts.client.postComment(String(address.repo), Number(address.number), body),
    resolveArtifact(url) {
      const m = /^https:\/\/github\.com\/([^/]+\/[^/]+)\/pull\/(\d+)/.exec(url)
      if (!m) return null
      return {
        threadId: threadId(m[1], Number(m[2])),
        url: `https://github.com/${m[1]}/pull/${m[2]}`,
      }
    },
  }
}
