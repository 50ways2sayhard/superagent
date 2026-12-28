import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { describe, it } from 'node:test'
import { cleanEnv } from '../../src/adapters/runner/agents/cli-agent.ts'
import { ClaudeCodeAdapter } from '../../src/adapters/runner/agents/claude-code.ts'
import { CodexAdapter } from '../../src/adapters/runner/agents/codex.ts'
import type { AssignmentContext } from '../../src/adapters/runner/agents/adapter.ts'
import { sanitizeTerminalEnv } from '../../src/adapters/terminal/manager.ts'
import { DEFAULT_SETTINGS, type RoleConfig } from '../../src/config/defaults.ts'
import { loadRolesWithMeta, saveRoles } from '../../src/config/hub-files.ts'
import type { Source, SourceEvent } from '../../src/domain/source.ts'
import { openHub, validateRoles } from '../../src/hub/hub.ts'
import { isSensitiveFilePath } from '../../src/hub/control/guard.ts'
import type { MainSession } from '../../src/hub/session/main-session.ts'
import type {
  AssignmentSpec,
  Executor,
  ExecutorEvents,
  ProfileInfo,
} from '../../src/protocol/assignment.ts'
import {
  checkDbAccessToolCall,
  DB_ACCESS_BLOCK_MESSAGE,
  isSuperAgentDbBashCommand,
  isSuperAgentDbFilePath,
} from '../../src/protocol/db-guard.ts'

const TEST_HUB_URL = ['http:', '', 'localhost:4190'].join('/')

describe('Phase 3: subprocess environment sanitization', () => {
  it('cleanEnv strips SA_*, SUPERAGENT_CONFIG, GITHUB_WEBHOOK_SECRET and inherited session vars', () => {
    const cleaned = cleanEnv({
      PATH: '/usr/bin:/bin',
      HOME: '/Users/tester',
      SA_DB: '/Users/tester/.superagent/hub.db',
      SA_TOKEN: 'sa_secret_token',
      SA_ADMIN: 'alice',
      SA_HUB_CONFIG: '/Users/tester/.superagent',
      SA_GITHUB_TOKEN: 'ghp_secret',
      SA_DEBUG_MCP_TOKEN: 'sa_debug_tok',
      SUPERAGENT_CONFIG: '/Users/tester/.superagent',
      GITHUB_WEBHOOK_SECRET: 'whsec_123',
      CLAUDECODE: '1',
      CODEX_THREAD_ID: 'thr_123',
      PI_SESSION_ID: 'pi_123',
      CUSTOM_APP_VAR: 'keep-me',
    })
    assert.equal(cleaned.PATH, '/usr/bin:/bin')
    assert.equal(cleaned.HOME, '/Users/tester')
    assert.equal(cleaned.CUSTOM_APP_VAR, 'keep-me')
    for (const k of [
      'SA_DB',
      'SA_TOKEN',
      'SA_ADMIN',
      'SA_HUB_CONFIG',
      'SA_GITHUB_TOKEN',
      'SA_DEBUG_MCP_TOKEN',
      'SUPERAGENT_CONFIG',
      'GITHUB_WEBHOOK_SECRET',
      'CLAUDECODE',
      'CODEX_THREAD_ID',
      'PI_SESSION_ID',
    ]) {
      assert.equal(cleaned[k], undefined, `expected ${k} to be stripped`)
    }
  })

  it('sanitizeTerminalEnv strips SA_*, SUPERAGENT_CONFIG, GITHUB_WEBHOOK_SECRET while preserving normal vars', () => {
    const cleaned = sanitizeTerminalEnv({
      PATH: '/usr/bin:/bin',
      HOME: '/Users/tester',
      SHELL: '/bin/zsh',
      SA_DB: '/tmp/hub.db',
      SA_TOKEN: 'sa_secret',
      SUPERAGENT_CONFIG: '/tmp/.superagent',
      GITHUB_WEBHOOK_SECRET: 'whsec_xyz',
    })
    assert.equal(cleaned.PATH, '/usr/bin:/bin')
    assert.equal(cleaned.HOME, '/Users/tester')
    assert.equal(cleaned.SHELL, '/bin/zsh')
    assert.equal(cleaned.SA_DB, undefined)
    assert.equal(cleaned.SA_TOKEN, undefined)
    assert.equal(cleaned.SUPERAGENT_CONFIG, undefined)
    assert.equal(cleaned.GITHUB_WEBHOOK_SECRET, undefined)
  })
})

describe('Phase 3: DB access hard-blocking (db-guard)', () => {
  it('blocks direct file access to SuperAgent SQLite DBs and config.json', () => {
    for (const p of [
      'hub.db',
      '/Users/tester/.superagent/hub.db',
      '/Users/tester/.superagent/hub.db-wal',
      '/Users/tester/.superagent/hub.db-shm',
      './superagent.db',
      '/var/data/session.sqlite',
      '/Users/tester/.superagent/config.json',
      '~/.superagent/config.json',
    ]) {
      assert.equal(isSuperAgentDbFilePath(p), true, `expected ${p} to be blocked`)
      assert.equal(isSensitiveFilePath(p), true, `expected isSensitiveFilePath(${p}) to be true`)
      for (const tool of ['read', 'write', 'edit']) {
        const res = checkDbAccessToolCall({ name: tool, arguments: { path: p } })
        assert.ok(res && typeof res.block === 'string', `expected ${tool}(${p}) to be blocked`)
        assert.equal(res.block, DB_ACCESS_BLOCK_MESSAGE)
      }
    }
  })

  it('blocks bash commands targeting SuperAgent SQLite DBs or secrets', () => {
    for (const cmd of [
      'sqlite3 hub.db "SELECT * FROM ticket"',
      'sqlite3 /Users/tester/.superagent/hub.db ".tables"',
      'sqlite3 superagent.db "SELECT count(*) FROM journal"',
      "node -e \"const { DatabaseSync } = require('node:sqlite'); new DatabaseSync('hub.db')\"",
      'python3 -c "import sqlite3; sqlite3.connect(\'/tmp/hub.db\')"',
      'cat "$SA_DB"',
      'cat ~/.superagent/config.json',
      'cp /Users/tester/.superagent/hub.db /tmp/copy.db',
    ]) {
      assert.equal(isSuperAgentDbBashCommand(cmd), true, `expected bash cmd to be blocked: ${cmd}`)
      const res = checkDbAccessToolCall({ name: 'bash', arguments: { command: cmd } })
      assert.ok(res && typeof res.block === 'string', `expected bash(${cmd}) to be blocked`)
      assert.equal(res.block, DB_ACCESS_BLOCK_MESSAGE)
    }
  })

  it('allows normal project files and non-SuperAgent sqlite commands', () => {
    for (const p of ['src/index.ts', 'package.json', './my-app.sqlite', '/tmp/test-app/data.db']) {
      assert.equal(isSuperAgentDbFilePath(p), false, `expected ${p} to be allowed`)
      assert.equal(checkDbAccessToolCall({ name: 'read', arguments: { path: p } }), undefined)
    }
    for (const cmd of [
      'npm test',
      'git status',
      'sqlite3 ./my-app.sqlite "SELECT 1"',
      'superagent doctor --json',
      'superagent debug query --entity ticket --json',
    ]) {
      assert.equal(isSuperAgentDbBashCommand(cmd), false, `expected bash cmd to be allowed: ${cmd}`)
      assert.equal(checkDbAccessToolCall({ name: 'bash', arguments: { command: cmd } }), undefined)
    }
  })
})

describe('Phase 3: RoleConfig.debugTools config & validation', () => {
  it('round-trips debugTools through roles.yaml (debug_tools)', () => {
    const dir = mkdtempSync(join(tmpdir(), 'sa-roles-debug-'))
    try {
      const rolesPath = join(dir, 'roles.yaml')
      const roles: RoleConfig[] = [
        {
          name: 'ops',
          prompt: 'Diagnose issues',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-sonnet-4-5',
          },
          workers: ['claude'],
          collaboration: 'solo',
          debugTools: true,
        },
        {
          name: 'coder',
          prompt: 'Write code',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-sonnet-4-5',
          },
          workers: ['claude'],
          collaboration: 'solo',
        },
      ]
      saveRoles(rolesPath, roles)
      const raw = readFileSync(rolesPath, 'utf8')
      assert.match(raw, /debug_tools:\s*true/)
      const loaded = loadRolesWithMeta(rolesPath)
      assert.equal(loaded.roles.find((r) => r.name === 'ops')?.debugTools, true)
      assert.equal(loaded.roles.find((r) => r.name === 'coder')?.debugTools, undefined)
    } finally {
      rmSync(dir, { recursive: true, force: true })
    }
  })

  it('validateRoles preserves debugTools: true and rejects non-boolean values', () => {
    const baseRole: RoleConfig = {
      name: 'ops',
      prompt: 'Diagnose issues',
      model: {
        provider: { name: 'anthropic', kind: 'approved_saas' },
        modelId: 'claude-sonnet-4-5',
      },
      workers: ['claude'],
      collaboration: 'solo',
      debugTools: true,
    }
    const valid = validateRoles([baseRole], DEFAULT_SETTINGS)
    assert.equal(valid[0].debugTools, true)

    assert.throws(
      () =>
        validateRoles([{ ...baseRole, debugTools: 'yes' as unknown as boolean }], DEFAULT_SETTINGS),
      /debugTools must be a boolean/,
    )
  })
})

describe('Phase 3: controlled Worker debug MCP mounting', () => {
  const profiles: ProfileInfo[] = [
    {
      id: 'claude',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]

  function makeHarness(opts: { roles: RoleConfig[]; debugMcpUrl?: string }) {
    const launched: AssignmentSpec[] = []
    let events: ExecutorEvents | undefined
    const executor: Executor = {
      profiles,
      attach(ev) {
        events = ev
      },
      launch(spec) {
        launched.push(spec)
        queueMicrotask(() => {
          events?.started(spec.assignmentId, `sess-${spec.assignmentId}`, {
            agent: 'claude_code',
            profile: spec.profileId,
          })
          events?.accepted(spec.assignmentId)
          events?.report(spec.assignmentId, { status: 'ready', summary: 'done' })
          events?.ended(spec.assignmentId, { reason: 'turn_end' })
        })
      },
      async cancel() {},
      busy: () => false,
      idle: async () => {},
      async close() {},
    }

    const makeSource = (name: string): Source<any> => ({
      name,
      translate: (ev: SourceEvent) => ({ kind: 'trigger', trigger: ev as any }),
      async send() {},
      resolveArtifact: () => null,
    })

    let chosenRole = opts.roles[0].name
    const mainSession: MainSession = {
      async route(candidates) {
        return candidates.map((cand) => ({
          triggerId: cand.triggerId,
          decision: 'accept',
          role: chosenRole,
        }))
      },
    }

    const hub = openHub({
      dbPath: ':memory:',
      allowlist: ['alice'],
      sources: [makeSource('gui'), makeSource('cli'), makeSource('github')],
      mainSession,
      executor,
      roles: opts.roles,
      resolveDebugMcp: opts.debugMcpUrl
        ? () => ({ hubUrl: opts.debugMcpUrl!, token: 'sa_readonly_worker_tok' })
        : undefined,
    })

    return {
      hub,
      launched,
      setRole(name: string) {
        chosenRole = name
      },
    }
  }

  it('mounts debugMcp ONLY for roles with debugTools: true on direct human GUI/CLI triggers', async () => {
    const roles: RoleConfig[] = [
      {
        name: 'ops',
        prompt: 'Ops role',
        model: {
          provider: { name: 'anthropic', kind: 'approved_saas' },
          modelId: 'claude-sonnet-4-5',
        },
        workers: ['claude'],
        collaboration: 'solo',
        debugTools: true,
      },
      {
        name: 'coder',
        prompt: 'Coder role',
        model: {
          provider: { name: 'anthropic', kind: 'approved_saas' },
          modelId: 'claude-sonnet-4-5',
        },
        workers: ['claude'],
        collaboration: 'solo',
      },
    ]
    const { hub, launched, setRole } = makeHarness({ roles, debugMcpUrl: TEST_HUB_URL })
    try {
      // 1. Direct human GUI trigger + ops (debugTools: true) -> mounted
      setRole('ops')
      hub.receive({
        source: 'gui',
        id: 'gui:1',
        kind: 'message',
        threadId: 'gui:t1',
        threadUrl: 'superagent://gui/t1',
        guidance: '',
        actor: { login: 'alice', human: true },
        addressed: 'direct',
        text: 'check why ticket failed',
        channel: { source: 'gui', thread: 'gui:t1' },
        meta: {},
      } as any)
      await hub.drain()
      assert.equal(launched.length, 1)
      assert.deepEqual(launched[0].debugMcp, {
        hubUrl: TEST_HUB_URL,
        token: 'sa_readonly_worker_tok',
      })

      // 2. Direct human GUI trigger + coder (debugTools omitted) -> NOT mounted
      setRole('coder')
      hub.receive({
        source: 'gui',
        id: 'gui:2',
        kind: 'message',
        threadId: 'gui:t2',
        threadUrl: 'superagent://gui/t2',
        guidance: '',
        actor: { login: 'alice', human: true },
        addressed: 'direct',
        text: 'fix button style',
        channel: { source: 'gui', thread: 'gui:t2' },
        meta: {},
      } as any)
      await hub.drain()
      assert.equal(launched.length, 2)
      assert.equal(launched[1].debugMcp, undefined)

      // 3. GitHub trigger + ops (debugTools: true) -> NOT mounted (untrusted external source)
      setRole('ops')
      hub.receive({
        source: 'github',
        id: 'gh:1',
        kind: 'message',
        threadId: 'gh:owner/repo#1',
        threadUrl: 'superagent://github/owner/repo/1',
        guidance: '',
        actor: { login: 'alice', human: true },
        addressed: 'direct',
        text: 'debug this please',
        channel: { source: 'github', thread: 'gh:owner/repo#1' },
        meta: {},
      } as any)
      await hub.drain()
      assert.equal(launched.length, 3)
      assert.equal(launched[2].debugMcp, undefined)

      // 4. Direct human CLI trigger + ops (debugTools: true) -> mounted
      setRole('ops')
      hub.receive({
        source: 'cli',
        id: 'cli:1',
        kind: 'message',
        threadId: 'cli:t1',
        threadUrl: 'superagent://cli/t1',
        guidance: '',
        actor: { login: 'alice', human: true },
        addressed: 'direct',
        text: 'inspect health',
        channel: { source: 'cli', thread: 'cli:t1' },
        meta: {},
      } as any)
      await hub.drain()
      assert.equal(launched.length, 4)
      assert.deepEqual(launched[3].debugMcp, {
        hubUrl: TEST_HUB_URL,
        token: 'sa_readonly_worker_tok',
      })
    } finally {
      await hub.close()
    }
  })

  it('ClaudeCodeAdapter writes 0o600 mcp config file and never puts token in argv', () => {
    const dir = mkdtempSync(join(tmpdir(), 'sa-claude-mcp-'))
    try {
      const adapter = new ClaudeCodeAdapter() as unknown as {
        args(
          ctx: AssignmentContext,
          prompt: string,
          ref: string,
          mode: 'new' | 'resume' | 'repair',
        ): string[]
      }
      const ctx: AssignmentContext = {
        ticketId: 'T-1',
        assignmentId: 'A-1',
        shortName: 'diag',
        dir,
        contextFile: join(dir, 'context.json'),
        prompt: 'diagnose',
        archive: {
          dir,
          process() {},
          stdout() {},
          stderr() {},
          exit() {},
        },
        debugMcp: {
          hubUrl: TEST_HUB_URL,
          token: 'sa_secret_mcp_token_claude',
        },
      }
      const argv = adapter.args(ctx, 'diagnose', 'ref-1', 'new')
      assert.equal(
        argv.join(' ').includes('sa_secret_mcp_token_claude'),
        false,
        'token must not appear in argv',
      )
      const idx = argv.indexOf('--mcp-config')
      assert.ok(idx >= 0 && argv[idx + 1], 'expected --mcp-config <path>')
      const cfgPath = argv[idx + 1]
      const mode = statSync(cfgPath).mode & 0o777
      assert.equal(mode, 0o600)
      const parsed = JSON.parse(readFileSync(cfgPath, 'utf8'))
      assert.equal(parsed.mcpServers['superagent-debug'].env.SA_TOKEN, 'sa_secret_mcp_token_claude')
      assert.ok(parsed.mcpServers['superagent-debug'].args.includes('mcp'))
    } finally {
      rmSync(dir, { recursive: true, force: true })
    }
  })

  it('CodexAdapter passes -c mcp_servers.superagent_debug.* with env_vars and never puts token in argv', () => {
    const dir = mkdtempSync(join(tmpdir(), 'sa-codex-mcp-'))
    try {
      const adapter = new CodexAdapter() as unknown as {
        args(
          ctx: AssignmentContext,
          prompt: string,
          ref: string,
          mode: 'new' | 'resume' | 'repair',
        ): string[]
        env(ctx: AssignmentContext, base: NodeJS.ProcessEnv): NodeJS.ProcessEnv
      }
      const ctx: AssignmentContext = {
        ticketId: 'T-2',
        assignmentId: 'A-2',
        shortName: 'diag',
        dir,
        contextFile: join(dir, 'context.json'),
        prompt: 'diagnose',
        debugMcp: {
          hubUrl: TEST_HUB_URL,
          token: 'sa_secret_mcp_token_codex',
        },
      }
      const argv = adapter.args(ctx, 'diagnose', '', 'new')
      assert.equal(
        argv.join(' ').includes('sa_secret_mcp_token_codex'),
        false,
        'token must not appear in argv',
      )
      assert.ok(argv.some((a) => a.startsWith('mcp_servers.superagent_debug.command=')))
      assert.ok(
        argv.some((a) => a.startsWith('mcp_servers.superagent_debug.args=') && a.includes('"mcp"')),
      )
      assert.ok(argv.includes('mcp_servers.superagent_debug.env_vars=["SA_DEBUG_MCP_TOKEN"]'))
      const childEnv = adapter.env(ctx, { PATH: '/usr/bin' })
      assert.equal(childEnv.SA_DEBUG_MCP_TOKEN, 'sa_secret_mcp_token_codex')
    } finally {
      rmSync(dir, { recursive: true, force: true })
    }
  })
})
