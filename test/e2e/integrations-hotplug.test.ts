// E2E test verifying zero-restart hot-plugging of external integrations:
// - HTTP API save adds MCP integration live -> test discovers tools & updates status to connected.
// - Direct disk edit to `mcps.yaml` and `plugins.yaml` hot-reloads a webhook-capable plugin & updates MCP name.
// - Legacy `integrations.yaml` auto-migrates once into `mcps.yaml` + `plugins.yaml` + `integrations.yaml.migrated`.
// - Malformed disk YAML logs an error without crashing or dropping valid integrations.
// - HTTP API delete hot-unplugs an integration without restarting the Hub.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { stringify } from 'yaml'
import { serve } from '../../src/server/serve.ts'
import { saveMcps, savePlugins } from '../../src/config/integrations.ts'
import { tempDir } from '../support/tmp.ts'

const FAKE_MCP = resolve(import.meta.dirname, '../support/fake-mcp-server.mjs')
const GITLAB_PLUGIN = resolve(import.meta.dirname, '../../plugins/gitlab/index.mjs')

test('Integrations hot-plug via HTTP API and split mcps.yaml / plugins.yaml with zero Hub restart', async (t) => {
  const dir = tempDir('sa-e2e-hotplug-')
  const stateFile = join(dir, 'state.json')
  writeFileSync(
    stateFile,
    JSON.stringify({ mr: { iid: 908, project: 'ios/ftphonegrowth', state: 'opened' } }),
  )
  const mcpsPath = join(dir, 'mcps.yaml')
  const pluginsPath = join(dir, 'plugins.yaml')
  const logs: Array<Record<string, unknown>> = []

  const served = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db: join(dir, 'hub.db'),
      admin: { login: 'admin' },
      allowlist: ['admin'],
    },
    (e) => logs.push(e),
  )
  t.after(() => served.close())

  const addr = served.server.address()
  assert.ok(addr && typeof addr === 'object')
  const baseUrl = `http://127.0.0.1:${addr.port}`
  const token = served.hub.users.add('admin-cli', { admin: true })

  const get = async (op: string) => {
    const res = await fetch(`${baseUrl}/api/v1/${op}`, {
      headers: { authorization: `Bearer ${token}` },
    })
    return { status: res.status, data: (await res.json()) as Record<string, any> }
  }
  const post = async (op: string, body: Record<string, unknown>) => {
    const res = await fetch(`${baseUrl}/api/v1/${op}`, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify(body),
    })
    return { status: res.status, data: (await res.json()) as Record<string, any> }
  }

  // 1. Starts empty.
  const initList = await get('integrations')
  assert.equal(initList.status, 200)
  assert.deepEqual(initList.data.integrations, [])

  // 2. Hot-plug MCP via HTTP API -> test discovers tools & status flips to connected.
  const mcpCfg = {
    id: 'gitlab-mock',
    kind: 'mcp',
    name: 'GitLab Mock',
    enabled: true,
    settings: {
      transport: 'stdio',
      command: process.execPath,
      args: [FAKE_MCP, stateFile],
      env: { FAKE_MCP_STATE_FILE: stateFile },
      accessMode: 'read_only',
      timeoutMs: 10_000,
    },
  }
  const saved = await post('integrations/save', { integration: mcpCfg })
  assert.equal(saved.status, 200)

  const tested = await post('integrations/test', { id: 'gitlab-mock' })
  assert.equal(tested.status, 200)
  assert.equal(tested.data.ok, true)

  const afterTest = await get('integrations')
  const liveMcp = (afterTest.data.integrations as any[]).find((i) => i.id === 'gitlab-mock')
  assert.ok(liveMcp)
  assert.equal(liveMcp.status.state, 'connected')
  assert.ok(
    Array.isArray(liveMcp.status.discoveredTools) && liveMcp.status.discoveredTools.length >= 2,
  )

  // 3. Hot-reload via direct disk edits to mcps.yaml + plugins.yaml (rename MCP + add webhook-capable gitlab plugin).
  saveMcps(mcpsPath, [{ ...mcpCfg, name: 'GitLab Mock Disk Reloaded' }])
  savePlugins(pluginsPath, [
    {
      id: 'gl-disk-hook',
      kind: 'plugin',
      name: 'Disk GitLab Webhook',
      enabled: true,
      settings: {
        command: process.execPath,
        args: [GITLAB_PLUGIN],
        config: { authMode: 'webhook_only' },
        secrets: { webhookSecret: 'disk-secret' },
        policy: { defaultTarget: { kind: 'main' } },
      },
    },
  ])

  const deadline = Date.now() + 5_000
  let diskLoaded = false
  while (Date.now() < deadline) {
    const cur = await get('integrations')
    const list = cur.data.integrations as any[]
    const mcpItem = list.find((i) => i.id === 'gitlab-mock')
    const whItem = list.find((i) => i.id === 'gl-disk-hook')
    if (mcpItem?.name === 'GitLab Mock Disk Reloaded' && whItem?.status?.state === 'connected') {
      diskLoaded = true
      break
    }
    await new Promise((r) => setTimeout(r, 80))
  }
  assert.equal(
    diskLoaded,
    true,
    'expected mcps.yaml and plugins.yaml disk edits to hot-reload live',
  )

  const whRes = await fetch(`${baseUrl}/webhooks/gl-disk-hook`, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-gitlab-token': 'disk-secret',
      'x-gitlab-event': 'Merge Request Hook',
    },
    body: JSON.stringify({
      object_kind: 'merge_request',
      project: { path_with_namespace: 'ios/ftphonegrowth' },
      object_attributes: { iid: 908, state: 'merged', action: 'merge', title: 'Hotplug MR' },
    }),
  })
  assert.equal(whRes.status, 200)

  // Fallback route `/webhooks/gitlab` resolves by plugin sourceName.
  const fallbackRes = await fetch(`${baseUrl}/webhooks/gitlab`, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-gitlab-token': 'disk-secret',
      'x-gitlab-event': 'Merge Request Hook',
    },
    body: JSON.stringify({
      object_kind: 'merge_request',
      project: { path_with_namespace: 'ios/ftphonegrowth' },
      object_attributes: { iid: 909, state: 'merged', action: 'merge', title: 'Fallback MR' },
    }),
  })
  assert.equal(fallbackRes.status, 200)

  // 4. Malformed disk YAML must not crash Hub or wipe valid integrations.
  writeFileSync(mcpsPath, 'mcps: [unclosed', 'utf8')
  await new Promise((r) => setTimeout(r, 350))
  const afterBad = await get('integrations')
  assert.equal(afterBad.status, 200)
  assert.equal((afterBad.data.integrations as any[]).length, 2)
  assert.ok(logs.some((e) => e.kind === 'integrations.reload_error'))

  // 5. Hot-unplug via HTTP API.
  const delRes = await post('integrations/delete', { id: 'gl-disk-hook' })
  assert.equal(delRes.status, 200)
  const afterDel = await get('integrations')
  assert.equal(
    (afterDel.data.integrations as any[]).some((i) => i.id === 'gl-disk-hook'),
    false,
  )
  const deletedWhRes = await fetch(`${baseUrl}/webhooks/gl-disk-hook`, {
    method: 'POST',
    body: '{}',
  })
  assert.equal(deletedWhRes.status, 404)
})

test('legacy integrations.yaml auto-migrates once into mcps.yaml and plugins.yaml', async (t) => {
  const dir = tempDir('sa-e2e-migrate-')
  const legacyPath = join(dir, 'integrations.yaml')
  writeFileSync(
    legacyPath,
    stringify({
      integrations: [
        {
          id: 'migrated-mcp',
          kind: 'mcp',
          name: 'Migrated MCP',
          enabled: true,
          settings: {
            transport: 'http',
            url: 'http://127.0.0.1:9999/mcp',
            accessMode: 'read_only',
          },
        },
        {
          id: 'migrated-plugin',
          kind: 'plugin',
          name: 'Migrated Plugin',
          enabled: false,
          settings: {
            command: process.execPath,
            args: [GITLAB_PLUGIN],
            config: { authMode: 'webhook_only' },
          },
        },
      ],
    }),
    { mode: 0o600 },
  )

  const logs: Array<Record<string, unknown>> = []
  const served = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db: join(dir, 'hub.db'),
      admin: { login: 'admin' },
      allowlist: ['admin'],
    },
    (e) => logs.push(e),
  )
  t.after(() => served.close())

  assert.equal(existsSync(legacyPath), false)
  assert.equal(existsSync(`${legacyPath}.migrated`), true)
  assert.equal(existsSync(join(dir, 'mcps.yaml')), true)
  assert.equal(existsSync(join(dir, 'plugins.yaml')), true)
  assert.ok(logs.some((e) => e.kind === 'integrations.migrated' && e.mcps === 1 && e.plugins === 1))
  const list = served.hub.listIntegrations()
  assert.ok(list.some((i) => i.id === 'migrated-mcp' && i.kind === 'mcp'))
  assert.ok(list.some((i) => i.id === 'migrated-plugin' && i.kind === 'plugin'))
})
