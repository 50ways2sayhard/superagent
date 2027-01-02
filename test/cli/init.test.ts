import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync, spawn } from 'node:child_process'
import { EventEmitter } from 'node:events'
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readFileSync,
  realpathSync,
  writeFileSync,
} from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { join } from 'node:path'
import { parse } from 'yaml'
import { ApiError, Client, UsageError } from '../../clients/cli/client.ts'
import type { HiddenInputStream } from '../../clients/cli/commands/admin.ts'
import { isLoopbackHubUrl, setup } from '../../clients/cli/commands/setup.ts'
import { parse as parseCliArgs } from '../../clients/cli/options.ts'
import { loadHubConfig } from '../../src/config/hub.ts'
import { serve } from '../../src/server/serve.ts'
import { background, freePort, machine, sa, waitFor } from '../support/e2e.ts'
import { tempDir } from '../support/tmp.ts'

const fakeClaude = `#!/usr/bin/env node
if (process.argv.includes('--version')) { console.log('2.1.311 (Claude Code)'); process.exit(0) }
require('fs').writeFileSync('hello.py', 'print("hello")\\n')
console.log(JSON.stringify({ type: 'result', subtype: 'success', is_error: false, result: '\`\`\`superagent-report\\n{"status":"ready","summary":"Wrote hello.py"}\\n\`\`\`' }))
`
const fakeCodex = `#!/usr/bin/env node
if (process.argv.includes('--version')) { console.log('codex-cli 0.160.1'); process.exit(0) }
process.exit(1)
`

test('init, serve, ask: a fresh machine runs its first task without copying any token', async (t) => {
  const m = machine(t, { claude: fakeClaude, codex: fakeCodex })
  const port = await freePort()

  const init = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--no-start', '--no-project'],
    m.env,
  )
  assert.equal(init.code, 0, init.err)
  assert.match(init.out, /claude_code 2\.1\.311/)
  assert.match(init.out, /codex 0\.160\.1/)
  assert.match(init.out, /superagent serve/)

  const runner = parse(readFileSync(join(m.dir, 'workers.yaml'), 'utf8'))
  assert.deepEqual(
    runner.profiles.map((p: { agent: string }) => p.agent),
    ['claude_code', 'codex'],
  )
  assert.equal(runner.profiles[0].permission_mode, 'acceptEdits')
  assert.equal(runner.profiles[0].args, undefined)
  assert.equal(runner.profiles[1].sandbox_policy, 'workspace-write')
  assert.equal(runner.profiles[1].args, undefined)
  assert.doesNotMatch(
    readFileSync(join(m.dir, 'hub.yaml'), 'utf8'),
    new RegExp(JSON.parse(readFileSync(m.env.SA_CLIENT_CONFIG!, 'utf8')).token),
  )

  const hub = background(m, ['serve'])
  await waitFor(
    async () => (await sa(['status'], m.env)).code === 0,
    () => `hub to start:\n${hub.log()}`,
  )
  const asked = await sa(['ask', 'write hello.py', '--wait'], m.env)

  assert.equal(asked.code, 0, asked.err + hub.log())
  assert.match(asked.out, /Wrote hello\.py/)
  assert.ok(existsSync(join(m.dir, 'hub.db')))
})

test('init refuses to overwrite an existing setup unless forced', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  await sa(['init', '--admin', 'me', '--no-start', '--no-project'], m.env)
  const firstToken = JSON.parse(readFileSync(m.env.SA_CLIENT_CONFIG!, 'utf8')).token

  const again = await sa(['init', '--admin', 'me', '--no-start', '--no-project'], m.env)
  const forced = await sa(['init', '--admin', 'me', '--force', '--no-start', '--no-project'], m.env)

  assert.equal(again.code, 1)
  assert.match(again.err, /already initialized.*--force/i)
  assert.equal(forced.code, 0)
  assert.notEqual(JSON.parse(readFileSync(m.env.SA_CLIENT_CONFIG!, 'utf8')).token, firstToken)
})

test('init says so when no agent CLI is installed', async (t) => {
  const m = machine(t, {})

  const r = await sa(['init', '--admin', 'me', '--no-start', '--no-project'], m.env)

  assert.equal(r.code, 0)
  assert.match(r.out + r.err, /no agent CLI found/i)
})

test('serve refuses a hub.yaml timing it does not know', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  await sa(['init', '--admin', 'me', '--no-start', '--no-project'], m.env)
  writeFileSync(join(m.dir, 'hub.yaml'), 'timing:\n  retry_base: 200\n', { flag: 'a' })

  const r = await sa(['serve'], m.env)

  assert.equal(r.code, 1)
  assert.match(r.err, /timing\.retry_base/)
})

test('serve refuses a cron job it cannot schedule and a rule with an unknown mode', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  await sa(['init', '--admin', 'me', '--no-start', '--no-project'], m.env)
  const hubYaml = readFileSync(join(m.dir, 'hub.yaml'), 'utf8')
  writeFileSync(join(m.dir, 'hub.yaml'), hubYaml + 'cron:\n  - { job: digest, at: ["8am"] }\n')
  const badCron = await sa(['serve'], m.env)
  writeFileSync(
    join(m.dir, 'rules.yaml'),
    '- { id: digest, instruction: x, match: { source: cron }, mode: sometimes }\n',
  )
  writeFileSync(join(m.dir, 'hub.yaml'), hubYaml + 'rules: rules.yaml\n')
  const badRule = await sa(['serve'], m.env)

  assert.equal(badCron.code, 1)
  assert.match(badCron.err, /cron\.digest\.at takes "HH:MM"/)
  assert.equal(badRule.code, 1)
  assert.match(badRule.err, /rule digest: mode is off, observe or auto/)
})

test('Phase 3 init: validates --port, backs up configs on --force, includes --dir in next, and discovers pi', async (t) => {
  const fakePi = `#!/usr/bin/env node
if (process.argv.includes('--version')) { console.log('pi 0.42.0'); process.exit(0) }
process.exit(0)
`
  const m = machine(t, { claude: fakeClaude, pi: fakePi })

  // Invalid --port exits 64.
  const badPort = await sa(['init', '--port', 'abc', '--no-start', '--no-project'], m.env)
  assert.equal(badPort.code, 64)
  assert.match(badPort.err, /invalid --port/)

  // Seed ~/.pi/agent/models.json inside isolated HOME so pi & main_session are auto-discovered.
  const piDir = join(m.env.HOME!, '.pi', 'agent')
  mkdirSync(piDir, { recursive: true })
  writeFileSync(
    join(piDir, 'models.json'),
    JSON.stringify({
      providers: {
        localproxy: {
          api: 'openai-completions',
          baseUrl: 'http://127.0.0.1:4000/v1',
          models: [{ id: 'dev-model' }],
        },
      },
    }),
  )

  const customDir = join(m.root, 'custom-hub')
  const first = await sa(
    ['init', '--dir', customDir, '--admin', 'me', '--no-start', '--no-project'],
    m.env,
  )
  assert.equal(first.code, 0, first.err)
  assert.match(
    first.out,
    new RegExp(`superagent serve --dir ${customDir.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}`),
  )
  assert.match(first.out, /main_session: localproxy\/dev-model/)

  const workers = parse(readFileSync(join(customDir, 'workers.yaml'), 'utf8'))
  assert.ok(
    workers.profiles.some(
      (p: { agent: string; pi_provider?: string }) =>
        p.agent === 'pi' && p.pi_provider === 'localproxy',
    ),
  )

  // --force backs up existing hub.yaml and workers.yaml.
  const forced = await sa(
    [
      'init',
      '--dir',
      customDir,
      '--admin',
      'me',
      '--force',
      '--no-start',
      '--no-project',
      '--json',
    ],
    m.env,
  )
  assert.equal(forced.code, 0, forced.err)
  const parsed = JSON.parse(forced.out)
  assert.equal(parsed.backups.length, 2)
  assert.ok(parsed.backups.every((b: string) => existsSync(b)))
  assert.equal(parsed.mainSessionStatus, 'active')
  assert.deepEqual(parsed.degradedReasons, [])
})

test('init auto-discovers ANTHROPIC_API_KEY / OPENAI_API_KEY without models.json, never writes raw keys, and activates plan sessions', async (t) => {
  // 1. Codex-only machine with both keys matches OpenAI worker provider.
  const mCodex = machine(t, { codex: fakeCodex })
  const codexEnv = {
    ...mCodex.env,
    ANTHROPIC_API_KEY: 'sk-ant-secret-never-write',
    OPENAI_API_KEY: 'sk-openai-secret-never-write',
  }
  const codexInit = await sa(
    ['init', '--admin', 'me', '--no-start', '--no-project', '--json'],
    codexEnv,
  )
  assert.equal(codexInit.code, 0, codexInit.err)
  const codexJson = JSON.parse(codexInit.out)
  assert.equal(codexJson.mainSession, 'openai/gpt-5.6-sol')
  assert.equal(codexJson.mainSessionStatus, 'active')
  assert.deepEqual(codexJson.degradedReasons, [])
  const codexHubYaml = readFileSync(join(mCodex.dir, 'hub.yaml'), 'utf8')
  const codexWorkersYaml = readFileSync(join(mCodex.dir, 'workers.yaml'), 'utf8')
  assert.doesNotMatch(codexHubYaml, /sk-ant-secret|sk-openai-secret/)
  assert.doesNotMatch(codexWorkersYaml, /sk-ant-secret|sk-openai-secret/)

  // 2. Claude machine with ANTHROPIC_API_KEY writes anthropic main_session and serve() activates PiMainSession + PiPlanSessions.
  const mClaude = machine(t, { claude: fakeClaude })
  const port = await freePort()
  const prevAnthropicKey = process.env.ANTHROPIC_API_KEY
  const prevOpenaiKey = process.env.OPENAI_API_KEY
  process.env.ANTHROPIC_API_KEY = 'sk-ant-live-test-key'
  delete process.env.OPENAI_API_KEY
  try {
    const claudeInit = await sa(
      ['init', '--admin', 'me', '--port', String(port), '--no-start', '--no-project', '--json'],
      {
        ...mClaude.env,
        ANTHROPIC_API_KEY: 'sk-ant-live-test-key',
      },
    )
    assert.equal(claudeInit.code, 0, claudeInit.err)
    const claudeJson = JSON.parse(claudeInit.out)
    assert.equal(claudeJson.mainSession, 'anthropic/claude-sonnet-4-5')
    assert.equal(claudeJson.mainSessionStatus, 'active')
    assert.deepEqual(claudeJson.degradedReasons, [])

    const cfg = loadHubConfig(join(mClaude.dir, 'hub.yaml'), mClaude.env)
    assert.equal(cfg.mainSession?.model, 'anthropic/claude-sonnet-4-5')

    const served = await serve(cfg, () => {})
    t.after(() => served.close())
    assert.equal(served.mainSessionStatus, 'active')
    assert.deepEqual(served.degradedReasons, [])

    const healthRes = await fetch(`http://127.0.0.1:${port}/api/v1/health`)
    assert.equal(healthRes.status, 200)
    const health = (await healthRes.json()) as {
      mainSessionStatus?: string
      degradedReasons?: string[]
    }
    assert.equal(health.mainSessionStatus, 'active')
    assert.deepEqual(health.degradedReasons, [])

    const created = served.hub.createPlan({
      title: 'Test Plan',
      slug: 'test-plan',
      summary: 'Verify plan sessions are enabled',
      bodyMarkdown: '## Goal\nCheck plan sessions',
      initiator: 'me',
      steps: [{ stepKey: 's1', title: 'Step 1' }],
    })
    assert.equal(created.ok, true)
    const planMsg = served.hub.sendPlanMessage(created.plan.id, {
      text: 'hello plan',
      by: { login: 'me', admin: true },
    })
    assert.equal(planMsg.ok, true)
  } finally {
    if (prevAnthropicKey === undefined) delete process.env.ANTHROPIC_API_KEY
    else process.env.ANTHROPIC_API_KEY = prevAnthropicKey
    if (prevOpenaiKey === undefined) delete process.env.OPENAI_API_KEY
    else process.env.OPENAI_API_KEY = prevOpenaiKey
  }
})

test('init without credentials prints degraded warning, reports degradedReasons in --json, and SA_INIT_NO_MAIN_SESSION opts out', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  const cleanEnv = { ...m.env }
  delete cleanEnv.ANTHROPIC_API_KEY
  delete cleanEnv.OPENAI_API_KEY

  const cliRes = await sa(['init', '--admin', 'me', '--no-start', '--no-project'], cleanEnv)
  assert.equal(cliRes.code, 0, cliRes.err)
  assert.match(cliRes.out, /warning:.*no AI provider credentials configured/i)
  assert.match(cliRes.out, /ANTHROPIC_API_KEY|OPENAI_API_KEY/)
  assert.match(cliRes.out, /superagent setup/)
  assert.doesNotMatch(cliRes.out, /main_session|no_provider_credentials|superagent init --force/)
  assert.doesNotMatch(cliRes.out, /superagent ask/)

  const jsonRes = await sa(
    ['init', '--admin', 'me', '--force', '--no-start', '--no-project', '--json'],
    cleanEnv,
  )
  assert.equal(jsonRes.code, 0, jsonRes.err)
  const parsed = JSON.parse(jsonRes.out)
  assert.equal(parsed.mainSession, null)
  assert.equal(parsed.mainSessionStatus, 'degraded')
  assert.deepEqual(parsed.degradedReasons, ['no_provider_credentials'])
  assert.equal(parsed.ready, false)
  assert.equal(parsed.readiness?.ready, false)
  assert.equal(parsed.readiness?.status, 'degraded')
  assert.equal(parsed.readiness?.hasAgents, true)
  assert.equal(parsed.readiness?.hasProviderCredentials, false)
  assert.deepEqual(parsed.readiness?.missing, ['provider_credentials'])
  assert.ok(
    Array.isArray(parsed.remediation) &&
      parsed.remediation.some((step: string) => /superagent setup/.test(step)),
  )

  // SA_INIT_NO_MAIN_SESSION suppresses main_session even when API keys exist.
  const optOutPlain = await sa(['init', '--admin', 'me', '--force', '--no-start', '--no-project'], {
    ...cleanEnv,
    ANTHROPIC_API_KEY: 'sk-ant-ignored',
    SA_INIT_NO_MAIN_SESSION: '1',
  })
  assert.equal(optOutPlain.code, 0, optOutPlain.err)
  assert.doesNotMatch(optOutPlain.out, /main_session_disabled_by_env|superagent init --force/)
  assert.doesNotMatch(optOutPlain.out, /superagent ask/)
  assert.match(optOutPlain.out, /superagent setup/)

  const optOutRes = await sa(
    ['init', '--admin', 'me', '--force', '--no-start', '--no-project', '--json'],
    {
      ...cleanEnv,
      ANTHROPIC_API_KEY: 'sk-ant-ignored',
      SA_INIT_NO_MAIN_SESSION: '1',
    },
  )
  assert.equal(optOutRes.code, 0, optOutRes.err)
  const optOutJson = JSON.parse(optOutRes.out)
  assert.equal(optOutJson.mainSession, null)
  assert.equal(optOutJson.mainSessionStatus, 'degraded')
  assert.deepEqual(optOutJson.degradedReasons, ['main_session_disabled_by_env'])
  assert.equal(optOutJson.ready, false)
  assert.equal(optOutJson.readiness?.status, 'degraded')
})

test('interactive init inside a git repo registers project, starts daemon, and allows immediate ask', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  const port = await freePort()
  const repoDir = join(m.root, 'demo-repo')
  mkdirSync(repoDir, { recursive: true })
  execFileSync('git', ['init'], { cwd: repoDir, stdio: 'ignore' })

  const envWithGit: NodeJS.ProcessEnv = {
    ...m.env,
    PATH: `${m.env.PATH}:/usr/bin:/bin`,
  }
  delete envWithGit.ANTHROPIC_API_KEY
  delete envWithGit.OPENAI_API_KEY

  t.after(async () => {
    await sa(['daemon', 'stop', '--dir', m.dir], envWithGit)
  })

  const r = await sa(['init', '--admin', 'me', '--port', String(port)], envWithGit, repoDir)
  assert.equal(r.code, 0, r.err)
  assert.match(r.out, /project:\s+demo-repo/)
  assert.match(r.out, /daemon:\s+started on/)
  assert.doesNotMatch(r.out, /superagent serve/)
  assert.doesNotMatch(r.out, /superagent ask/)
  assert.match(r.out, /superagent setup/)

  const projectsYaml = parse(readFileSync(join(m.dir, 'projects.yaml'), 'utf8')) as {
    projects: { name: string; kind: string; path: string; isolation?: string }[]
  }
  assert.equal(projectsYaml.projects.length, 1)
  assert.equal(projectsYaml.projects[0].name, 'demo-repo')
  assert.equal(projectsYaml.projects[0].kind, 'local')
  assert.equal(projectsYaml.projects[0].path, realpathSync(repoDir))
  assert.equal(projectsYaml.projects[0].isolation, 'worktree')

  const healthRes = await fetch(`http://127.0.0.1:${port}/api/v1/health`)
  assert.equal(healthRes.status, 200)
  const health = (await healthRes.json()) as {
    mainSessionStatus?: string
    degradedReasons?: string[]
  }
  assert.equal(health.mainSessionStatus, 'degraded')
  assert.deepEqual(health.degradedReasons, ['main_session_not_configured'])

  const asked = await sa(['ask', 'write hello.py', '--wait'], envWithGit)
  assert.equal(asked.code, 0, asked.err)
  assert.match(asked.out, /Wrote hello\.py/)
})

test('init preserves malformed or invalid projects.yaml with a warning and still creates missing projects.yaml', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  const repoDir = join(m.root, 'demo-repo')
  mkdirSync(repoDir, { recursive: true })
  execFileSync('git', ['init'], { cwd: repoDir, stdio: 'ignore' })

  const envWithGit: NodeJS.ProcessEnv = {
    ...m.env,
    PATH: `${m.env.PATH}:/usr/bin:/bin`,
  }
  const projectsPath = join(m.dir, 'projects.yaml')

  // 1. YAML syntax error in existing projects.yaml is preserved and warns.
  const brokenYaml = 'projects:\n  - name: existing\n    kind: [unterminated\n'
  mkdirSync(m.dir, { recursive: true })
  writeFileSync(projectsPath, brokenYaml)

  const syntaxRes = await sa(['init', '--admin', 'me', '--no-start'], envWithGit, repoDir)
  assert.equal(syntaxRes.code, 1, syntaxRes.err)
  assert.equal(readFileSync(projectsPath, 'utf8'), brokenYaml)
  assert.match(syntaxRes.out, /warning:.*projects\.yaml/i)
  assert.doesNotMatch(syntaxRes.out, /^\s+project:/m)
  assert.doesNotMatch(syntaxRes.out, /--scope/)

  // 2. Schema validation error (non-array projects) is preserved and warns.
  const invalidSchemaYaml = 'projects: "not-a-list"\n'
  writeFileSync(projectsPath, invalidSchemaYaml)

  const schemaRes = await sa(
    ['init', '--admin', 'me', '--force', '--no-start'],
    envWithGit,
    repoDir,
  )
  assert.equal(schemaRes.code, 1, schemaRes.err)
  assert.equal(readFileSync(projectsPath, 'utf8'), invalidSchemaYaml)
  assert.match(schemaRes.out, /warning:.*projects\.yaml.*projects must be a list/i)
  assert.doesNotMatch(schemaRes.out, /^\s+project:/m)
  assert.doesNotMatch(schemaRes.out, /--scope/)

  // 3. Duplicate project names validation error is preserved and warns.
  const duplicateNamesYaml =
    'projects:\n  - name: dup\n    kind: local\n    path: /tmp/a\n  - name: dup\n    kind: local\n    path: /tmp/b\n'
  writeFileSync(projectsPath, duplicateNamesYaml)

  const dupRes = await sa(['init', '--admin', 'me', '--force', '--no-start'], envWithGit, repoDir)
  assert.equal(dupRes.code, 1, dupRes.err)
  assert.equal(readFileSync(projectsPath, 'utf8'), duplicateNamesYaml)
  assert.match(dupRes.out, /warning:.*projects\.yaml/i)
  assert.doesNotMatch(dupRes.out, /^\s+project:/m)
  assert.doesNotMatch(dupRes.out, /--scope/)

  // 4. Missing projects.yaml (ENOENT) still creates the file and registers the current git repo.
  const { rmSync } = await import('node:fs')
  rmSync(projectsPath)
  assert.equal(existsSync(projectsPath), false)

  const missingRes = await sa(
    ['init', '--admin', 'me', '--force', '--no-start'],
    envWithGit,
    repoDir,
  )
  assert.equal(missingRes.code, 0, missingRes.err)
  assert.match(missingRes.out, /project:\s+demo-repo/)
  assert.doesNotMatch(missingRes.out, /warning:.*projects\.yaml/i)

  const created = parse(readFileSync(projectsPath, 'utf8')) as {
    projects: { name: string; kind: string; path: string }[]
  }
  assert.equal(created.projects.length, 1)
  assert.equal(created.projects[0].name, 'demo-repo')
  assert.equal(created.projects[0].kind, 'local')
  assert.equal(created.projects[0].path, realpathSync(repoDir))
})

test('init --json inside a git repo registers project, starts daemon unless --no-start, and reports structured results', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  const port = await freePort()
  const repoDir = join(m.root, 'json-repo')
  mkdirSync(repoDir, { recursive: true })
  execFileSync('git', ['init'], { cwd: repoDir, stdio: 'ignore' })

  const envWithGit: NodeJS.ProcessEnv = {
    ...m.env,
    PATH: `${m.env.PATH}:/usr/bin:/bin`,
  }
  delete envWithGit.ANTHROPIC_API_KEY
  delete envWithGit.OPENAI_API_KEY

  t.after(async () => {
    await sa(['daemon', 'stop', '--dir', m.dir], envWithGit)
  })

  const r = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--json'],
    envWithGit,
    repoDir,
  )
  assert.equal(r.code, 0, r.err)
  const parsed = JSON.parse(r.out)
  assert.equal(parsed.project?.name, 'json-repo')
  assert.equal(parsed.project?.path, realpathSync(repoDir))
  assert.equal(parsed.project?.alreadyRegistered, false)
  assert.equal(parsed.projectError, null)
  assert.equal(parsed.daemon?.running, true)
  assert.equal(parsed.daemon?.hubUrl, `http://127.0.0.1:${port}`)
  assert.equal(parsed.daemonError, null)

  await sa(['daemon', 'stop', '--dir', m.dir], envWithGit)

  const noStart = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--force', '--no-start', '--json'],
    envWithGit,
    repoDir,
  )
  assert.equal(noStart.code, 0, noStart.err)
  const noStartJson = JSON.parse(noStart.out)
  assert.equal(noStartJson.project?.name, 'json-repo')
  assert.equal(noStartJson.project?.alreadyRegistered, true)
  assert.equal(noStartJson.projectError, null)
  assert.equal(noStartJson.daemon, null)
  assert.equal(noStartJson.daemonError, null)
})

test('init outside a git repo prints superagent projects add hint before superagent ask', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  const nonGitDir = join(m.root, 'plain-dir')
  mkdirSync(nonGitDir, { recursive: true })

  const r = await sa(
    ['init', '--admin', 'me', '--no-start'],
    { ...m.env, ANTHROPIC_API_KEY: 'sk-ant-ready-test-key' },
    nonGitDir,
  )
  assert.equal(r.code, 0, r.err)
  const addIdx = r.out.indexOf('superagent projects add <path>')
  const askIdx = r.out.indexOf('superagent ask ')
  assert.ok(addIdx > 0, `expected projects add hint in output:\n${r.out}`)
  assert.ok(askIdx > addIdx, `expected projects add hint before superagent ask:\n${r.out}`)
})

test('init --json reports --no-project, projectError, daemonError, and savedLogin: false', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  const repoDir = join(m.root, 'edge-repo')
  mkdirSync(repoDir, { recursive: true })
  execFileSync('git', ['init'], { cwd: repoDir, stdio: 'ignore' })
  const envWithGit: NodeJS.ProcessEnv = { ...m.env, PATH: `${m.env.PATH}:/usr/bin:/bin` }

  // 1. --no-project skips project registration even inside a git repo.
  const noProj = await sa(
    ['init', '--admin', 'me', '--no-start', '--no-project', '--json'],
    envWithGit,
    repoDir,
  )
  assert.equal(noProj.code, 0, noProj.err)
  const noProjJson = JSON.parse(noProj.out)
  assert.equal(noProjJson.project, null)
  assert.equal(noProjJson.projectError, null)
  assert.equal(existsSync(join(m.dir, 'projects.yaml')), false)

  // 2. Corrupt projects.yaml populates projectError cleanly in JSON output and exits 1.
  writeFileSync(join(m.dir, 'projects.yaml'), 'projects: [invalid: yaml: :::', 'utf8')
  const projErr = await sa(
    ['init', '--admin', 'me', '--force', '--no-start', '--json'],
    envWithGit,
    repoDir,
  )
  assert.equal(projErr.code, 1, projErr.err)
  const projErrJson = JSON.parse(projErr.out)
  assert.equal(projErrJson.project, null)
  assert.equal(typeof projErrJson.projectError, 'string')
  assert.ok(projErrJson.projectError.length > 0)

  // 3. Occupied non-SuperAgent port populates daemonError without throwing and exits 1 in both JSON and text modes.
  const blocker = createServer((_req, res) => {
    res.writeHead(200, { 'content-type': 'text/plain' }).end('not superagent')
  })
  await new Promise<void>((r) => blocker.listen(0, '127.0.0.1', r))
  t.after(async () => {
    blocker.closeAllConnections()
    await new Promise<void>((r) => blocker.close(() => r()))
  })
  const blockedPort = (blocker.address() as AddressInfo).port
  const daemonErr = await sa(
    ['init', '--admin', 'me', '--force', '--no-project', '--port', String(blockedPort), '--json'],
    envWithGit,
    repoDir,
  )
  assert.equal(daemonErr.code, 1, daemonErr.err)
  const daemonErrJson = JSON.parse(daemonErr.out)
  assert.equal(daemonErrJson.daemon, null)
  assert.equal(typeof daemonErrJson.daemonError, 'string')
  assert.match(daemonErrJson.daemonError, /already in use|not a superagent/i)

  const daemonErrPlain = await sa(
    ['init', '--admin', 'me', '--force', '--no-project', '--port', String(blockedPort)],
    envWithGit,
    repoDir,
  )
  assert.equal(daemonErrPlain.code, 1, daemonErrPlain.err)
  assert.match(daemonErrPlain.out, /warning: could not start daemon automatically/i)

  // 4. --dir targeting a different hub than existing client.json keeps savedLogin=false and emits token.
  const otherDir = join(m.root, 'other-hub-dir')
  const otherPort = await freePort()
  const separate = await sa(
    [
      'init',
      '--admin',
      'me',
      '--dir',
      otherDir,
      '--port',
      String(otherPort),
      '--no-start',
      '--no-project',
      '--json',
    ],
    envWithGit,
    repoDir,
  )
  assert.equal(separate.code, 0, separate.err)
  const separateJson = JSON.parse(separate.out)
  assert.equal(separateJson.clientConfig, undefined)
  assert.equal(typeof separateJson.token, 'string')
  assert.ok(separateJson.token.length > 0)
})

test('init --force restarts an active managed daemon so rotated token works immediately', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  const port = await freePort()
  const env: NodeJS.ProcessEnv = {
    ...m.env,
    SA_INIT_NO_MAIN_SESSION: '1',
  }

  t.after(async () => {
    await sa(['daemon', 'stop', '--dir', m.dir], env)
  })

  const first = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--no-project', '--json'],
    env,
  )
  assert.equal(first.code, 0, first.err)
  const firstJson = JSON.parse(first.out)
  assert.equal(firstJson.daemon?.running, true)
  assert.equal(firstJson.restartRequired, false)
  const firstPid = firstJson.daemon.pid
  const firstToken = JSON.parse(readFileSync(m.env.SA_CLIENT_CONFIG!, 'utf8')).token

  const forced = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--force', '--no-project', '--json'],
    env,
  )
  assert.equal(forced.code, 0, forced.err)
  const forcedJson = JSON.parse(forced.out)
  assert.equal(forcedJson.daemon?.running, true)
  assert.equal(forcedJson.daemon?.managed, true)
  assert.equal(forcedJson.daemon?.restarted, true)
  assert.equal(forcedJson.restartRequired, false)
  assert.notEqual(forcedJson.daemon?.pid, firstPid)

  const secondToken = JSON.parse(readFileSync(m.env.SA_CLIENT_CONFIG!, 'utf8')).token
  assert.notEqual(secondToken, firstToken)

  // Follow-up authenticated CLI command succeeds immediately without HTTP 401.
  const st = await sa(['status'], env)
  assert.equal(st.code, 0, st.err)

  // --force with --no-start while managed daemon is active warns, sets restartRequired: true, and exits 1.
  const noStartJsonRes = await sa(
    [
      'init',
      '--admin',
      'me',
      '--port',
      String(port),
      '--force',
      '--no-start',
      '--no-project',
      '--json',
    ],
    env,
  )
  assert.equal(noStartJsonRes.code, 1, noStartJsonRes.err)
  const noStartJson = JSON.parse(noStartJsonRes.out)
  assert.equal(noStartJson.daemon, null)
  assert.equal(noStartJson.restartRequired, true)

  const noStartPlain = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--force', '--no-start', '--no-project'],
    env,
  )
  assert.equal(noStartPlain.code, 1, noStartPlain.err)
  assert.match(noStartPlain.out, /warning:.*still running.*previous admin token/i)
  assert.match(noStartPlain.out, /superagent daemon restart/)
  assert.doesNotMatch(noStartPlain.out, /superagent ask/)
})

test('init --force against an external Hub leaves it alive, warns, and sets restartRequired: true', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  const port = await freePort()
  const env: NodeJS.ProcessEnv = {
    ...m.env,
    SA_INIT_NO_MAIN_SESSION: '1',
  }

  const initial = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--no-start', '--no-project'],
    env,
  )
  assert.equal(initial.code, 0, initial.err)

  // Start an external Hub (not managed via hub.pid).
  const hub = background(m, ['serve', '--port', String(port)])
  await waitFor(
    async () =>
      (await fetch(`http://127.0.0.1:${port}/api/v1/health`).catch(() => null))?.ok === true,
    () => `external hub to start:\n${hub.log()}`,
  )

  const forcedJsonRes = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--force', '--no-project', '--json'],
    env,
  )
  assert.equal(forcedJsonRes.code, 1, forcedJsonRes.err)
  const forcedJson = JSON.parse(forcedJsonRes.out)
  assert.equal(forcedJson.daemon?.external, true)
  assert.equal(forcedJson.restartRequired, true)

  // External Hub must remain untouched.
  const stillUp = await fetch(`http://127.0.0.1:${port}/api/v1/health`)
  assert.equal(stillUp.status, 200)

  const forcedPlain = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--force', '--no-project'],
    env,
  )
  assert.equal(forcedPlain.code, 1, forcedPlain.err)
  assert.match(forcedPlain.out, /warning:.*external hub.*previous admin token/i)
  assert.doesNotMatch(forcedPlain.out, /superagent ask/)
})

test('init --force refuses to kill an unrelated live process referenced by a stale hub.pid', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  const port = await freePort()
  const env: NodeJS.ProcessEnv = {
    ...m.env,
    SA_INIT_NO_MAIN_SESSION: '1',
  }

  const initial = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--no-start', '--no-project'],
    env,
  )
  assert.equal(initial.code, 0, initial.err)

  // Spawn an unrelated process and plant its PID in hub.pid to simulate OS PID recycling.
  const unrelated = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)'], {
    stdio: 'ignore',
  })
  assert.ok(unrelated.pid)
  t.after(() => {
    try {
      unrelated.kill('SIGKILL')
    } catch {
      // Ignore already exited.
    }
  })
  writeFileSync(join(m.dir, 'hub.pid'), `${unrelated.pid}\n`)

  const forced = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--force', '--no-project', '--json'],
    env,
  )
  assert.equal(forced.code, 1, forced.err)
  const parsed = JSON.parse(forced.out)
  assert.equal(parsed.daemon, null)
  assert.match(parsed.daemonError, /refusing to stop pid/i)
  assert.equal(parsed.restartRequired, false)

  // Unrelated process must still be alive.
  assert.doesNotThrow(() => process.kill(unrelated.pid!, 0))
})

test('init --force --port <other> pre-probes target port before stopping a healthy managed Hub', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  const managedPort = await freePort()
  const env: NodeJS.ProcessEnv = {
    ...m.env,
    SA_INIT_NO_MAIN_SESSION: '1',
  }

  t.after(async () => {
    await sa(['daemon', 'stop', '--dir', m.dir], env)
  })

  // Start a healthy managed Hub on managedPort.
  const first = await sa(
    ['init', '--admin', 'me', '--port', String(managedPort), '--no-project', '--json'],
    env,
  )
  assert.equal(first.code, 0, first.err)
  const firstJson = JSON.parse(first.out)
  assert.equal(firstJson.daemon?.running, true)
  const managedPid = firstJson.daemon.pid
  assert.ok(typeof managedPid === 'number' && managedPid > 0)

  // 1. Target port occupied by an external Hub: managed Hub must remain alive untouched.
  const extHub = createServer((req, res) => {
    if (req.url === '/api/v1/health') {
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ service: 'superagent-hub', ok: true, pid: 999999 }))
      return
    }
    res.writeHead(404).end()
  })
  await new Promise<void>((r) => extHub.listen(0, '127.0.0.1', r))
  t.after(async () => {
    extHub.closeAllConnections()
    await new Promise<void>((r) => extHub.close(() => r()))
  })
  const extPort = (extHub.address() as AddressInfo).port

  const forceExt = await sa(
    ['init', '--admin', 'me', '--port', String(extPort), '--force', '--no-project', '--json'],
    env,
  )
  assert.equal(forceExt.code, 1, forceExt.err)
  const forceExtJson = JSON.parse(forceExt.out)
  assert.equal(forceExtJson.daemon?.external, true)
  assert.equal(forceExtJson.daemon?.pid, 999999)
  assert.equal(forceExtJson.restartRequired, true)
  assert.doesNotThrow(() => process.kill(managedPid, 0))

  // 2. Target port occupied by another non-SuperAgent service: managed Hub must still remain alive.
  const otherSvc = createServer((_req, res) => {
    res.writeHead(200, { 'content-type': 'text/plain' }).end('not superagent')
  })
  await new Promise<void>((r) => otherSvc.listen(0, '127.0.0.1', r))
  t.after(async () => {
    otherSvc.closeAllConnections()
    await new Promise<void>((r) => otherSvc.close(() => r()))
  })
  const otherPort = (otherSvc.address() as AddressInfo).port

  const forceOther = await sa(
    ['init', '--admin', 'me', '--port', String(otherPort), '--force', '--no-project', '--json'],
    env,
  )
  assert.equal(forceOther.code, 1, forceOther.err)
  const forceOtherJson = JSON.parse(forceOther.out)
  assert.equal(forceOtherJson.daemon, null)
  assert.match(forceOtherJson.daemonError, /already in use/i)
  assert.equal(forceOtherJson.restartRequired, true)
  assert.doesNotThrow(() => process.kill(managedPid, 0))
})

test('degraded init with no agent CLIs or provider keys uses plain language, omits ask, and reports readiness in --json', async (t) => {
  const m = machine(t, {})
  const cleanEnv = { ...m.env }
  delete cleanEnv.ANTHROPIC_API_KEY
  delete cleanEnv.OPENAI_API_KEY

  const plain = await sa(['init', '--admin', 'me', '--no-start', '--no-project'], cleanEnv)
  assert.equal(plain.code, 0, plain.err)
  assert.match(plain.out, /no agent CLI found/i)
  assert.match(plain.out, /no AI provider credentials configured/i)
  assert.match(plain.out, /superagent setup/)
  assert.doesNotMatch(plain.out, /superagent ask/)
  assert.doesNotMatch(plain.out, /superagent init --force/)
  assert.doesNotMatch(plain.out, /main_session|no_provider_credentials/)

  const jsonRes = await sa(
    ['init', '--admin', 'me', '--force', '--no-start', '--no-project', '--json'],
    cleanEnv,
  )
  assert.equal(jsonRes.code, 0, jsonRes.err)
  const parsed = JSON.parse(jsonRes.out)
  assert.equal(parsed.ready, false)
  assert.deepEqual(parsed.readiness, {
    ready: false,
    status: 'degraded',
    hasAgents: false,
    hasProviderCredentials: false,
    missing: ['agent_cli', 'provider_credentials'],
  })
  assert.ok(Array.isArray(parsed.remediation) && parsed.remediation.length >= 2)
  assert.ok(parsed.remediation.some((step: string) => /superagent setup/.test(step)))
})

test('ready init with both agent CLI and provider key prints superagent ask and ready status in --json', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  const port = await freePort()
  const readyEnv = { ...m.env, ANTHROPIC_API_KEY: 'sk-ant-ready-check-key' }

  const plain = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--no-start', '--no-project'],
    readyEnv,
  )
  assert.equal(plain.code, 0, plain.err)
  assert.match(plain.out, /superagent ask "write hello\.py"/)
  assert.doesNotMatch(plain.out, /superagent setup/)

  const jsonRes = await sa(
    [
      'init',
      '--admin',
      'me',
      '--port',
      String(port),
      '--force',
      '--no-start',
      '--no-project',
      '--json',
    ],
    readyEnv,
  )
  assert.equal(jsonRes.code, 0, jsonRes.err)
  const parsed = JSON.parse(jsonRes.out)
  assert.equal(parsed.ready, true)
  assert.deepEqual(parsed.readiness, {
    ready: true,
    status: 'ready',
    hasAgents: true,
    hasProviderCredentials: true,
    missing: [],
  })
  assert.deepEqual(parsed.remediation, [])
})

test('superagent setup activates provider credentials from env and refreshes worker CLIs without rotating admin token', async (t) => {
  const m = machine(t, {})
  const port = await freePort()
  const cleanEnv = { ...m.env }
  delete cleanEnv.ANTHROPIC_API_KEY
  delete cleanEnv.OPENAI_API_KEY

  t.after(async () => {
    await sa(['daemon', 'stop', '--dir', m.dir], cleanEnv)
  })

  // 1. Start degraded hub (no agents, no API keys).
  const initRes = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--no-project'],
    cleanEnv,
  )
  assert.equal(initRes.code, 0, initRes.err)
  assert.doesNotMatch(initRes.out, /superagent ask/)
  assert.match(initRes.out, /superagent setup/)

  const hubYamlBefore = parse(readFileSync(join(m.dir, 'hub.yaml'), 'utf8')) as {
    admin: { login: string; token_sha256: string }
  }
  const clientBefore = JSON.parse(readFileSync(m.env.SA_CLIENT_CONFIG!, 'utf8')) as {
    hub: string
    token: string
  }

  // Verify degraded hub log uses plain language and recommends superagent setup instead of init --force.
  const hubLog = readFileSync(join(m.dir, 'hub.log'), 'utf8')
  assert.match(hubLog, /without an active AI provider/i)
  assert.match(hubLog, /superagent setup/)
  assert.doesNotMatch(hubLog, /superagent init --force/)

  // 2. Install a local agent CLI (claude) after init, then run `superagent setup` without API keys.
  const binDir = join(m.root, 'bin')
  writeFileSync(join(binDir, 'claude'), fakeClaude)
  chmodSync(join(binDir, 'claude'), 0o755)

  const agentSetup = await sa(['setup', '--json'], cleanEnv)
  assert.equal(agentSetup.code, 0, agentSetup.err)
  const agentJson = JSON.parse(agentSetup.out)
  assert.equal(agentJson.addedAgents.length, 1)
  assert.equal(agentJson.addedAgents[0].id, 'claude')
  assert.equal(agentJson.ready, false)
  assert.doesNotMatch(agentSetup.out + agentSetup.err, /previous admin token|restartRequired/i)

  const workersAfterAgent = parse(readFileSync(join(m.dir, 'workers.yaml'), 'utf8')) as {
    profiles: { id: string; agent: string }[]
  }
  assert.deepEqual(
    workersAfterAgent.profiles.map((p) => p.id),
    ['claude'],
  )

  // Admin token hash in hub.yaml and client.json token must be unchanged.
  const hubYamlAfterAgent = parse(readFileSync(join(m.dir, 'hub.yaml'), 'utf8')) as {
    admin: { login: string; token_sha256: string }
  }
  assert.equal(hubYamlAfterAgent.admin.token_sha256, hubYamlBefore.admin.token_sha256)
  assert.equal(JSON.parse(readFileSync(m.env.SA_CLIENT_CONFIG!, 'utf8')).token, clientBefore.token)

  // 3. Export ANTHROPIC_API_KEY and run `superagent setup` to activate the running Hub non-destructively.
  const secretKey = 'sk-ant-setup-secret-never-echo-9999'
  const credSetup = await sa(['setup'], { ...cleanEnv, ANTHROPIC_API_KEY: secretKey })
  assert.equal(credSetup.code, 0, credSetup.err)
  assert.match(credSetup.out, /activated anthropic\/claude-sonnet-4-5/)
  assert.match(credSetup.out, /superagent ask/)
  assert.doesNotMatch(credSetup.out + credSetup.err, new RegExp(secretKey))

  const hubYamlAfterCred = parse(readFileSync(join(m.dir, 'hub.yaml'), 'utf8')) as {
    admin: { login: string; token_sha256: string }
    main_session?: { model?: string }
  }
  assert.equal(hubYamlAfterCred.admin.token_sha256, hubYamlBefore.admin.token_sha256)
  assert.equal(hubYamlAfterCred.main_session?.model, 'anthropic/claude-sonnet-4-5')
  assert.doesNotMatch(readFileSync(join(m.dir, 'hub.yaml'), 'utf8'), new RegExp(secretKey))

  // Original admin token still authenticates cleanly and /api/v1/health is active.
  const whoami = await sa(['whoami'], cleanEnv)
  assert.equal(whoami.code, 0, whoami.err)
  assert.match(whoami.out, /^me \(admin\)/)

  const healthRes = await fetch(`http://127.0.0.1:${port}/api/v1/health`)
  assert.equal(healthRes.status, 200)
  const health = (await healthRes.json()) as {
    mainSessionStatus?: string
    degradedReasons?: string[]
  }
  assert.equal(health.mainSessionStatus, 'active')
  assert.deepEqual(health.degradedReasons, [])
})

test('superagent setup supports hidden TTY key entry without echoing the secret and handles Ctrl+C', async (t) => {
  const m = machine(t, { claude: fakeClaude })
  const port = await freePort()
  const cleanEnv = { ...m.env }
  delete cleanEnv.ANTHROPIC_API_KEY
  delete cleanEnv.OPENAI_API_KEY

  const initRes = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--no-start', '--no-project'],
    cleanEnv,
  )
  assert.equal(initRes.code, 0, initRes.err)

  const clientCfg = JSON.parse(readFileSync(m.env.SA_CLIENT_CONFIG!, 'utf8')) as {
    hub: string
    token: string
  }
  const cfg = loadHubConfig(join(m.dir, 'hub.yaml'), cleanEnv)
  const prevHome = process.env.HOME
  process.env.HOME = m.env.HOME
  t.after(() => {
    if (prevHome === undefined) delete process.env.HOME
    else process.env.HOME = prevHome
  })

  const served = await serve(cfg, () => {})
  t.after(() => served.close())

  const api = new Client({ hub: `http://127.0.0.1:${port}`, token: clientCfg.token })

  const makeMockTty = (): HiddenInputStream & EventEmitter & { ready: Promise<void> } => {
    const ee = new EventEmitter()
    const ready = new Promise<void>((resolve) => {
      const onNewListener = (event: string | symbol) => {
        if (event === 'data') {
          ee.off('newListener', onNewListener)
          queueMicrotask(resolve)
        }
      }
      ee.on('newListener', onNewListener)
    })
    return Object.assign(ee, {
      ready,
      isTTY: true,
      isRaw: false,
      setRawMode(mode: boolean) {
        this.isRaw = mode
      },
      resume() {},
      pause() {},
    }) as HiddenInputStream & EventEmitter & { ready: Promise<void> }
  }

  // 1. Ctrl+C during hidden prompt cancels cleanly with exit code 130.
  const cancelTty = makeMockTty()
  let cancelOut = ''
  const cancelPromise = setup(
    api,
    parseCliArgs(['setup', '--skip-agents', '--provider', 'anthropic']).values,
    [],
    {
      stdin: cancelTty,
      stderr: { write: (chunk) => (cancelOut += chunk) },
      env: {},
    },
  )
  await Promise.race([cancelTty.ready, cancelPromise])
  cancelTty.emit('data', '\u0003')
  assert.equal(await cancelPromise, 130)
  assert.match(cancelOut, /Anthropic API key: /)

  // 2. Hidden TTY entry activates the Hub without echoing the secret key.
  const tty = makeMockTty()
  const secretKey = 'sk-ant-tty-hidden-secret-4242'
  let stderrOut = ''
  const runPromise = setup(
    api,
    parseCliArgs(['setup', '--skip-agents', '--provider', 'anthropic']).values,
    [],
    {
      stdin: tty,
      stderr: { write: (chunk) => (stderrOut += chunk) },
      env: {},
    },
  )
  await Promise.race([tty.ready, runPromise])
  tty.emit('data', `${secretKey}\r`)
  assert.equal(await runPromise, 0)
  assert.match(stderrOut, /Anthropic API key: /)
  assert.equal(stderrOut.includes(secretKey), false)

  const healthRes = await fetch(`http://127.0.0.1:${port}/api/v1/health`)
  const health = (await healthRes.json()) as { mainSessionStatus?: string }
  assert.equal(health.mainSessionStatus, 'active')
})

function makeMockClient(
  hub: string,
  handler: (path: string, body?: unknown) => Promise<unknown> | unknown,
): { api: Client; calls: Array<{ path: string; body?: unknown }> } {
  const calls: Array<{ path: string; body?: unknown }> = []
  const api = {
    c: { hub, token: 'test-token' },
    async call<T>(path: string, body?: unknown): Promise<T> {
      calls.push({ path, body })
      return (await handler(path, body)) as T
    },
  } as unknown as Client
  return { api, calls }
}

test('CLI option parser handles dash-prefixed --api-key, secret values matching flag names, and -- stop marker', () => {
  // Standing rule: secret values starting with '-' must parse as the flag value.
  const dashKey = parseCliArgs([
    'setup',
    '--provider',
    'anthropic',
    '--api-key',
    '-starts-with-dash',
  ])
  assert.equal(dashKey.cmd, 'setup')
  assert.equal(dashKey.values.provider, 'anthropic')
  assert.equal(dashKey.values['api-key'], '-starts-with-dash')

  // A secret value literally equal to '--token' must not swallow '--api-key' or subsequent flags.
  const flagLikeApiKey = parseCliArgs(['setup', '--api-key', '--token', '--provider', 'openai'])
  assert.equal(flagLikeApiKey.values['api-key'], '--token')
  assert.equal(flagLikeApiKey.values.token, undefined)
  assert.equal(flagLikeApiKey.values.provider, 'openai')

  // Symmetric case: '--token' whose value is literally '--api-key'.
  const flagLikeToken = parseCliArgs(['setup', '--token', '--api-key', '--provider', 'openai'])
  assert.equal(flagLikeToken.values.token, '--api-key')
  assert.equal(flagLikeToken.values['api-key'], undefined)
  assert.equal(flagLikeToken.values.provider, 'openai')

  // End-of-options marker '--' stops secret-flag normalization so positionals remain intact.
  const afterDoubleDash = parseCliArgs(['ask', '--', '--token', 'foo', '--api-key', 'bar'])
  assert.equal(afterDoubleDash.cmd, 'ask')
  assert.equal(afterDoubleDash.values.token, undefined)
  assert.equal(afterDoubleDash.values['api-key'], undefined)
  assert.deepEqual(afterDoubleDash.positionals, ['ask', '--token', 'foo', '--api-key', 'bar'])
})

test('superagent setup handles --api-key -starts-with-dash, --api-key-stdin, --agents-only, --skip-agents, and flag conflicts', async () => {
  const defaultHandler = (path: string, body?: unknown) => {
    if (path === 'profiles') return { profiles: [] }
    if (path === 'profiles/save') {
      const b = body as { profiles: unknown[] }
      return { profiles: b.profiles }
    }
    if (path === 'main-session') return { model: null }
    if (path === 'main-session/activate') {
      const b = body as { provider: string; modelId: string; thinkingLevel?: string }
      return {
        model: {
          provider: b.provider,
          modelId: b.modelId,
          ...(b.thinkingLevel ? { thinkingLevel: b.thinkingLevel } : {}),
        },
        mainSessionStatus: 'active',
        degradedReasons: [],
      }
    }
    throw new Error(`unexpected call: ${path}`)
  }

  // 1. Flag conflicts (including empty string --api-key "" via !== undefined).
  const { api: conflictApi } = makeMockClient('http://127.0.0.1:8787', defaultHandler)
  await assert.rejects(
    () => setup(conflictApi, parseCliArgs(['setup', '--agents-only', '--skip-agents']).values),
    UsageError,
  )
  await assert.rejects(
    () =>
      setup(
        conflictApi,
        parseCliArgs(['setup', '--api-key', 'sk-ant-1', '--api-key-stdin']).values,
      ),
    UsageError,
  )
  await assert.rejects(
    () => setup(conflictApi, parseCliArgs(['setup', '--api-key', '', '--api-key-stdin']).values),
    UsageError,
  )
  await assert.rejects(
    () =>
      setup(
        conflictApi,
        parseCliArgs(['setup', '--agents-only', '--provider', 'anthropic']).values,
      ),
    UsageError,
  )
  await assert.rejects(
    () => setup(conflictApi, parseCliArgs(['setup', '--agents-only', '--api-key', '']).values),
    UsageError,
  )
  await assert.rejects(
    () =>
      setup(
        conflictApi,
        parseCliArgs(['setup', '--skip-agents', '--provider', 'anthropic', '--api-key', '']).values,
      ),
    UsageError,
  )
  await assert.rejects(
    () =>
      setup(
        conflictApi,
        parseCliArgs([
          'setup',
          '--skip-agents',
          '--provider',
          'anthropic',
          '--model',
          'openai/gpt-5',
        ]).values,
      ),
    UsageError,
  )

  // 2. --api-key -starts-with-dash with --skip-agents skips local probing and sends exact key.
  let probeCalled = false
  const { api: dashApi, calls: dashCalls } = makeMockClient('http://127.0.0.1:8787', defaultHandler)
  const dashCode = await setup(
    dashApi,
    parseCliArgs([
      'setup',
      '--skip-agents',
      '--provider',
      'anthropic',
      '--api-key',
      '-starts-with-dash',
      '--json',
    ]).values,
    [],
    {
      env: {},
      probeAgents: async () => {
        probeCalled = true
        return { found: [], failedProbes: [] }
      },
    },
  )
  assert.equal(dashCode, 0)
  assert.equal(probeCalled, false)
  const dashActivate = dashCalls.find((c) => c.path === 'main-session/activate')
  assert.deepEqual(dashActivate?.body, {
    provider: 'anthropic',
    modelId: 'claude-sonnet-4-5',
    apiKey: '-starts-with-dash',
  })

  // 3. --api-key-stdin reads key from stdin and rejects empty stdin.
  const { api: stdinApi, calls: stdinCalls } = makeMockClient(
    'http://127.0.0.1:8787',
    defaultHandler,
  )
  await assert.rejects(
    () =>
      setup(
        stdinApi,
        parseCliArgs(['setup', '--skip-agents', '--provider', 'anthropic', '--api-key-stdin'])
          .values,
        [],
        { env: {}, readStdin: () => '   \n' },
      ),
    UsageError,
  )
  const stdinCode = await setup(
    stdinApi,
    parseCliArgs(['setup', '--skip-agents', '--provider', 'anthropic', '--api-key-stdin', '--json'])
      .values,
    [],
    { env: {}, readStdin: () => '-stdin-dash-secret\n' },
  )
  assert.equal(stdinCode, 0)
  const stdinActivate = stdinCalls.find((c) => c.path === 'main-session/activate')
  assert.deepEqual(stdinActivate?.body, {
    provider: 'anthropic',
    modelId: 'claude-sonnet-4-5',
    apiKey: '-stdin-dash-secret',
  })

  // 4. --agents-only saves detected agents and skips main-session/activate even with env key.
  const { api: agentsOnlyApi, calls: agentsOnlyCalls } = makeMockClient(
    'http://127.0.0.1:8787',
    defaultHandler,
  )
  const agentsOnlyCode = await setup(
    agentsOnlyApi,
    parseCliArgs(['setup', '--agents-only', '--json']).values,
    [],
    {
      env: { ANTHROPIC_API_KEY: 'sk-ant-should-not-activate' },
      probeAgents: async () => ({
        found: [
          {
            version: '2.0.0',
            profile: {
              id: 'claude',
              agent: 'claude_code',
              provider: { name: 'anthropic', kind: 'approved_saas' },
              satisfies: ['coder.high'],
              bin: '/usr/local/bin/claude',
            },
          },
        ],
        failedProbes: [],
      }),
    },
  )
  assert.equal(agentsOnlyCode, 0)
  assert.ok(agentsOnlyCalls.some((c) => c.path === 'profiles/save'))
  assert.equal(
    agentsOnlyCalls.some((c) => c.path === 'main-session/activate'),
    false,
  )
})

test('superagent setup rejects empty modelId for custom provider in interactive TTY prompt', async () => {
  const { api, calls } = makeMockClient('http://127.0.0.1:8787', (path) => {
    if (path === 'profiles') return { profiles: [] }
    if (path === 'main-session') return { model: null }
    throw new Error(`unexpected call: ${path}`)
  })
  const prompts = ['my-custom-provider', '   ']
  let idx = 0
  await assert.rejects(
    () =>
      setup(api, parseCliArgs(['setup', '--skip-agents']).values, [], {
        env: { SA_PI_AGENT_DIR: join(tempDir('sa-setup-empty-pi-'), 'pi') },
        stdin: {
          isTTY: true,
          isRaw: false,
          setRawMode() {},
          resume() {},
          pause() {},
          on() {
            return this
          },
          off() {
            return this
          },
        },
        stderr: { write() {} },
        promptLine: async () => prompts[idx++] ?? '',
      }),
    /requires a model ID/,
  )
  assert.equal(
    calls.some((c) => c.path === 'main-session/activate'),
    false,
  )
})

test('superagent setup skips client-local probing on remote Hubs, uses runtimes/probe, and respects SA_PI_AGENT_DIR locally', async () => {
  assert.equal(isLoopbackHubUrl('http://127.0.0.1:8787'), true)
  assert.equal(isLoopbackHubUrl('http://localhost:8787'), true)
  assert.equal(isLoopbackHubUrl('http://[::1]:8787'), true)
  assert.equal(isLoopbackHubUrl('https://hub.example.com:8787'), false)
  assert.equal(isLoopbackHubUrl('http://10.0.0.5:8787'), false)

  // Prepare a local SA_PI_AGENT_DIR with models.json.
  const piDir = tempDir('sa-pi-dir-')
  writeFileSync(
    join(piDir, 'models.json'),
    JSON.stringify({
      providers: {
        ollama: { baseUrl: 'http://127.0.0.1:11434/v1', models: [{ id: 'qwen3-coder' }] },
      },
    }),
  )

  // 1. Remote Hub: never invokes local probeAgents or local SA_PI_AGENT_DIR; uses Hub runtimes/probe.
  let localProbeCalled = false
  const { api: remoteApi, calls: remoteCalls } = makeMockClient(
    'https://hub.example.com:8787',
    (path, body) => {
      if (path === 'profiles') return { profiles: [] }
      if (path === 'runtimes/probe') {
        return {
          runtimes: [
            { agent: 'claude_code', bin: 'claude', available: true, version: '2.1.0' },
            { agent: 'codex', bin: 'codex', available: false, error: 'not found' },
          ],
        }
      }
      if (path === 'profiles/save') {
        return { profiles: (body as { profiles: unknown[] }).profiles }
      }
      if (path === 'main-session') return { model: null }
      throw new Error(`unexpected call: ${path}`)
    },
  )
  const remoteCode = await setup(remoteApi, parseCliArgs(['setup', '--json']).values, [], {
    env: { SA_PI_AGENT_DIR: piDir },
    probeAgents: async () => {
      localProbeCalled = true
      return { found: [], failedProbes: [] }
    },
  })
  assert.equal(remoteCode, 0)
  assert.equal(localProbeCalled, false)
  assert.ok(remoteCalls.some((c) => c.path === 'runtimes/probe'))
  const savedProfiles = remoteCalls.find((c) => c.path === 'profiles/save')?.body as {
    profiles: Array<{ id: string; bin?: string }>
  }
  assert.deepEqual(
    savedProfiles.profiles.map((p) => ({ id: p.id, bin: p.bin })),
    [{ id: 'claude', bin: 'claude' }],
  )
  // Must not have activated local pi models.json on remote Hub.
  assert.equal(
    remoteCalls.some((c) => c.path === 'main-session/activate'),
    false,
  )

  // 2. Remote Hub returning 501 from runtimes/probe degrades gracefully.
  const { api: remote501Api } = makeMockClient('https://hub.example.com:8787', (path) => {
    if (path === 'profiles') return { profiles: [] }
    if (path === 'runtimes/probe') throw new ApiError(501, 'runtime probing is not enabled')
    if (path === 'main-session') return { model: { provider: 'anthropic', modelId: 'claude-4' } }
    throw new Error(`unexpected call: ${path}`)
  })
  const remote501Code = await setup(remote501Api, parseCliArgs(['setup', '--json']).values, [], {
    env: {},
  })
  assert.equal(remote501Code, 0)

  // 3. Local loopback Hub respects deps.env.SA_PI_AGENT_DIR when auto-activating pi default.
  const { api: localPiApi, calls: localPiCalls } = makeMockClient(
    'http://127.0.0.1:8787',
    (path, body) => {
      if (path === 'profiles') return { profiles: [] }
      if (path === 'main-session') return { model: null }
      if (path === 'main-session/activate') {
        const b = body as { provider: string; modelId: string }
        return {
          model: { provider: b.provider, modelId: b.modelId },
          mainSessionStatus: 'active',
          degradedReasons: [],
        }
      }
      throw new Error(`unexpected call: ${path}`)
    },
  )
  const localPiCode = await setup(
    localPiApi,
    parseCliArgs(['setup', '--skip-agents', '--json']).values,
    [],
    { env: { SA_PI_AGENT_DIR: piDir } },
  )
  assert.equal(localPiCode, 0)
  const piActivate = localPiCalls.find((c) => c.path === 'main-session/activate')
  assert.deepEqual(piActivate?.body, { provider: 'ollama', modelId: 'qwen3-coder' })
})

test('superagent setup does not infer openai from sk- when --base-url or --api is passed, and reuses active model for --thinking-level only', async () => {
  const { api, calls } = makeMockClient('http://127.0.0.1:8787', (path, body) => {
    if (path === 'profiles') return { profiles: [] }
    if (path === 'main-session') {
      return { model: { provider: 'anthropic', modelId: 'claude-sonnet-4-5' } }
    }
    if (path === 'main-session/activate') {
      const b = body as { provider: string; modelId: string; thinkingLevel?: string }
      return {
        model: {
          provider: b.provider,
          modelId: b.modelId,
          ...(b.thinkingLevel ? { thinkingLevel: b.thinkingLevel } : {}),
        },
        mainSessionStatus: 'active',
        degradedReasons: [],
      }
    }
    throw new Error(`unexpected call: ${path}`)
  })

  // 1. --base-url + sk-... without --provider must NOT infer openai.
  await assert.rejects(
    () =>
      setup(
        api,
        parseCliArgs([
          'setup',
          '--skip-agents',
          '--base-url',
          'https://proxy.example.com/v1',
          '--api-key',
          'sk-custom-proxy-key',
          '--model',
          'custom-model',
        ]).values,
        [],
        { env: {} },
      ),
    UsageError,
  )

  // 2. --api + sk-... without --provider must NOT infer openai.
  await assert.rejects(
    () =>
      setup(
        api,
        parseCliArgs([
          'setup',
          '--skip-agents',
          '--api',
          'openai-completions',
          '--api-key',
          'sk-custom-proxy-key',
          '--model',
          'custom-model',
        ]).values,
        [],
        { env: {} },
      ),
    UsageError,
  )

  // 3. --thinking-level alone reuses the currently active model without prompting.
  const code = await setup(
    api,
    parseCliArgs(['setup', '--skip-agents', '--thinking-level', 'high', '--json']).values,
    [],
    { env: {} },
  )
  assert.equal(code, 0)
  const activate = calls.find((c) => c.path === 'main-session/activate')
  assert.deepEqual(activate?.body, {
    provider: 'anthropic',
    modelId: 'claude-sonnet-4-5',
    thinkingLevel: 'high',
  })
})

test('init surfaces authenticated, unauthenticated, and unknown CLI probes, warns with login steps while writing workers.yaml, and never leaks secrets', async (t) => {
  const authedClaude = `#!/usr/bin/env node
if (process.argv.includes('--version')) { console.log('2.4.0 (Claude Code)'); process.exit(0) }
if (process.argv[2] === 'auth' && process.argv[3] === 'status') {
  console.log(JSON.stringify({ loggedIn: true, authMethod: 'claude.ai' }))
  process.exit(0)
}
process.exit(0)
`
  const unauthedCodex = `#!/usr/bin/env node
if (process.argv.includes('--version')) { console.log('codex-cli 0.170.0'); process.exit(0) }
if (process.argv[2] === 'login' && process.argv[3] === 'status') {
  console.error('Not logged in')
  process.exit(1)
}
process.exit(1)
`
  // 1. Mixed authenticated + unauthenticated CLIs (OAuth-only, no API keys)
  const m1 = machine(t, { claude: authedClaude, codex: unauthedCodex })
  const env1 = { ...m1.env }
  delete env1.ANTHROPIC_API_KEY
  delete env1.OPENAI_API_KEY

  const plain = await sa(['init', '--admin', 'me', '--no-start', '--no-project'], env1)
  assert.equal(plain.code, 0, plain.err)
  assert.match(plain.out, /claude_code 2\.4\.0 \[authenticated\]/)
  assert.match(plain.out, /codex 0\.170\.0 \[unauthenticated\]/)
  assert.match(plain.out, /warning: codex CLI is not authenticated.*codex login/i)
  assert.match(
    plain.out,
    /OAuth worker CLIs still run tasks, while conversational routing, role sessions, and \/plan need an API key or ~\/\.pi\/agent\/models\.json/i,
  )

  // Both profiles are still written to workers.yaml even when codex is unauthenticated.
  const workers = parse(readFileSync(join(m1.dir, 'workers.yaml'), 'utf8'))
  assert.deepEqual(
    workers.profiles.map((p: { agent: string }) => p.agent),
    ['claude_code', 'codex'],
  )

  const jsonRes = await sa(
    ['init', '--admin', 'me', '--force', '--no-start', '--no-project', '--json'],
    env1,
  )
  assert.equal(jsonRes.code, 0, jsonRes.err)
  const parsed = JSON.parse(jsonRes.out) as {
    agents: { agent: string; authStatus?: string; authDetail?: string }[]
    remediation: string[]
  }
  const claudeAgent = parsed.agents.find((a) => a.agent === 'claude_code')
  const codexAgent = parsed.agents.find((a) => a.agent === 'codex')
  assert.equal(claudeAgent?.authStatus, 'authenticated')
  assert.match(claudeAgent?.authDetail ?? '', /claude\.ai/)
  assert.equal(codexAgent?.authStatus, 'unauthenticated')
  assert.match(codexAgent?.authDetail ?? '', /codex login/)
  assert.ok(parsed.remediation.some((r) => /codex login/.test(r)))

  // 2. Unauthenticated Claude CLI warns with `claude auth login` and still writes workers.yaml.
  const unauthedClaude = `#!/usr/bin/env node
if (process.argv.includes('--version')) { console.log('2.4.0 (Claude Code)'); process.exit(0) }
if (process.argv[2] === 'auth' && process.argv[3] === 'status') {
  console.log(JSON.stringify({ loggedIn: false }))
  process.exit(1)
}
process.exit(1)
`
  const m2 = machine(t, { claude: unauthedClaude })
  const env2 = { ...m2.env }
  delete env2.ANTHROPIC_API_KEY
  delete env2.OPENAI_API_KEY
  const res2 = await sa(['init', '--admin', 'me', '--no-start', '--no-project'], env2)
  assert.equal(res2.code, 0, res2.err)
  assert.match(res2.out, /claude_code 2\.4\.0 \[unauthenticated\]/)
  assert.match(res2.out, /warning: claude_code CLI is not authenticated.*claude auth login/i)
  const workers2 = parse(readFileSync(join(m2.dir, 'workers.yaml'), 'utf8'))
  assert.deepEqual(
    workers2.profiles.map((p: { agent: string }) => p.agent),
    ['claude_code'],
  )

  // 3. Minimal fake CLIs that don't support auth subcommands resolve to `unknown` without failing.
  const m3 = machine(t, { claude: fakeClaude, codex: fakeCodex })
  const env3 = { ...m3.env }
  delete env3.ANTHROPIC_API_KEY
  delete env3.OPENAI_API_KEY
  const res3 = await sa(['init', '--admin', 'me', '--no-start', '--no-project', '--json'], env3)
  assert.equal(res3.code, 0, res3.err)
  const parsed3 = JSON.parse(res3.out) as {
    agents: { agent: string; authStatus?: string }[]
  }
  assert.equal(parsed3.agents.find((a) => a.agent === 'claude_code')?.authStatus, 'unknown')
  assert.equal(parsed3.agents.find((a) => a.agent === 'codex')?.authStatus, 'unknown')

  // 4. API key env var authenticates CLI without exposing raw secret values in output.
  const secretKey = 'sk-ant-super-secret-value-99999'
  const res4 = await sa(
    ['init', '--admin', 'me', '--force', '--no-start', '--no-project', '--json'],
    {
      ...env2,
      ANTHROPIC_API_KEY: secretKey,
    },
  )
  assert.equal(res4.code, 0, res4.err)
  assert.doesNotMatch(res4.out, /sk-ant-super-secret-value-99999/)
  const parsed4 = JSON.parse(res4.out) as {
    agents: { agent: string; authStatus?: string; authDetail?: string }[]
  }
  assert.equal(parsed4.agents[0].authStatus, 'authenticated')
  assert.equal(parsed4.agents[0].authDetail, 'ANTHROPIC_API_KEY set')
})
