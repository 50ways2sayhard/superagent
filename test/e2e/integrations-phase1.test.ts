// Phase 1 E2E acceptance test:
// - Real isolated `serve()` Hub HTTP API: save stdio MCP integration, verify mode `0o600` on
//   `mcps.yaml`, verify redaction, test live connection, verify secret preservation on edit.
// - Agent-initiated `request_mcp_access` L2 proposal -> human confirm upgrades to `read_write`,
//   grants role `lead`, and wakes the requesting PlanSession via `proposal_confirmed` SessionNotice.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, statSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { openHub } from '../../src/hub/hub.ts'
import { serve } from '../../src/server/serve.ts'
import { IntegrationRegistry } from '../../src/adapters/sources/registry.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import {
  ScriptedPlanSessions,
  type PlanCardEvent,
  type PlanContextPayload,
  type PlanEngine,
} from '../../src/hub/orchestration/plans/plan-sessions.ts'
import {
  AcceptAllMainSession,
  defaultClientSources,
  ScriptedAgent,
  tempDbPath,
} from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

const FAKE_MCP = resolve(import.meta.dirname, '../support/fake-mcp-server.mjs')

test('Phase 1 E2E: HTTP integrations/save enforces 0600, redacts secrets, tests connection, and preserves secrets on edit', async (t) => {
  const dir = tempDir('sa-e2e-p1-')
  const stateFile = join(dir, 'state.json')
  writeFileSync(
    stateFile,
    JSON.stringify({ mr: { iid: 908, project: 'ios/ftphonegrowth', state: 'opened' } }),
  )

  const db = join(dir, 'hub.db')
  const served = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db,
      admin: { login: 'admin' },
      allowlist: ['admin'],
    },
    () => {},
  )
  t.after(() => served.close())
  const addr = served.server.address()
  assert.ok(addr && typeof addr === 'object')
  const baseUrl = `http://127.0.0.1:${addr.port}`
  const token = served.hub.users.add('admin-cli', { admin: true })

  const post = async (op: string, body: Record<string, unknown>) => {
    const res = await fetch(`${baseUrl}/api/v1/${op}`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${token}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify(body),
    })
    return { status: res.status, data: (await res.json()) as Record<string, any> }
  }
  const get = async (op: string) => {
    const res = await fetch(`${baseUrl}/api/v1/${op}`, {
      headers: { authorization: `Bearer ${token}` },
    })
    return { status: res.status, data: (await res.json()) as Record<string, any> }
  }

  // 1. Save a stdio MCP integration with a secret env var.
  const save1 = await post('integrations/save', {
    integration: {
      id: 'gitlab-mock',
      kind: 'mcp',
      name: 'GitLab Mock',
      enabled: true,
      settings: {
        transport: 'stdio',
        command: process.execPath,
        args: [FAKE_MCP, stateFile],
        env: { FAKE_MCP_STATE_FILE: stateFile, GITLAB_TOKEN: 'glpat-super-secret-908' },
        accessMode: 'read_only',
        timeoutMs: 10_000,
      },
    },
  })
  assert.equal(save1.status, 200, JSON.stringify(save1.data))

  // 2. Verify mcps.yaml mode is strictly 0o600.
  const yamlPath = join(dir, 'mcps.yaml')
  const mode = statSync(yamlPath).mode & 0o777
  assert.equal(mode, 0o600, `expected 0600 on mcps.yaml, got 0${mode.toString(8)}`)
  assert.ok(readFileSync(yamlPath, 'utf8').includes('glpat-super-secret-908'))

  // 3. GET /api/v1/integrations redacts the secret and exposes a hint.
  const listed = await get('integrations')
  assert.equal(listed.status, 200)
  const rawListJson = JSON.stringify(listed.data)
  assert.ok(
    !rawListJson.includes('glpat-super-secret-908'),
    'plaintext secret must never appear in API response',
  )
  const intg = (listed.data.integrations as any[]).find((i) => i.id === 'gitlab-mock')
  assert.ok(intg)
  assert.equal(intg.settings.accessMode, 'read_only')
  assert.equal(intg.secretStatus['env.GITLAB_TOKEN']?.configured, true)
  assert.ok(typeof intg.secretStatus['env.GITLAB_TOKEN']?.hint === 'string')

  // 4. Test connection discovers live tools from fake-mcp-server.mjs.
  const tested = await post('integrations/test', { id: 'gitlab-mock' })
  assert.equal(tested.status, 200)
  assert.equal(tested.data.ok, true, JSON.stringify(tested.data))
  assert.ok((tested.data.tools as any[]).some((x) => x.name === 'get_merge_request'))
  assert.ok((tested.data.tools as any[]).some((x) => x.name === 'merge_merge_request'))

  // 5. Edit display name without re-sending GITLAB_TOKEN -> secret is preserved!
  const save2 = await post('integrations/save', {
    integration: {
      id: 'gitlab-mock',
      kind: 'mcp',
      name: 'GitLab Mock Renamed',
      enabled: true,
      settings: {
        transport: 'stdio',
        command: process.execPath,
        args: [FAKE_MCP, stateFile],
        env: { FAKE_MCP_STATE_FILE: stateFile },
        accessMode: 'read_only',
        timeoutMs: 10_000,
      },
    },
  })
  assert.equal(save2.status, 200, JSON.stringify(save2.data))
  assert.ok(
    readFileSync(yamlPath, 'utf8').includes('glpat-super-secret-908'),
    'omitted secret must be preserved on edit',
  )
  assert.equal(save2.data.integration.name, 'GitLab Mock Renamed')
})

test('Phase 1 E2E: PlanSession request_mcp_access proposal -> confirm upgrades access, grants role, and wakes PlanSession', async (t) => {
  const dir = tempDir('sa-e2e-p1-prop-')
  const stateFile = join(dir, 'state.json')
  writeFileSync(
    stateFile,
    JSON.stringify({ mr: { iid: 908, project: 'ios/ftphonegrowth', state: 'opened' } }),
  )

  const registry = new IntegrationRegistry({
    publicUrl: 'http://127.0.0.1:0',
    initial: [
      {
        id: 'gitlab-mock',
        kind: 'mcp',
        name: 'GitLab Mock',
        enabled: false,
        settings: {
          transport: 'stdio',
          command: process.execPath,
          args: [FAKE_MCP, stateFile],
          env: { FAKE_MCP_STATE_FILE: stateFile },
          accessMode: 'read_only',
          timeoutMs: 10_000,
        },
      },
    ],
  })
  await registry.start()
  t.after(() => registry.close())

  const seenNotices: Array<{ card: PlanCardEvent; ctx: PlanContextPayload | null }> = []
  let capturedEngine: PlanEngine | undefined
  const ps = new ScriptedPlanSessions((engine, card) => {
    capturedEngine = engine
    if (card.kind === 'session_notice') {
      const ctx = engine.planContext(card.planId)
      seenNotices.push({ card, ctx: 'error' in ctx ? null : ctx })
    }
  })

  const dbPath = tempDbPath()
  let latestRoles: Array<{ name: string; mcpServers?: string[] }> = []
  const hub = openHub({
    clientSources: defaultClientSources(),
    sources: [],
    dbPath,
    allowlist: ['alice'],
    roles: [
      {
        name: 'lead',
        prompt: 'Lead role',
        model: { provider: { name: 'stub', kind: 'anthropic' }, modelId: 'claude' },
        workers: [],
        collaboration: 'solo',
      },
    ],
    onRolesChanged: (next) => {
      latestRoles = next
    },
    integrations: registry,
    mainSession: new AcceptAllMainSession(),
    planSessions: ps,
    executor: new Runner({ agent: new ScriptedAgent(() => []), workRoot: `${dbPath}.work` }),
  })
  t.after(() => hub.close())

  const created = hub.createPlan({
    title: 'MR908 Plan',
    bodyMarkdown: 'Check MR908',
    status: 'pending_review',
    initiator: 'alice',
  })
  assert.equal(created.ok, true)
  if (!created.ok) return
  const planId = created.plan.id
  hub.sendPlanMessage(planId, { text: 'init', by: { login: 'alice', admin: false } })
  await hub.drain()
  assert.ok(capturedEngine)

  // Request enabling gitlab-mock, upgrading to read_write, and granting to role `lead`.
  const req = capturedEngine.requestMcpAccess!(planId, {
    integrationId: 'gitlab-mock',
    reason: 'Need read_write access to merge MR908 after checks pass',
    enableServer: true,
    accessMode: 'read_write',
    grantToRole: 'lead',
  })
  assert.equal(req.ok, true)
  if (!req.ok) return

  // Not yet applied before confirmation.
  assert.equal(registry.get('gitlab-mock')?.enabled, false)
  assert.equal(registry.get('gitlab-mock')?.settings.accessMode, 'read_only')

  // Human approves L2 proposal.
  const confirmed = await hub.confirmProposal(req.proposalId, { login: 'alice', admin: true })
  assert.equal(confirmed.ok, true, JSON.stringify(confirmed))
  assert.equal(registry.get('gitlab-mock')?.enabled, true)
  assert.equal(registry.get('gitlab-mock')?.settings.accessMode, 'read_write')
  assert.deepEqual(latestRoles.find((r) => r.name === 'lead')?.mcpServers, ['gitlab-mock'])

  // PlanSession is woken up with a proposal_confirmed SessionNotice!
  await hub.drain()
  assert.equal(seenNotices.length, 1)
  assert.equal(seenNotices[0].ctx?.trigger?.sessionNotice?.sourceKind, 'proposal_confirmed')
  assert.ok(seenNotices[0].ctx?.trigger?.sessionNotice?.title.includes('gitlab-mock'))
})
