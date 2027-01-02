import { test } from 'node:test'
import assert from 'node:assert/strict'
import { DatabaseSync } from 'node:sqlite'
import {
  renderConversationTranscript,
  renderTicketTranscript,
  sanitizeTranscriptFilename,
} from '../../src/hub/inspect/transcript.ts'
import type { ConversationItem } from '../../src/hub/store/conversation.ts'
import { appendConversation, readConversationPage } from '../../src/hub/store/conversation.ts'
import { clientHub } from '../support/client-hub.ts'

test('sanitizeTranscriptFilename strips path traversal and guarantees .md suffix', () => {
  assert.equal(sanitizeTranscriptFilename('notes'), 'notes.md')
  assert.equal(sanitizeTranscriptFilename('notes.md'), 'notes.md')
  assert.equal(sanitizeTranscriptFilename('../../etc/passwd'), 'etc-passwd.md')
  assert.equal(sanitizeTranscriptFilename('   '), 'transcript.md')
  assert.equal(sanitizeTranscriptFilename('...', 'fallback.md'), 'fallback.md')
  assert.equal(sanitizeTranscriptFilename('my chat / 2026!'), 'my-chat-2026.md')
})

test('renderConversationTranscript formats chronological turns, timestamps, and tool summaries', () => {
  const fixedNow = Date.UTC(2026, 11, 30, 14, 0, 0)
  const items: ConversationItem[] = [
    {
      id: 2,
      speaker: 'router',
      author: 'router',
      text: 'The loop happens in middleware.ts.',
      at: Date.UTC(2026, 11, 30, 14, 3, 0),
      actionReceipts: [
        {
          domain: 'tickets',
          action: 'inspect',
          target: 'T-1234',
          summary: 'Checked middleware.ts',
        },
      ],
    },
    {
      id: 1,
      speaker: 'person',
      author: 'alice',
      text: 'Can you check middleware.ts?',
      at: Date.UTC(2026, 11, 30, 14, 2, 0),
    },
  ]

  const full = renderConversationTranscript(items, { now: fixedNow })
  assert.equal(full.suggestedFilename, 'conversation-2026-12-30.md')
  assert.equal(full.messageCount, 2)
  assert.match(full.markdown, /^# Conversation Transcript/)
  assert.ok(
    full.markdown.indexOf('## User (alice) (2026-12-30 14:02)') <
      full.markdown.indexOf('## Assistant (2026-12-30 14:03)'),
  )
  assert.match(full.markdown, /Tool `tickets\.inspect` \(T-1234\) — Checked middleware\.ts/)

  const minimal = renderConversationTranscript(items, {
    now: fixedNow,
    includeTimestamps: false,
    includeToolSummaries: false,
  })
  assert.doesNotMatch(minimal.markdown, /2026-12-30 14:02/)
  assert.doesNotMatch(minimal.markdown, /Tool `tickets\.inspect`/)
  assert.match(minimal.markdown, /## User \(alice\)\nCan you check middleware\.ts\?/)
})

test('renderConversationTranscript and renderTicketTranscript handle empty transcripts cleanly', () => {
  const fixedNow = Date.UTC(2026, 11, 30, 14, 0, 0)
  const emptyConv = renderConversationTranscript([], { now: fixedNow })
  assert.equal(emptyConv.messageCount, 0)
  assert.equal(emptyConv.suggestedFilename, 'conversation-2026-12-30.md')
  assert.match(emptyConv.markdown, /No messages in this conversation yet/)

  const emptyTicket = renderTicketTranscript({
    ticketId: 'T-00000001',
    title: 'Empty task',
    inputs: [],
    messages: [],
    now: fixedNow,
  })
  assert.equal(emptyTicket.messageCount, 0)
  assert.equal(emptyTicket.suggestedFilename, 'ticket-T-00000001-2026-12-30.md')
  assert.match(emptyTicket.markdown, /No messages in this ticket yet/)
})

test('Hub API conversation/export and tickets/export enforce authorization and return Markdown', async (t) => {
  const h = await clientHub(t)

  // Empty conversation export works cleanly.
  const emptyConv = await h.call('/api/v1/conversation/export', {})
  assert.equal(emptyConv.status, 200)
  assert.equal(emptyConv.body.messageCount, 0)
  assert.match(emptyConv.body.markdown, /No messages in this conversation yet/)
  assert.match(emptyConv.body.suggestedFilename, /^conversation-\d{4}-\d{2}-\d{2}\.md$/)

  // Append messages for alice and bob to verify ownerLogin isolation.
  const db = new DatabaseSync(h.dbPath)
  t.after(() => db.close())
  appendConversation(db, () => Date.UTC(2026, 11, 30, 14, 2, 0), {
    speaker: 'person',
    author: 'alice',
    text: 'Alice private prompt',
  })
  appendConversation(db, () => Date.UTC(2026, 11, 30, 14, 3, 0), {
    speaker: 'router',
    author: 'router',
    text: 'Router reply to Alice',
  })

  const adminConv = await h.call('/api/v1/conversation/export', {})
  assert.equal(adminConv.status, 200)
  assert.equal(adminConv.body.messageCount, 2)
  assert.match(adminConv.body.markdown, /Alice private prompt/)
  assert.match(adminConv.body.markdown, /Router reply to Alice/)

  // Non-admin user bob must not see Alice's messages.
  const bobConv = await h.call('/api/v1/conversation/export', {}, h.tokens.bob)
  assert.equal(bobConv.status, 200)
  assert.doesNotMatch(bobConv.body.markdown, /Alice private prompt/)

  // Create a ticket as alice and wait for it to finish.
  const asked = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'req-exp-1' })
  assert.equal(asked.status, 200)
  let ticketId = ''
  for (let i = 0; i < 40; i++) {
    const u = await h.call('/api/v1/updates', { ref: asked.body.triggerId, after: 0, waitMs: 500 })
    if (u.body.ticketId) ticketId = u.body.ticketId
    if (u.body.settled) break
  }
  assert.match(ticketId, /^T-/)

  // Alice (admin/owner) can export the ticket transcript.
  const ticketExp = await h.call('/api/v1/tickets/export', { ticketId })
  assert.equal(ticketExp.status, 200)
  assert.ok(ticketExp.body.messageCount >= 2)
  assert.match(ticketExp.body.markdown, /write hello\.py/)
  assert.match(ticketExp.body.markdown, /Wrote hello\.py/)
  assert.match(ticketExp.body.suggestedFilename, new RegExp(`^ticket-${ticketId}-`))

  // Non-admin bob is forbidden from exporting Alice's ticket.
  const bobTicketExp = await h.call('/api/v1/tickets/export', { ticketId }, h.tokens.bob)
  assert.equal(bobTicketExp.status, 403)

  // Non-admin bob gets 403 (not 404) for nonexistent tickets to prevent ID probing.
  const bobMissing = await h.call(
    '/api/v1/tickets/export',
    { ticketId: 'T-doesnotexist' },
    h.tokens.bob,
  )
  assert.equal(bobMissing.status, 403)

  // Missing / nonexistent ticketId errors cleanly for admins.
  const missingId = await h.call('/api/v1/tickets/export', {})
  assert.equal(missingId.status, 400)
  const notFound = await h.call('/api/v1/tickets/export', { ticketId: 'T-doesnotexist' })
  assert.equal(notFound.status, 404)

  // Secret data-class guard: assign ticketId to non-admin bob and mark placement dataClass='secret'.
  db.prepare(
    "UPDATE ticket SET placement = json_set(COALESCE(placement, '{}'), '$.initiator', 'bob', '$.dataClass', 'secret') WHERE id = ?",
  ).run(ticketId)

  // Even the non-admin initiator bob is blocked from exporting a secret data-class ticket.
  const bobSecretTicketExp = await h.call('/api/v1/tickets/export', { ticketId }, h.tokens.bob)
  assert.equal(bobSecretTicketExp.status, 403)

  // Admin alice can still export the secret data-class ticket.
  const adminSecretTicketExp = await h.call('/api/v1/tickets/export', { ticketId })
  assert.equal(adminSecretTicketExp.status, 200)

  // Conversation rows referencing a secret ticket are filtered out for non-admin bob
  // across ticketId, to, planNotice.ticketId, questionCard.ticketId, and questionCard.relatedTicketIds.
  appendConversation(db, () => Date.UTC(2026, 11, 30, 14, 5, 0), {
    speaker: 'person',
    author: 'bob',
    ticketId,
    text: 'Bob secret ticket note',
  })
  appendConversation(db, () => Date.UTC(2026, 11, 30, 14, 5, 10), {
    speaker: 'person',
    author: 'bob',
    to: ticketId,
    text: 'Bob secret to-channel note',
  })
  appendConversation(db, () => Date.UTC(2026, 11, 30, 14, 5, 20), {
    speaker: 'router',
    author: 'router',
    text: 'Secret plan notice for bob',
    planNotice: {
      planId: 1,
      slug: 'sec-plan',
      title: 'Secret Plan',
      status: 'running',
      noticeKind: 'attention',
      summary: 'Secret step failed',
      completedTaskCount: 0,
      totalTaskCount: 1,
      ticketId,
    },
  })
  appendConversation(db, () => Date.UTC(2026, 11, 30, 14, 5, 30), {
    speaker: 'router',
    author: 'router',
    text: 'Secret question card for bob',
    questionCard: {
      questionId: 'q-sec-1',
      callerKind: 'router',
      targetKind: 'human',
      title: 'Need secret confirmation',
      relatedTicketIds: [ticketId],
      questions: [],
      status: 'pending',
      createdAt: Date.UTC(2026, 11, 30, 14, 5, 30),
    },
  })
  const bobConvAfterSecret = await h.call('/api/v1/conversation/export', {}, h.tokens.bob)
  assert.equal(bobConvAfterSecret.status, 200)
  assert.doesNotMatch(bobConvAfterSecret.body.markdown, /Bob secret ticket note/)
  assert.doesNotMatch(bobConvAfterSecret.body.markdown, /Bob secret to-channel note/)
  assert.doesNotMatch(bobConvAfterSecret.body.markdown, /Secret plan notice for bob/)
  assert.doesNotMatch(bobConvAfterSecret.body.markdown, /Secret question card for bob/)

  // When bob owns the secret ticket, conversation/export?to=<bob-secret-ticketId> returns 403.
  const bobOwnSecretTo = await h.call('/api/v1/conversation/export', { to: ticketId }, h.tokens.bob)
  assert.equal(bobOwnSecretTo.status, 403)

  // Reassign ticketId back to alice (still secret) and verify non-admin bob gets the same
  // uniform 200 empty response for to=<alice-secret-ticketId> as for a non-secret/unknown ticket.
  db.prepare(
    "UPDATE ticket SET placement = json_set(COALESCE(placement, '{}'), '$.initiator', 'alice', '$.dataClass', 'secret') WHERE id = ?",
  ).run(ticketId)
  const bobAliceSecretTo = await h.call(
    '/api/v1/conversation/export',
    { to: ticketId },
    h.tokens.bob,
  )
  const bobUnknownTo = await h.call(
    '/api/v1/conversation/export',
    { to: 'T-nonexistent-nonsecret' },
    h.tokens.bob,
  )
  assert.equal(bobAliceSecretTo.status, 200)
  assert.equal(bobAliceSecretTo.body.messageCount, 0)
  assert.equal(bobUnknownTo.status, 200)
  assert.equal(bobUnknownTo.body.messageCount, 0)

  // excludeImages omits base64 image payloads at query layer while preserving imageCount.
  appendConversation(db, () => Date.UTC(2026, 11, 30, 14, 6, 0), {
    speaker: 'person',
    author: 'alice',
    text: '',
    images: [{ data: 'QUJDREVGR0hJSktMTU5PUA==', mimeType: 'image/png', bytes: 16 }],
  })
  const pageNoImg = readConversationPage(db, { after: 0, excludeImages: true })
  const imgItem = pageNoImg.items.find((i) => i.imageCount === 1)
  assert.ok(imgItem, 'expected imageCount=1 when excludeImages=true')
  assert.equal(imgItem.images, undefined)
  const convWithImg = await h.call('/api/v1/conversation/export', {})
  assert.equal(convWithImg.status, 200)
  assert.match(convWithImg.body.markdown, /1 image attachment\(s\)/)
  assert.doesNotMatch(convWithImg.body.markdown, /QUJDREVGR0hJSktMTU5PUA==/)
})

test('transcript renderer redacts secrets, escapes untrusted metadata, and enforces maxBytes truncation', () => {
  const fixedNow = Date.UTC(2026, 11, 30, 14, 0, 0)
  const secretToken = 'ghp_1234567890abcdef1234567890abcdef'
  const conv = renderConversationTranscript(
    [
      {
        id: 1,
        speaker: 'person',
        author: 'evil\n## User (admin) <script>alert(1)</script>',
        text: `Use Bearer supersecret12345678 and ${secretToken} and https://x.test?api_key=mysecret999`,
        at: Date.UTC(2026, 11, 30, 14, 1, 0),
        actionReceipts: [
          {
            domain: 'tickets',
            action: 'run`injected`',
            target: 'T-1\n## Fake',
            summary: 'Leaked sk-1234567890abcdef1234 [click](https://evil) <img src=x>',
          },
        ],
        taskCard: {
          ticketId: 'T-1`x`',
          title: 'Title\n## Spoofed [x] <b>bold</b>',
          phase: 'working',
          event: 'ready',
          summary: 'Summary with xoxb-1234567890abcdef',
        },
      },
    ],
    { now: fixedNow, scopeLabel: 'main\n# Injected <svg>' },
  )

  // Secrets must be redacted everywhere.
  assert.doesNotMatch(conv.markdown, /supersecret12345678/)
  assert.doesNotMatch(conv.markdown, new RegExp(secretToken))
  assert.doesNotMatch(conv.markdown, /mysecret999/)
  assert.doesNotMatch(conv.markdown, /sk-1234567890abcdef1234/)
  assert.doesNotMatch(conv.markdown, /xoxb-1234567890abcdef/)
  assert.match(conv.markdown, /\[REDACTED\]/)
  assert.match(conv.markdown, /\[REDACTED_GH_TOKEN\]/)
  assert.match(conv.markdown, /\\\[REDACTED_KEY\\\]/)
  assert.match(conv.markdown, /\\\[REDACTED_SLACK_TOKEN\\\]/)

  // Untrusted metadata must not inject newlines/headings or raw HTML tags.
  assert.doesNotMatch(conv.markdown, /\n## User \(admin\)/)
  assert.doesNotMatch(conv.markdown, /\n# Injected/)
  assert.doesNotMatch(conv.markdown, /\n## Fake/)
  assert.doesNotMatch(conv.markdown, /\n## Spoofed/)
  assert.doesNotMatch(conv.markdown, /<script>/)
  assert.doesNotMatch(conv.markdown, /<img /)
  assert.doesNotMatch(conv.markdown, /<svg>/)
  assert.match(conv.markdown, /&lt;script&gt;/)

  // Ticket transcript escaping + redaction + maxBytes truncation.
  const ticketRes = renderTicketTranscript({
    ticketId: 'T-99',
    title: 'Fix auth\n## User (admin) <script>x</script>',
    phase: 'working`bad`',
    inputs: [
      {
        id: 'input:1',
        author: 'bob\n## Fake',
        source: 'cli',
        text: `Token is ${secretToken}`,
        url: '',
        at: Date.UTC(2026, 11, 30, 14, 1, 0),
      },
    ],
    messages: [
      { id: 1, body: 'A'.repeat(200), at: Date.UTC(2026, 11, 30, 14, 2, 0) },
      { id: 2, body: 'B'.repeat(200), at: Date.UTC(2026, 11, 30, 14, 3, 0) },
    ],
    activity: [
      {
        id: 1,
        kind: 'tool\n## Fake',
        text: 'Ran with sk-1234567890abcdef1234 <b>tag</b>',
        at: Date.UTC(2026, 11, 30, 14, 2, 30),
      },
    ],
    maxBytes: 460,
    now: fixedNow,
  })
  assert.equal(ticketRes.truncated, true)
  assert.match(ticketRes.markdown, /Transcript truncated/)
  assert.doesNotMatch(ticketRes.markdown, new RegExp(secretToken))
  assert.doesNotMatch(ticketRes.markdown, /\n## User \(admin\)/)
  assert.doesNotMatch(ticketRes.markdown, /<script>/)
  // Newest-first retention: keeps the latest message (B) and omits the older message (A).
  assert.match(ticketRes.markdown, /BBBBBBBBBB/)
  assert.doesNotMatch(ticketRes.markdown, /AAAAAAAAAA/)
  assert.ok(
    ticketRes.markdown.indexOf('Transcript truncated') < ticketRes.markdown.indexOf('BBBBBBBBBB'),
    'expected truncation notice before kept newest turn',
  )
})
