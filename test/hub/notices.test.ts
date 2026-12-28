// Unit tests for watch extraction/evaluation helpers and universal SessionNotice delivery rules.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { openHub } from '../../src/hub/hub.ts'
import {
  evaluateWatchCondition,
  extractMcpResultValue,
  matchWebhookWatch,
} from '../../src/hub/services/watch-eval.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import {
  AcceptAllMainSession,
  defaultClientSources,
  ScriptedAgent,
  tempDbPath,
} from '../support/fakes.ts'

test('extractMcpResultValue and evaluateWatchCondition handle JSON text, structuredContent, changed baseline, and matchers', () => {
  const structured = {
    content: [],
    structuredContent: { mr: { state: 'opened', iid: 908 } },
    rawText: '',
  }
  assert.equal(extractMcpResultValue(structured, 'mr.state'), 'opened')
  assert.equal(extractMcpResultValue(structured, 'mr.iid'), 908)

  const jsonText = {
    content: [{ type: 'text' as const, text: JSON.stringify({ items: [{ status: 'merged' }] }) }],
    rawText: '',
  }
  assert.equal(extractMcpResultValue(jsonText, 'items.0.status'), 'merged')

  // `changed` never triggers on the very first baseline sample, only when hash changes later.
  const first = evaluateWatchCondition('opened', 'changed', undefined, undefined)
  assert.equal(first.matched, false)
  const same = evaluateWatchCondition('opened', 'changed', undefined, first.valueHash)
  assert.equal(same.matched, false)
  const changed = evaluateWatchCondition('merged', 'changed', undefined, first.valueHash)
  assert.equal(changed.matched, true)

  assert.equal(evaluateWatchCondition('merged', 'equals', 'merged').matched, true)
  assert.equal(evaluateWatchCondition('opened', 'equals', 'merged').matched, false)
  assert.equal(evaluateWatchCondition('merged', 'not_equals', 'opened').matched, true)
  assert.equal(evaluateWatchCondition('hello world', 'contains', 'world').matched, true)
})

test('matchWebhookWatch checks artifactRef, threadId, and event types', () => {
  const ev = {
    integrationId: 'gl',
    preset: 'gitlab' as const,
    eventType: 'merged',
    artifactRef: 'ios/ftphonegrowth!908',
    threadId: 'gitlab:gl:ios/ftphonegrowth!908',
    title: 'merged',
    summary: 'MR merged',
    dedupeKey: 'k1',
    payload: {},
  }
  assert.equal(
    matchWebhookWatch({ artifactRef: 'ios/ftphonegrowth!908', events: ['merged'] }, ev),
    true,
  )
  assert.equal(
    matchWebhookWatch({ artifactRef: 'ios/ftphonegrowth!909', events: ['merged'] }, ev),
    false,
  )
  assert.equal(
    matchWebhookWatch({ artifactRef: 'ios/ftphonegrowth!908', events: ['comment'] }, ev),
    false,
  )
  assert.equal(
    matchWebhookWatch({ artifactRef: 'ios/ftphonegrowth!908', events: ['any'] }, ev),
    true,
  )
})

test('Hub notifySession enforces dedupeKey and notice history', async (t) => {
  const dbPath = tempDbPath()
  const hub = openHub({
    clientSources: defaultClientSources(),
    sources: [],
    dbPath,
    allowlist: ['alice'],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent: new ScriptedAgent(() => []), workRoot: `${dbPath}.work` }),
  })
  t.after(() => hub.close())

  const r1 = hub.notifySession({
    target: { kind: 'main' },
    topic: 'gitlab.mr',
    title: 'MR908 merged',
    body: 'Ready for acceptance',
    sender: 'alice',
    dedupeKey: 'mr908-merged',
  })
  assert.equal(r1.ok, true)
  if (!r1.ok) return
  assert.equal(Boolean(r1.deduped), false)

  const r2 = hub.notifySession({
    target: { kind: 'main' },
    topic: 'gitlab.mr',
    title: 'MR908 merged',
    body: 'Ready for acceptance',
    sender: 'alice',
    dedupeKey: 'mr908-merged',
  })
  assert.equal(r2.ok, true)
  if (!r2.ok) return
  assert.equal(r2.deduped, true)
  assert.equal(r2.noticeId, r1.noticeId)
})
