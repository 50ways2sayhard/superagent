// Multi-source `sa-plugin` v1 installer with two-phase Preview -> Confirm -> Execute,
// cross-platform `install.json` dev linking (`mode: 'link'`), staging pre-build,
// atomic hot-swap with `.backup` rollback, and persistent `install.log`.
// Zero `hub` imports so adapters, CLI, and API stay cleanly layered (ADR-0001).
import { execFile } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  appendFileSync,
  cpSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { isAbsolute, join, posix, relative, resolve, sep } from 'node:path'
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
  loadPluginManifest,
  readPluginInstallMetadata,
  resolvePluginEntryDir,
} from './discovery.ts'
import {
  checkPluginCompatibility,
  probePrerequisites,
  type PrerequisiteExecFn,
} from './prerequisites.ts'

const SAFE_GITHUB_SEGMENT_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$/
const SAFE_REF_RE = /^[A-Za-z0-9._/-]{1,120}$/
const SAFE_NPM_SPEC_RE = /^(?:@[a-z0-9._-]+\/)?[a-z0-9._-]+(?:@[A-Za-z0-9._+-]+)?$/i
const DEFAULT_STEP_TIMEOUT_SEC = 180
const DEFAULT_LOG_TAIL_BYTES = 16 * 1024
const SKIP_CHECKSUM_NAMES = new Set(['install.json', 'install.log', '.git', 'node_modules'])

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

export function computePluginChecksum(dir: string): string {
  const hash = createHash('sha256')
  const walk = (cur: string, relBase: string) => {
    const entries = readdirSync(cur).sort((a, b) => a.localeCompare(b))
    for (const name of entries) {
      if (SKIP_CHECKSUM_NAMES.has(name)) continue
      const full = join(cur, name)
      const rel = relBase ? `${relBase}/${name}` : name
      const st = statSync(full)
      if (st.isDirectory()) {
        hash.update(`D:${rel}\0`)
        walk(full, rel)
      } else if (st.isFile()) {
        hash.update(`F:${rel}\0`)
        hash.update(readFileSync(full))
        hash.update('\0')
      }
    }
  }
  walk(dir, '')
  return `sha256:${hash.digest('hex')}`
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

function hasManifest(dir: string): boolean {
  return existsSync(join(dir, 'plugin.yaml')) || existsSync(join(dir, 'plugin.yml'))
}

function findUnwrappedPackageDir(extractRoot: string): string {
  if (hasManifest(extractRoot)) return extractRoot
  const entries = readdirSync(extractRoot).filter((n) => n !== '__MACOSX' && !n.startsWith('.'))
  if (entries.length === 1) {
    const candidate = join(extractRoot, entries[0])
    if (statSync(candidate).isDirectory() && hasManifest(candidate)) return candidate
  }
  return extractRoot
}

function copyFilteredPluginDir(srcDir: string, destDir: string): void {
  cpSync(srcDir, destDir, {
    recursive: true,
    filter: (src) => {
      const name = src.split(/[\\/]/).pop() ?? ''
      return name !== '.git' && name !== 'install.json' && name !== 'install.log'
    },
  })
}

function writeInstallMeta(entryDir: string, meta: PluginInstallMetadata): void {
  writeFileSync(join(entryDir, 'install.json'), `${JSON.stringify(meta, null, 2)}\n`, 'utf8')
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

  private stagingBaseDir(): string {
    const dir = join(this.pluginsDir, '.staging')
    mkdirSync(dir, { recursive: true, mode: 0o700 })
    return dir
  }

  private makeTempDir(prefix: string): string {
    const dir = join(
      this.stagingBaseDir(),
      `${prefix}-${this.now()}-${Math.random().toString(36).slice(2, 8)}`,
    )
    mkdirSync(dir, { recursive: true, mode: 0o700 })
    return dir
  }

  private async acquireToDir(
    spec: PluginInstallSourceSpec,
    targetDir: string,
    cleanupDirs: string[],
  ): Promise<string> {
    if (spec.kind === 'local') {
      if (!existsSync(spec.path) || !statSync(spec.path).isDirectory()) {
        throw new Error(`plugin source directory does not exist: ${spec.path}`)
      }
      copyFilteredPluginDir(spec.path, targetDir)
      return targetDir
    }

    if (spec.kind === 'tarball') {
      if (!existsSync(spec.path) || !statSync(spec.path).isFile()) {
        throw new Error(`plugin archive does not exist: ${spec.path}`)
      }
      const extractDir = this.makeTempDir('extract')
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
      const pkgDir = findUnwrappedPackageDir(extractDir)
      if (!hasManifest(pkgDir)) {
        throw new Error(`archive "${spec.path}" does not contain plugin.yaml`)
      }
      copyFilteredPluginDir(pkgDir, targetDir)
      return targetDir
    }

    if (spec.kind === 'github') {
      const cloneDir = this.makeTempDir('git')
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
      const pkgDir = spec.subdir ? join(cloneDir, spec.subdir) : cloneDir
      if (!existsSync(pkgDir) || !statSync(pkgDir).isDirectory() || !hasManifest(pkgDir)) {
        throw new Error(`github source "${spec.raw}" does not contain plugin.yaml`)
      }
      copyFilteredPluginDir(pkgDir, targetDir)
      return targetDir
    }

    // npm: ALWAYS use `npm pack` (never `npm install`) so implicit postinstall scripts never run.
    const packDir = this.makeTempDir('npm')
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
    const tarballs = readdirSync(packDir).filter((f) => isTarballPath(f))
    if (tarballs.length === 0) {
      throw new Error(`npm pack "${spec.packageSpec}" produced no archive`)
    }
    const tarballPath = join(packDir, tarballs[0])
    const extractDir = this.makeTempDir('npm-extract')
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
    const pkgDir = findUnwrappedPackageDir(extractDir)
    if (!hasManifest(pkgDir)) {
      throw new Error(`npm package "${spec.packageSpec}" does not contain plugin.yaml`)
    }
    copyFilteredPluginDir(pkgDir, targetDir)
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

  private appendInstallLogs(logPath: string, logs: readonly PluginStepExecutionLog[]): void {
    if (logs.length === 0) return
    const text = logs.map(formatLogBlock).join('')
    appendFileSync(logPath, text, 'utf8')
  }

  private loadExistingInfo(id: string): {
    meta?: PluginInstallMetadata
    manifest?: InstalledPluginManifest
  } {
    const destDir = join(this.pluginsDir, id)
    if (!existsSync(destDir)) return {}
    try {
      return {
        meta: readPluginInstallMetadata(destDir),
        manifest: loadPluginManifest(destDir, {
          hubVersion: this.hubVersion,
          platform: this.platform,
          env: this.env,
          checkBinaries: false,
        }),
      }
    } catch {
      return {}
    }
  }

  private buildPreview(
    spec: PluginInstallSourceSpec,
    mode: PluginInstallMode,
    manifest: InstalledPluginManifest,
    compat: ReturnType<typeof checkPluginCompatibility>,
    prerequisites: PluginPrerequisiteStatus[],
  ): PluginPreviewResult {
    const missingPrerequisites = prerequisites.filter((p) => p.status !== 'ok' && !p.optional)
    const existing = this.loadExistingInfo(manifest.id)
    const alreadyInstalled = existsSync(join(this.pluginsDir, manifest.id))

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
        if (!existsSync(spec.path) || !statSync(spec.path).isDirectory()) {
          throw new Error(`plugin source directory does not exist: ${spec.path}`)
        }
        inspectDir = spec.path
      } else {
        const stageDir = this.makeTempDir('preview')
        cleanupDirs.push(stageDir)
        inspectDir = await this.acquireToDir(spec, stageDir, cleanupDirs)
      }

      const manifest = loadPluginManifest(inspectDir, {
        hubVersion: this.hubVersion,
        platform: this.platform,
        env: this.env,
        checkBinaries: false,
      })
      const compat = checkPluginCompatibility(manifest.requirements, {
        hubVersion: this.hubVersion,
        platform: this.platform,
      })
      const prerequisites = await probePrerequisites(manifest.prerequisites, {
        env: this.env,
        platform: this.platform,
        exec: this.probeExec,
      })
      return this.buildPreview(spec, mode, manifest, compat, prerequisites)
    } finally {
      for (const dir of cleanupDirs) {
        rmSync(dir, { recursive: true, force: true })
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

    mkdirSync(this.pluginsDir, { recursive: true, mode: 0o700 })
    const logs: PluginStepExecutionLog[] = []
    const cleanupDirs: string[] = []
    let backupDir: string | undefined

    try {
      let workDir: string
      if (mode === 'link' && spec.kind === 'local') {
        if (!existsSync(spec.path) || !statSync(spec.path).isDirectory()) {
          throw new Error(`plugin source directory does not exist: ${spec.path}`)
        }
        workDir = realpathSync(spec.path)
      } else {
        const stageDir = this.makeTempDir('install')
        cleanupDirs.push(stageDir)
        workDir = await this.acquireToDir(spec, stageDir, cleanupDirs)
      }

      const manifest = loadPluginManifest(workDir, {
        hubVersion: this.hubVersion,
        platform: this.platform,
        env: this.env,
        checkBinaries: false,
      })
      const compat = checkPluginCompatibility(manifest.requirements, {
        hubVersion: this.hubVersion,
        platform: this.platform,
      })
      let prerequisites = await probePrerequisites(manifest.prerequisites, {
        env: this.env,
        platform: this.platform,
        exec: this.probeExec,
      })
      if (input.confirm) {
        const preview = this.buildPreview(spec, mode, manifest, compat, prerequisites)
        const approved = await input.confirm(preview)
        if (!approved) {
          throw new PluginConfirmationRequiredError(preview)
        }
      }
      if (!compat.ok) {
        throw new Error(compat.error)
      }

      const destDir = join(this.pluginsDir, manifest.id)
      const destExists = existsSync(destDir)
      if (destExists && !input.force) {
        if (
          mode === 'managed' &&
          spec.kind === 'local' &&
          realpathSync(spec.path) === realpathSync(destDir)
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
            return this.writeFailedInstallResult(
              destDir,
              manifest,
              mode,
              prerequisites,
              logs,
              stepLog.stderr || `prerequisite "${p.id}" installation failed`,
            )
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
            workDir,
            step.timeoutSec,
          )
          logs.push(stepLog)
          if (!stepLog.ok) {
            return this.writeFailedInstallResult(
              destDir,
              manifest,
              mode,
              prerequisites,
              logs,
              stepLog.stderr || `setup step "${step.label}" failed`,
            )
          }
        }
      }

      const selfCheck = input.skipSelfCheck ? undefined : await this.selfCheckPlugin(manifest)
      const now = this.now()
      const prevMeta = destExists ? this.loadExistingInfo(manifest.id).meta : undefined

      await input.onBeforeSwap?.(manifest.id)

      if (destExists) {
        backupDir = join(this.pluginsDir, `.backup-${manifest.id}-${now}`)
        renameSync(destDir, backupDir)
      }

      try {
        if (mode === 'link') {
          mkdirSync(destDir, { recursive: true, mode: 0o700 })
          writeInstallMeta(destDir, {
            mode: 'link',
            sourceDir: workDir,
            source: spec.raw,
            ...(manifest.version ? { version: manifest.version } : {}),
            installedAt: prevMeta?.installedAt ?? now,
            updatedAt: now,
          })
        } else {
          const checksum = computePluginChecksum(workDir)
          renameSync(workDir, destDir)
          const idx = cleanupDirs.indexOf(workDir)
          if (idx >= 0) cleanupDirs.splice(idx, 1)
          writeInstallMeta(destDir, {
            mode: 'managed',
            source: spec.raw,
            ...(manifest.version ? { version: manifest.version } : {}),
            checksum,
            installedAt: prevMeta?.installedAt ?? now,
            updatedAt: now,
          })
        }

        const logPath = join(destDir, 'install.log')
        if (backupDir && existsSync(join(backupDir, 'install.log'))) {
          try {
            const oldLog = readFileSync(join(backupDir, 'install.log'), 'utf8')
            writeFileSync(logPath, oldLog, 'utf8')
          } catch {
            // ignore
          }
        }
        this.appendInstallLogs(logPath, logs)

        await input.onAfterSwap?.(manifest.id)

        if (backupDir && existsSync(backupDir)) {
          rmSync(backupDir, { recursive: true, force: true })
          backupDir = undefined
        }

        const installed = loadPluginManifest(destDir, {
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
          ...(existsSync(logPath) ? { installLogPath: logPath } : {}),
          ...(selfCheck ? { selfCheck } : {}),
        }
      } catch (swapErr) {
        let rolledBack = false
        if (backupDir && existsSync(backupDir)) {
          rmSync(destDir, { recursive: true, force: true })
          renameSync(backupDir, destDir)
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
        rmSync(dir, { recursive: true, force: true })
      }
    }
  }

  private writeFailedInstallResult(
    destDir: string,
    manifest: InstalledPluginManifest,
    mode: PluginInstallMode,
    prerequisites: PluginPrerequisiteStatus[],
    logs: PluginStepExecutionLog[],
    error: string,
  ): PluginInstallResult {
    let installLogPath: string | undefined
    if (existsSync(destDir)) {
      installLogPath = join(destDir, 'install.log')
      this.appendInstallLogs(installLogPath, logs)
    } else {
      const failLogDir = join(this.pluginsDir, '.logs')
      mkdirSync(failLogDir, { recursive: true, mode: 0o700 })
      installLogPath = join(failLogDir, `${manifest.id}.install.log`)
      this.appendInstallLogs(installLogPath, logs)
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
    if (!existsSync(entryDir)) {
      throw new Error(`plugin "${id}" is not installed`)
    }
    const manifest = loadPluginManifest(entryDir, {
      hubVersion: this.hubVersion,
      platform: this.platform,
      env: this.env,
      checkBinaries: false,
    })
    const mode: PluginInstallMode = manifest.installMeta?.mode ?? 'managed'
    const logPath = join(entryDir, 'install.log')
    const logs: PluginStepExecutionLog[] = []

    let prerequisites = await probePrerequisites(manifest.prerequisites, {
      env: this.env,
      platform: this.platform,
      exec: this.probeExec,
    })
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
          this.appendInstallLogs(logPath, logs)
          return {
            ok: false,
            plugin: { ...manifest, prerequisiteStatus: prerequisites },
            installedDir: entryDir,
            mode,
            prerequisites,
            logs,
            installLogPath: logPath,
            error: stepLog.stderr || `prerequisite "${p.id}" installation failed`,
          }
        }
      }
      prerequisites = await probePrerequisites(manifest.prerequisites, {
        env: this.env,
        platform: this.platform,
        exec: this.probeExec,
      })
    }

    if (input.runSetup !== false && manifest.setup?.steps.length) {
      for (const step of manifest.setup.steps) {
        const stepLog = await this.runExecStepLogged(
          step.label,
          step.command,
          step.args ?? [],
          manifest.dir,
          step.timeoutSec,
        )
        logs.push(stepLog)
        if (!stepLog.ok) {
          this.appendInstallLogs(logPath, logs)
          return {
            ok: false,
            plugin: { ...manifest, prerequisiteStatus: prerequisites },
            installedDir: entryDir,
            mode,
            prerequisites,
            logs,
            installLogPath: logPath,
            error: stepLog.stderr || `setup step "${step.label}" failed`,
          }
        }
      }
    }

    this.appendInstallLogs(logPath, logs)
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
      ...(existsSync(logPath) ? { installLogPath: logPath } : {}),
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
    if (!existsSync(entryDir)) {
      throw new Error(`plugin "${id}" is not installed`)
    }
    const meta = readPluginInstallMetadata(entryDir)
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

  remove(input: {
    id: string
    force?: boolean
    findActiveIntegrations?: (pluginId: string, pluginDir: string) => string[]
  }): PluginRemoveResult {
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
    if (!existsSync(entryDir)) {
      return { ok: false, status: 404, error: `plugin "${id}" is not installed`, id }
    }
    let mode: PluginInstallMode = 'managed'
    let pluginDir = entryDir
    try {
      const meta = readPluginInstallMetadata(entryDir)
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
    rmSync(entryDir, { recursive: true, force: true })
    return { ok: true, id, mode, removedDir: entryDir }
  }

  readInstallLog(idRaw: string, opts?: { tailBytes?: number }): PluginLogsResult {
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
    const logPath = existsSync(primary) ? primary : existsSync(fallback) ? fallback : undefined
    if (!logPath) {
      if (!existsSync(entryDir)) {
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
    const raw = readFileSync(logPath)
    const truncated = raw.byteLength > tailBytes
    const content = truncated
      ? raw.subarray(raw.byteLength - tailBytes).toString('utf8')
      : raw.toString('utf8')
    return { ok: true, id, logPath, content, truncated }
  }
}
