// Local plugin manifest discovery (`<hubDir>/plugins/<id>/plugin.yaml`) with
// cross-platform `install.json` pointer support (`mode: 'link' | 'managed'`),
// `sa-plugin` v1 optional blocks (`requirements`, `prerequisites`, `setup`, `auth`),
// compatibility checking, and non-spawning prerequisite PATH probing.
// Malformed manifests are skipped with a structured log entry so a broken plugin
// package never breaks the Integrations page or Hub startup.
import { existsSync, lstatSync, readdirSync, readFileSync, realpathSync } from 'node:fs'
import { access, lstat, readdir, readFile, realpath } from 'node:fs/promises'
import { isAbsolute, join, relative, resolve, sep } from 'node:path'
import { parse } from 'yaml'
import { isForbiddenObjectKey } from '../../../config/integrations.ts'
import { expandHome } from '../../../config/path.ts'
import type {
  InstalledPluginManifest,
  PluginAuthManifestSpec,
  PluginConfigFieldCondition,
  PluginConfigFieldOption,
  PluginConfigFieldPredicate,
  PluginConfigFieldSchema,
  PluginConfigFieldType,
  PluginConfigScalar,
  PluginDisplayMeta,
  PluginInstallMetadata,
  PluginPrerequisiteInstallSpec,
  PluginPrerequisiteSpec,
  PluginPrerequisiteStatus,
  PluginRequirements,
  PluginSetupSpec,
  PluginSetupStepSpec,
} from '../../../domain/integration.ts'
import {
  checkPluginCompatibility,
  probePrerequisitesAsync,
  probePrerequisitesSync,
} from './prerequisites.ts'

export const PLUGIN_ID_RE = /^[a-z0-9][a-z0-9._-]{0,47}$/

function isPathContained(rootDir: string, targetPath: string): boolean {
  const rel = relative(rootDir, targetPath)
  return (
    Boolean(rel) &&
    !isAbsolute(rel) &&
    rel !== '..' &&
    !rel.startsWith(`..${sep}`) &&
    !rel.startsWith('../')
  )
}

export function validatePluginId(rawId: string): string {
  const id = rawId.trim().toLowerCase()
  if (!PLUGIN_ID_RE.test(id) || id.includes('..')) {
    throw new Error(`invalid plugin id "${rawId}"`)
  }
  return id
}

export function resolvePluginEntryDir(
  pluginsDir: string,
  rawId: string,
): { id: string; entryDir: string } {
  const id = validatePluginId(rawId)
  const root = resolve(pluginsDir)
  const entryDir = resolve(root, id)
  if (!isPathContained(root, entryDir)) {
    throw new Error(`invalid plugin id "${rawId}"`)
  }
  return { id, entryDir }
}
const VALID_FIELD_TYPES = new Set<PluginConfigFieldType>([
  'string',
  'number',
  'boolean',
  'enum',
  'string_list',
  'secret',
  'kv',
])
const VALID_AUTH_MANIFEST_MODES = new Set<PluginAuthManifestSpec['mode']>([
  'external_cli',
  'device_code',
  'browser_redirect',
  'none',
])

function isPlainObject(raw: unknown): raw is Record<string, unknown> {
  return Boolean(raw && typeof raw === 'object' && !Array.isArray(raw))
}

function optStr(raw: unknown): string | undefined {
  if (typeof raw !== 'string') return undefined
  const s = raw.trim()
  return s || undefined
}

function expandPathArg(raw: string, pluginDir: string): string {
  const rawTrimmed = raw.trim()
  const trimmed = expandHome(rawTrimmed)
  if (trimmed.startsWith('./') || trimmed.startsWith('../')) return resolve(pluginDir, trimmed)
  if (trimmed !== rawTrimmed) return trimmed
  return raw
}

function expandCommand(raw: string, pluginDir: string): string {
  const trimmed = raw.trim()
  if (trimmed === 'node') return process.execPath
  return expandPathArg(trimmed, pluginDir)
}

function parseDisplay(raw: unknown): PluginDisplayMeta | undefined {
  if (!isPlainObject(raw)) return undefined
  const label = optStr(raw.label)
  const avatar = optStr(raw.avatar)
  const accentColor = optStr(raw.accentColor)
  if (!label && !avatar && !accentColor) return undefined
  return {
    ...(label ? { label } : {}),
    ...(avatar ? { avatar } : {}),
    ...(accentColor ? { accentColor } : {}),
  }
}

function parseStringMap(raw: unknown): Record<string, string> | undefined {
  if (!isPlainObject(raw)) return undefined
  const out: Record<string, string> = {}
  for (const [k, v] of Object.entries(raw)) {
    const key = k.trim()
    if (!key || typeof v !== 'string') continue
    out[key] = v
  }
  return Object.keys(out).length > 0 ? out : undefined
}

function parseOptions(raw: unknown): PluginConfigFieldOption[] | undefined {
  if (!Array.isArray(raw)) return undefined
  const out: PluginConfigFieldOption[] = []
  for (const item of raw) {
    if (typeof item === 'string') {
      const value = item.trim()
      if (value) out.push({ value })
    } else if (isPlainObject(item)) {
      const value = optStr(item.value)
      if (!value) continue
      const label = optStr(item.label)
      out.push({ value, ...(label ? { label } : {}) })
    }
  }
  return out.length > 0 ? out : undefined
}

function isConfigScalar(raw: unknown): raw is PluginConfigScalar {
  if (typeof raw === 'string' || typeof raw === 'boolean') return true
  return typeof raw === 'number' && Number.isFinite(raw)
}

function parseScalarList(raw: unknown, label: string): PluginConfigScalar[] {
  if (!Array.isArray(raw) || raw.length === 0) {
    throw new Error(`${label} must be a non-empty list of strings, numbers, or booleans`)
  }
  const out: PluginConfigScalar[] = []
  for (const item of raw) {
    if (!isConfigScalar(item)) {
      throw new Error(`${label} must contain only strings, numbers, or booleans`)
    }
    out.push(item)
  }
  return out
}

const VALID_CONDITION_KEYS = new Set(['equals', 'notEquals', 'not', 'in', 'notIn'])

function parseFieldCondition(raw: unknown, label: string): PluginConfigFieldCondition {
  if (isConfigScalar(raw)) {
    return { equals: raw }
  }
  if (Array.isArray(raw)) {
    return { in: parseScalarList(raw, label) }
  }
  if (!isPlainObject(raw)) {
    throw new Error(`${label} must be a scalar, list, or condition object`)
  }
  const entries = Object.entries(raw)
  if (entries.length === 0) {
    throw new Error(`${label} must specify at least one condition operator`)
  }
  const out: PluginConfigFieldCondition = {}
  for (const [op, val] of entries) {
    if (!VALID_CONDITION_KEYS.has(op)) {
      throw new Error(`${label} has unsupported operator "${op}"`)
    }
    if (op === 'equals') {
      if (!isConfigScalar(val)) {
        throw new Error(`${label}.equals must be a string, number, or boolean`)
      }
      out.equals = val
    } else if (op === 'notEquals' || op === 'not') {
      if (!isConfigScalar(val)) {
        throw new Error(`${label}.${op} must be a string, number, or boolean`)
      }
      if (out.notEquals !== undefined && out.notEquals !== val) {
        throw new Error(`${label} cannot specify conflicting "not" and "notEquals" values`)
      }
      out.notEquals = val
    } else if (op === 'in') {
      out.in = parseScalarList(val, `${label}.in`)
    } else if (op === 'notIn') {
      out.notIn = parseScalarList(val, `${label}.notIn`)
    }
  }
  return out
}

function parseFieldPredicate(raw: unknown, label: string): PluginConfigFieldPredicate | undefined {
  if (raw === undefined || raw === null) return undefined
  if (!isPlainObject(raw)) {
    throw new Error(`${label} must be an object`)
  }
  const out: PluginConfigFieldPredicate = {}
  for (const [rawKey, rawCond] of Object.entries(raw)) {
    const condKey = rawKey.trim()
    if (!condKey) {
      throw new Error(`${label} contains an empty field key`)
    }
    if (isForbiddenObjectKey(condKey)) {
      throw new Error(`${label} contains forbidden key "${condKey}"`)
    }
    out[condKey] = parseFieldCondition(rawCond, `${label}.${condKey}`)
  }
  if (Object.keys(out).length === 0) {
    throw new Error(`${label} must specify at least one field condition`)
  }
  return out
}

function parseConfigSchema(raw: unknown, id: string): PluginConfigFieldSchema[] | undefined {
  if (raw === undefined || raw === null) return undefined
  if (!Array.isArray(raw)) throw new Error(`plugin "${id}": configSchema must be a list`)
  const out: PluginConfigFieldSchema[] = []
  const seen = new Set<string>()
  for (let i = 0; i < raw.length; i++) {
    const item = raw[i]
    if (!isPlainObject(item))
      throw new Error(`plugin "${id}": configSchema[${i}] must be an object`)
    const key = optStr(item.key)
    if (!key) throw new Error(`plugin "${id}": configSchema[${i}].key is required`)
    if (isForbiddenObjectKey(key)) {
      throw new Error(`plugin "${id}": configSchema[${i}].key "${key}" is forbidden`)
    }
    if (seen.has(key)) throw new Error(`plugin "${id}": duplicate configSchema key "${key}"`)
    seen.add(key)
    const label = optStr(item.label) ?? key
    const typeRaw = optStr(item.type) as PluginConfigFieldType | undefined
    if (!typeRaw || !VALID_FIELD_TYPES.has(typeRaw)) {
      throw new Error(`plugin "${id}": configSchema.${key}.type "${String(item.type)}" is invalid`)
    }
    const description = optStr(item.description)
    const placeholder = optStr(item.placeholder)
    const options = parseOptions(item.options)
    const section =
      item.section === 'advanced' ? 'advanced' : item.section === 'basic' ? 'basic' : undefined
    const visibleWhen = parseFieldPredicate(
      item.visibleWhen,
      `plugin "${id}": configSchema.${key}.visibleWhen`,
    )
    const requiredWhen = parseFieldPredicate(
      item.requiredWhen,
      `plugin "${id}": configSchema.${key}.requiredWhen`,
    )
    out.push({
      key,
      label,
      type: typeRaw,
      ...(item.required === true ? { required: true } : {}),
      ...(description ? { description } : {}),
      ...(placeholder ? { placeholder } : {}),
      ...(item.defaultValue !== undefined ? { defaultValue: item.defaultValue } : {}),
      ...(options ? { options } : {}),
      ...(section ? { section } : {}),
      ...(visibleWhen ? { visibleWhen } : {}),
      ...(requiredWhen ? { requiredWhen } : {}),
    })
  }
  return out.length > 0 ? out : undefined
}

function parseRequirements(raw: unknown, id: string): PluginRequirements | undefined {
  if (raw === undefined || raw === null) return undefined
  if (!isPlainObject(raw)) throw new Error(`plugin "${id}": requirements must be an object`)
  const protocol = optStr(raw.protocol)
  const hub = optStr(raw.hub)
  let os: string[] | undefined
  if (raw.os !== undefined && raw.os !== null) {
    if (!Array.isArray(raw.os) || !raw.os.every((x) => typeof x === 'string')) {
      throw new Error(`plugin "${id}": requirements.os must be a list of strings`)
    }
    const cleaned = (raw.os as string[]).map((x) => x.trim().toLowerCase()).filter(Boolean)
    if (cleaned.length > 0) os = cleaned
  }
  if (!protocol && !hub && !os) return undefined
  return {
    ...(protocol ? { protocol } : {}),
    ...(hub ? { hub } : {}),
    ...(os ? { os } : {}),
  }
}

function parsePrerequisiteInstall(
  raw: unknown,
  label: string,
): PluginPrerequisiteInstallSpec | undefined {
  if (raw === undefined || raw === null) return undefined
  if (!isPlainObject(raw)) throw new Error(`${label} must be an object`)
  const darwin = optStr(raw.darwin)
  const linux = optStr(raw.linux)
  const win32 = optStr(raw.win32)
  const fallback = optStr(raw.default)
  const manualUrl = optStr(raw.manualUrl)
  if (!darwin && !linux && !win32 && !fallback && !manualUrl) return undefined
  return {
    ...(darwin ? { darwin } : {}),
    ...(linux ? { linux } : {}),
    ...(win32 ? { win32 } : {}),
    ...(fallback ? { default: fallback } : {}),
    ...(manualUrl ? { manualUrl } : {}),
  }
}

function parsePrerequisites(raw: unknown, id: string): PluginPrerequisiteSpec[] | undefined {
  if (raw === undefined || raw === null) return undefined
  if (!Array.isArray(raw)) throw new Error(`plugin "${id}": prerequisites must be a list`)
  const out: PluginPrerequisiteSpec[] = []
  const seen = new Set<string>()
  for (let i = 0; i < raw.length; i++) {
    const item = raw[i]
    if (!isPlainObject(item))
      throw new Error(`plugin "${id}": prerequisites[${i}] must be an object`)
    const pid = optStr(item.id)
    if (!pid) throw new Error(`plugin "${id}": prerequisites[${i}].id is required`)
    if (seen.has(pid)) throw new Error(`plugin "${id}": duplicate prerequisite id "${pid}"`)
    seen.add(pid)
    const command = optStr(item.command)
    if (!command) throw new Error(`plugin "${id}": prerequisites.${pid}.command is required`)
    const label = optStr(item.label) ?? command
    const kindRaw = optStr(item.kind) ?? 'binary'
    if (kindRaw !== 'binary' && kindRaw !== 'runtime') {
      throw new Error(
        `plugin "${id}": prerequisites.${pid}.kind "${kindRaw}" must be "binary" or "runtime"`,
      )
    }
    let checkArgs: string[] | undefined
    if (item.checkArgs !== undefined && item.checkArgs !== null) {
      if (!Array.isArray(item.checkArgs) || !item.checkArgs.every((x) => typeof x === 'string')) {
        throw new Error(`plugin "${id}": prerequisites.${pid}.checkArgs must be a list of strings`)
      }
      checkArgs = (item.checkArgs as string[]).map((x) => x.trim()).filter(Boolean)
    }
    const versionRegex = optStr(item.versionRegex)
    const minVersion = optStr(item.minVersion)
    const install = parsePrerequisiteInstall(
      item.install,
      `plugin "${id}": prerequisites.${pid}.install`,
    )
    out.push({
      id: pid,
      label,
      kind: kindRaw,
      command,
      ...(checkArgs?.length ? { checkArgs } : {}),
      ...(versionRegex ? { versionRegex } : {}),
      ...(minVersion ? { minVersion } : {}),
      ...(item.optional === true ? { optional: true } : {}),
      ...(install ? { install } : {}),
    })
  }
  return out.length > 0 ? out : undefined
}

function parseSetup(raw: unknown, id: string): PluginSetupSpec | undefined {
  if (raw === undefined || raw === null) return undefined
  if (!isPlainObject(raw)) throw new Error(`plugin "${id}": setup must be an object`)
  if (raw.steps === undefined || raw.steps === null) return undefined
  if (!Array.isArray(raw.steps)) throw new Error(`plugin "${id}": setup.steps must be a list`)
  const steps: PluginSetupStepSpec[] = []
  for (let i = 0; i < raw.steps.length; i++) {
    const item = raw.steps[i]
    if (!isPlainObject(item)) throw new Error(`plugin "${id}": setup.steps[${i}] must be an object`)
    const command = optStr(item.command)
    if (!command) throw new Error(`plugin "${id}": setup.steps[${i}].command is required`)
    const label = optStr(item.label) ?? command
    let args: string[] | undefined
    if (item.args !== undefined && item.args !== null) {
      if (!Array.isArray(item.args) || !item.args.every((x) => typeof x === 'string')) {
        throw new Error(`plugin "${id}": setup.steps[${i}].args must be a list of strings`)
      }
      args = (item.args as string[]).filter((x) => x.length > 0)
    }
    let timeoutSec: number | undefined
    if (item.timeoutSec !== undefined && item.timeoutSec !== null) {
      const n = Number(item.timeoutSec)
      if (!Number.isFinite(n) || n < 1 || n > 1800) {
        throw new Error(`plugin "${id}": setup.steps[${i}].timeoutSec must be between 1 and 1800`)
      }
      timeoutSec = Math.floor(n)
    }
    steps.push({
      label,
      command,
      ...(args?.length ? { args } : {}),
      ...(timeoutSec !== undefined ? { timeoutSec } : {}),
    })
  }
  return steps.length > 0 ? { steps } : undefined
}

function parseAuthManifest(raw: unknown, id: string): PluginAuthManifestSpec | undefined {
  if (raw === undefined || raw === null) return undefined
  if (!isPlainObject(raw)) throw new Error(`plugin "${id}": auth must be an object`)
  const modeRaw = optStr(raw.mode)
  if (!modeRaw || !VALID_AUTH_MANIFEST_MODES.has(modeRaw as PluginAuthManifestSpec['mode'])) {
    throw new Error(`plugin "${id}": auth.mode "${String(raw.mode ?? '')}" is invalid`)
  }
  const loginCommand = optStr(raw.loginCommand)
  const description = optStr(raw.description)
  return {
    mode: modeRaw as PluginAuthManifestSpec['mode'],
    ...(loginCommand ? { loginCommand } : {}),
    ...(description ? { description } : {}),
  }
}

async function pathExistsAsync(filePath: string): Promise<boolean> {
  try {
    await access(filePath)
    return true
  } catch {
    return false
  }
}

function parseInstallMetadata(raw: unknown, entryDir: string): PluginInstallMetadata {
  if (!isPlainObject(raw)) {
    throw new Error(`invalid install.json in ${entryDir}: must be a JSON object`)
  }
  const mode = raw.mode === 'link' ? 'link' : raw.mode === 'managed' ? 'managed' : undefined
  if (!mode) {
    throw new Error(`invalid install.json in ${entryDir}: mode must be "managed" or "link"`)
  }
  const sourceDir = optStr(raw.sourceDir)
  if (mode === 'link' && !sourceDir) {
    throw new Error(`invalid install.json in ${entryDir}: link mode requires sourceDir`)
  }
  const source = optStr(raw.source)
  const version = optStr(raw.version)
  const checksum = optStr(raw.checksum)
  const installedAt =
    typeof raw.installedAt === 'number' && Number.isFinite(raw.installedAt)
      ? raw.installedAt
      : undefined
  const updatedAt =
    typeof raw.updatedAt === 'number' && Number.isFinite(raw.updatedAt) ? raw.updatedAt : undefined
  return {
    mode,
    ...(sourceDir ? { sourceDir } : {}),
    ...(source ? { source } : {}),
    ...(version ? { version } : {}),
    ...(checksum ? { checksum } : {}),
    ...(installedAt !== undefined ? { installedAt } : {}),
    ...(updatedAt !== undefined ? { updatedAt } : {}),
  }
}

function readContainedRegularFileSync(rootDir: string, fileName: string): string | undefined {
  const filePath = join(rootDir, fileName)
  let st
  try {
    st = lstatSync(filePath)
  } catch (err) {
    if ((err as NodeJS.ErrnoException)?.code === 'ENOENT') return undefined
    throw err
  }
  if (st.isSymbolicLink()) {
    throw new Error(`disallowed symbolic link: ${fileName} in ${rootDir}`)
  }
  if (!st.isFile()) {
    throw new Error(`expected regular file: ${fileName} in ${rootDir}`)
  }
  const realRoot = realpathSync(rootDir)
  const realFile = realpathSync(filePath)
  if (!isPathContained(realRoot, realFile)) {
    throw new Error(`file path escapes plugin directory: ${fileName} in ${rootDir}`)
  }
  return readFileSync(realFile, 'utf8')
}

async function readContainedRegularFileAsync(
  rootDir: string,
  fileName: string,
): Promise<string | undefined> {
  const filePath = join(rootDir, fileName)
  let st
  try {
    st = await lstat(filePath)
  } catch (err) {
    if ((err as NodeJS.ErrnoException)?.code === 'ENOENT') return undefined
    throw err
  }
  if (st.isSymbolicLink()) {
    throw new Error(`disallowed symbolic link: ${fileName} in ${rootDir}`)
  }
  if (!st.isFile()) {
    throw new Error(`expected regular file: ${fileName} in ${rootDir}`)
  }
  const [realRoot, realFile] = await Promise.all([realpath(rootDir), realpath(filePath)])
  if (!isPathContained(realRoot, realFile)) {
    throw new Error(`file path escapes plugin directory: ${fileName} in ${rootDir}`)
  }
  return readFile(realFile, 'utf8')
}

export function readPluginInstallMetadata(entryDir: string): PluginInstallMetadata | undefined {
  const rawText = readContainedRegularFileSync(entryDir, 'install.json')
  if (rawText === undefined) return undefined
  const raw = JSON.parse(rawText) as unknown
  return parseInstallMetadata(raw, entryDir)
}

export async function readPluginInstallMetadataAsync(
  entryDir: string,
): Promise<PluginInstallMetadata | undefined> {
  const rawText = await readContainedRegularFileAsync(entryDir, 'install.json')
  if (rawText === undefined) return undefined
  const raw = JSON.parse(rawText) as unknown
  return parseInstallMetadata(raw, entryDir)
}

export interface LoadPluginManifestOptions {
  hubVersion?: string
  platform?: NodeJS.Platform
  env?: NodeJS.ProcessEnv
  checkBinaries?: boolean
}

interface ParsedManifestCore {
  base: InstalledPluginManifest
  prerequisites?: PluginPrerequisiteSpec[]
}

function parseManifestCore(
  raw: unknown,
  pluginDir: string,
  installMeta: PluginInstallMetadata | undefined,
  opts?: LoadPluginManifestOptions,
): ParsedManifestCore {
  if (!isPlainObject(raw)) throw new Error('manifest must be a YAML object')
  const id = (optStr(raw.id) ?? '').toLowerCase()
  if (!PLUGIN_ID_RE.test(id) || id.includes('..')) {
    throw new Error(`invalid plugin id "${String(raw.id ?? '')}"`)
  }
  const name = optStr(raw.name) ?? id
  const version = optStr(raw.version)
  const description = optStr(raw.description)
  const sourceName = optStr(raw.sourceName)?.toLowerCase()
  const humanChannel = typeof raw.humanChannel === 'boolean' ? raw.humanChannel : undefined
  const display = parseDisplay(raw.display)
  const requirements = parseRequirements(raw.requirements, id)
  const prerequisites = parsePrerequisites(raw.prerequisites, id)
  const setup = parseSetup(raw.setup, id)
  const auth = parseAuthManifest(raw.auth, id)

  if (!isPlainObject(raw.entry)) throw new Error(`plugin "${id}": entry must be an object`)
  const rawCommand = optStr(raw.entry.command)
  if (!rawCommand) throw new Error(`plugin "${id}": entry.command is required`)
  const command = expandCommand(rawCommand, pluginDir)
  let args: string[] | undefined
  if (raw.entry.args !== undefined && raw.entry.args !== null) {
    if (!Array.isArray(raw.entry.args) || !raw.entry.args.every((x) => typeof x === 'string')) {
      throw new Error(`plugin "${id}": entry.args must be a list of strings`)
    }
    const expanded = (raw.entry.args as string[])
      .map((a) => expandPathArg(a, pluginDir))
      .filter((a) => a.length > 0)
    if (expanded.length > 0) args = expanded
  }
  const env = parseStringMap(raw.entry.env)

  let capabilities: InstalledPluginManifest['capabilities']
  if (isPlainObject(raw.capabilities)) {
    capabilities = {
      ...(typeof raw.capabilities.channel === 'boolean'
        ? { channel: raw.capabilities.channel }
        : {}),
      ...(typeof raw.capabilities.notices === 'boolean'
        ? { notices: raw.capabilities.notices }
        : {}),
      ...(typeof raw.capabilities.webhookTransform === 'boolean'
        ? { webhookTransform: raw.capabilities.webhookTransform }
        : {}),
      ...(typeof raw.capabilities.auth === 'boolean' ? { auth: raw.capabilities.auth } : {}),
    }
  }

  const configSchema = parseConfigSchema(raw.configSchema, id)
  const compat = checkPluginCompatibility(requirements, {
    hubVersion: opts?.hubVersion,
    platform: opts?.platform,
  })

  return {
    prerequisites,
    base: {
      id,
      name,
      ...(version ? { version } : {}),
      ...(description ? { description } : {}),
      ...(sourceName ? { sourceName } : {}),
      ...(humanChannel !== undefined ? { humanChannel } : {}),
      ...(display ? { display } : {}),
      ...(requirements ? { requirements } : {}),
      ...(prerequisites ? { prerequisites } : {}),
      ...(setup ? { setup } : {}),
      ...(auth ? { auth } : {}),
      entry: {
        command,
        ...(args ? { args } : {}),
        ...(env ? { env } : {}),
      },
      ...(capabilities && Object.keys(capabilities).length > 0 ? { capabilities } : {}),
      ...(configSchema ? { configSchema } : {}),
      ...(installMeta ? { installMeta } : {}),
      ...(!compat.ok ? { compatibilityError: compat.error } : {}),
      dir: pluginDir,
    },
  }
}

function finalizeManifest(
  base: InstalledPluginManifest,
  extras: {
    prerequisiteStatus?: PluginPrerequisiteStatus[]
    overviewPath?: string
    installLogPath?: string
  },
): InstalledPluginManifest {
  const { dir, ...rest } = base
  return {
    ...rest,
    ...(extras.prerequisiteStatus ? { prerequisiteStatus: extras.prerequisiteStatus } : {}),
    ...(extras.overviewPath ? { overviewPath: extras.overviewPath } : {}),
    ...(extras.installLogPath ? { installLogPath: extras.installLogPath } : {}),
    dir,
  }
}

function parseManifest(
  raw: unknown,
  pluginDir: string,
  entryDir: string,
  installMeta: PluginInstallMetadata | undefined,
  opts?: LoadPluginManifestOptions,
): InstalledPluginManifest {
  const { base, prerequisites } = parseManifestCore(raw, pluginDir, installMeta, opts)
  const prerequisiteStatus =
    opts?.checkBinaries === false || !prerequisites?.length
      ? undefined
      : probePrerequisitesSync(prerequisites, { env: opts?.env, platform: opts?.platform })
  const overviewCandidate = join(pluginDir, 'OVERVIEW.md')
  const overviewPath = existsSync(overviewCandidate) ? overviewCandidate : undefined
  const logCandidate = join(entryDir, 'install.log')
  const installLogPath = existsSync(logCandidate) ? logCandidate : undefined
  return finalizeManifest(base, { prerequisiteStatus, overviewPath, installLogPath })
}

async function parseManifestAsync(
  raw: unknown,
  pluginDir: string,
  entryDir: string,
  installMeta: PluginInstallMetadata | undefined,
  opts?: LoadPluginManifestOptions,
): Promise<InstalledPluginManifest> {
  const { base, prerequisites } = parseManifestCore(raw, pluginDir, installMeta, opts)
  const overviewCandidate = join(pluginDir, 'OVERVIEW.md')
  const logCandidate = join(entryDir, 'install.log')
  const [prerequisiteStatus, hasOverview, hasInstallLog] = await Promise.all([
    opts?.checkBinaries === false || !prerequisites?.length
      ? Promise.resolve(undefined)
      : probePrerequisitesAsync(prerequisites, { env: opts?.env, platform: opts?.platform }),
    pathExistsAsync(overviewCandidate),
    pathExistsAsync(logCandidate),
  ])
  return finalizeManifest(base, {
    prerequisiteStatus,
    overviewPath: hasOverview ? overviewCandidate : undefined,
    installLogPath: hasInstallLog ? logCandidate : undefined,
  })
}

export function loadPluginManifest(
  pluginOrEntryDir: string,
  opts?: LoadPluginManifestOptions,
): InstalledPluginManifest {
  const entryDir = resolve(pluginOrEntryDir)
  const installMeta = readPluginInstallMetadata(entryDir)
  const effectiveDir =
    installMeta?.mode === 'link' && installMeta.sourceDir
      ? resolve(expandHome(installMeta.sourceDir.trim()))
      : entryDir
  const rawYaml =
    readContainedRegularFileSync(effectiveDir, 'plugin.yaml') ??
    readContainedRegularFileSync(effectiveDir, 'plugin.yml')
  if (rawYaml === undefined) {
    throw new Error(`no plugin.yaml (or plugin.yml) found in ${effectiveDir}`)
  }
  const doc = parse(rawYaml)
  return parseManifest(doc, effectiveDir, entryDir, installMeta, opts)
}

export async function loadPluginManifestAsync(
  pluginOrEntryDir: string,
  opts?: LoadPluginManifestOptions,
): Promise<InstalledPluginManifest> {
  const entryDir = resolve(pluginOrEntryDir)
  const installMeta = await readPluginInstallMetadataAsync(entryDir)
  const effectiveDir =
    installMeta?.mode === 'link' && installMeta.sourceDir
      ? resolve(expandHome(installMeta.sourceDir.trim()))
      : entryDir
  let rawYaml: string | undefined
  for (const fileName of ['plugin.yaml', 'plugin.yml']) {
    rawYaml = await readContainedRegularFileAsync(effectiveDir, fileName)
    if (rawYaml !== undefined) break
  }
  if (rawYaml === undefined) {
    throw new Error(`no plugin.yaml (or plugin.yml) found in ${effectiveDir}`)
  }
  const doc = parse(rawYaml)
  return parseManifestAsync(doc, effectiveDir, entryDir, installMeta, opts)
}

export function discoverInstalledPlugins(
  pluginsDir: string | undefined,
  log?: (entry: Record<string, unknown>) => void,
  opts?: LoadPluginManifestOptions,
): InstalledPluginManifest[] {
  if (!pluginsDir || !existsSync(pluginsDir)) return []
  let entries: string[]
  try {
    entries = readdirSync(pluginsDir)
  } catch (err) {
    log?.({
      kind: 'plugin.manifest_error',
      dir: pluginsDir,
      error: err instanceof Error ? err.message : String(err),
    })
    return []
  }

  const byId = new Map<string, InstalledPluginManifest>()
  for (const name of entries) {
    if (name.startsWith('.')) continue
    const dir = join(pluginsDir, name)
    let st
    try {
      st = lstatSync(dir)
    } catch {
      continue
    }
    if (st.isSymbolicLink()) {
      log?.({
        kind: 'plugin.manifest_error',
        dir,
        error: `disallowed symbolic link: plugin directory ${dir}`,
      })
      continue
    }
    if (!st.isDirectory()) continue
    const hasManifestOrPointer =
      existsSync(join(dir, 'plugin.yaml')) ||
      existsSync(join(dir, 'plugin.yml')) ||
      existsSync(join(dir, 'install.json'))
    if (!hasManifestOrPointer) continue
    try {
      const manifest = loadPluginManifest(dir, opts)
      byId.set(manifest.id, manifest)
    } catch (err) {
      log?.({
        kind: 'plugin.manifest_error',
        dir,
        error: err instanceof Error ? err.message : String(err),
      })
    }
  }
  return [...byId.values()].sort((a, b) => a.id.localeCompare(b.id))
}

export async function discoverInstalledPluginsAsync(
  pluginsDir: string | undefined,
  log?: (entry: Record<string, unknown>) => void,
  opts?: LoadPluginManifestOptions,
): Promise<InstalledPluginManifest[]> {
  if (!pluginsDir) return []
  let entries: string[]
  try {
    entries = await readdir(pluginsDir)
  } catch (err) {
    if ((err as NodeJS.ErrnoException)?.code === 'ENOENT') return []
    log?.({
      kind: 'plugin.manifest_error',
      dir: pluginsDir,
      error: err instanceof Error ? err.message : String(err),
    })
    return []
  }

  const discovered = await Promise.all(
    entries.map(async (name): Promise<InstalledPluginManifest | null> => {
      if (name.startsWith('.')) return null
      const dir = join(pluginsDir, name)
      let st
      try {
        st = await lstat(dir)
      } catch {
        return null
      }
      if (st.isSymbolicLink()) {
        log?.({
          kind: 'plugin.manifest_error',
          dir,
          error: `disallowed symbolic link: plugin directory ${dir}`,
        })
        return null
      }
      if (!st.isDirectory()) return null
      const [hasYaml, hasYml, hasInstallJson] = await Promise.all([
        pathExistsAsync(join(dir, 'plugin.yaml')),
        pathExistsAsync(join(dir, 'plugin.yml')),
        pathExistsAsync(join(dir, 'install.json')),
      ])
      if (!hasYaml && !hasYml && !hasInstallJson) return null
      try {
        return await loadPluginManifestAsync(dir, opts)
      } catch (err) {
        log?.({
          kind: 'plugin.manifest_error',
          dir,
          error: err instanceof Error ? err.message : String(err),
        })
        return null
      }
    }),
  )

  const byId = new Map<string, InstalledPluginManifest>()
  for (const manifest of discovered) {
    if (manifest) byId.set(manifest.id, manifest)
  }
  return [...byId.values()].sort((a, b) => a.id.localeCompare(b.id))
}
