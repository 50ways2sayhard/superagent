// Regression & benchmark tests for async bounded archive inspection:
// - Verifies zero synchronous node:fs read/stat calls in archive inspection & diagnostic route paths
// - Verifies UTF-8 boundary clamping on mid-sequence byte slices
// - Verifies bounded reads on 50 MiB synthetic archives (debugArchive, analyzeRunArchive, readRunStream)
// - Verifies event-loop lag stays bounded under concurrent polling on a 50 MiB archive
import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { open } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { monitorEventLoopDelay } from 'node:perf_hooks'
import { test } from 'node:test'
import { debugArchive } from '../../src/hub/inspect/debug.ts'
import {
  analyzeRunArchive,
  clearRunAnalysisCache,
  getRunAnalysisCacheStats,
} from '../../src/hub/inspect/run-analysis.ts'
import { readRunStream } from '../../src/hub/inspect/run-stream.ts'
import {
  trimLeadingIncompleteUtf8,
  trimTrailingIncompleteUtf8,
} from '../../src/hub/inspect/utf8-bounds.ts'
import { openStore } from '../../src/hub/store/db.ts'

async function writeSyntheticArchiveFile(
  filePath: string,
  targetBytes: number,
  options: { prefix?: string; suffix?: string; fillerLine?: string } = {},
): Promise<number> {
  const filler = options.fillerLine ?? `${'x'.repeat(1023)}\n`
  const repeatCount = Math.max(1, Math.floor((1024 * 1024) / Buffer.byteLength(filler, 'utf8')))
  const fillerChunk = Buffer.from(filler.repeat(repeatCount), 'utf8') // ~1 MiB chunk
  const prefixBuf = options.prefix ? Buffer.from(options.prefix, 'utf8') : Buffer.alloc(0)
  const suffixBuf = options.suffix ? Buffer.from(options.suffix, 'utf8') : Buffer.alloc(0)

  const handle = await open(filePath, 'w')
  let written = 0
  try {
    if (prefixBuf.length > 0) {
      await handle.write(prefixBuf, 0, prefixBuf.length, written)
      written += prefixBuf.length
    }
    const bodyTarget = Math.max(0, targetBytes - prefixBuf.length - suffixBuf.length)
    while (written - prefixBuf.length < bodyTarget) {
      const remaining = bodyTarget - (written - prefixBuf.length)
      const toWrite = Math.min(fillerChunk.length, remaining)
      // Align on newline boundary if truncating fillerChunk
      let writeLen = toWrite
      if (toWrite < fillerChunk.length) {
        const lastNl = fillerChunk.lastIndexOf(0x0a, toWrite - 1)
        if (lastNl >= 0) writeLen = lastNl + 1
      }
      await handle.write(fillerChunk, 0, writeLen, written)
      written += writeLen
      if (writeLen < fillerChunk.length) break
    }
    if (suffixBuf.length > 0) {
      await handle.write(suffixBuf, 0, suffixBuf.length, written)
      written += suffixBuf.length
    }
    return written
  } finally {
    await handle.close()
  }
}

test('no synchronous node:fs read/stat calls remain in archive inspection or diagnostics route handlers', () => {
  const root = join(import.meta.dirname, '..', '..')
  const filesNoSyncAtAll = [
    'src/hub/inspect/run-analysis.ts',
    'src/hub/inspect/run-stream.ts',
    'src/api/routes/diagnostics.ts',
  ]
  for (const rel of filesNoSyncAtAll) {
    const src = readFileSync(join(root, rel), 'utf8')
    assert.doesNotMatch(src, /from\s+['"]node:fs['"]/, `${rel} must not import synchronous node:fs`)
    assert.doesNotMatch(
      src,
      /\b(readFileSync|statSync|openSync|readSync|closeSync|existsSync|readdirSync)\b/,
      `${rel} must not invoke synchronous fs helpers`,
    )
  }

  const debugSrc = readFileSync(join(root, 'src/hub/inspect/debug.ts'), 'utf8')
  assert.doesNotMatch(debugSrc, /\b(readFileSync|statSync|openSync|readSync|closeSync)\b/)
  const debugArchiveStart = debugSrc.indexOf('export async function debugArchive')
  assert.ok(debugArchiveStart >= 0, 'debugArchive must be async')
  const debugArchiveEnd = debugSrc.indexOf('export interface DebugStateOptions', debugArchiveStart)
  const debugArchiveBody = debugSrc.slice(debugArchiveStart, debugArchiveEnd)
  assert.doesNotMatch(debugArchiveBody, /\bexistsSync\b/, 'debugArchive must not call existsSync')
})

test('UTF-8 boundary clamping trims partial leading and trailing multi-byte sequences safely', () => {
  // 'A' (1B) + 'é' (2B: C3 A9) + '中' (3B: E4 B8 AD) + '🚀' (4B: F0 9F 9A 80) + 'Z' (1B)
  const full = Buffer.from('Aé中🚀Z', 'utf8')
  assert.equal(full.length, 1 + 2 + 3 + 4 + 1)

  // Trailing cuts inside 2-byte, 3-byte, and 4-byte sequences
  assert.equal(trimTrailingIncompleteUtf8(full.subarray(0, 2)).toString('utf8'), 'A')
  assert.equal(trimTrailingIncompleteUtf8(full.subarray(0, 3)).toString('utf8'), 'Aé')
  assert.equal(trimTrailingIncompleteUtf8(full.subarray(0, 4)).toString('utf8'), 'Aé')
  assert.equal(trimTrailingIncompleteUtf8(full.subarray(0, 5)).toString('utf8'), 'Aé')
  assert.equal(trimTrailingIncompleteUtf8(full.subarray(0, 6)).toString('utf8'), 'Aé中')
  assert.equal(trimTrailingIncompleteUtf8(full.subarray(0, 7)).toString('utf8'), 'Aé中')
  assert.equal(trimTrailingIncompleteUtf8(full.subarray(0, 8)).toString('utf8'), 'Aé中')
  assert.equal(trimTrailingIncompleteUtf8(full.subarray(0, 9)).toString('utf8'), 'Aé中')
  assert.equal(trimTrailingIncompleteUtf8(full.subarray(0, 10)).toString('utf8'), 'Aé中🚀')

  // Leading cuts inside multi-byte sequences
  assert.equal(trimLeadingIncompleteUtf8(full.subarray(2)).toString('utf8'), '中🚀Z')
  assert.equal(trimLeadingIncompleteUtf8(full.subarray(4)).toString('utf8'), '🚀Z')
  assert.equal(trimLeadingIncompleteUtf8(full.subarray(5)).toString('utf8'), '🚀Z')
  assert.equal(trimLeadingIncompleteUtf8(full.subarray(7)).toString('utf8'), 'Z')
  assert.equal(trimLeadingIncompleteUtf8(full.subarray(9)).toString('utf8'), 'Z')
})

test('debugArchive reads bounded slices and backward tailLines on a 50 MiB synthetic archive', async () => {
  const workDir = mkdtempSync(join(tmpdir(), 'sa-debug-archive-50m-'))
  const archiveDir = join(workDir, 'archive')
  const dbPath = join(workDir, 'hub.db')
  const db = openStore(dbPath)
  try {
    const { mkdirSync } = await import('node:fs')
    mkdirSync(archiveDir, { recursive: true })

    // Seed ticket, assignment, and assignment.ended journal entry pointing to archiveDir.
    db.prepare(
      "INSERT INTO ticket (id, short_name, mandate, channel, phase, placement, created_at) VALUES ('T-big', 't-big', '{}', 'gui:alice', 'ended', '{}', 1000)",
    ).run()
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, attempt, created_at) VALUES ('A-big', 'T-big', 'ended', 'work', 'p', '[]', 1, 1000)",
    ).run()
    db.prepare(
      "INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (1000, 'assignment.ended', 'T-big', 'A-big', ?)",
    ).run(JSON.stringify({ archive: archiveDir }))

    // Create a 50 MiB stream.jsonl with a secret near offset 0 and a secret in the last 50 lines.
    const prefix = 'HEADER_LINE_0 Authorization: Bearer top-secret-prefix-token-12345 中文🚀\n'
    const tailLinesArr: string[] = []
    for (let i = 1; i <= 50; i++) {
      if (i === 42) {
        tailLinesArr.push(`TAIL_LINE_${i} Authorization: Bearer super-secret-tail-token-99999`)
      } else {
        tailLinesArr.push(`TAIL_LINE_${i} ok`)
      }
    }
    const suffix = `${tailLinesArr.join('\n')}\n`
    const totalBytes = await writeSyntheticArchiveFile(
      join(archiveDir, 'stream.jsonl'),
      50 * 1024 * 1024,
      {
        prefix,
        suffix,
      },
    )
    assert.ok(totalBytes >= 50 * 1024 * 1024 - 2048)

    const ctx = { db, now: () => 2000 }

    // 1. tailLines: 50 returns the exact last 50 elements (49 lines + trailing empty string from trailing \n)
    //    matching raw.split('\n').slice(-50).join('\n'), with secrets redacted and truncated: true.
    const tailRes = await debugArchive(ctx, 'A-big', { file: 'stream.jsonl', tailLines: 50 })
    assert.equal(tailRes.ok, true)
    assert.equal(tailRes.totalBytes, totalBytes)
    assert.equal(tailRes.truncated, true)
    assert.doesNotMatch(tailRes.content, /super-secret-tail-token-99999/)
    assert.match(tailRes.content, /TAIL_LINE_42 Authorization: Bearer \[REDACTED\]/)
    assert.match(tailRes.content, /TAIL_LINE_50 ok\n$/)
    assert.equal(tailRes.content.includes('TAIL_LINE_1 '), false) // 50 elements including trailing '' starts at TAIL_LINE_2
    assert.equal(tailRes.content.startsWith('TAIL_LINE_2 ok\n'), true)

    // 2. offset: 0, limitBytes: 4096 returns bounded slice with redacted prefix and truncated: true.
    const headRes = await debugArchive(ctx, 'A-big', {
      file: 'stream.jsonl',
      offset: 0,
      limitBytes: 4096,
    })
    assert.equal(headRes.ok, true)
    assert.equal(headRes.totalBytes, totalBytes)
    assert.equal(headRes.truncated, true)
    assert.doesNotMatch(headRes.content, /top-secret-prefix-token-12345/)
    assert.match(headRes.content, /^HEADER_LINE_0 Authorization: Bearer \[REDACTED\] 中文🚀\n/)
    assert.ok(headRes.content.length <= 4096)

    // 3. Mid-UTF-8 offset does not emit replacement characters (\uFFFD).
    const utf8Start = Buffer.from(
      'HEADER_LINE_0 Authorization: Bearer top-secret-prefix-token-12345 ',
      'utf8',
    ).length
    const midUtf8Res = await debugArchive(ctx, 'A-big', {
      file: 'stream.jsonl',
      offset: utf8Start + 1, // lands inside '中' (3-byte UTF-8)
      limitBytes: 512,
    })
    assert.equal(midUtf8Res.ok, true)
    assert.equal(midUtf8Res.content.includes('\uFFFD'), false)
    assert.equal(midUtf8Res.content.startsWith('文🚀\n'), true)

    // 4. Pathological 4 MiB file with zero newlines (>64x the 64 KiB tail budget) stays bounded and returns truncated: true.
    const noNlPath = join(archiveDir, 'stderr.log')
    const noNlHandle = await open(noNlPath, 'w')
    try {
      const chunk = Buffer.alloc(1024 * 1024, 0x61) // 1 MiB of 'a'
      for (let i = 0; i < 4; i++) {
        await noNlHandle.write(chunk, 0, chunk.length, i * chunk.length)
      }
    } finally {
      await noNlHandle.close()
    }
    const noNlRes = await debugArchive(ctx, 'A-big', {
      file: 'stderr.log',
      tailLines: 50,
      limitBytes: 4096,
    })
    assert.equal(noNlRes.ok, true)
    assert.equal(noNlRes.truncated, true)
    assert.equal(noNlRes.content.length, 4096)

    // 5. Missing file returns 404 with file-not-found message; missing dir returns archive-not-available.
    const missingFile = await debugArchive(ctx, 'A-big', { file: 'summary.json' })
    assert.equal(missingFile.ok, false)
    assert.equal(missingFile.status, 404)
    assert.match(missingFile.error, /archive file summary\.json not found/)

    rmSync(archiveDir, { recursive: true, force: true })
    const missingDir = await debugArchive(ctx, 'A-big', { file: 'stderr.log' })
    assert.equal(missingDir.ok, false)
    assert.equal(missingDir.status, 404)
    assert.match(missingDir.error, /archive not available/)
  } finally {
    db.close()
    rmSync(workDir, { recursive: true, force: true })
  }
})

test('analyzeRunArchive caps stream.jsonl reads at MAX_STREAM_BYTES (32 MiB) and handles missing archives', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-run-analysis-36m-'))
  try {
    // Missing directory returns undefined without throwing.
    assert.equal(await analyzeRunArchive(join(dir, 'nonexistent'), 5000), undefined)

    writeFileSync(join(dir, 'summary.json'), JSON.stringify({ durationMs: 8000 }))
    const earlyEvent = `${JSON.stringify({
      type: 'assistant',
      at: 2000,
      message: {
        content: [
          { type: 'tool_use', id: 'tu-early', name: 'Read', input: { file_path: 'src/early.ts' } },
        ],
      },
    })}\n`
    const lateEvent = `${JSON.stringify({
      type: 'assistant',
      at: 9000,
      message: {
        content: [
          {
            type: 'tool_use',
            id: 'tu-late',
            name: 'Read',
            input: { file_path: 'src/past-32mib.ts' },
          },
        ],
      },
    })}\n`

    // Write 33 MiB stream.jsonl: earlyEvent at offset 0, filler past 32 MiB, lateEvent past 32 MiB.
    await writeSyntheticArchiveFile(join(dir, 'stream.jsonl'), 33 * 1024 * 1024, {
      prefix: earlyEvent,
      suffix: lateEvent,
      fillerLine: `${JSON.stringify({ type: 'superagent.turn', purpose: 'work', pad: 'p'.repeat(4000) })}\n`,
    })

    const res = await analyzeRunArchive(dir)
    assert.ok(res)
    assert.equal(res.timingBreakdown.totalMs, 8000)
    assert.equal(
      res.effects.some((e) => e.target === 'src/early.ts'),
      true,
      'event before 32 MiB must be analyzed',
    )
    assert.equal(
      res.effects.some((e) => e.target === 'src/past-32mib.ts'),
      false,
      'event past MAX_STREAM_BYTES (32 MiB) must not be read',
    )
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('analyzeRunArchive deduplicates concurrent parses and preserves UTF-8 and partial lines across 256 KiB chunk boundaries', async () => {
  clearRunAnalysisCache()
  const dir = mkdtempSync(join(tmpdir(), 'sa-run-analysis-dedupe-'))
  try {
    writeFileSync(join(dir, 'summary.json'), JSON.stringify({ durationMs: 12_000 }))

    // Place a line with multi-byte UTF-8 characters right across the 256 KiB chunk boundary.
    const targetBoundary = 256 * 1024
    const padPrefix = `${JSON.stringify({ type: 'superagent.turn', purpose: 'work', pad: 'a'.repeat(1000) })}\n`
    const padPrefixBytes = Buffer.byteLength(padPrefix, 'utf8')
    const repeatCount = Math.floor((targetBoundary - 40) / padPrefixBytes)
    const boundaryEvent = `${JSON.stringify({
      type: 'assistant',
      at: 3000,
      message: {
        content: [
          {
            type: 'tool_use',
            id: 'tu-utf8',
            name: 'Read',
            input: { file_path: 'src/边界中文🚀/file.ts' },
          },
        ],
      },
    })}\r\n`
    const tailEvent = `${JSON.stringify({
      type: 'assistant',
      at: 5000,
      message: {
        content: [
          { type: 'tool_use', id: 'tu-tail', name: 'Bash', input: { command: 'npm test' } },
        ],
      },
    })}\n`

    writeFileSync(
      join(dir, 'stream.jsonl'),
      padPrefix.repeat(repeatCount) + boundaryEvent + padPrefix.repeat(20) + tailEvent,
    )

    // Launch 6 concurrent requests for the same uncached archive.
    const results = await Promise.all(
      Array.from({ length: 6 }, () => analyzeRunArchive(dir, 12_000)),
    )
    for (const r of results) {
      assert.ok(r)
      assert.deepEqual(r, results[0])
      assert.equal(r.timingBreakdown.totalMs, 12_000)
      assert.equal(
        r.effects.some((e) => e.target === 'src/边界中文🚀/file.ts'),
        true,
        'UTF-8 multi-byte target spanning 256 KiB boundary must parse without corruption',
      )
      assert.equal(
        r.effects.some((e) => e.target === 'npm test'),
        true,
      )
    }

    const afterConcurrent = getRunAnalysisCacheStats()
    assert.equal(afterConcurrent.misses, 1, 'overlapping calls must share one parse')
    assert.equal(
      afterConcurrent.deduped,
      5,
      '5 concurrent callers must attach to the in-flight parse',
    )

    // Subsequent call hits the cache directly.
    const warm = await analyzeRunArchive(dir, 12_000)
    assert.deepEqual(warm, results[0])
    const afterWarm = getRunAnalysisCacheStats()
    assert.equal(afterWarm.hits, 1)
    assert.equal(afterWarm.misses, 1)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('analyzeRunArchive evicts least-recently-used entries when cache exceeds capacity', async () => {
  clearRunAnalysisCache()
  const { maxEntries } = getRunAnalysisCacheStats()
  const root = mkdtempSync(join(tmpdir(), 'sa-run-analysis-lru-'))
  try {
    const { mkdirSync } = await import('node:fs')
    const dirs: string[] = []
    for (let i = 0; i < maxEntries + 2; i++) {
      const d = join(root, `run-${i}`)
      mkdirSync(d)
      writeFileSync(join(d, 'summary.json'), JSON.stringify({ durationMs: 1000 + i }))
      dirs.push(d)
    }

    // Fill cache to exact capacity.
    for (let i = 0; i < maxEntries; i++) {
      const res = await analyzeRunArchive(dirs[i])
      assert.equal(res?.timingBreakdown.totalMs, 1000 + i)
    }
    let stats = getRunAnalysisCacheStats()
    assert.equal(stats.size, maxEntries)
    assert.equal(stats.misses, maxEntries)
    assert.equal(stats.evictions, 0)

    // Touch dirs[0] so it becomes most-recently-used; dirs[1] is now least-recently-used.
    await analyzeRunArchive(dirs[0])
    stats = getRunAnalysisCacheStats()
    assert.equal(stats.hits, 1)

    // Insert one more entry -> must evict dirs[1], not dirs[0].
    await analyzeRunArchive(dirs[maxEntries])
    stats = getRunAnalysisCacheStats()
    assert.equal(stats.size, maxEntries)
    assert.equal(stats.evictions, 1)

    // dirs[0] should still be a cache hit.
    const hitsBefore = stats.hits
    const missesBefore = stats.misses
    await analyzeRunArchive(dirs[0])
    stats = getRunAnalysisCacheStats()
    assert.equal(stats.hits, hitsBefore + 1)
    assert.equal(stats.misses, missesBefore)

    // dirs[1] was evicted, so accessing it triggers a cache miss and another eviction.
    await analyzeRunArchive(dirs[1])
    stats = getRunAnalysisCacheStats()
    assert.equal(stats.misses, missesBefore + 1)
    assert.equal(stats.evictions, 2)
    assert.equal(stats.size, maxEntries)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('readRunStream handles missing archive files gracefully and reads incrementally without blocking', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-run-stream-async-'))
  try {
    const empty = await readRunStream(join(dir, 'does-not-exist'), {
      assignmentId: 'A-1',
      running: true,
    })
    assert.deepEqual(empty.events, [])
    assert.equal(empty.stderr, '')
    assert.equal(empty.totalBytes, 0)
    assert.equal(empty.hasMore, false)

    const l1 = JSON.stringify({ type: 'system', subtype: 'init' })
    const l2 = JSON.stringify({
      type: 'assistant',
      message: { content: [{ type: 'text', text: 'hello' }] },
    })
    writeFileSync(join(dir, 'stream.jsonl'), `${l1}\n${l2}\n{"partial":true`)
    writeFileSync(join(dir, 'stderr.log'), 'err1\nerr2')

    const c1 = await readRunStream(dir, {
      assignmentId: 'A-1',
      running: true,
      offset: 0,
      stderrOffset: 0,
    })
    assert.equal(c1.events.length, 2)
    assert.equal(c1.stderr, 'err1\n')
    assert.equal(c1.nextOffset, Buffer.byteLength(`${l1}\n${l2}\n`, 'utf8'))
    assert.equal(c1.nextStderrOffset, Buffer.byteLength('err1\n', 'utf8'))

    const c2 = await readRunStream(dir, {
      assignmentId: 'A-1',
      running: false,
      offset: c1.nextOffset,
      stderrOffset: c1.nextStderrOffset,
    })
    assert.equal(c2.events.length, 1)
    assert.equal(c2.stderr, 'err2')
    assert.equal(c2.hasMore, false)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('concurrent polling on 50 MiB archives keeps event-loop lag low compared to full-file readFileSync', async () => {
  const workDir = mkdtempSync(join(tmpdir(), 'sa-el-lag-50m-'))
  const archiveDir = join(workDir, 'archive')
  const dbPath = join(workDir, 'hub.db')
  const db = openStore(dbPath)
  try {
    const { mkdirSync } = await import('node:fs')
    mkdirSync(archiveDir, { recursive: true })

    db.prepare(
      "INSERT INTO ticket (id, short_name, mandate, channel, phase, placement, created_at) VALUES ('T-lag', 't-lag', '{}', 'gui:alice', 'ended', '{}', 1000)",
    ).run()
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, attempt, created_at) VALUES ('A-lag', 'T-lag', 'ended', 'work', 'p', '[]', 1, 1000)",
    ).run()
    db.prepare(
      "INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (1000, 'assignment.ended', 'T-lag', 'A-lag', ?)",
    ).run(JSON.stringify({ archive: archiveDir }))

    const streamPath = join(archiveDir, 'stream.jsonl')
    const fillerLine = `${JSON.stringify({ type: 'superagent.turn', purpose: 'work', pad: 'x'.repeat(2000) })}\n`
    await writeSyntheticArchiveFile(streamPath, 50 * 1024 * 1024, { fillerLine })
    await writeSyntheticArchiveFile(join(archiveDir, 'stderr.log'), 4 * 1024 * 1024, {
      fillerLine: `stderr line ${'e'.repeat(1000)}\n`,
    })

    const ctx = { db, now: () => 2000 }

    // Warm up SQLite statements and V8 before sampling event-loop delay.
    await Promise.all([
      readRunStream(archiveDir, {
        assignmentId: 'A-lag',
        running: true,
        offset: 0,
        stderrOffset: 0,
      }),
      debugArchive(ctx, 'A-lag', { file: 'stream.jsonl', tailLines: 50 }),
    ])

    const asyncHistogram = monitorEventLoopDelay({ resolution: 1 })
    asyncHistogram.enable()
    try {
      // Simulate concurrent GUI polling bursts (run/stream + debug/archive tailLines & offset)
      for (let round = 0; round < 10; round++) {
        await Promise.all([
          readRunStream(archiveDir, {
            assignmentId: 'A-lag',
            running: true,
            offset: round * 65_536,
            stderrOffset: 0,
          }),
          debugArchive(ctx, 'A-lag', { file: 'stream.jsonl', tailLines: 50 }),
          debugArchive(ctx, 'A-lag', {
            file: 'stream.jsonl',
            offset: round * 4096,
            limitBytes: 4096,
          }),
          debugArchive(ctx, 'A-lag', { file: 'stderr.log', tailLines: 50 }),
        ])
        await new Promise((r) => setTimeout(r, 5))
      }
    } finally {
      asyncHistogram.disable()
    }

    // Measure synchronous full-file readFileSync baseline on the exact same 50 MiB file.
    const syncHistogram = monitorEventLoopDelay({ resolution: 1 })
    syncHistogram.enable()
    try {
      await new Promise((r) => setTimeout(r, 2))
      const raw = readFileSync(streamPath, 'utf8')
      assert.ok(raw.length > 0)
      await new Promise((r) => setTimeout(r, 2))
    } finally {
      syncHistogram.disable()
    }

    const asyncP95Ms = asyncHistogram.percentile(95) / 1e6
    const syncMaxMs = syncHistogram.max / 1e6
    assert.ok(
      asyncP95Ms < syncMaxMs,
      `expected async p95 event-loop lag (${asyncP95Ms.toFixed(2)} ms) < sync readFileSync max lag (${syncMaxMs.toFixed(2)} ms)`,
    )
    assert.ok(
      asyncP95Ms < 100,
      `expected async p95 event-loop lag < 100 ms during 50 MiB archive polling, got ${asyncP95Ms.toFixed(2)} ms`,
    )
  } finally {
    db.close()
    rmSync(workDir, { recursive: true, force: true })
  }
})
