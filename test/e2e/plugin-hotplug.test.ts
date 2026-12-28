// E2E tests for `sa-ext/v1` external process plugins under a live `serve()` Hub:
// 1. Zero-restart HTTP hot-plug, env/secrets masking, SA_DATA_DIR & secret delivery via stdin
// 2. Bidirectional `channel/event` -> Hub accept -> `channel/send` reply delivery
// 3. `notice/emit` -> Hub `SessionNotice` (`notice.created` in journal)
// 4. `POST /webhooks/<id>` -> plugin `webhook/handle` transform -> notice delivery
// 5. Direct disk edit to `plugins.yaml` hot-reloads plugin config without restarting Hub
// 6. Flood attack trips L4 circuit breaker (`circuitOpen: true`), kills plugin, Hub stays healthy
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { serve } from '../../src/server/serve.ts'
import { savePlugins } from '../../src/config/integrations.ts'
import { tempDir } from '../support/tmp.ts'

const FAKE_PLUGIN = resolve(import.meta.dirname, '../support/fake-ext-plugin.mjs')

async function waitFor(
  fn: () => boolean | Promise<boolean>,
  timeoutMs = 4_000,
  label = 'condition',
): Promise<void> {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    if (await fn()) return
    await new Promise((r) => setTimeout(r, 40))
  }
  throw new Error(`timed out waiting for ${label}`)
}

test('sa-ext/v1 plugin hot-plug, bidirectional channel, notice, webhook, disk reload, and flood circuit breaker', async (t) => {
  const prevHubSecret = process.env.HUB_SUPER_SECRET
  process.env.HUB_SUPER_SECRET = 'must-never-leak-to-plugin'
  t.after(() => {
    if (prevHubSecret === undefined) delete process.env.HUB_SUPER_SECRET
    else process.env.HUB_SUPER_SECRET = prevHubSecret
  })

  const dir = tempDir('sa-e2e-plugin-')
  const replyLogFile = join(dir, 'replies.jsonl')
  const cmdFile = join(dir, 'cmd.jsonl')
  const yamlPath = join(dir, 'plugins.yaml')
  const logs: Array<Record<string, unknown>> = []

  const served = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db: join(dir, 'hub.db'),
      admin: { login: 'admin' },
      allowlist: ['admin', 'alice'],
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

  // 1. Hot-plug plugin via HTTP API -> connected, secrets masked in GET, delivered via stdin, Hub env isolated.
  const pluginCfg = {
    id: 'fake-chat',
    kind: 'plugin',
    name: 'Fake Chat',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [FAKE_PLUGIN],
      env: { FAKE_CUSTOM_HOST: 'plugin.local' },
      config: {
        sourceName: 'fakeext',
        displayLabel: 'FakeChat',
        replyLogFile,
        commandFile: cmdFile,
      },
      secrets: { apiToken: 'super-secret-plugin-token' },
      policy: {
        allowedSenders: ['u_alice'],
        senderLogins: { u_alice: 'alice' },
        defaultTarget: { kind: 'main' },
      },
      display: { label: 'FakeChat', avatar: 'lucide:message-square', accentColor: '#0EA5E9' },
    },
  }
  const saveRes = await post('integrations/save', { integration: pluginCfg })
  assert.equal(saveRes.status, 200)

  const listRes = await get('integrations')
  const rawListText = JSON.stringify(listRes.data)
  assert.equal(
    rawListText.includes('super-secret-plugin-token'),
    false,
    'plaintext secret must be redacted',
  )
  const item = (listRes.data.integrations as any[]).find((i) => i.id === 'fake-chat')
  assert.ok(item)
  assert.equal(item.status.state, 'connected')
  assert.equal(item.status.pluginMeta?.sourceName, 'fakeext')
  assert.equal(item.status.callbackUrl, `${baseUrl}/webhooks/fake-chat`)

  const testRes = await post('integrations/test', { id: 'fake-chat' })
  assert.equal(testRes.status, 200)
  assert.equal(testRes.data.ok, true)
  assert.equal(testRes.data.details.env.integrationId, 'fake-chat')
  assert.equal(testRes.data.details.env.protocolVersion, 'sa-ext/v1')
  assert.ok(String(testRes.data.details.env.dataDir).endsWith(join('plugin-data', 'fake-chat')))
  assert.equal(testRes.data.details.customEnvHost, 'plugin.local')
  assert.equal(testRes.data.details.leakedHubSecret, null)
  assert.deepEqual(testRes.data.details.secretKeys, ['apiToken'])
  assert.equal(testRes.data.details.hasSecretValue, true)

  // 2. Bidirectional channel/event -> ExplicitAcceptSession accepts -> outbox delivers channel/send reply.
  writeFileSync(
    cmdFile,
    [
      JSON.stringify({
        method: 'channel/event',
        params: {
          eventId: 'e2e-msg-1',
          kind: 'message',
          threadId: 'e2e-thread-1',
          chatType: 'p2p',
          sender: { id: 'u_alice', name: 'Alice', isBot: false },
          addressed: 'direct',
          text: 'ship hotplug',
          replyAddress: { chatId: 'room-42', msgId: 'e2e-msg-1' },
        },
      }),
      // 3. Also emit a notice event.
      JSON.stringify({
        method: 'notice/emit',
        params: {
          dedupeKey: 'e2e-notice-1',
          eventType: 'mr.merged',
          topic: 'gitlab',
          title: 'MR !908 merged',
          summary: 'Ready for review',
          artifactRef: 'ios/app!908',
          merged: true,
        },
      }),
    ].join('\n') + '\n',
    'utf8',
  )

  await waitFor(
    () => existsSync(replyLogFile) && readFileSync(replyLogFile, 'utf8').trim().length > 0,
    5_000,
    'plugin channel/send reply',
  )
  const sent = JSON.parse(readFileSync(replyLogFile, 'utf8').trim().split('\n')[0]) as {
    address: { chatId: string }
    body: string
  }
  assert.equal(sent.address.chatId, 'room-42')
  assert.match(sent.body, /^On it — tracking as T-/)

  await waitFor(
    () => logs.some((e) => e.kind === 'notice.created' && e.topic === 'mr.merged'),
    4_000,
    'notice.created journal entry',
  )

  // 4. Webhook transform via POST /webhooks/<plugin-id>.
  const whRes = await fetch(`${baseUrl}/webhooks/fake-chat`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({
      event: 'pipeline.failed',
      emitNotice: true,
      dedupeKey: 'e2e-wh-notice-1',
      title: 'Pipeline failed',
      summary: 'Job lint failed',
    }),
  })
  assert.equal(whRes.status, 202)
  assert.deepEqual(await whRes.json(), { accepted: true, kind: 'pipeline.failed' })
  await waitFor(
    () => logs.filter((e) => e.kind === 'notice.created').length >= 2,
    4_000,
    'webhook-transformed notice.created',
  )

  // 5. Disk hot-reload updates plugin display name + spawns flood test plugin.
  savePlugins(yamlPath, [
    { ...pluginCfg, name: 'Fake Chat Disk Reloaded' },
    {
      id: 'flood-plugin',
      kind: 'plugin',
      name: 'Flood Plugin',
      enabled: true,
      settings: {
        command: process.execPath,
        args: [FAKE_PLUGIN],
        config: {
          sourceName: 'floodext',
          mode: 'flood',
          floodCount: 120,
        },
        policy: {
          allowedSenders: ['u1'],
          actorLogin: 'alice',
          rateLimit: {
            channelEventsPerSec: 2,
            channelBurst: 3,
            maxEvalsPerMin: 5,
          },
        },
      },
    },
  ])

  await waitFor(
    async () => {
      const cur = await get('integrations')
      const list = cur.data.integrations as any[]
      const renamed = list.find((i) => i.id === 'fake-chat')
      const flood = list.find((i) => i.id === 'flood-plugin')
      return renamed?.name === 'Fake Chat Disk Reloaded' && flood?.status?.circuitOpen === true
    },
    5_000,
    'disk hot-reload + flood circuit breaker trip',
  )

  const afterFlood = await get('integrations')
  const floodItem = (afterFlood.data.integrations as any[]).find((i) => i.id === 'flood-plugin')
  assert.equal(floodItem.status.state, 'error')
  assert.equal(floodItem.status.circuitOpen, true)
  assert.ok(String(floodItem.status.lastError).startsWith('circuit_open:'))
  assert.ok(
    logs.some((e) => e.kind === 'plugin.circuit_open' && e.integrationId === 'flood-plugin'),
  )

  // Hub remains healthy and can delete both plugins live.
  assert.equal((await post('integrations/delete', { id: 'flood-plugin' })).status, 200)
  assert.equal((await post('integrations/delete', { id: 'fake-chat' })).status, 200)
  const finalList = await get('integrations')
  assert.deepEqual(finalList.data.integrations, [])

  // 7. Dropping a plugin manifest under <hubDir>/plugins/<id>/plugin.yaml is discovered live without restart.
  const demoPluginDir = join(dir, 'plugins', 'demo-ext')
  mkdirSync(demoPluginDir, { recursive: true })
  writeFileSync(
    join(demoPluginDir, 'plugin.yaml'),
    `id: demo-ext
name: Demo Ext
version: 0.1.0
sourceName: demoext
display:
  label: Demo
  avatar: lucide:plug
  accentColor: "#2563EB"
entry:
  command: ${process.execPath}
  args:
    - ./index.mjs
configSchema:
  - key: endpoint
    label: Endpoint
    type: string
    required: true
`,
    'utf8',
  )
  const discoveredRes = await get('integrations')
  assert.equal(discoveredRes.status, 200)
  const plugins = discoveredRes.data.plugins as Array<Record<string, any>>
  assert.equal(plugins.length, 1)
  assert.equal(plugins[0].id, 'demo-ext')
  assert.equal(plugins[0].entry.args[0], resolve(demoPluginDir, './index.mjs'))
  assert.equal(plugins[0].configSchema[0].key, 'endpoint')
})
