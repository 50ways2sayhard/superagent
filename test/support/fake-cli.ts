import { writeFileSync, chmodSync, readFileSync, existsSync } from 'node:fs'
import { join } from 'node:path'
import { tempDir } from './tmp.ts'

export interface FakeRun {
  stdout: object[]
  stderr?: string
  exitCode?: number
}

// A stand-in agent CLI. `--version` prints `version`; otherwise the n-th invocation prints
// runs[n-1] and records its argv and cwd, readable through calls().
export function fakeCli(runs: FakeRun[], version = '0.0.0') {
  const dir = tempDir('sa-cli-')
  const counter = join(dir, 'count')
  const log = join(dir, 'calls.jsonl')
  const bin = join(dir, 'agent')
  const plan = runs.map((r) => ({
    out: r.stdout.map((l) => JSON.stringify(l)).join('\n') + '\n',
    err: r.stderr ?? '',
    code: r.exitCode ?? 0,
  }))
  writeFileSync(
    bin,
    `#!/usr/bin/env node
const fs = require('fs')
if (process.argv.includes('--version')) { console.log(${JSON.stringify(version)}); process.exit(0) }
const n = (fs.existsSync(${JSON.stringify(counter)}) ? Number(fs.readFileSync(${JSON.stringify(counter)}, 'utf8')) : 0) + 1
fs.writeFileSync(${JSON.stringify(counter)}, String(n))
fs.appendFileSync(${JSON.stringify(log)}, JSON.stringify({ argv: process.argv.slice(2), cwd: process.cwd() }) + '\\n')
const run = ${JSON.stringify(plan)}[n - 1] ?? { out: '', err: 'no more runs', code: 1 }
process.stderr.write(run.err)
process.stdout.write(run.out, () => process.exit(run.code))
`,
  )
  chmodSync(bin, 0o755)
  const calls = (): { argv: string[]; cwd: string }[] =>
    existsSync(log)
      ? readFileSync(log, 'utf8')
          .trim()
          .split('\n')
          .map((l) => JSON.parse(l))
      : []
  return { bin, calls }
}

export const reportBlock = (r: object) => '```superagent-report\n' + JSON.stringify(r) + '\n```'
