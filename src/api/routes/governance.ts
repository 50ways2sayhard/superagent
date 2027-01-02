// Governance, configuration, roles, profiles, projects, cron, skills, and admin routes.
import { existsSync } from 'node:fs'
import { resolve } from 'node:path'
import { expandHome } from '../../config/path.ts'
import type { ProjectConfig, RoleConfig } from '../../config/defaults.ts'
import type { CronJob } from '../../config/cron.ts'
import type { ModelCatalog } from '../../config/models.ts'
import {
  maskProfileEnv,
  mergeMaskedProfileEnv,
  parseMaxConcurrent,
  parseMaxCostUsd,
  parseMaxTurns,
  parsePermissionMode,
  parseProfileEnv,
  parseSandboxPolicy,
  parseThinkingLevel,
  type ProfileInfo,
} from '../../protocol/assignment.ts'
import type { MainSessionModel } from '../../hub/session/main-session.ts'
import type { ControlConfirmMode } from '../../hub/control/proposals.ts'
import { resolveProjectGithubRepo } from '../../adapters/issues/service.ts'
import { fail, requireNonEmpty, type ClientApiDeps, type RouteDef } from './types.ts'

function parseMainSessionModelInput(raw: any): MainSessionModel {
  let provider = ''
  let modelId = ''
  const target = raw?.model ?? raw
  if (typeof target === 'string') {
    const slash = target.indexOf('/')
    if (slash > 0 && slash < target.length - 1) {
      provider = target.slice(0, slash).trim()
      modelId = target.slice(slash + 1).trim()
    }
  } else if (target && typeof target === 'object') {
    provider = typeof target.provider === 'string' ? target.provider.trim() : ''
    modelId = typeof target.modelId === 'string' ? target.modelId.trim() : ''
  }
  const thinkingLevel = parseThinkingLevel(
    raw?.thinkingLevel ??
      raw?.thinking_level ??
      raw?.model?.thinkingLevel ??
      raw?.model?.thinking_level,
    'thinkingLevel',
  )
  return { provider, modelId, ...(thinkingLevel ? { thinkingLevel } : {}) }
}

function serializeProfiles(profiles: ProfileInfo[], capabilityClasses?: string[]) {
  return {
    profiles: profiles.map((p) => {
      const maskedEnv = maskProfileEnv(p.env)
      return {
        id: p.id,
        agent: p.agent,
        provider: p.provider,
        satisfies: p.satisfies,
        ...(p.capabilities?.length ? { capabilities: p.capabilities } : {}),
        ...(p.model ? { model: p.model } : {}),
        ...(p.effort ? { effort: p.effort } : {}),
        ...(p.permissionMode ? { permissionMode: p.permissionMode } : {}),
        ...(p.sandboxPolicy ? { sandboxPolicy: p.sandboxPolicy } : {}),
        ...(p.bin ? { bin: p.bin } : {}),
        ...(p.args?.length ? { args: p.args } : {}),
        ...(p.piProvider ? { piProvider: p.piProvider } : {}),
        ...(p.maxConcurrent !== undefined ? { maxConcurrent: p.maxConcurrent } : {}),
        ...(p.maxCostUsd !== undefined ? { maxCostUsd: p.maxCostUsd } : {}),
        ...(p.maxTurns !== undefined ? { maxTurns: p.maxTurns } : {}),
        ...(maskedEnv ? { env: maskedEnv } : {}),
      }
    }),
    ...(capabilityClasses?.length ? { capabilityClasses } : {}),
  }
}

function parseProfileInput(raw: any): ProfileInfo {
  const agent = typeof raw?.agent === 'string' ? raw.agent.trim() : ''
  const providerName =
    typeof (raw?.provider?.name ?? raw?.providerName) === 'string'
      ? String(raw?.provider?.name ?? raw?.providerName).trim()
      : ''
  const providerKind =
    typeof (raw?.provider?.kind ?? raw?.providerKind) === 'string'
      ? String(raw?.provider?.kind ?? raw?.providerKind).trim()
      : ''
  const satisfies = Array.isArray(raw?.satisfies)
    ? raw.satisfies.map((s: unknown) => String(s).trim()).filter(Boolean)
    : []
  const capabilities = Array.isArray(raw?.capabilities)
    ? raw.capabilities.map((c: unknown) => String(c).trim()).filter(Boolean)
    : undefined
  const model = typeof raw?.model === 'string' && raw.model.trim() ? raw.model.trim() : undefined
  const effort = parseThinkingLevel(
    raw?.effort ?? raw?.thinkingLevel ?? raw?.thinking_level,
    'effort',
  )
  const permissionMode = parsePermissionMode(
    raw?.permissionMode ?? raw?.permission_mode,
    'permissionMode',
    agent || undefined,
  )
  const sandboxPolicy = parseSandboxPolicy(
    raw?.sandboxPolicy ?? raw?.sandbox_policy,
    'sandboxPolicy',
    agent || undefined,
  )
  const bin = typeof raw?.bin === 'string' && raw.bin.trim() ? raw.bin.trim() : undefined
  const args = Array.isArray(raw?.args)
    ? raw.args.map((a: unknown) => String(a)).filter((a: string) => a.length > 0)
    : undefined
  const rawPiProvider = raw?.piProvider ?? raw?.pi_provider
  const piProvider =
    typeof rawPiProvider === 'string' && rawPiProvider.trim() ? rawPiProvider.trim() : undefined
  const maxConcurrent = parseMaxConcurrent(
    raw?.maxConcurrent ?? raw?.max_concurrent,
    'maxConcurrent',
  )
  const maxCostUsd = parseMaxCostUsd(raw?.maxCostUsd ?? raw?.max_cost_usd, 'maxCostUsd')
  const maxTurns = parseMaxTurns(raw?.maxTurns ?? raw?.max_turns, 'maxTurns')
  const env = parseProfileEnv(raw?.env, 'env')
  return {
    id: typeof raw?.id === 'string' ? raw.id.trim() : '',
    agent,
    provider: { name: providerName, kind: providerKind },
    satisfies,
    ...(capabilities?.length ? { capabilities } : {}),
    ...(model !== undefined ? { model } : {}),
    ...(effort !== undefined ? { effort } : {}),
    ...(permissionMode !== undefined ? { permissionMode } : {}),
    ...(sandboxPolicy !== undefined ? { sandboxPolicy } : {}),
    ...(bin !== undefined ? { bin } : {}),
    ...(args?.length ? { args } : {}),
    ...(piProvider !== undefined ? { piProvider } : {}),
    ...(maxConcurrent !== undefined ? { maxConcurrent } : {}),
    ...(maxCostUsd !== undefined ? { maxCostUsd } : {}),
    ...(maxTurns !== undefined ? { maxTurns } : {}),
    ...(env ? { env } : {}),
  }
}

function serializeRoles(
  roles: RoleConfig[],
  profiles: ProfileInfo[],
  modelCatalog?: ModelCatalog,
  capabilityClasses?: string[],
  defaultRole?: string,
) {
  return {
    roles: roles.map((r) => ({
      ...(r.id ? { id: r.id } : {}),
      name: r.name,
      ...(r.avatar !== undefined && r.avatar.trim() ? { avatar: r.avatar.trim() } : {}),
      prompt: r.prompt,
      model: r.model,
      ...(r.thinkingLevel ? { thinkingLevel: r.thinkingLevel } : {}),
      workers: r.workers,
      ...(r.skills?.length ? { skills: r.skills } : {}),
      ...(r.mcpServers?.length ? { mcpServers: r.mcpServers } : {}),
      collaboration: r.collaboration,
      ...(r.maxRework !== undefined ? { maxRework: r.maxRework } : {}),
      ...(r.leadFirstAnswer !== undefined ? { leadFirstAnswer: r.leadFirstAnswer } : {}),
      ...(r.maxLeadAnswers !== undefined ? { maxLeadAnswers: r.maxLeadAnswers } : {}),
      ...(r.debugTools !== undefined ? { debugTools: r.debugTools } : {}),
    })),
    ...(defaultRole ? { defaultRole } : {}),
    ...serializeProfiles(profiles, capabilityClasses),
    ...(modelCatalog ? { models: modelCatalog } : {}),
  }
}

function parseRoleInput(raw: any, d: Pick<ClientApiDeps, 'profiles' | 'modelCatalog'>): RoleConfig {
  const maxReworkRaw = raw?.maxRework ?? raw?.max_rework
  const leadFirstRaw = raw?.leadFirstAnswer ?? raw?.lead_first_answer
  const maxLeadAnswersRaw = raw?.maxLeadAnswers ?? raw?.max_lead_answers
  const debugToolsRaw = raw?.debugTools ?? raw?.debug_tools
  const avatar =
    typeof raw?.avatar === 'string' && raw.avatar.trim() ? raw.avatar.trim() : undefined
  let providerName =
    typeof raw?.model?.provider?.name === 'string' ? raw.model.provider.name.trim() : ''
  let modelId = typeof raw?.model?.modelId === 'string' ? raw.model.modelId.trim() : ''
  if (typeof raw?.model === 'string' && raw.model.includes('/')) {
    const slash = raw.model.indexOf('/')
    providerName = raw.model.slice(0, slash).trim()
    modelId = raw.model.slice(slash + 1).trim()
  }
  if (!providerName && !modelId && raw?.model === undefined && d.modelCatalog?.defaultModel) {
    providerName = d.modelCatalog.defaultModel.provider
    modelId = d.modelCatalog.defaultModel.modelId
  }
  if (d.modelCatalog?.providers.length && providerName && modelId) {
    const prov = d.modelCatalog.providers.find((p) => p.id === providerName)
    if (!prov || !prov.models.some((m) => m.id === modelId)) {
      throw new Error(
        `unknown model ${providerName}/${modelId}; query /api/v1/models for available models`,
      )
    }
  }
  let providerKind =
    typeof raw?.model?.provider?.kind === 'string' ? raw.model.provider.kind.trim() : ''
  if (!providerKind && providerName) {
    const catProv = d.modelCatalog?.providers.find((p) => p.id === providerName)
    if (catProv) providerKind = catProv.local ? 'local' : 'approved_saas'
    else {
      const profMatch = d.profiles?.find((p) => p.provider.name === providerName)
      providerKind = profMatch?.provider.kind ?? 'approved_saas'
    }
  }
  const workers =
    raw?.workers === undefined
      ? (d.profiles?.map((p) => p.id) ?? [])
      : Array.isArray(raw.workers)
        ? raw.workers.map((w: unknown) => String(w).trim()).filter(Boolean)
        : []
  const skills = Array.isArray(raw?.skills)
    ? [...new Set<string>(raw.skills.map((s: unknown) => String(s).trim()).filter(Boolean))]
    : undefined
  const rawMcpServers = raw?.mcpServers ?? raw?.mcp_servers
  const mcpServers = Array.isArray(rawMcpServers)
    ? [
        ...new Set<string>(
          rawMcpServers.map((s: unknown) => String(s).trim().toLowerCase()).filter(Boolean),
        ),
      ]
    : undefined
  const collaborationRaw = typeof raw?.collaboration === 'string' ? raw.collaboration.trim() : ''
  const collaboration = (collaborationRaw || 'solo') as RoleConfig['collaboration']
  const thinkingLevel = parseThinkingLevel(
    raw?.thinkingLevel ?? raw?.thinking_level,
    'thinkingLevel',
  )
  const id = typeof raw?.id === 'string' && raw.id.trim() ? raw.id.trim() : undefined
  return {
    ...(id ? { id } : {}),
    name: typeof raw?.name === 'string' ? raw.name.trim() : '',
    ...(avatar !== undefined ? { avatar } : {}),
    prompt: typeof raw?.prompt === 'string' ? raw.prompt : '',
    model: {
      provider: {
        name: providerName,
        kind: providerKind,
      },
      modelId,
    },
    ...(thinkingLevel ? { thinkingLevel } : {}),
    workers,
    ...(skills?.length ? { skills } : {}),
    ...(mcpServers?.length ? { mcpServers } : {}),
    collaboration,
    ...(maxReworkRaw !== undefined && maxReworkRaw !== null && maxReworkRaw !== ''
      ? { maxRework: Number(maxReworkRaw) }
      : {}),
    ...(leadFirstRaw !== undefined && leadFirstRaw !== null
      ? { leadFirstAnswer: leadFirstRaw }
      : {}),
    ...(maxLeadAnswersRaw !== undefined && maxLeadAnswersRaw !== null && maxLeadAnswersRaw !== ''
      ? { maxLeadAnswers: Number(maxLeadAnswersRaw) }
      : {}),
    ...(debugToolsRaw !== undefined && debugToolsRaw !== null ? { debugTools: debugToolsRaw } : {}),
  }
}

function serializeProjects(projects: ProjectConfig[]) {
  return {
    projects: projects.map((p) => {
      const maskedEnv = maskProfileEnv(p.env)
      const resolvedGithubRepo = resolveProjectGithubRepo(p)
      return {
        ...(p.id ? { id: p.id } : {}),
        name: p.name,
        kind: p.kind,
        ...(p.path ? { path: p.path } : {}),
        ...(p.gitUrl ? { gitUrl: p.gitUrl } : {}),
        ...(p.branch ? { branch: p.branch } : {}),
        ...(p.isolation ? { isolation: p.isolation } : {}),
        ...(p.baseBranch ? { baseBranch: p.baseBranch } : {}),
        ...(p.ownerRole ? { ownerRole: p.ownerRole } : {}),
        ...(p.description ? { description: p.description } : {}),
        ...(p.githubRepo ? { githubRepo: p.githubRepo } : {}),
        ...(resolvedGithubRepo ? { resolvedGithubRepo } : {}),
        ...(p.linearTeamKey ? { linearTeamKey: p.linearTeamKey } : {}),
        ...(maskedEnv ? { env: maskedEnv } : {}),
      }
    }),
  }
}

function parseProjectInput(raw: any): ProjectConfig {
  const id = typeof raw?.id === 'string' && raw.id.trim() ? raw.id.trim() : undefined
  const name = typeof raw?.name === 'string' ? raw.name.trim() : ''
  const gitUrl =
    typeof (raw?.gitUrl ?? raw?.git_url) === 'string'
      ? String(raw.gitUrl ?? raw.git_url).trim()
      : ''
  const branch =
    typeof raw?.branch === 'string' && raw.branch.trim() ? raw.branch.trim() : undefined
  const isolation =
    typeof raw?.isolation === 'string' && raw.isolation.trim()
      ? (raw.isolation.trim() as ProjectConfig['isolation'])
      : undefined
  const baseBranchRaw = raw?.baseBranch ?? raw?.base_branch
  const baseBranch =
    typeof baseBranchRaw === 'string' && baseBranchRaw.trim() ? baseBranchRaw.trim() : undefined
  const ownerRoleRaw = raw?.ownerRole ?? raw?.owner_role
  const ownerRole =
    typeof ownerRoleRaw === 'string' && ownerRoleRaw.trim() ? ownerRoleRaw.trim() : undefined
  const description =
    typeof raw?.description === 'string' && raw.description.trim()
      ? raw.description.trim()
      : undefined
  const githubRepoRaw = raw?.githubRepo ?? raw?.github_repo
  const githubRepo =
    typeof githubRepoRaw === 'string' && githubRepoRaw.trim() ? githubRepoRaw.trim() : undefined
  const linearTeamKeyRaw = raw?.linearTeamKey ?? raw?.linear_team_key
  const linearTeamKey =
    typeof linearTeamKeyRaw === 'string' && linearTeamKeyRaw.trim()
      ? linearTeamKeyRaw.trim()
      : undefined
  const path = typeof raw?.path === 'string' ? raw.path.trim() : ''
  const env = parseProfileEnv(raw?.env, `project ${name || '(unnamed)'}: env`)
  return {
    ...(id ? { id } : {}),
    name,
    kind: String(raw?.kind ?? '').trim() as ProjectConfig['kind'],
    ...(path ? { path } : {}),
    ...(gitUrl ? { gitUrl } : {}),
    ...(branch ? { branch } : {}),
    ...(isolation ? { isolation } : {}),
    ...(baseBranch ? { baseBranch } : {}),
    ...(ownerRole ? { ownerRole } : {}),
    ...(description ? { description } : {}),
    ...(githubRepo ? { githubRepo } : {}),
    ...(linearTeamKey ? { linearTeamKey } : {}),
    ...(env ? { env } : {}),
  }
}

export const governanceRoutes: Record<string, RouteDef> = {
  whoami: { run: async (_d, user) => user },
  models: {
    run: async (d) => d.modelCatalog ?? { providers: [], defaultModel: null },
  },
  'main-session': {
    run: async (d) => ({
      model: d.mainSessionModel ?? null,
      configurable: Boolean(d.setMainSessionModel),
      ...(d.modelCatalog ? { models: d.modelCatalog } : {}),
    }),
  },
  'main-session/save': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.setMainSessionModel)
        return fail(501, 'main session model switching is not enabled on this hub')
      try {
        const input = parseMainSessionModelInput(b)
        const updated = await d.setMainSessionModel(user.login, input)
        return { model: updated, configurable: true }
      } catch (e) {
        const status = (e as { status?: number })?.status
        return fail(status === 501 ? 501 : 400, e instanceof Error ? e.message : String(e))
      }
    },
  },
  'main-session/activate': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.activateMainSession)
        return fail(501, 'in-app main session activation is not enabled on this hub')
      const rawKey = typeof b?.apiKey === 'string' ? b.apiKey.trim() : ''
      const redact = (msg: string) =>
        rawKey.length >= 4 ? msg.split(rawKey).join('[REDACTED]') : msg
      try {
        const provider = typeof b?.provider === 'string' ? b.provider.trim() : ''
        const modelId = typeof b?.modelId === 'string' ? b.modelId.trim() : ''
        if (!provider || !modelId) {
          return fail(400, 'provider and modelId are required')
        }
        const baseUrl = typeof b?.baseUrl === 'string' ? b.baseUrl.trim() : undefined
        let api: 'openai-completions' | 'openai-responses' | 'anthropic-messages' | undefined
        if (b?.api !== undefined && b?.api !== null) {
          if (typeof b.api !== 'string') {
            return fail(
              400,
              'unsupported api; expected anthropic-messages, openai-responses, or openai-completions',
            )
          }
          const rawApi = b.api.trim()
          if (rawApi) {
            if (
              rawApi !== 'openai-completions' &&
              rawApi !== 'openai-responses' &&
              rawApi !== 'anthropic-messages'
            ) {
              return fail(
                400,
                'unsupported api; expected anthropic-messages, openai-responses, or openai-completions',
              )
            }
            api = rawApi
          }
        }
        const thinkingLevel =
          typeof b?.thinkingLevel === 'string' && b.thinkingLevel.trim()
            ? (b.thinkingLevel.trim() as MainSessionModel['thinkingLevel'])
            : undefined
        return await d.activateMainSession(user.login, {
          provider,
          modelId,
          ...(rawKey ? { apiKey: rawKey } : {}),
          ...(baseUrl ? { baseUrl } : {}),
          ...(api ? { api } : {}),
          ...(thinkingLevel ? { thinkingLevel } : {}),
        })
      } catch (e) {
        const status = (e as { status?: number })?.status
        const message = redact(e instanceof Error ? e.message : String(e))
        return fail(status === 501 ? 501 : 400, message)
      }
    },
  },
  'main-session/compact': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.compactMainSession)
        return fail(501, 'main session compaction is not enabled on this hub')
      const instructions = typeof b?.instructions === 'string' ? b.instructions : undefined
      const res = await d.compactMainSession(user.login, instructions)
      if (!res.ok) return fail(res.status, res.error)
      return { ok: true, ...(res.context ? { context: res.context } : {}) }
    },
  },
  roles: {
    run: async (d) =>
      serializeRoles(
        d.roles ?? [],
        d.profiles ?? [],
        d.modelCatalog,
        d.capabilityClasses,
        d.defaultRole,
      ),
  },
  'roles/save': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.setRoles) return fail(501, 'role editing is not enabled on this hub')
      const current = d.roles ?? []
      let next: RoleConfig[]
      let clearedProjectOwners: string[] = []
      const renameOpts: {
        renamed?: { from: string; to: string }
        force?: boolean
        onClearedProjectOwners?: (names: string[]) => void
      } = {
        ...(b.force === true ? { force: true } : {}),
        onClearedProjectOwners: (names) => {
          clearedProjectOwners = names
        },
      }
      try {
        if (Array.isArray(b.roles)) {
          next = b.roles.map((r: any) => parseRoleInput(r, d))
        } else if (typeof b.delete === 'string' && b.delete.trim()) {
          const target = b.delete.trim()
          if (!current.some((r) => r.name === target)) return fail(404, `no such role ${target}`)
          next = current.filter((r) => r.name !== target)
        } else if (b.role && typeof b.role === 'object') {
          const entry = parseRoleInput(b.role, d)
          const replaceTarget =
            typeof b.renameFrom === 'string' && b.renameFrom.trim()
              ? b.renameFrom.trim()
              : entry.name
          const idx = current.findIndex((r) => r.name === replaceTarget)
          if (idx >= 0 && replaceTarget !== entry.name)
            renameOpts.renamed = { from: replaceTarget, to: entry.name }
          next = idx >= 0 ? current.map((r, i) => (i === idx ? entry : r)) : [...current, entry]
        } else {
          return fail(400, 'role, roles, or delete is required')
        }
        const updated = d.setRoles(user.login, next, renameOpts)
        return {
          ...serializeRoles(
            updated,
            d.profiles ?? [],
            d.modelCatalog,
            d.capabilityClasses,
            d.defaultRole,
          ),
          ...(clearedProjectOwners.length ? { clearedProjectOwners } : {}),
        }
      } catch (e) {
        const errObj = e as { status?: number; activeTickets?: string[] }
        return fail(
          errObj?.status === 409 ? 409 : 400,
          e instanceof Error ? e.message : String(e),
          Array.isArray(errObj?.activeTickets)
            ? { activeTickets: errObj.activeTickets }
            : undefined,
        )
      }
    },
  },
  profiles: {
    run: async (d) => ({
      ...serializeProfiles(d.profiles ?? [], d.capabilityClasses),
      ...(d.modelCatalog ? { models: d.modelCatalog } : {}),
    }),
  },
  'profiles/save': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.setProfiles) return fail(501, 'profile editing is not enabled on this hub')
      const current = d.profiles ?? []
      let next: ProfileInfo[]
      const renameOpts: { renamed?: { from: string; to: string } } = {}
      try {
        if (Array.isArray(b.profiles)) {
          next = b.profiles.map((rawProfile: any) => {
            const parsed = parseProfileInput(rawProfile)
            const existing = current.find((p) => p.id === parsed.id)
            const mergedEnv = mergeMaskedProfileEnv(
              parsed.env,
              existing?.env,
              `profile ${parsed.id || '(unnamed)'}`,
            )
            return {
              ...parsed,
              ...(mergedEnv ? { env: mergedEnv } : { env: undefined }),
            }
          })
        } else if (typeof b.delete === 'string' && b.delete.trim()) {
          const target = b.delete.trim()
          if (!current.some((p) => p.id === target)) return fail(404, `no such profile ${target}`)
          next = current.filter((p) => p.id !== target)
        } else if (b.profile && typeof b.profile === 'object') {
          const parsed = parseProfileInput(b.profile)
          const replaceTarget =
            typeof b.renameFrom === 'string' && b.renameFrom.trim()
              ? b.renameFrom.trim()
              : parsed.id
          const idx = current.findIndex((p) => p.id === replaceTarget)
          const existing = idx >= 0 ? current[idx] : undefined
          const mergedEnv = mergeMaskedProfileEnv(
            parsed.env,
            existing?.env,
            `profile ${parsed.id || replaceTarget || '(unnamed)'}`,
          )
          const entry: ProfileInfo = {
            ...parsed,
            ...(mergedEnv ? { env: mergedEnv } : { env: undefined }),
          }
          if (idx >= 0 && replaceTarget !== entry.id)
            renameOpts.renamed = { from: replaceTarget, to: entry.id }
          next = idx >= 0 ? current.map((p, i) => (i === idx ? entry : p)) : [...current, entry]
        } else {
          return fail(400, 'profile, profiles, or delete is required')
        }
        const updated = d.setProfiles(user.login, next, renameOpts)
        return {
          ...serializeProfiles(updated, d.capabilityClasses),
          roles: serializeRoles(d.roles ?? [], updated, d.modelCatalog, d.capabilityClasses).roles,
        }
      } catch (e) {
        const errObj = e as { status?: number; activeTickets?: string[] }
        return fail(
          errObj?.status === 409 ? 409 : 400,
          e instanceof Error ? e.message : String(e),
          Array.isArray(errObj?.activeTickets)
            ? { activeTickets: errObj.activeTickets }
            : undefined,
        )
      }
    },
  },
  projects: {
    run: async (d) => serializeProjects(d.projects ?? []),
  },
  'projects/save': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.setProjects) return fail(501, 'project editing is not enabled on this hub')
      const current = d.projects ?? []
      let next: ProjectConfig[]
      let renamed: { from: string; to: string } | undefined
      try {
        if (Array.isArray(b.projects)) {
          next = b.projects.map((rawProject: any) => {
            const parsed = parseProjectInput(rawProject)
            const existing =
              (parsed.id ? current.find((p) => p.id === parsed.id) : undefined) ??
              current.find((p) => p.name === parsed.name)
            const mergedEnv = mergeMaskedProfileEnv(
              parsed.env,
              existing?.env,
              `project ${parsed.name || '(unnamed)'}`,
            )
            return {
              ...parsed,
              ...(mergedEnv ? { env: mergedEnv } : { env: undefined }),
            }
          })
        } else if (
          (typeof b.deleteId === 'string' && b.deleteId.trim()) ||
          (typeof b.delete === 'string' && b.delete.trim())
        ) {
          const targetId = typeof b.deleteId === 'string' ? b.deleteId.trim() : ''
          const target = typeof b.delete === 'string' ? b.delete.trim() : ''
          const matchIdx = current.findIndex(
            (p) =>
              (targetId && p.id === targetId) || (target && (p.id === target || p.name === target)),
          )
          if (matchIdx < 0) return fail(404, `no such project ${targetId || target}`)
          next = current.filter((_, i) => i !== matchIdx)
        } else if (b.project && typeof b.project === 'object') {
          const parsed = parseProjectInput(b.project)
          const renameFrom =
            typeof b.renameFrom === 'string' && b.renameFrom.trim() ? b.renameFrom.trim() : ''
          let idx = parsed.id ? current.findIndex((p) => p.id === parsed.id) : -1
          if (idx < 0) {
            const replaceTarget = renameFrom || parsed.name
            idx = current.findIndex((p) => p.name === replaceTarget)
          }
          const existing = idx >= 0 ? current[idx] : undefined
          const mergedEnv = mergeMaskedProfileEnv(
            parsed.env,
            existing?.env,
            `project ${parsed.name || renameFrom || '(unnamed)'}`,
          )
          const baseEntry: ProjectConfig =
            idx >= 0 && !parsed.id && current[idx].id ? { ...parsed, id: current[idx].id } : parsed
          const entry: ProjectConfig = {
            ...baseEntry,
            ...(mergedEnv ? { env: mergedEnv } : { env: undefined }),
          }
          if (idx >= 0 && current[idx].name !== entry.name) {
            renamed = { from: current[idx].name, to: entry.name }
          }
          next = idx >= 0 ? current.map((p, i) => (i === idx ? entry : p)) : [...current, entry]
        } else {
          return fail(400, 'project, projects, or delete is required')
        }
        const updated = d.setProjects(user.login, next, renamed ? { renamed } : undefined)
        const warnings = updated
          .filter((p) => p.kind === 'local' && p.path)
          .flatMap((p) => {
            const expanded = expandHome(p.path!)
            return expanded && !existsSync(resolve(expanded))
              ? [`project ${p.name}: local directory does not exist yet (${p.path})`]
              : []
          })
        return {
          ...serializeProjects(updated),
          ...(warnings.length ? { warnings } : {}),
        }
      } catch (e) {
        return fail(400, e instanceof Error ? e.message : String(e))
      }
    },
  },
  settings: {
    run: async (d) => ({
      autoArchiveDays: d.getAutoArchiveDays?.() ?? 7,
      controlConfirmMode: d.getControlConfirmMode?.() ?? 'tiered',
      configurable: Boolean(d.setAutoArchiveDays || d.setControlConfirmMode),
    }),
  },
  'settings/save': {
    admin: true,
    run: async (d, user, b) => {
      const hasAutoArchive = b?.autoArchiveDays !== undefined
      const hasConfirmMode = b?.controlConfirmMode !== undefined
      if (!hasAutoArchive && !hasConfirmMode) {
        return fail(400, 'autoArchiveDays or controlConfirmMode is required')
      }
      let autoArchiveDays = d.getAutoArchiveDays?.() ?? 7
      let controlConfirmMode: ControlConfirmMode = d.getControlConfirmMode?.() ?? 'tiered'
      if (hasAutoArchive) {
        if (!d.setAutoArchiveDays) return fail(501, 'settings editing is not enabled on this hub')
        const raw = Number(b.autoArchiveDays)
        if (!Number.isFinite(raw) || raw < 0 || raw > 3650) {
          return fail(400, 'autoArchiveDays must be a finite number between 0 and 3650')
        }
        try {
          autoArchiveDays = d.setAutoArchiveDays(user.login, raw)
        } catch (e) {
          return fail(400, e instanceof Error ? e.message : String(e))
        }
      }
      if (hasConfirmMode) {
        if (!d.setControlConfirmMode)
          return fail(501, 'control confirmation mode is not enabled on this hub')
        const mode = b.controlConfirmMode
        if (mode !== 'tiered' && mode !== 'strict') {
          return fail(400, 'controlConfirmMode must be "tiered" or "strict"')
        }
        controlConfirmMode = d.setControlConfirmMode(user.login, mode)
      }
      return { autoArchiveDays, controlConfirmMode, configurable: true }
    },
  },
  cron: {
    run: async (d) => ({
      jobs: d.listCronJobs?.() ?? [],
      configurable: Boolean(d.saveCronJob),
    }),
  },
  'cron/save': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.saveCronJob) return fail(501, 'cron editing is not enabled on this hub')
      const raw = (b?.job && typeof b.job === 'object' ? b.job : b) as Record<string, unknown>
      const renameFrom = requireNonEmpty(b?.renameFrom)
      try {
        const jobs = d.saveCronJob(
          user.login,
          {
            job: typeof raw?.job === 'string' ? raw.job : '',
            ...(raw?.enabled !== undefined ? { enabled: raw.enabled as boolean } : {}),
            ...(raw?.prompt !== undefined ? { prompt: raw.prompt as string } : {}),
            ...(raw?.role !== undefined ? { role: raw.role as string } : {}),
            ...((raw?.projectId ?? raw?.project_id) !== undefined
              ? { projectId: (raw?.projectId ?? raw?.project_id) as string }
              : {}),
            ...(raw?.project !== undefined ? { project: raw.project as string } : {}),
            ...((raw?.ticketMode ?? raw?.ticket_mode) !== undefined
              ? { ticketMode: (raw?.ticketMode ?? raw?.ticket_mode) as 'per_run' | 'long_lived' }
              : {}),
            ...(raw?.target !== undefined ? { target: raw.target as CronJob['target'] } : {}),
            ...(raw?.at !== undefined ? { at: raw.at as string[] } : {}),
            ...((raw?.every_ms ?? raw?.everyMs) !== undefined
              ? { every_ms: Number(raw?.every_ms ?? raw?.everyMs) }
              : {}),
            ...(raw?.weekdays !== undefined ? { weekdays: raw.weekdays as number[] } : {}),
            ...(raw?.timezone !== undefined ? { timezone: raw.timezone as string } : {}),
            ...(raw?.cron !== undefined ? { cron: raw.cron as string } : {}),
          },
          { renameFrom },
        )
        return { jobs }
      } catch (e) {
        return fail(400, e instanceof Error ? e.message : String(e))
      }
    },
  },
  'cron/delete': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.deleteCronJob) return fail(501, 'cron editing is not enabled on this hub')
      const job = requireNonEmpty(b?.job)
      if (!job) return fail(400, 'job is required')
      try {
        const jobs = d.deleteCronJob(user.login, job)
        return { jobs }
      } catch (e) {
        return fail(400, e instanceof Error ? e.message : String(e))
      }
    },
  },
  'cron/run-now': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.runCronJobNow) return fail(501, 'cron execution is not enabled on this hub')
      const job = requireNonEmpty(b?.job)
      if (!job) return fail(400, 'job is required')
      try {
        return d.runCronJobNow(user.login, job)
      } catch (e) {
        return fail(400, e instanceof Error ? e.message : String(e))
      }
    },
  },
  skills: {
    run: async (d) => ({
      skills: d.listSkills?.() ?? [],
      reloadable: Boolean(d.reloadSkills),
    }),
  },
  'governance/summary': {
    run: async (d, user) => {
      if (!d.governanceSummary) {
        return fail(501, 'governance summary is not enabled on this hub')
      }
      return d.governanceSummary(user)
    },
  },
  'skills/file': {
    run: async (d, _u, b) => {
      if (!d.readSkillFile) return fail(501, 'skill file browsing is not enabled on this hub')
      const name = requireNonEmpty(b?.name)
      if (!name) return fail(400, 'name is required')
      const relPath = requireNonEmpty(b?.path) ?? 'SKILL.md'
      if (
        relPath.includes('\0') ||
        relPath.startsWith('/') ||
        relPath.replaceAll('\\', '/').split('/').includes('..')
      ) {
        return fail(400, 'invalid skill file path')
      }
      const file = await d.readSkillFile(name, relPath)
      if (!file) return fail(404, 'skill file not found')
      return { file }
    },
  },
  'skills/reload': {
    admin: true,
    run: async (d, user) => {
      if (!d.reloadSkills) return fail(501, 'skill reloading is not enabled on this hub')
      return { skills: await d.reloadSkills(user.login) }
    },
  },
  'runtimes/probe': {
    admin: true,
    run: async (d) => {
      if (!d.probeRuntimes) return fail(501, 'runtime probing is not enabled on this hub')
      return { runtimes: await d.probeRuntimes() }
    },
  },
  pause: {
    admin: true,
    run: async (d, user, b) => (
      d.setPaused(user.login, true, b.reason ? String(b.reason) : undefined),
      {}
    ),
  },
  resume: { admin: true, run: async (d, user) => (d.setPaused(user.login, false), {}) },
  'users/add': {
    admin: true,
    run: async (d, _u, b) => {
      const login = requireNonEmpty(b.login)
      if (!login) return fail(400, 'login is required')
      if (d.users.exists(login) && b.rotate !== true) {
        return fail(409, `user ${login} already exists; pass rotate: true to issue a new token`)
      }
      const rawScope =
        b.readonlyDebug === true
          ? 'readonly_debug'
          : typeof b.scope === 'string'
            ? b.scope.trim()
            : 'full'
      if (rawScope !== 'full' && rawScope !== 'readonly_debug') {
        return fail(400, 'scope must be "full" or "readonly_debug"')
      }
      try {
        return {
          token: d.users.add(login, { admin: !!b.admin, scope: rawScope }),
          scope: rawScope,
        }
      } catch (e) {
        return fail(400, e instanceof Error ? e.message : String(e))
      }
    },
  },
}
