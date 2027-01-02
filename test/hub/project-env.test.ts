import { test } from 'node:test'
import assert from 'node:assert/strict'
import { chmodSync, readFileSync, statSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { loadProjectsWithMeta, saveProjects } from '../../src/config/hub-files.ts'
import { projectWorkspaceOf, validateProjects } from '../../src/config/projects.ts'
import type { ProjectConfig } from '../../src/config/defaults.ts'
import { PROFILE_ENV_MASK, type ProfileInfo } from '../../src/protocol/assignment.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ClaudeCodeAdapter } from '../../src/adapters/runner/agents/claude-code.ts'
import { CodexAdapter } from '../../src/adapters/runner/agents/codex.ts'
import { PiAdapter } from '../../src/adapters/runner/agents/pi.ts'
import { clientHub } from '../support/client-hub.ts'
import { ScriptedAgent, tempDbPath } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

function makeFakeCli(body: string, name: string): string {
  const dir = tempDir(`sa-fake-${name}-`)
  const bin = join(dir, name)
  writeFileSync(bin, `#!/usr/bin/env node\n${body}\n`, { mode: 0o755 })
  return bin
}

const READY_REPORT = '```superagent-report\n{"status":"ready","summary":"ok"}\n```'

test('validateProjects validates project env keys/values and projectWorkspaceOf copies env', () => {
  const valid = validateProjects([
    {
      name: 'billing-api',
      kind: 'local',
      path: '/tmp/billing-api',
      env: {
        STRIPE_SECRET_KEY: 'sk_test_123',
        STAGING_API_URL: 'https://staging.billing.internal',
      },
    },
    {
      name: 'docs',
      kind: 'git',
      gitUrl: 'https://github.com/acme/docs.git',
      env: {
        DOCS_ENV: 'staging',
      },
    },
  ])

  assert.deepEqual(valid[0].env, {
    STRIPE_SECRET_KEY: 'sk_test_123',
    STAGING_API_URL: 'https://staging.billing.internal',
  })

  const localWs = projectWorkspaceOf(valid[0])
  assert.deepEqual(localWs.env, {
    STRIPE_SECRET_KEY: 'sk_test_123',
    STAGING_API_URL: 'https://staging.billing.internal',
  })
  // Mutating the workspace copy must not mutate ProjectConfig.
  localWs.env!.STRIPE_SECRET_KEY = 'mutated'
  assert.equal(valid[0].env!.STRIPE_SECRET_KEY, 'sk_test_123')

  const gitWs = projectWorkspaceOf(valid[1])
  assert.deepEqual(gitWs.env, { DOCS_ENV: 'staging' })

  assert.throws(
    () =>
      validateProjects([
        { name: 'bad1', kind: 'local', path: '/tmp/a', env: { SA_TICKET: 'override' } },
      ]),
    /reserved prefix SA_/,
  )
  assert.throws(
    () =>
      validateProjects([
        { name: 'bad2', kind: 'local', path: '/tmp/a', env: { LD_PRELOAD: '/tmp/evil.so' } },
      ]),
    /restricted/,
  )
  assert.throws(
    () =>
      validateProjects([
        { name: 'bad3', kind: 'local', path: '/tmp/a', env: { '123INVALID': 'x' } },
      ]),
    /invalid environment variable name/,
  )
  assert.throws(
    () =>
      validateProjects([
        {
          name: 'bad4',
          kind: 'local',
          path: '/tmp/a',
          env: { GOOD_KEY: 123 as unknown as string },
        },
      ]),
    /must be a string/,
  )
})

test('saveProjects persists env with 0o600 permissions and loadProjectsWithMeta round-trips', () => {
  const path = join(dirname(tempDbPath()), 'projects-env.yaml')
  // Create initially with 0o644 and no env.
  saveProjects(path, [{ name: 'plain', kind: 'local', path: '/tmp/plain' }])
  chmodSync(path, 0o644)

  // Saving with env entries must tighten permissions to 0o600.
  saveProjects(path, [
    {
      name: 'billing-api',
      kind: 'local',
      path: '/tmp/billing-api',
      env: {
        STRIPE_SECRET_KEY: 'sk_live_secret',
        FEATURE_FLAG: 'true',
      },
    },
  ])
  if (process.platform !== 'win32') {
    assert.equal(statSync(path).mode & 0o777, 0o600)
  }

  const loaded = loadProjectsWithMeta(path)
  assert.equal(loaded.migrated, false)
  assert.deepEqual(loaded.projects[0].env, {
    STRIPE_SECRET_KEY: 'sk_live_secret',
    FEATURE_FLAG: 'true',
  })
})

test('governance API masks project env, preserves masked values on unrelated edits, and rejects blocked or placeholder new keys', async (t) => {
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  let persisted: ProjectConfig[] = []
  const h = await clientHub(t, {
    overrides: {
      executor: new Runner({
        agents: { 'w-coder': new ScriptedAgent(() => []) },
        profiles,
        workRoot: tempDbPath() + '.work',
      }),
      projects: [],
      onProjectsChanged: (next) => {
        persisted = next
      },
    },
  })

  // 1. Save project with env entries -> API returns masked placeholders, persisted store has real values.
  const created = await h.call('/api/v1/projects/save', {
    project: {
      name: 'billing-api',
      kind: 'local',
      path: '/tmp/billing-api',
      env: {
        STRIPE_SECRET_KEY: 'sk_test_original',
        STAGING_API_URL: 'https://staging.billing.internal',
      },
    },
  })
  assert.equal(created.status, 200)
  assert.deepEqual(created.body.projects[0].env, {
    STRIPE_SECRET_KEY: PROFILE_ENV_MASK,
    STAGING_API_URL: PROFILE_ENV_MASK,
  })
  assert.deepEqual(persisted[0].env, {
    STRIPE_SECRET_KEY: 'sk_test_original',
    STAGING_API_URL: 'https://staging.billing.internal',
  })

  // GET /api/v1/projects also never leaks plaintext.
  const listed = await h.call('/api/v1/projects', {}, h.tokens.bob)
  assert.equal(listed.status, 200)
  assert.deepEqual(listed.body.projects[0].env, {
    STRIPE_SECRET_KEY: PROFILE_ENV_MASK,
    STAGING_API_URL: PROFILE_ENV_MASK,
  })

  // 2. Saving an unrelated field with masked env preserves all saved values.
  const projectId = created.body.projects[0].id as string
  const updatedDesc = await h.call('/api/v1/projects/save', {
    project: {
      id: projectId,
      name: 'billing-api',
      kind: 'local',
      path: '/tmp/billing-api',
      description: 'Updated description',
      env: {
        STRIPE_SECRET_KEY: PROFILE_ENV_MASK,
        STAGING_API_URL: PROFILE_ENV_MASK,
      },
    },
  })
  assert.equal(updatedDesc.status, 200)
  assert.equal(updatedDesc.body.projects[0].description, 'Updated description')
  assert.deepEqual(persisted[0].env, {
    STRIPE_SECRET_KEY: 'sk_test_original',
    STAGING_API_URL: 'https://staging.billing.internal',
  })

  // 3. Rotating one key and deleting another preserves remaining masked keys.
  const rotated = await h.call('/api/v1/projects/save', {
    project: {
      id: projectId,
      name: 'billing-api',
      kind: 'local',
      path: '/tmp/billing-api',
      env: {
        STRIPE_SECRET_KEY: 'sk_test_rotated',
      },
    },
  })
  assert.equal(rotated.status, 200)
  assert.deepEqual(rotated.body.projects[0].env, {
    STRIPE_SECRET_KEY: PROFILE_ENV_MASK,
  })
  assert.deepEqual(persisted[0].env, {
    STRIPE_SECRET_KEY: 'sk_test_rotated',
  })

  // 4. Submitting a new key with the masked placeholder value returns 400.
  const badMask = await h.call('/api/v1/projects/save', {
    project: {
      id: projectId,
      name: 'billing-api',
      kind: 'local',
      path: '/tmp/billing-api',
      env: {
        STRIPE_SECRET_KEY: PROFILE_ENV_MASK,
        BRAND_NEW_SECRET: PROFILE_ENV_MASK,
      },
    },
  })
  assert.equal(badMask.status, 400)
  assert.match(badMask.body.error, /cannot use the masked placeholder/)

  // 5. Submitting a blocked SA_* key returns 400.
  const badSa = await h.call('/api/v1/projects/save', {
    project: {
      id: projectId,
      name: 'billing-api',
      kind: 'local',
      path: '/tmp/billing-api',
      env: {
        SA_TOKEN: 'hijack',
      },
    },
  })
  assert.equal(badSa.status, 400)
  assert.match(badSa.body.error, /reserved prefix SA_/)
})

test('CliAgent.spawnTurn merges project env over profileEnv for Claude Code, Codex, and pi while blocking SA_* and unsafe keys', async () => {
  const workDir = tempDir('sa-cli-proj-env-')

  const profileEnv = {
    SHARED_KEY: 'from-profile',
    PROFILE_ONLY: 'profile-val',
    SA_TICKET: 'hijack-profile',
    LD_PRELOAD: '/tmp/evil-profile.so',
  }
  const projectEnv = {
    SHARED_KEY: 'from-project',
    PROJECT_ONLY: 'project-secret-value',
    SA_TICKET: 'hijack-project',
    SA_CUSTOM: 'hijack-custom',
    NODE_OPTIONS: '--require /tmp/evil.js',
  }

  // Claude Code adapter
  {
    const outFile = join(workDir, 'claude-env.json')
    const bin = makeFakeCli(
      `
const fs = require('fs');
fs.writeFileSync(${JSON.stringify(outFile)}, JSON.stringify({
  SHARED_KEY: process.env.SHARED_KEY,
  PROFILE_ONLY: process.env.PROFILE_ONLY,
  PROJECT_ONLY: process.env.PROJECT_ONLY,
  SA_TICKET: process.env.SA_TICKET,
  SA_CUSTOM: process.env.SA_CUSTOM,
  LD_PRELOAD: process.env.LD_PRELOAD,
  NODE_OPTIONS: process.env.NODE_OPTIONS,
}));
console.log(JSON.stringify({ type: 'result', subtype: 'success', is_error: false, result: ${JSON.stringify(READY_REPORT)} }));
`,
      'claude',
    )
    const archived: Array<{ envNames: string[] }> = []
    const adapter = new ClaudeCodeAdapter({ bin, profileEnv })
    const handle = await adapter.start({
      ticketId: 'T-claude',
      assignmentId: 'A-claude',
      shortName: 't-claude',
      dir: workDir,
      prompt: 'test',
      contextFile: '/dev/null',
      env: projectEnv,
      archive: {
        process(info) {
          archived.push({ envNames: info.envNames })
        },
        stdout() {},
        stderr() {},
        exit() {},
      },
    })
    for await (const _ of adapter.events(handle)) {
      // drain
    }
    const captured = JSON.parse(readFileSync(outFile, 'utf8')) as Record<string, string | undefined>
    assert.equal(captured.SHARED_KEY, 'from-project')
    assert.equal(captured.PROFILE_ONLY, 'profile-val')
    assert.equal(captured.PROJECT_ONLY, 'project-secret-value')
    assert.equal(captured.SA_TICKET, 'T-claude')
    assert.equal(captured.SA_CUSTOM, undefined)
    assert.equal(captured.LD_PRELOAD, undefined)
    assert.equal(captured.NODE_OPTIONS, undefined)
    assert.equal(archived.length, 1)
    assert.ok(archived[0].envNames.includes('PROJECT_ONLY'))
    assert.ok(!JSON.stringify(archived).includes('project-secret-value'))
  }

  // Codex adapter
  {
    const outFile = join(workDir, 'codex-env.json')
    const bin = makeFakeCli(
      `
const fs = require('fs');
fs.writeFileSync(${JSON.stringify(outFile)}, JSON.stringify({
  SHARED_KEY: process.env.SHARED_KEY,
  PROFILE_ONLY: process.env.PROFILE_ONLY,
  PROJECT_ONLY: process.env.PROJECT_ONLY,
  SA_TICKET: process.env.SA_TICKET,
  SA_CUSTOM: process.env.SA_CUSTOM,
  NODE_OPTIONS: process.env.NODE_OPTIONS,
}));
console.log(JSON.stringify({ type: 'item.completed', item: { type: 'agent_message', text: ${JSON.stringify(READY_REPORT)} } }));
`,
      'codex',
    )
    const adapter = new CodexAdapter({ bin, profileEnv })
    const handle = await adapter.start({
      ticketId: 'T-codex',
      assignmentId: 'A-codex',
      shortName: 't-codex',
      dir: workDir,
      prompt: 'test',
      contextFile: '/dev/null',
      env: projectEnv,
    })
    for await (const _ of adapter.events(handle)) {
      // drain
    }
    const captured = JSON.parse(readFileSync(outFile, 'utf8')) as Record<string, string | undefined>
    assert.equal(captured.SHARED_KEY, 'from-project')
    assert.equal(captured.PROFILE_ONLY, 'profile-val')
    assert.equal(captured.PROJECT_ONLY, 'project-secret-value')
    assert.equal(captured.SA_TICKET, 'T-codex')
    assert.equal(captured.SA_CUSTOM, undefined)
    assert.equal(captured.NODE_OPTIONS, undefined)
  }

  // pi adapter
  {
    const outFile = join(workDir, 'pi-env.json')
    const bin = makeFakeCli(
      `
const fs = require('fs');
fs.writeFileSync(${JSON.stringify(outFile)}, JSON.stringify({
  SHARED_KEY: process.env.SHARED_KEY,
  PROFILE_ONLY: process.env.PROFILE_ONLY,
  PROJECT_ONLY: process.env.PROJECT_ONLY,
  SA_TICKET: process.env.SA_TICKET,
  SA_CUSTOM: process.env.SA_CUSTOM,
  NODE_OPTIONS: process.env.NODE_OPTIONS,
}));
console.log(JSON.stringify({ type: 'message_end', message: { role: 'assistant', content: [{ type: 'text', text: ${JSON.stringify(READY_REPORT)} }] } }));
`,
      'pi',
    )
    const adapter = new PiAdapter({ bin, profileEnv })
    const handle = await adapter.start({
      ticketId: 'T-pi',
      assignmentId: 'A-pi',
      shortName: 't-pi',
      dir: workDir,
      prompt: 'test',
      contextFile: '/dev/null',
      env: projectEnv,
    })
    for await (const _ of adapter.events(handle)) {
      // drain
    }
    const captured = JSON.parse(readFileSync(outFile, 'utf8')) as Record<string, string | undefined>
    assert.equal(captured.SHARED_KEY, 'from-project')
    assert.equal(captured.PROFILE_ONLY, 'profile-val')
    assert.equal(captured.PROJECT_ONLY, 'project-secret-value')
    assert.equal(captured.SA_TICKET, 'T-pi')
    assert.equal(captured.SA_CUSTOM, undefined)
    assert.equal(captured.NODE_OPTIONS, undefined)
  }
})

test('Runner.runPrepareScript receives project env overriding profileEnv while blocking SA_* and unsafe keys', async () => {
  const workRoot = tempDir('sa-runner-prep-work-')
  const projDir = tempDir('sa-runner-prep-proj-')
  const outFile = join(workRoot, 'prepare-env.txt')

  // Create a git repo in projDir so worktree creation sets prepared.created = true and triggers prepare script.
  const { execFileSync } = await import('node:child_process')
  execFileSync('git', ['init', projDir])
  writeFileSync(join(projDir, 'README.md'), 'hi\n')
  execFileSync('git', ['-C', projDir, 'add', 'README.md'])
  execFileSync('git', [
    '-C',
    projDir,
    '-c',
    'user.name=test',
    '-c',
    'user.email=test@example.com',
    'commit',
    '-m',
    'init',
  ])

  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const runner = new Runner({
    agents: { 'w-coder': agent },
    profiles: [
      {
        id: 'w-coder',
        agent: 'claude_code',
        provider: { name: 'anthropic', kind: 'approved_saas' },
        satisfies: ['coder.high'],
        env: {
          SHARED_KEY: 'profile-val',
          PROFILE_ONLY: 'p-only',
          SA_TICKET: 'hijack-profile',
        },
      },
    ],
    workRoot,
    prepare: `printf '%s|%s|%s|%s|%s|%s' "$SHARED_KEY" "$PROFILE_ONLY" "$PROJECT_ONLY" "$SA_TICKET" "$SA_CUSTOM" "$LD_PRELOAD" > ${JSON.stringify(outFile)}`,
  })

  runner.attach({
    accepted() {},
    started() {},
    activity() {},
    report() {},
    ended() {},
  })

  runner.launch({
    ticketId: 'T-prep',
    assignmentId: 'A-prep',
    shortName: 't-prep',
    capability: 'coder.high',
    profileId: 'w-coder',
    prompt: 'run',
    context: [],
    workspace: {
      kind: 'local',
      name: 'billing-api',
      path: projDir,
      isolation: 'worktree',
      env: {
        SHARED_KEY: 'project-val',
        PROJECT_ONLY: 'proj-only',
        SA_TICKET: 'hijack-project',
        SA_CUSTOM: 'blocked',
        LD_PRELOAD: '/tmp/evil.so',
      },
    },
  })
  await runner.idle()

  const captured = readFileSync(outFile, 'utf8')
  assert.equal(captured, 'project-val|p-only|proj-only|T-prep||')
  assert.deepEqual(agent.starts[0]?.env, {
    SHARED_KEY: 'project-val',
    PROJECT_ONLY: 'proj-only',
    SA_TICKET: 'hijack-project',
    SA_CUSTOM: 'blocked',
    LD_PRELOAD: '/tmp/evil.so',
  })
})
