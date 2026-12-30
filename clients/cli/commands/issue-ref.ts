// Shared external issue resolution and prompt formatting helpers for CLI commands.
import {
  type ExternalIssueItem,
  type ExternalIssueRef,
  parseIssueReferenceString,
} from '../../../src/protocol/external-issues.ts'
import { type Client, UsageError } from '../client.ts'

export function buildExternalIssuePrompt(
  issue: ExternalIssueItem,
  extraInstructions?: string,
): string {
  const providerLabel = issue.provider === 'github' ? 'GitHub' : 'Linear'
  const safeTitle = issue.title
    .replace(/[\r\n]+/g, ' ')
    .trim()
    .slice(0, 300)
  const lines = [
    `Work on ${providerLabel} issue ${issue.identifier}: ${safeTitle}`,
    `Issue URL: ${issue.url}`,
  ]
  if (issue.repo) {
    lines.push(`Repository: ${issue.repo}`)
  }
  if (issue.teamKey) {
    lines.push(`Team: ${issue.teamKey}`)
  }
  if (issue.labels.length > 0) {
    lines.push(`Labels: ${issue.labels.join(', ')}`)
  }
  if (issue.priority) {
    lines.push(`Priority: ${issue.priority}`)
  }
  const extra = extraInstructions?.trim()
  if (extra) {
    lines.push('', 'Additional instructions:', extra)
  }
  return lines.join('\n')
}

export function toExternalIssueRef(issue: ExternalIssueItem): ExternalIssueRef {
  return {
    provider: issue.provider,
    identifier: issue.identifier,
    url: issue.url,
    title: issue.title,
  }
}

export async function resolveExternalIssueByRef(
  api: Client,
  rawRef: string,
  opts: { project?: string; refresh?: boolean } = {},
): Promise<ExternalIssueItem> {
  const parsed = parseIssueReferenceString(rawRef)
  if (!parsed) {
    throw new UsageError(
      `invalid issue reference "${rawRef}" (expected e.g. ENG-142, owner/repo#418, #418, or a GitHub/Linear issue URL)`,
    )
  }
  const res = await api.call<{ issue?: ExternalIssueItem }>('issues/detail', {
    ref: rawRef.trim(),
    source: parsed.provider,
    ...(opts.project ? { project: opts.project } : {}),
    ...(opts.refresh ? { refresh: true } : {}),
  })
  if (!res.issue) {
    throw new Error(`external issue not found: ${rawRef}`)
  }
  return res.issue
}
