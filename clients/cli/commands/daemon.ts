// `superagent daemon <start|stop|restart|status|logs>`: manage the local Hub process in the background.
import { execFileSync, spawn } from 'node:child_process'
import {
  closeSync,
  constants as fsConstants,
  existsSync,
  fstatSync,
  mkdirSync,
  openSync,
  readFileSync,
  readSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  watch,
  writeFileSync,
  type FSWatcher,
  type Stats,
} from 'node:fs'
import { basename, dirname, join, resolve } from 'node:path'
import { StringDecoder } from 'node:string_decoder'
import { isMap, parse, parseDocument } from 'yaml'
import { expandHome } from '../../../src/adapters/runner/runtime.ts'
import { redactString } from '../../../src/protocol/redact.ts'
import { UsageError } from '../client.ts'
import { print } from '../format.ts'
import type { Opts } from '../options.ts'

const CLI_MAIN = resolve(import.meta.dirname, '../main.ts')
const PS_BIN = existsSync('/bin/ps') ? '/bin/ps' : existsSync('/usr/bin/ps') ? '/usr/bin/ps' : 'ps'

function isZombiePid(pid: number): boolean {
  if (process.platform === 'linux') {
    try {
      const stat = readFileSync(`/proc/${pid}/stat`, 'utf8')
      const rparen = stat.lastIndexOf(')')
      if (rparen !== -1) {
        const state = stat.slice(rparen + 1).trimStart()[0]
        return state === 'Z' || state === 'X'
      }
    } catch {
      return false
    }
    return false
  }
  if (process.platform !== 'win32') {
    try {
      const state = execFileSync(PS_BIN, ['-p', String(pid), '-o', 'state='], {
        encoding: 'utf8',
        stdio: ['ignore', 'pipe', 'ignore'],
      }).trim()
      return state.startsWith('Z')
    } catch {
      return false
    }
  }
  return false
}

export function pidAlive(pid: number): boolean {
  if (!Number.isInteger(pid) || pid <= 0) return false
  try {
    process.kill(pid, 0)
  } catch (err) {
    if (typeof err === 'object' && err !== null && 'code' in err && err.code === 'EPERM') {
      return !isZombiePid(pid)
    }
    return false
  }
  return !isZombiePid(pid)
}

function safeRealpath(p: string): string {
  try {
    return realpathSync(p)
  } catch {
    return resolve(p)
  }
}

function dirsMatch(a: string, b: string): boolean {
  return resolve(a) === resolve(b) || safeRealpath(a) === safeRealpath(b)
}

function isSuperagentToken(token: string): boolean {
  return (
    token === CLI_MAIN ||
    token.endsWith('/clients/cli/main.ts') ||
    token.endsWith('\\clients\\cli\\main.ts') ||
    basename(token) === 'superagent'
  )
}

function escapeRegExp(s: string): string {
  return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
}

export function matchesManagedHubCommandLine(cmd: string, dir: string): boolean {
  const trimmed = cmd.trim()
  if (!trimmed) return false
  const hasServe = /(?:^|\s)serve(?:\s|$)/.test(trimmed)
  const hasSuperagent =
    trimmed.includes(CLI_MAIN) ||
    trimmed.includes('clients/cli/main.ts') ||
    /(?:^|\s|\/)superagent(?:\s|$)/.test(trimmed)
  if (!hasServe || !hasSuperagent) return false
  const dirCandidates = new Set([dir, resolve(dir), safeRealpath(dir)])
  if (
    [...dirCandidates].some((d) =>
      new RegExp(`(?:^|\\s)--dir(?:=|\\s+)${escapeRegExp(d)}(?:\\s|$)`).test(trimmed),
    )
  ) {
    return true
  }
  for (const match of trimmed.matchAll(/(?:^|\s)--dir(?:=|\s+)(\S+)/g)) {
    if (dirsMatch(match[1], dir)) return true
  }
  return false
}

export type PidOwnership = 'match' | 'mismatch' | 'unknown'

export function inspectManagedHubPid(pid: number, dir: string): PidOwnership {
  if (!Number.isInteger(pid) || pid <= 0) return 'mismatch'
  if (process.platform === 'linux') {
    try {
      const raw = readFileSync(`/proc/${pid}/cmdline`, 'utf8')
      const args = raw.split('\0').filter((s) => s.length > 0)
      if (args.length === 0) return 'mismatch'
      const hasServe = args.includes('serve')
      const hasSuperagent = args.some(isSuperagentToken)
      let hasMatchingDir = false
      for (let i = 0; i < args.length; i++) {
        if (args[i] === '--dir' && typeof args[i + 1] === 'string') {
          if (dirsMatch(args[i + 1], dir)) {
            hasMatchingDir = true
            break
          }
        } else if (args[i].startsWith('--dir=')) {
          if (dirsMatch(args[i].slice('--dir='.length), dir)) {
            hasMatchingDir = true
            break
          }
        }
      }
      return hasServe && hasSuperagent && hasMatchingDir ? 'match' : 'mismatch'
    } catch (err) {
      if (typeof err === 'object' && err !== null && 'code' in err && err.code === 'ENOENT') {
        return 'mismatch'
      }
      return 'unknown'
    }
  }
  if (process.platform !== 'win32') {
    try {
      const cmd = execFileSync(PS_BIN, ['-ww', '-p', String(pid), '-o', 'command='], {
        encoding: 'utf8',
        stdio: ['ignore', 'pipe', 'ignore'],
      }).trim()
      if (!cmd) return 'mismatch'
      return matchesManagedHubCommandLine(cmd, dir) ? 'match' : 'mismatch'
    } catch {
      return 'unknown'
    }
  }
  return 'unknown'
}

export async function isManagedHubPid(pid: number, dir: string, port?: number): Promise<boolean> {
  const ownership = inspectManagedHubPid(pid, dir)
  if (ownership === 'match') return true
  if (ownership === 'mismatch') return false
  if (port !== undefined) {
    const health = await probeHealth(port)
    return health.ok && health.pid === pid
  }
  return false
}

export function readPid(pidFile: string): number | undefined {
  if (!existsSync(pidFile)) return undefined
  const n = Number(readFileSync(pidFile, 'utf8').trim())
  return Number.isInteger(n) && n > 0 ? n : undefined
}

function writePidAtomic(pidFile: string, pid: number): void {
  const tmp = `${pidFile}.tmp.${process.pid}`
  writeFileSync(tmp, `${pid}\n`)
  renameSync(tmp, pidFile)
}

function resolveHubYamlPath(dir: string): string {
  return process.env.SA_HUB_CONFIG ? expandHome(process.env.SA_HUB_CONFIG) : join(dir, 'hub.yaml')
}

export function persistHubYamlPort(hubYamlPath: string, port: number): boolean {
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new RangeError(`invalid port ${port} (must be an integer in 1-65535)`)
  }
  if (!existsSync(hubYamlPath)) return false
  const raw = readFileSync(hubYamlPath, 'utf8')
  const doc = parseDocument(raw)
  if (doc.errors.length > 0 || !isMap(doc.contents)) return false
  if (doc.get('port') === port) return false
  const mode = statSync(hubYamlPath).mode & 0o777
  doc.set('port', port)
  const tmp = `${hubYamlPath}.tmp.${process.pid}`
  try {
    writeFileSync(tmp, doc.toString(), { mode })
    renameSync(tmp, hubYamlPath)
  } catch (err) {
    rmSync(tmp, { force: true })
    throw err
  }
  return true
}

function readLogTail(logFile: string, fromByteOffset: number, maxLines = 20): string {
  try {
    const opened = openLogFileReadOnly(logFile)
    if (!opened.exists) return ''
    try {
      const { lines } = readLogTailFromFd(opened.fd, opened.size, maxLines * 2, fromByteOffset)
      return lines
        .map((l) => l.trimEnd())
        .filter((l) => l.length > 0)
        .slice(-maxLines)
        .join('\n')
    } finally {
      closeSync(opened.fd)
    }
  } catch {
    return ''
  }
}

function resolveDaemonTarget(dir: string, o: Opts): { port: number; hubUrl: string } {
  if (o.port !== undefined) {
    const port = Number(o.port)
    if (!Number.isInteger(port) || port < 1 || port > 65535) {
      throw new UsageError(`invalid --port ${o.port} (must be 1-65535)`)
    }
    return { port, hubUrl: `http://127.0.0.1:${port}` }
  }
  if (process.env.PORT !== undefined && process.env.PORT !== '') {
    const port = Number(process.env.PORT)
    if (Number.isInteger(port) && port >= 1 && port <= 65535) {
      return { port, hubUrl: `http://127.0.0.1:${port}` }
    }
  }
  const hubYamlPath = resolveHubYamlPath(dir)
  if (existsSync(hubYamlPath)) {
    try {
      const parsed = parse(readFileSync(hubYamlPath, 'utf8')) as { port?: unknown } | null
      const p = Number(parsed?.port)
      if (Number.isInteger(p) && p >= 1 && p <= 65535) {
        return { port: p, hubUrl: `http://127.0.0.1:${p}` }
      }
    } catch {
      // Let `serve` report YAML syntax errors during startup.
    }
  }
  return { port: 8787, hubUrl: 'http://127.0.0.1:8787' }
}

export type HealthProbe =
  | { ok: true; pid?: number; mainSessionStatus?: string; degradedReasons?: string[] }
  | { ok: false; occupiedByOther?: boolean }

async function probeHealthOnHost(
  host: string,
  port: number,
  timeoutMs: number,
): Promise<HealthProbe & { timedOut?: boolean }> {
  try {
    const res = await fetch(`http://${host}:${port}/api/v1/health`, {
      signal: AbortSignal.timeout(timeoutMs),
    })
    if (res.ok) {
      try {
        const body = (await res.json()) as {
          service?: unknown
          ok?: unknown
          pid?: unknown
          mainSessionStatus?: unknown
          degradedReasons?: unknown
        }
        if (body?.service === 'superagent-hub' && body?.ok === true) {
          const degradedReasons = Array.isArray(body.degradedReasons)
            ? body.degradedReasons.filter((r): r is string => typeof r === 'string')
            : undefined
          return {
            ok: true,
            ...(typeof body.pid === 'number' ? { pid: body.pid } : {}),
            ...(typeof body.mainSessionStatus === 'string'
              ? { mainSessionStatus: body.mainSessionStatus }
              : {}),
            ...(degradedReasons ? { degradedReasons } : {}),
          }
        }
      } catch {
        // Non-JSON 200 response from another service.
      }
    }
    return { ok: false, occupiedByOther: true }
  } catch (err) {
    const timedOut =
      err instanceof Error && (err.name === 'TimeoutError' || err.name === 'AbortError')
    return timedOut ? { ok: false, timedOut: true } : { ok: false }
  }
}

export async function probeHealth(port: number, timeoutMs = 500): Promise<HealthProbe> {
  const ipv4 = await probeHealthOnHost('127.0.0.1', port, timeoutMs)
  if (ipv4.ok) return ipv4
  if (ipv4.occupiedByOther) return { ok: false, occupiedByOther: true }
  if (ipv4.timedOut) return { ok: false }
  const ipv6 = await probeHealthOnHost('[::1]', port, timeoutMs)
  if (ipv6.ok) return ipv6
  if (ipv6.occupiedByOther) return { ok: false, occupiedByOther: true }
  return { ok: false }
}

export async function stopManaged(
  pidFile: string,
  dir: string,
  opts?: { port?: number },
): Promise<{ stopped: true; wasRunning: boolean; pid?: number }> {
  const pid = readPid(pidFile)
  if (pid === undefined || !pidAlive(pid)) {
    if (existsSync(pidFile)) rmSync(pidFile, { force: true })
    return { stopped: true, wasRunning: false }
  }
  const owned = await isManagedHubPid(pid, dir, opts?.port)
  if (!owned) {
    throw new Error(
      `refusing to stop pid ${pid} from ${pidFile}: process does not appear to be a SuperAgent hub for ${dir}`,
    )
  }
  process.kill(pid, 'SIGTERM')
  const deadline = Date.now() + 5000
  while (Date.now() < deadline && pidAlive(pid)) {
    await new Promise((r) => setTimeout(r, 50))
  }
  if (pidAlive(pid)) {
    throw new Error(`hub (pid ${pid}) did not exit within 5s`)
  }
  rmSync(pidFile, { force: true })
  return { stopped: true, wasRunning: true, pid }
}

export interface StartResult {
  running: true
  pid?: number
  alreadyRunning: boolean
  managed: boolean
  external: boolean
  port: number
  hubUrl: string
  dir: string
  logFile: string
  mainSessionStatus?: string
  degradedReasons?: string[]
}

export async function startDaemon(
  o: Pick<Opts, 'port'>,
  dir: string,
  pidFile: string,
  logFile: string,
): Promise<StartResult> {
  const { port, hubUrl } = resolveDaemonTarget(dir, o as Opts)

  const existing = readPid(pidFile)
  if (existing !== undefined && pidAlive(existing)) {
    const existingProbe = await probeHealth(port, 2000)
    if (!existingProbe.ok || existingProbe.pid !== existing) {
      const detail =
        existingProbe.ok && existingProbe.pid !== undefined
          ? `port ${port} is served by a different hub (pid ${existingProbe.pid})`
          : `it is not responding on port ${port} (port mismatch)`
      throw new Error(
        `managed hub (pid ${existing}) is already running for ${dir}, but ${detail}; run \`superagent daemon restart --dir ${dir} --port ${port}\` or \`superagent daemon stop --dir ${dir}\` first`,
      )
    }
    return {
      running: true,
      pid: existing,
      alreadyRunning: true,
      managed: true,
      external: false,
      port,
      hubUrl,
      dir,
      logFile,
      ...(existingProbe.mainSessionStatus
        ? { mainSessionStatus: existingProbe.mainSessionStatus }
        : {}),
      ...(existingProbe.degradedReasons ? { degradedReasons: existingProbe.degradedReasons } : {}),
    }
  }
  if (existsSync(pidFile)) rmSync(pidFile, { force: true })

  const preProbe = await probeHealth(port)
  if (preProbe.ok) {
    return {
      running: true,
      ...(preProbe.pid !== undefined ? { pid: preProbe.pid } : {}),
      alreadyRunning: true,
      managed: false,
      external: true,
      port,
      hubUrl,
      dir,
      logFile,
      ...(preProbe.mainSessionStatus ? { mainSessionStatus: preProbe.mainSessionStatus } : {}),
      ...(preProbe.degradedReasons ? { degradedReasons: preProbe.degradedReasons } : {}),
    }
  }
  if (preProbe.occupiedByOther) {
    throw new Error(`port ${port} is already in use by another service (not SuperAgent)`)
  }

  const hubYaml = join(dir, 'hub.yaml')
  if (!existsSync(hubYaml) && !process.env.SA_HUB_CONFIG && !process.env.SA_ADMIN) {
    throw new Error(`${hubYaml} not found — run \`superagent init\` first`)
  }

  mkdirSync(dir, { recursive: true })
  const startOffset = existsSync(logFile) ? statSync(logFile).size : 0
  const logFd = openSync(logFile, 'a')
  const childArgs = [
    '--no-warnings',
    CLI_MAIN,
    'serve',
    '--dir',
    dir,
    ...(o.port ? ['--port', o.port] : []),
  ]
  const child = spawn(process.execPath, childArgs, {
    detached: true,
    stdio: ['ignore', logFd, logFd],
    env: process.env,
  })
  closeSync(logFd)
  if (!child.pid) throw new Error('failed to spawn hub daemon')
  writePidAtomic(pidFile, child.pid)
  child.unref()

  const rawTimeout = Number(process.env.SA_DAEMON_START_TIMEOUT_MS ?? 15000)
  const timeoutMs = Number.isFinite(rawTimeout) && rawTimeout > 0 ? rawTimeout : 15000
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    if (!pidAlive(child.pid)) {
      rmSync(pidFile, { force: true })
      const tail = readLogTail(logFile, startOffset)
      throw new Error(
        tail
          ? `hub exited during startup:\n${tail}`
          : `hub exited immediately after start — check ${logFile}`,
      )
    }
    const probe = await probeHealth(port, 400)
    if (probe.ok) {
      if (o.port !== undefined) {
        const hubYamlPath = resolveHubYamlPath(dir)
        try {
          persistHubYamlPort(hubYamlPath, port)
        } catch (err) {
          const msg = err instanceof Error ? err.message : String(err)
          console.error(`warning: failed to persist port ${port} to ${hubYamlPath}: ${msg}`)
        }
      }
      return {
        running: true,
        pid: child.pid,
        alreadyRunning: false,
        managed: true,
        external: false,
        port,
        hubUrl,
        dir,
        logFile,
        ...(probe.mainSessionStatus ? { mainSessionStatus: probe.mainSessionStatus } : {}),
        ...(probe.degradedReasons ? { degradedReasons: probe.degradedReasons } : {}),
      }
    }
    await new Promise((r) => setTimeout(r, 100))
  }

  if (pidAlive(child.pid)) {
    try {
      process.kill(child.pid, 'SIGTERM')
    } catch {
      // Ignore already exited.
    }
  }
  rmSync(pidFile, { force: true })
  const tail = readLogTail(logFile, startOffset)
  throw new Error(
    tail
      ? `hub did not become healthy on ${hubUrl} within ${timeoutMs}ms:\n${tail}`
      : `hub did not become healthy on ${hubUrl} within ${timeoutMs}ms — check ${logFile}`,
  )
}

const DEFAULT_LOG_TAIL_LINES = 100
const LOG_READ_CHUNK_BYTES = 64 * 1024

function parseTailLines(raw: string | undefined, defaultLines = DEFAULT_LOG_TAIL_LINES): number {
  if (raw === undefined) return defaultLines
  const trimmed = raw.trim()
  if (!/^\d+$/.test(trimmed)) {
    throw new UsageError(`invalid --tail "${raw}" (must be a positive integer)`)
  }
  const n = Number(trimmed)
  if (!Number.isSafeInteger(n) || n < 1) {
    throw new UsageError(`invalid --tail "${raw}" (must be a positive integer)`)
  }
  return n
}

function errorCode(err: unknown): string | undefined {
  return typeof err === 'object' && err !== null && 'code' in err && typeof err.code === 'string'
    ? err.code
    : undefined
}

interface OpenLogFileHandle {
  exists: true
  fd: number
  size: number
  ino: number
  dev: number
}

type OpenedLogFile = OpenLogFileHandle | { exists: false }

function openLogFileReadOnly(logFile: string): OpenedLogFile {
  const flags = fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0) | (fsConstants.O_NONBLOCK ?? 0)
  let fd: number
  try {
    fd = openSync(logFile, flags)
  } catch (err) {
    const code = errorCode(err)
    if (code === 'ENOENT') return { exists: false }
    if (code === 'ELOOP') {
      throw new Error(`refusing to read symlinked log file ${logFile}`)
    }
    if (code === 'EISDIR') {
      throw new Error(`log path ${logFile} is not a regular file`)
    }
    throw err
  }
  let st: Stats
  try {
    st = fstatSync(fd)
  } catch (err) {
    closeSync(fd)
    throw err
  }
  if (!st.isFile()) {
    closeSync(fd)
    throw new Error(`log path ${logFile} is not a regular file`)
  }
  return { exists: true, fd, size: st.size, ino: st.ino, dev: st.dev }
}

function readExactAt(fd: number, buf: Buffer, offset: number, length: number): number {
  let total = 0
  while (total < length) {
    const n = readSync(fd, buf, total, length - total, offset + total)
    if (n <= 0) break
    total += n
  }
  return total
}

function readLogTailFromFd(
  fd: number,
  fileSize: number,
  tailLines: number,
  minOffset = 0,
): { lines: string[]; content: string; truncated: boolean } {
  const startBound = minOffset > 0 && minOffset < fileSize ? minOffset : 0
  if (fileSize <= startBound) {
    return { lines: [], content: '', truncated: false }
  }

  let pos = fileSize
  let newlineCount = 0
  let skippedTrailingNewline = false
  let truncated = false
  const chunks: Buffer[] = []

  while (pos > startBound) {
    const toRead = Math.min(LOG_READ_CHUNK_BYTES, pos - startBound)
    const chunkStart = pos - toRead
    const buf = Buffer.allocUnsafe(toRead)
    const n = readExactAt(fd, buf, chunkStart, toRead)
    if (n <= 0) break
    const slice = n < toRead ? buf.subarray(0, n) : buf

    let cutIndex = -1
    let i = slice.length - 1
    if (!skippedTrailingNewline) {
      skippedTrailingNewline = true
      if (slice[i] === 0x0a) {
        i--
      }
    }
    for (; i >= 0; i--) {
      if (slice[i] === 0x0a) {
        newlineCount++
        if (newlineCount === tailLines) {
          cutIndex = i + 1
          truncated = true
          break
        }
      }
    }

    if (cutIndex !== -1) {
      if (cutIndex < slice.length) {
        chunks.push(slice.subarray(cutIndex))
      }
      break
    }
    chunks.push(slice)
    pos = chunkStart
  }

  chunks.reverse()
  const raw = Buffer.concat(chunks).toString('utf8')
  if (raw.length === 0) {
    return { lines: [], content: '', truncated }
  }
  const normalized = raw.endsWith('\r\n')
    ? raw.slice(0, -2)
    : raw.endsWith('\n')
      ? raw.slice(0, -1)
      : raw
  const lines = normalized.split(/\r?\n/).map((line) => redactString(line, 0))
  const content = lines.length > 0 ? `${lines.join('\n')}\n` : ''
  return { lines, content, truncated }
}

async function followLogFile(logFile: string, initial: OpenLogFileHandle): Promise<number> {
  let fd: number | null = initial.fd
  let offset = initial.size
  let currentIno = initial.ino
  let currentDev = initial.dev
  let decoder = new StringDecoder('utf8')
  let pendingLine = ''
  let reading = false
  let closed = false
  const readBuf = Buffer.allocUnsafe(LOG_READ_CHUNK_BYTES)

  const emitChunk = (chunk: string) => {
    if (!chunk) return
    pendingLine += chunk
    let nl = pendingLine.indexOf('\n')
    while (nl !== -1) {
      const line = pendingLine.slice(0, nl)
      pendingLine = pendingLine.slice(nl + 1)
      const trimmedCr = line.endsWith('\r') ? line.slice(0, -1) : line
      process.stdout.write(`${redactString(trimmedCr, 0)}\n`)
      nl = pendingLine.indexOf('\n')
    }
    if (pendingLine.length > LOG_READ_CHUNK_BYTES) {
      process.stdout.write(redactString(pendingLine, 0))
      pendingLine = ''
    }
  }

  const flushDecoder = () => {
    const tail = decoder.end()
    if (tail) pendingLine += tail
    if (pendingLine.length > 0) {
      process.stdout.write(redactString(pendingLine, 0))
      pendingLine = ''
    }
    decoder = new StringDecoder('utf8')
  }

  const drainFd = (activeFd: number) => {
    const st = fstatSync(activeFd)
    if (st.size < offset) {
      flushDecoder()
      offset = 0
    }
    while (offset < st.size) {
      const toRead = Math.min(LOG_READ_CHUNK_BYTES, st.size - offset)
      const n = readSync(activeFd, readBuf, 0, toRead, offset)
      if (n <= 0) break
      offset += n
      emitChunk(decoder.write(readBuf.subarray(0, n)))
    }
  }

  const drain = () => {
    if (reading || closed) return
    reading = true
    try {
      if (fd !== null) {
        drainFd(fd)
      }
      const reopened = openLogFileReadOnly(logFile)
      if (!reopened.exists) return
      if (fd === null || reopened.ino !== currentIno || reopened.dev !== currentDev) {
        if (fd !== null) {
          try {
            drainFd(fd)
          } catch {
            // Ignore errors draining the rotated-away file descriptor.
          }
          flushDecoder()
          try {
            closeSync(fd)
          } catch {
            // Ignore close errors.
          }
        }
        fd = reopened.fd
        currentIno = reopened.ino
        currentDev = reopened.dev
        offset = 0
        decoder = new StringDecoder('utf8')
        pendingLine = ''
        drainFd(fd)
      } else {
        closeSync(reopened.fd)
      }
    } catch {
      // Ignore transient read errors or refused symlink swaps while following.
    } finally {
      reading = false
    }
  }

  return new Promise<number>((resolveExit) => {
    let watcher: FSWatcher | undefined

    const cleanup = (exitCode: number) => {
      if (closed) return
      closed = true
      clearInterval(timer)
      if (watcher) {
        try {
          watcher.close()
        } catch {
          // Ignore watcher close errors.
        }
      }
      flushDecoder()
      if (fd !== null) {
        try {
          closeSync(fd)
        } catch {
          // Ignore close errors.
        }
        fd = null
      }
      process.off('SIGINT', onSigInt)
      process.off('SIGTERM', onSigTerm)
      resolveExit(exitCode)
    }

    const onSigInt = () => cleanup(130)
    const onSigTerm = () => cleanup(143)

    process.once('SIGINT', onSigInt)
    process.once('SIGTERM', onSigTerm)

    const logBaseName = basename(logFile)
    try {
      watcher = watch(dirname(logFile), (_event, filename) => {
        if (filename === null || filename === logBaseName) {
          drain()
        }
      })
      watcher.on('error', () => {
        // Fallback polling interval continues draining updates.
      })
    } catch {
      // Fallback polling interval handles environments without fs.watch support.
    }

    const timer = setInterval(() => drain(), 100)
  })
}

export async function daemon(o: Opts, rest: string[]): Promise<number> {
  const [sub, ...extra] = rest
  if (!sub || extra.length > 0 || !['start', 'stop', 'restart', 'status', 'logs'].includes(sub)) {
    throw new UsageError(
      'superagent daemon <start|stop|restart|status|logs> [--dir ~/.superagent] [--port <port>]',
    )
  }
  const dir = expandHome(o.dir ?? '~/.superagent')
  const resolvedDir = resolve(dir)
  const pidFile = join(dir, 'hub.pid')
  const logFile = join(dir, 'hub.log')

  if (sub === 'logs') {
    if (o.json && o.follow) {
      throw new UsageError('`superagent daemon logs --follow` cannot be combined with `--json`')
    }
    const tailLines = parseTailLines(o.tail, DEFAULT_LOG_TAIL_LINES)
    const resolvedLogFile = join(resolvedDir, 'hub.log')
    const opened = openLogFileReadOnly(resolvedLogFile)
    if (!opened.exists) {
      if (o.json) {
        print({
          logFile: resolvedLogFile,
          exists: false,
          lines: [],
          content: '',
          truncated: false,
        })
        return 1
      }
      const startCmd = o.dir ? `superagent daemon start --dir ${dir}` : 'superagent daemon start'
      console.error(
        `hub log not found at ${resolvedLogFile}; start the background daemon with \`${startCmd}\` (foreground \`superagent serve\` writes logs to its own terminal)`,
      )
      return 1
    }

    let transferredToFollow = false
    try {
      const { lines, content, truncated } = readLogTailFromFd(opened.fd, opened.size, tailLines)
      if (o.json) {
        print({
          logFile: resolvedLogFile,
          exists: true,
          lines,
          content,
          truncated,
        })
        return 0
      }
      if (content.length > 0) {
        process.stdout.write(content)
      }
      if (o.follow) {
        transferredToFollow = true
        return await followLogFile(resolvedLogFile, opened)
      }
      return 0
    } finally {
      if (!transferredToFollow) {
        closeSync(opened.fd)
      }
    }
  }

  if (sub === 'status') {
    const { port, hubUrl } = resolveDaemonTarget(dir, o)
    const pid = readPid(pidFile)
    const managed = pid !== undefined && pidAlive(pid)
    if (!managed && existsSync(pidFile)) rmSync(pidFile, { force: true })
    const health = await probeHealth(port)
    const running = managed || health.ok
    const external = !managed && health.ok
    const effectivePid = managed ? pid : health.ok ? health.pid : undefined
    if (o.json) {
      print({
        running,
        managed,
        external,
        ...(effectivePid !== undefined ? { pid: effectivePid } : {}),
        port,
        hubUrl,
        dir,
        logFile: external ? null : logFile,
        ...(health.ok && health.mainSessionStatus
          ? { mainSessionStatus: health.mainSessionStatus }
          : {}),
        ...(health.ok && health.degradedReasons ? { degradedReasons: health.degradedReasons } : {}),
      })
      return running ? 0 : 1
    }
    if (running) {
      if (external) {
        console.log(
          `external hub is running on ${hubUrl} (${effectivePid !== undefined ? `pid ${effectivePid}, ` : ''}foreground \`superagent serve\` writes logs to its own terminal)`,
        )
      } else {
        console.log(
          `hub is running on ${hubUrl} (${effectivePid !== undefined ? `pid ${effectivePid}, ` : ''}log: ${logFile})`,
        )
      }
    } else {
      console.log(`hub is stopped (dir: ${dir})`)
    }
    return running ? 0 : 1
  }

  if (sub === 'stop') {
    const { port, hubUrl } = resolveDaemonTarget(dir, o)
    const res = await stopManaged(pidFile, dir, { port })
    if (!res.wasRunning) {
      const health = await probeHealth(port)
      if (health.ok) {
        const externalRes = {
          stopped: false,
          wasRunning: false,
          external: true,
          running: true,
          ...(health.pid !== undefined ? { pid: health.pid } : {}),
          port,
          hubUrl,
          dir,
        }
        if (o.json) {
          print(externalRes)
          return 1
        }
        console.error(
          `external hub is still running on ${hubUrl}${health.pid !== undefined ? ` (pid ${health.pid})` : ''}; stop it manually from the terminal where it was started`,
        )
        return 1
      }
    }
    if (o.json) return print({ ...res, external: false })
    console.log(res.wasRunning ? `stopped hub (pid ${res.pid})` : 'hub is not running')
    return 0
  }

  if (sub === 'restart') {
    const { port, hubUrl } = resolveDaemonTarget(dir, o)
    const existingPid = readPid(pidFile)
    const existingAlive = existingPid !== undefined && pidAlive(existingPid)
    const preProbe = await probeHealth(port, 1000)
    if (preProbe.ok && (!existingAlive || preProbe.pid !== existingPid)) {
      const payload = {
        running: true,
        ...(preProbe.pid !== undefined ? { pid: preProbe.pid } : {}),
        alreadyRunning: true,
        managed: false,
        external: true,
        restarted: false,
        port,
        hubUrl,
        dir,
        logFile,
        ...(preProbe.mainSessionStatus ? { mainSessionStatus: preProbe.mainSessionStatus } : {}),
        ...(preProbe.degradedReasons ? { degradedReasons: preProbe.degradedReasons } : {}),
      }
      if (o.json) {
        print(payload)
        return 1
      }
      console.error(
        `cannot restart external hub on ${hubUrl}${preProbe.pid !== undefined ? ` (pid ${preProbe.pid})` : ''}; stop it manually and re-run \`superagent daemon start\``,
      )
      return 1
    }
    if (!preProbe.ok && preProbe.occupiedByOther) {
      throw new Error(`port ${port} is already in use by another service (not SuperAgent)`)
    }
    await stopManaged(pidFile, dir, { port })
    const started = await startDaemon(o, dir, pidFile, logFile)
    const restarted = !started.external
    const payload = { ...started, restarted }
    if (o.json) {
      print(payload)
      return restarted ? 0 : 1
    }
    if (started.external) {
      console.error(
        `cannot restart external hub on ${started.hubUrl}${started.pid !== undefined ? ` (pid ${started.pid})` : ''}; stop it manually and re-run \`superagent daemon start\``,
      )
      return 1
    }
    console.log(
      `restarted hub in background on ${started.hubUrl} (pid ${started.pid}, log: ${logFile})`,
    )
    return 0
  }

  // sub === 'start'
  const started = await startDaemon(o, dir, pidFile, logFile)
  if (o.json) return print(started)
  if (started.alreadyRunning) {
    console.log(
      started.external
        ? `hub is already running externally on ${started.hubUrl}`
        : `hub is already running on ${started.hubUrl} (pid ${started.pid}, log: ${logFile})`,
    )
  } else {
    console.log(
      `started hub in background on ${started.hubUrl} (pid ${started.pid}, log: ${logFile})`,
    )
  }
  return 0
}
