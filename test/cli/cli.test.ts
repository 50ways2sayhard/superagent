import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile, spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { EventEmitter } from 'node:events'
import { writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { join, resolve } from 'node:path'
import { ApiError, formatApiError, resolveConfig } from '../../clients/cli/client.ts'
import { readHiddenInput } from '../../clients/cli/commands/admin.ts'
import {
  PromptInterruptedError,
  promptQuestionAnswers,
  resolveInteractiveAnswer,
} from '../../clients/cli/commands/governance.ts'
import { COMMAND_REGISTRY, commandUsage } from '../../clients/cli/options.ts'
import { ScriptedPlanSessions } from '../../src/hub/orchestration/plans/plan-sessions.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import { ScriptedAgent } from '../support/fakes.ts'
import { clientHub } from '../support/client-hub.ts'
import { tempDir } from '../support/tmp.ts'

const CLI = resolve(import.meta.dirname, '../../clients/cli/main.ts')

// Runs `superagent` as a separate process (async, so the in-process Hub keeps serving).
function sa(
  args: string[],
  env: Record<string, string> = {},
): Promise<{ code: number; out: string; err: string }> {
  return new Promise((done) => {
    execFile(
      process.execPath,
      ['--no-warnings', CLI, ...args],
      {
        env: { ...process.env, SA_CLIENT_CONFIG: join(tempDir('sa-cfg-'), 'client.json'), ...env },
      },
      (err, out, errOut) =>
        done({ code: err ? Number((err as { code?: number }).code ?? 1) : 0, out, err: errOut }),
    )
  })
}

test('superagent ask --wait shows the replies as they come and exits 0 when the task is done', async (t) => {
  const h = await clientHub(t)

  const r = await sa(['ask', 'write hello.py', '--wait'], {
    SA_HUB: h.url,
    SA_TOKEN: h.tokens.alice,
  })

  assert.equal(r.code, 0, r.err)
  assert.match(r.out, /T-[0-9a-f]{8}/)
  assert.match(r.out, /On it/)
  assert.match(r.out, /taken by fake \(profile default\) on the hub/)
  assert.match(r.out, /Wrote hello\.py/)
  assert.match(r.out, /\bended\b/)
})

test('an unknown option is a usage error, not a stack trace', async () => {
  const r = await sa(['ask', 'hi', '--bogus'])

  assert.equal(r.code, 64)
  assert.match(r.err, /Unknown option '--bogus'/)
  assert.match(r.err, /usage: superagent/)
  assert.doesNotMatch(r.err, /node_modules|at ModuleJob|node:internal/)
})

test('superagent ask says why a request was turned away and exits 1', async (t) => {
  const h = await clientHub(t)

  const r = await sa(['ask', 'rm -rf /', '--wait'], { SA_HUB: h.url, SA_TOKEN: h.tokens.bob })

  assert.equal(r.code, 1)
  assert.match(r.out + r.err, /not_allowlisted/)
})

test('superagent reply answers a question and carries on in the same ticket', async (t) => {
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', summary: 'Added the test' },
        ]
      : [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'waiting', summary: 'Python 2 or 3?' },
        ],
  )
  const h = await clientHub(t, { agent })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }
  const asked = await sa(['ask', 'write hello.py', '--wait'], env)
  const ticket = /T-[0-9a-f]{8}/.exec(asked.out)![0]
  assert.match(asked.out, /Python 2 or 3\?/)

  const r = await sa(['reply', ticket, '3, and add a test', '--wait'], env)

  assert.equal(r.code, 0, r.err)
  assert.match(r.out, /Added the test/)
  assert.match((await sa(['messages', ticket], env)).out, /Python 2 or 3\?[\s\S]*Added the test/)
})

test('superagent login remembers the hub and token for later commands', async (t) => {
  const h = await clientHub(t)
  const config = join(tempDir('sa-cfg-'), 'client.json')

  const login = await sa(['login', '--hub', h.url, '--token', h.tokens.alice], {
    SA_CLIENT_CONFIG: config,
  })
  await sa(['ask', 'write hello.py', '--wait'], { SA_CLIENT_CONFIG: config })
  const tickets = await sa(['tickets'], { SA_CLIENT_CONFIG: config })
  const trace = await sa(['trace', /T-[0-9a-f]{8}/.exec(tickets.out)![0]], {
    SA_CLIENT_CONFIG: config,
  })

  assert.equal(login.code, 0, login.err)
  assert.match(login.out, /alice/)
  assert.match(tickets.out, /T-[0-9a-f]{8}\s+ended/)
  assert.match(trace.out, /ticket\.created/)
})

test('a token that starts with a dash is still read as the --token value', async (t) => {
  // base64url tokens start with '-' about once in 64; node:parseArgs took such a value for an option.
  const h = await clientHub(t)
  const token = '-starts-with-a-dash'
  h.hub.users.ensureAdmin('carol', createHash('sha256').update(token).digest('hex'))
  const config = join(tempDir('sa-cfg-'), 'client.json')

  const r = await sa(['login', '--hub', h.url, '--token', token], { SA_CLIENT_CONFIG: config })

  assert.equal(r.code, 0, r.err)
  assert.match(r.out, /as carol/)
})

test('superagent status exits 0 when healthy and 2 when the hub cannot be reached', async (t) => {
  const h = await clientHub(t)

  const ok = await sa(['status'], { SA_HUB: h.url, SA_TOKEN: h.tokens.alice })
  const down = await sa(['status'], { SA_HUB: 'http://127.0.0.1:9', SA_TOKEN: 'x' })

  assert.equal(ok.code, 0)
  assert.equal(down.code, 2)
  assert.match(down.err, /cannot reach the hub/i)
})

test(
  'Phase 3 CLI: user add --admin, unquoted multi-word ask, --json everywhere, stop, whoami/logout, --version, per-cmd flags & timeout',
  { timeout: 30_000 },
  async (t) => {
    const h = await clientHub(t)
    const config = join(tempDir('sa-cfg-'), 'client.json')
    const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice, SA_CLIENT_CONFIG: config }

    // Run independent stateless CLI checks in parallel to stay fast under CI load.
    const [ver, askHelp, badFlag, badTimeout] = await Promise.all([
      sa(['--version']),
      sa(['ask', '--help']),
      sa(['close', 'T-1', '--wait'], env),
      sa(['ask', 'hi', '--wait', '--timeout', 'bogus'], env),
    ])
    assert.equal(ver.code, 0)
    assert.match(ver.out, /^superagent \d+\.\d+\.\d+/)
    assert.equal(askHelp.code, 0)
    assert.match(askHelp.out, /^usage: superagent ask /)
    assert.doesNotMatch(askHelp.out, /Getting started:/)
    assert.equal(badFlag.code, 64)
    assert.match(badFlag.err, /Unknown option '--wait'/)
    assert.equal(badTimeout.code, 64)

    // user add --admin boolean works (no longer fails expecting string argument).
    const addAdmin = await sa(['user', 'add', 'carol', '--admin', '--json'], env)
    assert.equal(addAdmin.code, 0, addAdmin.err)
    const carol = JSON.parse(addAdmin.out)
    assert.equal(carol.admin, true)
    assert.ok(carol.token)

    // Duplicate user add fails unless --rotate is passed.
    const dupUser = await sa(['user', 'add', 'carol'], env)
    assert.equal(dupUser.code, 1)
    assert.match(dupUser.err, /already exists/)

    // whoami & login & logout.
    const me = await sa(['whoami', '--json'], env)
    assert.equal(me.code, 0)
    assert.equal(JSON.parse(me.out).login, 'alice')
    assert.equal(
      (await sa(['login', '--hub', h.url, '--token', carol.token], { SA_CLIENT_CONFIG: config }))
        .code,
      0,
    )
    assert.equal((await sa(['whoami', '--json'], { SA_CLIENT_CONFIG: config })).code, 0)
    assert.equal((await sa(['logout'], { SA_CLIENT_CONFIG: config })).code, 0)
    assert.equal((await sa(['whoami'], { SA_CLIENT_CONFIG: config })).code, 64)

    // Unquoted multi-word ask sends all words, not just the first word.
    const multi = await sa(
      ['ask', 'fix', 'the', 'login', 'bug', '--wait', '--timeout', '1m', '--json'],
      env,
    )
    assert.equal(multi.code, 0, multi.err)
    const multiBody = JSON.parse(multi.out)
    assert.equal(multiBody.phase, 'ended')
    assert.match(h.hub.ticket(multiBody.ticketId)?.title ?? '', /fix the login bug/)

    // --json works consistently across pause, resume, close, projects, roles.
    assert.equal(JSON.parse((await sa(['pause', '--yes', '--json'], env)).out).paused, true)
    assert.equal(JSON.parse((await sa(['resume', '--json'], env)).out).paused, false)
    assert.deepEqual(JSON.parse((await sa(['projects', '--json'], env)).out), [])
    assert.deepEqual(JSON.parse((await sa(['roles', '--json'], env)).out).roles, [])
  },
)

test('CLI help registry documents every registered flag, separates everyday vs admin sections, and supports subcommand help', async () => {
  // Top-level --help separates everyday onboarding/agent sections from admin/diagnostics.
  const top = await sa(['--help'])
  assert.equal(top.code, 0, top.err)
  assert.match(top.out, /Getting started:/)
  assert.match(top.out, /Working with agents:/)
  assert.match(top.out, /Admin & diagnostics:/)
  assert.doesNotMatch(top.out, /--kind-prefix|--disposition|--run-prerequisites/)
  assert.doesNotMatch(top.out, /Advanced & policy tools:/)

  // help --all includes advanced & policy commands.
  const all = await sa(['help', '--all'])
  assert.equal(all.code, 0, all.err)
  assert.match(all.out, /Advanced & policy tools:/)
  assert.match(all.out, /feedback/)
  assert.match(all.out, /replay/)

  // Every registered option for every command appears with its description in commandUsage().
  for (const [cmd, def] of Object.entries(COMMAND_REGISTRY)) {
    const text = commandUsage(cmd)
    assert.match(text, new RegExp(`^usage: superagent ${cmd}\\b`))
    for (const [optName, optDef] of Object.entries(def.options)) {
      assert.ok(
        text.includes(`--${optName}`),
        `expected --${optName} in \`superagent ${cmd} --help\``,
      )
      assert.ok(
        text.includes(optDef.description),
        `expected description for --${optName} in \`superagent ${cmd} --help\``,
      )
    }
  }

  // debug --help and plugin --help document all flags with examples.
  const debugHelp = await sa(['debug', '--help'])
  assert.equal(debugHelp.code, 0, debugHelp.err)
  assert.match(debugHelp.out, /--kind-prefix/)
  assert.match(debugHelp.out, /--disposition/)
  assert.match(debugHelp.out, /--assignment/)
  assert.match(debugHelp.out, /--out/)
  assert.match(debugHelp.out, /Examples:/)

  const pluginHelp = await sa(['plugin', '--help'])
  assert.equal(pluginHelp.code, 0, pluginHelp.err)
  assert.match(pluginHelp.out, /--run-prerequisites/)
  assert.match(pluginHelp.out, /--skip-setup/)
  assert.match(pluginHelp.out, /Examples:/)

  // Subcommand-level help works via `<cmd> <subcmd> --help` and `help <cmd> <subcmd>`.
  const journalHelp = await sa(['debug', 'journal', '--help'])
  assert.equal(journalHelp.code, 0, journalHelp.err)
  assert.match(journalHelp.out, /^usage: superagent debug journal /)
  assert.match(journalHelp.out, /--kind-prefix/)
  assert.match(journalHelp.out, /--since/)
  assert.doesNotMatch(journalHelp.out, /--disposition/)

  const helpSub = await sa(['help', 'debug', 'journal'])
  assert.equal(helpSub.code, 0, helpSub.err)
  assert.equal(helpSub.out, journalHelp.out)

  const installHelp = await sa(['plugin', 'install', '--help'])
  assert.equal(installHelp.code, 0, installHelp.err)
  assert.match(installHelp.out, /^usage: superagent plugin install <src>/)
  assert.match(installHelp.out, /--link/)
  assert.doesNotMatch(installHelp.out, /--logout/)
})

test(
  'superagent roles supports list, add, and remove on a live Hub with validation and admin checks',
  { timeout: 30_000 },
  async (t) => {
    const h = await clientHub(t)
    const adminEnv = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }
    const userEnv = { SA_HUB: h.url, SA_TOKEN: h.tokens.bob }

    const addRole = await sa(
      [
        'roles',
        'add',
        'reviewer',
        '--prompt',
        'Review pull requests carefully',
        '--model',
        'anthropic/claude-sonnet-4-5',
        '--workers',
        'default',
        '--collaboration',
        'delegate',
        '--json',
      ],
      adminEnv,
    )
    assert.equal(addRole.code, 0, addRole.err)
    const addedRole = JSON.parse(addRole.out)
    assert.equal(addedRole.ok, true)
    assert.equal(addedRole.role.name, 'reviewer')
    assert.equal(addedRole.role.collaboration, 'delegate')

    const rolesList = await sa(['roles'], adminEnv)
    assert.equal(rolesList.code, 0, rolesList.err)
    assert.match(rolesList.out, /reviewer\s+delegate/)
    assert.match(rolesList.out, /anthropic\/claude-sonnet-4-5/)

    const rolesListSub = await sa(['roles', 'list', '--json'], adminEnv)
    assert.equal(rolesListSub.code, 0, rolesListSub.err)
    assert.equal(JSON.parse(rolesListSub.out).roles.length, 1)

    const nonAdminRole = await sa(
      ['roles', 'add', 'nope', '--prompt', 'hi', '--model', 'anthropic/claude-sonnet-4-5'],
      userEnv,
    )
    assert.equal(nonAdminRole.code, 1)
    assert.match(nonAdminRole.err, /admin privileges required/i)

    assert.equal((await sa(['roles', 'add', 'missing-prompt'], adminEnv)).code, 64)
    assert.equal(
      (await sa(['roles', 'add', 'bad-model', '--prompt', 'x', '--model', 'noslash'], adminEnv))
        .code,
      64,
    )

    const rmRole = await sa(['roles', 'remove', 'reviewer', '--yes', '--json'], adminEnv)
    assert.equal(rmRole.code, 0, rmRole.err)
    assert.equal(JSON.parse(rmRole.out).roles.length, 0)

    const afterRoles = await sa(['roles', '--json'], adminEnv)
    assert.deepEqual(JSON.parse(afterRoles.out).roles, [])
  },
)

test(
  'superagent projects supports list, add, and remove on a live Hub with validation and admin checks',
  { timeout: 30_000 },
  async (t) => {
    const h = await clientHub(t)
    const adminEnv = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }
    const userEnv = { SA_HUB: h.url, SA_TOKEN: h.tokens.bob }

    const localDir = tempDir('sa-proj-')
    const addLocal = await sa(['projects', 'add', localDir, '--name', 'demo', '--json'], adminEnv)
    assert.equal(addLocal.code, 0, addLocal.err)
    const addedLocal = JSON.parse(addLocal.out)
    assert.equal(addedLocal.ok, true)
    assert.equal(addedLocal.project.name, 'demo')
    assert.equal(addedLocal.project.kind, 'local')
    assert.equal(addedLocal.project.path, localDir)

    const addGit = await sa(
      ['projects', 'add', 'https://github.com/org/sample.git', '--branch', 'main', '--json'],
      adminEnv,
    )
    assert.equal(addGit.code, 0, addGit.err)
    const addedGit = JSON.parse(addGit.out)
    assert.equal(addedGit.project.name, 'sample')
    assert.equal(addedGit.project.kind, 'git')
    assert.equal(addedGit.project.branch, 'main')

    const projBare = await sa(['projects'], adminEnv)
    assert.equal(projBare.code, 0, projBare.err)
    assert.match(projBare.out, /demo\s+local/)
    assert.match(projBare.out, /sample\s+git/)

    const projJson = await sa(['projects', 'list', '--json'], adminEnv)
    assert.equal(projJson.code, 0, projJson.err)
    assert.equal(JSON.parse(projJson.out).length, 2)

    const nonAdminProj = await sa(['projects', 'add', localDir, '--name', 'nope'], userEnv)
    assert.equal(nonAdminProj.code, 1)
    assert.match(nonAdminProj.err, /admin privileges required/i)
    assert.match(nonAdminProj.err, /superagent login/)

    const closed = createServer()
    await new Promise<void>((r) => closed.listen(0, '127.0.0.1', r))
    const closedPort = (closed.address() as AddressInfo).port
    await new Promise<void>((r) => closed.close(() => r()))

    const down = await sa(['projects', 'add', localDir], {
      SA_HUB: `http://127.0.0.1:${closedPort}`,
      SA_TOKEN: 'x',
    })
    assert.equal(down.code, 2)
    assert.match(down.err, /superagent serve|superagent daemon start/)

    const badPort = await sa(['projects', 'add', localDir], {
      SA_HUB: 'http://127.0.0.1:9',
      SA_TOKEN: 'x',
    })
    assert.equal(badPort.code, 2)
    assert.doesNotMatch(badPort.err, /superagent serve|superagent daemon start/)

    assert.equal((await sa(['projects', 'add'], adminEnv)).code, 64)

    const rmProj = await sa(['projects', 'remove', 'demo', '--yes', '--json'], adminEnv)
    assert.equal(rmProj.code, 0, rmProj.err)
    assert.equal(JSON.parse(rmProj.out).projects.length, 1)
  },
)

test('CLI rejects cross-subcommand flags with exit 64 and prints command/subcommand usage on flag errors', async () => {
  const crossSub = await sa(['projects', 'list', '--git-url', 'https://example.com/a.git'])
  assert.equal(crossSub.code, 64)
  assert.match(crossSub.err, /Unknown option '--git-url'/)
  assert.match(crossSub.err, /usage: superagent projects list/)

  const daemonStopPort = await sa(['daemon', 'stop', '--port', '8787'])
  assert.equal(daemonStopPort.code, 64)
  assert.match(daemonStopPort.err, /Unknown option '--port'/)
  assert.match(daemonStopPort.err, /usage: superagent daemon stop/)

  const daemonStatusHelp = await sa(['daemon', 'status', '--help'])
  assert.equal(daemonStatusHelp.code, 0, daemonStatusHelp.err)
  assert.match(daemonStatusHelp.out, /--port/)

  const askBadFlag = await sa(['ask', 'hello', '--bogus'])
  assert.equal(askBadFlag.code, 64)
  assert.match(askBadFlag.err, /usage: superagent ask <task\.\.\.>/)
})

test('projects add/remove validates leading-dash gitUrl/branch, dual targets, and 404 errors', async (t) => {
  const h = await clientHub(t)
  const adminEnv = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  const badGitUrl = await sa(['projects', 'add', '--git-url=-evil.git'], adminEnv)
  assert.equal(badGitUrl.code, 64)
  assert.match(badGitUrl.err, /must not start with '-'/)

  const badPosGitUrl = await sa(['projects', 'add', '--kind', 'git', '--', '-evil.git'], adminEnv)
  assert.equal(badPosGitUrl.code, 64)
  assert.match(badPosGitUrl.err, /must not start with '-'/)

  const badBranch = await sa(
    ['projects', 'add', '--git-url', 'https://github.com/org/repo.git', '--branch=-bad'],
    adminEnv,
  )
  assert.equal(badBranch.code, 64)
  assert.match(badBranch.err, /invalid --branch/)

  const bothTargets = await sa(
    ['projects', 'add', tempDir('sa-both-'), '--git-url', 'https://github.com/org/repo.git'],
    adminEnv,
  )
  assert.equal(bothTargets.code, 64)
  assert.match(bothTargets.err, /not both/)

  const missingProj = await sa(['projects', 'remove', 'does-not-exist', '--yes'], adminEnv)
  assert.equal(missingProj.code, 1)
  assert.match(missingProj.err, /no such project/i)
})

test(
  'roles add/remove supports --prompt-file, guards directory EISDIR, clears --skills "", and handles 404/409/--force',
  { timeout: 30_000 },
  async (t) => {
    const h = await clientHub(t)
    const adminEnv = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

    const dir = tempDir('sa-role-prompt-')
    const promptFile = join(dir, 'reviewer.md')
    writeFileSync(promptFile, 'Prompt from file\n', 'utf8')

    const addFromFile = await sa(
      [
        'roles',
        'add',
        'file-role',
        '--prompt-file',
        promptFile,
        '--model',
        'anthropic/claude-sonnet-4-5',
        '--skills',
        'skill-a,skill-b',
        '--json',
      ],
      adminEnv,
    )
    assert.equal(addFromFile.code, 0, addFromFile.err)
    const created = JSON.parse(addFromFile.out)
    assert.equal(created.role.prompt, 'Prompt from file\n')
    assert.deepEqual(created.role.skills, ['skill-a', 'skill-b'])

    const clearSkills = await sa(
      [
        'roles',
        'add',
        'file-role',
        '--prompt-file',
        promptFile,
        '--model',
        'anthropic/claude-sonnet-4-5',
        '--skills',
        '',
        '--json',
      ],
      adminEnv,
    )
    assert.equal(clearSkills.code, 0, clearSkills.err)
    assert.equal(JSON.parse(clearSkills.out).role.skills, undefined)

    const dirAsPrompt = await sa(['roles', 'add', 'dir-role', '--prompt-file', dir], adminEnv)
    assert.equal(dirAsPrompt.code, 64)
    assert.match(dirAsPrompt.err, /prompt file is a directory/)
    assert.doesNotMatch(dirAsPrompt.err, /EISDIR/)

    const missingRole = await sa(['roles', 'remove', 'does-not-exist', '--yes'], adminEnv)
    assert.equal(missingRole.code, 1)
    assert.match(missingRole.err, /no such role/i)

    // Verify 409 conflict without --force and success + clearedProjectOwners with --force.
    const stubServer = createServer((req, res) => {
      let raw = ''
      req.on('data', (chunk) => (raw += chunk))
      req.on('end', () => {
        const body = raw ? JSON.parse(raw) : {}
        if (req.url === '/api/v1/roles/save' && body.delete === 'busy-role') {
          if (!body.force) {
            res.writeHead(409, { 'content-type': 'application/json' })
            res.end(
              JSON.stringify({
                error: 'role busy-role is referenced by active tickets',
                activeTickets: ['T-12345678'],
              }),
            )
            return
          }
          res.writeHead(200, { 'content-type': 'application/json' })
          res.end(JSON.stringify({ roles: [], clearedProjectOwners: ['demo'] }))
          return
        }
        res.writeHead(404).end()
      })
    })
    await new Promise<void>((r) => stubServer.listen(0, '127.0.0.1', r))
    t.after(async () => {
      stubServer.closeAllConnections()
      await new Promise<void>((r) => stubServer.close(() => r()))
    })
    const stubEnv = {
      SA_HUB: `http://127.0.0.1:${(stubServer.address() as AddressInfo).port}`,
      SA_TOKEN: 'tok',
    }

    const conflict = await sa(['roles', 'remove', 'busy-role', '--yes'], stubEnv)
    assert.equal(conflict.code, 1)
    assert.match(conflict.err, /referenced by active tickets/)

    const forced = await sa(['roles', 'remove', 'busy-role', '--force', '--yes', '--json'], stubEnv)
    assert.equal(forced.code, 0, forced.err)
    const forcedBody = JSON.parse(forced.out)
    assert.equal(forcedBody.ok, true)
    assert.deepEqual(forcedBody.clearedProjectOwners, ['demo'])
  },
)

test(
  'CLI formats 401 auth errors with Hub URL, credential source, recovery hint, and never leaks tokens',
  { timeout: 30_000 },
  async (t) => {
    const h = await clientHub(t)
    const badFlagToken = 'secret-flag-token-xyz123'
    const badEnvToken = 'secret-env-token-abc789'
    const badCfgToken = 'secret-cfg-token-def456'

    // 1. Invalid token passed via --token.
    const viaFlag = await sa(['tickets', '--hub', h.url, '--token', badFlagToken])
    assert.equal(viaFlag.code, 1)
    assert.ok(viaFlag.err.includes(h.url), `expected hub URL in: ${viaFlag.err}`)
    assert.match(viaFlag.err, /--token/)
    assert.match(viaFlag.err, /superagent login --hub/)
    assert.ok(!viaFlag.err.includes(badFlagToken), 'must never print raw token')

    // 2a. Invalid token passed via SA_TOKEN when no saved login file exists.
    const viaEnv = await sa(['tickets'], { SA_HUB: h.url, SA_TOKEN: badEnvToken })
    assert.equal(viaEnv.code, 1)
    assert.ok(viaEnv.err.includes(h.url), `expected hub URL in: ${viaEnv.err}`)
    assert.match(viaEnv.err, /SA_TOKEN is set/i)
    assert.doesNotMatch(viaEnv.err, /overrides your saved login file/i)
    assert.match(viaEnv.err, /unset SA_TOKEN/)
    assert.match(viaEnv.err, /superagent login --hub/)
    assert.ok(!viaEnv.err.includes(badEnvToken), 'must never print raw token')

    // 2b. Invalid token passed via SA_TOKEN overriding an existing saved login file.
    const savedCfgPath = join(tempDir('sa-saved-cfg-'), 'client.json')
    writeFileSync(savedCfgPath, JSON.stringify({ hub: h.url, token: h.tokens.alice }))
    const viaEnvOverride = await sa(['tickets'], {
      SA_CLIENT_CONFIG: savedCfgPath,
      SA_HUB: h.url,
      SA_TOKEN: badEnvToken,
    })
    assert.equal(viaEnvOverride.code, 1)
    assert.ok(viaEnvOverride.err.includes(h.url), `expected hub URL in: ${viaEnvOverride.err}`)
    assert.match(viaEnvOverride.err, /SA_TOKEN overrides your saved login file/i)
    assert.match(viaEnvOverride.err, /unset SA_TOKEN/)
    assert.match(viaEnvOverride.err, /superagent login --hub/)
    assert.ok(!viaEnvOverride.err.includes(badEnvToken), 'must never print raw token')

    // 3. Invalid token loaded from saved client.json config file.
    const cfgPath = join(tempDir('sa-bad-cfg-'), 'client.json')
    writeFileSync(cfgPath, JSON.stringify({ hub: h.url, token: badCfgToken }))
    const viaCfg = await sa(['tickets'], { SA_CLIENT_CONFIG: cfgPath, SA_HUB: '', SA_TOKEN: '' })
    assert.equal(viaCfg.code, 1)
    assert.ok(viaCfg.err.includes(h.url), `expected hub URL in: ${viaCfg.err}`)
    assert.ok(viaCfg.err.includes(cfgPath), `expected config path in: ${viaCfg.err}`)
    assert.match(viaCfg.err, /superagent login --hub/)
    assert.ok(!viaCfg.err.includes(badCfgToken), 'must never print raw token')
  },
)

test(
  'CLI formats 403 admin-only, readonly_debug, and non-admin forbidden errors distinctly',
  { timeout: 30_000 },
  async (t) => {
    const h = await clientHub(t)
    const nonAdminEnv = { SA_HUB: h.url, SA_TOKEN: h.tokens.bob }

    // 1. Admin-only commands (user add, pause, plugin reload) with non-admin SA_TOKEN.
    for (const args of [
      ['user', 'add', 'dave'],
      ['pause', '--yes'],
      ['plugin', 'reload', 'github'],
    ]) {
      const res = await sa(args, nonAdminEnv)
      assert.equal(res.code, 1, `expected exit 1 for ${args.join(' ')}`)
      assert.match(res.err, /admin privileges required/i)
      assert.ok(res.err.includes(h.url), `expected hub URL for ${args.join(' ')}`)
      assert.match(res.err, /SA_TOKEN/)
      assert.match(res.err, /unset SA_TOKEN/)
      assert.match(res.err, /superagent login --hub/)
    }

    // 2. readonly_debug token hitting blocked write/admin commands.
    const readonlyToken = h.hub.users.add('dbg-ro', { scope: 'readonly_debug' })
    const roEnv = { SA_HUB: h.url, SA_TOKEN: readonlyToken }
    const roPause = await sa(['pause', '--yes'], roEnv)
    assert.equal(roPause.code, 1)
    assert.match(roPause.err, /read-only debug/i)
    assert.match(roPause.err, /readonly_debug/)
    assert.doesNotMatch(roPause.err, /admin privileges required/i)
    assert.ok(roPause.err.includes(h.url))
    assert.match(roPause.err, /SA_TOKEN/)
    assert.match(roPause.err, /full-scope token/i)
    assert.match(roPause.err, /superagent login --hub/)

    const roProj = await sa(['projects', 'add', tempDir('sa-ro-proj-')], roEnv)
    assert.equal(roProj.code, 1)
    assert.match(roProj.err, /read-only debug token cannot modify projects/i)
    assert.doesNotMatch(roProj.err, /admin privileges required/i)

    // 2b. Non-admin full-scope token calling diagnostic command (`doctor`) is NOT misclassified as readonly_debug restricted.
    const nonAdminDoctor = await sa(['doctor'], nonAdminEnv)
    assert.equal(nonAdminDoctor.code, 1)
    assert.match(nonAdminDoctor.err, /diagnostic access requires an admin or readonly_debug token/i)
    assert.match(nonAdminDoctor.err, /debug\/doctor requires admin or readonly_debug token/)
    assert.doesNotMatch(nonAdminDoctor.err, /read-only debug scope restricted/i)
    assert.doesNotMatch(nonAdminDoctor.err, /full-scope token/i)
    assert.ok(nonAdminDoctor.err.includes(h.url))
    assert.match(nonAdminDoctor.err, /SA_TOKEN/)
    assert.match(nonAdminDoctor.err, /admin or readonly_debug token/i)
    assert.match(nonAdminDoctor.err, /superagent login --hub/)

    // 3. Other 403 (non-admin resource/ownership denial) is NOT misclassified as admin-only.
    const stub = createServer((_req, res) => {
      res.writeHead(403, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ error: 'forbidden: ticket belongs to another user' }))
    })
    await new Promise<void>((r) => stub.listen(0, '127.0.0.1', r))
    t.after(async () => {
      stub.closeAllConnections()
      await new Promise<void>((r) => stub.close(() => r()))
    })
    const stubUrl = `http://127.0.0.1:${(stub.address() as AddressInfo).port}`
    const denied = await sa(['messages', 'T-12345678', '--hub', stubUrl, '--token', 'other-tok'])
    assert.equal(denied.code, 1)
    assert.match(denied.err, /access denied/i)
    assert.match(denied.err, /ticket belongs to another user/)
    assert.doesNotMatch(denied.err, /admin privileges required/i)
    assert.doesNotMatch(denied.err, /read-only debug/i)
    assert.ok(denied.err.includes(stubUrl))
    assert.match(denied.err, /--token/)
    assert.match(denied.err, /superagent login --hub/)
  },
)

test('resolveConfig tracks SA_DEBUG_MCP_TOKEN source when enabled and formatApiError formats it', () => {
  const prevHub = process.env.SA_HUB
  const prevToken = process.env.SA_TOKEN
  const prevMcp = process.env.SA_DEBUG_MCP_TOKEN
  const prevCfg = process.env.SA_CLIENT_CONFIG
  try {
    const dir = tempDir('sa-mcp-cfg-')
    process.env.SA_CLIENT_CONFIG = join(dir, 'missing-client.json')
    process.env.SA_HUB = 'http://127.0.0.1:8787/'
    process.env.SA_TOKEN = ''
    process.env.SA_DEBUG_MCP_TOKEN = 'mcp-debug-tok'
    const cfg = resolveConfig({}, { allowDebugMcpToken: true })
    assert.equal(cfg.hub, 'http://127.0.0.1:8787')
    assert.equal(cfg.token, 'mcp-debug-tok')
    assert.deepEqual(cfg.tokenSource, { kind: 'env', name: 'SA_DEBUG_MCP_TOKEN' })

    const formatted = formatApiError(
      new ApiError(403, 'readonly_debug token is restricted to read-only diagnostic endpoints', {
        hub: cfg.hub,
        path: 'pause',
        tokenSource: cfg.tokenSource,
      }),
    )
    assert.match(formatted, /SA_DEBUG_MCP_TOKEN is a read-only diagnostic token/)
    assert.doesNotMatch(formatted, /overrides your saved login file/)
    assert.match(formatted, /http:\/\/127\.0\.0\.1:8787/)
    assert.match(formatted, /superagent login --hub http:\/\/127\.0\.0\.1:8787/)
    assert.ok(!formatted.includes('mcp-debug-tok'))

    // When a saved login file exists, SA_DEBUG_MCP_TOKEN records overridesSavedLogin and mentions it.
    const savedCfgPath = join(dir, 'client.json')
    writeFileSync(
      savedCfgPath,
      JSON.stringify({ hub: 'http://127.0.0.1:8787', token: 'saved-full-tok' }),
    )
    process.env.SA_CLIENT_CONFIG = savedCfgPath
    const cfgWithSaved = resolveConfig({}, { allowDebugMcpToken: true })
    assert.deepEqual(cfgWithSaved.tokenSource, {
      kind: 'env',
      name: 'SA_DEBUG_MCP_TOKEN',
      overridesSavedLogin: true,
    })

    const formattedOverride = formatApiError(
      new ApiError(403, 'readonly_debug token is restricted to read-only diagnostic endpoints', {
        hub: cfgWithSaved.hub,
        path: 'pause',
        tokenSource: cfgWithSaved.tokenSource,
      }),
    )
    assert.match(formattedOverride, /SA_DEBUG_MCP_TOKEN overrides your saved login file/)
    assert.match(formattedOverride, /unset SA_DEBUG_MCP_TOKEN/)
    assert.match(formattedOverride, /superagent login --hub http:\/\/127\.0\.0\.1:8787/)
    assert.ok(!formattedOverride.includes('mcp-debug-tok'))
    assert.ok(!formattedOverride.includes('saved-full-tok'))
  } finally {
    if (prevHub === undefined) delete process.env.SA_HUB
    else process.env.SA_HUB = prevHub
    if (prevToken === undefined) delete process.env.SA_TOKEN
    else process.env.SA_TOKEN = prevToken
    if (prevMcp === undefined) delete process.env.SA_DEBUG_MCP_TOKEN
    else process.env.SA_DEBUG_MCP_TOKEN = prevMcp
    if (prevCfg === undefined) delete process.env.SA_CLIENT_CONFIG
    else process.env.SA_CLIENT_CONFIG = prevCfg
  }
})

test('readHiddenInput masks TTY input, handles backspace/paste/Ctrl+C, and always restores raw mode', async () => {
  const createFakeTty = () => {
    const emitter = new EventEmitter()
    const rawTransitions: boolean[] = []
    let paused = false
    const stream = Object.assign(emitter, {
      isTTY: true,
      isRaw: false,
      setRawMode(mode: boolean) {
        this.isRaw = mode
        rawTransitions.push(mode)
      },
      resume() {
        paused = false
      },
      pause() {
        paused = true
      },
      isPaused: () => paused,
      rawTransitions,
    })
    return stream
  }

  // 1. Normal submit with backspace, Ctrl+U, bracketed paste, and no echo of secret chars.
  const tty1 = createFakeTty()
  let out1 = ''
  const p1 = readHiddenInput('Token: ', tty1, { write: (s) => (out1 += s) })
  tty1.emit('data', 'wrong\u0015')
  tty1.emit('data', '\x1b[200~my-secrx\u007fet-tok\x1b[201~\r')
  const val1 = await p1
  assert.equal(val1, 'my-secret-tok')
  assert.equal(out1, 'Token: \n')
  assert.ok(!out1.includes('my-secret-tok'))
  assert.deepEqual(tty1.rawTransitions, [true, false])
  assert.equal(tty1.isRaw, false)
  assert.equal(tty1.isPaused(), true)

  // 2. Ctrl+C returns null and restores raw mode.
  const tty2 = createFakeTty()
  let out2 = ''
  const p2 = readHiddenInput('Token: ', tty2, { write: (s) => (out2 += s) })
  tty2.emit('data', 'partial-secret\u0003')
  const val2 = await p2
  assert.equal(val2, null)
  assert.equal(out2, 'Token: \n')
  assert.ok(!out2.includes('partial-secret'))
  assert.deepEqual(tty2.rawTransitions, [true, false])
  assert.equal(tty2.isRaw, false)

  // 3. Stream error rejects and still restores raw mode.
  const tty3 = createFakeTty()
  const p3 = readHiddenInput('Token: ', tty3, { write: () => {} })
  tty3.emit('error', new Error('tty boom'))
  await assert.rejects(p3, /tty boom/)
  assert.deepEqual(tty3.rawTransitions, [true, false])
  assert.equal(tty3.isRaw, false)

  // 4. Split ANSI CSI bracketed paste markers and split UTF-8 bytes across chunks do not leak.
  const tty4 = createFakeTty()
  let out4 = ''
  const p4 = readHiddenInput('Token: ', tty4, { write: (s) => (out4 += s) })
  tty4.emit('data', Buffer.from('\x1b', 'utf8'))
  tty4.emit('data', Buffer.from('[20', 'utf8'))
  tty4.emit('data', Buffer.from([0x30, 0x7e, 0x61, 0xc3])) // "0~a" + first byte of "é"
  tty4.emit('data', Buffer.from([0xa9, 0x2d, 0x74, 0x6f, 0x6b, 0x1b, 0x5b])) // second byte of "é" + "-tok\x1b["
  tty4.emit('data', Buffer.from('201~\r', 'utf8'))
  const val4 = await p4
  assert.equal(val4, 'aé-tok')
  assert.equal(out4, 'Token: \n')
  assert.deepEqual(tty4.rawTransitions, [true, false])
  assert.equal(tty4.isRaw, false)
})

test('superagent serve reports EADDRINUSE with superagent daemon status guidance', async (t) => {
  const occupied = createServer()
  await new Promise<void>((r) => occupied.listen(0, r))
  t.after(async () => {
    await new Promise<void>((r) => occupied.close(() => r()))
  })
  const port = (occupied.address() as AddressInfo).port
  const hubDir = tempDir('sa-eaddrinuse-')
  writeFileSync(join(hubDir, 'hub.yaml'), `port: ${port}\n`)

  const res = await sa(['serve', '--dir', hubDir, '--port', String(port)], {
    SA_HUB: '',
    SA_TOKEN: '',
    SA_ADMIN: 'alice',
  })
  assert.equal(res.code, 1)
  assert.match(res.err, new RegExp(`port ${port} is already in use`))
  assert.match(res.err, /superagent daemon status/)
  assert.doesNotMatch(res.err, /'superagent status'/)
})

test('interactive superagent login on a real PTY hides token echo and saves login', async (t) => {
  const h = await clientHub(t)
  const cfgPath = join(tempDir('sa-pty-cfg-'), 'client.json')
  const pyScript = `
import os, pty, select, subprocess, sys, time
master, slave = pty.openpty()
env = dict(os.environ)
env["SA_CLIENT_CONFIG"] = sys.argv[3]
env.pop("SA_TOKEN", None)
env.pop("SA_HUB", None)
proc = subprocess.Popen(
  [sys.argv[1], "--no-warnings", sys.argv[2], "login", "--hub", sys.argv[4]],
  stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True,
)
os.close(slave)
buf = bytearray()
sent = False
deadline = time.time() + 10.0
while time.time() < deadline:
  r, _, _ = select.select([master], [], [], 0.1)
  if r:
    try:
      chunk = os.read(master, 4096)
    except OSError:
      break
    if not chunk:
      break
    buf.extend(chunk)
    if not sent and b"Token:" in buf:
      os.write(master, (sys.argv[5] + "\\r").encode())
      sent = True
  if proc.poll() is not None and not r:
    break
os.close(master)
rc = proc.wait(timeout=5)
sys.stdout.buffer.write(bytes(buf))
sys.exit(rc)
`
  const ptyResult = await new Promise<{ code: number; out: string; err: string }>((done) => {
    execFile(
      'python3',
      ['-c', pyScript, process.execPath, CLI, cfgPath, h.url, h.tokens.alice],
      (err, out, errOut) =>
        done({ code: err ? Number((err as { code?: number }).code ?? 1) : 0, out, err: errOut }),
    )
  })
  assert.equal(ptyResult.code, 0, ptyResult.out + ptyResult.err)
  assert.match(ptyResult.out, /Token:/)
  assert.match(ptyResult.out, /logged in to/)
  assert.ok(
    !ptyResult.out.includes(h.tokens.alice),
    `PTY output must not echo token: ${ptyResult.out}`,
  )
  const check = await sa(['whoami', '--json'], {
    SA_CLIENT_CONFIG: cfgPath,
    SA_HUB: '',
    SA_TOKEN: '',
  })
  assert.equal(check.code, 0, check.err)
  assert.equal(JSON.parse(check.out).login, 'alice')
})

test('superagent ask --wait and instruct --wait print handled_direct replies and exit 0', async (t) => {
  let replyText: string | undefined = 'Answered directly by the router.'
  let engineRef: { reply(threadId: string, text: string): unknown } | undefined
  const h = await clientHub(t, {
    overrides: {
      mainSession: {
        bind(engine) {
          engineRef = engine
        },
        async route(candidates) {
          for (const c of candidates) {
            if (replyText) engineRef?.reply(c.threadId, replyText)
          }
          return candidates.map((c) => ({
            triggerId: c.triggerId,
            decision: 'direct' as const,
            note: 'control_direct',
          }))
        },
      },
    },
  })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  const askRes = await sa(['ask', 'quick question', '--wait'], env)
  assert.equal(askRes.code, 0, askRes.err)
  assert.match(askRes.out, /router\s+Answered directly by the router\./)
  assert.doesNotMatch(askRes.err, /turned away/)

  const instructRes = await sa(['instruct', 'status check', '--wait'], env)
  assert.equal(instructRes.code, 0, instructRes.err)
  assert.match(instructRes.out, /router\s+Answered directly by the router\./)
  assert.doesNotMatch(instructRes.err, /turned away/)

  const jsonRes = await sa(['ask', 'quick json question', '--wait', '--json'], env)
  assert.equal(jsonRes.code, 0, jsonRes.err)
  const parsed = JSON.parse(jsonRes.out)
  assert.equal(parsed.settled, true)
  assert.equal(parsed.outcome, 'handled_direct')
  assert.equal(parsed.messages.length, 1)
  assert.equal(parsed.messages[0].body, 'Answered directly by the router.')

  // Direct reply with no conversation text exits 0 without printing an error.
  replyText = undefined
  const emptyRes = await sa(['ask', 'no text direct', '--wait'], env)
  assert.equal(emptyRes.code, 0, emptyRes.err)
  assert.equal(emptyRes.err, '')
})

test('superagent ask --wait and messages --follow stream live activity without altering --json output', async (t) => {
  let releaseSecondStep!: () => void
  const secondStepGate = new Promise<void>((r) => {
    releaseSecondStep = r
  })
  let runCount = 0
  const agent = new ScriptedAgent(() => {
    runCount++
    if (runCount === 1) {
      return [
        { type: 'tool', name: 'Read' },
        { type: 'report', status: 'progress', summary: 'Scanning repository files.' },
        { type: 'report', status: 'ready', summary: 'Finished scan.' },
      ]
    }
    return [
      { type: 'tool', name: 'Grep' },
      { type: 'report', status: 'progress', summary: 'Checking references.' },
      { type: 'report', status: 'ready', summary: 'Done checking.' },
    ]
  })
  const h = await clientHub(t, { agent })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  // Human-readable ask --wait streams activity lines.
  const askRes = await sa(['ask', 'scan repo', '--wait'], env)
  assert.equal(askRes.code, 0, askRes.err)
  assert.match(askRes.out, /\[tool\] Read/)
  assert.match(askRes.out, /\[text\] Scanning repository files\./)
  assert.match(askRes.out, /Finished scan\./)

  // --json ask --wait stays pure JSON without interleaved text lines or activityAfter side effects.
  const jsonRes = await sa(['ask', 'check refs', '--wait', '--json'], env)
  assert.equal(jsonRes.code, 0, jsonRes.err)
  const parsed = JSON.parse(jsonRes.out)
  assert.equal(parsed.settled, true)
  assert.equal(parsed.phase, 'ended')
  assert.equal('activityCursor' in parsed, false)
  assert.deepEqual(parsed.activity, [])

  // messages --follow streams new activity during a running ticket without altering --json output.
  const delayedAgent = new ScriptedAgent(() => [])
  delayedAgent.events = async function* () {
    yield { type: 'tool', name: 'Bash' }
    await secondStepGate
    yield { type: 'report', status: 'progress', summary: 'Running verification suite.' }
    yield { type: 'report', status: 'ready', summary: 'Verification passed.' }
  }
  const h2 = await clientHub(t, { agent: delayedAgent })
  const env2 = { SA_HUB: h2.url, SA_TOKEN: h2.tokens.alice }
  const started = await h2.call('/api/v1/ask', { text: 'run suite', requestId: 'r-act-follow-1' })
  assert.equal(started.status, 200)
  // Wait for ticket to exist.
  let ticketId = ''
  for (let i = 0; i < 50; i++) {
    const u = await h2.call('/api/v1/updates', {
      ref: started.body.triggerId,
      after: 0,
      waitMs: 50,
    })
    if (u.body.ticketId) {
      ticketId = u.body.ticketId
      break
    }
  }
  assert.match(ticketId, /^T-/)

  const startFollow = (args: string[]) => {
    const child = spawn(process.execPath, ['--no-warnings', CLI, ...args], {
      env: { ...process.env, SA_CLIENT_CONFIG: join(tempDir('sa-cfg-'), 'client.json'), ...env2 },
    })
    let out = ''
    let err = ''
    let attachedResolve!: () => void
    const attached = new Promise<void>((r) => {
      attachedResolve = r
    })
    child.stdout.on('data', (chunk: Buffer) => {
      out += chunk.toString('utf8')
      if (out.includes('On it')) attachedResolve()
    })
    child.stderr.on('data', (chunk: Buffer) => {
      err += chunk.toString('utf8')
    })
    const done = new Promise<{ code: number; out: string; err: string }>((resolve) => {
      child.on('close', (code) => resolve({ code: code ?? 1, out, err }))
    })
    return { attached, done }
  }

  const followProc = startFollow(['messages', ticketId, '--follow'])
  const followJsonProc = startFollow(['messages', ticketId, '--follow', '--json'])
  await Promise.all([followProc.attached, followJsonProc.attached])
  releaseSecondStep()

  const [followRes, followJsonRes] = await Promise.all([followProc.done, followJsonProc.done])
  assert.equal(followRes.code, 0, followRes.err)
  assert.match(followRes.out, /\[text\] Running verification suite\./)
  assert.match(followRes.out, /Verification passed\./)

  assert.equal(followJsonRes.code, 0, followJsonRes.err)
  const jsonLines = followJsonRes.out
    .trim()
    .split('\n')
    .filter(Boolean)
    .map((l) => JSON.parse(l) as { id: number; body: string; at: number })
  assert.ok(jsonLines.length >= 1)
  assert.ok(jsonLines.every((m) => typeof m.id === 'number' && typeof m.body === 'string'))
  assert.ok(jsonLines.some((m) => /Verification passed\./.test(m.body)))
})

test('superagent reply --wait and reopen --wait do not replay historical activity', async (t) => {
  let runCount = 0
  const agent = new ScriptedAgent(() => {
    runCount++
    if (runCount === 1) {
      return [
        { type: 'tool', name: 'Read' },
        { type: 'report', status: 'progress', summary: 'Initial scan progress.' },
        {
          type: 'report',
          status: 'waiting',
          summary: 'Need clarification.',
          question: 'Which file should I edit?',
        },
      ]
    }
    if (runCount === 2) {
      return [
        { type: 'tool', name: 'Edit' },
        { type: 'report', status: 'progress', summary: 'Applying reply edits.' },
        { type: 'report', status: 'ready', summary: 'Reply work done.' },
      ]
    }
    return [
      { type: 'tool', name: 'Bash' },
      { type: 'report', status: 'progress', summary: 'Running reopen check.' },
      { type: 'report', status: 'ready', summary: 'Reopen work done.' },
    ]
  })
  const h = await clientHub(t, { agent })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  const askRes = await sa(['ask', 'start multi-turn task', '--wait'], env)
  assert.equal(askRes.code, 0, askRes.err)
  const ticketMatch = askRes.out.match(/ticket (T-[a-z0-9]+)/i)
  assert.ok(ticketMatch, `expected ticket id in ask output: ${askRes.out}`)
  const ticketId = ticketMatch[1]
  assert.match(askRes.out, /\[tool\] Read/)
  assert.match(askRes.out, /\[text\] Initial scan progress\./)

  // reply --wait must only stream new activity from the reply turn, not replay Run 1.
  const replyRes = await sa(['reply', ticketId, 'edit app.ts', '--wait'], env)
  assert.equal(replyRes.code, 0, replyRes.err)
  assert.match(replyRes.out, /\[tool\] Edit/)
  assert.match(replyRes.out, /\[text\] Applying reply edits\./)
  assert.match(replyRes.out, /Reply work done\./)
  assert.doesNotMatch(replyRes.out, /\[tool\] Read/)
  assert.doesNotMatch(replyRes.out, /Initial scan progress\./)

  // reopen --wait must only stream new activity from the reopen turn, not replay Run 1 or Run 2.
  const reopenRes = await sa(['reopen', ticketId, 'verify build', '--wait'], env)
  assert.equal(reopenRes.code, 0, reopenRes.err)
  assert.match(reopenRes.out, /\[tool\] Bash/)
  assert.match(reopenRes.out, /\[text\] Running reopen check\./)
  assert.match(reopenRes.out, /Reopen work done\./)
  assert.doesNotMatch(reopenRes.out, /\[tool\] Read/)
  assert.doesNotMatch(reopenRes.out, /Initial scan progress\./)
  assert.doesNotMatch(reopenRes.out, /\[tool\] Edit/)
  assert.doesNotMatch(reopenRes.out, /Applying reply edits\./)
})

test('default --help lists 18 or fewer top-level commands with resource taxonomy and hides legacy aliases', async () => {
  const defaultVisible = Object.entries(COMMAND_REGISTRY).filter(
    ([, def]) => !def.hiddenInUsage && def.group !== 'advanced',
  )
  assert.ok(
    defaultVisible.length <= 18,
    `expected <= 18 default top-level commands, got ${defaultVisible.length}: ${defaultVisible.map(([k]) => k).join(', ')}`,
  )

  const top = await sa(['--help'])
  assert.equal(top.code, 0, top.err)
  for (const cmd of [
    'ask',
    'ticket',
    'plan',
    'question',
    'proposal',
    'status',
    'doctor',
    'integrations',
    'cron',
    'hooks',
  ]) {
    assert.match(top.out, new RegExp(`\\n  ${cmd}\\b`), `expected ${cmd} in default --help`)
  }
  assert.doesNotMatch(top.out, /\n  instruct\b/)
  assert.doesNotMatch(top.out, /\n  tickets\b/)
  assert.doesNotMatch(top.out, /\n  close\b/)
  assert.doesNotMatch(top.out, /\n  messages\b/)

  const all = await sa(['help', '--all'])
  assert.equal(all.code, 0, all.err)
  for (const cmd of [
    'trace',
    'why',
    'usage',
    'metrics',
    'pause',
    'resume',
    'user',
    'conversation',
  ]) {
    assert.match(all.out, new RegExp(`\\n  ${cmd}\\b`), `expected ${cmd} in help --all`)
  }
  assert.doesNotMatch(all.out, /\n  instruct\b/)
  assert.doesNotMatch(all.out, /\n  tickets\b/)

  // Cross-subcommand flag validation on new resource commands (explicit and omitted default subcommand).
  const badTicketFlag = await sa(['ticket', 'list', '--reason', 'nope'])
  assert.equal(badTicketFlag.code, 64)
  assert.match(badTicketFlag.err, /usage: superagent ticket list/)

  const badDefaultTicketFlag = await sa(['ticket', '--reason', 'nope'])
  assert.equal(badDefaultTicketFlag.code, 64)

  const badPlanFlag = await sa(['plan', 'show', '1', '--mode', 'backlog'])
  assert.equal(badPlanFlag.code, 64)
  assert.match(badPlanFlag.err, /usage: superagent plan show/)

  const badDefaultPlanFlag = await sa(['plan', '--mode', 'backlog'])
  assert.equal(badDefaultPlanFlag.code, 64)

  const badDefaultQuestionFlag = await sa(['question', '--option', 'a'])
  assert.equal(badDefaultQuestionFlag.code, 64)

  // Global --help still works on commands with a default subcommand.
  const ticketHelp = await sa(['ticket', '--help'])
  assert.equal(ticketHelp.code, 0, ticketHelp.err)
  assert.match(ticketHelp.out, /Subcommands:/)
})

test('superagent ticket subcommands and filters (--active, --project, --phase, --limit) work end to end', async (t) => {
  let firstCall = true
  const agent = new ScriptedAgent((ctx) => {
    if (ctx.resumeRef) {
      return [
        { type: 'text', text: 'x' },
        { type: 'report', status: 'ready', summary: 'Resumed and done' },
      ]
    }
    if (firstCall) {
      firstCall = false
      return [
        { type: 'text', text: 'x' },
        { type: 'report', status: 'waiting', summary: 'Need clarification' },
      ]
    }
    return [
      { type: 'text', text: 'x' },
      { type: 'report', status: 'ready', summary: 'Completed quickly' },
    ]
  })
  const h = await clientHub(t, { agent })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  // 1. Active ticket in scope "demo" (waiting -> person/answer).
  const t1Res = await sa(['ask', 'task one', '--scope', 'demo', '--wait', '--json'], env)
  assert.equal(t1Res.code, 0, t1Res.err)
  const t1Id = JSON.parse(t1Res.out).ticketId as string

  // 2. Ended ticket in scope "demo".
  const t2Res = await sa(['ask', 'task two', '--scope', 'demo', '--wait', '--json'], env)
  assert.equal(t2Res.code, 0, t2Res.err)
  const t2Id = JSON.parse(t2Res.out).ticketId as string

  // 3. Ended ticket in scope "other".
  const t3Res = await sa(['ask', 'task three', '--scope', 'other', '--wait', '--json'], env)
  assert.equal(t3Res.code, 0, t3Res.err)
  assert.ok(JSON.parse(t3Res.out).ticketId)

  // Independent read-only filter checks and invalid --limit check.
  const [activeDemo, endedDemo, limited, legacyFiltered, invalidLimit] = await Promise.all([
    sa(['ticket', 'list', '--active', '--project', 'demo', '--json'], env),
    sa(['ticket', 'list', '--phase', 'ended', '--project', 'demo', '--json'], env),
    sa(['ticket', 'list', '--limit', '2', '--json'], env),
    sa(['tickets', '--active', '--limit', '1', '--json'], env),
    sa(['ticket', 'list', '--limit', '0'], env),
  ])
  assert.equal(activeDemo.code, 0, activeDemo.err)
  const activeDemoList = JSON.parse(activeDemo.out) as { id: string; phase: string }[]
  assert.equal(activeDemoList.length, 1)
  assert.equal(activeDemoList[0].id, t1Id)
  assert.equal(activeDemoList[0].phase, 'person/answer')

  assert.equal(endedDemo.code, 0, endedDemo.err)
  const endedDemoList = JSON.parse(endedDemo.out) as { id: string }[]
  assert.equal(endedDemoList.length, 1)
  assert.equal(endedDemoList[0].id, t2Id)

  assert.equal(limited.code, 0, limited.err)
  assert.equal(JSON.parse(limited.out).length, 2)

  assert.equal(legacyFiltered.code, 0, legacyFiltered.err)
  assert.equal(JSON.parse(legacyFiltered.out)[0].id, t1Id)

  // Invalid --limit exits 64.
  assert.equal(invalidLimit.code, 64)
})

test('superagent ticket lifecycle subcommands (messages, reply, archive, unarchive) work end to end', async (t) => {
  let firstCall = true
  const agent = new ScriptedAgent((ctx) => {
    if (ctx.resumeRef) {
      return [
        { type: 'text', text: 'x' },
        { type: 'report', status: 'ready', summary: 'Resumed and done' },
      ]
    }
    if (firstCall) {
      firstCall = false
      return [
        { type: 'text', text: 'x' },
        { type: 'report', status: 'waiting', summary: 'Need clarification' },
      ]
    }
    return [
      { type: 'text', text: 'x' },
      { type: 'report', status: 'ready', summary: 'Completed quickly' },
    ]
  })
  const h = await clientHub(t, { agent })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  const t1Res = await sa(['ask', 'task one', '--scope', 'demo', '--wait', '--json'], env)
  assert.equal(t1Res.code, 0, t1Res.err)
  const t1Id = JSON.parse(t1Res.out).ticketId as string

  const t2Res = await sa(['ask', 'task two', '--scope', 'other', '--wait', '--json'], env)
  assert.equal(t2Res.code, 0, t2Res.err)
  const t2Id = JSON.parse(t2Res.out).ticketId as string

  // Ticket lifecycle subcommands: messages, reply, archive, unarchive.
  const msgs = await sa(['ticket', 'messages', t1Id, '--json'], env)
  assert.equal(msgs.code, 0, msgs.err)
  assert.ok(JSON.parse(msgs.out).length >= 1)

  const replied = await sa(['ticket', 'reply', t1Id, 'go ahead', '--wait', '--json'], env)
  assert.equal(replied.code, 0, replied.err)
  assert.equal(JSON.parse(replied.out).phase, 'ended')

  const archived = await sa(['ticket', 'archive', t2Id, '--reason', 'done', '--json'], env)
  assert.equal(archived.code, 0, archived.err)
  assert.equal(JSON.parse(archived.out).status, 'archived')

  const unarchived = await sa(['ticket', 'unarchive', t2Id, '--json'], env)
  assert.equal(unarchived.code, 0, unarchived.err)
  assert.equal(JSON.parse(unarchived.out).status, 'unarchived')
})

test('superagent plan list, show, execute, start-backlog, accept, and cancel work end to end', async (t) => {
  const h = await clientHub(t, {
    overrides: { planSessions: new ScriptedPlanSessions(() => {}) },
  })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  // Non-TTY empty lists match `tickets` behavior (empty stdout, exit 0).
  const [emptyPlans, emptyQuestions, emptyProposals] = await Promise.all([
    sa(['plan', 'list'], env),
    sa(['question', 'list'], env),
    sa(['proposal', 'list'], env),
  ])
  assert.equal(emptyPlans.code, 0, emptyPlans.err)
  assert.equal(emptyPlans.out, '')
  assert.equal(emptyQuestions.code, 0, emptyQuestions.err)
  assert.equal(emptyQuestions.out, '')
  assert.equal(emptyProposals.code, 0, emptyProposals.err)
  assert.equal(emptyProposals.out, '')

  // Create plan 1 via Hub API.
  const created1 = await h.call('/api/v1/plans/create', {
    title: 'Auth refactor',
    summary: 'Harden auth middleware',
    steps: [
      { stepKey: 'S1', title: 'Add token check' },
      { stepKey: 'S2', title: 'Add unit tests', dependsOn: ['S1'] },
    ],
  })
  assert.equal(created1.status, 200)
  const plan1Id = created1.body.plan.id as number

  // plan list & plan show (human & json)
  const [listHuman, listJson, show, showJson] = await Promise.all([
    sa(['plan', 'list'], env),
    sa(['plan', 'list', '--status', 'pending_review', '--json'], env),
    sa(['plan', 'show', String(plan1Id)], env),
    sa(['plan', 'show', `P-${plan1Id}`, '--json'], env),
  ])
  assert.equal(listHuman.code, 0, listHuman.err)
  assert.match(listHuman.out, /auth-refactor/)
  assert.match(listHuman.out, /pending_review/)

  assert.equal(listJson.code, 0, listJson.err)
  assert.equal(JSON.parse(listJson.out).length, 1)

  assert.equal(show.code, 0, show.err)
  assert.match(show.out, /Auth refactor/)
  assert.match(show.out, /S1/)
  assert.match(show.out, /S2/)

  assert.equal(showJson.code, 0, showJson.err)
  assert.equal(JSON.parse(showJson.out).id, plan1Id)

  // plan execute --mode backlog -> plan start-backlog -> plan cancel
  const execBacklog = await sa(
    ['plan', 'execute', String(plan1Id), '--mode', 'backlog', '--json'],
    env,
  )
  assert.equal(execBacklog.code, 0, execBacklog.err)
  const execData = JSON.parse(execBacklog.out)
  assert.equal(execData.createdTicketIds.length, 2)
  assert.equal(execData.backlogTicketIds.length, 2)

  const started = await sa(['plan', 'start-backlog', String(plan1Id), '--json'], env)
  assert.equal(started.code, 0, started.err)
  assert.ok(JSON.parse(started.out).startedTicketIds.length >= 1)

  const cancelled = await sa(
    [
      'plan',
      'cancel',
      String(plan1Id),
      '--reason',
      'superseded',
      '--stop-running',
      '--yes',
      '--json',
    ],
    env,
  )
  assert.equal(cancelled.code, 0, cancelled.err)
  assert.equal(JSON.parse(cancelled.out).plan.status, 'cancelled')

  // Create plan 2, execute auto, and accept once done.
  const created2 = await h.call('/api/v1/plans/create', {
    title: 'Quick docs update',
    steps: [{ stepKey: 'S1', title: 'Update README' }],
  })
  assert.equal(created2.status, 200)
  const plan2Id = created2.body.plan.id as number

  const execAuto = await sa(['plan', 'execute', String(plan2Id), '--json'], env)
  assert.equal(execAuto.code, 0, execAuto.err)
  assert.equal(JSON.parse(execAuto.out).startedTicketIds.length, 1)

  // Wait briefly for the scripted agent to finish the single step.
  const deadline = Date.now() + 5_000
  while (Date.now() < deadline) {
    const detail = await h.call('/api/v1/plans/detail', { planId: plan2Id })
    if (detail.body.plan.completedTaskCount === 1) break
    await new Promise((r) => setTimeout(r, 40))
  }

  const accepted = await sa(['plan', 'accept', String(plan2Id), '--json'], env)
  assert.equal(accepted.code, 0, accepted.err)
  assert.equal(JSON.parse(accepted.out).plan.status, 'completed')
})

test('superagent ask --plan, --to plan:<id>, and --main-session route cleanly and reject incompatible flags', async (t) => {
  const h = await clientHub(t, {
    overrides: { planSessions: new ScriptedPlanSessions(() => {}) },
  })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  const created = await h.call('/api/v1/plans/create', {
    title: 'Plan routing test',
    steps: [{ stepKey: 'S1', title: 'Update README' }],
  })
  assert.equal(created.status, 200)
  const planId = created.body.plan.id as number

  // ask --plan <id> / P-<id> and ask --to plan:<id> route to the plan session.
  const planMsgJson = await sa(
    ['ask', 'split step S2 into two tasks', '--plan', String(planId), '--json'],
    env,
  )
  assert.equal(planMsgJson.code, 0, planMsgJson.err)
  const planMsgData = JSON.parse(planMsgJson.out) as {
    ok: boolean
    planId: number
    routedTo: string
    messageId: number
  }
  assert.equal(planMsgData.ok, true)
  assert.equal(planMsgData.planId, planId)
  assert.equal(planMsgData.routedTo, 'plan_session')
  assert.ok(planMsgData.messageId > 0)

  const planMsgHuman = await sa(['ask', 'clarify step S1', '--plan', `P-${planId}`], env)
  assert.equal(planMsgHuman.code, 0, planMsgHuman.err)
  assert.match(planMsgHuman.out, new RegExp(`plan:${planId}\\s+sent`))

  const toPlanJson = await sa(
    ['ask', 'review plan details', '--to', `plan:${planId}`, '--json'],
    env,
  )
  assert.equal(toPlanJson.code, 0, toPlanJson.err)
  assert.equal(JSON.parse(toPlanJson.out).routedTo, 'plan_session')
  assert.equal(JSON.parse(toPlanJson.out).planId, planId)

  // Incompatible flags on ask --plan / --to plan:<id> and conflicting --plan + --to exit 64.
  const badArgSets = [
    ['ask', 'hi', '--plan', String(planId), '--wait'],
    ['ask', 'hi', '--plan', String(planId), '--timeout', '30s'],
    ['ask', 'hi', '--plan', String(planId), '--scope', 'demo'],
    ['ask', 'hi', '--plan', String(planId), '--main-session'],
    ['ask', 'hi', '--to', `plan:${planId}`, '--wait'],
    ['ask', 'hi', '--to', `plan:${planId}`, '--timeout', '30s'],
    ['ask', 'hi', '--to', `plan:${planId}`, '--scope', 'demo'],
    ['ask', 'hi', '--to', `plan:${planId}`, '--main-session'],
    ['ask', 'hi', '--plan', String(planId), '--to', 'plan:1'],
  ]
  const badResults = await Promise.all(badArgSets.map((badArgs) => sa(badArgs, env)))
  for (let i = 0; i < badArgSets.length; i++) {
    assert.equal(
      badResults[i].code,
      64,
      `expected exit 64 for ${badArgSets[i].join(' ')}, got ${badResults[i].code}`,
    )
  }

  // ask --main-session routes through instruct cleanly.
  const mainAsk = await sa(['ask', 'hello main session', '--main-session', '--json'], env)
  assert.equal(mainAsk.code, 0, mainAsk.err)
  assert.ok(JSON.parse(mainAsk.out).triggerId)
})

test('superagent question list, answer (flags, JSON, non-TTY fail-fast, interactive helper), and dismiss work end to end', async (t) => {
  let boundEngine!: SessionEngine
  const mainSession: MainSession = {
    bind(e) {
      boundEngine = e
    },
    async route(candidates: Candidate[]): Promise<Route[]> {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'direct' as const }))
    },
  }
  const h = await clientHub(t, { overrides: { mainSession } })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  // Seed a trigger so we can raise questions from the bound router engine.
  const askRes = await h.call('/api/v1/ask', { text: 'deploy release', requestId: 'q-req-1' })
  assert.equal(askRes.status, 200)
  const triggerId = askRes.body.triggerId as string

  const q1 = boundEngine.askUserQuestion!({
    triggerId,
    title: 'Choose deployment target',
    questions: [
      {
        id: 'env',
        prompt: 'Which environment?',
        options: [
          { key: 'staging', label: 'Staging' },
          { key: 'prod', label: 'Production' },
        ],
      },
    ],
  })
  assert.equal(q1.ok, true)
  const q1Id = q1.ok ? q1.questionId : ''

  const q2 = boundEngine.askUserQuestion!({
    triggerId,
    title: 'Second question to dismiss',
    questions: [{ id: 'confirm', prompt: 'Proceed?' }],
  })
  assert.equal(q2.ok, true)
  const q2Id = q2.ok ? q2.questionId : ''

  // Seed > 50 historical dismissed questions so q1 falls outside the default limit=50 window.
  for (let i = 0; i < 55; i++) {
    const hist = boundEngine.askUserQuestion!({
      triggerId,
      title: `Historical question ${i}`,
      questions: [{ id: 'ack', prompt: 'Ack?' }],
    })
    assert.equal(hist.ok, true)
    if (hist.ok) {
      const d = await h.call('/api/v1/questions/dismiss', { questionId: hist.questionId })
      assert.equal(d.status, 200)
    }
  }

  // Independent read-only question list & non-TTY fail-fast checks.
  const [byPlan, badPlanFilter, list, nonTtyFail] = await Promise.all([
    sa(['question', 'list', '--plan', 'P-1', '--json'], env),
    sa(['question', 'list', '--plan', 'not-a-plan'], env),
    sa(['question', 'list', '--status', 'pending'], env),
    sa(['question', 'answer', q1Id], env),
  ])
  assert.equal(byPlan.code, 0, byPlan.err)
  assert.ok(Array.isArray(JSON.parse(byPlan.out)))
  assert.equal(badPlanFilter.code, 64)

  assert.equal(list.code, 0, list.err)
  assert.ok(list.out.includes(q1Id))
  assert.match(list.out, /Which environment\?/)
  assert.match(list.out, /staging/)

  // Non-TTY answer without flags must fail fast with exit 64.
  assert.equal(nonTtyFail.code, 64)
  assert.match(nonTtyFail.err, /not a TTY/i)

  // Answer q1 non-interactively via --option (must find q1 despite >50 newer dismissed questions).
  const answered = await sa(['question', 'answer', q1Id, '--option', 'staging', '--json'], env)
  assert.equal(answered.code, 0, answered.err)
  assert.equal(JSON.parse(answered.out).question.status, 'answered')

  // Interactive PTY Ctrl+C (SIGINT) during `question answer` exits 130 cleanly.
  const ctrlCResult = await new Promise<{ code: number; out: string }>((done) => {
    const pyScript = `
import os, pty, select, subprocess, sys, time
master, slave = pty.openpty()
env = dict(os.environ)
env["SA_HUB"] = sys.argv[3]
env["SA_TOKEN"] = sys.argv[4]
proc = subprocess.Popen(
  [sys.argv[1], "--no-warnings", sys.argv[2], "question", "answer", sys.argv[5]],
  stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True,
)
os.close(slave)
buf = bytearray()
sent = False
deadline = time.time() + 10.0
while time.time() < deadline:
  r, _, _ = select.select([master], [], [], 0.1)
  if r:
    try:
      chunk = os.read(master, 4096)
    except OSError:
      break
    if not chunk:
      break
    buf.extend(chunk)
    if not sent and b"Answer:" in buf:
      sent = True
      os.write(master, b"\\x03")
  if proc.poll() is not None and not r:
    break
os.close(master)
rc = proc.wait(timeout=5)
import json
sys.stdout.write(json.dumps({"code": rc, "out": buf.decode("utf-8", "replace")}))
`
    execFile(
      'python3',
      ['-c', pyScript, process.execPath, CLI, h.url, h.tokens.alice, q2Id],
      (err, out) => {
        if (err && !out) done({ code: 1, out: String(err) })
        else done(JSON.parse(out) as { code: number; out: string })
      },
    )
  })
  assert.equal(ctrlCResult.code, 130, `expected exit 130 on Ctrl+C, got: ${ctrlCResult.out}`)

  // Dismiss q2.
  const dismissed = await sa(['question', 'dismiss', q2Id, '--json'], env)
  assert.equal(dismissed.code, 0, dismissed.err)
  assert.equal(JSON.parse(dismissed.out).question.status, 'dismissed')

  // Unit test interactive question answer parsing & prompting helper (including empty-Enter re-prompt and EOF).
  assert.deepEqual(
    resolveInteractiveAnswer(
      {
        id: 'env',
        prompt: 'Pick',
        multiSelect: true,
        options: [
          { key: 'staging', label: 'Staging' },
          { key: 'prod', label: 'Prod' },
        ],
      },
      '1, prod',
    ),
    { questionId: 'env', selectedKeys: ['staging', 'prod'] },
  )

  const { PassThrough } = await import('node:stream')
  const fakeIn = new PassThrough()
  const fakeOut = new PassThrough()
  let promptOut = ''
  let sentSecond = false
  fakeOut.on('data', (c) => {
    promptOut += c.toString()
    if (!sentSecond && promptOut.includes('Please enter an answer')) {
      sentSecond = true
      setImmediate(() => fakeIn.write('2\n'))
    }
  })
  const promptPromise = promptQuestionAnswers(
    {
      questionId: 'Q-test',
      title: 'Deploy check',
      status: 'pending',
      questions: [
        {
          id: 'env',
          prompt: 'Pick env',
          options: [
            { key: 'a', label: 'Alpha' },
            { key: 'b', label: 'Beta' },
          ],
        },
      ],
    },
    fakeIn,
    fakeOut,
  )
  // Empty Enter re-prompts gracefully instead of throwing UsageError.
  fakeIn.write('\n')
  const interactiveAnswers = await promptPromise
  assert.deepEqual(interactiveAnswers, [{ questionId: 'env', selectedKeys: ['b'] }])
  assert.match(promptOut, /Deploy check/)
  assert.match(promptOut, /Beta/)
  assert.match(promptOut, /Please enter an answer/i)

  // EOF throws PromptInterruptedError (exit 130).
  const eofIn = new PassThrough()
  const eofOut = new PassThrough()
  const eofPromise = promptQuestionAnswers(
    {
      questionId: 'Q-eof',
      status: 'pending',
      questions: [{ id: 'q1', prompt: 'Say something' }],
    },
    eofIn,
    eofOut,
  )
  eofIn.end('')
  await assert.rejects(
    eofPromise,
    (err) => err instanceof PromptInterruptedError && err.exitCode === 130,
  )
})

test('superagent proposal list, confirm, and cancel work end to end', async (t) => {
  let boundEngine!: SessionEngine
  let p1Id = ''
  let p2Id = ''
  let resolveReady!: () => void
  const ready = new Promise<void>((r) => (resolveReady = r))
  const mainSession: MainSession = {
    bind(e) {
      boundEngine = e
    },
    async route(candidates: Candidate[]): Promise<Route[]> {
      for (const c of candidates) {
        if (!p1Id) {
          const p1 = await boundEngine.control!.settings(c.triggerId, {
            action: 'pause',
            reason: 'maintenance-1',
          })
          assert.equal(p1.ok, true, JSON.stringify(p1))
          assert.equal(p1.status, 'proposal_created')
          p1Id = (p1.proposal as { proposalId: string }).proposalId

          const p2 = await boundEngine.control!.settings(c.triggerId, {
            action: 'pause',
            reason: 'maintenance-2',
          })
          assert.equal(p2.ok, true, JSON.stringify(p2))
          assert.equal(p2.status, 'proposal_created')
          p2Id = (p2.proposal as { proposalId: string }).proposalId
          resolveReady()
        }
      }
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'direct' as const }))
    },
  }
  const h = await clientHub(t, { overrides: { mainSession } })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  // Seed a GUI trigger so mainSession.route creates two L2 pause proposals while queued.
  const askRes = await h.call('/api/v1/instruct', {
    text: 'pause for maintenance',
    requestId: 'p-req-1',
  })
  assert.equal(askRes.status, 200)
  await ready

  // proposal list --status pending
  const listHuman = await sa(['proposal', 'list', '--status', 'pending'], env)
  assert.equal(listHuman.code, 0, listHuman.err)
  assert.ok(listHuman.out.includes(p1Id))
  assert.ok(listHuman.out.includes(p2Id))

  const listJson = await sa(['proposal', 'list', '--status', 'pending', '--json'], env)
  assert.equal(listJson.code, 0, listJson.err)
  assert.equal(JSON.parse(listJson.out).length, 2)

  // proposal confirm p1 -> applies pause
  const confirmed = await sa(['proposal', 'confirm', p1Id, '--json'], env)
  assert.equal(confirmed.code, 0, confirmed.err)
  assert.equal(JSON.parse(confirmed.out).proposal.status, 'applied')

  // proposal cancel p2 -> rejects proposal
  const cancelled = await sa(['proposal', 'cancel', p2Id, '--json'], env)
  assert.equal(cancelled.code, 0, cancelled.err)
  assert.equal(JSON.parse(cancelled.out).proposal.status, 'rejected')
})

test('legacy compatibility aliases work silently in non-TTY/--json and hint on stderr only in TTY mode', async (t) => {
  const h = await clientHub(t)
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  // Non-TTY legacy invocations emit no deprecation warning on stdout or stderr.
  const inst = await sa(['instruct', 'check status', '--json'], env)
  assert.equal(inst.code, 0, inst.err)
  assert.equal(inst.err, '')
  assert.ok(JSON.parse(inst.out).triggerId)

  const conv = await sa(['conversation', '--json'], env)
  assert.equal(conv.code, 0, conv.err)
  assert.equal(conv.err, '')
  assert.ok(Array.isArray(JSON.parse(conv.out)))

  const tix = await sa(['tickets', '--json'], env)
  assert.equal(tix.code, 0, tix.err)
  assert.equal(tix.err, '')
  assert.ok(Array.isArray(JSON.parse(tix.out)))

  // Real PTY test: stderr is a TTY -> deprecation hint appears without --json, suppressed with --json.
  const runInPty = (cliArgs: string[]) =>
    new Promise<{ code: number; stdout: string; stderr: string }>((done) => {
      const pyScript = `
import os, pty, select, subprocess, sys, time
out_m, out_s = pty.openpty()
err_m, err_s = pty.openpty()
env = dict(os.environ)
env["SA_HUB"] = sys.argv[3]
env["SA_TOKEN"] = sys.argv[4]
proc = subprocess.Popen(
  [sys.argv[1], "--no-warnings", sys.argv[2], *sys.argv[5:]],
  stdin=subprocess.DEVNULL, stdout=out_s, stderr=err_s, env=env, close_fds=True,
)
os.close(out_s)
os.close(err_s)
out_buf = bytearray()
err_buf = bytearray()
open_fds = {out_m: out_buf, err_m: err_buf}
deadline = time.time() + 10.0
while open_fds and time.time() < deadline:
  r, _, _ = select.select(list(open_fds.keys()), [], [], 0.1)
  for fd in r:
    try:
      chunk = os.read(fd, 4096)
    except OSError:
      chunk = b""
    if not chunk:
      os.close(fd)
      del open_fds[fd]
    else:
      open_fds[fd].extend(chunk)
  if proc.poll() is not None and not r:
    break
for fd in list(open_fds.keys()):
  os.close(fd)
rc = proc.wait(timeout=5)
import json
sys.stdout.write(json.dumps({"code": rc, "stdout": out_buf.decode("utf-8", "replace"), "stderr": err_buf.decode("utf-8", "replace")}))
`
      execFile(
        'python3',
        ['-c', pyScript, process.execPath, CLI, h.url, h.tokens.alice, ...cliArgs],
        (err, out) => {
          if (err && !out) done({ code: 1, stdout: '', stderr: String(err) })
          else done(JSON.parse(out) as { code: number; stdout: string; stderr: string })
        },
      )
    })

  const ttyHuman = await runInPty(['tickets'])
  assert.equal(ttyHuman.code, 0, ttyHuman.stderr)
  assert.match(ttyHuman.stderr, /deprecated.*superagent ticket list/i)
  assert.doesNotMatch(ttyHuman.stdout, /deprecated/i)

  const ttyJson = await runInPty(['tickets', '--json'])
  assert.equal(ttyJson.code, 0, ttyJson.stderr)
  assert.doesNotMatch(ttyJson.stderr, /deprecated/i)
  assert.ok(Array.isArray(JSON.parse(ttyJson.stdout)))
})

function saWithStdin(
  args: string[],
  stdinText: string,
  env: Record<string, string> = {},
): Promise<{ code: number; out: string; err: string }> {
  return new Promise((done) => {
    const child = spawn(process.execPath, ['--no-warnings', CLI, ...args], {
      env: { ...process.env, SA_CLIENT_CONFIG: join(tempDir('sa-cfg-'), 'client.json'), ...env },
      stdio: ['pipe', 'pipe', 'pipe'],
    })
    let out = ''
    let err = ''
    child.stdout.setEncoding('utf8')
    child.stderr.setEncoding('utf8')
    child.stdout.on('data', (c: string) => (out += c))
    child.stderr.on('data', (c: string) => (err += c))
    child.on('close', (code) => done({ code: code ?? 1, out, err }))
    child.stdin.end(stdinText)
  })
}

test('ask and reply support piped stdin (standalone and combined), empty-pipe UsageError, repeatable --file, and --role', async (t) => {
  const workDir = tempDir('sa-cli-files-')
  const fileA = join(workDir, 'a.txt')
  const fileB = join(workDir, 'b.txt')
  const missingFile = join(workDir, 'missing.txt')
  writeFileSync(fileA, 'alpha file content')
  writeFileSync(fileB, 'beta file content')

  let turn = 0
  const agent = new ScriptedAgent((ctx) => {
    turn++
    if (!ctx.resumeRef && turn === 2) {
      return [
        { type: 'text', text: 'x' },
        { type: 'report', status: 'waiting', summary: 'Need reply details?' },
      ]
    }
    return [
      { type: 'text', text: 'x' },
      { type: 'report', status: 'ready', summary: `Done turn ${turn}` },
    ]
  })
  const h = await clientHub(t, {
    agent,
    overrides: {
      roles: [
        {
          name: 'eng',
          prompt: 'Engineer',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-sonnet-4-5',
          },
          workers: ['default'],
          collaboration: 'solo',
        },
        {
          name: 'reviewer',
          prompt: 'Reviewer',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-sonnet-4-5',
          },
          workers: ['default'],
          collaboration: 'solo',
        },
      ],
    },
  })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  // 1. Empty piped stdin with no positional text exits 64 (UsageError) without hanging.
  const emptyAsk = await saWithStdin(['ask'], '   \n', env)
  assert.equal(emptyAsk.code, 64)
  assert.match(emptyAsk.err, /superagent ask <task\.\.\.>/)

  // 2. Standalone piped stdin + repeatable --file + --role on ask.
  const pipedAsk = await saWithStdin(
    ['ask', '--file', fileA, '--file', missingFile, '--role', 'eng', '--wait', '--json'],
    'inspect piped payload\n',
    env,
  )
  assert.equal(pipedAsk.code, 0, pipedAsk.err)
  assert.match(pipedAsk.err, /warning:.*missing\.txt/)
  const ask1Id = JSON.parse(pipedAsk.out).ticketId as string
  const ask1Msgs = await h.call('/api/v1/messages', { ticketId: ask1Id })
  assert.equal(ask1Msgs.body.inputs[0].text, 'inspect piped payload')
  assert.equal(h.hub.ticket(ask1Id)?.role, 'eng')

  // 3. Combined positional prompt + piped stdin on ask (positional first, blank line, piped stdin).
  const combinedAsk = await saWithStdin(
    ['ask', 'explain this trace', '--wait', '--json'],
    'Error: boom at line 42\n',
    env,
  )
  assert.equal(combinedAsk.code, 0, combinedAsk.err)
  const ask2Id = JSON.parse(combinedAsk.out).ticketId as string
  const ask2Msgs = await h.call('/api/v1/messages', { ticketId: ask2Id })
  assert.equal(ask2Msgs.body.inputs[0].text, 'explain this trace\n\nError: boom at line 42')

  // 4. Empty piped stdin on reply exits 64.
  const emptyReply = await saWithStdin(['ticket', 'reply', ask2Id], '', env)
  assert.equal(emptyReply.code, 64)
  assert.match(emptyReply.err, /superagent ticket reply <ticket> <text\.\.\.>/)

  // 5. Combined positional + piped stdin + --file + --role on reply.
  const pipedReply = await saWithStdin(
    ['ticket', 'reply', ask2Id, 'follow up', '--file', fileB, '--role', 'reviewer', '--wait'],
    'extra reply context',
    env,
  )
  assert.equal(pipedReply.code, 0, pipedReply.err)
  const ask2MsgsAfter = await h.call('/api/v1/messages', { ticketId: ask2Id })
  assert.equal(ask2MsgsAfter.body.inputs.at(-1).text, 'follow up\n\nextra reply context')

  // 6. Unknown --role on reply returns error (exit 1).
  const badRoleReply = await sa(['reply', ask2Id, 'hello', '--role', 'nonexistent'], env)
  assert.equal(badRoleReply.code, 1)
  assert.match(badRoleReply.err, /unknown role nonexistent/)
})

test('superagent ticket list --search and non-admin scoping, plus superagent deliverables [ticket]', async (t) => {
  let callCount = 0
  const agent = new ScriptedAgent(() => {
    callCount++
    if (callCount === 1) {
      return [
        { type: 'text', text: 'x' },
        {
          type: 'report',
          status: 'ready',
          summary: 'Exported CSV',
          pr: 'https://github.com/acme/app/pull/77',
          deliverable: {
            title: 'CSV Export Guide',
            body: 'Documentation for CSV export',
            links: ['https://example.com/csv-guide'],
          },
        },
      ]
    }
    return [
      { type: 'text', text: 'x' },
      {
        type: 'report',
        status: 'ready',
        summary: 'Fixed auth bug',
        deliverable: {
          title: 'Auth Postmortem',
          body: 'Root cause of token expiry',
        },
      },
    ]
  })
  const h = await clientHub(t, {
    agent,
    overrides: {
      roles: [
        {
          name: 'eng',
          prompt: 'Engineer',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-sonnet-4-5',
          },
          workers: ['default'],
          collaboration: 'solo',
        },
        {
          name: 'docs',
          prompt: 'Docs',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-sonnet-4-5',
          },
          workers: ['default'],
          collaboration: 'solo',
        },
      ],
    },
  })
  const aliceEnv = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }
  const bobEnv = { SA_HUB: h.url, SA_TOKEN: h.tokens.bob }

  const t1Res = await sa(
    ['ask', 'export csv report', '--scope', 'analytics', '--role', 'docs', '--wait', '--json'],
    aliceEnv,
  )
  assert.equal(t1Res.code, 0, t1Res.err)
  const t1Id = JSON.parse(t1Res.out).ticketId as string

  const t2Res = await sa(
    ['ask', 'fix auth token expiry', '--scope', 'backend', '--role', 'eng', '--wait', '--json'],
    aliceEnv,
  )
  assert.equal(t2Res.code, 0, t2Res.err)
  const t2Id = JSON.parse(t2Res.out).ticketId as string

  // --search filters server-side across title / id / shortName.
  const searched = await sa(['ticket', 'list', '--search', 'CSV', '--json'], aliceEnv)
  assert.equal(searched.code, 0, searched.err)
  const searchedList = JSON.parse(searched.out) as { id: string }[]
  assert.deepEqual(
    searchedList.map((x) => x.id),
    [t1Id],
  )

  // Non-admin user cannot see alice's tickets even with filters.
  const bobTickets = await sa(['tickets', '--phase', 'ended', '--search', 'csv', '--json'], bobEnv)
  assert.equal(bobTickets.code, 0, bobTickets.err)
  assert.deepEqual(JSON.parse(bobTickets.out), [])

  // deliverables: JSON mode with positional ticket ID.
  const delivByTicket = await sa(['deliverables', t1Id, '--json'], aliceEnv)
  assert.equal(delivByTicket.code, 0, delivByTicket.err)
  const delivItems = JSON.parse(delivByTicket.out) as {
    ticketId: string
    title?: string
    pr?: string
    role?: string
  }[]
  assert.equal(delivItems.length, 1)
  assert.equal(delivItems[0].ticketId, t1Id)
  assert.equal(delivItems[0].title, 'CSV Export Guide')
  assert.equal(delivItems[0].pr, 'https://github.com/acme/app/pull/77')

  // deliverables: human-readable mode with --query and --limit.
  const delivHuman = await sa(['deliverables', '--query', 'Postmortem', '--limit', '1'], aliceEnv)
  assert.equal(delivHuman.code, 0, delivHuman.err)
  assert.match(delivHuman.out, new RegExp(t2Id))
  assert.match(delivHuman.out, /title=Auth Postmortem/)

  // deliverables: --role filter and non-admin scoping.
  const delivRole = await sa(['deliverables', '--role', 'docs', '--json'], aliceEnv)
  assert.equal(delivRole.code, 0, delivRole.err)
  assert.deepEqual(
    (JSON.parse(delivRole.out) as { ticketId: string }[]).map((d) => d.ticketId),
    [t1Id],
  )

  const bobDeliv = await sa(['deliverables', '--json'], bobEnv)
  assert.equal(bobDeliv.code, 0, bobDeliv.err)
  assert.deepEqual(JSON.parse(bobDeliv.out), [])

  // deliverables: invalid --limit exits 64.
  const badDelivLimit = await sa(['deliverables', '--limit', '0'], aliceEnv)
  assert.equal(badDelivLimit.code, 64)
})

test('superagent retry and ticket retry parse --fresh, --profile, --wait, and --timeout and follow updates with --wait', async (t) => {
  assert.deepEqual(Object.keys(COMMAND_REGISTRY.retry.options).sort(), [
    'fresh',
    'profile',
    'timeout',
    'wait',
  ])
  assert.deepEqual([...(COMMAND_REGISTRY.ticket.subcommands?.retry?.optionNames ?? [])].sort(), [
    'fresh',
    'profile',
    'timeout',
    'wait',
  ])
  assert.match(commandUsage('retry'), /--fresh/)
  assert.match(commandUsage('retry'), /--profile/)
  assert.match(commandUsage('retry'), /--wait/)
  assert.match(commandUsage('retry'), /--timeout/)

  const agent = new ScriptedAgent((_ctx, n) =>
    n === 1
      ? [
          { type: 'text', text: 'stale-activity-from-run-1' },
          { type: 'error', message: 'env broken', kind: 'environment' },
        ]
      : [
          { type: 'text', text: 'fresh-activity-from-run-2' },
          { type: 'report', status: 'ready', summary: 'Fresh retry succeeded' },
        ],
  )
  const h = await clientHub(t, { agent })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  const asked = await sa(['ask', 'fix quota handling', '--wait'], env)
  const ticket = /T-[0-9a-f]{8}/.exec(asked.out)![0]

  // Unknown profile maps to HTTP 400.
  const bad = await sa(['ticket', 'retry', ticket, '--profile', 'nonexistent-profile'], env)
  assert.equal(bad.code, 1)
  assert.match(bad.err, /unknown executor profile: nonexistent-profile/)

  // Retry with --fresh --wait omits resumeRef, follows updates from returned cursor/activityCursor,
  // does not replay historical activity from run 1, and exits 0.
  const retried = await sa(['retry', ticket, '--fresh', '--wait', '--timeout', '30'], env)
  assert.equal(retried.code, 0, retried.err)
  assert.doesNotMatch(retried.out, /stale-activity-from-run-1/)
  assert.match(retried.out, /fresh-activity-from-run-2/)
  assert.match(retried.out, /Fresh retry succeeded/)
  assert.match(retried.out, /\bended\b/)
  assert.equal(agent.starts.length, 2)
  assert.equal(agent.starts[1].resumeRef, undefined)
})
