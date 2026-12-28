import { writeFileSync, chmodSync } from 'node:fs'
import { join } from 'node:path'
import { tempDir } from './tmp.ts'

export interface FakeRun {
  stdout: object[]
  stderr?: string
  exitCode?: number
}

// A stand-in `claude` binary: the n-th invocation prints runs[n-1] (stream-json lines, stderr, exit code).
export function fakeClaudeBin(runs: FakeRun[]): string {
  const dir = tempDir('sa-claude-')
  const counter = join(dir, 'count')
  const bin = join(dir, 'claude')
  const plan = runs.map((r) => ({
    out: r.stdout.map((l) => JSON.stringify(l)).join('\n') + '\n',
    err: r.stderr ?? '',
    code: r.exitCode ?? 0,
  }))
  writeFileSync(
    bin,
    `#!/usr/bin/env node
const fs = require('fs')
const n = (fs.existsSync(${JSON.stringify(counter)}) ? Number(fs.readFileSync(${JSON.stringify(counter)}, 'utf8')) : 0) + 1
fs.writeFileSync(${JSON.stringify(counter)}, String(n))
const run = ${JSON.stringify(plan)}[n - 1] ?? { out: '', err: 'no more runs', code: 1 }
process.stderr.write(run.err)
process.stdout.write(run.out, () => process.exit(run.code))
`,
  )
  chmodSync(bin, 0o755)
  return bin
}

export const reportBlock = (r: object) => '```superagent-report\n' + JSON.stringify(r) + '\n```'
