// Multi-source `sa-plugin` v1 installer with two-phase Preview -> Confirm -> Execute,
// cross-platform `install.json` dev linking (`mode: 'link'`), staging pre-build,
// atomic hot-swap with `.backup` rollback, and persistent `install.log`.
// Zero `hub` imports so adapters, CLI, and API stay cleanly layered (ADR-0001).
import { execFile } from 'node:child_process'
import { createHash } from 'node:crypto'
import { createReadStream } from 'node:fs'
import {
  access,
  appendFile,
  copyFile,
  cp,
  lstat,
  mkdir,
  open,
  readdir,
  realpath,
  rename,
  rm,
  stat,
  writeFile,
} from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { isAbsolute, join, posix, relative, resolve, sep } from 'node:path'
import { createGunzip } from 'node:zlib'
import { expandHome } from '../../../config/path.ts'
import type {
  InstalledPluginManifest,
  IntegrationTestResult,
  PluginInstallMetadata,
  PluginInstallMode,
  PluginInstallResult,
  PluginInstallSourceSpec,
  PluginLogsResult,
  PluginPrerequisiteStatus,
  PluginPreviewResult,
  PluginRemoveResult,
  PluginStepExecutionLog,
} from '../../../domain/integration.ts'
import {
  SA_EXT_PROTOCOL_VERSION,
  parseHealthCheckResult,
  parseInitializeResult,
} from '../../../protocol/extension.ts'
import { PluginProcessClient } from './client.ts'
import {
  loadPluginManifestAsync,
  readPluginInstallMetadataAsync,
  resolvePluginEntryDir,
} from './discovery.ts'
import {
  checkPluginCompatibility,
  probePrerequisites,
  probePrerequisitesAsync,
  type PrerequisiteExecFn,
} from './prerequisites.ts'

const SAFE_GITHUB_SEGMENT_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$/
const SAFE_REF_RE = /^[A-Za-z0-9._/-]{1,120}$/
const SAFE_NPM_SPEC_RE = /^(?:@[a-z0-9._-]+\/)?[a-z0-9._-]+(?:@[A-Za-z0-9._+-]+)?$/i
const DEFAULT_STEP_TIMEOUT_SEC = 180
const DEFAULT_LOG_TAIL_BYTES = 16 * 1024
const SKIP_CHECKSUM_NAMES = new Set(['install.json', 'install.log', '.git', 'node_modules'])
const COPY_SKIP_NAMES = new Set(['.git', 'install.json', 'install.log'])
const DEFAULT_MAX_ARCHIVE_UNCOMPRESSED_BYTES = 128 * 1024 * 1024
const MAX_TAR_METADATA_BYTES = 1 * 1024 * 1024
const DISALLOWED_GLOBAL_PAX_KEYS = new Set(['size', 'path', 'linkpath'])

class ArchiveValidationError extends Error {}

function isTarballPath(p: string): boolean {
  const lower = p.toLowerCase()
  return lower.endsWith('.tgz') || lower.endsWith('.tar.gz')
}

export function parsePluginSourceSpec(
  rawInput: string,
  refOverride?: string,
): PluginInstallSourceSpec {
  const raw = rawInput.trim()
  if (!raw) throw new Error('plugin source is required')

  if (raw.startsWith('github:')) {
    const body = raw.slice('github:'.length).trim()
    if (!body) throw new Error(`invalid github plugin source "${raw}"`)
    const colonIdx = body.indexOf(':')
    const repoPart = colonIdx >= 0 ? body.slice(0, colonIdx) : body
    const rawSubdir = colonIdx >= 0 ? body.slice(colonIdx + 1).trim() : undefined

    const atIdx = repoPart.indexOf('@')
    const slug = (atIdx >= 0 ? repoPart.slice(0, atIdx) : repoPart).trim()
    const inlineRef = atIdx >= 0 ? repoPart.slice(atIdx + 1).trim() : undefined
    const ref = refOverride?.trim() || inlineRef || undefined

    const parts = slug.split('/')
    if (
      parts.length !== 2 ||
      !SAFE_GITHUB_SEGMENT_RE.test(parts[0]) ||
      !SAFE_GITHUB_SEGMENT_RE.test(parts[1])
    ) {
      throw new Error(
        `invalid github repository "${slug}" (expected github:owner/repo[@ref][:subdir])`,
      )
    }
    if (ref && (!SAFE_REF_RE.test(ref) || ref.includes('..') || ref.startsWith('-'))) {
      throw new Error(`invalid git ref "${ref}"`)
    }
    let subdir: string | undefined
    if (rawSubdir) {
      const normalized = posix.normalize(rawSubdir).replace(/^\/+/, '').replace(/\/+$/, '')
      if (
        !normalized ||
        normalized === '.' ||
        normalized === '..' ||
        normalized.startsWith('../') ||
        normalized.includes('/../')
      ) {
        throw new Error(`invalid github subdir "${rawSubdir}"`)
      }
      subdir = normalized
    }
    return {
      kind: 'github',
      raw,
      owner: parts[0],
      repo: parts[1].replace(/\.git$/i, ''),
      ...(ref ? { ref } : {}),
      ...(subdir ? { subdir } : {}),
    }
  }

  if (raw.startsWith('npm:')) {
    const packageSpec = raw.slice('npm:'.length).trim()
    if (!packageSpec || !SAFE_NPM_SPEC_RE.test(packageSpec)) {
      throw new Error(`invalid npm package spec "${packageSpec}"`)
    }
    return { kind: 'npm', raw, packageSpec }
  }

  const expanded = resolve(expandHome(raw))
  if (isTarballPath(expanded)) {
    return { kind: 'tarball', raw, path: expanded }
  }
  return { kind: 'local', raw, path: expanded }
}

async function pathExists(p: string): Promise<boolean> {
  try {
    await access(p)
    return true
  } catch {
    return false
  }
}

async function isDirectory(p: string): Promise<boolean> {
  try {
    return (await stat(p)).isDirectory()
  } catch {
    return false
  }
}

async function isFile(p: string): Promise<boolean> {
  try {
    return (await stat(p)).isFile()
  } catch {
    return false
  }
}

export async function computePluginChecksum(dir: string): Promise<string> {
  const hash = createHash('sha256')
  const walk = async (cur: string, relBase: string): Promise<void> => {
    const entries = (await readdir(cur)).sort((a, b) => a.localeCompare(b))
    for (const name of entries) {
      if (SKIP_CHECKSUM_NAMES.has(name)) continue
      const full = join(cur, name)
      const rel = relBase ? `${relBase}/${name}` : name
      const st = await lstat(full)
      if (st.isSymbolicLink()) {
        throw new Error(`plugin contains disallowed symbolic link: ${rel}`)
      }
      if (st.isDirectory()) {
        hash.update(`D:${rel}\0`)
        await walk(full, rel)
      } else if (st.isFile()) {
        hash.update(`F:${rel}\0`)
        for await (const chunk of createReadStream(full)) {
          hash.update(chunk)
        }
        hash.update('\0')
      } else {
        throw new Error(`plugin contains unsupported non-regular file: ${rel}`)
      }
    }
  }
  await walk(dir, '')
  return `sha256:${hash.digest('hex')}`
}

async function assertNoSymlinks(dir: string, skipNames?: ReadonlySet<string>): Promise<void> {
  const walk = async (cur: string, relBase: string): Promise<void> => {
    const entries = await readdir(cur)
    for (const name of entries) {
      if (skipNames?.has(name)) continue
      const full = join(cur, name)
      const rel = relBase ? `${relBase}/${name}` : name
      const st = await lstat(full)
      if (st.isSymbolicLink()) {
        throw new Error(`plugin contains disallowed symbolic link: ${rel}`)
      }
      if (st.isDirectory()) {
        await walk(full, rel)
      } else if (!st.isFile()) {
        throw new Error(`plugin contains unsupported non-regular file: ${rel}`)
      }
    }
  }
  await walk(dir, '')
}

function readTarString(buf: Buffer, start: number, len: number): string {
  let end = start
  const limit = start + len
  while (end < limit && buf[end] !== 0) end += 1
  return buf.subarray(start, end).toString('utf8')
}

function readTarNumber(buf: Buffer, start: number, len: number): number {
  if ((buf[start] & 0x80) !== 0) {
    // GNU base-256 big-endian encoding
    if ((buf[start] & 0x40) !== 0) return Number.NaN // negative sizes are invalid
    let value = buf[start] & 0x7f
    for (let i = start + 1; i < start + len; i += 1) {
      value = value * 256 + buf[i]
      if (!Number.isSafeInteger(value)) return Number.NaN
    }
    return value
  }
  const raw = readTarString(buf, start, len).trim()
  if (!raw) return 0
  if (!/^[0-7]+$/.test(raw)) return Number.NaN
  return Number.parseInt(raw, 8)
}

function isZeroTarBlock(buf: Buffer, offset: number): boolean {
  for (let i = 0; i < 512; i += 1) {
    if (buf[offset + i] !== 0) return false
  }
  return true
}

function verifyTarHeaderChecksum(buf: Buffer, offset: number): boolean {
  const expected = readTarNumber(buf, offset + 148, 8)
  if (!Number.isFinite(expected)) return false
  let unsignedSum = 0
  let signedSum = 0
  for (let i = 0; i < 512; i += 1) {
    const byte = i >= 148 && i < 156 ? 0x20 : buf[offset + i]
    unsignedSum += byte
    signedSum += byte > 127 ? byte - 256 : byte
  }
  return unsignedSum === expected || signedSum === expected
}

function parsePaxRecords(archivePath: string, data: Buffer): Map<string, string> {
  const out = new Map<string, string>()
  let pos = 0
  while (pos < data.length) {
    const spaceIdx = data.indexOf(0x20, pos)
    if (spaceIdx <= pos) {
      throw new ArchiveValidationError(
        `archive "${archivePath}" contains malformed PAX extended header`,
      )
    }
    const lenStr = data.subarray(pos, spaceIdx).toString('ascii')
    if (!/^\d+$/.test(lenStr)) {
      throw new ArchiveValidationError(
        `archive "${archivePath}" contains malformed PAX record length`,
      )
    }
    const recLen = Number.parseInt(lenStr, 10)
    const minLen = spaceIdx - pos + 2
    if (!Number.isSafeInteger(recLen) || recLen < minLen || pos + recLen > data.length) {
      throw new ArchiveValidationError(
        `archive "${archivePath}" contains invalid PAX record length`,
      )
    }
    if (data[pos + recLen - 1] !== 0x0a) {
      throw new ArchiveValidationError(`archive "${archivePath}" contains unterminated PAX record`)
    }
    const record = data.subarray(spaceIdx + 1, pos + recLen - 1).toString('utf8')
    const eqIdx = record.indexOf('=')
    if (eqIdx <= 0) {
      throw new ArchiveValidationError(
        `archive "${archivePath}" contains malformed PAX record entry`,
      )
    }
    out.set(record.slice(0, eqIdx), record.slice(eqIdx + 1))
    pos += recLen
  }
  return out
}

function assertSafeArchiveEntryPath(archivePath: string, entryPath: string): void {
  if (!entryPath) {
    throw new ArchiveValidationError(`archive "${archivePath}" contains entry with empty path`)
  }
  if (entryPath.includes('\0')) {
    throw new ArchiveValidationError(
      `archive "${archivePath}" contains invalid NUL byte in entry path`,
    )
  }
  if (entryPath.startsWith('/') || entryPath.startsWith('\\') || /^[A-Za-z]:/.test(entryPath)) {
    throw new ArchiveValidationError(
      `archive "${archivePath}" contains disallowed absolute path: ${entryPath}`,
    )
  }
  const segments = entryPath.split(/[\\/]/)
  if (segments.some((seg) => seg === '..')) {
    throw new ArchiveValidationError(
      `archive "${archivePath}" contains disallowed path traversal: ${entryPath}`,
    )
  }
}

async function hasGzipMagic(archivePath: string): Promise<boolean> {
  const fh = await open(archivePath, 'r')
  try {
    const magic = Buffer.alloc(2)
    const { bytesRead } = await fh.read(magic, 0, 2, 0)
    return bytesRead === 2 && magic[0] === 0x1f && magic[1] === 0x8b
  } finally {
    await fh.close()
  }
}

export async function validateTarballArchive(
  archivePath: string,
  opts?: { maxUncompressedBytes?: number },
): Promise<void> {
  const maxUncompressedBytes = opts?.maxUncompressedBytes ?? DEFAULT_MAX_ARCHIVE_UNCOMPRESSED_BYTES
  const gzipped = await hasGzipMagic(archivePath)
  const fileStream = createReadStream(archivePath)
  const gunzipStream = gzipped ? createGunzip({ chunkSize: 16 * 1024 }) : undefined
  if (gunzipStream) {
    fileStream.on('error', (err) => gunzipStream.destroy(err))
    fileStream.pipe(gunzipStream)
  }
  const inputStream = gunzipStream ?? fileStream

  let totalBytes = 0
  const headerBuf = Buffer.alloc(512)
  let headerFilled = 0
  const parserState: { mode: 'header' | 'metadata' | 'skip' } = { mode: 'header' }
  let metadataType: 'x' | 'g' | 'L' = 'x'
  let metadataChunks: Buffer[] = []
  let metadataRemaining = 0
  let metadataPadRemaining = 0
  let skipRemaining = 0
  let consecutiveZeroBlocks = 0
  let nextPax: Map<string, string> | undefined
  let nextGnuLongName: string | undefined

  const applyMetadataPayload = (payload: Buffer): void => {
    if (metadataType === 'x') {
      const parsed = parsePaxRecords(archivePath, payload)
      nextPax = nextPax ? new Map([...nextPax, ...parsed]) : parsed
    } else if (metadataType === 'g') {
      const parsed = parsePaxRecords(archivePath, payload)
      for (const key of DISALLOWED_GLOBAL_PAX_KEYS) {
        if (parsed.has(key)) {
          throw new ArchiveValidationError(
            `archive "${archivePath}" contains disallowed global PAX header attribute "${key}"`,
          )
        }
      }
    } else {
      nextGnuLongName = payload.toString('utf8').replace(/\0+$/, '')
    }
  }

  const processHeaderBlock = (): void => {
    if (isZeroTarBlock(headerBuf, 0)) {
      if (nextPax !== undefined || nextGnuLongName !== undefined) {
        throw new ArchiveValidationError(
          `archive "${archivePath}" has dangling extended header before end of archive`,
        )
      }
      consecutiveZeroBlocks += 1
      return
    }
    if (consecutiveZeroBlocks > 0) {
      throw new ArchiveValidationError(
        `archive "${archivePath}" contains unexpected data after zero block`,
      )
    }
    if (!verifyTarHeaderChecksum(headerBuf, 0)) {
      throw new ArchiveValidationError(`archive "${archivePath}" has an invalid tar header`)
    }

    const name = readTarString(headerBuf, 0, 100)
    const magic = readTarString(headerBuf, 257, 6)
    const prefix = magic.startsWith('ustar') ? readTarString(headerBuf, 345, 155) : ''
    const headerSize = readTarNumber(headerBuf, 124, 12)
    const typeByte = headerBuf[156]
    const typeFlag = typeByte === 0 ? '0' : String.fromCharCode(typeByte)
    const isMetadataHeader = typeFlag === 'x' || typeFlag === 'g' || typeFlag === 'L'

    if (!Number.isSafeInteger(headerSize) || headerSize < 0) {
      throw new ArchiveValidationError(`archive "${archivePath}" contains entry with invalid size`)
    }

    let entrySize: number
    if (isMetadataHeader) {
      entrySize = headerSize
    } else {
      const paxSizeRaw = nextPax?.get('size')
      if (paxSizeRaw !== undefined) {
        if (!/^\d+$/.test(paxSizeRaw)) {
          throw new ArchiveValidationError(
            `archive "${archivePath}" contains entry with invalid PAX size`,
          )
        }
        entrySize = Number.parseInt(paxSizeRaw, 10)
      } else {
        entrySize = headerSize
      }
    }
    if (!Number.isSafeInteger(entrySize) || entrySize < 0) {
      throw new ArchiveValidationError(`archive "${archivePath}" contains entry with invalid size`)
    }

    const paddedSize = Math.ceil(entrySize / 512) * 512
    const padBytes = paddedSize - entrySize

    if (isMetadataHeader) {
      if (entrySize > MAX_TAR_METADATA_BYTES) {
        throw new ArchiveValidationError(
          `archive "${archivePath}" metadata header exceeds maximum allowed size`,
        )
      }
      metadataType = typeFlag
      if (entrySize === 0) {
        applyMetadataPayload(Buffer.alloc(0))
      } else {
        metadataChunks = []
        metadataRemaining = entrySize
        metadataPadRemaining = padBytes
        parserState.mode = 'metadata'
      }
      return
    }

    const entryPath =
      nextPax?.get('path') ?? nextGnuLongName ?? (prefix ? `${prefix}/${name}` : name)
    nextPax = undefined
    nextGnuLongName = undefined

    if (typeFlag === '2') {
      throw new ArchiveValidationError(
        `archive "${archivePath}" contains disallowed symbolic link: ${entryPath}`,
      )
    }
    if (typeFlag === '1' || typeFlag === 'K') {
      throw new ArchiveValidationError(
        `archive "${archivePath}" contains disallowed hard link: ${entryPath}`,
      )
    }
    if (typeFlag === '3' || typeFlag === '4') {
      throw new ArchiveValidationError(
        `archive "${archivePath}" contains disallowed device node: ${entryPath}`,
      )
    }
    if (typeFlag === '6') {
      throw new ArchiveValidationError(
        `archive "${archivePath}" contains disallowed FIFO entry: ${entryPath}`,
      )
    }
    if (typeFlag !== '0' && typeFlag !== '5') {
      throw new ArchiveValidationError(
        `archive "${archivePath}" contains unsupported entry type "${typeFlag}": ${entryPath}`,
      )
    }

    assertSafeArchiveEntryPath(archivePath, entryPath)

    const isDirectoryEntry = typeFlag === '5' || (typeFlag === '0' && entryPath.endsWith('/'))
    if (isDirectoryEntry && (headerSize !== 0 || entrySize !== 0)) {
      throw new ArchiveValidationError(
        `archive "${archivePath}" contains directory entry with non-zero size: ${entryPath}`,
      )
    }

    if (paddedSize > 0) {
      skipRemaining = paddedSize
      parserState.mode = 'skip'
    }
  }

  try {
    for await (const rawChunk of inputStream) {
      const chunk = Buffer.isBuffer(rawChunk) ? rawChunk : Buffer.from(rawChunk)
      totalBytes += chunk.length
      if (totalBytes > maxUncompressedBytes) {
        throw new ArchiveValidationError(
          `archive "${archivePath}" exceeds maximum allowed uncompressed size (${maxUncompressedBytes} bytes)`,
        )
      }

      let pos = 0
      while (pos < chunk.length) {
        if (parserState.mode === 'skip') {
          const take = Math.min(skipRemaining, chunk.length - pos)
          pos += take
          skipRemaining -= take
          if (skipRemaining === 0) parserState.mode = 'header'
        } else if (parserState.mode === 'metadata') {
          const take = Math.min(metadataRemaining, chunk.length - pos)
          metadataChunks.push(Buffer.from(chunk.subarray(pos, pos + take)))
          pos += take
          metadataRemaining -= take
          if (metadataRemaining === 0) {
            const payload = Buffer.concat(metadataChunks)
            metadataChunks = []
            applyMetadataPayload(payload)
            if (metadataPadRemaining > 0) {
              skipRemaining = metadataPadRemaining
              metadataPadRemaining = 0
              parserState.mode = 'skip'
            } else {
              parserState.mode = 'header'
            }
          }
        } else {
          const take = Math.min(512 - headerFilled, chunk.length - pos)
          chunk.copy(headerBuf, headerFilled, pos, pos + take)
          headerFilled += take
          pos += take
          if (headerFilled === 512) {
            headerFilled = 0
            processHeaderBlock()
          }
        }
      }
    }

    if (parserState.mode === 'metadata' || parserState.mode === 'skip') {
      throw new ArchiveValidationError(`archive "${archivePath}" is truncated`)
    }
    if (headerFilled > 0 && !headerBuf.subarray(0, headerFilled).every((b) => b === 0)) {
      throw new ArchiveValidationError(`archive "${archivePath}" is truncated or malformed`)
    }
    if (nextPax !== undefined || nextGnuLongName !== undefined) {
      throw new ArchiveValidationError(
        `archive "${archivePath}" has dangling extended header at end of archive`,
      )
    }
  } catch (err) {
    if (err instanceof ArchiveValidationError) throw err
    throw new Error(
      `failed to inspect archive "${archivePath}": ${err instanceof Error ? err.message : String(err)}`,
    )
  } finally {
    if (gunzipStream && !gunzipStream.destroyed) gunzipStream.destroy()
    if (!fileStream.destroyed) fileStream.destroy()
  }
}

export type ExecCommandFn = (
  command: string,
  args: string[],
  opts: { cwd?: string; env?: NodeJS.ProcessEnv; timeoutMs?: number },
) => Promise<{ exitCode: number | null; stdout: string; stderr: string }>

export function defaultExecCommand(
  command: string,
  args: string[],
  opts: { cwd?: string; env?: NodeJS.ProcessEnv; timeoutMs?: number },
): Promise<{ exitCode: number | null; stdout: string; stderr: string }> {
  return new Promise((res) => {
    execFile(
      command,
      args,
      {
        cwd: opts.cwd,
        env: opts.env ?? process.env,
        timeout: opts.timeoutMs ?? DEFAULT_STEP_TIMEOUT_SEC * 1_000,
        maxBuffer: 8 * 1024 * 1024,
        shell: false,
      },
      (err, stdout, stderr) => {
        const exitCode = err
          ? typeof (err as { code?: unknown }).code === 'number'
            ? (err as { code: number }).code
            : 1
          : 0
        res({
          exitCode,
          stdout: String(stdout ?? ''),
          stderr: err
            ? `${String(stderr ?? '')}${stderr ? '\n' : ''}${err.message}`.trim()
            : String(stderr ?? ''),
        })
      },
    )
  })
}

function clampLogOutput(raw: string, maxChars = 4000): string | undefined {
  const trimmed = raw.trim()
  if (!trimmed) return undefined
  return trimmed.length <= maxChars ? trimmed : `…${trimmed.slice(-maxChars)}`
}

function formatLogBlock(step: PluginStepExecutionLog): string {
  const ts = new Date().toISOString()
  const lines = [
    `[${ts}] ${step.ok ? 'OK' : 'FAIL'} (${step.durationMs}ms, exit=${step.exitCode ?? 'null'}) ${step.label}: ${step.command}`,
  ]
  if (step.stdout) lines.push(`--- stdout ---\n${step.stdout}`)
  if (step.stderr) lines.push(`--- stderr ---\n${step.stderr}`)
  return `${lines.join('\n')}\n`
}

async function hasManifest(dir: string): Promise<boolean> {
  return (await pathExists(join(dir, 'plugin.yaml'))) || (await pathExists(join(dir, 'plugin.yml')))
}

async function findUnwrappedPackageDir(extractRoot: string): Promise<string> {
  if (await hasManifest(extractRoot)) return extractRoot
  const entries = (await readdir(extractRoot)).filter((n) => n !== '__MACOSX' && !n.startsWith('.'))
  if (entries.length === 1) {
    const candidate = join(extractRoot, entries[0])
    if ((await isDirectory(candidate)) && (await hasManifest(candidate))) return candidate
  }
  return extractRoot
}

async function copyFilteredPluginDir(srcDir: string, destDir: string): Promise<void> {
  await assertNoSymlinks(srcDir, SKIP_CHECKSUM_NAMES)
  await cp(srcDir, destDir, {
    recursive: true,
    filter: (src) => {
      const name = src.split(/[\\/]/).pop() ?? ''
      return !COPY_SKIP_NAMES.has(name)
    },
  })
}

async function writeInstallMeta(entryDir: string, meta: PluginInstallMetadata): Promise<void> {
  await writeFile(join(entryDir, 'install.json'), `${JSON.stringify(meta, null, 2)}\n`, 'utf8')
}

export class PluginConfirmationRequiredError extends Error {
  readonly preview: PluginPreviewResult
  constructor(preview: PluginPreviewResult, message = 'plugin installation confirmation required') {
    super(message)
    this.name = 'PluginConfirmationRequiredError'
    this.preview = preview
  }
}

export interface PluginInstallerOptions {
  pluginsDir: string
  hubVersion?: string
  platform?: NodeJS.Platform
  env?: NodeJS.ProcessEnv
  execCmd?: ExecCommandFn
  probeExec?: PrerequisiteExecFn
  now?: () => number
  log?: (entry: Record<string, unknown>) => void
}

export class PluginInstaller {
  private readonly pluginsDir: string
  private readonly hubVersion?: string
  private readonly platform: NodeJS.Platform
  private readonly env?: NodeJS.ProcessEnv
  private readonly execCmd: ExecCommandFn
  private readonly probeExec?: PrerequisiteExecFn
  private readonly now: () => number
  private readonly log?: (entry: Record<string, unknown>) => void

  constructor(opts: PluginInstallerOptions) {
    this.pluginsDir = resolve(opts.pluginsDir)
    this.hubVersion = opts.hubVersion
    this.platform = opts.platform ?? process.platform
    this.env = opts.env
    this.execCmd = opts.execCmd ?? defaultExecCommand
    this.probeExec = opts.probeExec
    this.now = opts.now ?? (() => Date.now())
    this.log = opts.log
  }

  private async stagingBaseDir(): Promise<string> {
    const dir = join(this.pluginsDir, '.staging')
    await mkdir(dir, { recursive: true, mode: 0o700 })
    return dir
  }

  private async makeTempDir(prefix: string): Promise<string> {
    const dir = join(
      await this.stagingBaseDir(),
      `${prefix}-${this.now()}-${Math.random().toString(36).slice(2, 8)}`,
    )
    await mkdir(dir, { recursive: true, mode: 0o700 })
    return dir
  }

  private async acquireToDir(
    spec: PluginInstallSourceSpec,
    targetDir: string,
    cleanupDirs: string[],
  ): Promise<string> {
    if (spec.kind === 'local') {
      if (!(await isDirectory(spec.path))) {
        throw new Error(`plugin source directory does not exist: ${spec.path}`)
      }
      await copyFilteredPluginDir(spec.path, targetDir)
      return targetDir
    }

    if (spec.kind === 'tarball') {
      if (!(await isFile(spec.path))) {
        throw new Error(`plugin archive does not exist: ${spec.path}`)
      }
      await validateTarballArchive(spec.path)
      const extractDir = await this.makeTempDir('extract')
      cleanupDirs.push(extractDir)
      const res = await this.execCmd('tar', ['-xzf', spec.path, '-C', extractDir], {
        env: this.env,
        timeoutMs: 60_000,
      })
      if (res.exitCode !== 0) {
        throw new Error(
          `failed to extract archive "${spec.path}": ${res.stderr || res.stdout || `exit ${res.exitCode}`}`,
        )
      }
      await assertNoSymlinks(extractDir)
      const pkgDir = await findUnwrappedPackageDir(extractDir)
      if (!(await hasManifest(pkgDir))) {
        throw new Error(`archive "${spec.path}" does not contain plugin.yaml`)
      }
      await copyFilteredPluginDir(pkgDir, targetDir)
      return targetDir
    }

    if (spec.kind === 'github') {
      const cloneDir = await this.makeTempDir('git')
      cleanupDirs.push(cloneDir)
      const url = `https://github.com/${spec.owner}/${spec.repo}.git`
      const args = [
        'clone',
        '--depth',
        '1',
        ...(spec.ref ? ['--branch', spec.ref] : []),
        url,
        cloneDir,
      ]
      const res = await this.execCmd('git', args, { env: this.env, timeoutMs: 120_000 })
      if (res.exitCode !== 0) {
        throw new Error(
          `failed to clone ${url}: ${res.stderr || res.stdout || `exit ${res.exitCode}`}`,
        )
      }
      await assertNoSymlinks(cloneDir, new Set(['.git']))
      const pkgDir = spec.subdir ? join(cloneDir, spec.subdir) : cloneDir
      if (!(await isDirectory(pkgDir)) || !(await hasManifest(pkgDir))) {
        throw new Error(`github source "${spec.raw}" does not contain plugin.yaml`)
      }
      await copyFilteredPluginDir(pkgDir, targetDir)
      return targetDir
    }

    // npm: ALWAYS use `npm pack` (never `npm install`) so implicit postinstall scripts never run.
    const packDir = await this.makeTempDir('npm')
    cleanupDirs.push(packDir)
    const packRes = await this.execCmd(
      'npm',
      ['pack', spec.packageSpec, '--pack-destination', packDir],
      {
        env: this.env,
        timeoutMs: 120_000,
      },
    )
    if (packRes.exitCode !== 0) {
      throw new Error(
        `failed to pack npm package "${spec.packageSpec}": ${packRes.stderr || packRes.stdout || `exit ${packRes.exitCode}`}`,
      )
    }
    const tarballs = (await readdir(packDir)).filter((f) => isTarballPath(f))
    if (tarballs.length === 0) {
      throw new Error(`npm pack "${spec.packageSpec}" produced no archive`)
    }
    const tarballPath = join(packDir, tarballs[0])
    await validateTarballArchive(tarballPath)
    const extractDir = await this.makeTempDir('npm-extract')
    cleanupDirs.push(extractDir)
    const tarRes = await this.execCmd('tar', ['-xzf', tarballPath, '-C', extractDir], {
      env: this.env,
      timeoutMs: 60_000,
    })
    if (tarRes.exitCode !== 0) {
      throw new Error(
        `failed to extract npm archive "${tarballs[0]}": ${tarRes.stderr || tarRes.stdout}`,
      )
    }
    await assertNoSymlinks(extractDir)
    const pkgDir = await findUnwrappedPackageDir(extractDir)
    if (!(await hasManifest(pkgDir))) {
      throw new Error(`npm package "${spec.packageSpec}" does not contain plugin.yaml`)
    }
    await copyFilteredPluginDir(pkgDir, targetDir)
    return targetDir
  }

  private async runShellCommandLogged(
    label: string,
    command: string,
    cwd: string,
    timeoutMs: number,
  ): Promise<PluginStepExecutionLog> {
    const started = this.now()
    const shellBin = this.platform === 'win32' ? 'cmd.exe' : '/bin/sh'
    const shellArgs = this.platform === 'win32' ? ['/d', '/s', '/c', command] : ['-c', command]
    const res = await this.execCmd(shellBin, shellArgs, { cwd, env: this.env, timeoutMs })
    return {
      label,
      command,
      ok: res.exitCode === 0,
      exitCode: res.exitCode,
      durationMs: Math.max(0, this.now() - started),
      ...(clampLogOutput(res.stdout) ? { stdout: clampLogOutput(res.stdout) } : {}),
      ...(clampLogOutput(res.stderr) ? { stderr: clampLogOutput(res.stderr) } : {}),
    }
  }

  private async runExecStepLogged(
    label: string,
    command: string,
    args: string[],
    cwd: string,
    timeoutSec?: number,
  ): Promise<PluginStepExecutionLog> {
    const started = this.now()
    const res = await this.execCmd(command, args, {
      cwd,
      env: this.env,
      timeoutMs: (timeoutSec ?? DEFAULT_STEP_TIMEOUT_SEC) * 1_000,
    })
    return {
      label,
      command: [command, ...args].join(' '),
      ok: res.exitCode === 0,
      exitCode: res.exitCode,
      durationMs: Math.max(0, this.now() - started),
      ...(clampLogOutput(res.stdout) ? { stdout: clampLogOutput(res.stdout) } : {}),
      ...(clampLogOutput(res.stderr) ? { stderr: clampLogOutput(res.stderr) } : {}),
    }
  }

  private async selfCheckPlugin(
    manifest: InstalledPluginManifest,
    timeoutMs = 15_000,
  ): Promise<IntegrationTestResult> {
    const client = new PluginProcessClient({
      integrationId: `install-check-${manifest.id}`,
      settings: {
        command: manifest.entry.command,
        ...(manifest.entry.args ? { args: manifest.entry.args } : {}),
        ...(manifest.entry.env ? { env: manifest.entry.env } : {}),
        config: {},
        timeoutMs,
      },
      baseEnv: this.env,
    })
    try {
      client.start()
      const initRaw = await client.request(
        'initialize',
        {
          protocolVersion: SA_EXT_PROTOCOL_VERSION,
          integrationId: `install-check-${manifest.id}`,
          hub: { version: this.hubVersion ?? '0.6', publicUrl: 'http://127.0.0.1:0' },
          config: {},
          dryRun: true,
        },
        timeoutMs,
      )
      const init = parseInitializeResult(initRaw)
      const health = parseHealthCheckResult(await client.request('health/check', {}, timeoutMs))
      return {
        ok: health.ok,
        summary: health.summary,
        details: {
          plugin: init.plugin,
          capabilities: init.capabilities,
          ...(health.state ? { state: health.state } : {}),
          ...(health.remediation ? { remediation: health.remediation } : {}),
          ...(health.details ?? {}),
        },
      }
    } catch (err) {
      const stderr = client.stderrTail
      return {
        ok: false,
        summary: `${err instanceof Error ? err.message : String(err)}${stderr ? ` (${stderr.slice(-200)})` : ''}`,
      }
    } finally {
      await client.close('install_check')
    }
  }

  private async appendInstallLogs(
    logPath: string,
    logs: readonly PluginStepExecutionLog[],
  ): Promise<void> {
    if (logs.length === 0) return
    const text = logs.map(formatLogBlock).join('')
    await appendFile(logPath, text, 'utf8')
  }

  private async loadExistingInfo(id: string): Promise<{
    meta?: PluginInstallMetadata
    manifest?: InstalledPluginManifest
  }> {
    const destDir = join(this.pluginsDir, id)
    if (!(await pathExists(destDir))) return {}
    try {
      const [meta, manifest] = await Promise.all([
        readPluginInstallMetadataAsync(destDir),
        loadPluginManifestAsync(destDir, {
          hubVersion: this.hubVersion,
          platform: this.platform,
          env: this.env,
          checkBinaries: false,
        }),
      ])
      return { meta, manifest }
    } catch {
      return {}
    }
  }

  private async buildPreview(
    spec: PluginInstallSourceSpec,
    mode: PluginInstallMode,
    manifest: InstalledPluginManifest,
    compat: ReturnType<typeof checkPluginCompatibility>,
    prerequisites: PluginPrerequisiteStatus[],
  ): Promise<PluginPreviewResult> {
    const missingPrerequisites = prerequisites.filter((p) => p.status !== 'ok' && !p.optional)
    const [existing, alreadyInstalled] = await Promise.all([
      this.loadExistingInfo(manifest.id),
      pathExists(join(this.pluginsDir, manifest.id)),
    ])

    return {
      plugin: {
        ...manifest,
        prerequisiteStatus: prerequisites,
        ...(!compat.ok ? { compatibilityError: compat.error } : {}),
      },
      source: spec,
      mode,
      ...(!compat.ok ? { compatibilityError: compat.error } : {}),
      prerequisites,
      missingPrerequisites,
      setupSteps: manifest.setup?.steps ?? [],
      alreadyInstalled,
      ...(existing.manifest?.version ? { existingVersion: existing.manifest.version } : {}),
      ...(existing.meta?.mode ? { existingMode: existing.meta.mode } : {}),
    }
  }

  async previewInstall(input: {
    source: string
    mode?: PluginInstallMode
    ref?: string
  }): Promise<PluginPreviewResult> {
    const spec = parsePluginSourceSpec(input.source, input.ref)
    const mode: PluginInstallMode = input.mode ?? 'managed'
    if (mode === 'link' && spec.kind !== 'local') {
      throw new Error('link mode is only supported for local directories')
    }

    const cleanupDirs: string[] = []
    try {
      let inspectDir: string
      if (spec.kind === 'local') {
        if (!(await isDirectory(spec.path))) {
          throw new Error(`plugin source directory does not exist: ${spec.path}`)
        }
        inspectDir = spec.path
      } else {
        const stageDir = await this.makeTempDir('preview')
        cleanupDirs.push(stageDir)
        inspectDir = await this.acquireToDir(spec, stageDir, cleanupDirs)
      }

      const manifest = await loadPluginManifestAsync(inspectDir, {
        hubVersion: this.hubVersion,
        platform: this.platform,
        env: this.env,
        checkBinaries: false,
      })
      const compat = checkPluginCompatibility(manifest.requirements, {
        hubVersion: this.hubVersion,
        platform: this.platform,
      })
      const prerequisites = await probePrerequisitesAsync(manifest.prerequisites, {
        env: this.env,
        platform: this.platform,
      })
      return await this.buildPreview(spec, mode, manifest, compat, prerequisites)
    } finally {
      for (const dir of cleanupDirs) {
        await rm(dir, { recursive: true, force: true })
      }
    }
  }

  async install(input: {
    source: string
    mode?: PluginInstallMode
    ref?: string
    force?: boolean
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
    confirm?: (preview: PluginPreviewResult) => Promise<boolean> | boolean
    onBeforeSwap?: (pluginId: string) => Promise<void> | void
    onAfterSwap?: (pluginId: string) => Promise<void> | void
  }): Promise<PluginInstallResult> {
    const spec = parsePluginSourceSpec(input.source, input.ref)
    const mode: PluginInstallMode = input.mode ?? 'managed'
    if (mode === 'link' && spec.kind !== 'local') {
      throw new Error('link mode is only supported for local directories')
    }

    await mkdir(this.pluginsDir, { recursive: true, mode: 0o700 })
    const logs: PluginStepExecutionLog[] = []
    const cleanupDirs: string[] = []
    let backupDir: string | undefined

    try {
      let workDir: string
      if (mode === 'link' && spec.kind === 'local') {
        if (!(await isDirectory(spec.path))) {
          throw new Error(`plugin source directory does not exist: ${spec.path}`)
        }
        workDir = await realpath(spec.path)
      } else {
        const stageDir = await this.makeTempDir('install')
        cleanupDirs.push(stageDir)
        workDir = await this.acquireToDir(spec, stageDir, cleanupDirs)
      }

      const manifest = await loadPluginManifestAsync(workDir, {
        hubVersion: this.hubVersion,
        platform: this.platform,
        env: this.env,
        checkBinaries: false,
      })
      const compat = checkPluginCompatibility(manifest.requirements, {
        hubVersion: this.hubVersion,
        platform: this.platform,
      })
      let prerequisites = await probePrerequisitesAsync(manifest.prerequisites, {
        env: this.env,
        platform: this.platform,
      })
      if (input.confirm) {
        const preview = await this.buildPreview(spec, mode, manifest, compat, prerequisites)
        const approved = await input.confirm(preview)
        if (!approved) {
          throw new PluginConfirmationRequiredError(preview)
        }
      }
      if (!compat.ok) {
        throw new Error(compat.error)
      }

      const destDir = join(this.pluginsDir, manifest.id)
      const destExists = await pathExists(destDir)
      if (destExists && !input.force) {
        if (
          mode === 'managed' &&
          spec.kind === 'local' &&
          (await realpath(spec.path)) === (await realpath(destDir))
        ) {
          return {
            ok: true,
            plugin: { ...manifest, prerequisiteStatus: prerequisites },
            installedDir: destDir,
            mode,
            unchanged: true,
            prerequisites,
            logs,
          }
        }
        throw new Error(
          `plugin "${manifest.id}" already exists at ${destDir} (re-run with --force to overwrite)`,
        )
      }

      const setupOutcome = await this.runPrerequisitesAndSetup({
        manifest,
        mode,
        destDir,
        setupWorkDir: workDir,
        runPrerequisites: input.runPrerequisites,
        runSetup: input.runSetup,
        logs,
      })
      if (!setupOutcome.ok) {
        return setupOutcome.failure
      }
      prerequisites = setupOutcome.prerequisites

      const selfCheck = input.skipSelfCheck ? undefined : await this.selfCheckPlugin(manifest)
      const now = this.now()
      const prevMeta = destExists ? (await this.loadExistingInfo(manifest.id)).meta : undefined

      await input.onBeforeSwap?.(manifest.id)

      if (destExists) {
        backupDir = join(this.pluginsDir, `.backup-${manifest.id}-${now}`)
        await rename(destDir, backupDir)
      }

      try {
        if (mode === 'link') {
          await mkdir(destDir, { recursive: true, mode: 0o700 })
          await writeInstallMeta(destDir, {
            mode: 'link',
            sourceDir: workDir,
            source: spec.raw,
            ...(manifest.version ? { version: manifest.version } : {}),
            installedAt: prevMeta?.installedAt ?? now,
            updatedAt: now,
          })
        } else {
          const checksum = await computePluginChecksum(workDir)
          await rename(workDir, destDir)
          const idx = cleanupDirs.indexOf(workDir)
          if (idx >= 0) cleanupDirs.splice(idx, 1)
          await writeInstallMeta(destDir, {
            mode: 'managed',
            source: spec.raw,
            ...(manifest.version ? { version: manifest.version } : {}),
            checksum,
            installedAt: prevMeta?.installedAt ?? now,
            updatedAt: now,
          })
        }

        const logPath = join(destDir, 'install.log')
        if (backupDir) {
          try {
            await copyFile(join(backupDir, 'install.log'), logPath)
          } catch {
            // ignore missing or unreadable prior install.log
          }
        }
        await this.appendInstallLogs(logPath, logs)

        await input.onAfterSwap?.(manifest.id)

        if (backupDir && (await pathExists(backupDir))) {
          await rm(backupDir, { recursive: true, force: true })
          backupDir = undefined
        }

        const installed = await loadPluginManifestAsync(destDir, {
          hubVersion: this.hubVersion,
          platform: this.platform,
          env: this.env,
          checkBinaries: false,
        })
        return {
          ok: true,
          plugin: { ...installed, prerequisiteStatus: prerequisites },
          installedDir: destDir,
          mode,
          ...(destExists ? { updated: true } : {}),
          prerequisites,
          logs,
          ...((await pathExists(logPath)) ? { installLogPath: logPath } : {}),
          ...(selfCheck ? { selfCheck } : {}),
        }
      } catch (swapErr) {
        let rolledBack = false
        if (backupDir && (await pathExists(backupDir))) {
          await rm(destDir, { recursive: true, force: true })
          await rename(backupDir, destDir)
          backupDir = undefined
          rolledBack = true
          try {
            await input.onAfterSwap?.(manifest.id)
          } catch {
            // best-effort recovery
          }
        }
        const msg = swapErr instanceof Error ? swapErr.message : String(swapErr)
        this.log?.({
          kind: 'plugin.install_rollback',
          pluginId: manifest.id,
          rolledBack,
          error: msg,
        })
        return {
          ok: false,
          plugin: { ...manifest, prerequisiteStatus: prerequisites },
          installedDir: destDir,
          mode,
          rolledBack,
          prerequisites,
          logs,
          error: msg,
        }
      }
    } finally {
      for (const dir of cleanupDirs) {
        await rm(dir, { recursive: true, force: true })
      }
    }
  }

  private async runPrerequisitesAndSetup(input: {
    manifest: InstalledPluginManifest
    mode: PluginInstallMode
    destDir: string
    setupWorkDir: string
    runPrerequisites?: boolean
    runSetup?: boolean
    logs: PluginStepExecutionLog[]
  }): Promise<
    | { ok: true; prerequisites: PluginPrerequisiteStatus[] }
    | { ok: false; failure: PluginInstallResult }
  > {
    const { manifest, mode, destDir, setupWorkDir, logs } = input
    let prerequisites = await probePrerequisites(manifest.prerequisites, {
      env: this.env,
      platform: this.platform,
      exec: this.probeExec,
    })

    // Optional user-approved prerequisite installation.
    if (input.runPrerequisites === true) {
      for (const p of prerequisites) {
        if (p.status === 'ok' || !p.installCommand) continue
        const stepLog = await this.runShellCommandLogged(
          `install prerequisite: ${p.label}`,
          p.installCommand,
          tmpdir(),
          DEFAULT_STEP_TIMEOUT_SEC * 1_000,
        )
        logs.push(stepLog)
        if (!stepLog.ok && !p.optional) {
          return {
            ok: false,
            failure: await this.writeFailedInstallResult(
              destDir,
              manifest,
              mode,
              prerequisites,
              logs,
              stepLog.stderr || `prerequisite "${p.id}" installation failed`,
            ),
          }
        }
      }
      prerequisites = await probePrerequisites(manifest.prerequisites, {
        env: this.env,
        platform: this.platform,
        exec: this.probeExec,
      })
    }

    // Plugin-private setup steps (inside plugin directory only).
    if (input.runSetup !== false && manifest.setup?.steps.length) {
      for (const step of manifest.setup.steps) {
        const stepLog = await this.runExecStepLogged(
          step.label,
          step.command,
          step.args ?? [],
          setupWorkDir,
          step.timeoutSec,
        )
        logs.push(stepLog)
        if (!stepLog.ok) {
          return {
            ok: false,
            failure: await this.writeFailedInstallResult(
              destDir,
              manifest,
              mode,
              prerequisites,
              logs,
              stepLog.stderr || `setup step "${step.label}" failed`,
            ),
          }
        }
      }
    }

    return { ok: true, prerequisites }
  }

  private async writeFailedInstallResult(
    destDir: string,
    manifest: InstalledPluginManifest,
    mode: PluginInstallMode,
    prerequisites: PluginPrerequisiteStatus[],
    logs: PluginStepExecutionLog[],
    error: string,
  ): Promise<PluginInstallResult> {
    let installLogPath: string | undefined
    if (await pathExists(destDir)) {
      installLogPath = join(destDir, 'install.log')
      await this.appendInstallLogs(installLogPath, logs)
    } else {
      const failLogDir = join(this.pluginsDir, '.logs')
      await mkdir(failLogDir, { recursive: true, mode: 0o700 })
      installLogPath = join(failLogDir, `${manifest.id}.install.log`)
      await this.appendInstallLogs(installLogPath, logs)
    }
    return {
      ok: false,
      plugin: { ...manifest, prerequisiteStatus: prerequisites },
      installedDir: destDir,
      mode,
      prerequisites,
      logs,
      installLogPath,
      error,
    }
  }

  async runSetup(input: {
    id: string
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
    onReload?: (pluginId: string) => Promise<number | void> | void
  }): Promise<PluginInstallResult> {
    const { id, entryDir } = resolvePluginEntryDir(this.pluginsDir, input.id)
    if (!(await pathExists(entryDir))) {
      throw new Error(`plugin "${id}" is not installed`)
    }
    const manifest = await loadPluginManifestAsync(entryDir, {
      hubVersion: this.hubVersion,
      platform: this.platform,
      env: this.env,
      checkBinaries: false,
    })
    const mode: PluginInstallMode = manifest.installMeta?.mode ?? 'managed'
    const logPath = join(entryDir, 'install.log')
    const logs: PluginStepExecutionLog[] = []

    const setupOutcome = await this.runPrerequisitesAndSetup({
      manifest,
      mode,
      destDir: entryDir,
      setupWorkDir: manifest.dir,
      runPrerequisites: input.runPrerequisites,
      runSetup: input.runSetup,
      logs,
    })
    if (!setupOutcome.ok) {
      return setupOutcome.failure
    }
    const { prerequisites } = setupOutcome

    await this.appendInstallLogs(logPath, logs)
    const selfCheck = input.skipSelfCheck ? undefined : await this.selfCheckPlugin(manifest)
    const reloaded = await input.onReload?.(manifest.id)
    return {
      ok: true,
      plugin: { ...manifest, prerequisiteStatus: prerequisites },
      installedDir: entryDir,
      mode,
      ...(typeof reloaded === 'number' ? { reloadedCount: reloaded } : {}),
      prerequisites,
      logs,
      ...((await pathExists(logPath)) ? { installLogPath: logPath } : {}),
      ...(selfCheck ? { selfCheck } : {}),
    }
  }

  async update(input: {
    id: string
    source?: string
    ref?: string
    runPrerequisites?: boolean
    runSetup?: boolean
    skipSelfCheck?: boolean
    confirm?: (preview: PluginPreviewResult) => Promise<boolean> | boolean
    onBeforeSwap?: (pluginId: string) => Promise<void> | void
    onAfterSwap?: (pluginId: string) => Promise<void> | void
  }): Promise<PluginInstallResult> {
    const { id, entryDir } = resolvePluginEntryDir(this.pluginsDir, input.id)
    if (!(await pathExists(entryDir))) {
      throw new Error(`plugin "${id}" is not installed`)
    }
    const meta = await readPluginInstallMetadataAsync(entryDir)
    const effectiveSource = input.source?.trim() || meta?.source
    if (meta?.mode === 'link' && !input.source?.trim()) {
      throw new Error(
        `plugin "${id}" is linked for local dev; run \`superagent plugin reload ${id}\` instead`,
      )
    }
    if (!effectiveSource) {
      throw new Error(
        `plugin "${id}" has no recorded install source; pass --source or reinstall with a source`,
      )
    }
    return this.install({
      source: effectiveSource,
      mode: 'managed',
      ref: input.ref,
      force: true,
      runPrerequisites: input.runPrerequisites,
      runSetup: input.runSetup,
      skipSelfCheck: input.skipSelfCheck,
      confirm: input.confirm,
      onBeforeSwap: input.onBeforeSwap,
      onAfterSwap: input.onAfterSwap,
    })
  }

  async remove(input: {
    id: string
    force?: boolean
    findActiveIntegrations?: (pluginId: string, pluginDir: string) => string[]
  }): Promise<PluginRemoveResult> {
    let id: string
    let entryDir: string
    try {
      ;({ id, entryDir } = resolvePluginEntryDir(this.pluginsDir, input.id))
    } catch (err) {
      return {
        ok: false,
        status: 400,
        error: err instanceof Error ? err.message : String(err),
        id: input.id.trim().toLowerCase(),
      }
    }
    if (!(await pathExists(entryDir))) {
      return { ok: false, status: 404, error: `plugin "${id}" is not installed`, id }
    }
    let mode: PluginInstallMode = 'managed'
    let pluginDir = entryDir
    try {
      const meta = await readPluginInstallMetadataAsync(entryDir)
      if (meta) {
        mode = meta.mode
        if (meta.mode === 'link' && meta.sourceDir) {
          pluginDir = resolve(expandHome(meta.sourceDir.trim()))
        }
      }
    } catch {
      // Allow removing a broken directory
    }
    const active = input.findActiveIntegrations?.(id, pluginDir) ?? []
    if (active.length > 0 && input.force !== true) {
      return {
        ok: false,
        status: 409,
        error: `plugin "${id}" is referenced by active integration(s): ${active.join(', ')} (pass force: true to remove)`,
        id,
        mode,
        activeIntegrations: active,
      }
    }
    // For link mode, ONLY remove the pointer directory under pluginsDir — never touch user sourceDir.
    await rm(entryDir, { recursive: true, force: true })
    return { ok: true, id, mode, removedDir: entryDir }
  }

  async readInstallLog(idRaw: string, opts?: { tailBytes?: number }): Promise<PluginLogsResult> {
    let id: string
    let entryDir: string
    try {
      ;({ id, entryDir } = resolvePluginEntryDir(this.pluginsDir, idRaw))
    } catch (err) {
      return {
        ok: false,
        status: 400,
        error: err instanceof Error ? err.message : String(err),
        id: idRaw.trim().toLowerCase(),
        content: '',
        truncated: false,
      }
    }
    const primary = resolve(entryDir, 'install.log')
    const logsRoot = resolve(this.pluginsDir, '.logs')
    const fallback = resolve(logsRoot, `${id}.install.log`)
    const fallbackRel = relative(logsRoot, fallback)
    if (
      !fallbackRel ||
      isAbsolute(fallbackRel) ||
      fallbackRel === '..' ||
      fallbackRel.startsWith(`..${sep}`) ||
      fallbackRel.startsWith('../')
    ) {
      return {
        ok: false,
        status: 400,
        error: `invalid plugin id "${idRaw}"`,
        id,
        content: '',
        truncated: false,
      }
    }
    const logPath = (await pathExists(primary))
      ? primary
      : (await pathExists(fallback))
        ? fallback
        : undefined
    if (!logPath) {
      if (!(await pathExists(entryDir))) {
        return {
          ok: false,
          status: 404,
          error: `plugin "${id}" is not installed`,
          id,
          content: '',
          truncated: false,
        }
      }
      return { ok: true, id, content: '', truncated: false }
    }
    const tailBytes = Math.max(256, Math.min(opts?.tailBytes ?? DEFAULT_LOG_TAIL_BYTES, 256 * 1024))
    const fh = await open(logPath, 'r')
    try {
      const { size } = await fh.stat()
      if (size === 0) {
        return { ok: true, id, logPath, content: '', truncated: false }
      }
      const truncated = size > tailBytes
      const readLength = truncated ? tailBytes : size
      const startOffset = Math.max(0, size - tailBytes)
      const buf = Buffer.allocUnsafe(readLength)
      let totalRead = 0
      while (totalRead < readLength) {
        const { bytesRead } = await fh.read(
          buf,
          totalRead,
          readLength - totalRead,
          startOffset + totalRead,
        )
        if (bytesRead === 0) break
        totalRead += bytesRead
      }
      const content = buf.subarray(0, totalRead).toString('utf8')
      return { ok: true, id, logPath, content, truncated }
    } finally {
      await fh.close()
    }
  }
}
