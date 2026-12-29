import assert from 'node:assert/strict'
import { test } from 'node:test'
import { tickets as cliTicketList } from '../../clients/cli/commands/inspect.ts'
import { close as cliTicketClose } from '../../clients/cli/commands/tasks.ts'
import type { Client } from '../../clients/cli/client.ts'
import type { Opts } from '../../clients/cli/options.ts'

function baseOpts(overrides: Partial<Opts> = {}): Opts {
  return {
    json: true,
    help: false,
    version: false,
    wait: false,
    follow: false,
    rotate: false,
    force: false,
    'no-start': false,
    'no-project': false,
    link: false,
    yes: false,
    'run-prerequisites': false,
    'skip-setup': false,
    all: false,
    'token-stdin': false,
    'readonly-debug': false,
    ...overrides,
  } as Opts
}

test('CLI ticket list omits includeArchived by default and sends includeArchived: true for --all or --phase archived', async () => {
  const calls: { op: string; body: unknown }[] = []
  const fakeApi = {
    call: async (op: string, body?: unknown) => {
      calls.push({ op, body })
      return { tickets: [] }
    },
  } as unknown as Client

  const origLog = console.log
  console.log = () => {}
  try {
    await cliTicketList(fakeApi, baseOpts())
    await cliTicketList(fakeApi, baseOpts({ phase: 'working,ended' }))
    await cliTicketList(fakeApi, baseOpts({ phase: 'archived' }))
    await cliTicketList(fakeApi, baseOpts({ phase: 'ended,archived' }))
    await cliTicketList(fakeApi, baseOpts({ all: true }))
  } finally {
    console.log = origLog
  }

  assert.deepEqual(calls, [
    { op: 'tickets', body: undefined },
    { op: 'tickets', body: { phase: 'working,ended' } },
    { op: 'tickets', body: { includeArchived: true, phase: 'archived' } },
    { op: 'tickets', body: { includeArchived: true, phase: 'ended,archived' } },
    { op: 'tickets', body: { includeArchived: true } },
  ])
})

test('CLI ticket close queries only ticketIds: [ticketId] when checking phase on TTY', async () => {
  const calls: { op: string; body: unknown }[] = []
  const fakeApi = {
    call: async (op: string, body?: unknown) => {
      calls.push({ op, body })
      if (op === 'tickets') {
        return { tickets: [{ id: 'T-CLOSE-1', phase: 'idle' }] }
      }
      return {}
    },
  } as unknown as Client

  const origIsTTY = process.stdin.isTTY
  const origLog = console.log
  Object.defineProperty(process.stdin, 'isTTY', { value: true, configurable: true })
  console.log = () => {}
  try {
    const code = await cliTicketClose(fakeApi, baseOpts({ yes: false, force: false }), [
      'T-CLOSE-1',
    ])
    assert.equal(code, 0)
  } finally {
    Object.defineProperty(process.stdin, 'isTTY', { value: origIsTTY, configurable: true })
    console.log = origLog
  }

  assert.deepEqual(calls, [
    { op: 'tickets', body: { ticketIds: ['T-CLOSE-1'] } },
    { op: 'close', body: { ticketId: 'T-CLOSE-1', reason: undefined } },
  ])
})
