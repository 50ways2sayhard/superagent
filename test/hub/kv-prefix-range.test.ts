import assert from 'node:assert/strict'
import { test } from 'node:test'
import { openStore, type Db } from '../../src/hub/store/db.ts'
import {
  deleteStateByPrefix,
  escapeLikePrefix,
  listStateByPrefix,
  listStateByPrefixes,
  prefixUpperBound,
  setState,
} from '../../src/hub/repos/kv.ts'
import { inspector } from '../../src/hub/inspect/index.ts'
import { getPlanDetail, PLAN_STATUS_CODE } from '../../src/hub/orchestration/plans/plans.ts'

interface CapturedQuery {
  sql: string
  params: unknown[]
  plan: string[]
}

function captureQueriesWithPlans<T>(db: Db, fn: () => T): { result: T; queries: CapturedQuery[] } {
  const queries: CapturedQuery[] = []
  const origPrepare = db.prepare.bind(db)
  db.prepare = ((sql: string) => {
    const stmt = origPrepare(sql)
    const origAll = stmt.all.bind(stmt)
    const origGet = stmt.get.bind(stmt)
    const origRun = stmt.run.bind(stmt)
    const explain = (params: unknown[]) => {
      const rows = origPrepare(`EXPLAIN QUERY PLAN ${sql}`).all(
        ...(params as Parameters<typeof origAll>),
      ) as unknown as { detail: string }[]
      return rows.map((r) => r.detail)
    }
    stmt.all = ((...params: unknown[]) => {
      queries.push({ sql, params, plan: explain(params) })
      return origAll(...(params as Parameters<typeof origAll>))
    }) as typeof stmt.all
    stmt.get = ((...params: unknown[]) => {
      queries.push({ sql, params, plan: explain(params) })
      return origGet(...(params as Parameters<typeof origGet>))
    }) as typeof stmt.get
    stmt.run = ((...params: unknown[]) => {
      queries.push({ sql, params, plan: explain(params) })
      return origRun(...(params as Parameters<typeof origRun>))
    }) as typeof stmt.run
    return stmt
  }) as typeof db.prepare
  try {
    const result = fn()
    return { result, queries }
  } finally {
    db.prepare = origPrepare
  }
}

test('prefixUpperBound computes exact exclusive UTF-8 upper bounds and skips UTF-16 surrogates', () => {
  assert.equal(prefixUpperBound(''), undefined)
  assert.equal(prefixUpperBound('a'), 'b')
  assert.equal(prefixUpperBound('ticket_title:'), 'ticket_title;')
  assert.equal(prefixUpperBound('a%'), 'a&')
  assert.equal(prefixUpperBound('a_'), 'a`')
  assert.equal(prefixUpperBound('a\\'), 'a]')
  assert.equal(prefixUpperBound('a*'), 'a+')

  // Surrogate skip: 0xD7FF -> 0xE000 (skipping 0xD800..0xDFFF)
  assert.equal(prefixUpperBound('\u{D7FF}'), '\u{E000}')
  assert.equal(prefixUpperBound('key:\u{D7FF}'), 'key:\u{E000}')

  // BMP -> astral boundary: 0xFFFF -> 0x10000
  assert.equal(prefixUpperBound('key:\u{FFFF}'), 'key:\u{10000}')

  // Astral plane code point
  assert.equal(prefixUpperBound('🚀'), '🚁')

  // Trailing 0x10FFFF carries into preceding code point
  assert.equal(prefixUpperBound('a\u{10FFFF}'), 'b')
  assert.equal(prefixUpperBound('ab\u{10FFFF}\u{10FFFF}'), 'ac')
  assert.equal(prefixUpperBound('\u{D7FF}\u{10FFFF}'), '\u{E000}')

  // Lone UTF-16 surrogates are normalized to U+FFFD (matching SQLite UTF-8 encoding)
  const loneHigh = String.fromCharCode(0xd800)
  const loneLow = String.fromCharCode(0xdc00)
  assert.equal(prefixUpperBound(loneHigh), '\uFFFE')
  assert.equal(prefixUpperBound(loneLow), '\uFFFE')
  assert.equal(prefixUpperBound(`key:${loneHigh}`), 'key:\uFFFE')
  assert.equal(prefixUpperBound(`${loneHigh}\u{10FFFF}`), '\uFFFE')

  // All code points at max 0x10FFFF have no upper bound
  assert.equal(prefixUpperBound('\u{10FFFF}'), undefined)
  assert.equal(prefixUpperBound('\u{10FFFF}\u{10FFFF}'), undefined)

  // escapeLikePrefix remains exported for external callers
  assert.equal(escapeLikePrefix('a%b_c\\'), 'a\\%b\\_c\\\\%')
})

test('listStateByPrefix matches exact binary prefixes for ASCII, SQL wildcards, Unicode, max code points, and empty prefix', () => {
  const db = openStore(':memory:')
  try {
    const entries: [string, string][] = [
      ['alpha:1', 'v1'],
      ['alpha:2', 'v2'],
      ['alpha:', 'v-exact'],
      ['ALPHA:1', 'v-upper'],
      ['alpha;1', 'v-next-char'],
      ['alph', 'v-shorter'],
      ['wild:%_\\*:a', 'w1'],
      ['wild:%_\\*:b', 'w2'],
      ['wild:XX\\*:c', 'w-not-match'],
      ['wild:%X\\*:d', 'w-not-match-2'],
      ['uni:中文:1', 'u1'],
      ['uni:中文:2', 'u2'],
      ['uni:中旅:1', 'u-other'],
      ['uni:🚀:1', 'emoji1'],
      ['uni:🚁:1', 'emoji-next'],
      ['sur:\u{D7FF}a', 'sur1'],
      ['sur:\u{E000}a', 'sur-next'],
      [`lone:${String.fromCharCode(0xd800)}x`, 'lone1'],
      ['max:\u{10FFFF}a', 'max1'],
      ['max;\u{0000}', 'max-next'],
      ['\u{10FFFF}\u{10FFFF}a', 'allmax1'],
      ['\u{10FFFF}\u{10FFFF}', 'allmax2'],
      ['\u{10FFFF}a', 'allmax-shorter'],
    ]
    for (const [k, v] of entries) setState(db, k, v)

    // Binary case-sensitive ASCII prefix
    assert.deepEqual(listStateByPrefix(db, 'alpha:'), [
      { key: 'alpha:', value: 'v-exact' },
      { key: 'alpha:1', value: 'v1' },
      { key: 'alpha:2', value: 'v2' },
    ])
    assert.deepEqual(listStateByPrefix(db, 'ALPHA:'), [{ key: 'ALPHA:1', value: 'v-upper' }])

    // SQL wildcard characters matched literally
    assert.deepEqual(listStateByPrefix(db, 'wild:%_\\*:'), [
      { key: 'wild:%_\\*:a', value: 'w1' },
      { key: 'wild:%_\\*:b', value: 'w2' },
    ])

    // Unicode (CJK, astral emoji, surrogate boundary)
    assert.deepEqual(listStateByPrefix(db, 'uni:中文:'), [
      { key: 'uni:中文:1', value: 'u1' },
      { key: 'uni:中文:2', value: 'u2' },
    ])
    assert.deepEqual(listStateByPrefix(db, 'uni:🚀'), [{ key: 'uni:🚀:1', value: 'emoji1' }])
    assert.deepEqual(listStateByPrefix(db, 'sur:\u{D7FF}'), [
      { key: 'sur:\u{D7FF}a', value: 'sur1' },
    ])
    // Lone surrogate normalizes to U+FFFD, matching SQLite's UTF-8 encoding
    assert.deepEqual(listStateByPrefix(db, `lone:${String.fromCharCode(0xd800)}`), [
      { key: 'lone:\uFFFDx', value: 'lone1' },
    ])
    assert.deepEqual(listStateByPrefix(db, 'max:\u{10FFFF}'), [
      { key: 'max:\u{10FFFF}a', value: 'max1' },
    ])

    // All-0x10FFFF prefix uses lower-bound-only range
    assert.deepEqual(listStateByPrefix(db, '\u{10FFFF}\u{10FFFF}'), [
      { key: '\u{10FFFF}\u{10FFFF}', value: 'allmax2' },
      { key: '\u{10FFFF}\u{10FFFF}a', value: 'allmax1' },
    ])

    // Empty prefix returns all rows
    assert.equal(listStateByPrefix(db, '').length, entries.length)
  } finally {
    db.close()
  }
})

test('listStateByPrefixes deduplicates, collapses overlapping prefixes, and handles empty/wildcard/Unicode inputs', () => {
  const db = openStore(':memory:')
  try {
    setState(db, 'a:1', '1')
    setState(db, 'a:b:1', '2')
    setState(db, 'a:b:c:1', '3')
    setState(db, 'b:1', '4')
    setState(db, 'c:%_\\:1', '5')
    setState(db, 'c:XX\\:2', '6')
    setState(db, 'd:🚀:1', '7')
    setState(db, 'unrelated:1', '8')
    setState(db, '\u{10FFFF}x', '9')

    assert.equal(listStateByPrefixes(db, []).size, 0)
    assert.equal(listStateByPrefixes(db, ['', '']).size, 0)

    const captured = captureQueriesWithPlans(db, () =>
      listStateByPrefixes(db, ['a:b:c:', 'a:', 'a:b:', 'a:', 'c:%_\\:', 'd:🚀:', '\u{10FFFF}', '']),
    )

    assert.deepEqual(
      new Map([...captured.result.entries()].sort(([k1], [k2]) => (k1 < k2 ? -1 : 1))),
      new Map([
        ['a:1', '1'],
        ['a:b:1', '2'],
        ['a:b:c:1', '3'],
        ['c:%_\\:1', '5'],
        ['d:🚀:1', '7'],
        ['\u{10FFFF}x', '9'],
      ]),
    )

    // Overlapping 'a:b:' and 'a:b:c:' and duplicate 'a:' collapsed into a single 'a:' branch,
    // yielding 4 branches total ('a:', 'c:%_\:', 'd:🚀:', '\u{10FFFF}')
    assert.equal(captured.queries.length, 1)
    const unionBranches = captured.queries[0]!.sql.split(' UNION ALL ')
    assert.equal(unionBranches.length, 4)
  } finally {
    db.close()
  }
})

test('listStateByPrefixes chunks >200 disjoint prefixes into multiple indexed UNION ALL queries', () => {
  const db = openStore(':memory:')
  try {
    const totalPrefixes = 250
    const prefixes: string[] = []
    db.exec('BEGIN')
    for (let i = 0; i < totalPrefixes; i++) {
      const prefix = `p${String(i).padStart(3, '0')}:`
      prefixes.push(prefix)
      setState(db, `${prefix}val`, `v-${i}`)
    }
    setState(db, 'other:unmatched', 'ignore')
    db.exec('COMMIT')

    const captured = captureQueriesWithPlans(db, () => listStateByPrefixes(db, prefixes))

    assert.equal(captured.result.size, totalPrefixes)
    for (let i = 0; i < totalPrefixes; i++) {
      assert.equal(captured.result.get(`p${String(i).padStart(3, '0')}:val`), `v-${i}`)
    }
    assert.equal(captured.result.has('other:unmatched'), false)

    // 250 prefixes split across two chunks of 200 and 50 UNION ALL branches
    assert.equal(captured.queries.length, 2)
    assert.equal(captured.queries[0]!.sql.split(' UNION ALL ').length, 200)
    assert.equal(captured.queries[1]!.sql.split(' UNION ALL ').length, 50)

    for (const [idx, expectedBranches] of [200, 50].entries()) {
      const q = captured.queries[idx]!
      const searchLines = q.plan.filter((line) =>
        line.includes('SEARCH hub_state USING INDEX sqlite_autoindex_hub_state_1'),
      )
      assert.equal(searchLines.length, expectedBranches)
      assert.equal(
        q.plan.some((line) => line.includes('SCAN hub_state')),
        false,
      )
    }
  } finally {
    db.close()
  }
})

test('deleteStateByPrefix deletes exact prefix matches and returns accurate deletion counts', () => {
  const db = openStore(':memory:')
  try {
    setState(db, 'del:1', '1')
    setState(db, 'del:2', '2')
    setState(db, 'DEL:3', '3')
    setState(db, 'del;4', '4')
    setState(db, 'wild_%\\:1', 'w1')
    setState(db, 'wild_%\\:2', 'w2')
    setState(db, 'wildXX\\:3', 'w3')
    setState(db, 'uni:中文:1', 'u1')
    setState(db, 'uni:中文:2', 'u2')
    setState(db, '\u{10FFFF}a', 'm1')
    setState(db, 'keep:1', 'k1')

    assert.equal(deleteStateByPrefix(db, 'del:'), 2)
    assert.equal(deleteStateByPrefix(db, 'del:'), 0)
    assert.equal(deleteStateByPrefix(db, 'wild_%\\:'), 2)
    assert.equal(deleteStateByPrefix(db, 'uni:中文:'), 2)
    assert.equal(deleteStateByPrefix(db, '\u{10FFFF}'), 1)

    assert.deepEqual(
      listStateByPrefix(db, '')
        .map((r) => r.key)
        .sort(),
      ['DEL:3', 'del;4', 'keep:1', 'wildXX\\:3'],
    )

    // Empty prefix deletes all remaining rows
    assert.equal(deleteStateByPrefix(db, ''), 4)
    assert.deepEqual(listStateByPrefix(db, ''), [])
  } finally {
    db.close()
  }
})

test('EXPLAIN QUERY PLAN uses primary key index SEARCH and never SCAN hub_state for prefix helpers', () => {
  const db = openStore(':memory:')
  try {
    db.exec('BEGIN')
    const ins = db.prepare('INSERT INTO hub_state (key, value) VALUES (?, ?)')
    for (let i = 0; i < 200; i++) {
      ins.run(`ticket_title:T-${i}`, `Title ${i}`)
    }
    ins.run('worker_slot:1', 'busy')
    ins.run('plan_session_active:1', '1')
    ins.run('ticket_backlog:T-1', '1')
    ins.run('ephemeral:1', 'x')
    ins.run('\u{10FFFF}tail', 'y')
    db.exec('COMMIT')

    const single = captureQueriesWithPlans(db, () => listStateByPrefix(db, 'worker_slot:'))
    assert.equal(single.queries.length, 1)
    assert.ok(
      single.queries[0]!.plan.some((line) =>
        line.includes('SEARCH hub_state USING INDEX sqlite_autoindex_hub_state_1'),
      ),
      `expected index SEARCH for listStateByPrefix, got: ${single.queries[0]!.plan.join(' | ')}`,
    )
    assert.equal(
      single.queries[0]!.plan.some((line) => line.includes('SCAN hub_state')),
      false,
      `unexpected SCAN hub_state in listStateByPrefix: ${single.queries[0]!.plan.join(' | ')}`,
    )

    const maxBound = captureQueriesWithPlans(db, () => listStateByPrefix(db, '\u{10FFFF}'))
    assert.equal(maxBound.queries.length, 1)
    assert.ok(
      maxBound.queries[0]!.plan.some((line) =>
        line.includes('SEARCH hub_state USING INDEX sqlite_autoindex_hub_state_1'),
      ),
      `expected index SEARCH for max-bound listStateByPrefix, got: ${maxBound.queries[0]!.plan.join(' | ')}`,
    )
    assert.equal(
      maxBound.queries[0]!.plan.some((line) => line.includes('SCAN hub_state')),
      false,
    )

    const multi = captureQueriesWithPlans(db, () =>
      listStateByPrefixes(db, [
        'plan_session_active:',
        'ticket_backlog:',
        'worker_slot:',
        'worker_slot:1',
      ]),
    )
    assert.equal(multi.queries.length, 1)
    const searchLines = multi.queries[0]!.plan.filter((line) =>
      line.includes('SEARCH hub_state USING INDEX sqlite_autoindex_hub_state_1'),
    )
    assert.equal(
      searchLines.length,
      3,
      `expected 3 index SEARCH branches for 3 collapsed prefixes, got: ${multi.queries[0]!.plan.join(' | ')}`,
    )
    assert.equal(
      multi.queries[0]!.plan.some((line) => line.includes('SCAN hub_state')),
      false,
      `unexpected SCAN hub_state in listStateByPrefixes: ${multi.queries[0]!.plan.join(' | ')}`,
    )

    const del = captureQueriesWithPlans(db, () => deleteStateByPrefix(db, 'ephemeral:'))
    assert.equal(del.result, 1)
    assert.equal(del.queries.length, 1)
    assert.ok(
      del.queries[0]!.plan.some((line) =>
        line.includes('SEARCH hub_state USING INDEX sqlite_autoindex_hub_state_1'),
      ),
      `expected index SEARCH for deleteStateByPrefix, got: ${del.queries[0]!.plan.join(' | ')}`,
    )
    assert.equal(
      del.queries[0]!.plan.some((line) => line.includes('SCAN hub_state')),
      false,
      `unexpected SCAN hub_state in deleteStateByPrefix: ${del.queries[0]!.plan.join(' | ')}`,
    )
  } finally {
    db.close()
  }
})

test('status() and getPlanDetail() use exact hub_state key IN lookups instead of scanning full prefix namespaces', () => {
  const db = openStore(':memory:')
  try {
    const now = 1_700_000_000_000
    db.exec('BEGIN')

    // Seed many unrelated historical hub_state rows across ticket_title, plan_session_active, ticket_backlog
    for (let i = 0; i < 100; i++) {
      setState(db, `ticket_title:HIST-${i}`, `Historical Title ${i}`)
      setState(db, `plan_session_active:${1000 + i}`, '1')
      setState(db, `ticket_backlog:HIST-${i}`, '1')
    }

    // Seed one active plan with two execution tickets (one in backlog, one needing person review)
    const planId = Number(
      db
        .prepare(
          `INSERT INTO plan (
             slug, title, summary, body_markdown, status, project_id, project_name,
             author_role, orchestrator_role, initiator, version, sync_to_project_file,
             created_at, updated_at
           ) VALUES (?, ?, ?, ?, ?, NULL, NULL, 'architect', 'architect', 'alice', 1, 0, ?, ?)`,
        )
        .run(
          'exact-lookup-plan',
          'Exact Lookup Plan',
          'Summary',
          '# Body',
          PLAN_STATUS_CODE.executing,
          now,
          now,
        ).lastInsertRowid,
    )
    setState(db, `plan_session_active:${planId}`, '1')

    for (const [idx, tid] of ['T-EXACT-1', 'T-EXACT-2'].entries()) {
      db.prepare(
        `INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, placement, plan_id, created_at)
         VALUES (?, ?, ?, ?, '[]', NULL, NULL, ?, ?, ?)`,
      ).run(
        tid,
        `exact-${idx + 1}`,
        JSON.stringify({ triggerId: `tr-${tid}` }),
        JSON.stringify({ source: 'cli', thread: `cli:${tid}` }),
        JSON.stringify({
          capability: 'default',
          dataClass: 'internal',
          initiator: 'alice',
          source: 'cli',
          planId,
        }),
        planId,
        now + idx,
      )
      setState(db, `ticket_title:${tid}`, `Exact Title ${idx + 1}`)
    }
    setState(db, 'ticket_backlog:T-EXACT-2', '1')

    db.prepare(
      'INSERT INTO assignment (id, ticket_id, status, role, prompt, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run('A-EXACT-1', 'T-EXACT-1', 'ended', 'work', 'do work', now + 10)
    db.prepare(
      'INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES (?, ?, ?, ?, ?)',
    ).run('T-EXACT-1', 'A-EXACT-1', 'ready', JSON.stringify({ summary: 'done' }), now + 20)
    db.exec('COMMIT')

    // 1. status() should look up ticket_title:T-EXACT-1 via WHERE key IN (?)
    const insp = inspector({ db, now: () => now + 30 })
    const statusRun = captureQueriesWithPlans(db, () => insp.status())
    const reviewItem = statusRun.result.items.find((i) => i.ticketId === 'T-EXACT-1')
    assert.ok(reviewItem)
    assert.equal(reviewItem.title, 'Exact Title 1')

    const titleQueries = statusRun.queries.filter(
      (q) =>
        q.sql.includes('hub_state') &&
        q.params.some((p) => typeof p === 'string' && p.startsWith('ticket_title:')),
    )
    assert.equal(titleQueries.length, 1)
    assert.match(titleQueries[0]!.sql, /WHERE key IN \(/i)
    assert.deepEqual(titleQueries[0]!.params, ['ticket_title:T-EXACT-1'])

    // 2. getPlanDetail() should look up plan_session_active:<planId> and ticket_backlog:<id> via WHERE key IN (...)
    const detailRun = captureQueriesWithPlans(db, () =>
      getPlanDetail({ db, now: () => now + 30, projects: [] }, planId),
    )
    assert.ok(detailRun.result)
    assert.equal(detailRun.result.backlogTaskCount, 1)

    const planStateQueries = detailRun.queries.filter(
      (q) =>
        q.sql.includes('hub_state') &&
        q.params.some((p) => typeof p === 'string' && p.startsWith('plan_session_active:')),
    )
    assert.equal(planStateQueries.length, 1)
    assert.match(planStateQueries[0]!.sql, /WHERE key IN \(/i)
    assert.deepEqual(planStateQueries[0]!.params, [
      `plan_session_active:${planId}`,
      'ticket_backlog:T-EXACT-1',
      'ticket_backlog:T-EXACT-2',
    ])

    // No hub_state query in getPlanDetail should use LIKE or range scans
    for (const q of detailRun.queries) {
      if (!q.sql.includes('hub_state')) continue
      assert.doesNotMatch(q.sql, /\bLIKE\b/i)
      assert.doesNotMatch(q.sql, /key\s*>=/i)
    }
  } finally {
    db.close()
  }
})
