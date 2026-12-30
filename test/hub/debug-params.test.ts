import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  parseDebugArchiveParams,
  parseDebugAssignmentParams,
  parseDebugBundleParams,
  parseDebugJournalParams,
  parseDebugQueuesParams,
  parseDebugStateParams,
  parseDebugTicketParams,
  parseDebugTriggersParams,
  parseOptionalInt,
  requireNonEmpty,
} from '../../src/hub/inspect/debug-params.ts'

test('parseOptionalInt and requireNonEmpty handle edge values', () => {
  assert.equal(parseOptionalInt(undefined), undefined)
  assert.equal(parseOptionalInt(null), undefined)
  assert.equal(parseOptionalInt(''), undefined)
  assert.equal(parseOptionalInt('abc'), undefined)
  assert.equal(parseOptionalInt(Number.POSITIVE_INFINITY), undefined)
  assert.equal(parseOptionalInt(0), 0)
  assert.equal(parseOptionalInt('0'), 0)
  assert.equal(parseOptionalInt(42.9), 42)
  assert.equal(parseOptionalInt('100.7'), 100)

  assert.equal(requireNonEmpty(undefined), undefined)
  assert.equal(requireNonEmpty(123), undefined)
  assert.equal(requireNonEmpty('   '), undefined)
  assert.equal(requireNonEmpty('  hello  '), 'hello')
})

test('parseDebugJournalParams parses valid inputs, aliases, and precedence', () => {
  assert.deepEqual(parseDebugJournalParams(), { ok: true, value: {} })
  assert.deepEqual(parseDebugJournalParams(null), { ok: true, value: {} })

  assert.deepEqual(
    parseDebugJournalParams({
      kind: ' ticket.created ',
      kindPrefix: 'ticket.',
      ticketId: 'T-1',
      triggerId: 'TR-1',
      assignmentId: 'A-1',
      since: '1000',
      until: 2000.9,
      after: '5',
      limit: '25',
    }),
    {
      ok: true,
      value: {
        kind: 'ticket.created',
        kindPrefix: 'ticket.',
        ticketId: 'T-1',
        triggerId: 'TR-1',
        assignmentId: 'A-1',
        sinceMs: 1000,
        untilMs: 2000,
        afterSeq: 5,
        limit: 25,
      },
    },
  )

  // Canonical fields take precedence over aliases, including 0
  assert.deepEqual(
    parseDebugJournalParams({
      sinceMs: 0,
      since: 999,
      untilMs: 500,
      until: 888,
      afterSeq: 0,
      after: 77,
    }),
    {
      ok: true,
      value: {
        sinceMs: 0,
        untilMs: 500,
        afterSeq: 0,
      },
    },
  )
})

test('parseDebugTriggersParams parses valid inputs, aliases, and precedence', () => {
  assert.deepEqual(parseDebugTriggersParams({}), { ok: true, value: {} })

  assert.deepEqual(
    parseDebugTriggersParams({
      disposition: ' accepted ',
      source: 'github',
      threadId: 'th-1',
      since: 10,
      until: '20',
      limit: 5,
    }),
    {
      ok: true,
      value: {
        disposition: 'accepted',
        source: 'github',
        threadId: 'th-1',
        sinceMs: 10,
        untilMs: 20,
        limit: 5,
      },
    },
  )

  assert.deepEqual(
    parseDebugTriggersParams({
      sinceMs: 100,
      since: 10,
      untilMs: 200,
      until: 20,
    }),
    {
      ok: true,
      value: {
        sinceMs: 100,
        untilMs: 200,
      },
    },
  )
})

test('parseDebugQueuesParams validates defaults, valid values, and invalid enums', () => {
  assert.deepEqual(parseDebugQueuesParams(), {
    ok: true,
    value: { queue: 'all', state: 'all' },
  })

  assert.deepEqual(
    parseDebugQueuesParams({
      queue: ' effect ',
      state: 'dead',
      kind: 'eval',
      ticketId: 'T-9',
      limit: '10',
    }),
    {
      ok: true,
      value: {
        queue: 'effect',
        state: 'dead',
        kind: 'eval',
        ticketId: 'T-9',
        limit: 10,
      },
    },
  )

  assert.deepEqual(parseDebugQueuesParams({ queue: 'bogus' }), {
    ok: false,
    error: 'queue must be one of: effect, outbox, all',
  })

  assert.deepEqual(parseDebugQueuesParams({ queue: 'outbox', state: 'done' }), {
    ok: false,
    error: 'state must be one of: pending, retrying, dead, all',
  })
})

test('parseDebugTicketParams handles required ticketId/id alias and limits', () => {
  assert.deepEqual(parseDebugTicketParams({}), {
    ok: false,
    error: 'ticketId is required',
  })
  assert.deepEqual(parseDebugTicketParams({ ticketId: '   ' }), {
    ok: false,
    error: 'ticketId is required',
  })

  assert.deepEqual(
    parseDebugTicketParams({
      id: ' T-2 ',
      activityLimit: '15',
      reportLimit: 10,
      inputLimit: '5',
    }),
    {
      ok: true,
      value: {
        ticketId: 'T-2',
        opts: {
          activityLimit: 15,
          reportLimit: 10,
          inputLimit: 5,
        },
      },
    },
  )

  assert.deepEqual(parseDebugTicketParams({ ticketId: 'T-primary', id: 'T-alias' }), {
    ok: true,
    value: {
      ticketId: 'T-primary',
      opts: {},
    },
  })
})

test('parseDebugAssignmentParams handles required assignmentId/id alias', () => {
  assert.deepEqual(parseDebugAssignmentParams(), {
    ok: false,
    error: 'assignmentId is required',
  })
  assert.deepEqual(parseDebugAssignmentParams({ id: '  ' }), {
    ok: false,
    error: 'assignmentId is required',
  })
  assert.deepEqual(parseDebugAssignmentParams({ id: 'A-2' }), {
    ok: true,
    value: { assignmentId: 'A-2' },
  })
  assert.deepEqual(parseDebugAssignmentParams({ assignmentId: 'A-1', id: 'A-2' }), {
    ok: true,
    value: { assignmentId: 'A-1' },
  })
})

test('parseDebugArchiveParams handles defaults, aliases, and file validation', () => {
  assert.deepEqual(parseDebugArchiveParams({}), {
    ok: false,
    error: 'assignmentId is required',
  })

  assert.deepEqual(parseDebugArchiveParams({ id: 'A-1' }), {
    ok: true,
    value: {
      assignmentId: 'A-1',
      opts: { file: 'stderr.log' },
    },
  })

  assert.deepEqual(
    parseDebugArchiveParams({
      assignmentId: 'A-1',
      id: 'A-2',
      file: 'stream.jsonl',
      tail: '40',
      offset: '128',
      limitBytes: 4096,
    }),
    {
      ok: true,
      value: {
        assignmentId: 'A-1',
        opts: {
          file: 'stream.jsonl',
          tailLines: 40,
          offset: 128,
          limitBytes: 4096,
        },
      },
    },
  )

  // tailLines takes precedence over tail
  assert.deepEqual(
    parseDebugArchiveParams({
      assignmentId: 'A-1',
      tailLines: 0,
      tail: 50,
    }),
    {
      ok: true,
      value: {
        assignmentId: 'A-1',
        opts: {
          file: 'stderr.log',
          tailLines: 0,
        },
      },
    },
  )

  assert.deepEqual(parseDebugArchiveParams({ assignmentId: 'A-1', file: '../secret.txt' }), {
    ok: false,
    error:
      'file must be one of: stderr.log, stream.jsonl, invocation.json, summary.json, context.json',
  })
})

test('parseDebugStateParams validates required section and optional filters', () => {
  assert.deepEqual(parseDebugStateParams({}), {
    ok: false,
    error: 'section must be one of: plans, questions, proposals, deps, kv, cron',
  })
  assert.deepEqual(parseDebugStateParams({ section: 'unknown' }), {
    ok: false,
    error: 'section must be one of: plans, questions, proposals, deps, kv, cron',
  })

  assert.deepEqual(
    parseDebugStateParams({
      section: ' questions ',
      status: ' pending ',
      limit: '12',
    }),
    {
      ok: true,
      value: {
        section: 'questions',
        status: 'pending',
        limit: 12,
      },
    },
  )
})

test('parseDebugBundleParams validates defaults, aliases, and enums', () => {
  assert.deepEqual(parseDebugBundleParams(), {
    ok: true,
    value: {
      scope: 'hub',
      format: 'json',
    },
  })

  // Default scope becomes 'ticket' when ref or ticketId is provided
  assert.deepEqual(
    parseDebugBundleParams({
      ticketId: 'T-7',
      since: '1234',
      format: 'markdown',
    }),
    {
      ok: true,
      value: {
        scope: 'ticket',
        ref: 'T-7',
        sinceMs: 1234,
        format: 'markdown',
      },
    },
  )

  // ref takes precedence over ticketId; sinceMs takes precedence over since
  assert.deepEqual(
    parseDebugBundleParams({
      scope: 'plan',
      ref: 'P-1',
      ticketId: 'T-7',
      sinceMs: 500,
      since: 100,
    }),
    {
      ok: true,
      value: {
        scope: 'plan',
        ref: 'P-1',
        sinceMs: 500,
        format: 'json',
      },
    },
  )

  assert.deepEqual(parseDebugBundleParams({ scope: 'workspace' }), {
    ok: false,
    error: 'scope must be one of: hub, ticket, plan',
  })

  assert.deepEqual(parseDebugBundleParams({ format: 'yaml' }), {
    ok: false,
    error: 'format must be one of: json, markdown',
  })
})
