// Unit and HTTP E2E tests for MCP JSON bulk import (`parseMcpJsonImport` and
// `POST /api/v1/integrations/import-json`).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync, statSync } from 'node:fs'
import { join } from 'node:path'
import {
  MAX_MCP_IMPORT_JSON_BYTES,
  MAX_MCP_IMPORT_KEY_LEN,
  MAX_MCP_IMPORT_SERVERS,
  parseMcpJsonImport,
} from '../../src/config/mcp-json-import.ts'
import {
  isValidIntegrationId,
  mergePreservingSecrets,
  normalizeIntegrationId,
} from '../../src/config/integrations.ts'
import { IntegrationRegistry } from '../../src/adapters/sources/registry.ts'
import type { IntegrationConfig } from '../../src/domain/integration.ts'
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

test('parseMcpJsonImport handles VS Code servers JSON string, prototype-pollution keys, unsafe env/headers, payload caps, read_only downgrade, strict booleans/timeout, and endpoint masking', () => {
  // 1. VS Code `{ "servers": { ... } }` passed as a JSON string.
  const vsCode = parseMcpJsonImport(
    {
      json: JSON.stringify({
        servers: {
          'vscode-mcp': {
            type: 'http',
            url: 'https://user:secretpass@mcp.example.com/api?token=raw_query_secret',
            headers: { 'X-Custom': 'ok' },
            accessMode: 'read_write',
          },
        },
      }),
    },
    [],
    'skip',
  )
  assert.equal(vsCode.ok, true)
  assert.equal(vsCode.valid, true)
  assert.equal(vsCode.entries.length, 1)
  assert.equal(vsCode.entries[0]?.view.id, 'vscode-mcp')
  // accessMode is downgraded to read_only with a notice.
  assert.equal(vsCode.entries[0]?.config?.settings.accessMode, 'read_only')
  assert.ok(vsCode.entries[0]?.view.notices.some((n) => n.includes('read_only')))
  // Endpoint masks both credentials and query string.
  assert.equal(vsCode.entries[0]?.view.endpoint, 'https://***@mcp.example.com/api?…')
  assert.ok(!vsCode.entries[0]?.view.endpoint.includes('secretpass'))
  assert.ok(!vsCode.entries[0]?.view.endpoint.includes('raw_query_secret'))

  // 2. Prototype-pollution keys are rejected.
  assert.equal(normalizeIntegrationId('__proto__'), '')
  assert.equal(normalizeIntegrationId('constructor'), '')
  assert.equal(normalizeIntegrationId('prototype'), '')
  assert.equal(isValidIntegrationId('constructor'), false)
  assert.equal(isValidIntegrationId('prototype'), false)

  const protoBatch = parseMcpJsonImport(
    {
      json: '{"mcpServers":{"__proto__":{"command":"npx"},"constructor":{"command":"npx"},"prototype":{"command":"npx"}}}',
    },
    [],
    'skip',
  )
  assert.equal(protoBatch.ok, true)
  assert.equal(protoBatch.valid, false)
  assert.equal(protoBatch.summary.invalid, 3)
  for (const entry of protoBatch.entries) {
    assert.equal(entry.view.action, 'error')
    assert.match(entry.view.error ?? '', /forbidden server ID/i)
  }

  // 3. Unsafe env/header keys and values, non-boolean enabled, and non-numeric timeout are rejected.
  const unsafeBatch = parseMcpJsonImport(
    {
      json: JSON.stringify({
        mcpServers: {
          'sa-env': { command: 'npx', env: { SA_TOKEN: '123' } },
          'bad-env-key': { command: 'npx', env: { 'BAD=KEY': '123' } },
          'crlf-header': {
            url: 'https://mcp.example.com/mcp',
            headers: { Authorization: 'Bearer abc\r\nX-Injected: 1' },
          },
          'bad-enabled': { command: 'npx', enabled: 'false' },
          'bad-timeout': { command: 'npx', timeout: '30s' },
        },
      }),
    },
    [],
    'skip',
  )
  assert.equal(unsafeBatch.ok, true)
  assert.equal(unsafeBatch.valid, false)
  assert.equal(unsafeBatch.summary.invalid, 5)
  assert.match(unsafeBatch.entries[0]?.view.error ?? '', /reserved env var prefix/i)
  assert.match(unsafeBatch.entries[1]?.view.error ?? '', /invalid env var name/i)
  assert.match(unsafeBatch.entries[2]?.view.error ?? '', /CR, LF, or NUL/i)
  assert.match(unsafeBatch.entries[3]?.view.error ?? '', /enabled must be a boolean/i)
  assert.match(
    unsafeBatch.entries[4]?.view.error ?? '',
    /timeout\/timeoutMs must be a finite number/i,
  )

  // 4. Payload caps: > 256 KiB JSON string and > MAX_MCP_IMPORT_SERVERS servers are rejected.
  const hugeJson = JSON.stringify({
    mcpServers: { huge: { command: 'npx', args: ['x'.repeat(MAX_MCP_IMPORT_JSON_BYTES + 1024)] } },
  })
  const overSize = parseMcpJsonImport({ json: hugeJson }, [], 'skip')
  assert.equal(overSize.ok, false)
  assert.match(overSize.error ?? '', /maximum size/i)

  const tooMany: Record<string, unknown> = {}
  for (let i = 0; i <= MAX_MCP_IMPORT_SERVERS; i++) {
    tooMany[`srv-${i}`] = { command: 'npx' }
  }
  const overCount = parseMcpJsonImport({ servers: tooMany }, [], 'skip')
  assert.equal(overCount.ok, false)
  assert.match(overCount.error ?? '', /Too many MCP servers/i)
})

test('mergePreservingSecrets guards transport switches and supports replaceSecrets', () => {
  const prevHttp = {
    id: 'srv',
    kind: 'mcp' as const,
    name: 'srv',
    enabled: true,
    settings: {
      transport: 'http',
      url: 'https://old.example.com/mcp',
      headers: { Authorization: 'Bearer old-secret' },
      accessMode: 'read_only',
    },
  }
  const nextStdio = {
    id: 'srv',
    kind: 'mcp' as const,
    name: 'srv',
    enabled: true,
    settings: {
      transport: 'stdio',
      command: 'npx',
      accessMode: 'read_only',
    },
  }
  const switched = mergePreservingSecrets(prevHttp, nextStdio)
  assert.equal(
    switched.settings.headers,
    undefined,
    'switching http -> stdio must not copy headers',
  )

  const nextHttpNoAuth = {
    id: 'srv',
    kind: 'mcp' as const,
    name: 'srv',
    enabled: true,
    settings: {
      transport: 'http',
      url: 'https://new.example.com/mcp',
      accessMode: 'read_only',
    },
  }
  const replaced = mergePreservingSecrets(prevHttp, nextHttpNoAuth, undefined, {
    replaceSecrets: true,
  })
  assert.equal(
    replaced.settings.headers,
    undefined,
    'replaceSecrets: true must not retain old headers on new endpoint',
  )
})

test('HTTP integrations/import-json enforces readonly_debug 403, GET 405, strict dryRun/selectedIds, overwrite secret clearing & transport switching, and batched hub.changed', async (t) => {
  const dir = tempDir('sa-mcp-import-sec-')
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
  const adminToken = served.hub.users.add('admin-user', { admin: true })
  const readonlyToken = served.hub.users.add('dbg-ro', { scope: 'readonly_debug' })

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

  // 1. readonly_debug receives HTTP 403.
  const roRes = await post(
    'integrations/import-json',
    { json: '{"a":{"command":"npx"}}', dryRun: true },
    readonlyToken,
  )
  assert.equal(roRes.status, 403)

  // 2. GET receives HTTP 405.
  const getRes = await fetch(`${baseUrl}/api/v1/integrations/import-json`, {
    method: 'GET',
    headers: { authorization: `Bearer ${adminToken}` },
  })
  assert.equal(getRes.status, 405)

  // 3. Non-boolean dryRun (e.g. "true") and non-array selectedIds return HTTP 400.
  const badDryRun = await post('integrations/import-json', {
    json: '{"a":{"command":"npx"}}',
    dryRun: 'true',
  })
  assert.equal(badDryRun.status, 400)
  assert.match(badDryRun.data.error ?? '', /dryRun must be a boolean/i)

  const badSelectedIds = await post('integrations/import-json', {
    json: '{"a":{"command":"npx"}}',
    dryRun: true,
    selectedIds: 'a',
  })
  assert.equal(badSelectedIds.status, 400)
  assert.match(badSelectedIds.data.error ?? '', /selectedIds must be an array/i)

  // 4. Batched hub.changed: importing 3 servers emits exactly ONE hub.changed event (not 2N=6).
  let integrationChangeEvents = 0
  const unsub = served.hub.apiDeps.subscribeChanges!((ev: { kind: string }) => {
    if (ev.kind === 'integrations') integrationChangeEvents++
  })
  t.after(() => unsub())

  const initialImport = await post('integrations/import-json', {
    json: JSON.stringify({
      servers: {
        'srv-http': {
          url: 'https://old.example.com/mcp',
          headers: { Authorization: 'Bearer old_secret_header_value' },
        },
        'srv-stdio': {
          command: 'npx',
          args: ['-y', 'old-pkg'],
          env: { API_KEY: 'old_env_secret_value' },
        },
        'srv-extra': {
          command: 'node',
          args: ['extra.js'],
        },
      },
    }),
    dryRun: false,
    conflictMode: 'skip',
  })
  assert.equal(initialImport.status, 200, JSON.stringify(initialImport.data))
  assert.equal(initialImport.data.summary.imported, 3)
  assert.equal(
    integrationChangeEvents,
    1,
    'bulk import of 3 servers must emit exactly 1 integrations hub.changed event',
  )

  // 5. Overwrite with new URL/command and transport switch clears old secrets completely.
  const yamlPath = join(dir, 'mcps.yaml')
  assert.ok(readFileSync(yamlPath, 'utf8').includes('old_secret_header_value'))
  assert.ok(readFileSync(yamlPath, 'utf8').includes('old_env_secret_value'))

  integrationChangeEvents = 0
  const overwriteRes = await post('integrations/import-json', {
    json: JSON.stringify({
      mcpServers: {
        // Same transport (http), new URL, NO headers -> old Authorization header MUST be cleared.
        'srv-http': {
          url: 'https://new-untrusted.example.com/mcp',
        },
        // Transport switch (stdio -> http) -> old env MUST NOT be copied onto http server.
        'srv-stdio': {
          url: 'https://switched.example.com/mcp',
        },
      },
    }),
    dryRun: false,
    conflictMode: 'overwrite',
  })
  assert.equal(overwriteRes.status, 200, JSON.stringify(overwriteRes.data))
  assert.equal(overwriteRes.data.summary.overwritten, 2)
  assert.equal(integrationChangeEvents, 1)

  const yamlAfter = readFileSync(yamlPath, 'utf8')
  assert.ok(
    !yamlAfter.includes('old_secret_header_value'),
    'overwrite must not retain old Authorization header on new URL',
  )
  assert.ok(
    !yamlAfter.includes('old_env_secret_value'),
    'transport switch overwrite must not retain old stdio env secret',
  )
  const switchedView = (overwriteRes.data.integrations as any[]).find((i) => i.id === 'srv-stdio')
  assert.equal(switchedView.settings.transport, 'http')
  assert.equal(switchedView.settings.env, undefined)
})

test('IntegrationRegistry.saveBatch leaves in-memory state unchanged when onChanged throws', async () => {
  const existing: IntegrationConfig = {
    id: 'existing-mcp',
    kind: 'mcp',
    name: 'Existing MCP',
    enabled: true,
    settings: {
      transport: 'http',
      url: 'https://existing.example.com/mcp',
      accessMode: 'read_only',
    },
  }

  let shouldFailPersist = true
  const persistedSnapshots: IntegrationConfig[][] = []
  const registry = new IntegrationRegistry({
    initial: [existing],
    publicUrl: 'http://127.0.0.1:0',
    onChanged: (next) => {
      if (shouldFailPersist) {
        throw new Error('EACCES: permission denied, open mcps.yaml')
      }
      persistedSnapshots.push(next)
    },
  })

  const ghostA: IntegrationConfig = {
    id: 'ghost-a',
    kind: 'mcp',
    name: 'Ghost A',
    enabled: true,
    settings: {
      transport: 'http',
      url: 'https://ghost-a.example.com/mcp',
      accessMode: 'read_only',
    },
  }
  const ghostB: IntegrationConfig = {
    id: 'ghost-b',
    kind: 'mcp',
    name: 'Ghost B',
    enabled: true,
    settings: {
      transport: 'http',
      url: 'https://ghost-b.example.com/mcp',
      accessMode: 'read_only',
    },
  }

  await assert.rejects(
    () => registry.saveBatch('admin', [ghostA, ghostB], { replaceSecrets: true }),
    /EACCES/,
  )

  // In-memory registry must remain untouched with no ghost servers leaked.
  assert.deepEqual(
    registry.list().map((i) => i.id),
    ['existing-mcp'],
  )

  // Subsequent unrelated save must not silently persist the failed ghost entries.
  shouldFailPersist = false
  const unrelated: IntegrationConfig = {
    id: 'legit-mcp',
    kind: 'mcp',
    name: 'Legit MCP',
    enabled: true,
    settings: {
      transport: 'http',
      url: 'https://legit.example.com/mcp',
      accessMode: 'read_only',
    },
  }
  await registry.save('admin', unrelated)
  assert.deepEqual(
    registry.list().map((i) => i.id),
    ['existing-mcp', 'legit-mcp'],
  )
  assert.equal(persistedSnapshots.length, 1)
  assert.deepEqual(
    persistedSnapshots[0].map((i) => i.id),
    ['existing-mcp', 'legit-mcp'],
  )
})

test('parseMcpJsonImport rejects oversized sourceKey on pre-parsed mcpServers/servers objects', () => {
  const longKey = 'a'.repeat(MAX_MCP_IMPORT_KEY_LEN + 1)
  const batch = parseMcpJsonImport(
    {
      mcpServers: {
        [longKey]: { url: 'https://example.com/mcp' },
      },
    },
    [],
    'skip',
  )
  assert.equal(batch.valid, false)
  assert.equal(batch.summary.invalid, 1)
  assert.match(batch.entries[0].view.error ?? '', /max length/i)
  assert.ok(batch.entries[0].view.sourceKey.length <= MAX_MCP_IMPORT_KEY_LEN + 1)
})
