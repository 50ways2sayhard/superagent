import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { readFileSync, statSync, symlinkSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { Client, UsageError } from '../../clients/cli/client.ts'
import { conversation, ticket } from '../../clients/cli/commands/tasks.ts'
import { parse } from '../../clients/cli/options.ts'
import { appendConversation } from '../../src/hub/store/conversation.ts'
import { clientHub } from '../support/client-hub.ts'
import { tempDir } from '../support/tmp.ts'

const CLI = resolve(import.meta.dirname, '../../clients/cli/main.ts')

function sa(
  args: string[],
  env: Record<string, string> = {},
): Promise<{ code: number; out: string; err: string }> {
  return new Promise((done) => {
    execFile(
      process.execPath,
      ['--no-warnings', CLI, ...args],
      {
        env: { ...process.env, SA_CLIENT_CONFIG: join(tempDir('sa-cfg-'), 'client.json'), ...env },
      },
      (err, out, errOut) =>
        done({ code: err ? Number((err as { code?: number }).code ?? 1) : 0, out, err: errOut }),
    )
  })
}

async function captureOutput(fn: () => Promise<number>): Promise<{ code: number; out: string }> {
  const chunks: string[] = []
  const origWrite = process.stdout.write.bind(process.stdout)
  const origLog = console.log
  process.stdout.write = ((chunk: string | Uint8Array) => {
    chunks.push(typeof chunk === 'string' ? chunk : Buffer.from(chunk).toString('utf8'))
    return true
  }) as typeof process.stdout.write
  console.log = (...args: unknown[]) => {
    chunks.push(`${args.map(String).join(' ')}\n`)
  }
  try {
    const code = await fn()
    return { code, out: chunks.join('') }
  } finally {
    process.stdout.write = origWrite
    console.log = origLog
  }
}

test('superagent conversation export and ticket export support stdout, --output, --no-timestamps, --json, and usage validation', async (t) => {
  const h = await clientHub(t)
  const db = new DatabaseSync(h.dbPath)
  t.after(() => db.close())
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }
  const api = new Client({ hub: h.url, token: h.tokens.alice })

  appendConversation(db, () => Date.UTC(2026, 11, 30, 14, 2, 0), {
    speaker: 'person',
    author: 'alice',
    text: 'Check auth middleware',
  })
  appendConversation(db, () => Date.UTC(2026, 11, 30, 14, 3, 0), {
    speaker: 'router',
    author: 'router',
    text: 'Found redirect bug',
  })

  // Verify conversation export flag parsing and in-process variants before /api/v1/ask adds turns.
  const convStdout = await captureOutput(() => {
    const parsed = parse(['conversation', 'export'])
    return conversation(api, parsed.values, parsed.positionals.slice(1))
  })
  assert.equal(convStdout.code, 0)
  assert.match(convStdout.out, /# Conversation Transcript/)
  assert.match(convStdout.out, /Check auth middleware/)
  assert.match(convStdout.out, /Found redirect bug/)
  assert.match(convStdout.out, /2026-12-30 14:02/)

  const convNoTs = await captureOutput(() => {
    const parsed = parse(['conversation', 'export', '--no-timestamps'])
    return conversation(api, parsed.values, parsed.positionals.slice(1))
  })
  assert.equal(convNoTs.code, 0)
  assert.doesNotMatch(convNoTs.out, /2026-12-30 14:02/)

  const convJson = await captureOutput(() => {
    const parsed = parse(['conversation', 'export', '--json'])
    return conversation(api, parsed.values, parsed.positionals.slice(1))
  })
  assert.equal(convJson.code, 0)
  const parsedConv = JSON.parse(convJson.out) as {
    markdown: string
    suggestedFilename: string
    messageCount: number
  }
  assert.equal(parsedConv.messageCount, 2)
  assert.match(parsedConv.suggestedFilename, /^conversation-.*\.md$/)
  assert.match(parsedConv.markdown, /Check auth middleware/)

  // Create a ticket via Hub API and wait for it to settle.
  const asked = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'req-cli-exp-1' })
  assert.equal(asked.status, 200)
  let ticketId = ''
  for (let i = 0; i < 40; i++) {
    const u = await h.call('/api/v1/updates', { ref: asked.body.triggerId, after: 0, waitMs: 500 })
    if (u.body.ticketId) ticketId = u.body.ticketId
    if (u.body.settled) break
  }
  assert.match(ticketId, /^T-[0-9a-f]{8}$/)

  const ticketOutFile = join(tempDir('sa-ticket-export-'), 'ticket.md')
  const ticketFileJson = await captureOutput(() => {
    const parsed = parse(['ticket', 'export', ticketId, '-o', ticketOutFile, '--json'])
    return ticket(api, parsed.values, parsed.positionals.slice(1))
  })
  assert.equal(ticketFileJson.code, 0)
  const parsedTicket = JSON.parse(ticketFileJson.out) as {
    markdown: string
    suggestedFilename: string
    messageCount: number
    writtenPath: string
  }
  assert.equal(parsedTicket.writtenPath, ticketOutFile)
  assert.ok(parsedTicket.messageCount >= 2)
  assert.match(readFileSync(ticketOutFile, 'utf8'), /Wrote hello\.py/)
  if (process.platform !== 'win32') {
    assert.equal(statSync(ticketOutFile).mode & 0o777, 0o600)
  }

  // CLI --output must refuse to follow symlinks and leave the target untouched.
  const symDir = tempDir('sa-export-sym-')
  const victimPath = join(symDir, 'victim.txt')
  const symlinkPath = join(symDir, 'link.md')
  writeFileSync(victimPath, 'do-not-overwrite', 'utf8')
  symlinkSync(victimPath, symlinkPath)
  await assert.rejects(
    () => {
      const parsed = parse(['conversation', 'export', '--output', symlinkPath])
      return conversation(api, parsed.values, parsed.positionals.slice(1))
    },
    (err) => err instanceof UsageError && /symlink/i.test(err.message),
  )
  assert.equal(readFileSync(victimPath, 'utf8'), 'do-not-overwrite')

  await assert.rejects(
    () => {
      const parsed = parse(['ticket', 'export'])
      return ticket(api, parsed.values, parsed.positionals.slice(1))
    },
    (err) => err instanceof UsageError,
  )

  // End-to-end CLI subprocess checks for both subcommands and exit 64 validation.
  const convOutFile = join(tempDir('sa-export-'), 'nested', 'conv.md')
  const [convFileRes, ticketStdoutRes, missingArg] = await Promise.all([
    sa(['conversation', 'export', '--output', convOutFile], env),
    sa(['ticket', 'export', ticketId], env),
    sa(['ticket', 'export'], env),
  ])

  assert.equal(convFileRes.code, 0, convFileRes.err)
  assert.equal(convFileRes.out.trim(), convOutFile)
  assert.match(readFileSync(convOutFile, 'utf8'), /Found redirect bug/)

  assert.equal(ticketStdoutRes.code, 0, ticketStdoutRes.err)
  assert.match(ticketStdoutRes.out, new RegExp(`# Ticket Transcript:.*${ticketId}`))
  assert.match(ticketStdoutRes.out, /write hello\.py/)
  assert.match(ticketStdoutRes.out, /Wrote hello\.py/)

  assert.equal(missingArg.code, 64)
})
