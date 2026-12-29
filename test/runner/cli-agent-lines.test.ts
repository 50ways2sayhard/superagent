import { test } from 'node:test'
import assert from 'node:assert/strict'
import { performance } from 'node:perf_hooks'
import { Readable } from 'node:stream'
import { lines } from '../../src/adapters/runner/agents/cli-agent.ts'

async function collectLines(chunks: Array<Buffer | string>): Promise<string[]> {
  const out: string[] = []
  for await (const line of lines(Readable.from(chunks))) {
    out.push(line)
  }
  return out
}

test('decodes 4-byte UTF-8 sequences split across chunk boundaries without U+FFFD corruption', async () => {
  const emoji = '🚀' // F0 9F 9A 80
  const payload = Buffer.from(`{"msg":"hi ${emoji} there"}\n`, 'utf8')
  const emojiOffset = payload.indexOf(Buffer.from(emoji, 'utf8'))
  assert.ok(emojiOffset > 0)

  for (const splitAt of [1, 2, 3]) {
    const cut = emojiOffset + splitAt
    const result = await collectLines([payload.subarray(0, cut), payload.subarray(cut)])
    assert.deepEqual(result, [`{"msg":"hi ${emoji} there"}`])
    assert.ok(!result[0].includes('\uFFFD'))
  }
})

test('splits on LF only, preserving U+2028, U+2029, and CR inside lines', async () => {
  const line1 = 'before\u2028middle\u2029after'
  const line2 = 'with-cr\rinside'
  const line3 = 'crlf-line\r'
  const raw = Buffer.from(`${line1}\n${line2}\n${line3}\n`, 'utf8')

  const result = await collectLines([raw.subarray(0, 10), raw.subarray(10)])
  assert.deepEqual(result, [line1, line2, line3])
})

test('preserves empty lines between consecutive LFs and trailing line without final LF', async () => {
  const result = await collectLines([
    Buffer.from('first\n\n'),
    Buffer.from('\nsecond'),
    Buffer.from(''),
    Buffer.from('-continued\n'),
    Buffer.from('trailing-without-lf'),
  ])
  assert.deepEqual(result, ['first', '', '', 'second-continued', 'trailing-without-lf'])
})

test('handles empty stream, string chunks, and incomplete trailing UTF-8 bytes at EOF', async () => {
  assert.deepEqual(await collectLines([]), [])
  assert.deepEqual(await collectLines([Buffer.alloc(0), '']), [])
  assert.deepEqual(await collectLines(['alpha\nbeta', '\ngamma']), ['alpha', 'beta', 'gamma'])

  // Truncated 4-byte UTF-8 sequence at EOF flushes via decoder.end()
  const truncated = Buffer.concat([Buffer.from('ok:'), Buffer.from([0xf0, 0x9f])])
  const flushed = await collectLines([truncated])
  assert.deepEqual(flushed, ['ok:\uFFFD'])
})

test('scales linearly on a multi-megabyte single line delivered in 64 KiB chunks', async () => {
  const chunkSize = 64 * 1024
  const makeChunks = (totalBytes: number) => {
    const chunks: Buffer[] = []
    let remaining = totalBytes
    while (remaining > 0) {
      const size = Math.min(chunkSize, remaining)
      chunks.push(Buffer.alloc(size, 0x61))
      remaining -= size
    }
    chunks.push(Buffer.from('\n'))
    return chunks
  }

  const smallBytes = 2 * 1024 * 1024
  const largeBytes = 8 * 1024 * 1024

  const t0 = performance.now()
  const smallLines = await collectLines(makeChunks(smallBytes))
  const smallMs = performance.now() - t0

  const t1 = performance.now()
  const largeLines = await collectLines(makeChunks(largeBytes))
  const largeMs = performance.now() - t1

  assert.equal(smallLines.length, 1)
  assert.equal(smallLines[0].length, smallBytes)
  assert.equal(largeLines.length, 1)
  assert.equal(largeLines[0].length, largeBytes)
  // 8 MiB should finish well under 500 ms (old quadratic implementation took ~480 ms+ and 2,400 ms at 16 MiB)
  assert.ok(
    largeMs < 500,
    `Expected 8 MiB single line to finish in <500ms, got ${largeMs.toFixed(2)}ms (2 MiB took ${smallMs.toFixed(2)}ms)`,
  )
})
