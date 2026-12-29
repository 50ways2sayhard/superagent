// M3 acceptance (ARCHITECTURE §14), single-node part (v0.6): one profile writes, another of the
// review class reviews in the same workspace, at most `max_rounds` times; when no profile may
// review, the asker is told. The Skill / Org / Node parts of M3 were removed with BYOM.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { join } from 'node:path'
import {
  agentCalls,
  argOf,
  hubUp,
  machine,
  planAgent,
  sa,
  scriptedClaude,
  ticketIn,
  type Machine,
} from '../support/e2e.ts'

const REVIEWED = `
default_class: coder.high
classes:
  coder.high: { needs: [tools:write] }
  reviewer.readonly: { needs: [tools:readonly], forbid: [tools:write] }
data_classes:
  levels: [personal]
  providers: { personal: [any] }
review: { capability: reviewer.readonly, max_rounds: 2 }
`

const WRITER =
  'writer, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], capabilities: [tools:write]'
const REVIEWER =
  'reviewer, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [reviewer.readonly], capabilities: [tools:readonly]'

// Both profiles run the machine's fake `claude`; which one ran shows in the trace.
const workers = (m: Machine, profiles: string[]) => ({
  'workers.yaml': [
    'workspace: { root: work }',
    'profiles:',
    ...profiles.map((p) => `  - { id: ${p}, bin: ${join(m.root, 'bin', 'claude')} }`),
  ].join('\n'),
})

const launchedProfiles = async (m: Machine, ticket: string) =>
  [
    ...(await sa(['trace', ticket], m.env)).out.matchAll(/assignment\.launched\s+profile=(\w+)/g),
  ].map((x) => x[1])

test(
  'M3: one profile writes, another reviews in the same workspace, and after approval the writer wraps up',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [
      { report: { status: 'ready', summary: 'Wrote hello.py' } },
      { report: { status: 'ready', verdict: 'changes', summary: 'hello.py prints nothing' } },
      { report: { status: 'ready', summary: 'Fixed the print' } },
      { report: { status: 'ready', verdict: 'approve', summary: 'Looks right' } },
      { report: { status: 'ready', summary: 'Committed hello.py and removed scratch files' } },
    ])
    const hub = await hubUp(m, { settings: REVIEWED, files: workers(m, [WRITER, REVIEWER]) })

    const asked = await sa(['ask', 'write hello.py', '--wait', '--timeout', '30'], m.env)

    assert.equal(asked.code, 0, asked.out + asked.err + hub.log())
    assert.match(
      asked.out,
      /Reviewed by an agent \(2 rounds\)[\s\S]*Committed hello\.py and removed scratch files[\s\S]*\bended\b/,
    )
    const ticket = ticketIn(asked.out)!
    assert.deepEqual(await launchedProfiles(m, ticket), [
      'writer',
      'reviewer',
      'writer',
      'reviewer',
      'writer',
    ])
    const calls = agentCalls(m)
    const session = argOf(calls[0].argv, '--session-id')
    // Reviews start fresh sessions; the fix and the wrap-up resume the writer's.
    assert.notEqual(argOf(calls[1].argv, '--session-id'), session)
    assert.equal(argOf(calls[2].argv, '--resume'), session)
    assert.equal(argOf(calls[4].argv, '--resume'), session)
    assert.match(
      argOf(calls[1].argv, '-p')!,
      new RegExp(`Review the changes in the current directory for ticket ${ticket}`),
    )
    assert.match(argOf(calls[4].argv, '-p')!, /commit/)
  },
)

test(
  'M3: when the reviewer still wants changes after the last round, the asker decides',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [
      { report: { status: 'ready', summary: 'Wrote hello.py' } },
      { report: { status: 'ready', verdict: 'changes', summary: 'needs tests' } },
      { report: { status: 'ready', summary: 'Tried again' } },
      { report: { status: 'ready', verdict: 'changes', summary: 'still needs tests' } },
    ])
    const hub = await hubUp(m, { settings: REVIEWED, files: workers(m, [WRITER, REVIEWER]) })

    const asked = await sa(['ask', 'write hello.py', '--wait', '--timeout', '30'], m.env)

    assert.equal(asked.code, 0, asked.out + asked.err + hub.log())
    assert.match(
      asked.out,
      /still requests changes after 2 review rounds; please decide[\s\S]*still needs tests[\s\S]*person\/review/,
    )
    assert.equal(agentCalls(m).length, 4)
  },
)

// CLI work is company data here, and the only reviewer runs on a provider it may not reach.
const COMPANY_REVIEWED =
  REVIEWED.replace(
    'levels: [personal]\n  providers: { personal: [any] }',
    'levels: [company]\n  providers: { company: [approved_saas] }',
  ) + 'approved_saas: [anthropic]\nsources:\n  cli: { default: company }\n'
const OUTSIDE_REVIEWER =
  'reviewer, agent: claude_code, provider: { name: groq, kind: any }, satisfies: [reviewer.readonly], capabilities: [tools:readonly]'

test(
  'M3: when no profile may review this ticket, the asker is told right away instead of waiting',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [{ report: { status: 'ready', summary: 'Wrote hello.py' } }])
    // The review deadline far away: the answer must not wait for it.
    const hub = await hubUp(m, {
      settings: COMPANY_REVIEWED,
      timing: { unplaced_after_ms: 3_600_000 },
      files: workers(m, [WRITER, OUTSIDE_REVIEWER]),
    })

    const asked = await sa(['ask', 'write hello.py', '--wait', '--timeout', '20'], m.env)

    assert.equal(asked.code, 0, asked.out + asked.err + hub.log())
    assert.match(
      asked.out,
      /暂时没有可用的审核执行器承接工单 T-[0-9a-f]{8} 的审核（模型服务商不符合当前数据安全级别要求）[\s\S]*person\/review/,
    )
    assert.doesNotMatch(asked.out, /provider_not_allowed/)
    const ticket = ticketIn(asked.out)!
    assert.match((await sa(['trace', ticket], m.env)).out, /review\.unplaced/)
    assert.equal(agentCalls(m).length, 1)
  },
)
