// workers.yaml configuration schema, YAML load/save, and ProfileInfo mapping (zero adapter/runtime dependencies).
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { readFile } from 'node:fs/promises'
import { dirname, join, resolve } from 'node:path'
import { parse, stringify } from 'yaml'
import {
  agentSupportsMaxCostUsd,
  allowedEffortsForAgent,
  assertNoBudgetArgConflicts,
  assertNoPermissionArgConflicts,
  parseMaxConcurrent,
  parseMaxCostUsd,
  parseMaxTurns,
  parsePermissionMode,
  parseProfileEnv,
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
  // Optional YAML snake_case per-run dollar spend cap (> 0; unset = unlimited).
  max_cost_usd?: number
  // Optional YAML snake_case per-run turn cap (>= 1 integer; unset = unlimited).
  max_turns?: number
  // Optional per-profile environment variables passed to child agent processes.
  env?: Record<string, string>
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
    const maxConcurrent = parseMaxConcurrent(
      p.max_concurrent ?? p.maxConcurrent,
      `${path}: profile ${p.id}: max_concurrent`,
    )
    const maxCostUsd = parseMaxCostUsd(
      p.max_cost_usd ?? p.maxCostUsd,
      `${path}: profile ${p.id}: max_cost_usd`,
    )
    if (maxCostUsd !== undefined && !agentSupportsMaxCostUsd(p.agent)) {
      console.warn(
        `warning: ${path}: profile ${p.id}: max_cost_usd (${maxCostUsd}) is not enforced for ${p.agent} profiles; remove max_cost_usd and use max_turns instead`,
      )
    }
    const maxTurns = parseMaxTurns(p.max_turns ?? p.maxTurns, `${path}: profile ${p.id}: max_turns`)
    const env = parseProfileEnv(p.env, `${path}: profile ${p.id}: env`)
    assertNoBudgetArgConflicts({
      label: `${path}: profile ${p.id}`,
      agent: p.agent,
      maxCostUsd,
      maxTurns,
      args: p.args,
    })
    return {
      ...p,
      provider: inferredProvider,
      ...(effort ? { effort } : {}),
      ...(permissionMode ? { permissionMode } : {}),
      ...(sandboxPolicy ? { sandboxPolicy } : {}),
      ...(maxConcurrent !== undefined ? { maxConcurrent } : {}),
      ...(maxCostUsd !== undefined ? { maxCostUsd } : {}),
      ...(maxTurns !== undefined ? { maxTurns } : {}),
      ...(env ? { env } : {}),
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
  const maxConcurrent = p.maxConcurrent ?? p.max_concurrent
  const maxCostUsd = p.maxCostUsd ?? p.max_cost_usd
  const maxTurns = p.maxTurns ?? p.max_turns
  const env = p.env && Object.keys(p.env).length > 0 ? { ...p.env } : undefined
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
    ...(maxConcurrent !== undefined ? { maxConcurrent } : {}),
    ...(maxCostUsd !== undefined ? { maxCostUsd } : {}),
    ...(maxTurns !== undefined ? { maxTurns } : {}),
    ...(env ? { env } : {}),
  }
}

export function saveRunnerProfiles(
  rawPath: string,
  profiles: ProfileInfo[],
  fallbackWorkRoot?: string,
): void {
  const path = expandHome(rawPath)
  const existing = existsSync(path)
    ? ((parse(readFileSync(path, 'utf8')) ?? {}) as Record<string, unknown>)
    : {}
  const existingProfilesById = new Map<string, Record<string, unknown>>()
  if (Array.isArray(existing.profiles)) {
    for (const raw of existing.profiles) {
      if (raw && typeof raw === 'object' && typeof (raw as { id?: unknown }).id === 'string') {
        existingProfilesById.set((raw as { id: string }).id.trim(), raw as Record<string, unknown>)
      }
    }
  }
  const serializedProfiles = profiles.map((p) => {
    const maxConcurrent = parseMaxConcurrent(
      p.maxConcurrent,
      `${path}: profile ${p.id}: max_concurrent`,
    )
    const prev = existingProfilesById.get(p.id)
    const prevAgent = typeof prev?.agent === 'string' ? prev.agent.trim() : ''
    const prevMaxCostUsd = prev?.max_cost_usd ?? prev?.maxCostUsd
    const isUnchangedLegacyMaxCostUsd =
      prev !== undefined &&
      !agentSupportsMaxCostUsd(p.agent) &&
      prevAgent === p.agent &&
      prevMaxCostUsd !== undefined &&
      p.maxCostUsd === prevMaxCostUsd
    const maxCostUsd = parseMaxCostUsd(
      p.maxCostUsd,
      `${path}: profile ${p.id}: max_cost_usd`,
      isUnchangedLegacyMaxCostUsd ? undefined : p.agent,
    )
    const maxTurns = parseMaxTurns(p.maxTurns, `${path}: profile ${p.id}: max_turns`)
    const env = parseProfileEnv(p.env, `${path}: profile ${p.id}: env`)
    assertNoPermissionArgConflicts({
      label: `${path}: profile ${p.id}`,
      agent: p.agent,
      permissionMode: p.permissionMode,
      sandboxPolicy: p.sandboxPolicy,
      args: p.args,
    })
    assertNoBudgetArgConflicts({
      label: `${path}: profile ${p.id}`,
      agent: p.agent,
      maxCostUsd,
      maxTurns,
      args: p.args,
    })
    return {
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
      ...(maxConcurrent !== undefined ? { max_concurrent: maxConcurrent } : {}),
      ...(maxCostUsd !== undefined ? { max_cost_usd: maxCostUsd } : {}),
      ...(maxTurns !== undefined ? { max_turns: maxTurns } : {}),
      ...(env ? { env } : {}),
    }
  })
  mkdirSync(dirname(path), { recursive: true })
  const doc: Record<string, unknown> = { ...existing }
  if (!doc.workspace || typeof doc.workspace !== 'object') {
    doc.workspace = { root: fallbackWorkRoot ?? join(dirname(path), 'work') }
  }
  doc.profiles = serializedProfiles
  writeFileSync(path, stringify(doc), { mode: 0o600 })
  try {
    chmodSync(path, 0o600)
  } catch {
    // Ignore on filesystems without POSIX modes.
  }
}
