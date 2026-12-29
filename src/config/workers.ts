// workers.yaml configuration schema, YAML load/save, and ProfileInfo mapping (zero adapter/runtime dependencies).
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { readFile } from 'node:fs/promises'
import { dirname, join, resolve } from 'node:path'
import { parse, stringify } from 'yaml'
import {
  allowedEffortsForAgent,
  assertNoPermissionArgConflicts,
  parsePermissionMode,
  parseSandboxPolicy,
  parseThinkingLevel,
  type ClaudePermissionMode,
  type CodexSandboxPolicy,
  type ProfileInfo,
} from '../protocol/assignment.ts'
import { expandHome as expandHomeRaw } from './path.ts'

export interface ProfileConfig extends ProfileInfo {
  agent: 'claude_code' | 'codex' | 'pi' | string
  model?: string
  effort?: string
  permission_mode?: ClaudePermissionMode
  sandbox_policy?: CodexSandboxPolicy
  bin?: string
  args?: string[]
  // pi only: which of pi's configured providers to use (see pi's models.json).
  pi_provider?: string
  // Optional YAML snake_case concurrency cap (>= 1; unset = unlimited).
  max_concurrent?: number
}

export interface LocalSkillConfig {
  path: string
  bind?: 'always' | 'match'
  when?: { capability?: string }
  report?: 'name_and_hash' | 'none'
}

export interface RunnerConfig {
  skills?: { local?: LocalSkillConfig[] }
  workspace: { root: string; prepare?: string }
  profiles: ProfileConfig[]
}

export function expandHome(p: string): string {
  return resolve(expandHomeRaw(p))
}

function parseRunnerConfig(
  rawText: string,
  path: string,
  opts: { allowEmpty?: boolean } = {},
): RunnerConfig {
  const raw = (parse(rawText) ?? {}) as Partial<RunnerConfig>
  const workRootRaw = raw.workspace?.root || join(dirname(path), 'work')
  const profilesRaw = raw.profiles ?? (opts.allowEmpty ? [] : undefined)
  if (!Array.isArray(profilesRaw)) throw new Error(`${path}: profiles must be a list`)
  if (profilesRaw.length === 0 && !opts.allowEmpty)
    throw new Error(`${path}: at least one profile is required`)
  const profiles: ProfileConfig[] = profilesRaw.map((p) => {
    if (!['claude_code', 'codex', 'pi'].includes(p.agent))
      throw new Error(`${path}: profile ${p.id}: agent must be claude_code, codex or pi`)
    const inferredProvider =
      p.provider?.name && p.provider?.kind
        ? p.provider
        : p.agent === 'claude_code'
          ? { name: 'anthropic', kind: 'approved_saas' }
          : p.agent === 'codex'
            ? { name: 'openai', kind: 'approved_saas' }
            : p.agent === 'pi' && p.pi_provider
              ? { name: p.pi_provider, kind: 'private' }
              : undefined
    if (!inferredProvider?.name || !inferredProvider?.kind) {
      throw new Error(`${path}: profile ${p.id}: provider.name and provider.kind are required`)
    }
    if (!Array.isArray(p.satisfies) || p.satisfies.length === 0)
      throw new Error(`${path}: profile ${p.id}: satisfies must list at least one Capability Class`)
    const effort = parseThinkingLevel(
      p.effort,
      `${path}: profile ${p.id}: effort`,
      allowedEffortsForAgent(p.agent),
    )
    const permissionMode = parsePermissionMode(
      p.permission_mode ?? p.permissionMode,
      `${path}: profile ${p.id}: permission_mode`,
      p.agent,
    )
    const sandboxPolicy = parseSandboxPolicy(
      p.sandbox_policy ?? p.sandboxPolicy,
      `${path}: profile ${p.id}: sandbox_policy`,
      p.agent,
    )
    assertNoPermissionArgConflicts({
      label: `${path}: profile ${p.id}`,
      agent: p.agent,
      permissionMode,
      sandboxPolicy,
      args: p.args,
    })
    const rawMaxConcurrent = p.max_concurrent ?? p.maxConcurrent
    let maxConcurrent: number | undefined
    if (rawMaxConcurrent !== undefined) {
      if (
        typeof rawMaxConcurrent !== 'number' ||
        !Number.isInteger(rawMaxConcurrent) ||
        rawMaxConcurrent < 1
      ) {
        throw new Error(`${path}: profile ${p.id}: max_concurrent must be a positive integer`)
      }
      maxConcurrent = rawMaxConcurrent
    }
    return {
      ...p,
      provider: inferredProvider,
      ...(effort ? { effort } : {}),
      ...(permissionMode ? { permissionMode } : {}),
      ...(sandboxPolicy ? { sandboxPolicy } : {}),
      ...(maxConcurrent !== undefined ? { maxConcurrent } : {}),
    }
  })
  return {
    ...(raw.skills ? { skills: raw.skills } : {}),
    workspace: {
      root: workRootRaw,
      ...(raw.workspace?.prepare ? { prepare: raw.workspace.prepare } : {}),
    },
    profiles,
  }
}

export function loadRunnerConfigFile(
  path: string,
  opts: { allowEmpty?: boolean } = {},
): RunnerConfig {
  if (!existsSync(path))
    throw new Error(
      `${path} not found (see config/examples/workers.example.yaml, or run superagent init)`,
    )
  return parseRunnerConfig(readFileSync(path, 'utf8'), path, opts)
}

export async function loadRunnerConfigFileAsync(
  path: string,
  opts: { allowEmpty?: boolean } = {},
): Promise<RunnerConfig> {
  let rawText: string
  try {
    rawText = await readFile(path, 'utf8')
  } catch (err) {
    if ((err as NodeJS.ErrnoException)?.code === 'ENOENT') {
      throw new Error(
        `${path} not found (see config/examples/workers.example.yaml, or run superagent init)`,
      )
    }
    throw err
  }
  return parseRunnerConfig(rawText, path, opts)
}

export function toProfileInfo(p: ProfileConfig): ProfileInfo {
  const permissionMode = p.permissionMode ?? p.permission_mode
  const sandboxPolicy = p.sandboxPolicy ?? p.sandbox_policy
  return {
    id: p.id,
    agent: p.agent,
    provider: { name: p.provider.name, kind: p.provider.kind },
    satisfies: [...p.satisfies],
    ...(p.capabilities?.length ? { capabilities: [...p.capabilities] } : {}),
    ...(p.model ? { model: p.model } : {}),
    ...(p.effort ? { effort: p.effort } : {}),
    ...(permissionMode ? { permissionMode } : {}),
    ...(sandboxPolicy ? { sandboxPolicy } : {}),
    ...(p.bin ? { bin: p.bin } : {}),
    ...(p.args?.length ? { args: [...p.args] } : {}),
    ...(p.pi_provider ? { piProvider: p.pi_provider } : {}),
    ...(p.maxConcurrent !== undefined ? { maxConcurrent: p.maxConcurrent } : {}),
  }
}

export function saveRunnerProfiles(
  rawPath: string,
  profiles: ProfileInfo[],
  fallbackWorkRoot?: string,
): void {
  const path = expandHome(rawPath)
  mkdirSync(dirname(path), { recursive: true })
  const existing = existsSync(path)
    ? ((parse(readFileSync(path, 'utf8')) ?? {}) as Record<string, unknown>)
    : {}
  const doc: Record<string, unknown> = { ...existing }
  if (!doc.workspace || typeof doc.workspace !== 'object') {
    doc.workspace = { root: fallbackWorkRoot ?? join(dirname(path), 'work') }
  }
  doc.profiles = profiles.map((p) => ({
    id: p.id,
    agent: p.agent,
    ...(p.piProvider ? { pi_provider: p.piProvider } : {}),
    provider: { name: p.provider.name, kind: p.provider.kind },
    ...(p.model ? { model: p.model } : {}),
    ...(p.effort ? { effort: p.effort } : {}),
    ...(p.permissionMode ? { permission_mode: p.permissionMode } : {}),
    ...(p.sandboxPolicy ? { sandbox_policy: p.sandboxPolicy } : {}),
    satisfies: [...p.satisfies],
    ...(p.capabilities?.length ? { capabilities: [...p.capabilities] } : {}),
    ...(p.bin ? { bin: p.bin } : {}),
    ...(p.args?.length ? { args: [...p.args] } : {}),
    ...(p.maxConcurrent !== undefined ? { max_concurrent: p.maxConcurrent } : {}),
  }))
  writeFileSync(path, stringify(doc))
}
