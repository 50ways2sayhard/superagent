// workers.yaml (§8.3): which agents this machine can run. Used by `superagent serve` to build the
// in-process Runner.
import { createHash } from 'node:crypto'
import { lstat, readdir, readFile, realpath, stat } from 'node:fs/promises'
import { basename, isAbsolute, join, relative, resolve, sep } from 'node:path'
import { parse } from 'yaml'
import type {
  LocalSkillSummary,
  RuntimeProbeResult,
  SkillFileContent,
} from '../../protocol/assignment.ts'
import {
  expandHome,
  loadRunnerConfigFileAsync,
  saveRunnerProfiles,
  toProfileInfo,
  type LocalSkillConfig,
  type ProfileConfig,
  type RunnerConfig,
} from '../../config/workers.ts'
import type { AgentAdapter, InstalledSkill } from './agents/adapter.ts'
import { ClaudeCodeAdapter } from './agents/claude-code.ts'
import { CodexAdapter } from './agents/codex.ts'
import { PiAdapter } from './agents/pi.ts'

export {
  expandHome,
  saveRunnerProfiles,
  toProfileInfo,
  type LocalSkillConfig,
  type ProfileConfig,
  type RunnerConfig,
}

export interface DiscoveredLocalSkill extends InstalledSkill {
  bind: 'always' | 'match'
  when?: { capability?: string }
  report: 'name_and_hash' | 'none'
  summary?: LocalSkillSummary
}

export interface LoadedRunner {
  config: RunnerConfig
  agents: Record<string, AgentAdapter>
  workRoot: string
  localSkills: DiscoveredLocalSkill[]
}

export async function loadRunnerConfig(
  path: string,
  opts: { allowEmpty?: boolean } = {},
): Promise<LoadedRunner> {
  const c = await loadRunnerConfigFileAsync(path, opts)
  const agents: Record<string, AgentAdapter> = Object.fromEntries(
    c.profiles.map((p) => [p.id, adapterFor(p)]),
  )
  const localSkills = await discoverLocalSkills(c.skills?.local ?? [])
  return {
    config: c,
    agents,
    workRoot: expandHome(c.workspace.root),
    localSkills,
  }
}

interface ScannedSkillDir {
  version: string
  files: string[]
  description?: string
  frontmatter?: Record<string, string>
}

async function statOrNull(p: string) {
  try {
    return await stat(p)
  } catch {
    return null
  }
}

function sortSkillFiles(files: string[]): string[] {
  return files.sort((a, b) => {
    if (a === 'SKILL.md') return -1
    if (b === 'SKILL.md') return 1
    return a.localeCompare(b)
  })
}

async function collectSkillFiles(
  dir: string,
): Promise<Array<{ rel: string; full: string }> | null> {
  let rootReal: string
  try {
    rootReal = await realpath(dir)
  } catch {
    return null
  }
  const collected: Array<{ rel: string; full: string }> = []
  const visitedDirs = new Set<string>([rootReal])
  const walk = async (current: string): Promise<void> => {
    let names: string[]
    try {
      names = (await readdir(current)).sort()
    } catch {
      return
    }
    for (const name of names) {
      if (name === '.git' || name === '.DS_Store') continue
      const full = join(current, name)
      let st
      try {
        st = await lstat(full)
      } catch {
        continue
      }
      let nextDirReal = full
      if (st.isSymbolicLink()) {
        try {
          const targetReal = await realpath(full)
          if (targetReal !== rootReal && !targetReal.startsWith(rootReal + sep)) continue
          st = await stat(targetReal)
          nextDirReal = targetReal
        } catch {
          continue
        }
      }
      if (st.isDirectory()) {
        if (visitedDirs.has(nextDirReal)) continue
        visitedDirs.add(nextDirReal)
        await walk(full)
      } else if (st.isFile()) {
        const rel = relative(rootReal, full).split(sep).join('/')
        collected.push({ rel, full })
      }
    }
  }
  await walk(rootReal)
  return collected
}

async function scanSkillDir(dir: string): Promise<ScannedSkillDir | null> {
  const collected = await collectSkillFiles(dir)
  if (!collected) return null

  collected.sort((a, b) => (a.rel < b.rel ? -1 : a.rel > b.rel ? 1 : 0))

  const hash = createHash('sha256')
  let description: string | undefined
  let frontmatter: Record<string, string> | undefined

  for (const { rel, full } of collected) {
    let buf: Buffer
    try {
      buf = await readFile(full)
    } catch {
      continue
    }
    hash.update(rel).update('\0').update(buf).update('\0')
    if (rel === 'SKILL.md') {
      try {
        const parsed = parseSkillFrontmatter(buf.toString('utf8'))
        if (Object.keys(parsed.frontmatter).length > 0) {
          frontmatter = parsed.frontmatter
          if (parsed.frontmatter.description) description = parsed.frontmatter.description
        }
      } catch {
        // ignore unreadable frontmatter
      }
    }
  }

  return {
    version: hash.digest('hex').slice(0, 16),
    files: sortSkillFiles(collected.map((entry) => entry.rel)),
    ...(description ? { description } : {}),
    ...(frontmatter ? { frontmatter } : {}),
  }
}

function buildLocalSkillSummary(
  skill: Pick<DiscoveredLocalSkill, 'name' | 'version' | 'bind' | 'when' | 'report'>,
  scanned: Pick<ScannedSkillDir, 'files' | 'description' | 'frontmatter'> | null,
): LocalSkillSummary {
  return {
    name: skill.name,
    version: skill.version,
    bind: skill.bind,
    ...(skill.when ? { when: skill.when } : {}),
    report: skill.report,
    ...(scanned?.description ? { description: scanned.description } : {}),
    ...(scanned?.frontmatter ? { frontmatter: scanned.frontmatter } : {}),
    files: scanned ? [...scanned.files] : [],
  }
}

async function discoverSingleSkill(
  name: string,
  dir: string,
  bind: 'always' | 'match',
  report: 'name_and_hash' | 'none',
  when?: { capability?: string },
): Promise<DiscoveredLocalSkill> {
  const scanned = await scanSkillDir(dir)
  const version = scanned?.version ?? createHash('sha256').digest('hex').slice(0, 16)
  const base: DiscoveredLocalSkill = {
    name,
    version,
    dir,
    bind,
    ...(when ? { when } : {}),
    report,
  }
  base.summary = buildLocalSkillSummary(base, scanned)
  return base
}

export async function discoverLocalSkills(
  configs: LocalSkillConfig[],
): Promise<DiscoveredLocalSkill[]> {
  const out: DiscoveredLocalSkill[] = []
  for (const cfg of configs) {
    const root = expandHome(cfg.path)
    const rootStat = await statOrNull(root)
    if (!rootStat?.isDirectory()) continue
    const bind = cfg.bind ?? 'always'
    const report = cfg.report ?? 'name_and_hash'
    if (await statOrNull(join(root, 'SKILL.md'))) {
      out.push(await discoverSingleSkill(`local/${basename(root)}`, root, bind, report, cfg.when))
    } else {
      let entries: string[]
      try {
        entries = (await readdir(root)).sort()
      } catch {
        continue
      }
      const candidates: Array<{ name: string; dir: string }> = []
      for (const entry of entries) {
        const sub = join(root, entry)
        const subStat = await statOrNull(sub)
        if (subStat?.isDirectory() && (await statOrNull(join(sub, 'SKILL.md')))) {
          candidates.push({ name: `${basename(root)}/${entry}`, dir: sub })
        }
      }
      const discovered: DiscoveredLocalSkill[] = new Array(candidates.length)
      let nextIndex = 0
      const workerCount = Math.min(4, candidates.length)
      await Promise.all(
        Array.from({ length: workerCount }, async () => {
          while (nextIndex < candidates.length) {
            const idx = nextIndex++
            const { name, dir } = candidates[idx]
            discovered[idx] = await discoverSingleSkill(name, dir, bind, report, cfg.when)
          }
        }),
      )
      out.push(...discovered)
    }
  }
  return out
}

export async function refreshLocalSkill(
  skill: DiscoveredLocalSkill,
): Promise<DiscoveredLocalSkill> {
  const scanned = await scanSkillDir(skill.dir)
  const version = scanned?.version ?? skill.version
  const next: DiscoveredLocalSkill = {
    ...skill,
    version,
  }
  next.summary = buildLocalSkillSummary(next, scanned)
  return next
}

export function adapterFor(
  p: Pick<
    ProfileConfig,
    | 'agent'
    | 'bin'
    | 'model'
    | 'effort'
    | 'permission_mode'
    | 'permissionMode'
    | 'sandbox_policy'
    | 'sandboxPolicy'
    | 'max_cost_usd'
    | 'maxCostUsd'
    | 'max_turns'
    | 'maxTurns'
    | 'env'
    | 'args'
    | 'pi_provider'
  >,
): AgentAdapter {
  switch (p.agent) {
    case 'codex':
      return new CodexAdapter({
        bin: p.bin,
        model: p.model,
        effort: p.effort,
        sandboxPolicy: p.sandboxPolicy ?? p.sandbox_policy,
        profileEnv: p.env,
        extraArgs: p.args,
      })
    case 'pi':
      return new PiAdapter({
        bin: p.bin,
        provider: p.pi_provider,
        model: p.model,
        thinkingLevel: p.effort,
        profileEnv: p.env,
        extraArgs: p.args,
      })
    default:
      return new ClaudeCodeAdapter({
        bin: p.bin,
        effort: p.effort,
        permissionMode: p.permissionMode ?? p.permission_mode,
        maxCostUsd: p.maxCostUsd ?? p.max_cost_usd,
        maxTurns: p.maxTurns ?? p.max_turns,
        profileEnv: p.env,
        extraArgs: [...(p.model ? ['--model', p.model] : []), ...(p.args ?? [])],
      })
  }
}

const MAX_SKILL_FILE_BYTES = 512 * 1024

export function parseSkillFrontmatter(markdown: string): {
  frontmatter: Record<string, string>
  body: string
} {
  const m = /^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/.exec(markdown)
  if (!m) return { frontmatter: {}, body: markdown }
  const body = markdown.slice(m[0].length)
  try {
    const parsed = parse(m[1])
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return { frontmatter: {}, body }
    }
    const frontmatter: Record<string, string> = {}
    for (const [k, v] of Object.entries(parsed as Record<string, unknown>)) {
      if (v === undefined || v === null) continue
      frontmatter[k] = typeof v === 'string' ? v.trim() : JSON.stringify(v)
    }
    return { frontmatter, body }
  } catch {
    return { frontmatter: {}, body: markdown }
  }
}

export async function listSkillFiles(dir: string): Promise<string[]> {
  const collected = await collectSkillFiles(dir)
  if (!collected) return []
  return sortSkillFiles(collected.map((entry) => entry.rel))
}

export async function summarizeLocalSkill(skill: DiscoveredLocalSkill): Promise<LocalSkillSummary> {
  const scanned = await scanSkillDir(skill.dir)
  return buildLocalSkillSummary(skill, scanned)
}

export async function readLocalSkillFile(
  skill: DiscoveredLocalSkill,
  relPath: string,
): Promise<SkillFileContent | null> {
  const trimmed = relPath.trim()
  if (!trimmed || trimmed.includes('\0') || isAbsolute(trimmed)) return null
  const normalized = trimmed.replaceAll('\\', '/')
  if (normalized.split('/').some((seg) => seg === '..' || seg === '')) return null
  let rootReal: string
  try {
    rootReal = await realpath(skill.dir)
  } catch {
    return null
  }
  const candidate = resolve(rootReal, normalized)
  if (candidate !== rootReal && !candidate.startsWith(rootReal + sep)) return null
  let targetReal: string
  try {
    targetReal = await realpath(candidate)
  } catch {
    return null
  }
  if (targetReal !== rootReal && !targetReal.startsWith(rootReal + sep)) return null
  let st
  try {
    st = await stat(targetReal)
  } catch {
    return null
  }
  if (!st.isFile() || st.size > MAX_SKILL_FILE_BYTES) return null
  try {
    return {
      name: skill.name,
      path: relative(rootReal, targetReal).split(sep).join('/'),
      content: await readFile(targetReal, 'utf8'),
    }
  } catch {
    return null
  }
}

export async function probeLocalRuntimes(
  bins?: Partial<Record<'claude_code' | 'codex' | 'pi', string>>,
  env?: NodeJS.ProcessEnv,
): Promise<RuntimeProbeResult[]> {
  const targets: Array<{ agent: 'claude_code' | 'codex' | 'pi'; bin: string }> = [
    { agent: 'claude_code', bin: bins?.claude_code?.trim() || 'claude' },
    { agent: 'codex', bin: bins?.codex?.trim() || 'codex' },
    { agent: 'pi', bin: bins?.pi?.trim() || 'pi' },
  ]
  return Promise.all(
    targets.map(async ({ agent, bin }) => {
      try {
        const res = await adapterFor({ agent, bin }).probe!(env)
        return {
          agent,
          bin,
          available: res.ok,
          ...(res.version ? { version: res.version } : {}),
          ...(res.authStatus ? { authStatus: res.authStatus } : {}),
          ...(res.authDetail ? { authDetail: res.authDetail } : {}),
          ...(res.error ? { error: res.error } : {}),
        }
      } catch (e) {
        return {
          agent,
          bin,
          available: false,
          error: e instanceof Error ? e.message : String(e),
        }
      }
    }),
  )
}
