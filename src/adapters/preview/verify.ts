// Headless browser verification engine for `preview_screenshot`, `preview_console_logs`,
// and `preview_interact`. Uses local Chrome/Chromium via CDP over native Node WebSocket,
// falling back gracefully to loopback HTTP inspection when no browser binary is installed.
import { spawn } from 'node:child_process'
import { existsSync, mkdtempSync, rmSync } from 'node:fs'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
  normalizeLoopbackUrl,
  type PreviewConsoleLogEntry,
  type PreviewInteractInput,
  type PreviewInteractResult,
  type PreviewVerificationResult,
} from '../../protocol/preview.ts'

const CHROME_CANDIDATES = [
  '/usr/bin/google-chrome',
  '/usr/bin/google-chrome-stable',
  '/usr/bin/chromium',
  '/usr/bin/chromium-browser',
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/Applications/Chromium.app/Contents/MacOS/Chromium',
]

export function findChromeBinary(): string | null {
  const fromEnv = process.env.SA_CHROME_BIN?.trim()
  if (fromEnv) {
    if (fromEnv === 'disabled' || fromEnv === 'none') return null
    return existsSync(fromEnv) ? fromEnv : null
  }
  for (const candidate of CHROME_CANDIDATES) {
    if (existsSync(candidate)) return candidate
  }
  return null
}

function allocateEphemeralPort(): Promise<number> {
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

function sleep(ms: number): Promise<void> {
  return new Promise((r) => setTimeout(r, ms))
}

interface CdpTarget {
  type?: string
  webSocketDebuggerUrl?: string
}

interface CdpSession {
  send(method: string, params?: Record<string, unknown>): Promise<Record<string, unknown>>
  consoleLogs: PreviewConsoleLogEntry[]
  close(): Promise<void>
}

async function openCdpSession(chromeBin: string, timeoutMs = 10_000): Promise<CdpSession> {
  const debugPort = await allocateEphemeralPort()
  const userDataDir = mkdtempSync(join(tmpdir(), 'superagent-preview-cdp-'))
  const child = spawn(
    chromeBin,
    [
      '--headless=new',
      '--no-sandbox',
      '--disable-gpu',
      '--disable-dev-shm-usage',
      '--disable-extensions',
      '--no-first-run',
      '--no-default-browser-check',
      `--remote-debugging-port=${debugPort}`,
      `--user-data-dir=${userDataDir}`,
      '--window-size=1280,800',
      'about:blank',
    ],
    { stdio: 'ignore', detached: process.platform !== 'win32' },
  )

  const cleanupProcess = () => {
    try {
      if (child.pid && process.platform !== 'win32') {
        process.kill(-child.pid, 'SIGKILL')
      } else {
        child.kill('SIGKILL')
      }
    } catch {
      // Process already exited.
    }
    try {
      rmSync(userDataDir, { recursive: true, force: true })
    } catch {
      // Ignore temp dir cleanup errors.
    }
  }

  let wsUrl: string | undefined
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    if (child.exitCode !== null) break
    try {
      const res = await fetch(`http://127.0.0.1:${debugPort}/json/list`, {
        signal: AbortSignal.timeout(1000),
      })
      if (res.ok) {
        const targets = (await res.json()) as CdpTarget[]
        const page = targets.find((t) => t.type === 'page' && t.webSocketDebuggerUrl)
        if (page?.webSocketDebuggerUrl) {
          wsUrl = page.webSocketDebuggerUrl
          break
        }
      }
    } catch {
      // Wait for Chrome debugging endpoint to become ready.
    }
    await sleep(120)
  }

  if (!wsUrl) {
    cleanupProcess()
    throw new Error('headless browser failed to expose CDP debugger endpoint')
  }

  const consoleLogs: PreviewConsoleLogEntry[] = []
  let nextId = 1
  const pending = new Map<
    number,
    { resolve: (val: Record<string, unknown>) => void; reject: (err: Error) => void }
  >()

  const ws = new WebSocket(wsUrl)
  await new Promise<void>((resolveOpen, rejectOpen) => {
    const timer = setTimeout(() => rejectOpen(new Error('CDP WebSocket open timeout')), 5000)
    ws.addEventListener('open', () => {
      clearTimeout(timer)
      resolveOpen()
    })
    ws.addEventListener('error', () => {
      clearTimeout(timer)
      rejectOpen(new Error('CDP WebSocket connection failed'))
    })
  })

  ws.addEventListener('message', (ev) => {
    let msg: Record<string, unknown>
    try {
      msg = JSON.parse(String(ev.data)) as Record<string, unknown>
    } catch {
      return
    }
    if (typeof msg.id === 'number') {
      const slot = pending.get(msg.id)
      if (!slot) return
      pending.delete(msg.id)
      if (msg.error && typeof msg.error === 'object') {
        const errMsg = (msg.error as { message?: string }).message ?? 'CDP error'
        slot.reject(new Error(errMsg))
      } else {
        slot.resolve((msg.result as Record<string, unknown>) ?? {})
      }
      return
    }
    if (msg.method === 'Runtime.consoleAPICalled') {
      const p = (msg.params ?? {}) as {
        type?: string
        args?: Array<{ value?: unknown; description?: string }>
      }
      const rawType = p.type ?? 'log'
      const level: PreviewConsoleLogEntry['level'] =
        rawType === 'error' || rawType === 'assert'
          ? 'error'
          : rawType === 'warning' || rawType === 'warn'
            ? 'warn'
            : rawType === 'info'
              ? 'info'
              : 'log'
      const text = (p.args ?? [])
        .map((a) => (a.value !== undefined ? String(a.value) : (a.description ?? '')))
        .filter(Boolean)
        .join(' ')
      consoleLogs.push({ level, text, at: Date.now(), source: 'console' })
    } else if (msg.method === 'Runtime.exceptionThrown') {
      const p = (msg.params ?? {}) as {
        exceptionDetails?: { text?: string; exception?: { description?: string } }
      }
      const text =
        p.exceptionDetails?.exception?.description ??
        p.exceptionDetails?.text ??
        'Uncaught exception'
      consoleLogs.push({ level: 'error', text, at: Date.now(), source: 'exception' })
    }
  })

  const send = (method: string, params?: Record<string, unknown>) =>
    new Promise<Record<string, unknown>>((resolveSend, rejectSend) => {
      const id = nextId++
      const timer = setTimeout(() => {
        pending.delete(id)
        rejectSend(new Error(`CDP call timed out: ${method}`))
      }, 10_000)
      pending.set(id, {
        resolve: (v) => {
          clearTimeout(timer)
          resolveSend(v)
        },
        reject: (e) => {
          clearTimeout(timer)
          rejectSend(e)
        },
      })
      ws.send(JSON.stringify({ id, method, ...(params ? { params } : {}) }))
    })

  return {
    send,
    consoleLogs,
    async close() {
      try {
        ws.close()
      } catch {
        // Ignore close errors.
      }
      cleanupProcess()
    },
  }
}

async function httpFallbackInspect(url: string): Promise<{
  statusCode: number
  title: string
  htmlSnippet: string
  consoleLogs: PreviewConsoleLogEntry[]
}> {
  const res = await fetch(url, { signal: AbortSignal.timeout(8_000) })
  const html = await res.text()
  const titleMatch = html.match(/<title[^>]*>([^<]*)<\/title>/i)
  const title = titleMatch ? titleMatch[1].trim() : ''
  const consoleLogs: PreviewConsoleLogEntry[] = []
  if (res.status >= 400) {
    consoleLogs.push({
      level: 'error',
      text: `HTTP ${res.status} ${res.statusText}`,
      at: Date.now(),
      source: 'http',
    })
  }
  return {
    statusCode: res.status,
    title,
    htmlSnippet: html.slice(0, 2000),
    consoleLogs,
  }
}

export async function runPreviewScreenshot(opts: {
  url: string
  fullPage?: boolean
}): Promise<PreviewVerificationResult> {
  const norm = normalizeLoopbackUrl(opts.url)
  if (!norm.ok) throw new Error(norm.error)
  const targetUrl = norm.url
  const chromeBin = findChromeBinary()

  if (chromeBin) {
    let session: CdpSession | null = null
    try {
      session = await openCdpSession(chromeBin)
      await session.send('Page.enable')
      await session.send('Runtime.enable')
      await session.send('Emulation.setDeviceMetricsOverride', {
        width: 1280,
        height: 800,
        deviceScaleFactor: 1,
        mobile: false,
      })
      await session.send('Page.navigate', { url: targetUrl })
      await sleep(500)
      const evalRes = await session.send('Runtime.evaluate', {
        expression: 'document.title || ""',
        returnByValue: true,
      })
      const title = String(
        ((evalRes.result as { value?: unknown } | undefined)?.value ?? '') as string,
      )
      const shot = await session.send('Page.captureScreenshot', {
        format: 'png',
        ...(opts.fullPage ? { captureBeyondViewport: true } : {}),
      })
      const screenshotBase64 = typeof shot.data === 'string' ? shot.data : undefined
      const logs = [...session.consoleLogs]
      const consoleErrors = logs.filter((l) => l.level === 'error').length
      const consoleWarnings = logs.filter((l) => l.level === 'warn').length
      const verified = consoleErrors === 0
      const host = new URL(targetUrl).host
      return {
        verified,
        url: targetUrl,
        title,
        statusCode: 200,
        consoleErrors,
        consoleWarnings,
        consoleLogs: logs,
        ...(screenshotBase64 ? { screenshotBase64, screenshotMimeType: 'image/png' as const } : {}),
        verifiedAt: Date.now(),
        engine: 'cdp',
        summary: verified
          ? `Auto-verified on ${host} · ${consoleErrors} console errors`
          : `Verification found ${consoleErrors} console error(s) on ${host}`,
      }
    } catch {
      // Fall through to HTTP fallback if headless Chrome fails in this environment.
    } finally {
      await session?.close()
    }
  }

  const fb = await httpFallbackInspect(targetUrl)
  const consoleErrors = fb.consoleLogs.filter((l) => l.level === 'error').length
  const consoleWarnings = fb.consoleLogs.filter((l) => l.level === 'warn').length
  const verified = fb.statusCode >= 200 && fb.statusCode < 400 && consoleErrors === 0
  const host = new URL(targetUrl).host
  return {
    verified,
    url: targetUrl,
    title: fb.title,
    statusCode: fb.statusCode,
    consoleErrors,
    consoleWarnings,
    consoleLogs: fb.consoleLogs,
    verifiedAt: Date.now(),
    engine: 'http_fallback',
    summary: verified
      ? `Auto-verified on ${host} · ${consoleErrors} console errors · ${fb.statusCode} OK`
      : `Verification failed on ${host} · HTTP ${fb.statusCode}`,
  }
}

export async function runPreviewConsoleLogs(opts: { url: string }): Promise<{
  ok: true
  url: string
  consoleErrors: number
  consoleWarnings: number
  logs: PreviewConsoleLogEntry[]
  engine: 'cdp' | 'http_fallback'
}> {
  const result = await runPreviewScreenshot({ url: opts.url })
  return {
    ok: true,
    url: result.url,
    consoleErrors: result.consoleErrors,
    consoleWarnings: result.consoleWarnings,
    logs: result.consoleLogs,
    engine: result.engine,
  }
}

export async function runPreviewInteract(
  input: Omit<PreviewInteractInput, 'rootPath' | 'serverName'> & { url: string },
): Promise<PreviewInteractResult> {
  const norm = normalizeLoopbackUrl(input.url)
  if (!norm.ok) {
    return {
      ok: false,
      url: input.url,
      action: input.action,
      consoleErrors: 0,
      consoleLogs: [],
      engine: 'http_fallback',
      error: norm.error,
    }
  }
  const targetUrl = norm.url
  const chromeBin = findChromeBinary()

  if (chromeBin) {
    let session: CdpSession | null = null
    try {
      session = await openCdpSession(chromeBin)
      await session.send('Page.enable')
      await session.send('Runtime.enable')
      await session.send('Page.navigate', { url: targetUrl })
      await sleep(400)

      const selJson = JSON.stringify(input.selector ?? '')
      const valJson = JSON.stringify(input.value ?? '')
      let expr = ''

      switch (input.action) {
        case 'click':
          expr = `(() => {
            const el = document.querySelector(${selJson});
            if (!el) return { matched: false, title: document.title };
            el.click();
            return { matched: true, title: document.title, text: (el.textContent || '').trim().slice(0, 300) };
          })()`
          break
        case 'fill':
        case 'type':
          expr = `(() => {
            const el = document.querySelector(${selJson});
            if (!el) return { matched: false, title: document.title };
            el.focus();
            el.value = ${valJson};
            el.dispatchEvent(new Event('input', { bubbles: true }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
            return { matched: true, title: document.title, text: String(el.value || '') };
          })()`
          break
        case 'wait':
          await sleep(Math.min(Math.max(input.waitMs ?? 300, 50), 5000))
          expr = `({ matched: true, title: document.title, text: (document.body?.innerText || '').slice(0, 500) })`
          break
        case 'evaluate_text':
          expr = `(() => {
            const el = ${selJson} ? document.querySelector(${selJson}) : document.body;
            if (!el) return { matched: false, title: document.title };
            return { matched: true, title: document.title, text: (el.innerText || el.textContent || '').trim().slice(0, 2000) };
          })()`
          break
        case 'dom_snapshot':
          expr = `({ matched: true, title: document.title, text: (document.body?.innerText || '').slice(0, 1000), htmlSnippet: (document.documentElement?.outerHTML || '').slice(0, 4000) })`
          break
      }

      const res = await session.send('Runtime.evaluate', {
        expression: expr,
        returnByValue: true,
      })
      const val = ((res.result as { value?: Record<string, unknown> } | undefined)?.value ??
        {}) as Record<string, unknown>
      const logs = [...session.consoleLogs]
      const consoleErrors = logs.filter((l) => l.level === 'error').length
      return {
        ok: val.matched !== false,
        url: targetUrl,
        action: input.action,
        matched: Boolean(val.matched),
        ...(typeof val.title === 'string' ? { title: val.title } : {}),
        ...(typeof val.text === 'string' ? { text: val.text } : {}),
        ...(typeof val.htmlSnippet === 'string' ? { htmlSnippet: val.htmlSnippet } : {}),
        consoleErrors,
        consoleLogs: logs,
        engine: 'cdp',
        ...(val.matched === false ? { error: `selector not found: ${input.selector ?? ''}` } : {}),
      }
    } catch (err) {
      return {
        ok: false,
        url: targetUrl,
        action: input.action,
        consoleErrors: 0,
        consoleLogs: [],
        engine: 'cdp',
        error: err instanceof Error ? err.message : String(err),
      }
    } finally {
      await session?.close()
    }
  }

  // Fallback when headless Chrome is not available
  if (
    input.action === 'dom_snapshot' ||
    input.action === 'evaluate_text' ||
    input.action === 'wait'
  ) {
    const fb = await httpFallbackInspect(targetUrl)
    const text = fb.htmlSnippet
      .replace(/<[^>]+>/g, ' ')
      .replace(/\s+/g, ' ')
      .trim()
    return {
      ok: fb.statusCode >= 200 && fb.statusCode < 400,
      url: targetUrl,
      action: input.action,
      matched: true,
      title: fb.title,
      text: text.slice(0, 1000),
      htmlSnippet: fb.htmlSnippet,
      consoleErrors: fb.consoleLogs.filter((l) => l.level === 'error').length,
      consoleLogs: fb.consoleLogs,
      engine: 'http_fallback',
    }
  }

  return {
    ok: false,
    url: targetUrl,
    action: input.action,
    consoleErrors: 0,
    consoleLogs: [],
    engine: 'http_fallback',
    error: `interactive action "${input.action}" requires a local Chrome/Chromium binary`,
  }
}
