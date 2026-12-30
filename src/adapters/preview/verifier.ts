// Headless Chrome CDP preview verifier for `preview_screenshot`, `preview_console_logs`,
// and `preview_interact`. Uses Node's built-in `fetch` + `WebSocket` (zero extra npm deps)
// and terminates its temporary browser process group on exit.
import { spawn, type ChildProcess } from 'node:child_process'
import { access, mkdtemp, rm } from 'node:fs/promises'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import type {
  PreviewConsoleEntry,
  PreviewConsoleLogsResult,
  PreviewInteractInput,
  PreviewInteractResult,
  PreviewScreenshotResult,
} from '../../protocol/preview.ts'

export interface PreviewVerifierPort {
  screenshot(input: {
    url: string
    viewportWidth: number
    viewportHeight: number
  }): Promise<PreviewScreenshotResult>
  consoleLogs(input: { url: string }): Promise<PreviewConsoleLogsResult>
  interact(input: Omit<PreviewInteractInput, 'workspaceRoot'>): Promise<PreviewInteractResult>
}

const CHROME_CANDIDATES = [
  process.env.SA_CHROME_BIN,
  '/usr/bin/google-chrome',
  '/usr/bin/google-chrome-stable',
  '/usr/bin/chromium',
  '/usr/bin/chromium-browser',
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/Applications/Chromium.app/Contents/MacOS/Chromium',
].filter((p): p is string => Boolean(p && p.trim()))

export async function findChromeBinary(): Promise<string | null> {
  for (const candidate of CHROME_CANDIDATES) {
    try {
      await access(candidate)
      return candidate
    } catch {
      // try next candidate
    }
  }
  return null
}

async function allocateEphemeralPort(): Promise<number> {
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

function killProcessGroup(child: ChildProcess): void {
  if (child.exitCode !== null || child.signalCode !== null) return
  const pid = child.pid
  if (!pid) return
  try {
    if (process.platform !== 'win32') {
      process.kill(-pid, 'SIGTERM')
    } else {
      child.kill('SIGTERM')
    }
  } catch {
    // already exited
  }
  setTimeout(() => {
    if (child.exitCode !== null || child.signalCode !== null) return
    try {
      if (process.platform !== 'win32') {
        process.kill(-pid, 'SIGKILL')
      } else {
        child.kill('SIGKILL')
      }
    } catch {
      // ignore
    }
  }, 1500).unref()
}

interface CdpSession {
  send<T = Record<string, unknown>>(method: string, params?: Record<string, unknown>): Promise<T>
  onEvent(handler: (method: string, params: Record<string, unknown>) => void): void
  close(): Promise<void>
}

async function withChromeCdp<T>(
  fn: (cdp: CdpSession) => Promise<T>,
  opts?: { chromeBin?: string; timeoutMs?: number },
): Promise<T> {
  const chromeBin = opts?.chromeBin ?? (await findChromeBinary())
  if (!chromeBin) {
    throw new Error(
      'Headless Chrome/Chromium binary not found (set SA_CHROME_BIN or install Google Chrome)',
    )
  }
  const port = await allocateEphemeralPort()
  const userDataDir = await mkdtemp(join(tmpdir(), 'superagent-preview-cdp-'))
  const child = spawn(
    chromeBin,
    [
      '--headless=new',
      '--no-sandbox',
      '--disable-gpu',
      '--disable-dev-shm-usage',
      '--no-first-run',
      '--no-default-browser-check',
      `--remote-debugging-port=${port}`,
      `--user-data-dir=${userDataDir}`,
      'about:blank',
    ],
    {
      stdio: 'ignore',
      detached: process.platform !== 'win32',
    },
  )

  let ws: WebSocket | null = null
  try {
    const deadline = Date.now() + (opts?.timeoutMs ?? 12_000)
    let wsUrl: string | null = null
    while (Date.now() < deadline) {
      if (child.exitCode !== null) {
        throw new Error(`Chrome exited prematurely with code ${child.exitCode}`)
      }
      try {
        const res = await fetch(`http://127.0.0.1:${port}/json/list`)
        if (res.ok) {
          const targets = (await res.json()) as Array<{
            type?: string
            webSocketDebuggerUrl?: string
          }>
          const page = targets.find((t) => t.type === 'page' && t.webSocketDebuggerUrl)
          if (page?.webSocketDebuggerUrl) {
            wsUrl = page.webSocketDebuggerUrl
            break
          }
        }
      } catch {
        // retry until CDP listens
      }
      await new Promise((r) => setTimeout(r, 120))
    }
    if (!wsUrl) {
      throw new Error('Timed out waiting for headless Chrome DevTools endpoint')
    }

    const socket = new WebSocket(wsUrl)
    ws = socket
    await new Promise<void>((resolveOpen, rejectOpen) => {
      const timer = setTimeout(() => rejectOpen(new Error('CDP WebSocket open timeout')), 5000)
      socket.addEventListener('open', () => {
        clearTimeout(timer)
        resolveOpen()
      })
      socket.addEventListener('error', (err) => {
        clearTimeout(timer)
        rejectOpen(new Error(`CDP WebSocket error: ${String(err)}`))
      })
    })

    let nextId = 1
    const pending = new Map<
      number,
      { resolve: (v: Record<string, unknown>) => void; reject: (e: Error) => void }
    >()
    const listeners: Array<(method: string, params: Record<string, unknown>) => void> = []

    socket.addEventListener('message', (ev) => {
      try {
        const msg = JSON.parse(String(ev.data)) as {
          id?: number
          result?: Record<string, unknown>
          error?: { message?: string }
          method?: string
          params?: Record<string, unknown>
        }
        if (typeof msg.id === 'number') {
          const entry = pending.get(msg.id)
          if (entry) {
            pending.delete(msg.id)
            if (msg.error) {
              entry.reject(new Error(msg.error.message ?? 'CDP error'))
            } else {
              entry.resolve(msg.result ?? {})
            }
          }
        } else if (msg.method) {
          for (const listener of listeners) {
            listener(msg.method, msg.params ?? {})
          }
        }
      } catch {
        // ignore malformed frames
      }
    })

    const cdp: CdpSession = {
      send<R = Record<string, unknown>>(method: string, params?: Record<string, unknown>) {
        return new Promise<R>((resolveCmd, rejectCmd) => {
          const id = nextId++
          const timer = setTimeout(() => {
            pending.delete(id)
            rejectCmd(new Error(`CDP command timed out: ${method}`))
          }, 15_000)
          pending.set(id, {
            resolve: (v) => {
              clearTimeout(timer)
              resolveCmd(v as R)
            },
            reject: (e) => {
              clearTimeout(timer)
              rejectCmd(e)
            },
          })
          socket.send(JSON.stringify({ id, method, ...(params ? { params } : {}) }))
        })
      },
      onEvent(handler) {
        listeners.push(handler)
      },
      async close() {
        try {
          socket.close()
        } catch {
          // ignore
        }
      },
    }

    return await fn(cdp)
  } finally {
    try {
      ws?.close()
    } catch {
      // ignore
    }
    killProcessGroup(child)
    child.unref()
    try {
      await rm(userDataDir, { recursive: true, force: true })
    } catch {
      // ignore temp dir cleanup races
    }
  }
}

function mapConsoleType(type: string): PreviewConsoleEntry['level'] {
  if (type === 'error' || type === 'assert') return 'error'
  if (type === 'warning' || type === 'warn') return 'warn'
  if (type === 'info') return 'info'
  return 'log'
}

async function navigateAndCollect(
  cdp: CdpSession,
  url: string,
  viewportWidth: number,
  viewportHeight: number,
): Promise<{
  httpStatus?: number
  title: string
  consoleLogs: PreviewConsoleEntry[]
}> {
  const consoleLogs: PreviewConsoleEntry[] = []
  let mainHttpStatus: number | undefined
  let loadResolved = false
  let resolveLoad!: () => void
  const loadPromise = new Promise<void>((r) => {
    resolveLoad = r
  })

  await cdp.send('Page.enable')
  await cdp.send('Runtime.enable')
  await cdp.send('Network.enable')
  await cdp.send('Emulation.setDeviceMetricsOverride', {
    width: viewportWidth,
    height: viewportHeight,
    deviceScaleFactor: 1,
    mobile: viewportWidth <= 480,
  })

  cdp.onEvent((method, params) => {
    if (method === 'Runtime.consoleAPICalled') {
      const type = String(params.type ?? 'log')
      const args = Array.isArray(params.args) ? params.args : []
      const text = args
        .map((a) => {
          const obj = a as { value?: unknown; description?: string; type?: string }
          if (obj.value !== undefined) return String(obj.value)
          if (obj.description) return obj.description
          return obj.type ?? ''
        })
        .join(' ')
        .trim()
      if (text) {
        consoleLogs.push({ level: mapConsoleType(type), text, ts: Date.now() })
      }
    } else if (method === 'Runtime.exceptionThrown') {
      const details = params.exceptionDetails as
        | { text?: string; exception?: { description?: string } }
        | undefined
      const text = details?.exception?.description ?? details?.text ?? 'Uncaught exception'
      consoleLogs.push({ level: 'error', text, ts: Date.now(), source: 'exception' })
    } else if (method === 'Network.responseReceived') {
      const type = String(params.type ?? '')
      const resp = params.response as { status?: number; url?: string } | undefined
      if (type === 'Document' && typeof resp?.status === 'number') {
        mainHttpStatus = resp.status
      }
    } else if (method === 'Page.loadEventFired' && !loadResolved) {
      loadResolved = true
      resolveLoad()
    }
  })

  await cdp.send('Page.navigate', { url })
  let navTimer: ReturnType<typeof setTimeout> | undefined
  try {
    await Promise.race([
      loadPromise,
      new Promise<void>((r) => {
        navTimer = setTimeout(r, 8000)
        navTimer.unref()
      }),
    ])
  } finally {
    if (navTimer) clearTimeout(navTimer)
  }
  // Allow short settle window for hydration / initial console errors.
  await new Promise((r) => setTimeout(r, 350))

  const titleRes = await cdp.send<{ result?: { value?: unknown } }>('Runtime.evaluate', {
    expression: 'document.title',
    returnByValue: true,
  })
  const title = typeof titleRes.result?.value === 'string' ? titleRes.result.value : ''

  return { httpStatus: mainHttpStatus, title, consoleLogs }
}

export function createChromePreviewVerifier(opts?: { chromeBin?: string }): PreviewVerifierPort {
  return {
    async screenshot({ url, viewportWidth, viewportHeight }): Promise<PreviewScreenshotResult> {
      try {
        return await withChromeCdp(async (cdp) => {
          const { httpStatus, title, consoleLogs } = await navigateAndCollect(
            cdp,
            url,
            viewportWidth,
            viewportHeight,
          )
          const shot = await cdp.send<{ data?: string }>('Page.captureScreenshot', {
            format: 'png',
          })
          const base64 = typeof shot.data === 'string' ? shot.data : ''
          const consoleErrorCount = consoleLogs.filter((l) => l.level === 'error').length
          const consoleWarningCount = consoleLogs.filter((l) => l.level === 'warn').length
          const ok = consoleErrorCount === 0 && (httpStatus === undefined || httpStatus < 500)
          return {
            ok,
            url,
            width: viewportWidth,
            height: viewportHeight,
            ...(httpStatus !== undefined ? { httpStatus } : {}),
            title,
            consoleErrorCount,
            consoleWarningCount,
            consoleLogs,
            screenshotBase64: base64,
            screenshotDataUrl: base64 ? `data:image/png;base64,${base64}` : undefined,
            summary: `Captured ${viewportWidth}x${viewportHeight} screenshot of ${url} · ${consoleErrorCount} console errors${httpStatus ? ` · ${httpStatus}` : ''}`,
          }
        }, opts)
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err)
        return {
          ok: false,
          url,
          width: viewportWidth,
          height: viewportHeight,
          consoleErrorCount: 1,
          consoleWarningCount: 0,
          consoleLogs: [{ level: 'error', text: msg, ts: Date.now(), source: 'verifier' }],
          summary: `Verification failed for ${url}: ${msg}`,
          error: msg,
        }
      }
    },

    async consoleLogs({ url }): Promise<PreviewConsoleLogsResult> {
      try {
        return await withChromeCdp(async (cdp) => {
          const { httpStatus, consoleLogs } = await navigateAndCollect(cdp, url, 1280, 800)
          const consoleErrorCount = consoleLogs.filter((l) => l.level === 'error').length
          const consoleWarningCount = consoleLogs.filter((l) => l.level === 'warn').length
          return {
            ok: consoleErrorCount === 0 && (httpStatus === undefined || httpStatus < 500),
            url,
            ...(httpStatus !== undefined ? { httpStatus } : {}),
            consoleErrorCount,
            consoleWarningCount,
            logs: consoleLogs,
          }
        }, opts)
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err)
        return {
          ok: false,
          url,
          consoleErrorCount: 1,
          consoleWarningCount: 0,
          logs: [{ level: 'error', text: msg, ts: Date.now(), source: 'verifier' }],
          error: msg,
        }
      }
    },

    async interact(input): Promise<PreviewInteractResult> {
      const width = input.viewportWidth ?? 1280
      const height = input.viewportHeight ?? 800
      try {
        return await withChromeCdp(async (cdp) => {
          const { title, consoleLogs } = await navigateAndCollect(cdp, input.url, width, height)
          let evalExpr = ''
          const selectorJson = JSON.stringify(input.selector ?? '')
          const valueJson = JSON.stringify(input.value ?? '')

          if (input.action === 'click') {
            evalExpr = `(() => {
              const el = document.querySelector(${selectorJson});
              if (!el) return { found: false, error: 'Element not found' };
              el.click();
              return { found: true, tag: el.tagName, text: (el.textContent || '').trim().slice(0, 120) };
            })()`
          } else if (input.action === 'fill' || input.action === 'type') {
            evalExpr = `(() => {
              const el = document.querySelector(${selectorJson});
              if (!el) return { found: false, error: 'Element not found' };
              el.focus();
              if ('value' in el) {
                el.value = ${valueJson};
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
              }
              return { found: true, tag: el.tagName, value: 'value' in el ? el.value : null };
            })()`
          } else if (input.action === 'evaluate') {
            evalExpr = input.expression?.trim() || 'document.title'
          } else {
            // inspect_dom
            evalExpr = `(() => {
              const root = ${selectorJson} ? document.querySelector(${selectorJson}) : document.body;
              if (!root) return { found: false, error: 'Selector not found' };
              return {
                found: true,
                title: document.title,
                text: (root.innerText || '').trim().slice(0, 2000),
                interactiveCount: root.querySelectorAll('a,button,input,select,textarea').length,
              };
            })()`
          }

          const evalRes = await cdp.send<{
            result?: { value?: unknown }
            exceptionDetails?: { text?: string; exception?: { description?: string } }
          }>('Runtime.evaluate', {
            expression: evalExpr,
            returnByValue: true,
            awaitPromise: true,
          })

          if (evalRes.exceptionDetails) {
            const errText =
              evalRes.exceptionDetails.exception?.description ??
              evalRes.exceptionDetails.text ??
              'Interaction script error'
            consoleLogs.push({ level: 'error', text: errText, ts: Date.now(), source: 'interact' })
            return {
              ok: false,
              url: input.url,
              action: input.action,
              title,
              consoleErrorCount: consoleLogs.filter((l) => l.level === 'error').length,
              consoleLogs,
              error: errText,
            }
          }

          await new Promise((r) => setTimeout(r, 200))
          const value = evalRes.result?.value
          const foundFalse =
            value &&
            typeof value === 'object' &&
            'found' in value &&
            (value as { found?: boolean }).found === false
          const consoleErrorCount = consoleLogs.filter((l) => l.level === 'error').length
          return {
            ok: !foundFalse && consoleErrorCount === 0,
            url: input.url,
            action: input.action,
            title,
            domSummary:
              typeof value === 'string' ? value : JSON.stringify(value ?? null).slice(0, 2000),
            result: value,
            consoleErrorCount,
            consoleLogs,
            ...(foundFalse ? { error: `Selector not found: ${input.selector ?? ''}` } : {}),
          }
        }, opts)
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err)
        return {
          ok: false,
          url: input.url,
          action: input.action,
          consoleErrorCount: 1,
          consoleLogs: [{ level: 'error', text: msg, ts: Date.now(), source: 'verifier' }],
          error: msg,
        }
      }
    },
  }
}
