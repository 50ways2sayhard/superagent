import assert from 'node:assert/strict'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { detectProjectServers } from '../../src/adapters/preview/detect.ts'
import { DevServerSupervisor } from '../../src/adapters/preview/supervisor.ts'
import {
  isAllowedConfiguredPreviewUrl,
  normalizeLoopbackUrl,
  parseLaunchJson,
  validateLaunchJson,
} from '../../src/protocol/preview.ts'
import { createClientApi } from '../../src/api/http.ts'
import { clientHub } from '../support/client-hub.ts'

function allocateFreePort(): Promise<number> {
  return new Promise((resolvePort, reject) => {
    const srv = createServer()
    srv.unref()
    srv.on('error', reject)
    srv.listen(0, '127.0.0.1', () => {
      const addr = srv.address()
      const port = typeof addr === 'object' && addr ? addr.port : 0
      srv.close(() => resolvePort(port))
    })
  })
}

function isPidAlive(pid: number): boolean {
  try {
    process.kill(pid, 0)
    return true
  } catch {
    return false
  }
}

test('launch.json schema validation and loopback URL guardrails', () => {
  const ok = validateLaunchJson({
    version: 1,
    servers: [
      {
        name: 'web',
        command: 'npm run dev',
        port: 3000,
        url: 'http://localhost:3000',
        readiness: { path: '/', timeoutMs: 5000, intervalMs: 100 },
      },
    ],
  })
  assert.equal(ok.ok, true)

  // Reject non-loopback URL in launch.json
  const badHost = validateLaunchJson({
    version: 1,
    servers: [{ name: 'web', command: 'npm run dev', port: 3000, url: 'https://evil.example.com' }],
  })
  assert.equal(badHost.ok, false)

  // Reject duplicate server names
  const dup = validateLaunchJson({
    version: 1,
    servers: [
      { name: 'web', command: 'npm run dev', port: 3000 },
      { name: 'web', command: 'npm start', port: 3001 },
    ],
  })
  assert.equal(dup.ok, false)

  // Reject invalid JSON syntax
  const badJson = parseLaunchJson('{bad')
  assert.equal(badJson.ok, false)

  // Loopback checks
  assert.equal(normalizeLoopbackUrl('http://localhost:3000/checkout').ok, true)
  assert.equal(normalizeLoopbackUrl('http://127.0.0.1:8080').ok, true)
  assert.equal(normalizeLoopbackUrl('http://[::1]:5173').ok, true)
  assert.equal(normalizeLoopbackUrl('https://localhost.evil.com:3000').ok, false)
  assert.equal(normalizeLoopbackUrl('file:///etc/passwd').ok, false)
  assert.equal(normalizeLoopbackUrl('javascript:alert(1)').ok, false)

  // Configured server port allowlist
  const servers = [{ port: 3000, url: 'http://localhost:3000' }]
  assert.equal(isAllowedConfiguredPreviewUrl('http://localhost:3000/checkout', servers).ok, true)
  assert.equal(isAllowedConfiguredPreviewUrl('http://127.0.0.1:3000/', servers).ok, true)
  assert.equal(isAllowedConfiguredPreviewUrl('http://localhost:9999/', servers).ok, false)
})

test('auto-detects Vite, Next.js, Flutter Web, and Node projects', () => {
  const root = mkdtempSync(join(tmpdir(), 'sa-detect-'))
  try {
    // Vite
    const viteDir = join(root, 'vite-app')
    mkdirSync(viteDir, { recursive: true })
    writeFileSync(
      join(viteDir, 'package.json'),
      JSON.stringify({
        name: 'vite-app',
        scripts: { dev: 'vite --port 5175' },
        devDependencies: { vite: '^6.0.0' },
      }),
    )
    const viteRes = detectProjectServers(viteDir)
    assert.equal(viteRes.candidates.length, 1)
    assert.equal(viteRes.candidates[0].framework, 'Vite')
    assert.equal(viteRes.candidates[0].port, 5175)
    assert.equal(viteRes.candidates[0].command, 'npm run dev')

    // Next.js
    const nextDir = join(root, 'next-app')
    mkdirSync(nextDir, { recursive: true })
    writeFileSync(
      join(nextDir, 'package.json'),
      JSON.stringify({
        name: 'next-app',
        scripts: { dev: 'next dev' },
        dependencies: { next: '^15.0.0' },
      }),
    )
    const nextRes = detectProjectServers(nextDir)
    assert.equal(nextRes.candidates[0].framework, 'Next.js')
    assert.equal(nextRes.candidates[0].port, 3000)

    // Flutter Web
    const flutterDir = join(root, 'flutter-app')
    mkdirSync(join(flutterDir, 'web'), { recursive: true })
    writeFileSync(
      join(flutterDir, 'pubspec.yaml'),
      'name: demo\ndependencies:\n  flutter:\n    sdk: flutter\n',
    )
    const flutterRes = detectProjectServers(flutterDir)
    assert.equal(flutterRes.candidates.length, 1)
    assert.equal(flutterRes.candidates[0].framework, 'Flutter Web')
    assert.equal(flutterRes.candidates[0].port, 8080)

    // Node API
    const nodeDir = join(root, 'node-api')
    mkdirSync(nodeDir, { recursive: true })
    writeFileSync(
      join(nodeDir, 'package.json'),
      JSON.stringify({
        name: 'node-api',
        scripts: { dev: 'node server.js' },
        dependencies: { express: '^5.0.0' },
      }),
    )
    const nodeRes = detectProjectServers(nodeDir)
    assert.equal(nodeRes.candidates[0].framework, 'Node')
    assert.equal(nodeRes.candidates[0].name, 'api')
    assert.equal(nodeRes.candidates[0].port, 8080)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('DevServerSupervisor manages server lifecycle, logs, verification, and clean process-group shutdown', async () => {
  const root = mkdtempSync(join(tmpdir(), 'sa-supervisor-'))
  const supervisor = new DevServerSupervisor()
  try {
    const port = await allocateFreePort()
    const serverScript = join(root, 'server.mjs')
    writeFileSync(
      serverScript,
      `import { createServer } from 'node:http';
const port = Number(process.env.PORT || ${port});
const srv = createServer((req, res) => {
  res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
  res.end('<!doctype html><html><head><title>Order Summary</title></head><body><h1>Total $336.00</h1><input id="promo" /><button id="apply" onclick="document.querySelector(\\'h1\\').textContent=\\'Applied\\'">Apply</button></body></html>');
});
srv.listen(port, '127.0.0.1', () => {
  console.log('ready on http://127.0.0.1:' + port);
});
`,
    )

    // Write launch.json
    const written = await supervisor.writeLaunchConfig(root, {
      version: 1,
      servers: [
        {
          name: 'web',
          command: `node ${JSON.stringify(serverScript)}`,
          port,
          url: `http://127.0.0.1:${port}`,
          framework: 'Node',
          readiness: { path: '/', timeoutMs: 5000, intervalMs: 100 },
        },
      ],
    })
    assert.equal(written.ok, true)
    assert.equal(existsSync(join(root, '.superagent', 'launch.json')), true)

    // Start server and wait for health check
    const started = await supervisor.startServer(root, 'web')
    assert.equal(started.ok, true)
    if (!started.ok) return
    assert.equal(started.server.status, 'running')
    assert.ok(started.server.pid && started.server.pid > 0)
    const firstPid = started.server.pid

    // Verify logs captured
    const logs = supervisor.getLogs(root, 'web')
    assert.ok(logs.some((l) => l.text.includes('ready on http://127.0.0.1:')))

    // Verify screenshot & console logs & DOM snapshot
    const shot = await supervisor.screenshot({ rootPath: root, serverName: 'web' })
    assert.equal('error' in shot, false)
    if ('error' in shot) return
    assert.equal(shot.verified, true)
    assert.equal(shot.consoleErrors, 0)
    assert.equal(shot.title, 'Order Summary')

    const consoleRes = await supervisor.consoleLogs({ rootPath: root, serverName: 'web' })
    assert.equal(consoleRes.ok, true)
    if (consoleRes.ok) {
      assert.equal(consoleRes.consoleErrors, 0)
    }

    const domRes = await supervisor.interact({
      rootPath: root,
      serverName: 'web',
      action: 'dom_snapshot',
    })
    assert.equal(domRes.ok, true)
    assert.ok(domRes.text?.includes('Total $336.00'))

    // Reject unconfigured port
    const badPort = await supervisor.screenshot({
      rootPath: root,
      url: 'http://127.0.0.1:65432/',
    })
    assert.equal('error' in badPort, true)

    // Restart server produces a new PID and terminates the old one
    const restarted = await supervisor.restartServer(root, 'web')
    assert.equal(restarted.ok, true)
    if (!restarted.ok) return
    assert.equal(restarted.server.status, 'running')
    assert.notEqual(restarted.server.pid, firstPid)
    assert.equal(isPidAlive(firstPid), false)

    const secondPid = restarted.server.pid!
    // Stop all leaves zero orphaned processes
    await supervisor.stopAll()
    assert.equal(isPidAlive(secondPid), false)

    const snap = await supervisor.getWorkspaceSnapshot(root)
    assert.equal(snap.servers[0].status, 'stopped')
  } finally {
    await supervisor.stopAll()
    rmSync(root, { recursive: true, force: true })
  }
})

test('Hub API & L2 proposals enforce confirmation for launch.json write and preview actions', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'sa-hub-preview-'))
  const supervisor = new DevServerSupervisor()
  writeFileSync(
    join(root, 'package.json'),
    JSON.stringify({
      name: 'demo-web',
      scripts: { dev: 'vite --port 5179' },
      devDependencies: { vite: '^6.0.0' },
    }),
  )
  const { hub } = await clientHub(t, {
    overrides: {
      projects: [{ id: 'demo', name: 'demo', kind: 'local', path: root }],
      preview: supervisor,
    },
  })

  try {
    const token = hub.users.add('alice', { admin: true })
    const api = createClientApi(hub.apiDeps)

    const invoke = async (path: string, body: Record<string, unknown>) => {
      let statusCode = 0
      let rawBody = ''
      const req = {
        method: 'POST',
        url: `/api/v1/${path}`,
        headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
        async *[Symbol.asyncIterator]() {
          yield Buffer.from(JSON.stringify(body))
        },
      }
      const res = {
        writeHead(code: number) {
          statusCode = code
          return this
        },
        end(chunk?: string) {
          if (chunk) rawBody += chunk
          return this
        },
      }
      await api.clientApi(req as never, res as never)
      return { status: statusCode, data: rawBody ? JSON.parse(rawBody) : null }
    }

    // Detect servers
    const detectRes = await invoke('preview/detect', { rootPath: root })
    assert.equal(detectRes.status, 200)
    assert.equal(detectRes.data.hasLaunchJson, false)
    assert.equal(detectRes.data.candidates.length, 1)

    // Attempt to save without explicit confirmation -> rejected (400)
    const unconfirmed = await invoke('preview/config/save', {
      rootPath: root,
      config: detectRes.data.proposedConfig,
    })
    assert.equal(unconfirmed.status, 400)
    assert.equal(existsSync(join(root, '.superagent', 'launch.json')), false)

    // Save with explicit confirmation -> writes launch.json
    const confirmed = await invoke('preview/config/save', {
      rootPath: root,
      confirmed: true,
      config: detectRes.data.proposedConfig,
    })
    assert.equal(confirmed.status, 200)
    assert.equal(existsSync(join(root, '.superagent', 'launch.json')), true)
    const onDisk = JSON.parse(readFileSync(join(root, '.superagent', 'launch.json'), 'utf8'))
    assert.equal(onDisk.servers[0].framework, 'Vite')

    // Toggle auto-verify
    const toggleOff = await invoke('preview/auto-verify', { rootPath: root, enabled: false })
    assert.equal(toggleOff.status, 200)
    assert.equal(toggleOff.data.autoVerify, false)

    const statusAfter = await invoke('preview/status', { rootPath: root })
    assert.equal(statusAfter.status, 200)
    assert.equal(statusAfter.data.autoVerify, false)
    assert.equal(statusAfter.data.hasLaunchJson, true)
  } finally {
    await supervisor.stopAll()
    rmSync(root, { recursive: true, force: true })
  }
})
