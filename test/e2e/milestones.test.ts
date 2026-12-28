// Every milestone that is done (✅) or under way (🚧) in the ARCHITECTURE §14 roadmap has its
// acceptance tested end to end: test/e2e/m<N>.test.ts with at least one test named "M<N>: …".
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { join, resolve } from 'node:path'

const ROOT = resolve(import.meta.dirname, '../..')

test('every started milestone in the roadmap has end-to-end acceptance tests', () => {
  const roadmap = readFileSync(join(ROOT, 'ARCHITECTURE.md'), 'utf8')
    .split('## 14.')[1]
    .split('\n### ')[0]
  const started = [...roadmap.matchAll(/^\| \*\*(M[\d.]+)[^|]*?\*\*\s*(✅|🚧)/gm)].map((m) => m[1])
  assert.ok(started.length >= 5, `roadmap parse found only ${started.join(', ')}`)
  const missing = started.filter((ms) => {
    const file = join(ROOT, 'test/e2e', `${ms.toLowerCase()}.test.ts`)
    return (
      !existsSync(file) ||
      !new RegExp(`test\\(\\s*['"]${ms.replace('.', '\\.')}: `).test(readFileSync(file, 'utf8'))
    )
  })
  assert.deepEqual(
    missing,
    [],
    `add test/e2e/<milestone>.test.ts with tests named "<milestone>: …" for: ${missing.join(', ')}`,
  )
})
