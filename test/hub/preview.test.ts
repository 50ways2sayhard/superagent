import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  symlinkSync,
  utimesSync,
  writeFileSync,
} from 'node:fs'
import { readdir, readFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { createConnection } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
  detectLaunchServers,
  readLaunchConfig,
  validateLaunchConfig,
  validateReadyPath,
  writeLaunchConfig,
} from '../../src/config/launch.ts'
import { isAllowedConfiguredPreviewUrl, isLoopbackUrl } from '../../src/protocol/preview.ts'
import { DevServerSupervisor, probeHttpReady } from '../../src/adapters/preview/supervisor.ts'
import {
  createChromePreviewVerifier,
  findChromeBinary,
} from '../../src/adapters/preview/verifier.ts'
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

test('validateLaunchConfig rejects non-loopback URLs, path traversal cwd, and duplicate names', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-launch-val-'))
  try {
    const ok = await validateLaunchConfig(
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

    const badUrl = await validateLaunchConfig(
      {
        version: 1,
        servers: [
          { name: 'web', command: 'npm run dev', cwd: '.', port: 3000, url: 'https://example.com' },
        ],
      },
      dir,
    )
    assert.equal(badUrl.ok, false)

    const badCwd = await validateLaunchConfig(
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

    const dupName = await validateLaunchConfig(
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

test('validateLaunchConfig rejects non-path readyPath values and accepts valid relative paths', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-launch-ready-'))
  try {
    const makeConfig = (readyPath?: unknown) => ({
      version: 1,
      autoVerify: false,
      servers: [
        {
          name: 'web',
          framework: 'node',
          command: 'npm run dev',
          cwd: '.',
          port: 3000,
          url: 'http://localhost:3000',
          ...(readyPath !== undefined ? { readyPath } : {}),
        },
      ],
    })

    const rejectedStrings = [
      '//127.0.0.2/health',
      '/\\127.0.0.2/health',
      '\\\\127.0.0.2/health',
      '\\example.invalid',
      '  //127.0.0.2/health  ',
      '///127.0.0.2/health',
      '//@127.0.0.2/health',
      'http://evil.com/health',
      'https://localhost:3000/health',
      'HTTP://127.0.0.2/health',
      'javascript:alert(1)',
      'file:///etc/passwd',
      '  http://evil.com/health  ',
      '/health\r\nX-Injected: 1',
      '/health\x00',
      '\n/health',
    ]
    for (const readyPath of rejectedStrings) {
      const res = await validateLaunchConfig(makeConfig(readyPath), dir)
      assert.equal(res.ok, false, `expected readyPath ${JSON.stringify(readyPath)} to be rejected`)
    }

    const rejectedNonStrings: unknown[] = [123, null, true, ['/health'], { path: '/health' }]
    for (const readyPath of rejectedNonStrings) {
      const res = await validateLaunchConfig(makeConfig(readyPath), dir)
      assert.equal(
        res.ok,
        false,
        `expected non-string readyPath ${JSON.stringify(readyPath)} to be rejected`,
      )
    }

    // Pure URL/validation checks for 127.0.0.2 without binding a socket on 127.0.0.2
    assert.equal(validateReadyPath('/', 'http://127.0.0.2:3000').ok, false)
    assert.equal(validateReadyPath('//127.0.0.2/health', 'http://127.0.0.1:3000').ok, false)
    assert.equal(validateReadyPath('/\\127.0.0.2/health', 'http://127.0.0.1:3000').ok, false)
    assert.equal(validateReadyPath('http://127.0.0.2/health', 'http://127.0.0.1:3000').ok, false)

    const accepted: Array<[string | undefined, string]> = [
      [undefined, '/'],
      ['/', '/'],
      ['/health', '/health'],
      ['health', '/health'],
      ['  /health  ', '/health'],
      ['/api/ready?check=1', '/api/ready?check=1'],
      ['/app#section', '/app#section'],
    ]
    for (const [input, expected] of accepted) {
      const res = await validateLaunchConfig(makeConfig(input), dir)
      assert.equal(res.ok, true, `expected readyPath ${JSON.stringify(input)} to be accepted`)
      if (res.ok) {
        assert.equal(res.config.servers[0]?.readyPath, expected)
      }
    }
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('probeHttpReady, startServer, and preview/save-config never probe non-loopback or cross-origin hosts', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-ssrf-'))
  let otherOriginHits = 0
  let devHits = 0

  const listenOnLoopback = (srv: ReturnType<typeof createServer>) =>
    new Promise<number>((resolvePort, reject) => {
      const onError = (err: Error) => reject(err)
      srv.once('error', onError)
      srv.listen(0, '127.0.0.1', () => {
        srv.off('error', onError)
        const addr = srv.address()
        resolvePort(typeof addr === 'object' && addr ? addr.port : 0)
      })
    })

  const otherOriginServer = createServer((_req, res) => {
    otherOriginHits++
    res.writeHead(200)
    res.end('other')
  })
  const devServer = createServer((_req, res) => {
    devHits++
    res.writeHead(200)
    res.end('dev')
  })

  const otherPort = await listenOnLoopback(otherOriginServer)
  const devPort = await listenOnLoopback(devServer)

  const stubExecutor: Executor = {
    profiles: [],
    attach: () => {},
    launch: () => {},
    cancel: () => {},
    busy: () => false,
    idle: async () => {},
    close: async () => {},
  }
  const supervisor = new DevServerSupervisor({ stopGraceMs: 1000 })
  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['admin'],
    sources: [],
    mainSession: new ExplicitAcceptSession(),
    executor: stubExecutor,
    projects: [{ id: 'demo', name: 'demo', kind: 'local', path: dir }],
    preview: supervisor,
  })
  const adminToken = hub.users.add('admin', { admin: true })
  const { clientApi } = createClientApi(hub.apiDeps)
  const apiServer = createServer(clientApi)
  const apiPort = await listenOnLoopback(apiServer)

  try {
    // 1. Direct probeHttpReady checks: never send fetch to different-origin or non-loopback hosts
    assert.equal(
      await probeHttpReady(`http://127.0.0.1:${devPort}`, `//127.0.0.1:${otherPort}/ssrf`, devPort),
      false,
    )
    assert.equal(
      await probeHttpReady(
        `http://127.0.0.1:${devPort}`,
        `/\\127.0.0.1:${otherPort}/ssrf`,
        devPort,
      ),
      false,
    )
    assert.equal(
      await probeHttpReady(
        `http://127.0.0.1:${devPort}`,
        `http://127.0.0.1:${otherPort}/ssrf`,
        devPort,
      ),
      false,
    )

    // Origin mismatch between localhost and 127.0.0.1 (even on the same port)
    assert.equal(
      await probeHttpReady(`http://localhost:${devPort}`, `//127.0.0.1:${devPort}/health`, devPort),
      false,
    )
    assert.equal(
      await probeHttpReady(
        `http://localhost:${devPort}`,
        `http://127.0.0.1:${devPort}/health`,
        devPort,
      ),
      false,
    )
    assert.equal(
      await probeHttpReady(`http://127.0.0.1:${devPort}`, `//localhost:${devPort}/health`, devPort),
      false,
    )

    // Defense-in-depth rejection of //, \, and ASCII control chars even on same host/port
    assert.equal(
      await probeHttpReady(`http://127.0.0.1:${devPort}`, `//127.0.0.1:${devPort}/health`, devPort),
      false,
    )
    assert.equal(
      await probeHttpReady(`http://127.0.0.1:${devPort}`, '/health\\sub', devPort),
      false,
    )
    assert.equal(
      await probeHttpReady(`http://127.0.0.1:${devPort}`, '/health\r\nX-Injected: 1', devPort),
      false,
    )
    assert.equal(await probeHttpReady(`http://127.0.0.1:${devPort}`, '/health\x00', devPort), false)

    // Pure URL/validation rejection for non-loopback 127.0.0.2 (no bind required)
    assert.equal(
      await probeHttpReady(`http://localhost:${devPort}`, '//127.0.0.2:9/ssrf', devPort),
      false,
    )
    assert.equal(
      await probeHttpReady(`http://localhost:${devPort}`, '/\\127.0.0.2:9/ssrf', devPort),
      false,
    )
    assert.equal(
      await probeHttpReady(`http://localhost:${devPort}`, 'http://127.0.0.2:9/ssrf', devPort),
      false,
    )
    assert.equal(await probeHttpReady('http://127.0.0.2:9', '/', devPort), false)

    assert.equal(otherOriginHits, 0)
    assert.equal(devHits, 0)

    // Valid same-origin path succeeds against the configured loopback dev server
    assert.equal(await probeHttpReady(`http://127.0.0.1:${devPort}`, '/health', devPort), true)
    assert.equal(devHits, 1)

    // 2. HTTP API preview/save-config rejects protocol-relative readyPath with 400
    const saveRes = await fetch(`http://127.0.0.1:${apiPort}/api/v1/preview/save-config`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${adminToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        project: 'demo',
        confirmed: true,
        config: {
          version: 1,
          autoVerify: false,
          servers: [
            {
              name: 'web',
              framework: 'node',
              command: 'node -e "setTimeout(()=>{}, 5000)"',
              cwd: '.',
              port: devPort,
              url: `http://localhost:${devPort}`,
              readyPath: `//127.0.0.1:${otherPort}/ssrf-canary`,
              readyTimeoutMs: 4000,
            },
          ],
        },
      }),
    })
    assert.equal(saveRes.status, 400)
    assert.equal(otherOriginHits, 0)

    // 3. Hand-edited launch.json with malicious readyPath is rejected by startServer without probing
    mkdirSync(join(dir, '.superagent'), { recursive: true })
    writeFileSync(
      join(dir, '.superagent', 'launch.json'),
      JSON.stringify({
        version: 1,
        autoVerify: false,
        servers: [
          {
            name: 'web',
            framework: 'node',
            command: 'node -e "setTimeout(()=>{}, 5000)"',
            cwd: '.',
            port: devPort,
            url: `http://localhost:${devPort}`,
            readyPath: `//127.0.0.1:${otherPort}/ssrf-canary`,
            readyTimeoutMs: 2000,
          },
        ],
      }),
      'utf8',
    )
    const startRes = await supervisor.startServer(dir, 'web', { approve: true })
    assert.equal(startRes.ok, false)
    assert.equal(otherOriginHits, 0)
  } finally {
    otherOriginServer.closeAllConnections()
    devServer.closeAllConnections()
    apiServer.closeAllConnections()
    await Promise.all([
      new Promise<void>((r) => otherOriginServer.close(() => r())),
      new Promise<void>((r) => devServer.close(() => r())),
      new Promise<void>((r) => apiServer.close(() => r())),
    ])
    await supervisor.close()
    await hub.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('detectLaunchServers auto-detects Vite, Next.js, Flutter Web, and Node servers', async () => {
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

    const detected = await detectLaunchServers(root)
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
      const nextDetected = await detectLaunchServers(nextDir)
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
    const written = await writeLaunchConfig(dir, {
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
    assert.equal((await readLaunchConfig(dir)).exists, true)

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

test('WebSocket preview/logs/subscribe pushes live preview.log events and respects unsubscribe + auth', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-ws-'))
  const port = await getFreePort()
  const serverScript = join(dir, 'server.mjs')
  writeFileSync(
    serverScript,
    `
import { createServer } from 'node:http';
const port = Number(process.env.PORT || ${port});
const srv = createServer((req, res) => {
  res.writeHead(200, { 'content-type': 'text/plain' });
  res.end('ok');
});
srv.listen(port, '127.0.0.1', () => {
  console.log('ws-log-stdout-line');
  console.error('ws-log-stderr-line');
});
`,
  )

  const stubExecutor: Executor = {
    profiles: [],
    attach: () => {},
    launch: async () => {},
    cancel: () => {},
    busy: () => false,
    idle: async () => {},
    close: async () => {},
  }
  const supervisor = new DevServerSupervisor({ stopGraceMs: 1000 })
  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['admin'],
    sources: [],
    executor: stubExecutor,
    mainSession: new ExplicitAcceptSession(),
    projects: [{ id: 'ws-app', name: 'ws-app', kind: 'local', path: dir }],
    preview: supervisor,
  })
  const adminToken = hub.users.add('admin', { admin: true })
  const debugToken = hub.users.add('debugger', { admin: false, scope: 'readonly_debug' })
  const api = createClientApi(hub.apiDeps)
  const server = createServer((req, res) => {
    void api.clientApi(req, res)
  })
  server.on('upgrade', (req, socket, head) => {
    if (req.url?.startsWith('/api/v1/ws')) {
      api.clientWs(req, socket, head)
    } else {
      socket.end('HTTP/1.1 404 Not Found\r\n\r\n')
    }
  })
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
  const addr = server.address()
  const wsPort = typeof addr === 'object' && addr ? addr.port : 0

  const receivedDirect: string[] = []
  const unsubDirect = supervisor.subscribeLogs(dir, (entry) => {
    receivedDirect.push(`${entry.stream}:${entry.line}`)
  })

  const openWs = (token: string) =>
    new Promise<WebSocket>((resolveWs, rejectWs) => {
      const ws = new WebSocket(
        `ws://127.0.0.1:${wsPort}/api/v1/ws?token=${encodeURIComponent(token)}`,
      )
      ws.addEventListener('open', () => resolveWs(ws), { once: true })
      ws.addEventListener('error', (err) => rejectWs(err), { once: true })
    })

  let adminWs: WebSocket | undefined
  let debugWs: WebSocket | undefined
  try {
    await writeLaunchConfig(dir, {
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

    // readonly_debug token cannot subscribe to preview logs
    debugWs = await openWs(debugToken)
    const debugReply = await new Promise<Record<string, unknown>>((resolveMsg) => {
      debugWs!.addEventListener(
        'message',
        (ev) => resolveMsg(JSON.parse(String(ev.data)) as Record<string, unknown>),
        { once: true },
      )
      debugWs!.send(
        JSON.stringify({ id: 'dbg-1', op: 'preview/logs/subscribe', body: { project: 'ws-app' } }),
      )
    })
    assert.equal(debugReply.ok, false)
    assert.equal(debugReply.status, 403)

    // Admin subscribes and receives live preview.log events
    adminWs = await openWs(adminToken)
    const wsEvents: Array<{
      event?: string
      id?: string
      ok?: boolean
      entry?: { server: string; stream: string; line: string; seq: number }
    }> = []
    adminWs.addEventListener('message', (ev) => {
      wsEvents.push(JSON.parse(String(ev.data)))
    })

    adminWs.send(
      JSON.stringify({
        id: 'sub-1',
        op: 'preview/logs/subscribe',
        body: { project: 'ws-app' },
      }),
    )
    await new Promise<void>((resolveSub) => {
      const check = () => {
        if (wsEvents.some((e) => e.id === 'sub-1')) return resolveSub()
        setTimeout(check, 10)
      }
      check()
    })
    assert.equal(wsEvents.find((e) => e.id === 'sub-1')?.ok, true)

    const started = await supervisor.startServer(dir, 'web', { approve: true })
    assert.equal(started.ok, true)

    await new Promise<void>((resolveLogs) => {
      const deadline = Date.now() + 3000
      const check = () => {
        const lines = wsEvents
          .filter((e) => e.event === 'preview.log')
          .map((e) => `${e.entry?.stream}:${e.entry?.line}`)
        if (
          lines.some((l) => l.includes('stdout:ws-log-stdout-line')) &&
          lines.some((l) => l.includes('stderr:ws-log-stderr-line'))
        ) {
          return resolveLogs()
        }
        if (Date.now() > deadline) return resolveLogs()
        setTimeout(check, 20)
      }
      check()
    })

    const pushedLines = wsEvents
      .filter((e) => e.event === 'preview.log')
      .map((e) => `${e.entry?.stream}:${e.entry?.line}`)
    assert.ok(pushedLines.some((l) => l.includes('stdout:ws-log-stdout-line')))
    assert.ok(pushedLines.some((l) => l.includes('stderr:ws-log-stderr-line')))
    assert.ok(receivedDirect.some((l) => l.includes('stdout:ws-log-stdout-line')))

    // Unsubscribe stops further pushes
    adminWs.send(JSON.stringify({ id: 'unsub-1', op: 'preview/logs/unsubscribe', body: {} }))
    await new Promise<void>((resolveUnsub) => {
      const check = () => {
        if (wsEvents.some((e) => e.id === 'unsub-1')) return resolveUnsub()
        setTimeout(check, 10)
      }
      check()
    })
    assert.equal(wsEvents.find((e) => e.id === 'unsub-1')?.ok, true)
    const countBeforeStop = wsEvents.filter((e) => e.event === 'preview.log').length
    unsubDirect()
    await supervisor.stopServer(dir, 'web')
    await new Promise((r) => setTimeout(r, 80))
    const countAfterStop = wsEvents.filter((e) => e.event === 'preview.log').length
    assert.equal(countAfterStop, countBeforeStop)
  } finally {
    unsubDirect()
    adminWs?.close()
    debugWs?.close()
    await supervisor.close()
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('WebSocket preview/logs/subscribe does not leak subscribers on disconnect or concurrent unsubscribe during path resolution', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-ws-race-'))
  const stubExecutor: Executor = {
    profiles: [],
    attach: () => {},
    launch: () => {},
    cancel: () => {},
    busy: () => false,
    idle: async () => {},
    close: async () => {},
  }
  const supervisor = new DevServerSupervisor()
  let activeSubscribers = 0
  let totalSubscribeCalls = 0
  const origSubscribeLogs = supervisor.subscribeLogs.bind(supervisor)
  supervisor.subscribeLogs = (workspaceRoot, fn) => {
    totalSubscribeCalls++
    activeSubscribers++
    const unsub = origSubscribeLogs(workspaceRoot, fn)
    let released = false
    return () => {
      if (released) return
      released = true
      activeSubscribers--
      unsub()
    }
  }

  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['admin'],
    sources: [],
    executor: stubExecutor,
    mainSession: new ExplicitAcceptSession(),
    projects: [{ id: 'ws-race', name: 'ws-race', kind: 'local', path: dir }],
    preview: supervisor,
  })
  const adminToken = hub.users.add('admin', { admin: true })
  const api = createClientApi(hub.apiDeps)
  const server = createServer((req, res) => {
    void api.clientApi(req, res)
  })
  server.on('upgrade', (req, socket, head) => {
    if (req.url?.startsWith('/api/v1/ws')) {
      api.clientWs(req, socket, head)
    } else {
      socket.end('HTTP/1.1 404 Not Found\r\n\r\n')
    }
  })
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
  const addr = server.address()
  const wsPort = typeof addr === 'object' && addr ? addr.port : 0

  const openWs = (token: string) =>
    new Promise<WebSocket>((resolveWs, rejectWs) => {
      const ws = new WebSocket(
        `ws://127.0.0.1:${wsPort}/api/v1/ws?token=${encodeURIComponent(token)}`,
      )
      ws.addEventListener('open', () => resolveWs(ws), { once: true })
      ws.addEventListener('error', (err) => rejectWs(err), { once: true })
    })

  let ws1: WebSocket | undefined
  let ws2: WebSocket | undefined
  try {
    // Case 1: Disconnect immediately after sending subscribe (while realpath is in flight).
    ws1 = await openWs(adminToken)
    ws1.send(
      JSON.stringify({
        id: 'race-close-1',
        op: 'preview/logs/subscribe',
        body: { project: 'ws-race' },
      }),
    )
    ws1.close()
    await new Promise((r) => setTimeout(r, 120))
    assert.equal(activeSubscribers, 0)

    // Case 2: Unsubscribe sent immediately after subscribe in the same tick.
    ws2 = await openWs(adminToken)
    const replies: Array<{ id?: string; ok?: boolean; data?: Record<string, unknown> }> = []
    ws2.addEventListener('message', (ev) => {
      replies.push(JSON.parse(String(ev.data)))
    })
    ws2.send(
      JSON.stringify({
        id: 'race-sub-1',
        op: 'preview/logs/subscribe',
        body: { project: 'ws-race' },
      }),
    )
    ws2.send(
      JSON.stringify({
        id: 'race-unsub-1',
        op: 'preview/logs/unsubscribe',
        body: {},
      }),
    )
    await new Promise<void>((resolveDone) => {
      const deadline = Date.now() + 2000
      const check = () => {
        if (
          replies.some((r) => r.id === 'race-sub-1') &&
          replies.some((r) => r.id === 'race-unsub-1')
        ) {
          return resolveDone()
        }
        if (Date.now() > deadline) return resolveDone()
        setTimeout(check, 10)
      }
      check()
    })
    assert.equal(activeSubscribers, 0)
    const subReply = replies.find((r) => r.id === 'race-sub-1')
    assert.equal(subReply?.ok, true)
    assert.equal(subReply?.data?.subscribed, false)
    assert.equal(totalSubscribeCalls, 0)
  } finally {
    ws1?.close()
    ws2?.close()
    await supervisor.close()
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('WebSocket preview/logs/unsubscribe with stale token does not cancel a newer subscription', async () => {
  const dirA = mkdtempSync(join(tmpdir(), 'sa-preview-ws-tok-a-'))
  const dirB = mkdtempSync(join(tmpdir(), 'sa-preview-ws-tok-b-'))
  const stubExecutor: Executor = {
    profiles: [],
    attach: () => {},
    launch: () => {},
    cancel: () => {},
    busy: () => false,
    idle: async () => {},
    close: async () => {},
  }
  const supervisor = new DevServerSupervisor()
  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['admin'],
    sources: [],
    executor: stubExecutor,
    mainSession: new ExplicitAcceptSession(),
    projects: [
      { id: 'proj-a', name: 'proj-a', kind: 'local', path: dirA },
      { id: 'proj-b', name: 'proj-b', kind: 'local', path: dirB },
    ],
    preview: supervisor,
  })
  const adminToken = hub.users.add('admin', { admin: true })
  const api = createClientApi(hub.apiDeps)
  const server = createServer((req, res) => {
    void api.clientApi(req, res)
  })
  server.on('upgrade', (req, socket, head) => {
    if (req.url?.startsWith('/api/v1/ws')) {
      api.clientWs(req, socket, head)
    } else {
      socket.end('HTTP/1.1 404 Not Found\r\n\r\n')
    }
  })
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
  const addr = server.address()
  const wsPort = typeof addr === 'object' && addr ? addr.port : 0

  let ws: WebSocket | undefined
  try {
    ws = await new Promise<WebSocket>((resolveWs, rejectWs) => {
      const sock = new WebSocket(
        `ws://127.0.0.1:${wsPort}/api/v1/ws?token=${encodeURIComponent(adminToken)}`,
      )
      sock.addEventListener('open', () => resolveWs(sock), { once: true })
      sock.addEventListener('error', (err) => rejectWs(err), { once: true })
    })

    const messages: Array<{
      id?: string
      ok?: boolean
      event?: string
      workspaceRoot?: string
      data?: Record<string, unknown>
      entry?: { line: string }
    }> = []
    ws.addEventListener('message', (ev) => {
      messages.push(JSON.parse(String(ev.data)))
    })

    const waitReply = (id: string) =>
      new Promise<{
        id?: string
        ok?: boolean
        data?: Record<string, unknown>
      }>((resolve) => {
        const deadline = Date.now() + 2000
        const check = () => {
          const found = messages.find((m) => m.id === id)
          if (found || Date.now() > deadline) return resolve(found ?? {})
          setTimeout(check, 10)
        }
        check()
      })

    // Tab A subscribes with tok-a, then Tab B subscribes with tok-b.
    ws.send(
      JSON.stringify({
        id: 'sub-a',
        op: 'preview/logs/subscribe',
        body: { project: 'proj-a', token: 'tok-a' },
      }),
    )
    const subAReply = await waitReply('sub-a')
    assert.equal(subAReply.ok, true)
    assert.equal(subAReply.data?.subscribed, true)

    ws.send(
      JSON.stringify({
        id: 'sub-b',
        op: 'preview/logs/subscribe',
        body: { project: 'proj-b', token: 'tok-b' },
      }),
    )
    const subBReply = await waitReply('sub-b')
    assert.equal(subBReply.ok, true)
    assert.equal(subBReply.data?.subscribed, true)

    // Stale unsubscribe from Tab A (tok-a) must NOT cancel Tab B's active subscription.
    ws.send(
      JSON.stringify({
        id: 'unsub-stale-a',
        op: 'preview/logs/unsubscribe',
        body: { token: 'tok-a' },
      }),
    )
    const staleReply = await waitReply('unsub-stale-a')
    assert.equal(staleReply.ok, true)
    assert.equal(staleReply.data?.unsubscribed, false)

    // A failed subscribe (e.g. unknown project) must NOT overwrite previewSubToken
    // or interrupt the existing active subscription for tok-b.
    ws.send(
      JSON.stringify({
        id: 'sub-bad',
        op: 'preview/logs/subscribe',
        body: { project: 'nonexistent-proj', token: 'tok-bad' },
      }),
    )
    const badReply = await waitReply('sub-bad')
    assert.equal(badReply.ok, false)

    // Start a server in proj-b and confirm live preview.log events still arrive.
    const freePort = await new Promise<number>((resolvePort, rejectPort) => {
      const probe = createServer()
      probe.listen(0, '127.0.0.1', () => {
        const a = probe.address()
        const p = typeof a === 'object' && a ? a.port : 0
        probe.close((err) => (err ? rejectPort(err) : resolvePort(p)))
      })
    })
    await supervisor.saveConfig(dirB, {
      version: 1,
      autoVerify: true,
      servers: [
        {
          name: 'web-b',
          framework: 'node',
          command: `${JSON.stringify(process.execPath)} -e ${JSON.stringify(`const http=require('http');const s=http.createServer((q,r)=>{r.end('ok')});s.listen(${freePort},'127.0.0.1',()=>{console.log('tab-b-still-alive');});`)}`,
          cwd: '.',
          port: freePort,
          url: `http://127.0.0.1:${freePort}`,
          readyPath: '/',
          readyTimeoutMs: 5000,
        },
      ],
    })
    await supervisor.startServer(dirB, 'web-b', { approve: true })

    await new Promise<void>((resolveLog) => {
      const deadline = Date.now() + 2000
      const check = () => {
        if (
          messages.some(
            (m) => m.event === 'preview.log' && m.entry?.line.includes('tab-b-still-alive'),
          ) ||
          Date.now() > deadline
        ) {
          return resolveLog()
        }
        setTimeout(check, 20)
      }
      check()
    })
    assert.ok(
      messages.some(
        (m) => m.event === 'preview.log' && m.entry?.line.includes('tab-b-still-alive'),
      ),
    )

    // Matching unsubscribe with tok-b DOES unsubscribe and stops further pushes.
    ws.send(
      JSON.stringify({
        id: 'unsub-b',
        op: 'preview/logs/unsubscribe',
        body: { token: 'tok-b' },
      }),
    )
    const unsubBReply = await waitReply('unsub-b')
    assert.equal(unsubBReply.ok, true)
    assert.equal(unsubBReply.data?.unsubscribed, true)

    const logCountBeforeStop = messages.filter((m) => m.event === 'preview.log').length
    await supervisor.stopServer(dirB, 'web-b')
    await new Promise((r) => setTimeout(r, 80))
    assert.equal(messages.filter((m) => m.event === 'preview.log').length, logCountBeforeStop)
  } finally {
    ws?.close()
    await supervisor.close()
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
    rmSync(dirA, { recursive: true, force: true })
    rmSync(dirB, { recursive: true, force: true })
  }
})

test('DevServerSupervisor caches launch config & detection, deduplicates in-flight scans, and invalidates on write/detect', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-cache-'))
  let clock = 10_000
  const supervisor = new DevServerSupervisor({ now: () => clock })

  try {
    mkdirSync(join(dir, 'web'), { recursive: true })
    writeFileSync(
      join(dir, 'web', 'package.json'),
      JSON.stringify({
        scripts: { dev: 'vite --port 5173' },
        devDependencies: { vite: '^6.0.0' },
      }),
    )

    // 1. Concurrent getSnapshot calls share a single in-flight detection promise.
    const [concurrent1, concurrent2] = await Promise.all([
      supervisor.getSnapshot(dir),
      supervisor.getSnapshot(dir),
    ])
    assert.equal(concurrent1.hasLaunchConfig, false)
    assert.equal(concurrent1.detected.length, 1)
    assert.equal(concurrent1.detected[0].name, 'web')
    assert.equal(concurrent1.detected, concurrent2.detected)

    // 2. Within 5s TTL, adding a new project directory does not re-scan disk.
    mkdirSync(join(dir, 'api'), { recursive: true })
    writeFileSync(
      join(dir, 'api', 'package.json'),
      JSON.stringify({
        scripts: { dev: 'node index.js' },
        dependencies: { express: '^4.19.0' },
      }),
    )
    clock += 2000
    const cachedSnap = await supervisor.getSnapshot(dir)
    assert.equal(cachedSnap.detected, concurrent1.detected)
    assert.equal(cachedSnap.detected.length, 1)

    // 3. Forced detectServers immediately scans disk and updates the cache.
    const refreshed = await supervisor.detectServers(dir)
    assert.equal(refreshed.length, 2)
    assert.deepEqual(
      refreshed.map((d) => d.name),
      ['web', 'api'],
    )
    clock += 1000
    const postDetectSnap = await supervisor.getSnapshot(dir)
    assert.equal(postDetectSnap.detected, refreshed)

    // 4. After 5s TTL expiry, getSnapshot re-scans and picks up new directories.
    mkdirSync(join(dir, 'clients/gui/web'), { recursive: true })
    writeFileSync(
      join(dir, 'clients/gui/pubspec.yaml'),
      'name: demo_gui\ndependencies:\n  flutter:\n    sdk: flutter\n',
    )
    clock += 5000
    const expiredSnap = await supervisor.getSnapshot(dir)
    assert.equal(expiredSnap.detected.length, 3)

    // 5. saveConfig immediately invalidates cache and reflects saved launch.json.
    const savedSnap = await supervisor.saveConfig(dir, {
      version: 1,
      autoVerify: true,
      servers: [
        {
          name: 'web',
          framework: 'vite',
          command: 'npm run dev',
          cwd: 'web',
          port: 5173,
          url: 'http://localhost:5173',
        },
      ],
    })
    assert.equal(savedSnap.hasLaunchConfig, true)
    assert.equal(savedSnap.autoVerify, true)
    assert.equal(savedSnap.servers.length, 1)
    assert.equal(savedSnap.detected.length, 0)

    // 6. setAutoVerify immediately invalidates cache without waiting for TTL.
    const toggledSnap = await supervisor.setAutoVerify(dir, false)
    assert.equal(toggledSnap.autoVerify, false)

    // 7. External edit to launch.json invalidates stat-validated cache automatically.
    writeFileSync(
      join(dir, '.superagent', 'launch.json'),
      `${JSON.stringify(
        {
          version: 1,
          autoVerify: true,
          servers: [
            {
              name: 'web',
              framework: 'vite',
              command: 'npm run dev',
              cwd: 'web',
              port: 5173,
              url: 'http://localhost:5173',
            },
            {
              name: 'api',
              framework: 'node',
              command: 'npm run dev',
              cwd: 'api',
              port: 8080,
              url: 'http://localhost:8080',
            },
          ],
        },
        null,
        2,
      )}\n`,
      'utf8',
    )
    const externalEditSnap = await supervisor.getSnapshot(dir)
    assert.equal(externalEditSnap.autoVerify, true)
    assert.equal(externalEditSnap.servers.length, 2)

    // 8. Same-tick equal-length atomic replacement (identical size & mtime, different ino/ctime) invalidates cache.
    const configPath = join(dir, '.superagent', 'launch.json')
    const baseConfig = (port: number) =>
      `${JSON.stringify(
        {
          version: 1,
          autoVerify: true,
          servers: [
            {
              name: 'web',
              framework: 'vite',
              command: 'npm run dev',
              cwd: 'web',
              port,
              url: `http://localhost:${port}`,
            },
          ],
        },
        null,
        2,
      )}\n`

    writeFileSync(configPath, baseConfig(5173), 'utf8')
    const beforeAtomic = await supervisor.getSnapshot(dir)
    assert.equal(beforeAtomic.servers[0]?.port, 5173)
    const origStat = statSync(configPath)

    const tmpConfigPath = join(dir, '.superagent', 'launch.json.tmp')
    writeFileSync(tmpConfigPath, baseConfig(5174), 'utf8')
    // Preserve identical mtime & atime and exact byte length to ensure ino/ctimeNs invalidation works.
    utimesSync(tmpConfigPath, origStat.atime, origStat.mtime)
    assert.equal(statSync(tmpConfigPath).size, origStat.size)
    renameSync(tmpConfigPath, configPath)

    const afterAtomic = await supervisor.getSnapshot(dir)
    assert.equal(afterAtomic.servers[0]?.port, 5174)

    // 9. Concurrent getSnapshot + saveConfig must never let a stale read repopulate configCache.
    await Promise.all([
      supervisor.getSnapshot(dir),
      supervisor.saveConfig(dir, {
        version: 1,
        autoVerify: true,
        servers: [
          {
            name: 'web',
            framework: 'vite',
            command: 'npm run dev',
            cwd: 'web',
            port: 5175,
            url: 'http://localhost:5175',
          },
        ],
      }),
      supervisor.getSnapshot(dir),
    ])
    const postConcurrentSnap = await supervisor.getSnapshot(dir)
    assert.equal(postConcurrentSnap.servers[0]?.port, 5175)

    // 10. Transient parse/read errors must NOT be cached.
    writeFileSync(configPath, '{ "version": 1, "servers": [', 'utf8')
    const partialSnap = await supervisor.getSnapshot(dir)
    assert.equal(partialSnap.hasLaunchConfig, true)
    assert.equal(partialSnap.servers.length, 0)

    writeFileSync(configPath, baseConfig(5176), 'utf8')
    const recoveredParseSnap = await supervisor.getSnapshot(dir)
    assert.equal(recoveredParseSnap.hasLaunchConfig, true)
    assert.equal(recoveredParseSnap.servers[0]?.port, 5176)

    if (process.platform !== 'win32' && process.getuid?.() !== 0) {
      chmodSync(configPath, 0o000)
      try {
        const eaccesSnap = await supervisor.getSnapshot(dir)
        assert.equal(eaccesSnap.hasLaunchConfig, true)
        assert.equal(eaccesSnap.servers.length, 0)
      } finally {
        chmodSync(configPath, 0o644)
      }
      // Restoring permissions without changing mtime or size must still recover immediately.
      const recoveredPermSnap = await supervisor.getSnapshot(dir)
      assert.equal(recoveredPermSnap.hasLaunchConfig, true)
      assert.equal(recoveredPermSnap.servers[0]?.port, 5176)
    }
  } finally {
    await supervisor.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('preview subsystem uses zero synchronous node:fs imports or calls during getSnapshot and withChromeCdp cleanup', async () => {
  const previewFiles = [
    'src/config/launch.ts',
    'src/adapters/preview/supervisor.ts',
    'src/adapters/preview/verifier.ts',
    'src/api/routes/preview.ts',
  ]
  for (const relPath of previewFiles) {
    const content = await readFile(join(process.cwd(), relPath), 'utf8')
    assert.equal(
      /from\s+['"](?:node:)?fs['"]/.test(content),
      false,
      `${relPath} must not import synchronous node:fs`,
    )
    assert.equal(
      /\b(?:existsSync|readFileSync|writeFileSync|mkdirSync|mkdtempSync|rmSync|statSync|realpathSync)\b/.test(
        content,
      ),
      false,
      `${relPath} must not call synchronous fs helpers`,
    )
  }

  // Exercise getSnapshot and withChromeCdp temp-dir creation + async finally cleanup.
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-async-fs-'))
  const supervisor = new DevServerSupervisor()
  try {
    const snap = await supervisor.getSnapshot(dir)
    assert.equal(snap.hasLaunchConfig, false)
    assert.deepEqual(snap.detected, [])

    await findChromeBinary()
    const beforeTmpDirs = new Set(
      (await readdir(tmpdir())).filter((name) => name.startsWith('superagent-preview-cdp-')),
    )
    const verifier = createChromePreviewVerifier({ chromeBin: process.execPath })
    const res = await verifier.consoleLogs({ url: 'http://127.0.0.1:1' })
    assert.equal(res.ok, false)
    assert.ok(res.error)
    const leakedTmpDirs = (await readdir(tmpdir())).filter(
      (name) => name.startsWith('superagent-preview-cdp-') && !beforeTmpDirs.has(name),
    )
    assert.deepEqual(leakedTmpDirs, [], 'withChromeCdp must clean up superagent-preview-cdp-* dirs')
  } finally {
    await supervisor.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('DevServerSupervisor decouples stdout/stderr log bursts from onChange broadcasts while buffering up to MAX_LOG_ENTRIES_PER_WORKSPACE', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-log-burst-'))
  const port = await getFreePort()
  const serverScript = join(dir, 'noisy-server.mjs')
  writeFileSync(
    serverScript,
    `
import { createServer } from 'node:http';
const port = Number(process.env.PORT || ${port});
const srv = createServer((req, res) => {
  if (req.url === '/burst') {
    let i = 0;
    const emitNext = () => {
      for (let j = 0; j < 20 && i < 600; j++, i++) {
        if (i % 10 === 0) {
          process.stderr.write('burst-err-' + i + '\\n');
        } else {
          process.stdout.write('burst-out-' + i + '\\n');
        }
      }
      if (i < 600) {
        setTimeout(emitNext, 1);
      } else {
        res.writeHead(200, { 'content-type': 'text/plain' });
        res.end('burst-complete');
      }
    };
    emitNext();
    return;
  }
  res.writeHead(200, { 'content-type': 'text/plain' });
  res.end('ok');
});
srv.listen(port, '127.0.0.1', () => {
  console.log('noisy-server-ready');
});
`,
  )

  let onChangeCount = 0
  const supervisor = new DevServerSupervisor({
    onChange: () => {
      onChangeCount++
    },
    stopGraceMs: 1000,
  })

  try {
    await writeLaunchConfig(dir, {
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

    const started = await supervisor.startServer(dir, 'web', { approve: true })
    assert.equal(started.ok, true)
    // Only structural lifecycle transitions (starting + running), never log-driven duplicates.
    assert.equal(onChangeCount, 2)

    onChangeCount = 0
    const burstRes = await fetch(`http://127.0.0.1:${port}/burst`)
    assert.equal(burstRes.status, 200)
    assert.equal(await burstRes.text(), 'burst-complete')

    // Wait until all 600 lines have been buffered in the supervisor.
    const deadline = Date.now() + 3000
    while (Date.now() < deadline) {
      const current = supervisor.getLogs(dir, { server: 'web', limit: 1000 })
      if (current.entries.some((e) => e.line === 'burst-out-599')) break
      await new Promise((r) => setTimeout(r, 20))
    }

    // Regression assertion: reverting this.#onChange?.(ws.root) into #appendLog fails here.
    assert.equal(onChangeCount, 0)

    const allLogs = supervisor.getLogs(dir, { server: 'web', limit: 1000 })
    assert.ok(allLogs.entries.length >= 600)
    assert.ok(allLogs.entries.length <= 1000)
    assert.ok(allLogs.entries.some((e) => e.stream === 'stdout' && e.line === 'burst-out-599'))
    assert.ok(allLogs.entries.some((e) => e.stream === 'stderr' && e.line === 'burst-err-590'))

    // Incremental afterSeq + limit contract remains intact.
    const firstSeq = allLogs.entries[0]!.seq
    const afterRes = supervisor.getLogs(dir, { server: 'web', afterSeq: firstSeq, limit: 10 })
    assert.equal(afterRes.entries.length, 10)
    assert.ok(afterRes.entries.every((e) => e.seq > firstSeq))
  } finally {
    await supervisor.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('DevServerSupervisor emits immediate structural onChange notifications without log-plus-state double fires', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-lifecycle-'))
  const port = await getFreePort()
  const serverScript = join(dir, 'lifecycle-server.mjs')
  writeFileSync(
    serverScript,
    `
import { createServer } from 'node:http';
const port = Number(process.env.PORT || ${port});
const srv = createServer((req, res) => {
  if (req.url === '/exit') {
    res.writeHead(200);
    res.end('bye');
    setTimeout(() => process.exit(0), 20);
    return;
  }
  res.writeHead(200, { 'content-type': 'text/plain' });
  res.end('ok');
});
srv.listen(port, '127.0.0.1');
`,
  )

  let onChangeCount = 0
  const supervisor = new DevServerSupervisor({
    onChange: () => {
      onChangeCount++
    },
    stopGraceMs: 1000,
    verifier: {
      screenshot: async ({ url, viewportWidth, viewportHeight }) => ({
        ok: true,
        url,
        width: viewportWidth,
        height: viewportHeight,
        httpStatus: 200,
        title: 'Lifecycle App',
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
        title: 'Lifecycle App',
        domSummary: '{"found":true}',
        consoleErrorCount: 0,
        consoleLogs: [],
      }),
    },
  })

  try {
    // 1. saveConfig emits exactly 1 onChange (no log + emitChange double fire)
    onChangeCount = 0
    await supervisor.saveConfig(
      dir,
      {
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
      },
      { approveCommands: true },
    )
    assert.equal(onChangeCount, 1)

    // 2. setAutoVerify emits exactly 1 onChange
    onChangeCount = 0
    await supervisor.setAutoVerify(dir, false)
    assert.equal(onChangeCount, 1)

    // 3. startServer emits exactly 2 onChange (starting + running)
    onChangeCount = 0
    const started = await supervisor.startServer(dir, 'web', { approve: true })
    assert.equal(started.ok, true)
    assert.equal(onChangeCount, 2)

    // 4. screenshot emits exactly 2 onChange (verifying + verified)
    onChangeCount = 0
    const shot = await supervisor.screenshot({ workspaceRoot: dir, server: 'web' })
    assert.equal(shot.ok, true)
    assert.equal(onChangeCount, 2)

    // 5. consoleLogs emits exactly 1 onChange
    onChangeCount = 0
    const cl = await supervisor.consoleLogs({ workspaceRoot: dir, server: 'web' })
    assert.equal(cl.ok, true)
    assert.equal(onChangeCount, 1)

    // 6. interact emits exactly 1 onChange
    onChangeCount = 0
    const inter = await supervisor.interact({
      workspaceRoot: dir,
      url: `http://127.0.0.1:${port}`,
      action: 'click',
      selector: '#btn',
    })
    assert.equal(inter.ok, true)
    assert.equal(onChangeCount, 1)

    // 7. stopServer emits immediate onChange without log-driven double fires
    onChangeCount = 0
    const stopped = await supervisor.stopServer(dir, 'web')
    assert.equal(stopped.ok, true)
    assert.ok(onChangeCount >= 1 && onChangeCount <= 2)

    // 8. Spontaneous process exit emits exactly 1 onChange
    const restarted = await supervisor.startServer(dir, 'web', { approve: true })
    assert.equal(restarted.ok, true)
    onChangeCount = 0
    await fetch(`http://127.0.0.1:${port}/exit`)
    const deadline = Date.now() + 3000
    while (Date.now() < deadline && onChangeCount === 0) {
      await new Promise((r) => setTimeout(r, 20))
    }
    assert.equal(onChangeCount, 1)
  } finally {
    await supervisor.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('launch config helpers and preview API enforce realpath confinement and reject symlinks', async () => {
  const baseDir = mkdtempSync(join(tmpdir(), 'sa-launch-symlink-'))
  const wsA = join(baseDir, 'ws-a')
  const wsB = join(baseDir, 'ws-b')
  const wsC = join(baseDir, 'ws-c')
  const outsideDir = join(baseDir, 'outside')
  const canaryPath = join(outsideDir, 'canary.json')
  const canaryOriginal = '{"canary":"original"}\n'

  mkdirSync(join(wsA, '.superagent'), { recursive: true })
  mkdirSync(wsB, { recursive: true })
  mkdirSync(wsC, { recursive: true })
  mkdirSync(outsideDir, { recursive: true })
  writeFileSync(canaryPath, canaryOriginal, 'utf8')

  // Path A: symlinked .superagent/launch.json -> outside canary file
  symlinkSync(canaryPath, join(wsA, '.superagent', 'launch.json'))

  // Path A2: symlinked .superagent directory -> outsideDir
  symlinkSync(outsideDir, join(wsC, '.superagent'))

  // Path B: symlinked subdirectory -> outsideDir, plus valid subdir, internal symlink, and broken symlink
  mkdirSync(join(wsB, 'apps', 'web'), { recursive: true })
  symlinkSync(outsideDir, join(wsB, 'escape-cwd'))
  symlinkSync(join(wsB, 'apps', 'web'), join(wsB, 'internal-link'))
  symlinkSync(join(outsideDir, 'missing-target'), join(wsB, 'broken-link'))

  const makeCfg = (cwd: string, command = 'npm run dev', port = 5173) => ({
    version: 1 as const,
    autoVerify: true,
    servers: [
      {
        name: 'web',
        framework: 'node' as const,
        command,
        cwd,
        port,
        url: `http://127.0.0.1:${port}`,
      },
    ],
  })

  const stubExecutor: Executor = {
    profiles: [],
    attach: () => {},
    launch: () => {},
    cancel: () => {},
    busy: () => false,
    idle: async () => {},
    close: async () => {},
  }
  const supervisor = new DevServerSupervisor({ stopGraceMs: 500 })
  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['admin'],
    sources: [],
    mainSession: new ExplicitAcceptSession(),
    executor: stubExecutor,
    projects: [
      { id: 'ws-a', name: 'ws-a', kind: 'local', path: wsA },
      { id: 'ws-b', name: 'ws-b', kind: 'local', path: wsB },
      { id: 'ws-c', name: 'ws-c', kind: 'local', path: wsC },
    ],
    preview: supervisor,
  })
  const adminToken = hub.users.add('admin', { admin: true })
  const { clientApi } = createClientApi(hub.apiDeps)
  const server = createServer(clientApi)
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
  const addr = server.address()
  const baseUrl = `http://127.0.0.1:${typeof addr === 'object' && addr ? addr.port : 0}`

  const post = async (path: string, body: Record<string, unknown>) => {
    const res = await fetch(`${baseUrl}/api/v1/${path}`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${adminToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify(body),
    })
    return { status: res.status, json: (await res.json()) as Record<string, unknown> }
  }

  try {
    // 1. Direct helper checks: validateLaunchConfig rejects escaping & broken symlinks, allows real & internal
    const escapeVal = await validateLaunchConfig(makeCfg('escape-cwd'), wsB)
    assert.equal(escapeVal.ok, false)

    const nestedEscapeVal = await validateLaunchConfig(makeCfg('escape-cwd/sub/not-created'), wsB)
    assert.equal(nestedEscapeVal.ok, false)

    const brokenVal = await validateLaunchConfig(makeCfg('broken-link'), wsB)
    assert.equal(brokenVal.ok, false)

    const validSubdir = await validateLaunchConfig(makeCfg('apps/web'), wsB)
    assert.equal(validSubdir.ok, true)

    const validFutureSubdir = await validateLaunchConfig(makeCfg('apps/future-service'), wsB)
    assert.equal(validFutureSubdir.ok, true)

    const validInternalLink = await validateLaunchConfig(makeCfg('internal-link'), wsB)
    assert.equal(validInternalLink.ok, true)

    // 2. Direct helper checks: readLaunchConfig & writeLaunchConfig reject symlinked launch.json and .superagent
    const readSymlinkFile = await readLaunchConfig(wsA)
    assert.equal(readSymlinkFile.exists, true)
    assert.ok('error' in readSymlinkFile && readSymlinkFile.error.includes('symbolic link'))

    const writeSymlinkFile = await writeLaunchConfig(wsA, makeCfg('.'))
    assert.equal(writeSymlinkFile.ok, false)
    assert.equal(readFileSync(canaryPath, 'utf8'), canaryOriginal)

    const readSymlinkDir = await readLaunchConfig(wsC)
    assert.equal(readSymlinkDir.exists, true)
    assert.ok('error' in readSymlinkDir && readSymlinkDir.error.includes('symbolic link'))

    const writeSymlinkDir = await writeLaunchConfig(wsC, makeCfg('.'))
    assert.equal(writeSymlinkDir.ok, false)
    assert.equal(existsSync(join(outsideDir, 'launch.json')), false)

    // 3. HTTP API Path A: symlinked .superagent/launch.json -> canary untouched, HTTP 400
    const apiSaveSymlinkFile = await post('preview/save-config', {
      project: 'ws-a',
      confirmed: true,
      config: makeCfg('.'),
    })
    assert.equal(apiSaveSymlinkFile.status, 400)
    assert.equal(readFileSync(canaryPath, 'utf8'), canaryOriginal)

    // 4. HTTP API Path A2: symlinked .superagent dir -> HTTP 400, nothing written outside
    const apiSaveSymlinkDir = await post('preview/save-config', {
      project: 'ws-c',
      confirmed: true,
      config: makeCfg('.'),
    })
    assert.equal(apiSaveSymlinkDir.status, 400)
    assert.equal(existsSync(join(outsideDir, 'launch.json')), false)

    // 5. HTTP API Path B: symlinked cwd -> save-config rejected with HTTP 400
    const apiSaveEscapeCwd = await post('preview/save-config', {
      project: 'ws-b',
      confirmed: true,
      config: makeCfg('escape-cwd'),
    })
    assert.equal(apiSaveEscapeCwd.status, 400)

    // 6. HTTP API Path B (untrusted repo with launch.json already on disk): start rejected with HTTP 400 and no process spawned
    const markerFile = join(outsideDir, 'pwned.txt')
    const port = await getFreePort()
    mkdirSync(join(wsB, '.superagent'), { recursive: true })
    writeFileSync(
      join(wsB, '.superagent', 'launch.json'),
      JSON.stringify(
        makeCfg(
          'escape-cwd',
          `${JSON.stringify(process.execPath)} -e ${JSON.stringify(`require('node:fs').writeFileSync(${JSON.stringify(markerFile)}, process.cwd())`)}`,
          port,
        ),
        null,
        2,
      ),
      'utf8',
    )
    const apiStartEscapeCwd = await post('preview/start', {
      project: 'ws-b',
      server: 'web',
      confirmed: true,
    })
    assert.equal(apiStartEscapeCwd.status, 400)
    assert.equal(existsSync(markerFile), false)

    // 7. TOCTOU protection in DevServerSupervisor.startServer: swap valid subdir for symlink after config is cached
    const toctouDir = join(wsB, 'toctou-sub')
    mkdirSync(toctouDir, { recursive: true })
    const savedValid = await writeLaunchConfig(
      wsB,
      makeCfg(
        'toctou-sub',
        `${JSON.stringify(process.execPath)} -e ${JSON.stringify(`require('node:fs').writeFileSync(${JSON.stringify(markerFile)}, process.cwd())`)}`,
        port,
      ),
    )
    assert.equal(savedValid.ok, true)
    // Populate configCache while toctou-sub is a real directory
    const cachedSnap = await supervisor.getSnapshot(wsB)
    assert.equal(cachedSnap.servers.length, 1)
    // Swap toctou-sub with a symlink pointing outside workspaceRoot
    rmSync(toctouDir, { recursive: true, force: true })
    symlinkSync(outsideDir, toctouDir)
    const toctouStart = await supervisor.startServer(wsB, 'web', { approve: true })
    assert.equal(toctouStart.ok, false)
    if (!toctouStart.ok) {
      assert.equal(toctouStart.status, 400)
      assert.equal(toctouStart.code, 'INVALID_CWD')
    }
    assert.equal(existsSync(markerFile), false)

    // 8. restartServer aligns INVALID_LAUNCH_CONFIG (400) vs NO_LAUNCH_CONFIG (404) with startServer
    const restartSymlink = await supervisor.restartServer(wsA, 'web', { approve: true })
    assert.equal(restartSymlink.ok, false)
    if (!restartSymlink.ok) {
      assert.equal(restartSymlink.status, 400)
      assert.equal(restartSymlink.code, 'INVALID_LAUNCH_CONFIG')
    }
    const emptyWs = join(baseDir, 'ws-empty')
    mkdirSync(emptyWs, { recursive: true })
    const restartMissing = await supervisor.restartServer(emptyWs, 'web', { approve: true })
    assert.equal(restartMissing.ok, false)
    if (!restartMissing.ok) {
      assert.equal(restartMissing.status, 404)
      assert.equal(restartMissing.code, 'NO_LAUNCH_CONFIG')
    }
  } finally {
    await supervisor.close()
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
    rmSync(baseDir, { recursive: true, force: true })
  }
})

test('commandSignature includes canonicalized env and port, and preview/restart enforces confirmation without stopping running servers', async () => {
  const dir1 = mkdtempSync(join(tmpdir(), 'sa-preview-env-sig-'))
  const dir2 = mkdtempSync(join(tmpdir(), 'sa-preview-restart-auth-'))
  const port1 = await getFreePort()
  const port1Alt = await getFreePort()
  const port2 = await getFreePort()

  const writeDemoServer = (dir: string, port: number, markerEnv: string) => {
    const scriptPath = join(dir, 'server.mjs')
    writeFileSync(
      scriptPath,
      `
import { createServer } from 'node:http';
const port = Number(process.env.PORT || ${port});
const srv = createServer((req, res) => {
  res.writeHead(200, { 'content-type': 'text/plain' });
  res.end('ok:' + (process.env.${markerEnv} || 'none'));
});
srv.listen(port, '127.0.0.1', () => {
  console.log('${markerEnv}=' + (process.env.${markerEnv} || 'none'));
});
`,
    )
    return scriptPath
  }

  const script1 = writeDemoServer(dir1, port1, 'SA_TEST_OVERRIDE')
  const script2 = writeDemoServer(dir2, port2, 'SA_RESTART_MARKER')

  const stubExecutor: Executor = {
    profiles: [],
    attach: () => {},
    launch: () => {},
    cancel: () => {},
    busy: () => false,
    idle: async () => {},
    close: async () => {},
  }
  const supervisor = new DevServerSupervisor({ stopGraceMs: 1000 })
  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['admin'],
    sources: [],
    mainSession: new ExplicitAcceptSession(),
    executor: stubExecutor,
    projects: [
      { id: 'ws1', name: 'ws1', kind: 'local', path: dir1 },
      { id: 'ws2', name: 'ws2', kind: 'local', path: dir2 },
    ],
    preview: supervisor,
  })
  const adminToken = hub.users.add('admin', { admin: true })
  const { clientApi } = createClientApi(hub.apiDeps)
  const server = createServer(clientApi)
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
  const addr = server.address()
  const baseUrl = `http://127.0.0.1:${typeof addr === 'object' && addr ? addr.port : 0}`

  const post = async (path: string, body: Record<string, unknown>) => {
    const res = await fetch(`${baseUrl}/api/v1/${path}`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${adminToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify(body),
    })
    return { status: res.status, json: (await res.json()) as Record<string, unknown> }
  }

  const writeLaunch = (
    dir: string,
    name: string,
    scriptPath: string,
    port: number,
    env?: Record<string, string>,
  ) => {
    mkdirSync(join(dir, '.superagent'), { recursive: true })
    writeFileSync(
      join(dir, '.superagent', 'launch.json'),
      JSON.stringify(
        {
          version: 1,
          autoVerify: false,
          servers: [
            {
              name,
              framework: 'node',
              command: `node ${JSON.stringify(scriptPath)}`,
              cwd: '.',
              port,
              url: `http://127.0.0.1:${port}`,
              ...(env !== undefined ? { env } : {}),
              readyPath: '/',
              readyTimeoutMs: 5000,
            },
          ],
        },
        null,
        2,
      ),
    )
  }

  try {
    // Path A: approve initial server without env, then inject env into launch.json
    writeLaunch(dir1, 'web', script1, port1)
    const initialStart = await post('preview/start', {
      project: 'ws1',
      server: 'web',
      confirmed: true,
    })
    assert.equal(initialStart.status, 200)
    const initialStop = await post('preview/stop', { project: 'ws1', server: 'web' })
    assert.equal(initialStop.status, 200)

    // Empty env: {} must match omitted env (no spurious re-confirmation)
    writeLaunch(dir1, 'web', script1, port1, {})
    assert.equal(await supervisor.isServerCommandApproved(dir1, 'web'), true)

    // Changing port (injected as env.PORT on spawn) must invalidate prior approval
    writeLaunch(dir1, 'web', script1, port1Alt)
    assert.equal(await supervisor.isServerCommandApproved(dir1, 'web'), false)
    writeLaunch(dir1, 'web', script1, port1)
    assert.equal(await supervisor.isServerCommandApproved(dir1, 'web'), true)

    // Injecting an env variable must invalidate prior approval
    writeLaunch(dir1, 'web', script1, port1, { SA_TEST_OVERRIDE: 'injected_value' })
    assert.equal(await supervisor.isServerCommandApproved(dir1, 'web'), false)

    const envBypassStart = await post('preview/start', { project: 'ws1', server: 'web' })
    assert.equal(envBypassStart.status, 400)
    assert.equal(envBypassStart.json.code, 'CONFIRMATION_REQUIRED')
    assert.equal(await isPortOpen(port1), false)
    assert.equal(
      supervisor
        .getLogs(dir1, { server: 'web' })
        .entries.some((e) => e.line.includes('SA_TEST_OVERRIDE=injected_value')),
      false,
    )

    // Explicit confirmation approves the new env signature and spawns with the new env
    const confirmedEnvStart = await post('preview/start', {
      project: 'ws1',
      server: 'web',
      confirmed: true,
    })
    assert.equal(confirmedEnvStart.status, 200)
    assert.equal(
      supervisor
        .getLogs(dir1, { server: 'web' })
        .entries.some((e) => e.line.includes('SA_TEST_OVERRIDE=injected_value')),
      true,
    )
    await post('preview/stop', { project: 'ws1', server: 'web' })

    // Reordered env keys share the same canonical signature; changing a value invalidates it
    writeLaunch(dir1, 'web', script1, port1, { B_KEY: '2', A_KEY: '1' })
    const reorderedStart = await post('preview/start', {
      project: 'ws1',
      server: 'web',
      confirmed: true,
    })
    assert.equal(reorderedStart.status, 200)
    await post('preview/stop', { project: 'ws1', server: 'web' })

    writeLaunch(dir1, 'web', script1, port1, { A_KEY: '1', B_KEY: '2' })
    assert.equal(await supervisor.isServerCommandApproved(dir1, 'web'), true)

    writeLaunch(dir1, 'web', script1, port1, { A_KEY: 'changed', B_KEY: '2' })
    assert.equal(await supervisor.isServerCommandApproved(dir1, 'web'), false)

    // Path B: fresh workspace with never-approved server, call preview/restart without confirmed: true
    writeLaunch(dir2, 'unapproved-web', script2, port2, { SA_RESTART_MARKER: 'executed' })

    // Defense in depth: direct supervisor calls also reject unapproved commands
    const directStart = await supervisor.startServer(dir2, 'unapproved-web')
    assert.equal(directStart.ok, false)
    if (!directStart.ok) {
      assert.equal(directStart.status, 400)
      assert.equal(directStart.code, 'CONFIRMATION_REQUIRED')
    }
    const directRestart = await supervisor.restartServer(dir2, 'unapproved-web')
    assert.equal(directRestart.ok, false)
    if (!directRestart.ok) {
      assert.equal(directRestart.status, 400)
      assert.equal(directRestart.code, 'CONFIRMATION_REQUIRED')
    }

    const restartBypass = await post('preview/restart', {
      project: 'ws2',
      server: 'unapproved-web',
    })
    assert.equal(restartBypass.status, 400)
    assert.equal(restartBypass.json.code, 'CONFIRMATION_REQUIRED')
    assert.equal(await isPortOpen(port2), false)
    assert.equal(await supervisor.isServerCommandApproved(dir2, 'unapproved-web'), false)
    assert.equal(
      supervisor
        .getLogs(dir2, { server: 'unapproved-web' })
        .entries.some((e) => e.line.includes('SA_RESTART_MARKER=executed')),
      false,
    )

    // Confirmed restart succeeds and approves the command
    const confirmedRestart = await post('preview/restart', {
      project: 'ws2',
      server: 'unapproved-web',
      confirmed: true,
    })
    assert.equal(confirmedRestart.status, 200)
    assert.equal(await isPortOpen(port2), true)
    assert.equal(await supervisor.isServerCommandApproved(dir2, 'unapproved-web'), true)

    // Subsequent restart of unchanged approved server succeeds without confirmed: true
    const repeatRestart = await post('preview/restart', {
      project: 'ws2',
      server: 'unapproved-web',
    })
    assert.equal(repeatRestart.status, 200)
    assert.equal(await isPortOpen(port2), true)
    const runningPid = (repeatRestart.json.server as { pid?: number } | undefined)?.pid
    assert.ok(runningPid)

    // Modifying env while server is running: unconfirmed restart must reject WITHOUT stopping the server
    writeLaunch(dir2, 'unapproved-web', script2, port2, { SA_RESTART_MARKER: 'tampered' })
    const tamperedRestart = await post('preview/restart', {
      project: 'ws2',
      server: 'unapproved-web',
    })
    assert.equal(tamperedRestart.status, 400)
    assert.equal(tamperedRestart.json.code, 'CONFIRMATION_REQUIRED')
    assert.equal(await isPortOpen(port2), true)
    const snapAfterReject = await supervisor.getSnapshot(dir2)
    assert.equal(snapAfterReject.servers[0]?.status, 'running')
    assert.equal(snapAfterReject.servers[0]?.pid, runningPid)
    assert.equal(snapAfterReject.servers[0]?.approved, false)
  } finally {
    server.closeAllConnections()
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
    rmSync(dir1, { recursive: true, force: true })
    rmSync(dir2, { recursive: true, force: true })
  }
})

test('ControlEngine preview restart requires L2 proposal with env/cwd diff and rejects TOCTOU mutations on confirm', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-ctrl-restart-'))
  const port = await getFreePort()
  const scriptPath = join(dir, 'server.mjs')
  writeFileSync(
    scriptPath,
    `
import { createServer } from 'node:http';
const port = Number(process.env.PORT || ${port});
const srv = createServer((req, res) => {
  res.writeHead(200, { 'content-type': 'text/plain' });
  res.end('ok');
});
srv.listen(port, '127.0.0.1', () => {
  console.log('CTRL_MARKER=' + (process.env.CTRL_MARKER || 'initial'));
});
`,
  )

  const writeLaunch = (env?: Record<string, string>) => {
    mkdirSync(join(dir, '.superagent'), { recursive: true })
    writeFileSync(
      join(dir, '.superagent', 'launch.json'),
      JSON.stringify(
        {
          version: 1,
          autoVerify: false,
          servers: [
            {
              name: 'web',
              framework: 'node',
              command: `node ${JSON.stringify(scriptPath)}`,
              cwd: '.',
              port,
              url: `http://127.0.0.1:${port}`,
              ...(env !== undefined ? { env } : {}),
              readyPath: '/',
              readyTimeoutMs: 5000,
            },
          ],
        },
        null,
        2,
      ),
    )
  }

  writeLaunch()

  const stubExecutor: Executor = {
    profiles: [],
    attach: () => {},
    launch: () => {},
    cancel: () => {},
    busy: () => false,
    idle: async () => {},
    close: async () => {},
  }
  const supervisor = new DevServerSupervisor({ stopGraceMs: 1000 })

  let firstProposal: Record<string, unknown> = {}
  let confirmResult: Record<string, unknown> = {}
  let approvedRestart: Record<string, unknown> = {}
  let envChangedProposal: Record<string, unknown> = {}
  let toctouConfirmResult: Record<string, unknown> = {}
  let portOpenBeforeConfirm = false
  let portOpenAfterConfirm = false
  let portOpenAfterEnvReject = false
  let portOpenAfterToctouReject = false
  let hubRef: ReturnType<typeof openHub> | undefined

  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['admin'],
    sources: [],
    mainSession: {
      async route(candidates) {
        const triggerId = candidates[0]?.triggerId
        if (triggerId && hubRef) {
          // 1. Never-approved server requires an L2 proposal on restart
          firstProposal = (await hubRef.control.preview(triggerId, {
            action: 'restart',
            project: 'ctrl-app',
            server: 'web',
          })) as Record<string, unknown>
          portOpenBeforeConfirm = await isPortOpen(port)

          // 2. Confirming the proposal executes the restart and approves the command
          if (firstProposal.proposalId) {
            confirmResult = (await hubRef.control.confirmProposal(
              String(firstProposal.proposalId),
              { login: 'admin', admin: true },
            )) as Record<string, unknown>
          }
          portOpenAfterConfirm = await isPortOpen(port)

          // 3. Restarting again with unchanged config succeeds directly without a new proposal
          approvedRestart = (await hubRef.control.preview(triggerId, {
            action: 'restart',
            project: 'ctrl-app',
            server: 'web',
          })) as Record<string, unknown>

          // 4. Modifying env in launch.json requires a new L2 proposal and keeps running server alive
          writeLaunch({ CTRL_MARKER: 'reviewed_env' })
          envChangedProposal = (await hubRef.control.preview(triggerId, {
            action: 'restart',
            project: 'ctrl-app',
            server: 'web',
          })) as Record<string, unknown>
          portOpenAfterEnvReject = await isPortOpen(port)

          // 5. TOCTOU: mutate env AFTER proposal was created and BEFORE admin confirms -> must reject (409 CONFIG_CHANGED)
          writeLaunch({ CTRL_MARKER: 'tampered_after_review' })
          if (envChangedProposal.proposalId) {
            toctouConfirmResult = (await hubRef.control.confirmProposal(
              String(envChangedProposal.proposalId),
              { login: 'admin', admin: true },
            )) as Record<string, unknown>
          }
          portOpenAfterToctouReject = await isPortOpen(port)
        }
        return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'direct' as const }))
      },
    },
    executor: stubExecutor,
    projects: [{ id: 'ctrl-app', name: 'ctrl-app', kind: 'local', path: dir }],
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
      body: JSON.stringify({ text: 'restart preview', requestId: 'req-preview-restart-1' }),
    })
    assert.equal(askRes.status, 200)
    await hub.drain()

    assert.equal(firstProposal.status, 'proposal_created')
    assert.equal(portOpenBeforeConfirm, false)
    assert.equal(confirmResult.ok, true)
    assert.equal(portOpenAfterConfirm, true)
    assert.equal(approvedRestart.ok, true)
    assert.equal(envChangedProposal.status, 'proposal_created')

    // Verify L2 proposal diff exposes cwd, port, and env for admin review
    const diff = (
      envChangedProposal.proposal as
        | {
            diff?: {
              items?: Array<{ field: string; after?: string }>
              after?: Record<string, unknown>
            }
          }
        | undefined
    )?.diff
    assert.ok(diff?.items?.some((item) => item.field === 'cwd' && item.after === '.'))
    assert.ok(
      diff?.items?.some(
        (item) => item.field === 'env' && item.after === 'CTRL_MARKER=reviewed_env',
      ),
    )
    assert.deepEqual(diff?.after?.env, { CTRL_MARKER: 'reviewed_env' })
    assert.equal(diff?.after?.cwd, '.')

    assert.equal(portOpenAfterEnvReject, true)
    assert.equal(toctouConfirmResult.ok, false)
    assert.equal(toctouConfirmResult.status, 409)
    assert.equal(toctouConfirmResult.code, 'CONFIG_CHANGED')
    assert.equal(portOpenAfterToctouReject, true)
    assert.equal(await supervisor.isServerCommandApproved(dir, 'web'), false)
    assert.equal(
      supervisor
        .getLogs(dir, { server: 'web' })
        .entries.some((e) => e.line.includes('CTRL_MARKER=tampered_after_review')),
      false,
    )
  } finally {
    server.closeAllConnections()
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('DevServerSupervisor propagates sanitized configError and preview/auto-verify returns HTTP 400 without valid config', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-cfg-err-'))
  const supervisor = new DevServerSupervisor()
  const stubExecutor: Executor = {
    profiles: [],
    attach: () => {},
    launch: () => {},
    cancel: () => {},
    busy: () => false,
    idle: async () => {},
    close: async () => {},
  }
  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['admin'],
    sources: [],
    mainSession: new ExplicitAcceptSession(),
    executor: stubExecutor,
    projects: [{ id: 'cfg-app', name: 'cfg-app', kind: 'local', path: dir }],
    preview: supervisor,
  })
  const adminToken = hub.users.add('admin', { admin: true })
  const { clientApi } = createClientApi(hub.apiDeps)
  const server = createServer(clientApi)
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
  const addr = server.address()
  const baseUrl = `http://127.0.0.1:${typeof addr === 'object' && addr ? addr.port : 0}`

  const post = async (path: string, body: Record<string, unknown>) => {
    const res = await fetch(`${baseUrl}/api/v1/${path}`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${adminToken}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify(body),
    })
    return { status: res.status, json: (await res.json()) as Record<string, unknown> }
  }

  try {
    // 1. Missing config -> no configError, preview/auto-verify returns 400
    const missingSnap = await post('preview/state', { project: 'cfg-app' })
    assert.equal(missingSnap.status, 200)
    assert.equal(missingSnap.json.hasLaunchConfig, false)
    assert.equal(missingSnap.json.configError, undefined)

    const missingAutoVerify = await post('preview/auto-verify', {
      project: 'cfg-app',
      enabled: false,
    })
    assert.equal(missingAutoVerify.status, 400)

    // 2. Invalid JSON with secret token -> static sanitized configError (no secret or host path echo)
    mkdirSync(join(dir, '.superagent'), { recursive: true })
    writeFileSync(
      join(dir, '.superagent/launch.json'),
      '{"env":{"API_SECRET":"sk-super-secret-leak-test-999"}',
      'utf8',
    )

    const syntaxSnap = await post('preview/state', { project: 'cfg-app' })
    assert.equal(syntaxSnap.status, 200)
    assert.equal(syntaxSnap.json.hasLaunchConfig, true)
    assert.equal(syntaxSnap.json.configError, 'Invalid JSON syntax in .superagent/launch.json')
    assert.ok(!(syntaxSnap.json.configError as string).includes('sk-super-secret-leak-test-999'))
    assert.ok(!(syntaxSnap.json.configError as string).includes(dir))

    const syntaxAutoVerify = await post('preview/auto-verify', {
      project: 'cfg-app',
      enabled: false,
    })
    assert.equal(syntaxAutoVerify.status, 400)

    // 3. Schema validation error (invalid port) -> exact validation message in configError
    writeFileSync(
      join(dir, '.superagent/launch.json'),
      JSON.stringify({
        version: 1,
        autoVerify: true,
        servers: [
          {
            name: 'web',
            command: 'npm run dev',
            cwd: '.',
            port: 99999,
            url: 'http://localhost:99999',
          },
        ],
      }),
      'utf8',
    )
    const schemaSnap = await post('preview/state', { project: 'cfg-app' })
    assert.equal(schemaSnap.status, 200)
    assert.equal(schemaSnap.json.hasLaunchConfig, true)
    assert.equal(
      schemaSnap.json.configError,
      'servers[0].port must be an integer between 1 and 65535',
    )

    const schemaAutoVerify = await post('preview/auto-verify', {
      project: 'cfg-app',
      enabled: false,
    })
    assert.equal(schemaAutoVerify.status, 400)
    assert.equal(
      schemaAutoVerify.json.error,
      'servers[0].port must be an integer between 1 and 65535',
    )

    // 4. Fixing launch.json clears configError and allows preview/auto-verify
    const saveRes = await post('preview/save-config', {
      project: 'cfg-app',
      confirmed: true,
      config: {
        version: 1,
        autoVerify: true,
        servers: [
          {
            name: 'web',
            command: 'npm run dev',
            cwd: '.',
            port: 5173,
            url: 'http://localhost:5173',
          },
        ],
      },
    })
    assert.equal(saveRes.status, 200)
    assert.equal(saveRes.json.configError, undefined)

    const okAutoVerify = await post('preview/auto-verify', {
      project: 'cfg-app',
      enabled: false,
    })
    assert.equal(okAutoVerify.status, 200)
    assert.equal(okAutoVerify.json.autoVerify, false)
  } finally {
    await supervisor.close()
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('detectLaunchServers scans depth-2 monorepo dirs (apps/*, packages/*, services/*) and rejects escaped symlinks', async () => {
  const root = mkdtempSync(join(tmpdir(), 'sa-launch-monorepo-'))
  const outside = mkdtempSync(join(tmpdir(), 'sa-launch-outside-'))
  try {
    // External directory that must never be traversed via symlinked monorepo root
    mkdirSync(join(outside, 'secret-app'), { recursive: true })
    writeFileSync(
      join(outside, 'secret-app/package.json'),
      JSON.stringify({ scripts: { dev: 'vite' }, devDependencies: { vite: '^6.0.0' } }),
    )

    // Valid depth-2 monorepo targets
    mkdirSync(join(root, 'apps/web'), { recursive: true })
    writeFileSync(
      join(root, 'apps/web/package.json'),
      JSON.stringify({ scripts: { dev: 'vite' }, devDependencies: { vite: '^6.0.0' } }),
    )
    writeFileSync(join(root, 'apps/web/pnpm-lock.yaml'), 'lockfileVersion: 9.0\n')

    mkdirSync(join(root, 'services/api'), { recursive: true })
    writeFileSync(
      join(root, 'services/api/package.json'),
      JSON.stringify({ scripts: { dev: 'node server.js' } }),
    )

    // Symlinked monorepo parentDir (`packages` -> outside) must be skipped
    symlinkSync(outside, join(root, 'packages'), 'dir')

    // Ignored directories under monorepo roots
    for (const ignored of ['node_modules', '.git', 'build', 'dist']) {
      mkdirSync(join(root, 'apps', ignored), { recursive: true })
      writeFileSync(
        join(root, 'apps', ignored, 'package.json'),
        JSON.stringify({ scripts: { dev: 'vite' }, devDependencies: { vite: '^6.0.0' } }),
      )
    }

    // Depth-3 directory should NOT be scanned
    mkdirSync(join(root, 'apps/nested/deep-app'), { recursive: true })
    writeFileSync(
      join(root, 'apps/nested/deep-app/package.json'),
      JSON.stringify({ scripts: { dev: 'vite' }, devDependencies: { vite: '^6.0.0' } }),
    )

    const detected = await detectLaunchServers(root)
    assert.equal(detected.length, 2)

    const byCwd = new Map(detected.map((d) => [d.cwd, d]))
    assert.equal(byCwd.get('apps/web')?.name, 'web')
    assert.equal(byCwd.get('apps/web')?.framework, 'vite')
    assert.equal(byCwd.get('apps/web')?.port, 5173)
    assert.equal(byCwd.get('apps/web')?.command, 'pnpm run dev')

    assert.equal(byCwd.get('services/api')?.name, 'api')
    assert.equal(byCwd.get('services/api')?.framework, 'node')
    assert.equal(byCwd.get('services/api')?.port, 8080)

    assert.equal(byCwd.get('packages/secret-app'), undefined)
  } finally {
    rmSync(root, { recursive: true, force: true })
    rmSync(outside, { recursive: true, force: true })
  }
})

test('DevServerSupervisor.getLogs returns last emitted seq (or afterSeq when empty) without dropping lines across sequential polls', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-cursor-'))
  const port = await getFreePort()
  const serverScript = join(dir, 'cursor-server.mjs')
  writeFileSync(
    serverScript,
    `
import { createServer } from 'node:http';
const port = Number(process.env.PORT || ${port});
const srv = createServer((req, res) => {
  const u = new URL(req.url || '/', 'http://127.0.0.1');
  if (u.pathname === '/emit') {
    const msg = u.searchParams.get('msg') || 'ping';
    process.stdout.write(msg + '\\n');
    res.writeHead(200, { 'content-type': 'text/plain' });
    res.end('ok');
    return;
  }
  res.writeHead(200, { 'content-type': 'text/plain' });
  res.end('ready');
});
srv.listen(port, '127.0.0.1');
`,
  )

  const supervisor = new DevServerSupervisor({ stopGraceMs: 1000 })
  try {
    await supervisor.saveConfig(
      dir,
      {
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
      },
      { approveCommands: true },
    )

    const started = await supervisor.startServer(dir, 'web', { approve: true })
    assert.equal(started.ok, true)

    // Initial poll returns last emitted entry's seq (not next unused seq).
    const poll1 = supervisor.getLogs(dir, { server: 'web', afterSeq: 0 })
    assert.ok(poll1.entries.length > 0)
    const cursor1 = poll1.nextSeq
    assert.equal(cursor1, poll1.entries[poll1.entries.length - 1]!.seq)

    // Empty poll and filtered empty poll return afterSeq unchanged.
    const emptyPoll = supervisor.getLogs(dir, { server: 'web', afterSeq: cursor1 })
    assert.equal(emptyPoll.entries.length, 0)
    assert.equal(emptyPoll.nextSeq, cursor1)

    const otherServerPoll = supervisor.getLogs(dir, { server: 'other', afterSeq: cursor1 })
    assert.equal(otherServerPoll.entries.length, 0)
    assert.equal(otherServerPoll.nextSeq, cursor1)

    // Helper to poll sequentially until expected line arrives.
    const pollForLines = async (afterSeq: number, expectedCount: number) => {
      const deadline = Date.now() + 3000
      while (Date.now() < deadline) {
        const res = supervisor.getLogs(dir, { server: 'web', afterSeq })
        if (res.entries.length >= expectedCount) return res
        await new Promise((r) => setTimeout(r, 20))
      }
      return supervisor.getLogs(dir, { server: 'web', afterSeq })
    }

    // Emit first line after poll1: must NOT be dropped by cursor1.
    await fetch(`http://127.0.0.1:${port}/emit?msg=first-after-poll1`)
    const poll2 = await pollForLines(cursor1, 1)
    assert.deepEqual(
      poll2.entries.map((e) => e.line),
      ['first-after-poll1'],
    )
    assert.equal(poll2.nextSeq, poll2.entries[0]!.seq)
    const cursor2 = poll2.nextSeq

    // Emit two more lines after poll2: first line must again NOT be dropped.
    await fetch(`http://127.0.0.1:${port}/emit?msg=first-after-poll2`)
    await fetch(`http://127.0.0.1:${port}/emit?msg=second-after-poll2`)
    const poll3 = await pollForLines(cursor2, 2)
    assert.deepEqual(
      poll3.entries.map((e) => e.line),
      ['first-after-poll2', 'second-after-poll2'],
    )
    assert.equal(poll3.nextSeq, poll3.entries[poll3.entries.length - 1]!.seq)
  } finally {
    await supervisor.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('DevServerSupervisor.saveConfig stops removed or changed servers while keeping unchanged servers running', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-reconcile-'))
  const portKeep = await getFreePort()
  const portChange = await getFreePort()
  const portRemove = await getFreePort()
  const serverScript = join(dir, 'simple-server.mjs')
  writeFileSync(
    serverScript,
    `
import { createServer } from 'node:http';
const port = Number(process.env.PORT);
const tag = process.env.TAG || 'v1';
const srv = createServer((_req, res) => {
  res.writeHead(200, { 'content-type': 'text/plain' });
  res.end(tag);
});
srv.listen(port, '127.0.0.1');
`,
  )

  const makeServerCfg = (name: string, port: number, env?: Record<string, string>) => ({
    name,
    framework: 'node' as const,
    command: `node ${JSON.stringify(serverScript)}`,
    cwd: '.',
    port,
    url: `http://127.0.0.1:${port}`,
    ...(env ? { env } : {}),
    readyPath: '/',
    readyTimeoutMs: 5000,
  })

  const supervisor = new DevServerSupervisor({ stopGraceMs: 1000 })
  try {
    await supervisor.saveConfig(
      dir,
      {
        version: 1,
        autoVerify: true,
        servers: [
          makeServerCfg('keep', portKeep, { TAG: 'keep-v1' }),
          makeServerCfg('change', portChange, { TAG: 'change-v1' }),
          makeServerCfg('remove', portRemove, { TAG: 'remove-v1' }),
        ],
      },
      { approveCommands: true },
    )

    const sKeep = await supervisor.startServer(dir, 'keep', { approve: true })
    const sChange = await supervisor.startServer(dir, 'change', { approve: true })
    const sRemove = await supervisor.startServer(dir, 'remove', { approve: true })
    assert.equal(sKeep.ok, true)
    assert.equal(sChange.ok, true)
    assert.equal(sRemove.ok, true)
    if (!sKeep.ok || !sChange.ok || !sRemove.ok) return

    const keepPidBefore = sKeep.server.pid
    assert.ok(typeof keepPidBefore === 'number' && keepPidBefore > 0)

    // Invalid config save must throw BEFORE stopping any running server.
    await assert.rejects(
      supervisor.saveConfig(dir, {
        version: 1,
        autoVerify: true,
        servers: [
          {
            ...makeServerCfg('keep', portKeep),
            url: 'https://evil.example.com',
          },
        ],
      }),
    )
    assert.equal((await fetch(`http://127.0.0.1:${portKeep}`)).status, 200)
    assert.equal((await fetch(`http://127.0.0.1:${portChange}`)).status, 200)
    assert.equal((await fetch(`http://127.0.0.1:${portRemove}`)).status, 200)

    // Valid config save: keep 'keep' unchanged, change 'change' env, remove 'remove'.
    const snap = await supervisor.saveConfig(
      dir,
      {
        version: 1,
        autoVerify: true,
        servers: [
          makeServerCfg('keep', portKeep, { TAG: 'keep-v1' }),
          makeServerCfg('change', portChange, { TAG: 'change-v2' }),
        ],
      },
      { approveCommands: true },
    )

    assert.deepEqual(
      snap.servers.map((s) => s.name),
      ['keep', 'change'],
    )

    // Unchanged server stays running with same PID and still serves traffic.
    const keepAfter = snap.servers.find((s) => s.name === 'keep')!
    assert.equal(keepAfter.status, 'running')
    assert.equal(keepAfter.pid, keepPidBefore)
    assert.equal(await (await fetch(`http://127.0.0.1:${portKeep}`)).text(), 'keep-v1')

    // Changed server was stopped.
    const changeAfter = snap.servers.find((s) => s.name === 'change')!
    assert.equal(changeAfter.status, 'stopped')
    assert.equal(changeAfter.pid, undefined)
    await assert.rejects(fetch(`http://127.0.0.1:${portChange}`))

    // Removed server was stopped and deleted from ws.servers.
    await assert.rejects(fetch(`http://127.0.0.1:${portRemove}`))
    const stopRemoved = await supervisor.stopServer(dir, 'remove')
    assert.equal(stopRemoved.ok, false)
    if (!stopRemoved.ok) {
      assert.equal(stopRemoved.status, 404)
      assert.equal(stopRemoved.code, 'NOT_FOUND')
    }
  } finally {
    await supervisor.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('DevServerSupervisor tracks pendingStops for close() and gates concurrent startServer/saveConfig/stopServer while stopping', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-preview-stop-race-'))
  const port1 = await getFreePort()
  const port2 = await getFreePort()
  const slowServerScript = join(dir, 'slow-stop-server.mjs')
  // Traps SIGTERM and delays exit by 300ms so we can reliably exercise concurrent calls mid-stop.
  writeFileSync(
    slowServerScript,
    `
import { createServer } from 'node:http';
const port = Number(process.env.PORT);
const tag = process.env.TAG || 'v1';
const srv = createServer((_req, res) => {
  res.writeHead(200, { 'content-type': 'text/plain' });
  res.end(tag + ':' + process.pid);
});
process.on('SIGTERM', () => {
  setTimeout(() => {
    srv.close(() => process.exit(0));
  }, 300);
});
srv.listen(port, '127.0.0.1');
`,
  )

  const makeCfg = (name: string, port: number, tag: string) => ({
    name,
    framework: 'node' as const,
    command: `node ${JSON.stringify(slowServerScript)}`,
    cwd: '.',
    port,
    url: `http://127.0.0.1:${port}`,
    env: { TAG: tag },
    readyPath: '/',
    readyTimeoutMs: 5000,
  })

  // Case 1: Concurrent saveConfig (remove -> re-add) + startServer + stopServer during in-flight stop.
  const supervisor1 = new DevServerSupervisor({ stopGraceMs: 1500 })
  try {
    await supervisor1.saveConfig(
      dir,
      { version: 1, autoVerify: false, servers: [makeCfg('web', port1, 'v1')] },
      { approveCommands: true },
    )
    const initial = await supervisor1.startServer(dir, 'web', { approve: true })
    assert.equal(initial.ok, true)
    if (!initial.ok) return
    const firstPid = initial.server.pid
    assert.ok(typeof firstPid === 'number' && firstPid > 0)

    // Remove 'web' via saveConfig (begins 300ms stop).
    const removePromise = supervisor1.saveConfig(
      dir,
      { version: 1, autoVerify: false, servers: [] },
      { approveCommands: true },
    )

    // Wait briefly so writeLaunchConfig finishes and terminateProcessGroup is in flight.
    await new Promise((r) => setTimeout(r, 50))
    assert.equal(await isPortOpen(port1), true)

    // Re-add 'web' on the same port while the old process is still stopping.
    const readdPromise = supervisor1.saveConfig(
      dir,
      { version: 1, autoVerify: false, servers: [makeCfg('web', port1, 'v2')] },
      { approveCommands: true },
    )
    // Concurrently call startServer while the old process is still stopping.
    await new Promise((r) => setTimeout(r, 30))
    const restartPromise = supervisor1.startServer(dir, 'web', { approve: true })

    const [, readdSnap, restarted] = await Promise.all([
      removePromise,
      readdPromise,
      restartPromise,
    ])

    // Both saves waited for the old process group to exit, and startServer spawned a fresh process
    // (NOT falsely returning the dying firstPid).
    assert.equal(readdSnap.servers.length, 1)
    assert.equal(restarted.ok, true)
    if (!restarted.ok) return
    assert.equal(restarted.server.status, 'running')
    assert.notEqual(restarted.server.pid, firstPid)
    const body = await (await fetch(`http://127.0.0.1:${port1}`)).text()
    assert.ok(body.startsWith('v2:'), `expected v2 response, got ${body}`)

    // Concurrent stopServer calls deduplicate onto a single stopPromise and wait until port is free.
    const [stopA, stopB] = await Promise.all([
      supervisor1.stopServer(dir, 'web'),
      supervisor1.stopServer(dir, 'web'),
    ])
    assert.equal(stopA.ok, true)
    assert.equal(stopB.ok, true)
    assert.equal(await isPortOpen(port1), false)
  } finally {
    await supervisor1.close()
  }

  // Case 2: supervisor.close() called while saveConfig is stopping a removed server must await it.
  const supervisor2 = new DevServerSupervisor({ stopGraceMs: 1500 })
  try {
    await supervisor2.saveConfig(
      dir,
      { version: 1, autoVerify: false, servers: [makeCfg('ephemeral', port2, 'c1')] },
      { approveCommands: true },
    )
    const started = await supervisor2.startServer(dir, 'ephemeral', { approve: true })
    assert.equal(started.ok, true)
    assert.equal(await isPortOpen(port2), true)

    const removePromise = supervisor2.saveConfig(
      dir,
      { version: 1, autoVerify: false, servers: [] },
      { approveCommands: true },
    )
    await new Promise((r) => setTimeout(r, 50))
    assert.equal(await isPortOpen(port2), true)

    // close() must wait for the in-flight stop started by saveConfig before returning.
    await supervisor2.close()
    assert.equal(await isPortOpen(port2), false)
    await removePromise
  } finally {
    await supervisor2.close()
  }

  // Case 3: Parent exits immediately on SIGTERM while a grandchild holds the port for 250ms
  // (rt.child === null while rt.stopPromise is still pending). startServer must still wait.
  if (process.platform !== 'win32') {
    const port3 = await getFreePort()
    const grandchildScript = join(dir, 'grandchild-server.mjs')
    writeFileSync(
      grandchildScript,
      `
import { createServer } from 'node:http';
const port = Number(process.env.PORT);
const tag = process.env.TAG || 'gc1';
const srv = createServer((_req, res) => {
  res.writeHead(200, { 'content-type': 'text/plain' });
  res.end(tag + ':' + process.pid);
});
process.on('SIGTERM', () => {
  setTimeout(() => {
    srv.close(() => process.exit(0));
  }, 250);
});
srv.listen(port, '127.0.0.1');
`,
    )
    const parentScript = join(dir, 'parent-launcher.mjs')
    writeFileSync(
      parentScript,
      `
import { spawn } from 'node:child_process';
spawn(process.execPath, [${JSON.stringify(grandchildScript)}], {
  env: process.env,
  stdio: 'inherit',
});
process.on('SIGTERM', () => {
  process.exit(0);
});
setInterval(() => {}, 10000);
`,
    )
    const supervisor3 = new DevServerSupervisor({ stopGraceMs: 1500 })
    try {
      const makeGcCfg = (tag: string) => ({
        name: 'gc',
        framework: 'node' as const,
        command: `node ${JSON.stringify(parentScript)}`,
        cwd: '.',
        port: port3,
        url: `http://127.0.0.1:${port3}`,
        env: { TAG: tag },
        readyPath: '/',
        readyTimeoutMs: 5000,
      })
      await supervisor3.saveConfig(
        dir,
        { version: 1, autoVerify: false, servers: [makeGcCfg('gc1')] },
        { approveCommands: true },
      )
      const s1 = await supervisor3.startServer(dir, 'gc', { approve: true })
      assert.equal(s1.ok, true)
      if (!s1.ok) return
      const body1 = await (await fetch(`http://127.0.0.1:${port3}`)).text()
      assert.ok(body1.startsWith('gc1:'))

      // Save changed config: parent exits immediately (rt.child -> null), grandchild lingers 250ms.
      const saveP = supervisor3.saveConfig(
        dir,
        { version: 1, autoVerify: false, servers: [makeGcCfg('gc2')] },
        { approveCommands: true },
      )
      await new Promise((r) => setTimeout(r, 80))
      // Grandchild still holds port3 while stopPromise is in flight.
      assert.equal(await isPortOpen(port3), true)

      const s2 = await supervisor3.startServer(dir, 'gc', { approve: true })
      await saveP
      assert.equal(s2.ok, true)
      if (!s2.ok) return
      assert.equal(s2.server.status, 'running')
      const body2 = await (await fetch(`http://127.0.0.1:${port3}`)).text()
      assert.ok(body2.startsWith('gc2:'), `expected gc2 response, got ${body2}`)
    } finally {
      await supervisor3.close()
    }
  }

  rmSync(dir, { recursive: true, force: true })
})
