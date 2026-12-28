import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { parse } from 'yaml'
import { loadHubConfig, saveAutoArchiveDays, saveMainSessionModel } from '../../src/config/hub.ts'
import {
  loadProjects,
  loadProjectsWithMeta,
  loadRoles,
  loadSettings,
  saveProjects,
  saveRoles,
} from '../../src/config/hub-files.ts'
import { tempDbPath } from '../support/fakes.ts'

const hubYaml = (body: string) => {
  const path = join(dirname(tempDbPath()), 'hub.yaml')
  writeFileSync(path, `admin: { login: me }\n${body}`)
  return path
}

test('a hub.yaml from the remote-Node era is refused, not silently run locally', () => {
  assert.throws(
    () => loadHubConfig(hubYaml('mode: remote\n'), {}),
    /hub\.yaml: mode was removed in v0\.6/,
  )
  assert.throws(
    () => loadHubConfig(hubYaml('mode: local\nbootstrap_node: { id: N-1 }\n'), {}),
    /mode was removed[\s\S]*bootstrap_node was removed/,
  )
  assert.throws(
    () => loadHubConfig(hubYaml('skills: skills.yaml\n'), {}),
    /hub\.yaml: skills is not supported on a single node yet/,
  )
  assert.throws(
    () => loadHubConfig(hubYaml('timing: { lease_ms: 1000 }\n'), {}),
    /unknown timing\.lease_ms/,
  )
  assert.throws(() => loadHubConfig(hubYaml(''), { SA_EXECUTOR: 'remote' }), /SA_EXECUTOR=remote/)
  assert.throws(() => loadHubConfig(hubYaml(''), { SA_SKILLS: 'skills.yaml' }), /SA_SKILLS/)
  assert.equal(
    loadHubConfig(hubYaml('runner_config: workers.yaml\n'), {}).runnerConfig?.endsWith(
      'workers.yaml',
    ),
    true,
  )
})

const yamlFile = (name: string, body: string) => {
  const path = join(dirname(tempDbPath()), name)
  writeFileSync(path, body)
  return path
}

test('loads roles.example.yaml and validates role definitions and hub.yaml roles path', () => {
  assert.equal(
    loadHubConfig(hubYaml('roles: roles.yaml\n'), {}).roles?.endsWith('roles.yaml'),
    true,
  )

  const roles = loadRoles(resolve(import.meta.dirname, '../../config/examples/roles.example.yaml'))
  assert.deepEqual(
    roles.map((r) => r.name),
    ['coder', 'reviewer', 'researcher'],
  )
  assert.deepEqual(
    roles.map((r) => r.collaboration),
    ['review', 'solo', 'solo'],
  )

  const soloEmpty = loadRoles(
    yamlFile(
      'solo-empty-workers.yaml',
      'roles:\n  - name: a\n    prompt: hi\n    model: { provider: { name: anthropic, kind: approved_saas }, modelId: x }\n    workers: []\n    collaboration: solo\n  - name: b\n    prompt: hi2\n    model: anthropic/claude-sonnet-4-6\n    collaboration: solo\n',
    ),
  )
  assert.deepEqual(
    soloEmpty.map((r) => r.workers),
    [[], []],
  )

  assert.throws(
    () =>
      loadRoles(
        yamlFile(
          'delegate-empty-workers.yaml',
          'roles:\n  - name: a\n    prompt: hi\n    model: { provider: { name: anthropic, kind: approved_saas }, modelId: x }\n    workers: []\n    collaboration: delegate\n',
        ),
      ),
    /workers/,
  )
  assert.throws(
    () =>
      loadRoles(
        yamlFile(
          'review-missing-workers.yaml',
          'roles:\n  - name: a\n    prompt: hi\n    model: { provider: { name: anthropic, kind: approved_saas }, modelId: x }\n    collaboration: review\n',
        ),
      ),
    /workers/,
  )
  assert.throws(
    () =>
      loadRoles(
        yamlFile(
          'bad-collab.yaml',
          'roles:\n  - name: a\n    prompt: hi\n    model: { provider: { name: anthropic, kind: approved_saas }, modelId: x }\n    workers: [w1]\n    collaboration: invalid\n',
        ),
      ),
    /collaboration/,
  )
  assert.throws(
    () =>
      loadRoles(
        yamlFile(
          'missing-model.yaml',
          'roles:\n  - name: a\n    prompt: hi\n    workers: [w1]\n    collaboration: solo\n',
        ),
      ),
    /model/,
  )

  const settings = loadSettings(
    yamlFile(
      'caps.yaml',
      'default_role: coder\nreview: { role: reviewer, capability: reviewer.readonly, max_rounds: 2 }\n',
    ),
  )
  assert.equal(settings.defaultRole, 'coder')
  assert.deepEqual(settings.review, {
    role: 'reviewer',
    capability: 'reviewer.readonly',
    maxRounds: 2,
  })
})

test('saveRoles persists roles in YAML format and round-trips through loadRoles', () => {
  const path = join(dirname(tempDbPath()), 'nested/roles.yaml')
  const sample = [
    {
      name: 'coder',
      avatar: '🧑‍💻',
      prompt: 'Build cleanly.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['claude-opus'],
      collaboration: 'review' as const,
      maxRework: 4,
    },
    {
      name: 'reviewer',
      prompt: 'Review cleanly.',
      model: { provider: { name: 'openai', kind: 'approved_saas' }, modelId: 'gpt-5.5' },
      workers: ['codex-review'],
      collaboration: 'solo' as const,
    },
  ]
  saveRoles(path, sample)
  const loaded = loadRoles(path)
  assert.equal(loaded.length, sample.length)
  for (const r of loaded) assert.match(r.id ?? '', /^role_[a-f0-9]{8}$/)
  assert.deepEqual(
    loaded.map(({ id: _id, ...rest }) => rest),
    sample,
  )
  saveRoles(path, [])
  assert.deepEqual(loadRoles(path), [])
})

test('hub.yaml projects path and saveProjects/loadProjects round-trip and validate', () => {
  assert.equal(
    loadHubConfig(hubYaml('projects: projects.yaml\n'), {}).projects?.endsWith('projects.yaml'),
    true,
  )
  assert.equal(
    loadHubConfig(hubYaml(''), { SA_PROJECTS: 'custom-projects.yaml' }).projects?.endsWith(
      'custom-projects.yaml',
    ),
    true,
  )

  const path = join(dirname(tempDbPath()), 'nested/projects.yaml')
  const sample = [
    {
      name: 'superagent',
      kind: 'local' as const,
      path: '~/Documents/projects/superagent',
      ownerRole: 'coder',
      description: 'Hub & GUI',
    },
    {
      name: 'docs',
      kind: 'git' as const,
      gitUrl: 'https://github.com/acme/docs.git',
      branch: 'main',
      ownerRole: 'researcher',
    },
  ]
  saveProjects(path, sample)
  const loaded = loadProjects(path)
  assert.match(loaded[0].id ?? '', /^prj_[0-9a-f]{12}$/)
  assert.match(loaded[1].id ?? '', /^prj_[0-9a-f]{12}$/)
  assert.deepEqual(
    loaded.map(({ id: _id, ...rest }) => rest),
    sample,
  )
  saveProjects(path, [])
  assert.deepEqual(loadProjects(path), [])

  assert.throws(
    () =>
      loadProjects(
        yamlFile(
          'bad-projects.yaml',
          'projects:\n  - name: bad\n    kind: git\n    git_url: --upload-pack=x\n',
        ),
      ),
    /must not start with -/,
  )
})

test('Phase 3 hub-config & shared parseRules harden validation, paths, shorthand models, and SA_RULES', async () => {
  const { loadRules } = await import('../../src/config/hub-files.ts')
  const { parseRules } = await import('../../src/protocol/rules.ts')

  // Unknown hub.yaml key suggests typo fix.
  assert.throws(
    () => loadHubConfig(hubYaml('roles_config: roles.yaml\n'), {}),
    /unknown key\(s\): roles_config \(did you mean 'roles'\?\)/,
  )

  // Partial GitHub config is rejected instead of silently disabled.
  assert.throws(
    () => loadHubConfig(hubYaml('github: { token: ghp_test }\n'), {}),
    /github config is incomplete/,
  )

  // Missing explicit SA_HUB_CONFIG throws instead of silently falling back.
  assert.throws(
    () =>
      loadHubConfig('/tmp/does-not-exist-hub-12345.yaml', {
        SA_HUB_CONFIG: '/tmp/does-not-exist-hub-12345.yaml',
        SA_ADMIN: 'alice',
      }),
    /not found/,
  )

  // Env relative paths resolve against cwd; SA_RULES is supported; matching SA_ADMIN keeps token_sha256.
  const cfg = loadHubConfig(
    yamlFile('admin-hub.yaml', 'admin: { login: alice, token_sha256: abc123 }\n'),
    {
      SA_ADMIN: 'alice',
      SA_RULES: './my-rules.yaml',
    },
  )
  assert.equal(cfg.rules, resolve('./my-rules.yaml'))
  assert.equal(cfg.admin.tokenSha256, 'abc123')

  // roles.yaml supports "provider/modelId" shorthand.
  const shorthandRoles = loadRoles(
    yamlFile(
      'short-roles.yaml',
      'roles:\n  - name: coder\n    prompt: Code.\n    model: anthropic/claude-sonnet-4-6\n    workers: [claude]\n    collaboration: solo\n',
    ),
  )
  assert.deepEqual(shorthandRoles[0].model, {
    provider: { name: 'anthropic', kind: 'approved_saas' },
    modelId: 'claude-sonnet-4-6',
  })

  // Shared parseRules preserves all fields for both loadRules and replay --policy.
  const ruleFile = yamlFile(
    'full-rules.yaml',
    '- id: r1\n  instruction: Do work\n  match: { source: cron }\n  mode: auto\n  role: coder\n  capability: coder.high\n  tell: needed\n  ticket: long_lived\n  portable: false\n',
  )
  const serverRules = loadRules(ruleFile, 'alice')
  const parsed = parseRules(
    [
      {
        id: 'r1',
        instruction: 'Do work',
        match: { source: 'cron' },
        mode: 'auto',
        role: 'coder',
        capability: 'coder.high',
        tell: 'needed',
        ticket: 'long_lived',
        portable: false,
      },
    ],
    'policy.yaml',
    'alice',
  )
  assert.deepEqual(serverRules, parsed)
  assert.throws(() => parseRules('not-an-array', 'bad.yaml', 'alice'), /rules must be a list/)
})

test('loadHubConfig records configPath and saveMainSessionModel updates main_session.model preserving other keys', () => {
  const path = hubYaml(
    [
      'port: 9001',
      'runner_config: workers.yaml',
      'main_session:',
      '  model: local-gateway/claude-sonnet-5-5',
      '  thinking_level: medium',
      '  dir: /tmp/custom-session',
    ].join('\n') + '\n',
  )
  const cfg = loadHubConfig(path, {})
  assert.equal(cfg.configPath, resolve(path))
  assert.equal(cfg.mainSession?.model, 'local-gateway/claude-sonnet-5-5')
  assert.equal(cfg.mainSession?.thinkingLevel, 'medium')

  saveMainSessionModel(path, {
    provider: 'local-gateway',
    modelId: 'gemini-3-pro',
    thinkingLevel: 'high',
  })

  const raw = parse(readFileSync(path, 'utf8')) as Record<string, any>
  assert.equal(raw.port, 9001)
  assert.equal(raw.runner_config, 'workers.yaml')
  assert.equal(raw.admin?.login, 'me')
  assert.deepEqual(raw.main_session, {
    model: 'local-gateway/gemini-3-pro',
    thinking_level: 'high',
    dir: '/tmp/custom-session',
  })
  assert.equal(loadHubConfig(path, {}).mainSession?.model, 'local-gateway/gemini-3-pro')
  assert.equal(loadHubConfig(path, {}).mainSession?.thinkingLevel, 'high')

  // Clearing thinkingLevel removes thinking_level from hub.yaml.
  saveMainSessionModel(path, { provider: 'local-gateway', modelId: 'gemini-3-pro' })
  assert.equal(
    (parse(readFileSync(path, 'utf8')) as Record<string, any>).main_session.thinking_level,
    undefined,
  )
  assert.equal(loadHubConfig(path, {}).mainSession?.thinkingLevel, undefined)

  // Invalid thinking_level throws on load.
  const badPath = hubYaml(
    'main_session:\n  model: local-gateway/claude-sonnet-5-5\n  thinking_level: extreme\n',
  )
  assert.throws(() => loadHubConfig(badPath, {}), /thinking_level must be one of/)

  // E6: timing.auto_archive_days round-trip and validation (0 disables, negative throws).
  saveAutoArchiveDays(path, 14)
  assert.equal(loadHubConfig(path, {}).timing?.autoArchiveAfterMs, 14 * 24 * 60 * 60_000)
  saveAutoArchiveDays(path, 0)
  assert.equal(loadHubConfig(path, {}).timing?.autoArchiveAfterMs, 0)
  const negArchive = hubYaml('timing:\n  auto_archive_days: -1\n')
  assert.throws(() => loadHubConfig(negArchive, {}), /auto_archive_days must be a non-negative/)

  // Phase 2: timing.relay_batch_window_ms accepts 0 and positive ms, rejects negative.
  assert.equal(
    loadHubConfig(hubYaml('timing:\n  relay_batch_window_ms: 6000\n'), {}).timing
      ?.relayBatchWindowMs,
    6000,
  )
  assert.equal(
    loadHubConfig(hubYaml('timing:\n  relay_batch_window_ms: 0\n'), {}).timing?.relayBatchWindowMs,
    0,
  )
  assert.throws(
    () => loadHubConfig(hubYaml('timing:\n  relay_batch_window_ms: -5\n'), {}),
    /relay_batch_window_ms must be a non-negative/,
  )
  assert.equal(
    loadHubConfig(hubYaml('timing:\n  relay_max_defer_ms: 15000\n'), {}).timing?.relayMaxDeferMs,
    15000,
  )
  assert.equal(
    loadHubConfig(hubYaml('timing:\n  relay_max_defer_ms: 0\n'), {}).timing?.relayMaxDeferMs,
    0,
  )
  assert.throws(
    () => loadHubConfig(hubYaml('timing:\n  relay_max_defer_ms: -1\n'), {}),
    /relay_max_defer_ms must be a non-negative/,
  )
})

test('loadProjectsWithMeta auto-migrates legacy projects.yaml without id and saveProjects persists stable ids', () => {
  const path = yamlFile(
    'legacy-projects.yaml',
    [
      'projects:',
      '  - name: app',
      '    kind: local',
      '    path: /tmp/app',
      '  - id: prj_existing1234',
      '    name: docs',
      '    kind: local',
      '    path: /tmp/docs',
    ].join('\n') + '\n',
  )
  const first = loadProjectsWithMeta(path)
  assert.equal(first.migrated, true)
  assert.match(first.projects[0].id ?? '', /^prj_[0-9a-f]{12}$/)
  assert.equal(first.projects[1].id, 'prj_existing1234')

  saveProjects(path, first.projects)
  const second = loadProjectsWithMeta(path)
  assert.equal(second.migrated, false)
  assert.equal(second.projects[0].id, first.projects[0].id)
  assert.equal(second.projects[1].id, 'prj_existing1234')
})

test('hub.yaml hooks path and SA_HOOKS env override are loaded cleanly', () => {
  assert.equal(
    loadHubConfig(hubYaml('hooks: hooks.yaml\n'), {}).hooks?.endsWith('hooks.yaml'),
    true,
  )
  assert.equal(
    loadHubConfig(hubYaml(''), { SA_HOOKS: './custom-hooks.yaml' }).hooks,
    resolve('./custom-hooks.yaml'),
  )
  assert.throws(
    () => loadHubConfig(hubYaml('hooks_config: hooks.yaml\n'), {}),
    /unknown key\(s\): hooks_config \(did you mean 'hooks'\?\)/,
  )
})
