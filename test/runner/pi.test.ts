import { test } from 'node:test'
import assert from 'node:assert/strict'
import { PiAdapter } from '../../src/adapters/runner/agents/pi.ts'
import { fakeCli, reportBlock } from '../support/fake-cli.ts'
import { collect, ctx, skill } from '../support/adapter-harness.ts'
import { tempDir } from '../support/tmp.ts'

const ready = reportBlock({
  status: 'ready',
  summary: 'Fixed',
  pr: 'https://github.com/acme/app/pull/9',
})
const header = {
  type: 'session',
  version: 3,
  id: 'ignored-by-us',
  timestamp: '2026-11-06T00:00:00Z',
  cwd: '/x',
}
const assistant = (text: string, extra: object = {}) => ({
  type: 'message_end',
  message: {
    role: 'assistant',
    content: [{ type: 'text', text }],
    usage: {
      input: 50,
      output: 10,
      cacheRead: 0,
      cacheWrite: 0,
      totalTokens: 60,
      cost: { total: 0.01 },
    },
    stopReason: 'stop',
    ...extra,
  },
})

test('pi json events are normalized; the final assistant message carries the report', async () => {
  const { bin } = fakeCli([
    {
      stdout: [
        header,
        { type: 'agent_start' },
        { type: 'turn_start' },
        {
          type: 'message_end',
          message: { role: 'user', content: [{ type: 'text', text: 'Fix the parser' }] },
        },
        {
          type: 'tool_execution_start',
          toolCallId: 't1',
          toolName: 'bash',
          args: { command: 'ls' },
        },
        {
          type: 'tool_execution_end',
          toolCallId: 't1',
          toolName: 'bash',
          result: 'a.ts',
          isError: false,
          durationMs: 4,
        },
        assistant('Looking'),
        assistant(`Done.\n\n${ready}`),
        { type: 'agent_end', messages: [], willRetry: false },
      ],
    },
  ])

  const events = await collect(new PiAdapter({ bin }), ctx())

  assert.deepEqual(events, [
    { type: 'tool', name: 'bash', callId: 't1', target: 'ls' },
    { type: 'tool_result', callId: 't1', name: 'bash', ok: true, durationMs: 4, output: 'a.ts' },
    { type: 'text', text: 'Looking' },
    { type: 'usage', inputTokens: 50, outputTokens: 10, costUsd: 0.01 },
    { type: 'text', text: `Done.\n\n${ready}` },
    { type: 'usage', inputTokens: 50, outputTokens: 10, costUsd: 0.01 },
    { type: 'report', status: 'ready', summary: 'Fixed', pr: 'https://github.com/acme/app/pull/9' },
    { type: 'turn_end' },
  ])
})

test('we choose the session id, so a resume names the same session; model, skills and approval are passed', async () => {
  const { bin, calls } = fakeCli([
    { stdout: [header, assistant(ready)] },
    { stdout: [header, assistant(ready)] },
  ])
  const adapter = new PiAdapter({ bin, provider: 'corp', model: 'corp-coder-70b' })
  const first = ctx({ skills: [skill('acme-ops/code-style', 'Use tabs.')] })

  const h = await adapter.start(first)
  for await (const _ of adapter.events(h)) {
    /* drain */
  }
  await collect(adapter, ctx({ dir: first.dir, resumeRef: h.ref, prompt: 'Also add a test' }))

  const [a, b] = calls()
  const flag = (argv: string[], f: string) => argv[argv.indexOf(f) + 1]
  assert.match(h.ref, /^sa-[0-9a-f-]{36}$/)
  assert.deepEqual(
    [
      flag(a.argv, '--mode'),
      flag(a.argv, '--session-id'),
      flag(a.argv, '--provider'),
      flag(a.argv, '--model'),
    ],
    ['json', h.ref, 'corp', 'corp-coder-70b'],
  )
  assert.ok(a.argv.includes('--approve'))
  assert.equal(flag(a.argv, '--skill'), first.skills![0].dir)
  assert.match(a.argv.at(-1)!, /superagent-report/)
  assert.match(a.argv.at(-1)!, /Fix the parser/)
  assert.equal(flag(b.argv, '--session-id'), h.ref)
  assert.equal(b.argv.at(-1), 'Also add a test')
  assert.equal(a.cwd.replace(/^\/private/, ''), first.dir.replace(/^\/private/, ''))
})

test('an error stop reason is a failure even though pi exits 0', async () => {
  const quota = fakeCli([
    {
      stdout: [
        header,
        assistant('', { stopReason: 'error', errorMessage: '429 rate limit exceeded' }),
      ],
    },
  ])
  const broken = fakeCli([
    { stdout: [header, assistant('', { stopReason: 'aborted', errorMessage: 'aborted by user' })] },
  ])

  const a = (await collect(new PiAdapter({ bin: quota.bin }), ctx())).filter(
    (e) => e.type === 'error' || e.type === 'report',
  )
  const b = (await collect(new PiAdapter({ bin: broken.bin }), ctx())).filter(
    (e) => e.type === 'error' || e.type === 'report',
  )

  assert.deepEqual(a, [{ type: 'error', message: '429 rate limit exceeded', kind: 'quota' }])
  assert.deepEqual(b, [{ type: 'error', message: 'aborted by user' }])
})

test('probe reads the bare pi version', async () => {
  const { bin } = fakeCli([], '1.5.0')
  const emptyHome = tempDir('sa-pi-home-')

  assert.deepEqual(
    await new PiAdapter({ bin }).probe({ PATH: process.env.PATH, HOME: emptyHome }),
    {
      ok: true,
      version: '1.5.0',
      authStatus: 'unauthenticated',
      authDetail: 'no provider configured in ~/.pi/agent/models.json or API key env',
    },
  )
})

test('a review run has no edit or write tool', async () => {
  const { bin, calls } = fakeCli([{ stdout: [header, assistant(ready)] }])

  await collect(new PiAdapter({ bin }), ctx({ role: 'review' }))

  const [a] = calls()
  assert.equal(a.argv[a.argv.indexOf('--exclude-tools') + 1], 'edit,write')
})

test('passes --thinking when thinkingLevel is set and omits it otherwise', async () => {
  const { bin, calls } = fakeCli([
    { stdout: [header, assistant(ready)] },
    { stdout: [header, assistant(ready)] },
  ])

  await collect(new PiAdapter({ bin, thinkingLevel: 'high' }), ctx())
  await collect(new PiAdapter({ bin }), ctx())

  const [withThinking, without] = calls()
  assert.equal(withThinking.argv[withThinking.argv.indexOf('--thinking') + 1], 'high')
  assert.ok(!without.argv.includes('--thinking'))
})

test('pi thinking_end emits thinking text unless redactVerbose is set', async () => {
  const { bin } = fakeCli([
    {
      stdout: [
        header,
        {
          type: 'message_update',
          assistantMessageEvent: { type: 'thinking_end', content: 'PI_REASONING_DETAIL' },
        },
        {
          type: 'tool_execution_start',
          toolCallId: 'p2',
          toolName: 'bash',
          args: { command: 'echo ok' },
        },
        {
          type: 'tool_execution_end',
          toolCallId: 'p2',
          toolName: 'bash',
          result: 'ok',
          isError: false,
          durationMs: 5,
        },
        assistant(ready),
      ],
    },
  ])

  const verbose = await collect(new PiAdapter({ bin }), ctx())
  assert.ok(verbose.some((e) => e.type === 'thinking' && e.text === 'PI_REASONING_DETAIL'))
  assert.ok(verbose.some((e) => e.type === 'tool_result' && e.output === 'ok'))

  const redacted = await collect(new PiAdapter({ bin }), ctx({ redactVerbose: true }))
  assert.equal(JSON.stringify(redacted).includes('PI_REASONING_DETAIL'), false)
  assert.equal(
    redacted.some((e) => e.type === 'tool_result' && Boolean(e.output)),
    false,
  )
})

test('pi thinking_start emits status-only indicator without prose and captures error tool_result detail', async () => {
  const { bin } = fakeCli([
    {
      stdout: [
        header,
        {
          type: 'message_update',
          assistantMessageEvent: { type: 'thinking_start', delta: 'SECRET_PI_THOUGHT' },
        },
        {
          type: 'tool_execution_start',
          toolCallId: 'p1',
          toolName: 'read',
          args: { path: 'lib/app.dart' },
        },
        {
          type: 'tool_execution_end',
          toolCallId: 'p1',
          toolName: 'read',
          result: 'ENOENT: no such file',
          isError: true,
          durationMs: 12,
        },
        assistant(ready),
      ],
    },
  ])

  const events = await collect(new PiAdapter({ bin }), ctx())

  assert.equal(JSON.stringify(events).includes('SECRET_PI_THOUGHT'), false)
  assert.deepEqual(
    events.filter((e) => e.type === 'thinking' || e.type === 'tool' || e.type === 'tool_result'),
    [
      { type: 'thinking' },
      { type: 'tool', name: 'read', callId: 'p1', target: 'lib/app.dart' },
      {
        type: 'tool_result',
        callId: 'p1',
        name: 'read',
        ok: false,
        durationMs: 12,
        detail: 'ENOENT: no such file',
      },
    ],
  )
})

test('per-assignment effort and read-only overrides apply to pi args', async () => {
  const { bin, calls } = fakeCli([
    { stdout: [header, assistant(ready)] },
    { stdout: [header, assistant(ready)] },
  ])
  const adapter = new PiAdapter({ bin, thinkingLevel: 'low' })

  await collect(adapter, ctx({ effort: 'high' }))
  await collect(adapter, ctx({ permissionMode: 'plan', effort: 'xhigh' }))

  const [run1, run2] = calls()
  assert.equal(run1.argv[run1.argv.indexOf('--thinking') + 1], 'high')
  assert.equal(run1.argv.includes('--exclude-tools'), false)

  assert.equal(run2.argv[run2.argv.indexOf('--thinking') + 1], 'xhigh')
  assert.equal(run2.argv[run2.argv.indexOf('--exclude-tools') + 1], 'edit,write')
})
