// Unit and HTTP E2E tests for MCP JSON bulk import (`parseMcpJsonImport` and
// `POST /api/v1/integrations/import-json`).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync, statSync } from 'node:fs'
import { join } from 'node:path'
import { parseMcpJsonImport } from '../../src/config/mcp-json-import.ts'
import { normalizeIntegrationId, isValidIntegrationId } from '../../src/config/integrations.ts'
import { serve } from '../../src/server/serve.ts'
import { tempDir } from '../support/tmp.ts'

test('parseMcpJsonImport parses mcpServers wrapper and bare maps, normalizes IDs, and maps sse to http', () => {
  const rawJson = JSON.stringify({
    mcpServers: {
      'GitHub Enterprise': {
        command: 'npx',
        args: ['-y', '@modelcontextprotocol/server-github'],
        env: { GITHUB_TOKEN: 'ghp_super_secret_token_value' },
      },
      'linear-mcp': {
        type: 'sse',
        url: 'https://mcp.linear.app/sse',
        headers: { Authorization: 'Bearer lin_secret_abc123' },
      },
      'docs-http': {
        url: 'https://mcp.example.com/mcp',
      },
    },
  })

  const batch = parseMcpJsonImport({ json: rawJson }, [], 'skip')
  assert.equal(batch.ok, true)
  assert.equal(batch.valid, true)
  assert.equal(batch.summary.total, 3)
  assert.equal(batch.summary.toCreate, 3)
  assert.equal(batch.summary.invalid, 0)

  const serializedPreview = JSON.stringify(batch.entries.map((e) => e.view))
  assert.ok(!serializedPreview.includes('ghp_super_secret_token_value'))
  assert.ok(!serializedPreview.includes('lin_secret_abc123'))

  const gh = batch.entries[0]!
  assert.equal(gh.view.sourceKey, 'GitHub Enterprise')
  assert.equal(gh.view.id, 'github-enterprise')
  assert.equal(gh.view.transport, 'stdio')
  assert.deepEqual(gh.view.envKeys, ['GITHUB_TOKEN'])
  assert.equal(gh.config?.enabled, true)
  assert.equal(gh.config?.settings.accessMode, 'read_only')

  const linear = batch.entries[1]!
  assert.equal(linear.view.id, 'linear-mcp')
  assert.equal(linear.view.transport, 'http')
  assert.equal(linear.view.normalizedFrom, 'sse')
  assert.deepEqual(linear.view.headerKeys, ['Authorization'])
  assert.ok(linear.view.notices.some((n) => n.toLowerCase().includes('sse')))

  // Bare map without mcpServers wrapper also works, and /sse URL implies sse -> http.
  const bare = parseMcpJsonImport(
    {
      json: JSON.stringify({
        slack: { url: 'https://mcp.slack.com/sse' },
      }),
    },
    [],
    'skip',
  )
  assert.equal(bare.ok, true)
  assert.equal(bare.valid, true)
  assert.equal(bare.entries[0]?.view.transport, 'http')
  assert.equal(bare.entries[0]?.view.normalizedFrom, 'sse')
})

test('parseMcpJsonImport detects invalid JSON, duplicate normalized IDs, invalid fields, and plugin collisions', () => {
  const badJson = parseMcpJsonImport({ json: '{ not valid json' }, [], 'skip')
  assert.equal(badJson.ok, false)
  assert.match(badJson.error ?? '', /Invalid JSON/i)

  const dupAndInvalid = parseMcpJsonImport(
    {
      json: JSON.stringify({
        mcpServers: {
          'My Server': { command: 'npx', args: ['a'] },
          'my-server': { command: 'npx', args: ['b'] },
          'bad-url': { type: 'http', url: 'ftp://invalid.example.com' },
          'plugin-collision': { command: 'npx', args: ['c'] },
        },
      }),
    },
    [{ id: 'plugin-collision', kind: 'plugin' }],
    'overwrite',
  )
  assert.equal(dupAndInvalid.ok, true)
  assert.equal(dupAndInvalid.valid, false)
  assert.equal(dupAndInvalid.summary.valid, 1)
  assert.equal(dupAndInvalid.summary.invalid, 3)

  assert.match(dupAndInvalid.entries[1]?.view.error ?? '', /duplicate server ID/i)
  assert.match(dupAndInvalid.entries[2]?.view.error ?? '', /invalid mcp url/i)
  assert.match(dupAndInvalid.entries[3]?.view.error ?? '', /plugin integration/i)

  assert.equal(isValidIntegrationId(normalizeIntegrationId('  My_Server.v1  ')), true)
  assert.equal(normalizeIntegrationId('  My_Server.v1  '), 'my_server.v1')
  assert.equal(normalizeIntegrationId('a'.repeat(80)).length, 48)
})

test('HTTP integrations/import-json enforces admin auth, redacts secrets, handles skip/overwrite, and validates full batch before writing', async (t) => {
  const dir = tempDir('sa-mcp-import-')
  const db = join(dir, 'hub.db')
  const served = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db,
      admin: { login: 'admin' },
      allowlist: ['admin', 'member'],
    },
    () => {},
  )
  t.after(() => served.close())

  const addr = served.server.address()
  assert.ok(addr && typeof addr === 'object')
  const baseUrl = `http://127.0.0.1:${addr.port}`
  const adminToken = served.hub.users.add('admin-user', { admin: true })
  const memberToken = served.hub.users.add('member-user', { admin: false })

  const post = async (op: string, body: Record<string, unknown>, token = adminToken) => {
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

  const sampleJson = JSON.stringify({
    mcpServers: {
      github: {
        command: 'npx',
        args: ['-y', '@modelcontextprotocol/server-github'],
        env: { GITHUB_TOKEN: 'ghp_secret_never_leak_12345' },
      },
      'linear-mcp': {
        type: 'sse',
        url: 'https://mcp.linear.app/sse',
        headers: { Authorization: 'Bearer secret_linear_header_999' },
      },
    },
  })

  // 1. Non-admin gets HTTP 403.
  const forbidden = await post(
    'integrations/import-json',
    { json: sampleJson, dryRun: true, conflictMode: 'skip' },
    memberToken,
  )
  assert.equal(forbidden.status, 403)

  // 2. Dry-run preview returns redacted preview and does not write mcps.yaml.
  const preview = await post('integrations/import-json', {
    json: sampleJson,
    dryRun: true,
    conflictMode: 'skip',
  })
  assert.equal(preview.status, 200, JSON.stringify(preview.data))
  assert.equal(preview.data.dryRun, true)
  assert.equal(preview.data.valid, true)
  assert.equal(preview.data.summary.total, 2)
  assert.equal(preview.data.summary.toCreate, 2)
  const previewText = JSON.stringify(preview.data)
  assert.ok(!previewText.includes('ghp_secret_never_leak_12345'))
  assert.ok(!previewText.includes('secret_linear_header_999'))
  const yamlPath = join(dir, 'mcps.yaml')
  assert.equal(existsSync(yamlPath), false, 'dryRun must not write mcps.yaml')

  // 3. Batch with one invalid entry fails with 400 and does NOT write mcps.yaml.
  const partialBad = await post('integrations/import-json', {
    json: JSON.stringify({
      mcpServers: {
        validone: { command: 'npx', args: ['-y', 'server-a'] },
        broken: { type: 'http', url: 'not-a-valid-url' },
      },
    }),
    dryRun: false,
    conflictMode: 'skip',
  })
  assert.equal(partialBad.status, 400)
  assert.equal(partialBad.data.valid, false)
  assert.equal(partialBad.data.summary.invalid, 1)
  assert.equal(existsSync(yamlPath), false, 'invalid batch must not write mcps.yaml')

  // 4. Commit valid batch writes mcps.yaml with mode 0600 and redacts secrets in response.
  const committed = await post('integrations/import-json', {
    json: sampleJson,
    dryRun: false,
    conflictMode: 'skip',
  })
  assert.equal(committed.status, 200, JSON.stringify(committed.data))
  assert.equal(committed.data.ok, true)
  assert.equal(committed.data.summary.imported, 2)
  assert.equal(committed.data.summary.skipped, 0)
  assert.equal(committed.data.integrations.length, 2)
  const commitText = JSON.stringify(committed.data)
  assert.ok(!commitText.includes('ghp_secret_never_leak_12345'))
  assert.ok(!commitText.includes('secret_linear_header_999'))

  assert.equal(statSync(yamlPath).mode & 0o777, 0o600)
  const yamlContent = readFileSync(yamlPath, 'utf8')
  assert.ok(yamlContent.includes('ghp_secret_never_leak_12345'))
  assert.ok(yamlContent.includes('secret_linear_header_999'))

  // 5. Re-importing with conflictMode: 'skip' preserves existing config.
  const updatedJson = JSON.stringify({
    mcpServers: {
      github: {
        command: 'node',
        args: ['custom-github.js'],
        env: { GITHUB_TOKEN: 'ghp_updated_token_value' },
      },
      'postgres-readonly': {
        command: 'npx',
        args: ['-y', '@modelcontextprotocol/server-postgres'],
      },
    },
  })
  const skipped = await post('integrations/import-json', {
    json: updatedJson,
    dryRun: false,
    conflictMode: 'skip',
  })
  assert.equal(skipped.status, 200, JSON.stringify(skipped.data))
  assert.equal(skipped.data.summary.imported, 1)
  assert.equal(skipped.data.summary.skipped, 1)
  const ghAfterSkip = (skipped.data.integrations as any[]).find((i) => i.id === 'github')
  assert.equal(ghAfterSkip.settings.command, 'npx', 'skip must preserve existing server')

  // 6. Re-importing with conflictMode: 'overwrite' updates existing config.
  const overwritten = await post('integrations/import-json', {
    json: updatedJson,
    dryRun: false,
    conflictMode: 'overwrite',
  })
  assert.equal(overwritten.status, 200, JSON.stringify(overwritten.data))
  assert.equal(overwritten.data.summary.overwritten, 2)
  const ghAfterOverwrite = (overwritten.data.integrations as any[]).find((i) => i.id === 'github')
  assert.equal(ghAfterOverwrite.settings.command, 'node', 'overwrite must update existing server')
})
