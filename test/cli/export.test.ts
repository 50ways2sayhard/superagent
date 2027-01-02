import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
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

test('superagent conversation export supports stdout, --output, --no-timestamps, and --json', async (t) => {
  const h = await clientHub(t)
  const db = new DatabaseSync(h.dbPath)
  t.after(() => db.close())
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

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

  const outFile = join(tempDir('sa-export-'), 'nested', 'conv.md')
  const [stdoutRes, noTsRes, jsonRes, fileRes] = await Promise.all([
    sa(['conversation', 'export'], env),
    sa(['conversation', 'export', '--no-timestamps'], env),
    sa(['conversation', 'export', '--json'], env),
    sa(['conversation', 'export', '--output', outFile], env),
  ])

  assert.equal(stdoutRes.code, 0, stdoutRes.err)
  assert.match(stdoutRes.out, /# Conversation Transcript/)
  assert.match(stdoutRes.out, /Check auth middleware/)
  assert.match(stdoutRes.out, /Found redirect bug/)
  assert.match(stdoutRes.out, /2026-12-30 14:02/)

  assert.equal(noTsRes.code, 0, noTsRes.err)
  assert.doesNotMatch(noTsRes.out, /2026-12-30 14:02/)

  assert.equal(jsonRes.code, 0, jsonRes.err)
  const parsed = JSON.parse(jsonRes.out) as {
    markdown: string
    suggestedFilename: string
    messageCount: number
  }
  assert.equal(parsed.messageCount, 2)
  assert.match(parsed.suggestedFilename, /^conversation-.*\.md$/)
  assert.match(parsed.markdown, /Check auth middleware/)

  assert.equal(fileRes.code, 0, fileRes.err)
  assert.equal(fileRes.out.trim(), outFile)
  const written = readFileSync(outFile, 'utf8')
  assert.match(written, /Found redirect bug/)
})

test('superagent ticket export supports stdout, --output, --json, and usage validation', async (t) => {
  const h = await clientHub(t)
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  const asked = await sa(['ask', 'write hello.py', '--wait'], env)
  assert.equal(asked.code, 0, asked.err)
  const ticketId = /T-[0-9a-f]{8}/.exec(asked.out)![0]

  const outFile = join(tempDir('sa-ticket-export-'), 'ticket.md')
  const [stdoutRes, fileJsonRes, missingArg] = await Promise.all([
    sa(['ticket', 'export', ticketId], env),
    sa(['ticket', 'export', ticketId, '-o', outFile, '--json'], env),
    sa(['ticket', 'export'], env),
  ])

  assert.equal(stdoutRes.code, 0, stdoutRes.err)
  assert.match(stdoutRes.out, new RegExp(`# Ticket Transcript:.*${ticketId}`))
  assert.match(stdoutRes.out, /write hello\.py/)
  assert.match(stdoutRes.out, /Wrote hello\.py/)

  assert.equal(fileJsonRes.code, 0, fileJsonRes.err)
  const parsed = JSON.parse(fileJsonRes.out) as {
    markdown: string
    suggestedFilename: string
    messageCount: number
    writtenPath: string
  }
  assert.equal(parsed.writtenPath, outFile)
  assert.ok(parsed.messageCount >= 2)
  assert.match(readFileSync(outFile, 'utf8'), /Wrote hello\.py/)

  // Missing ticketId returns exit 64 (UsageError).
  assert.equal(missingArg.code, 64)
})
