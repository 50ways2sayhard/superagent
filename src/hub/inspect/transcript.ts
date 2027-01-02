// Markdown transcript renderer for Main Session conversations and Ticket threads.
import type { ConversationItem } from '../store/conversation.ts'
import type { TicketInputEntry } from '../store/client-queries.ts'
import { redactString } from './redact.ts'

export const DEFAULT_MAX_TRANSCRIPT_BYTES = 1_048_576
export const MAX_TRANSCRIPT_ITEMS = 2_000

const TRUNCATION_NOTICE = '> _[Transcript truncated: output exceeded size or message limit.]_'

export interface TranscriptExportOptions {
  includeTimestamps?: boolean
  includeToolSummaries?: boolean
  maxBytes?: number
  truncated?: boolean
}

export interface TranscriptExportResult {
  markdown: string
  suggestedFilename: string
  messageCount: number
  truncated?: boolean
}

export interface TranscriptActivityEntry {
  id: number
  kind: string
  text: string
  at: number
}

export interface ConversationTranscriptOptions extends TranscriptExportOptions {
  scopeLabel?: string
  now?: number
}

export interface TicketTranscriptInput extends TranscriptExportOptions {
  ticketId: string
  title?: string
  phase?: string
  inputs: readonly TicketInputEntry[]
  messages: readonly { id: number; body: string; at: number }[]
  activity?: readonly TranscriptActivityEntry[]
  now?: number
}

function pad2(n: number): string {
  return String(n).padStart(2, '0')
}

function formatDateSlug(epochMs: number): string {
  const d = new Date(epochMs)
  return `${d.getUTCFullYear()}-${pad2(d.getUTCMonth() + 1)}-${pad2(d.getUTCDate())}`
}

function formatTurnTimestamp(epochMs: number): string {
  if (!Number.isFinite(epochMs) || epochMs <= 0) return ''
  const d = new Date(epochMs)
  return `${d.getUTCFullYear()}-${pad2(d.getUTCMonth() + 1)}-${pad2(d.getUTCDate())} ${pad2(d.getUTCHours())}:${pad2(d.getUTCMinutes())}`
}

/**
 * Normalizes untrusted single-line metadata: redacts secrets, collapses newlines/control chars
 * into single spaces so multi-line payloads can never inject Markdown headings or turns.
 */
function normalizeSingleLine(raw: string): string {
  return redactString(raw, 0)
    .replace(/[\r\n\t\u2028\u2029]+/g, ' ')
    .replace(/\p{Cc}+/gu, '')
    .replace(/\s+/g, ' ')
    .trim()
}

/**
 * Escapes untrusted single-line metadata for Markdown headings and list items, preventing
 * heading/turn spoofing, bracket link injection, inline-code breakout, and raw HTML injection.
 */
function escapeInlineMarkdown(raw: string): string {
  return normalizeSingleLine(raw)
    .replaceAll('\\', '\\\\')
    .replaceAll('`', '\\`')
    .replaceAll('[', '\\[')
    .replaceAll(']', '\\]')
    .replaceAll('#', '\\#')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
}

/**
 * Wraps untrusted metadata in a CommonMark-safe inline code span with dynamic backtick fencing,
 * normalized newlines, secret redaction, and HTML angle-bracket escaping.
 */
function formatInlineCode(raw: string): string {
  const clean = normalizeSingleLine(raw).replaceAll('<', '&lt;').replaceAll('>', '&gt;')
  let maxRun = 0
  for (const m of clean.matchAll(/`+/g)) {
    if (m[0].length > maxRun) maxRun = m[0].length
  }
  const fence = '`'.repeat(maxRun + 1)
  const needsPad =
    clean.startsWith('`') ||
    clean.endsWith('`') ||
    (maxRun > 0 && (clean.startsWith(' ') || clean.endsWith(' ')))
  return needsPad ? `${fence} ${clean} ${fence}` : `${fence}${clean}${fence}`
}

function redactBodyText(raw: string): string {
  return redactString(raw, 0).replace(/\r\n?/g, '\n').trim()
}

function resolveMaxBytes(raw?: number): number {
  if (typeof raw === 'number' && Number.isFinite(raw) && raw > 0) {
    return Math.floor(raw)
  }
  return DEFAULT_MAX_TRANSCRIPT_BYTES
}

function assembleSectionsWithByteCap(
  headerSections: readonly string[],
  bodySections: readonly string[],
  opts: { maxBytes: number; upstreamTruncated: boolean },
): { markdown: string; truncated: boolean } {
  const headerBytes = Buffer.byteLength(`${headerSections.join('\n\n')}\n`, 'utf8')
  const sectionBytes = bodySections.map((section) => Buffer.byteLength(`\n\n${section}`, 'utf8'))
  let totalBodyBytes = 0
  for (const bytes of sectionBytes) totalBodyBytes += bytes

  if (!opts.upstreamTruncated && headerBytes + totalBodyBytes <= opts.maxBytes) {
    return {
      markdown: `${[...headerSections, ...bodySections].join('\n\n')}\n`,
      truncated: false,
    }
  }

  // Retain a contiguous chronological suffix of the newest sections within the remaining byte budget.
  const noticeBytes = Buffer.byteLength(`\n\n${TRUNCATION_NOTICE}`, 'utf8')
  const budget = Math.max(0, opts.maxBytes - headerBytes - noticeBytes)
  const keptReversed: string[] = []
  let usedBytes = 0
  for (let i = bodySections.length - 1; i >= 0; i--) {
    const addBytes = sectionBytes[i]
    if (usedBytes + addBytes > budget) break
    keptReversed.push(bodySections[i])
    usedBytes += addBytes
  }
  keptReversed.reverse()

  const parts: string[] = [...headerSections, TRUNCATION_NOTICE, ...keptReversed]
  return {
    markdown: `${parts.join('\n\n')}\n`,
    truncated: true,
  }
}

/**
 * Sanitizes a user- or hub-suggested transcript filename into a safe single-segment
 * `.md` filename with no path traversal, separators, or control characters.
 */
export function sanitizeTranscriptFilename(raw: string, fallback = 'transcript.md'): string {
  const safeFallback = fallback.endsWith('.md') ? fallback : `${fallback}.md`
  const trimmed = raw.trim()
  if (!trimmed) return safeFallback
  // Reject explicit traversal or directory separators by extracting safe basename characters only.
  const withoutSeparators = trimmed
    .replaceAll('\0', '')
    .replace(/[/\\]+/g, '-')
    .replace(/\.\.+/g, '.')
  const cleaned = withoutSeparators
    .replace(/[^a-zA-Z0-9._-]+/g, '-')
    .replace(/^[.-]+/, '')
    .replace(/-+/g, '-')
    .replace(/-+$/, '')
  if (!cleaned || cleaned === '.md') return safeFallback
  const withExt = cleaned.toLowerCase().endsWith('.md') ? cleaned : `${cleaned}.md`
  return withExt.length > 120 ? `${withExt.slice(0, 117)}.md` : withExt
}

function conversationSpeakerLabel(item: ConversationItem): string {
  const author = item.author ? escapeInlineMarkdown(item.author) : ''
  if (item.speaker === 'person') {
    return author ? `User (${author})` : 'User'
  }
  if (item.speaker === 'role') {
    const roleName = (item.role ? escapeInlineMarkdown(item.role) : '') || author || 'Role'
    return `Role (${roleName})`
  }
  return author && author !== 'router' && author !== 'assistant'
    ? `Assistant (${author})`
    : 'Assistant'
}

function formatConversationToolSummaries(item: ConversationItem): string[] {
  const lines: string[] = []
  for (const receipt of item.actionReceipts ?? []) {
    const target = receipt.target ? ` (${escapeInlineMarkdown(receipt.target)})` : ''
    const summaryText = receipt.summary ? escapeInlineMarkdown(receipt.summary) : ''
    const summary = summaryText ? ` — ${summaryText}` : ''
    const actionRef = formatInlineCode(`${receipt.domain}.${receipt.action}`)
    lines.push(`- Tool ${actionRef}${target}${summary}`)
  }
  const taskCards = [...(item.taskCards ?? []), ...(item.taskCard ? [item.taskCard] : [])]
  const seenTasks = new Set<string>()
  for (const card of taskCards) {
    const key = `${card.ticketId}:${card.event}`
    if (seenTasks.has(key)) continue
    seenTasks.add(key)
    const summaryText = card.summary ? escapeInlineMarkdown(card.summary) : ''
    const summary = summaryText ? `: ${summaryText}` : ''
    const title = escapeInlineMarkdown(card.title)
    const event = escapeInlineMarkdown(card.event)
    lines.push(`- Task ${formatInlineCode(card.ticketId)} [${event}] ${title}${summary}`)
  }
  if (item.planCard) {
    const slug = escapeInlineMarkdown(item.planCard.slug)
    const status = escapeInlineMarkdown(item.planCard.status)
    const title = escapeInlineMarkdown(item.planCard.title)
    lines.push(`- Plan #${item.planCard.planId} (${slug}, ${status}): ${title}`)
  }
  if (item.planNotice) {
    const noticeKind = escapeInlineMarkdown(item.planNotice.noticeKind)
    const summary = escapeInlineMarkdown(item.planNotice.summary)
    lines.push(`- Plan Notice #${item.planNotice.planId} [${noticeKind}]: ${summary}`)
  }
  const proposals = [
    ...(item.proposalCards ?? []),
    ...(item.proposalCard ? [item.proposalCard] : []),
  ]
  const seenProposals = new Set<string>()
  for (const p of proposals) {
    if (!p.proposalId || seenProposals.has(p.proposalId)) continue
    seenProposals.add(p.proposalId)
    const status = escapeInlineMarkdown(p.status)
    const summary = escapeInlineMarkdown(p.summary)
    lines.push(
      `- Proposal ${formatInlineCode(p.proposalId)} [${status}] ${formatInlineCode(`${p.domain}.${p.action}`)}: ${summary}`,
    )
  }
  if (item.questionCard) {
    const q = item.questionCard
    const status = escapeInlineMarkdown(q.status)
    const title = q.title ? escapeInlineMarkdown(q.title) : ''
    lines.push(`- Question ${formatInlineCode(q.questionId)} [${status}]: ${title}`)
  }
  return lines
}

export function renderConversationTranscript(
  items: readonly ConversationItem[],
  opts: ConversationTranscriptOptions = {},
): TranscriptExportResult {
  const includeTimestamps = opts.includeTimestamps !== false
  const includeToolSummaries = opts.includeToolSummaries !== false
  const now = opts.now ?? Date.now()
  const dateSlug = formatDateSlug(now)
  const rawScope = opts.scopeLabel?.trim()
  const escapedScope = rawScope ? escapeInlineMarkdown(rawScope) : ''
  const suggestedFilename = sanitizeTranscriptFilename(
    rawScope ? `conversation-${rawScope}-${dateSlug}.md` : `conversation-${dateSlug}.md`,
    `conversation-${dateSlug}.md`,
  )

  const sorted = [...items].sort((a, b) => a.at - b.at || a.id - b.id)
  const title = escapedScope
    ? `# Conversation Transcript (${escapedScope})`
    : '# Conversation Transcript'

  if (sorted.length === 0) {
    return {
      markdown: `${title}\n\n_No messages in this conversation yet._\n`,
      suggestedFilename,
      messageCount: 0,
    }
  }

  const bodySections: string[] = []
  for (const item of sorted) {
    const speaker = conversationSpeakerLabel(item)
    const ts = includeTimestamps ? formatTurnTimestamp(item.at) : ''
    const heading = ts ? `## ${speaker} (${ts})` : `## ${speaker}`
    const bodyParts: string[] = []
    const text = item.text ? redactBodyText(item.text) : ''
    if (text) {
      bodyParts.push(text)
    }
    if (includeToolSummaries) {
      const summaries = formatConversationToolSummaries(item)
      if (summaries.length > 0) {
        bodyParts.push(summaries.join('\n'))
      }
    }
    const imageCount = item.imageCount ?? item.images?.length ?? 0
    if (bodyParts.length === 0 && imageCount > 0) {
      bodyParts.push(`_(${imageCount} image attachment(s))_`)
    }
    if (bodyParts.length === 0) {
      bodyParts.push('_(no text content)_')
    }
    bodySections.push(`${heading}\n${bodyParts.join('\n\n')}`)
  }

  const assembled = assembleSectionsWithByteCap([title], bodySections, {
    maxBytes: resolveMaxBytes(opts.maxBytes),
    upstreamTruncated: opts.truncated === true,
  })

  return {
    markdown: assembled.markdown,
    suggestedFilename,
    messageCount: sorted.length,
    ...(assembled.truncated ? { truncated: true } : {}),
  }
}

interface TicketTurn {
  kind: 'input' | 'message' | 'activity'
  order: number
  at: number
  speaker: string
  body: string
}

export function renderTicketTranscript(args: TicketTranscriptInput): TranscriptExportResult {
  const includeTimestamps = args.includeTimestamps !== false
  const includeToolSummaries = args.includeToolSummaries !== false
  const now = args.now ?? Date.now()
  const dateSlug = formatDateSlug(now)
  const suggestedFilename = sanitizeTranscriptFilename(
    `ticket-${args.ticketId}-${dateSlug}.md`,
    `ticket-${dateSlug}.md`,
  )

  const escapedTicketId = escapeInlineMarkdown(args.ticketId)
  const escapedTitle = args.title ? escapeInlineMarkdown(args.title) : ''
  const titleLine = escapedTitle
    ? `# Ticket Transcript: ${escapedTitle} (${escapedTicketId})`
    : `# Ticket Transcript: ${escapedTicketId}`

  const metaParts: string[] = [`Ticket: ${formatInlineCode(args.ticketId)}`]
  if (args.phase?.trim()) {
    metaParts.push(`Phase: ${formatInlineCode(args.phase)}`)
  }

  const turns: TicketTurn[] = []
  let seq = 0

  for (const input of args.inputs) {
    const text = input.text ? redactBodyText(input.text) : ''
    const imageCount = input.imageCount ?? input.images?.length ?? 0
    if (!text && imageCount === 0) continue
    const author = input.author ? escapeInlineMarkdown(input.author) : ''
    const body = text || `_(${imageCount} image attachment(s))_`
    turns.push({
      kind: 'input',
      order: seq++,
      at: input.at,
      speaker: author ? `User (${author})` : 'User',
      body,
    })
  }

  for (const msg of args.messages) {
    const text = msg.body ? redactBodyText(msg.body) : ''
    if (!text) continue
    turns.push({
      kind: 'message',
      order: seq++,
      at: msg.at,
      speaker: 'Assistant',
      body: text,
    })
  }

  const messageCount = turns.length

  if (includeToolSummaries && args.activity?.length) {
    for (const act of args.activity) {
      const text = act.text ? escapeInlineMarkdown(act.text) : ''
      if (!text) continue
      const kind = escapeInlineMarkdown(act.kind)
      turns.push({
        kind: 'activity',
        order: seq++,
        at: act.at,
        speaker: `Activity (${kind})`,
        body: `- [${kind}] ${text}`,
      })
    }
  }

  if (messageCount === 0 && turns.length === 0) {
    return {
      markdown: `${titleLine}\n\n${metaParts.join(' · ')}\n\n_No messages in this ticket yet._\n`,
      suggestedFilename,
      messageCount: 0,
    }
  }

  turns.sort((a, b) => a.at - b.at || a.order - b.order)

  const headerSections: string[] = [titleLine, metaParts.join(' · ')]
  const bodySections: string[] = []
  let activityBuffer: string[] = []
  const flushActivity = () => {
    if (activityBuffer.length === 0) return
    bodySections.push(`### Tool & Activity Summary\n${activityBuffer.join('\n')}`)
    activityBuffer = []
  }

  for (const turn of turns) {
    if (turn.kind === 'activity') {
      const ts = includeTimestamps ? formatTurnTimestamp(turn.at) : ''
      activityBuffer.push(ts ? `${turn.body} (${ts})` : turn.body)
      continue
    }
    flushActivity()
    const ts = includeTimestamps ? formatTurnTimestamp(turn.at) : ''
    const heading = ts ? `## ${turn.speaker} (${ts})` : `## ${turn.speaker}`
    bodySections.push(`${heading}\n${turn.body}`)
  }
  flushActivity()

  const assembled = assembleSectionsWithByteCap(headerSections, bodySections, {
    maxBytes: resolveMaxBytes(args.maxBytes),
    upstreamTruncated: args.truncated === true,
  })

  return {
    markdown: assembled.markdown,
    suggestedFilename,
    messageCount,
    ...(assembled.truncated ? { truncated: true } : {}),
  }
}
