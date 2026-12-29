// `superagent setup`: non-destructively activate AI provider credentials and refresh local
// worker agent profiles on a running Hub without rotating admin tokens or overwriting hub.yaml.
import { readFileSync } from 'node:fs'
import { createInterface } from 'node:readline/promises'
import {
  BUILTIN_ENV_PROVIDERS,
  discoverEnvProviders,
} from '../../../src/adapters/sessions/shared/models.ts'
import type { ProfileInfo, RuntimeProbeResult } from '../../../src/protocol/assignment.ts'
import type { MainSessionStatus } from '../../../src/protocol/health.ts'
import { ApiError, UsageError, type Client } from '../client.ts'
import { print } from '../format.ts'
import type { Opts } from '../options.ts'
import { readHiddenInput, type HiddenInputStream, type HiddenOutputStream } from './admin.ts'
import {
  detectedAgentFromRuntimeProbe,
  discoverPiDefault,
  probeLocalAgents,
  type DetectedAgent,
  type FailedAgentProbe,
} from './init.ts'

export function isLoopbackHubUrl(hubUrl: string): boolean {
  try {
    const { hostname } = new URL(hubUrl)
    const host = hostname.toLowerCase().replace(/^\[|\]$/g, '')
    return (
      host === 'localhost' ||
      host === '::1' ||
      host === '127.0.0.1' ||
      /^127\.\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(host)
    )
  } catch {
    return false
  }
}

export interface SetupDeps {
  stdin?: HiddenInputStream
  stderr?: HiddenOutputStream
  env?: Record<string, string | undefined>
  promptLine?: (prompt: string) => Promise<string | null>
  readStdin?: () => string
  probeAgents?: typeof probeLocalAgents
}

interface MainSessionInfoResponse {
  model: { provider: string; modelId: string; thinkingLevel?: string } | null
  configurable?: boolean
}

interface ActivateMainSessionResponse {
  model: { provider: string; modelId: string; thinkingLevel?: string }
  mainSessionStatus: MainSessionStatus
  degradedReasons: string[]
}

function mergeDetectedProfiles(
  existing: ProfileInfo[],
  detected: DetectedAgent[],
): {
  profiles: ProfileInfo[]
  added: DetectedAgent[]
  updated: DetectedAgent[]
} {
  const next: ProfileInfo[] = existing.map((p) => ({
    ...p,
    provider: { ...p.provider },
    satisfies: [...p.satisfies],
    ...(p.capabilities ? { capabilities: [...p.capabilities] } : {}),
    ...(p.args ? { args: [...p.args] } : {}),
  }))
  const added: DetectedAgent[] = []
  const updated: DetectedAgent[] = []

  for (const d of detected) {
    const idx = next.findIndex((p) => p.id === d.profile.id)
    if (idx < 0) {
      next.push(d.profile)
      added.push(d)
      continue
    }
    const cur = next[idx]
    if (cur.agent !== d.profile.agent) continue
    let changed = false
    const patched: ProfileInfo = { ...cur }
    if (d.profile.bin && cur.bin !== d.profile.bin) {
      patched.bin = d.profile.bin
      changed = true
    }
    if (cur.agent === 'pi') {
      if (!cur.piProvider && d.profile.piProvider) {
        patched.piProvider = d.profile.piProvider
        changed = true
      }
      if (!cur.model && d.profile.model) {
        patched.model = d.profile.model
        changed = true
      }
    }
    if (changed) {
      next[idx] = patched
      updated.push(d)
    }
  }

  return { profiles: next, added, updated }
}

async function defaultPromptLine(prompt: string): Promise<string | null> {
  const rl = createInterface({ input: process.stdin, output: process.stderr })
  let interrupted = false
  const onSigint = () => {
    interrupted = true
    rl.close()
  }
  rl.on('SIGINT', onSigint)
  try {
    const answer = await rl.question(prompt)
    return interrupted ? null : answer
  } catch {
    return interrupted ? null : ''
  } finally {
    rl.off('SIGINT', onSigint)
    rl.close()
  }
}

function parseProviderAndModel(
  rawProvider?: string,
  rawModel?: string,
): { provider?: string; modelId?: string } {
  let provider = rawProvider?.trim() || undefined
  let modelId = rawModel?.trim() || undefined
  if (modelId && modelId.includes('/')) {
    const slash = modelId.indexOf('/')
    const prefix = modelId.slice(0, slash).trim()
    const rest = modelId.slice(slash + 1).trim()
    if (!prefix || !rest) {
      throw new UsageError(
        `invalid --model "${rawModel}" (expected <modelId> or <provider/modelId>)`,
      )
    }
    if (provider && provider !== prefix) {
      throw new UsageError(
        `conflicting --provider "${provider}" and --model "${rawModel}" (provider prefix "${prefix}")`,
      )
    }
    provider = prefix
    modelId = rest
  }
  return { provider, modelId }
}

function inferProviderFromKey(apiKey: string): 'anthropic' | 'openai' | undefined {
  if (apiKey.startsWith('sk-ant-')) return 'anthropic'
  if (apiKey.startsWith('sk-')) return 'openai'
  return undefined
}

export async function setup(
  api: Client,
  o: Opts,
  rest: string[] = [],
  deps: SetupDeps = {},
): Promise<number> {
  if (rest.length > 0) {
    throw new UsageError(`superagent setup does not take positional arguments: ${rest.join(' ')}`)
  }
  const stdin = deps.stdin ?? process.stdin
  const stderr = deps.stderr ?? process.stderr
  const env = deps.env ?? process.env
  const promptLine = deps.promptLine ?? defaultPromptLine
  const readStdin = deps.readStdin ?? (() => readFileSync(0, 'utf8'))
  const probeAgents = deps.probeAgents ?? probeLocalAgents

  const agentsOnly = o['agents-only'] === true
  const skipAgents = o['skip-agents'] === true
  if (agentsOnly && skipAgents) {
    throw new UsageError('--agents-only cannot be combined with --skip-agents')
  }
  if (o['api-key'] !== undefined && o['api-key-stdin']) {
    throw new UsageError('--api-key cannot be combined with --api-key-stdin')
  }

  const hasExplicitProviderInput = Boolean(
    o.provider !== undefined ||
    o.model !== undefined ||
    o['api-key'] !== undefined ||
    o['api-key-stdin'] ||
    o['base-url'] !== undefined ||
    o.api !== undefined ||
    o['thinking-level'] !== undefined,
  )
  if (agentsOnly && hasExplicitProviderInput) {
    throw new UsageError('--agents-only cannot be combined with provider credential options')
  }

  // Step 1: Fetch existing profiles and optionally re-probe agent CLIs.
  // Only run client-side local probing when targeting a local loopback Hub; for remote Hubs,
  // probe Hub-side runtimes via POST /api/v1/runtimes/probe so client paths are never pushed.
  const localHub = isLoopbackHubUrl(api.c.hub)
  const profilesRes = await api.call<{ profiles: ProfileInfo[] }>('profiles')
  let activeProfiles = profilesRes.profiles ?? []
  let addedAgents: DetectedAgent[] = []
  let updatedAgents: DetectedAgent[] = []
  let failedProbes: FailedAgentProbe[] = []
  let piCfg = localHub ? discoverPiDefault(env) : undefined

  if (!skipAgents) {
    let foundAgents: DetectedAgent[] = []
    if (localHub) {
      const probed = await probeAgents(env)
      foundAgents = probed.found
      failedProbes = probed.failedProbes
      if (probed.piCfg) piCfg = probed.piCfg
    } else {
      try {
        const remote = await api.call<{ runtimes: RuntimeProbeResult[] }>('runtimes/probe')
        for (const rt of remote.runtimes ?? []) {
          const detected = detectedAgentFromRuntimeProbe(rt)
          if (detected) foundAgents.push(detected)
        }
      } catch (e) {
        if (!(e instanceof ApiError && e.status === 501)) throw e
      }
    }
    const merged = mergeDetectedProfiles(activeProfiles, foundAgents)
    addedAgents = merged.added
    updatedAgents = merged.updated
    if (addedAgents.length > 0 || updatedAgents.length > 0) {
      const saved = await api.call<{ profiles: ProfileInfo[] }>('profiles/save', {
        profiles: merged.profiles,
      })
      activeProfiles = saved.profiles ?? merged.profiles
    }
  }

  // Step 2: Check current main session status and activate provider credentials when needed.
  const currentMain = await api.call<MainSessionInfoResponse>('main-session')
  let activeModel = currentMain.model
    ? `${currentMain.model.provider}/${currentMain.model.modelId}`
    : null
  let mainSessionStatus: MainSessionStatus = activeModel ? 'active' : 'degraded'
  let providerActivated = false
  let providerSource: string | null = null

  if (!agentsOnly) {
    let targetProvider: string | undefined
    let targetModelId: string | undefined
    let apiKey: string | undefined
    let baseUrl = o['base-url']?.trim() || undefined
    const apiProtocol = o.api?.trim() || undefined
    const thinkingLevel = o['thinking-level']?.trim() || undefined

    if (hasExplicitProviderInput) {
      const parsed = parseProviderAndModel(o.provider, o.model)
      targetProvider = parsed.provider
      targetModelId = parsed.modelId

      if (o['api-key-stdin']) {
        apiKey = readStdin().trim()
        if (!apiKey) throw new UsageError('--api-key-stdin was passed, but stdin was empty')
        providerSource = 'stdin'
      } else if (o['api-key'] !== undefined) {
        apiKey = o['api-key'].trim()
        if (!apiKey) throw new UsageError('--api-key cannot be empty')
        providerSource = 'flag'
      }

      const thinkingLevelOnly = Boolean(
        thinkingLevel &&
        !targetProvider &&
        !targetModelId &&
        !apiKey &&
        !baseUrl &&
        !apiProtocol &&
        currentMain.model,
      )
      if (thinkingLevelOnly && currentMain.model) {
        targetProvider = currentMain.model.provider
        targetModelId = currentMain.model.modelId
      }

      if (!targetProvider && apiKey && !baseUrl && !apiProtocol) {
        targetProvider = inferProviderFromKey(apiKey)
      }
      if (!targetProvider) {
        throw new UsageError(
          'specify --provider <anthropic|openai|custom> (or --model <provider/modelId>)',
        )
      }

      const builtin = BUILTIN_ENV_PROVIDERS.find((p) => p.id === targetProvider)
      if (!targetModelId) {
        if (builtin) {
          targetModelId = builtin.models[0]
        } else {
          throw new UsageError(`custom provider "${targetProvider}" requires --model <modelId>`)
        }
      }

      if (!thinkingLevelOnly && !apiKey && builtin) {
        const envKey = env[builtin.envVar]?.trim()
        if (envKey) {
          apiKey = envKey
          providerSource = builtin.envVar
        }
      }

      if (!thinkingLevelOnly && !apiKey && !baseUrl && stdin.isTTY && !o.json) {
        const label = builtin?.name ?? targetProvider
        const entered = await readHiddenInput(`${label} API key: `, stdin, stderr)
        if (entered === null) return 130
        apiKey = entered.trim() || undefined
        if (apiKey) providerSource = 'prompt'
      }

      const activated = await api.call<ActivateMainSessionResponse>('main-session/activate', {
        provider: targetProvider,
        modelId: targetModelId,
        ...(apiKey ? { apiKey } : {}),
        ...(baseUrl ? { baseUrl } : {}),
        ...(apiProtocol ? { api: apiProtocol } : {}),
        ...(thinkingLevel ? { thinkingLevel } : {}),
      })
      activeModel = `${activated.model.provider}/${activated.model.modelId}`
      mainSessionStatus = activated.mainSessionStatus
      providerActivated = true
    } else if (!activeModel) {
      // Auto-discover from environment variables first.
      const envProviders = discoverEnvProviders(env)
      if (envProviders.length > 0) {
        const workerProviderNames = activeProfiles
          .map((p) => p.provider.name)
          .filter((name): name is string => typeof name === 'string' && name.length > 0)
        const matched = workerProviderNames
          .map((name) => envProviders.find((p) => p.id === name))
          .find((p): p is (typeof envProviders)[number] => p !== undefined)
        const chosen = matched ?? envProviders[0]
        const envKey = env[chosen.envVar]?.trim()
        const activated = await api.call<ActivateMainSessionResponse>('main-session/activate', {
          provider: chosen.id,
          modelId: chosen.defaultModel,
          ...(envKey ? { apiKey: envKey } : {}),
        })
        activeModel = `${activated.model.provider}/${activated.model.modelId}`
        mainSessionStatus = activated.mainSessionStatus
        providerActivated = true
        providerSource = chosen.envVar
      } else if (piCfg) {
        const activated = await api.call<ActivateMainSessionResponse>('main-session/activate', {
          provider: piCfg.provider,
          modelId: piCfg.model,
        })
        activeModel = `${activated.model.provider}/${activated.model.modelId}`
        mainSessionStatus = activated.mainSessionStatus
        providerActivated = true
        providerSource = 'pi'
      } else if (stdin.isTTY && !o.json) {
        const rawProvider = await promptLine('AI provider (anthropic/openai) [anthropic]: ')
        if (rawProvider === null) return 130
        targetProvider = rawProvider.trim() || 'anthropic'
        const builtin = BUILTIN_ENV_PROVIDERS.find((p) => p.id === targetProvider)
        if (builtin) {
          targetModelId = builtin.models[0]
        } else {
          const rawModel = await promptLine(`Model ID for ${targetProvider}: `)
          if (rawModel === null) return 130
          targetModelId = rawModel.trim()
          if (!targetModelId) {
            throw new UsageError(`custom provider "${targetProvider}" requires a model ID`)
          }
          const rawBaseUrl = await promptLine(`Base URL for ${targetProvider}: `)
          if (rawBaseUrl === null) return 130
          baseUrl = rawBaseUrl.trim() || undefined
        }
        const label = builtin?.name ?? targetProvider
        const entered = await readHiddenInput(
          `${label} API key${addedAgents.length > 0 || updatedAgents.length > 0 ? ' (leave blank to skip)' : ''}: `,
          stdin,
          stderr,
        )
        if (entered === null) return 130
        apiKey = entered.trim() || undefined
        if (targetModelId && (apiKey || (!builtin && baseUrl))) {
          const activated = await api.call<ActivateMainSessionResponse>('main-session/activate', {
            provider: targetProvider,
            modelId: targetModelId,
            ...(apiKey ? { apiKey } : {}),
            ...(baseUrl ? { baseUrl } : {}),
          })
          activeModel = `${activated.model.provider}/${activated.model.modelId}`
          mainSessionStatus = activated.mainSessionStatus
          providerActivated = true
          providerSource = apiKey ? 'prompt' : 'base-url'
        }
      }
    }
  }

  const hasAgents = activeProfiles.length > 0
  const hasProviderCredentials = mainSessionStatus === 'active'
  const ready = hasAgents && hasProviderCredentials
  const missing: string[] = [
    ...(!hasAgents ? ['agent_cli'] : []),
    ...(!hasProviderCredentials ? ['provider_credentials'] : []),
  ]
  const remediation: string[] = []
  if (!hasAgents) {
    remediation.push(
      'Install a local agent CLI (claude, codex, or pi), then run `superagent setup`.',
    )
  }
  if (!hasProviderCredentials) {
    remediation.push(
      'Export ANTHROPIC_API_KEY or OPENAI_API_KEY (or pass --provider and --api-key-stdin), then run `superagent setup`.',
    )
  }
  const readiness = {
    ready,
    status: ready ? ('ready' as const) : ('degraded' as const),
    hasAgents,
    hasProviderCredentials,
    missing,
  }

  const didWork = providerActivated || addedAgents.length > 0 || updatedAgents.length > 0
  const exitCode = !agentsOnly && !hasProviderCredentials && !didWork ? 1 : 0

  if (o.json) {
    print({
      hub: api.c.hub,
      ready,
      readiness,
      providerActivated,
      ...(providerSource ? { providerSource } : {}),
      mainSession: activeModel,
      mainSessionStatus,
      agents: activeProfiles.map((p) => ({
        id: p.id,
        agent: p.agent,
        ...(p.bin ? { bin: p.bin } : {}),
      })),
      addedAgents: addedAgents.map((a) => ({
        id: a.profile.id,
        agent: a.profile.agent,
        version: a.version,
        bin: a.profile.bin,
      })),
      updatedAgents: updatedAgents.map((a) => ({
        id: a.profile.id,
        agent: a.profile.agent,
        version: a.version,
        bin: a.profile.bin,
      })),
      failedProbes,
      remediation,
    })
    return exitCode
  }

  console.log(`configured hub at ${api.c.hub} (admin token preserved)`)
  for (const a of addedAgents) {
    console.log(`  agent added: ${a.profile.agent} ${a.version}  (${a.profile.bin})`)
  }
  for (const a of updatedAgents) {
    console.log(`  agent updated: ${a.profile.agent} ${a.version}  (${a.profile.bin})`)
  }
  if (!skipAgents && addedAgents.length === 0 && updatedAgents.length === 0) {
    if (activeProfiles.length > 0) {
      console.log(`  agents: ${activeProfiles.map((p) => p.id).join(', ')} (up to date)`)
    } else {
      console.log(
        `  warning: no agent CLI found (claude, codex, or pi) — tasks cannot run until one is installed.`,
      )
    }
  }
  for (const fp of failedProbes) {
    console.log(`  skipped ${fp.bin}: ${fp.reason}`)
  }

  if (providerActivated && activeModel) {
    console.log(`  provider: activated ${activeModel}`)
  } else if (activeModel) {
    console.log(`  provider: ${activeModel} (already active)`)
  } else if (!agentsOnly) {
    console.log(
      `  warning: no AI provider credentials configured — conversational routing, role sessions, and /plan remain unavailable.`,
    )
    console.log(
      `  hint: export ANTHROPIC_API_KEY or OPENAI_API_KEY, pass --provider with --api-key-stdin, or run \`superagent setup\` on an interactive terminal.`,
    )
  }

  console.log(`\nnext:`)
  if (ready) {
    console.log(`  superagent ask "write hello.py" --wait            # run a task on this hub`)
    console.log(`  superagent status                                 # check hub health`)
  } else {
    for (const step of remediation) {
      console.log(`  # ${step}`)
    }
  }
  return exitCode
}
