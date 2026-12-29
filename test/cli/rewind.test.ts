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
    checkpoints: { id: string; kind: string; filesChanged?: boolean }[]
  }
  assert.equal(parsed.isGitWorkspace, true)
  assert.equal(parsed.checkpoints.length, 1)
  assert.equal(parsed.checkpoints[0].filesChanged, true)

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
