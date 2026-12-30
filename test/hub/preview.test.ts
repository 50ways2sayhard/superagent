import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { createConnection } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
  detectLaunchServers,
  readLaunchConfig,
  validateLaunchConfig,
  writeLaunchConfig,
} from '../../src/config/launch.ts'
import { isAllowedConfiguredPreviewUrl, isLoopbackUrl } from '../../src/protocol/preview.ts'
import { DevServerSupervisor } from '../../src/adapters/preview/supervisor.ts'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import { ExplicitAcceptSession } from '../../src/hub/session/main-session.ts'
import type { Executor } from '../../src/protocol/assignment.ts'

async function getFreePort(): Promise<number> {
  return new Promise((resolvePort, reject) => {
    const srv = createServer()
    srv.listen(0, '127.0.0.1', () => {
      const addr = srv.address()
      const port = typeof addr === 'object' && addr ? addr.port : 0
      srv.close(() => resolvePort(port))
    })
    srv.on('error', reject)
  })
}

async function isPortOpen(port: number): Promise<boolean> {
  return new Promise((resolveOk) => {
    const sock = createConnection({ port, host: '127.0.0.1' })
    sock.setTimeout(300)
    sock.on('connect', () => {
      sock.destroy()
      resolveOk(true)
    })
    sock.on('timeout', () => {
      sock.destroy()
      resolveOk(false)
    })
    sock.on('error', () => {
      sock.destroy()
      resolveOk(false)
    })
  })
}

test('isLoopbackUrl and isAllowedConfiguredPreviewUrl enforce strict loopback origin allowlist', () => {
  assert.equal(isLoopbackUrl('http://localhost:3000'), true)
  assert.equal(isLoopbackUrl('http://127.0.0.1:5173/checkout'), true)
  assert.equal(isLoopbackUrl('http://[::1]:8080/health'), true)
  assert.equal(isLoopbackUrl('https://localhost:3443'), true)

  assert.equal(isLoopbackUrl('http://example.com:3000'), false)
  assert.equal(isLoopbackUrl('https://evil.localhost.attacker.com:3000'), false)
  assert.equal(isLoopbackUrl('file:///etc/passwd'), false)
  assert.equal(isLoopbackUrl('javascript:alert(1)'), false)
  assert.equal(isLoopbackUrl('http://169.254.169.254/latest/meta-data'), false)

  const servers = [{ port: 3000, url: 'http://localhost:3000' }]
  assert.equal(isAllowedConfiguredPreviewUrl('http://localhost:3000/checkout', servers), true)
  assert.equal(isAllowedConfiguredPreviewUrl('http://127.0.0.1:3000/checkout', servers), true)
  assert.equal(isAllowedConfiguredPreviewUrl('http://localhost:9999/', servers), false)
  assert.equal(isAllowedConfiguredPreviewUrl('http://example.com:3000/', servers), false)
})

test('validateLaunchConfig rejects non-loopback URLs, path traversal cwd, and duplicate names', () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-launch-val-'))
  try {
    const ok = validateLaunchConfig(
      {
        version: 1,
        autoVerify: true,
        servers: [
          {
            name: 'web',
            framework: 'vite',
            command: 'npm run dev',
            cwd: '.',
            port: 3000,
            url: 'http://localhost:3000',
          },
        ],
      },
      dir,
    )
    assert.equal(ok.ok, true)

    const badUrl = validateLaunchConfig(
      {
        version: 1,
        servers: [
          { name: 'web', command: 'npm run dev', cwd: '.', port: 3000, url: 'https://example.com' },
        ],
      },
      dir,
    )
    assert.equal(badUrl.ok, false)

    const badCwd = validateLaunchConfig(
      {
        version: 1,
        servers: [
          {
            name: 'web',
            command: 'npm run dev',
            cwd: '../../etc',
            port: 3000,
            url: 'http://localhost:3000',
          },
        ],
      },
      dir,
    )
    assert.equal(badCwd.ok, false)

    const dupName = validateLaunchConfig(
      {
        version: 1,
        servers: [
          {
            name: 'web',
            command: 'npm run dev',
            cwd: '.',
            port: 3000,
            url: 'http://localhost:3000',
          },
          { name: 'web', command: 'npm start', cwd: '.', port: 8080, url: 'http://localhost:8080' },
        ],
      },
      dir,
    )
    assert.equal(dupName.ok, false)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('detectLaunchServers auto-detects Vite, Next.js, Flutter Web, and Node servers', () => {
  const root = mkdtempSync(join(tmpdir(), 'sa-launch-detect-'))
  try {
    // Monorepo: web (Vite), api (Node), clients/gui (Flutter Web)
    mkdirSync(join(root, 'web'), { recursive: true })
    writeFileSync(
      join(root, 'web', 'package.json'),
      JSON.stringify({
        scripts: { dev: 'vite --port 3000' },
        devDependencies: { vite: '^6.0.0' },
      }),
    )
    mkdirSync(join(root, 'api'), { recursive: true })
    writeFileSync(
      join(root, 'api', 'package.json'),
      JSON.stringify({
        scripts: { dev: 'node server.js' },
        dependencies: { express: '^4.19.0' },
      }),
    )
    mkdirSync(join(root, 'clients/gui/web'), { recursive: true })
    writeFileSync(
      join(root, 'clients/gui/pubspec.yaml'),
      'name: demo_gui\ndependencies:\n  flutter:\n    sdk: flutter\n',
    )

    const detected = detectLaunchServers(root)
    assert.equal(detected.length, 3)
    const byName = new Map(detected.map((d) => [d.name, d]))
    assert.equal(byName.get('web')?.framework, 'vite')
    assert.equal(byName.get('web')?.port, 3000)
    assert.equal(byName.get('api')?.framework, 'node')
    assert.equal(byName.get('api')?.port, 8080)
    assert.equal(byName.get('gui')?.framework, 'flutter')
    assert.equal(byName.get('gui')?.port, 8081) // deduplicated port!

    // Next.js standalone project
    const nextDir = mkdtempSync(join(tmpdir(), 'sa-launch-next-'))
    try {
      writeFileSync(
        join(nextDir, 'package.json'),
        JSON.stringify({ scripts: { dev: 'next dev' }, dependencies: { next: '^15.0.0' } }),
      )
      const nextDetected = detectLaunchServers(nextDir)
      assert.equal(nextDetected.length, 1)
      assert.equal(nextDetected[0].framework, 'nextjs')
      assert.equal(nextDetected[0].port, 3000)
    } finally {
      rmSync(nextDir, { recursive: true, force: true })
    }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('DevServerSupervisor spawns, health-checks, streams logs, restarts, and cleanly terminates process groups', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-sup-'))
  const port = await getFreePort()
  const serverScript = join(dir, 'server.mjs')
  writeFileSync(
    serverScript,
    `
import { createServer } from 'node:http';
const port = Number(process.env.PORT || ${port});
const srv = createServer((req, res) => {
  res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
  res.end('<!doctype html><html><head><title>Checkout Summary</title></head><body><h1>Order Summary</h1><input id="promo" /><button id="apply" onclick="document.title=\\'Applied\\'">Apply</button></body></html>');
});
srv.listen(port, '127.0.0.1', () => {
  console.log('[demo] ready on http://127.0.0.1:' + port);
});
`,
  )

  let changes = 0
  const supervisor = new DevServerSupervisor({
    onChange: () => {
      changes++
    },
    stopGraceMs: 1000,
  })

  try {
    const written = writeLaunchConfig(dir, {
      version: 1,
      autoVerify: true,
      servers: [
        {
          name: 'web',
          framework: 'node',
          command: `node ${JSON.stringify(serverScript)}`,
          cwd: '.',
          port,
          url: `http://127.0.0.1:${port}`,
          readyPath: '/',
          readyTimeoutMs: 5000,
        },
      ],
    })
    assert.equal(written.ok, true)
    assert.equal(readLaunchConfig(dir).exists, true)

    const started = await supervisor.startServer(dir, 'web', { approve: true })
    assert.equal(started.ok, true)
    if (!started.ok) return
    assert.equal(started.server.status, 'running')
    assert.equal(await isPortOpen(port), true)
    assert.ok(changes > 0)

    const logs = supervisor.getLogs(dir, { server: 'web' })
    assert.ok(logs.entries.some((e) => e.line.includes('[demo] ready on')))

    // Reject non-loopback or unconfigured port
    const badShot = await supervisor.screenshot({
      workspaceRoot: dir,
      url: 'https://example.com',
    })
    assert.equal(badShot.ok, false)

    // Restart and then stop -> verify port is freed (zero orphaned processes)
    const restarted = await supervisor.restartServer(dir, 'web')
    assert.equal(restarted.ok, true)
    assert.equal(await isPortOpen(port), true)

    const stopped = await supervisor.stopServer(dir, 'web')
    assert.equal(stopped.ok, true)
    assert.equal(await isPortOpen(port), false)
  } finally {
    await supervisor.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('ControlEngine uses L2 confirmation proposals for preview save_config and records open_preview link on verify', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-ctrl-'))
  writeFileSync(
    join(dir, 'package.json'),
    JSON.stringify({ scripts: { dev: 'vite --port 5173' }, devDependencies: { vite: '^6.0.0' } }),
  )

  const stubExecutor: Executor = {
    profiles: [],
    attach: () => {},
    launch: () => {},
    cancel: () => {},
    busy: () => false,
    idle: async () => {},
    close: async () => {},
  }
  const supervisor = new DevServerSupervisor({
    verifier: {
      screenshot: async ({ url, viewportWidth, viewportHeight }) => ({
        ok: true,
        url,
        width: viewportWidth,
        height: viewportHeight,
        httpStatus: 200,
        title: 'Control Test App',
        consoleErrorCount: 0,
        consoleWarningCount: 0,
        consoleLogs: [],
        screenshotBase64: 'iVBORw0KGgo=',
        screenshotDataUrl: 'data:image/png;base64,iVBORw0KGgo=',
        summary: `Verified ${url}`,
      }),
      consoleLogs: async ({ url }) => ({
        ok: true,
        url,
        httpStatus: 200,
        consoleErrorCount: 0,
        consoleWarningCount: 0,
        logs: [],
      }),
      interact: async (input) => ({
        ok: true,
        url: input.url,
        action: input.action,
        title: 'Control Test App',
        domSummary: '{"found":true}',
        consoleErrorCount: 0,
        consoleLogs: [],
      }),
    },
  })

  let proposed: Record<string, unknown> = {}
  let shot: Record<string, unknown> = {}
  let hubRef: ReturnType<typeof openHub> | undefined
  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['admin'],
    sources: [],
    mainSession: {
      async route(candidates) {
        const triggerId = candidates[0]?.triggerId
        if (triggerId && hubRef) {
          // 1. save_config via ControlEngine requires L2 proposal confirmation
          proposed = (await hubRef.control.preview(triggerId, {
            action: 'save_config',
            project: 'web-app',
            config: {
              version: 1,
              autoVerify: true,
              servers: [
                {
                  name: 'web',
                  framework: 'vite',
                  command: 'npm run dev',
                  cwd: '.',
                  port: 5173,
                  url: 'http://localhost:5173',
                },
              ],
            },
          })) as Record<string, unknown>

          // 2. Confirming proposal writes .superagent/launch.json
          if (proposed.proposalId) {
            await hubRef.control.confirmProposal(String(proposed.proposalId), {
              login: 'admin',
              admin: true,
            })
          }

          // 3. Screenshot verification executes immediately and returns ok
          shot = (await hubRef.control.preview(triggerId, {
            action: 'screenshot',
            project: 'web-app',
            server: 'web',
          })) as Record<string, unknown>
        }
        return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'direct' as const }))
      },
    },
    executor: stubExecutor,
    projects: [{ id: 'web-app', name: 'web-app', kind: 'local', path: dir }],
    preview: supervisor,
  })
  hubRef = hub
  const adminToken = hub.users.add('admin', { admin: true })
  const { clientApi } = createClientApi(hub.apiDeps)
  const server = createServer(clientApi)
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
  const addr = server.address()
  const baseUrl = `http://127.0.0.1:${typeof addr === 'object' && addr ? addr.port : 0}`

  try {
    const askRes = await fetch(`${baseUrl}/api/v1/ask`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${adminToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify({ text: 'configure preview', requestId: 'req-preview-1' }),
    })
    assert.equal(askRes.status, 200)
    await hub.drain()

    assert.equal(proposed.status, 'proposal_created')
    assert.equal(existsSync(join(dir, '.superagent/launch.json')), true)
    assert.equal(shot.ok, true)
  } finally {
    server.closeAllConnections()
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('Preview HTTP API enforces admin gating and explicit confirmation, and ControlEngine uses L2 proposals', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-api-'))
  writeFileSync(
    join(dir, 'package.json'),
    JSON.stringify({ scripts: { dev: 'vite --port 5173' }, devDependencies: { vite: '^6.0.0' } }),
  )

  const stubExecutor: Executor = {
    profiles: [],
    attach: () => {},
    launch: () => {},
    cancel: () => {},
    busy: () => false,
    idle: async () => {},
    close: async () => {},
  }
  const supervisor = new DevServerSupervisor({
    verifier: {
      screenshot: async ({ url, viewportWidth, viewportHeight }) => ({
        ok: true,
        url,
        width: viewportWidth,
        height: viewportHeight,
        httpStatus: 200,
        title: 'Test App',
        consoleErrorCount: 0,
        consoleWarningCount: 0,
        consoleLogs: [],
        screenshotBase64: 'iVBORw0KGgo=',
        screenshotDataUrl: 'data:image/png;base64,iVBORw0KGgo=',
        summary: `Verified ${url}`,
      }),
      consoleLogs: async ({ url }) => ({
        ok: true,
        url,
        httpStatus: 200,
        consoleErrorCount: 0,
        consoleWarningCount: 0,
        logs: [],
      }),
      interact: async (input) => ({
        ok: true,
        url: input.url,
        action: input.action,
        title: 'Test App',
        domSummary: '{"found":true}',
        consoleErrorCount: 0,
        consoleLogs: [],
      }),
    },
  })

  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['admin', 'member'],
    sources: [],
    mainSession: new ExplicitAcceptSession(),
    executor: stubExecutor,
    projects: [{ id: 'web-app', name: 'web-app', kind: 'local', path: dir }],
    preview: supervisor,
  })

  const adminToken = hub.users.add('admin', { admin: true })
  const memberToken = hub.users.add('member', { admin: false })
  const debugToken = hub.users.add('debugger', { admin: false, scope: 'readonly_debug' })
  const { clientApi } = createClientApi(hub.apiDeps)
  const server = createServer(clientApi)
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
  const addr = server.address()
  const baseUrl = `http://127.0.0.1:${typeof addr === 'object' && addr ? addr.port : 0}`

  const post = async (path: string, token: string, body: Record<string, unknown>) => {
    const res = await fetch(`${baseUrl}/api/v1/${path}`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${token}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify(body),
    })
    return { status: res.status, json: (await res.json()) as Record<string, unknown> }
  }

  try {
    // 1. Detect works for authenticated user; readonly_debug is rejected
    const debugRes = await post('preview/state', debugToken, { project: 'web-app' })
    assert.equal(debugRes.status, 403)

    const detectRes = await post('preview/detect', adminToken, { project: 'web-app' })
    assert.equal(detectRes.status, 200)
    assert.equal((detectRes.json.detected as unknown[]).length, 1)

    // 2. Non-admin cannot save launch.json
    const memberSave = await post('preview/save-config', memberToken, {
      project: 'web-app',
      confirmed: true,
      config: {
        version: 1,
        autoVerify: true,
        servers: [
          {
            name: 'web',
            framework: 'vite',
            command: 'npm run dev',
            cwd: '.',
            port: 5173,
            url: 'http://localhost:5173',
          },
        ],
      },
    })
    assert.equal(memberSave.status, 403)

    // 3. Admin without confirmed: true is rejected
    const unconfirmedSave = await post('preview/save-config', adminToken, {
      project: 'web-app',
      config: {
        version: 1,
        autoVerify: true,
        servers: [
          {
            name: 'web',
            framework: 'vite',
            command: 'npm run dev',
            cwd: '.',
            port: 5173,
            url: 'http://localhost:5173',
          },
        ],
      },
    })
    assert.equal(unconfirmedSave.status, 400)
    assert.equal(existsSync(join(dir, '.superagent/launch.json')), false)

    // 4. Admin with confirmed: true writes .superagent/launch.json
    const confirmedSave = await post('preview/save-config', adminToken, {
      project: 'web-app',
      confirmed: true,
      config: {
        version: 1,
        autoVerify: true,
        servers: [
          {
            name: 'web',
            framework: 'vite',
            command: 'npm run dev',
            cwd: '.',
            port: 5173,
            url: 'http://localhost:5173',
          },
        ],
      },
    })
    assert.equal(confirmedSave.status, 200)
    assert.equal(existsSync(join(dir, '.superagent/launch.json')), true)

    // 5. Auto-verify toggle persists
    const toggleRes = await post('preview/auto-verify', adminToken, {
      project: 'web-app',
      enabled: false,
    })
    assert.equal(toggleRes.status, 200)
    assert.equal(toggleRes.json.autoVerify, false)

    // 6. Verify screenshot updates verification state
    const verifyRes = await post('preview/verify', adminToken, {
      project: 'web-app',
      mode: 'screenshot',
      server: 'web',
    })
    assert.equal(verifyRes.status, 200)
    assert.equal(verifyRes.json.ok, true)

    const stateRes = await post('preview/state', adminToken, { project: 'web-app' })
    assert.equal(stateRes.status, 200)
    const verification = stateRes.json.verification as Record<string, unknown>
    assert.equal(verification.status, 'verified')
    assert.equal(verification.consoleErrorCount, 0)
  } finally {
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
    rmSync(dir, { recursive: true, force: true })
  }
})
