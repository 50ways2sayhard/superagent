import { test } from 'node:test'
import assert from 'node:assert/strict'
import { DatabaseSync } from 'node:sqlite'
import { openHub } from '../../src/hub/hub.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { DEFAULT_SETTINGS, DEFAULT_TIMING } from '../../src/config/defaults.ts'
import { insertOutbox, listDueOutbox } from '../../src/hub/repos/effects.ts'
import { deliverOutboxRow, outboxDestinationKey } from '../../src/hub/engine/effects.ts'
import type { Ctx } from '../../src/hub/engine/context.ts'
import type { Source } from '../../src/domain/source.ts'
import type { ChannelAddress } from '../../src/domain/trigger.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import {
  DEFAULT_GITHUB_TIMEOUT_MS,
  GitHubRestClient,
} from '../../src/adapters/sources/github/client.ts'
import { defaultClientSources, tempDbPath } from '../support/fakes.ts'

function deferred<T = void>() {
  let resolve!: (v: T | PromiseLike<T>) => void
  let reject!: (e?: unknown) => void
  const promise = new Promise<T>((res, rej) => {
    resolve = res
    reject = rej
  })
  return { promise, resolve, reject }
}

async function waitUntil(pred: () => boolean, timeoutMs = 2_000): Promise<void> {
  const deadline = Date.now() + timeoutMs
  while (!pred()) {
    if (Date.now() > deadline) throw new Error(`waitUntil timed out after ${timeoutMs}ms`)
    await new Promise((r) => setTimeout(r, 5))
  }
}

function idleExecutor() {
  return {
    profiles: [],
    attach() {},
    launch() {},
    cancel() {},
    busy: () => false,
    idle: async () => {},
    close: async () => {},
  }
}

test('outboxDestinationKey builds canonical keys for local, GitHub, plugin, and malformed addresses', () => {
  assert.notEqual(
    outboxDestinationKey(JSON.stringify({ source: 'gui', thread: 't1' })),
    outboxDestinationKey(JSON.stringify({ source: 'cli', thread: 't1' })),
  )
  assert.notEqual(
    outboxDestinationKey(JSON.stringify({ source: 'github', repo: 'org/a', number: 1 })),
    outboxDestinationKey(JSON.stringify({ source: 'github', repo: 'org/a', number: 2 })),
  )
  assert.equal(
    outboxDestinationKey(JSON.stringify({ source: 'github', repo: 'org/a', number: 7 })),
    outboxDestinationKey(JSON.stringify({ source: 'github', repo: 'org/a', number: 7, planId: 3 })),
  )
  assert.notEqual(
    outboxDestinationKey(
      JSON.stringify({
        source: 'lark',
        integrationId: 'lk-1',
        pluginAddress: { chatId: 'c1', threadId: 'th1' },
      }),
    ),
    outboxDestinationKey(
      JSON.stringify({
        source: 'lark',
        integrationId: 'lk-1',
        pluginAddress: { chatId: 'c1', threadId: 'th2' },
      }),
    ),
  )
  assert.notEqual(
    outboxDestinationKey(
      JSON.stringify({
        source: 'lark',
        integrationId: 'lk-1',
        pluginAddress: { chatId: 'c1', threadId: 'th1' },
      }),
    ),
    outboxDestinationKey(
      JSON.stringify({
        source: 'lark',
        integrationId: 'lk-2',
        pluginAddress: { chatId: 'c1', threadId: 'th1' },
      }),
    ),
  )
  assert.equal(outboxDestinationKey('{not-valid-json', 42), 'invalid:42')
})

test('outbox scheduler: local GUI and CLI replies deliver in <100ms while an external send blocks', async () => {
  const dbPath = tempDbPath()
  const now = 1_700_000_000_000
  const externalStarted = deferred<void>()
  const releaseExternal = deferred<void>()

  const blockingGithub: Source<any> = {
    name: 'github',
    translate: () => ({ kind: 'filtered', reason: 'unhandled' }),
    resolveArtifact: () => null,
    async send() {
      externalStarted.resolve()
      await releaseExternal.promise
    },
  }

  const deliveredLocal: string[] = []
  const bothLocalDelivered = deferred<number>()

  const hub = openHub({
    clientSources: defaultClientSources().map(
      (make) => (deliver) =>
        make((thread, body) => {
          deliver(thread, body)
          deliveredLocal.push(body)
          if (deliveredLocal.length === 2) {
            bothLocalDelivered.resolve(performance.now())
          }
        }),
    ),
    dbPath,
    allowlist: ['alice'],
    sources: [blockingGithub],
    mainSession: { route: async () => [] },
    executor: idleExecutor(),
    now: () => now,
  })

  try {
    const wDb1 = new DatabaseSync(dbPath)
    wDb1
      .prepare('INSERT INTO outbox (ticket_id, address, body, next_at) VALUES (?, ?, ?, ?)')
      .run(null, JSON.stringify({ source: 'github', repo: 'org/repo', number: 1 }), 'slow-ext', now)
    wDb1.close()

    hub.recordDecision({ kind: 'decided', topic: 'ext-1', quote: 'kick', by: 'alice' })
    await externalStarted.promise

    const wDb2 = new DatabaseSync(dbPath)
    wDb2
      .prepare('INSERT INTO outbox (ticket_id, address, body, next_at) VALUES (?, ?, ?, ?)')
      .run(null, JSON.stringify({ source: 'gui', thread: 'gui-thread-1' }), 'fast-gui-reply', now)
    wDb2
      .prepare('INSERT INTO outbox (ticket_id, address, body, next_at) VALUES (?, ?, ?, ?)')
      .run(null, JSON.stringify({ source: 'cli', thread: 'cli-thread-1' }), 'fast-cli-reply', now)
    wDb2.close()

    const localStart = performance.now()
    hub.recordDecision({ kind: 'decided', topic: 'local-1', quote: 'kick', by: 'alice' })

    const deliveredAt = await bothLocalDelivered.promise
    const elapsedMs = Math.max(0, deliveredAt - localStart)
    assert.ok(
      elapsedMs < 100,
      `expected local GUI and CLI replies in <100ms while external blocks, took ${elapsedMs.toFixed(1)}ms`,
    )
    assert.deepEqual([...deliveredLocal].sort(), ['fast-cli-reply', 'fast-gui-reply'])
  } finally {
    releaseExternal.resolve()
    await hub.close()
  }
})

test('outbox scheduler: dispatches distinct destinations concurrently up to outboxConcurrency and serializes same destination FIFO', async () => {
  const dbPath = tempDbPath()
  const now = 1_700_000_000_000

  let inFlight = 0
  let peakInFlight = 0
  const startedOrder: string[] = []
  const finishedOrder: string[] = []
  const sendCounts = new Map<string, number>()
  const gates = new Map<string, ReturnType<typeof deferred<void>>>()

  for (const label of ['gh-1a', 'gh-1b', 'gh-2', 'lark-t1', 'lark-t2']) {
    gates.set(label, deferred<void>())
  }

  const makeMockSource = (name: string): Source<any> => ({
    name,
    translate: () => ({ kind: 'filtered', reason: 'unhandled' }),
    resolveArtifact: () => null,
    async send(_address: ChannelAddress, body: string) {
      sendCounts.set(body, (sendCounts.get(body) ?? 0) + 1)
      inFlight++
      peakInFlight = Math.max(peakInFlight, inFlight)
      startedOrder.push(body)
      try {
        await gates.get(body)!.promise
      } finally {
        inFlight--
        finishedOrder.push(body)
      }
    },
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [makeMockSource('github'), makeMockSource('lark')],
    mainSession: { route: async () => [] },
    executor: idleExecutor(),
    timing: { outboxConcurrency: 2 },
    now: () => now,
  })

  try {
    const wDb = new DatabaseSync(dbPath)
    const insert = wDb.prepare(
      'INSERT INTO outbox (ticket_id, address, body, next_at) VALUES (?, ?, ?, ?)',
    )
    // Two rows to the same GitHub issue (must serialize FIFO)
    insert.run(null, JSON.stringify({ source: 'github', repo: 'org/r', number: 1 }), 'gh-1a', now)
    insert.run(null, JSON.stringify({ source: 'github', repo: 'org/r', number: 1 }), 'gh-1b', now)
    // Three distinct destinations
    insert.run(null, JSON.stringify({ source: 'github', repo: 'org/r', number: 2 }), 'gh-2', now)
    insert.run(
      null,
      JSON.stringify({
        source: 'lark',
        integrationId: 'lk-1',
        pluginAddress: { chatId: 'c1', threadId: 't1' },
      }),
      'lark-t1',
      now,
    )
    insert.run(
      null,
      JSON.stringify({
        source: 'lark',
        integrationId: 'lk-1',
        pluginAddress: { chatId: 'c1', threadId: 't2' },
      }),
      'lark-t2',
      now,
    )
    wDb.close()

    hub.recordDecision({ kind: 'decided', topic: 'conc-1', quote: 'kick', by: 'alice' })

    // With outboxConcurrency=2, gh-1a and gh-2 start immediately; gh-1b is blocked by gh-1a's destination key.
    await waitUntil(() => startedOrder.length === 2, 1_000)
    assert.deepEqual(startedOrder, ['gh-1a', 'gh-2'])
    assert.equal(peakInFlight, 2)

    // Releasing gh-2 frees a slot, but gh-1b is still blocked by gh-1a -> lark-t1 must start next!
    gates.get('gh-2')!.resolve()
    await waitUntil(() => startedOrder.length === 3, 1_000)
    assert.deepEqual(startedOrder, ['gh-1a', 'gh-2', 'lark-t1'])
    assert.equal(peakInFlight, 2)

    // Releasing gh-1a frees both the slot and github:org/r#1 -> gh-1b starts strictly after gh-1a finished.
    gates.get('gh-1a')!.resolve()
    await waitUntil(() => startedOrder.length === 4, 1_000)
    assert.ok(finishedOrder.includes('gh-1a'))
    assert.equal(startedOrder[3], 'gh-1b')

    // Release remaining rows and verify drain settles everything.
    gates.get('lark-t1')!.resolve()
    gates.get('gh-1b')!.resolve()
    gates.get('lark-t2')!.resolve()
    await hub.drain()

    assert.equal(startedOrder.length, 5)
    assert.equal(peakInFlight, 2, 'peak in-flight outbox sends must not exceed outboxConcurrency=2')
    for (const [body, count] of sendCounts) {
      assert.equal(count, 1, `outbox row ${body} must be sent exactly once, got ${count}`)
    }
  } finally {
    for (const g of gates.values()) g.resolve()
    await hub.close()
  }
})

test('outbox scheduler: GitHubRestClient.postComment aborts stalled requests on timeout and enters retry backoff', async () => {
  const defaultClient = new GitHubRestClient('tok')
  assert.equal(defaultClient.timeoutMs, DEFAULT_GITHUB_TIMEOUT_MS)

  const originalFetch = globalThis.fetch
  let observedSignal: AbortSignal | undefined
  globalThis.fetch = ((_input: unknown, init?: RequestInit) => {
    observedSignal = init?.signal ?? undefined
    return new Promise<Response>((_resolve, reject) => {
      // Simulate an active socket keeping the event loop alive while the request is stalled.
      const keepAlive = setTimeout(() => reject(new Error('stalled fetch never aborted')), 2_000)
      const onAbort = () => {
        clearTimeout(keepAlive)
        reject(observedSignal!.reason)
      }
      if (!observedSignal) return
      if (observedSignal.aborted) {
        onAbort()
        return
      }
      observedSignal.addEventListener('abort', onAbort, { once: true })
    })
  }) as typeof fetch

  const db = openStore(':memory:')
  const now = 1_700_000_000_000

  try {
    const client = new GitHubRestClient('test-token', { timeoutMs: 40 })
    const gh = githubSource({ botLogin: 'bot', repos: ['org/repo'], client })
    const c: Ctx = {
      db,
      now: () => now,
      allowlist: ['alice'],
      roles: [],
      projects: [],
      rules: [],
      policyVersion: 'v1',
      settings: DEFAULT_SETTINGS,
      timing: { ...DEFAULT_TIMING },
      sources: new Map([['github', gh]]),
      mainSession: { route: async () => [] },
      executor: idleExecutor(),
    }

    const rowId = insertOutbox(
      db,
      null,
      { source: 'github', repo: 'org/repo', number: 99 },
      'hello timeout',
      now,
    )

    const start = performance.now()
    const due = listDueOutbox(c.db, c.now())
    for (const row of due) {
      await deliverOutboxRow(c, row)
    }
    const progressed = due.length > 0
    const elapsedMs = performance.now() - start

    assert.equal(progressed, true)
    assert.ok(observedSignal, 'fetch must receive an AbortSignal from AbortSignal.timeout')
    assert.equal(observedSignal?.aborted, true)
    assert.ok(elapsedMs < 500, `stalled GitHub request should abort quickly, took ${elapsedMs}ms`)

    const row = db
      .prepare('SELECT sent, attempts, next_at, last_error FROM outbox WHERE id = ?')
      .get(rowId) as { sent: number; attempts: number; next_at: number; last_error: string }
    assert.equal(row.sent, 0, 'timeout error must be treated as transient and remain retryable')
    assert.equal(row.attempts, 1)
    assert.equal(row.next_at, now + 5_000, 'first retry should use 5s Fibonacci backoff')
    assert.match(row.last_error, /TimeoutError|timed out|abort/i)

    const journalRows = db
      .prepare("SELECT kind FROM journal WHERE kind = 'outbox.failed'")
      .all() as { kind: string }[]
    assert.equal(journalRows.length, 1)
  } finally {
    globalThis.fetch = originalFetch
    db.close()
  }
})

test('outbox scheduler: hub.drain() and hub.close() wait until all in-flight outbox sends settle', async () => {
  const dbPath = tempDbPath()
  const now = 1_700_000_000_000
  const send1Started = deferred<void>()
  const release1 = deferred<void>()
  const send2Started = deferred<void>()
  const release2 = deferred<void>()

  const mockSource: Source<any> = {
    name: 'ext',
    translate: () => ({ kind: 'filtered', reason: 'unhandled' }),
    resolveArtifact: () => null,
    async send(_address, body) {
      if (body === 'drain-msg') {
        send1Started.resolve()
        await release1.promise
      } else if (body === 'close-msg') {
        send2Started.resolve()
        await release2.promise
      }
    },
  }

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [mockSource],
    mainSession: { route: async () => [] },
    executor: idleExecutor(),
    now: () => now,
  })

  try {
    // 1. Verify drain() waits for in-flight outbox send.
    const wDb1 = new DatabaseSync(dbPath)
    wDb1
      .prepare('INSERT INTO outbox (ticket_id, address, body, next_at) VALUES (?, ?, ?, ?)')
      .run(null, JSON.stringify({ source: 'ext', thread: 't-drain' }), 'drain-msg', now)
    wDb1.close()

    hub.recordDecision({ kind: 'decided', topic: 'drain-wait', quote: 'kick', by: 'alice' })
    await send1Started.promise

    let drainSettled = false
    const drainPromise = hub.drain().then(() => {
      drainSettled = true
    })
    await new Promise((r) => setTimeout(r, 30))
    assert.equal(drainSettled, false, 'drain() must not settle while outbox send is in flight')

    release1.resolve()
    await drainPromise
    assert.equal(drainSettled, true)

    // 2. Verify close() waits for in-flight outbox send before closing DB.
    const wDb2 = new DatabaseSync(dbPath)
    wDb2
      .prepare('INSERT INTO outbox (ticket_id, address, body, next_at) VALUES (?, ?, ?, ?)')
      .run(null, JSON.stringify({ source: 'ext', thread: 't-close' }), 'close-msg', now)
    wDb2.close()

    hub.recordDecision({ kind: 'decided', topic: 'close-wait', quote: 'kick', by: 'alice' })
    await send2Started.promise

    let closeSettled = false
    const closePromise = hub.close().then(() => {
      closeSettled = true
    })
    await new Promise((r) => setTimeout(r, 30))
    assert.equal(closeSettled, false, 'close() must not settle while outbox send is in flight')

    release2.resolve()
    await closePromise
    assert.equal(closeSettled, true)

    const verifyDb = new DatabaseSync(dbPath)
    try {
      const sentCount = (
        verifyDb.prepare('SELECT COUNT(*) AS n FROM outbox WHERE sent = 1').get() as { n: number }
      ).n
      assert.equal(sentCount, 2)
    } finally {
      verifyDb.close()
    }
  } finally {
    release1.resolve()
    release2.resolve()
  }
})
