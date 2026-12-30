// Plain-text formatters for governance proposals, action receipts, and UI links
// delivered to non-GUI channels over the string-only outbox / Source.send contract.
import type { ControlActionReceipt, ControlProposalCardPayload } from './proposals.ts'
import type { UiActionLink } from './ui-actions.ts'

export function formatProposalPlainText(card: ControlProposalCardPayload): string {
  const lines: string[] = [
    `[Proposal ${card.proposalId}] ${card.domain}.${card.action} (risk: ${card.riskLevel}, status: ${card.status})`,
  ]
  if (card.sourceTicketId?.trim()) {
    lines.push(`Ticket: ${card.sourceTicketId.trim()}`)
  }
  if (card.summary?.trim()) {
    lines.push(`Summary: ${card.summary.trim()}`)
  }
  if (card.status === 'pending') {
    lines.push(`Approve: superagent proposal confirm ${card.proposalId}`)
    lines.push(`Cancel: superagent proposal cancel ${card.proposalId}`)
  }
  return lines.join('\n')
}

export function formatActionReceiptPlainText(receipt: ControlActionReceipt): string {
  const target = receipt.target?.trim() ? ` (${receipt.target.trim()})` : ''
  const proposal = receipt.proposalId?.trim() ? ` [${receipt.proposalId.trim()}]` : ''
  const summary = receipt.summary?.trim() ? `: ${receipt.summary.trim()}` : ''
  return `[Receipt] ${receipt.domain}.${receipt.action}${target}${proposal}${summary}`
}

function uiLinkDetail(link: UiActionLink): string | undefined {
  const payload = link.payload ?? {}
  const str = (key: string): string | undefined => {
    const val = payload[key]
    return typeof val === 'string' && val.trim() ? val.trim() : undefined
  }
  const path = str('path')
  if (path) return path
  const ticketId = str('ticketId')
  if (ticketId) return ticketId
  const planId = typeof payload.planId === 'number' ? `plan #${payload.planId}` : undefined
  const slug = str('slug')
  if (planId) return planId
  if (slug) return slug
  const section = str('section')
  if (section) return section
  return undefined
}

export function formatUiLinkPlainText(link: UiActionLink): string {
  const label = link.label?.trim() || link.kind
  const detail = uiLinkDetail(link)
  const suffix = detail && detail !== label ? ` (${detail})` : ''
  return `[Link] [${link.kind}] ${label}${suffix}`
}

export function formatGovernancePlainText(input: {
  proposalCards?: readonly ControlProposalCardPayload[]
  actionReceipts?: readonly ControlActionReceipt[]
  uiLinks?: readonly UiActionLink[]
}): string {
  const blocks: string[] = []
  for (const card of input.proposalCards ?? []) {
    blocks.push(formatProposalPlainText(card))
  }
  const receiptLines = (input.actionReceipts ?? []).map(formatActionReceiptPlainText)
  if (receiptLines.length > 0) {
    blocks.push(receiptLines.join('\n'))
  }
  const linkLines = (input.uiLinks ?? []).map(formatUiLinkPlainText)
  if (linkLines.length > 0) {
    blocks.push(linkLines.join('\n'))
  }
  return blocks.join('\n\n')
}
