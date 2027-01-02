// Markdown transcript renderer for Main Session conversations and Ticket threads.
import type { ConversationItem } from '../store/conversation.ts'
import type { TicketInputEntry } from '../store/client-queries.ts'

export interface TranscriptExportOptions {
  includeTimestamps?: boolean
  includeToolSummaries?: boolean
}

export interface TranscriptExportResult {
  markdown: string
  suggestedFilename: string
  messageCount: number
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
  const author = item.author?.trim()
  if (item.speaker === 'person') {
    return author ? `User (${author})` : 'User'
  }
  if (item.speaker === 'role') {
    const roleName = item.role?.trim() || author || 'Role'
    return `Role (${roleName})`
  }
  return author && author !== 'router' && author !== 'assistant'
    ? `Assistant (${author})`
    : 'Assistant'
}

function formatConversationToolSummaries(item: ConversationItem): string[] {
  const lines: string[] = []
  for (const receipt of item.actionReceipts ?? []) {
    const target = receipt.target ? ` (${receipt.target})` : ''
    const summary = receipt.summary?.trim() ? ` — ${receipt.summary.trim()}` : ''
    lines.push(`- Tool \`${receipt.domain}.${receipt.action}\`${target}${summary}`)
  }
  const taskCards = [...(item.taskCards ?? []), ...(item.taskCard ? [item.taskCard] : [])]
  const seenTasks = new Set<string>()
  for (const card of taskCards) {
    const key = `${card.ticketId}:${card.event}`
    if (seenTasks.has(key)) continue
    seenTasks.add(key)
    const summary = card.summary?.trim() ? `: ${card.summary.trim()}` : ''
    lines.push(`- Task \`${card.ticketId}\` [${card.event}] ${card.title}${summary}`)
  }
  if (item.planCard) {
    lines.push(
      `- Plan #${item.planCard.planId} (${item.planCard.slug}, ${item.planCard.status}): ${item.planCard.title}`,
    )
  }
  if (item.planNotice) {
    lines.push(
      `- Plan Notice #${item.planNotice.planId} [${item.planNotice.noticeKind}]: ${item.planNotice.summary}`,
    )
  }
  const proposals = [
    ...(item.proposalCards ?? []),
    ...(item.proposalCard ? [item.proposalCard] : []),
  ]
  const seenProposals = new Set<string>()
  for (const p of proposals) {
    if (!p.proposalId || seenProposals.has(p.proposalId)) continue
    seenProposals.add(p.proposalId)
    lines.push(
      `- Proposal \`${p.proposalId}\` [${p.status}] \`${p.domain}.${p.action}\`: ${p.summary}`,
    )
  }
  if (item.questionCard) {
    const q = item.questionCard
    lines.push(`- Question \`${q.questionId}\` [${q.status}]: ${q.title}`)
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
  const scope = opts.scopeLabel?.trim()
  const suggestedFilename = sanitizeTranscriptFilename(
    scope ? `conversation-${scope}-${dateSlug}.md` : `conversation-${dateSlug}.md`,
    `conversation-${dateSlug}.md`,
  )

  const sorted = [...items].sort((a, b) => a.at - b.at || a.id - b.id)
  const title = scope ? `# Conversation Transcript (${scope})` : '# Conversation Transcript'

  if (sorted.length === 0) {
    return {
      markdown: `${title}\n\n_No messages in this conversation yet._\n`,
      suggestedFilename,
      messageCount: 0,
    }
  }

  const sections: string[] = [title]
  for (const item of sorted) {
    const speaker = conversationSpeakerLabel(item)
    const ts = includeTimestamps ? formatTurnTimestamp(item.at) : ''
    const heading = ts ? `## ${speaker} (${ts})` : `## ${speaker}`
    const bodyParts: string[] = []
    const text = item.text?.trim() ?? ''
    if (text) {
      bodyParts.push(text)
    }
    if (includeToolSummaries) {
      const summaries = formatConversationToolSummaries(item)
      if (summaries.length > 0) {
        bodyParts.push(summaries.join('\n'))
      }
    }
    if (bodyParts.length === 0) {
      bodyParts.push('_(no text content)_')
    }
    sections.push(`${heading}\n${bodyParts.join('\n\n')}`)
  }

  return {
    markdown: `${sections.join('\n\n')}\n`,
    suggestedFilename,
    messageCount: sorted.length,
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

  const titleLine = args.title?.trim()
    ? `# Ticket Transcript: ${args.title.trim()} (${args.ticketId})`
    : `# Ticket Transcript: ${args.ticketId}`

  const metaParts: string[] = [`Ticket: \`${args.ticketId}\``]
  if (args.phase?.trim()) {
    metaParts.push(`Phase: \`${args.phase.trim()}\``)
  }

  const turns: TicketTurn[] = []
  let seq = 0

  for (const input of args.inputs) {
    const text = input.text?.trim() ?? ''
    if (!text && !input.images?.length) continue
    const author = input.author?.trim()
    const body = text || `_(${input.images?.length ?? 0} image attachment(s))_`
    turns.push({
      kind: 'input',
      order: seq++,
      at: input.at,
      speaker: author ? `User (${author})` : 'User',
      body,
    })
  }

  for (const msg of args.messages) {
    const text = msg.body?.trim() ?? ''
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
      const text = act.text?.trim() ?? ''
      if (!text) continue
      turns.push({
        kind: 'activity',
        order: seq++,
        at: act.at,
        speaker: `Activity (${act.kind})`,
        body: `- [${act.kind}] ${text}`,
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

  const sections: string[] = [titleLine, metaParts.join(' · ')]
  let activityBuffer: string[] = []
  const flushActivity = () => {
    if (activityBuffer.length === 0) return
    sections.push(`### Tool & Activity Summary\n${activityBuffer.join('\n')}`)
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
    sections.push(`${heading}\n${turn.body}`)
  }
  flushActivity()

  return {
    markdown: `${sections.join('\n\n')}\n`,
    suggestedFilename,
    messageCount,
  }
}
