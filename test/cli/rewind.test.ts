import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile, execFileSync } from 'node:child_process'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { ScriptedAgent } from '../support/fakes.ts'
import { clientHub } from '../support/client-hub.ts'
import { tempDir } from '../support/tmp.ts'

const CLI = resolve(import.meta.dirname, '../../clients/cli/main.ts')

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

function initRepo(prefix: string): string {
  const dir = tempDir(prefix)
  execFileSync('git', ['-C', dir, 'init'])
  execFileSync('git', ['-C', dir, 'config', 'user.email', 'dev@example.com'])
  execFileSync('git', ['-C', dir, 'config', 'user.name', 'Dev'])
  writeFileSync(join(dir, 'main.txt'), 'original\n')
  execFileSync('git', ['-C', dir, 'add', '-A'])
  execFileSync('git', ['-C', dir, 'commit', '-m', 'init'])
  return dir
}

test('superagent checkpoints and rewind list checkpoints and restore a Git workspace', async (t) => {
  const repo = initRepo('sa-cli-cp-')
  const agent = new ScriptedAgent((ctx) => {
    writeFileSync(join(ctx.dir, 'main.txt'), 'modified-by-agent\n')
    writeFileSync(join(ctx.dir, 'extra.txt'), 'extra\n')
    return [{ type: 'report', status: 'ready', summary: 'Edited main.txt' }]
  })

  const h = await clientHub(t, {
    agent,
    overrides: { projects: [{ name: 'repo', kind: 'local', path: repo }] },
  })
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  const asked = await sa(['ask', '@repo edit main.txt', '--wait'], env)
  assert.equal(asked.code, 0, asked.err)
  const ticketId = /T-[0-9a-f]{8}/.exec(asked.out)![0]
  const workDir = agent.starts[0].dir
  assert.equal(readFileSync(join(workDir, 'main.txt'), 'utf8'), 'modified-by-agent\n')
  assert.equal(existsSync(join(workDir, 'extra.txt')), true)
  assert.equal(readFileSync(join(repo, 'main.txt'), 'utf8'), 'original\n')

  const listed = await sa(['checkpoints', ticketId, '--json'], env)
  assert.equal(listed.code, 0, listed.err)
  const parsed = JSON.parse(listed.out) as {
    isGitWorkspace: boolean
    checkpoints: {
      id: string
      kind: string
      filesChanged?: boolean
      changedFileCount?: number
      promptSnippet?: string
    }[]
  }
  assert.equal(parsed.isGitWorkspace, true)
  assert.equal(parsed.checkpoints.length, 1)
  assert.equal(parsed.checkpoints[0].filesChanged, true)
  assert.equal(parsed.checkpoints[0].changedFileCount, 2)
  assert.match(parsed.checkpoints[0].promptSnippet ?? '', /edit main\.txt/)

  const [listedHuman, diffJsonRes, diffHuman, diffByPrefix, diffNotFound, diffEmptyArg] =
    await Promise.all([
      sa(['checkpoints', ticketId], env),
      sa(['checkpoints', ticketId, '--diff', parsed.checkpoints[0].id, '--json'], env),
      sa(['checkpoints', ticketId, '--diff', parsed.checkpoints[0].id], env),
      sa(['checkpoints', ticketId, '--diff', parsed.checkpoints[0].id.slice(0, 12), '--json'], env),
      sa(['checkpoints', ticketId, '--diff', 'cp_nope', '--json'], env),
      sa(['checkpoints', ticketId, '--diff', '   '], env),
    ])

  assert.equal(listedHuman.code, 0, listedHuman.err)
  assert.match(listedHuman.out, /files=2 files/)
  assert.match(listedHuman.out, /edit main\.txt/)

  assert.equal(diffJsonRes.code, 0, diffJsonRes.err)
  const diffJson = JSON.parse(diffJsonRes.out) as {
    ticketId: string
    checkpointId: string
    files: { path: string; status: string; additions: number; deletions: number; diff: string }[]
    totalAdditions: number
    totalDeletions: number
    truncated: boolean
  }
  assert.equal(diffJson.ticketId, ticketId)
  assert.equal(diffJson.checkpointId, parsed.checkpoints[0].id)
  assert.equal(diffJson.files.length, 2)
  const mainFile = diffJson.files.find((f) => f.path === 'main.txt')
  const extraFile = diffJson.files.find((f) => f.path === 'extra.txt')
  assert.ok(mainFile)
  assert.equal(mainFile.status, 'modified')
  assert.ok(extraFile)
  assert.equal(extraFile.status, 'added')

  assert.equal(diffHuman.code, 0, diffHuman.err)
  assert.match(diffHuman.out, /M main\.txt/)
  assert.match(diffHuman.out, /A extra\.txt/)
  assert.match(diffHuman.out, /-original/)
  assert.match(diffHuman.out, /\+modified-by-agent/)

  // Unique prefix match works on --diff.
  assert.equal(diffByPrefix.code, 0, diffByPrefix.err)
  assert.equal(JSON.parse(diffByPrefix.out).checkpointId, parsed.checkpoints[0].id)

  // Unknown checkpoint prefix -> exit 1 with structured JSON error.
  assert.equal(diffNotFound.code, 1)
  const notFoundBody = JSON.parse(diffNotFound.out) as { ok: boolean; error: string }
  assert.equal(notFoundBody.ok, false)
  assert.match(notFoundBody.error, /checkpoint not found/)

  // Empty --diff argument -> UsageError exit 64.
  assert.equal(diffEmptyArg.code, 64)

  const rewound = await sa(['rewind', ticketId, '--yes', '--json'], env)
  assert.equal(rewound.code, 0, rewound.err)
  const rewindJson = JSON.parse(rewound.out) as {
    ok: boolean
    restoredCheckpoint: { id: string }
    safetyCheckpoint: { id: string; kind: string }
  }
  assert.equal(rewindJson.ok, true)
  assert.equal(rewindJson.restoredCheckpoint.id, parsed.checkpoints[0].id)
  assert.equal(rewindJson.safetyCheckpoint.kind, 'pre_rewind')

  // Now there are 2 checkpoints (turn + pre_rewind), both starting with `cp_` -> ambiguous prefix.
  const diffAmbiguous = await sa(['checkpoints', ticketId, '--diff', 'cp_', '--json'], env)
  assert.equal(diffAmbiguous.code, 1)
  const ambigBody = JSON.parse(diffAmbiguous.out) as { ok: boolean; error: string }
  assert.equal(ambigBody.ok, false)
  assert.match(ambigBody.error, /ambiguous checkpoint prefix/)

  assert.equal(readFileSync(join(workDir, 'main.txt'), 'utf8'), 'original\n')
  assert.equal(existsSync(join(workDir, 'extra.txt')), false)
})

test('superagent checkpoints and rewind clearly explain that non-Git workspaces require Git', async (t) => {
  const h = await clientHub(t)
  const env = { SA_HUB: h.url, SA_TOKEN: h.tokens.alice }

  const asked = await sa(['ask', 'do scratch task', '--wait'], env)
  assert.equal(asked.code, 0, asked.err)
  const ticketId = /T-[0-9a-f]{8}/.exec(asked.out)![0]

  const listed = await sa(['checkpoints', ticketId], env)
  assert.equal(listed.code, 0, listed.err)
  assert.match(listed.out, /require a Git workspace/i)

  const rewound = await sa(['rewind', ticketId], env)
  assert.equal(rewound.code, 1)
  assert.match(rewound.err, /require a Git workspace/i)
})
