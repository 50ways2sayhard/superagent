// workers.yaml (§8.3): which agents this machine can run. Used by `superagent serve` to build the
// in-process Runner.
import { existsSync, lstatSync, readdirSync, readFileSync, realpathSync, statSync } from 'node:fs'
import { basename, isAbsolute, join, relative, resolve, sep } from 'node:path'
import { parse } from 'yaml'
import type {
  LocalSkillSummary,
  RuntimeProbeResult,
  SkillFileContent,
} from '../../protocol/assignment.ts'
import { skillHash } from '../../protocol/skills.ts'
import {
  expandHome,
  loadRunnerConfigFile,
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
}

export interface LoadedRunner {
  config: RunnerConfig
  agents: Record<string, AgentAdapter>
  workRoot: string
  localSkills: DiscoveredLocalSkill[]
}

export function loadRunnerConfig(path: string, opts: { allowEmpty?: boolean } = {}): LoadedRunner {
  const c = loadRunnerConfigFile(path, opts)
  const agents: Record<string, AgentAdapter> = Object.fromEntries(
    c.profiles.map((p) => [p.id, adapterFor(p)]),
  )
  const localSkills = discoverLocalSkills(c.skills?.local ?? [])
  return {
    config: c,
    agents,
    workRoot: expandHome(c.workspace.root),
    localSkills,
  }
}

export function discoverLocalSkills(configs: LocalSkillConfig[]): DiscoveredLocalSkill[] {
  const out: DiscoveredLocalSkill[] = []
  for (const cfg of configs) {
    const root = expandHome(cfg.path)
    if (!existsSync(root) || !statSync(root).isDirectory()) continue
    const bind = cfg.bind ?? 'always'
    const report = cfg.report ?? 'name_and_hash'
    if (existsSync(join(root, 'SKILL.md'))) {
      out.push({
        name: `local/${basename(root)}`,
        version: hashDir(root),
        dir: root,
        bind,
        ...(cfg.when ? { when: cfg.when } : {}),
        report,
      })
    } else {
      for (const entry of readdirSync(root).sort()) {
        const sub = join(root, entry)
        if (statSync(sub).isDirectory() && existsSync(join(sub, 'SKILL.md'))) {
          out.push({
            name: `${basename(root)}/${entry}`,
            version: hashDir(sub),
            dir: sub,
            bind,
            ...(cfg.when ? { when: cfg.when } : {}),
            report,
          })
        }
      }
    }
  }
  return out
}

function hashDir(dir: string): string {
  const files: Record<string, string> = {}
  const walk = (d: string): string[] =>
    readdirSync(d)
      .sort()
      .flatMap((n) => {
        const p = join(d, n)
        return statSync(p).isDirectory() ? walk(p) : [p]
      })
  for (const f of walk(dir)) files[relative(dir, f)] = readFileSync(f).toString('base64')
  return skillHash(files)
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
        extraArgs: p.args,
      })
    case 'pi':
      return new PiAdapter({
        bin: p.bin,
        provider: p.pi_provider,
        model: p.model,
        thinkingLevel: p.effort,
        extraArgs: p.args,
      })
    default:
      return new ClaudeCodeAdapter({
        bin: p.bin,
        effort: p.effort,
        permissionMode: p.permissionMode ?? p.permission_mode,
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

export function listSkillFiles(dir: string): string[] {
  if (!existsSync(dir)) return []
  let rootReal: string
  try {
    rootReal = realpathSync(dir)
  } catch {
    return []
  }
  const files: string[] = []
  const walk = (current: string) => {
    for (const name of readdirSync(current).sort()) {
      if (name === '.git' || name === '.DS_Store') continue
      const full = join(current, name)
      let st
      try {
        st = lstatSync(full)
      } catch {
        continue
      }
      if (st.isSymbolicLink()) {
        try {
          const targetReal = realpathSync(full)
          if (targetReal !== rootReal && !targetReal.startsWith(rootReal + sep)) continue
          st = statSync(targetReal)
        } catch {
          continue
        }
      }
      if (st.isDirectory()) {
        walk(full)
      } else if (st.isFile()) {
        const rel = relative(rootReal, full).split(sep).join('/')
        files.push(rel)
      }
    }
  }
  walk(rootReal)
  files.sort((a, b) => {
    if (a === 'SKILL.md') return -1
    if (b === 'SKILL.md') return 1
    return a.localeCompare(b)
  })
  return files
}

export function summarizeLocalSkill(skill: DiscoveredLocalSkill): LocalSkillSummary {
  const files = listSkillFiles(skill.dir)
  let description: string | undefined
  let frontmatter: Record<string, string> | undefined
  const skillMd = join(skill.dir, 'SKILL.md')
  if (existsSync(skillMd)) {
    try {
      const raw = readFileSync(skillMd, 'utf8')
      const parsed = parseSkillFrontmatter(raw)
      if (Object.keys(parsed.frontmatter).length > 0) {
        frontmatter = parsed.frontmatter
        if (parsed.frontmatter.description) description = parsed.frontmatter.description
      }
    } catch {
      // ignore unreadable frontmatter
    }
  }
  return {
    name: skill.name,
    version: skill.version,
    bind: skill.bind,
    ...(skill.when ? { when: skill.when } : {}),
    report: skill.report,
    ...(description ? { description } : {}),
    ...(frontmatter ? { frontmatter } : {}),
    files,
  }
}

export function readLocalSkillFile(
  skill: DiscoveredLocalSkill,
  relPath: string,
): SkillFileContent | null {
  const trimmed = relPath.trim()
  if (!trimmed || trimmed.includes('\0') || isAbsolute(trimmed)) return null
  const normalized = trimmed.replaceAll('\\', '/')
  if (normalized.split('/').some((seg) => seg === '..' || seg === '')) return null
  let rootReal: string
  try {
    rootReal = realpathSync(skill.dir)
  } catch {
    return null
  }
  const candidate = resolve(rootReal, normalized)
  if (candidate !== rootReal && !candidate.startsWith(rootReal + sep)) return null
  if (!existsSync(candidate)) return null
  let targetReal: string
  try {
    targetReal = realpathSync(candidate)
  } catch {
    return null
  }
  if (targetReal !== rootReal && !targetReal.startsWith(rootReal + sep)) return null
  const st = statSync(targetReal)
  if (!st.isFile() || st.size > MAX_SKILL_FILE_BYTES) return null
  return {
    name: skill.name,
    path: relative(rootReal, targetReal).split(sep).join('/'),
    content: readFileSync(targetReal, 'utf8'),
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
