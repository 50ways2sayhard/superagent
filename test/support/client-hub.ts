// A Hub running on its own (pump started) with the client API on a real port (seams O, F').
import type { TestContext } from 'node:test'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import type { Duplex } from 'node:stream'
import { openHub, type HubOptions } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import type { ExternalIssuesService } from '../../src/adapters/issues/service.ts'
import { orchestratorPromptSections } from '../../src/adapters/sessions/main/tools.ts'
import { planPromptSections } from '../../src/adapters/sessions/plan/plan-tools.ts'
import { rolePromptSections } from '../../src/adapters/sessions/role/role-tools.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import type { AgentAdapter } from '../../src/adapters/runner/agents/adapter.ts'
import { AcceptAllMainSession, ScriptedAgent, tempDbPath } from './fakes.ts'

export type ClientHub = Awaited<ReturnType<typeof clientHub>>

export async function clientHub(
  t: TestContext,
  opts: {
    agent?: AgentAdapter
    overrides?: Partial<HubOptions>
    externalIssues?: ExternalIssuesService
  } = {},
) {
  const agent =
    opts.agent ??
    new ScriptedAgent(() => [
      { type: 'text', text: 'x' },
      { type: 'report', status: 'ready', summary: 'Wrote hello.py' },
    ])
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent, workRoot: dbPath + '.work' }),
    promptSections: {
      orchestrator: orchestratorPromptSections,
      role: rolePromptSections,
      plan: planPromptSections,
    },
    ...opts.overrides,
  })
  const apiDeps = opts.externalIssues
    ? Object.assign(Object.create(hub.apiDeps), { externalIssues: opts.externalIssues })
    : hub.apiDeps
  const api = createClientApi(apiDeps)
  hub.start({ pumpMs: 20 })
  const server = createServer((req, res) => {
    if (req.url?.startsWith('/api/')) return api.clientApi(req, res)
    res.writeHead(404).end()
  })
  const sockets = new Set<Duplex>()
  server.on('upgrade', (req, socket, head) => {
    sockets.add(socket)
    socket.once('close', () => sockets.delete(socket))
    if (req.url?.startsWith('/api/v1/ws')) return api.clientWs(req, socket, head)
    socket.end('HTTP/1.1 404 Not Found\r\n\r\n')
  })
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r))
  t.after(async () => {
    for (const s of sockets) s.destroy()
    server.closeAllConnections()
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
  })
  const url = `http://127.0.0.1:${(server.address() as AddressInfo).port}`
  const alice = hub.users.add('alice', { admin: true })
  const bob = hub.users.add('bob')
  const call = async (path: string, body: unknown, token: string | null = alice) => {
    const res = await fetch(url + path, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        ...(token ? { authorization: `Bearer ${token}` } : {}),
      },
      body: JSON.stringify(body),
    })
    const text = await res.text()
    return { status: res.status, body: text ? JSON.parse(text) : null }
  }
  return { hub, url, dbPath, agent: agent as ScriptedAgent, tokens: { alice, bob }, call }
}
